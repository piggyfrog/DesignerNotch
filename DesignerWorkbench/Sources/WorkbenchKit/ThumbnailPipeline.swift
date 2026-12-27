import Darwin
import Foundation
import ImageIO
import IslandCore

typealias ThumbnailFileVersion = LocalFileVersion

extension LocalFileVersion {
  static func read(_ file: URL) -> Self? {
    read(file, for: .images)
  }

  /// Local movies are sampled by AVFoundation. The smaller cap still applies to
  /// in-memory image decoders and callers that have not identified a movie.
  static func read(_ file: URL, for kind: ShelfGalleryCategory) -> Self? {
    read(file, byteLimit: Int64(byteLimit(for: kind)))
  }

  static func byteLimit(for kind: ShelfGalleryCategory) -> Int {
    kind == .videos ? ShelfLimits.library.maxFileBytes : ShelfLimits().maxFileBytes
  }
}

struct ThumbnailRequest: Hashable, Sendable {
  let file: URL?
  let version: ThumbnailFileVersion?
  let revision: UInt64
  init(file: URL?, revision: UInt64 = 0, kind: ShelfGalleryCategory = .images) {
    self.file = file
    version = file.flatMap { ThumbnailFileVersion.read($0, for: kind) }
    self.revision = revision
  }

  func sameFile(as other: Self) -> Bool {
    version != nil && version == other.version && file == other.file
  }
}

private final class ThumbnailCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  var cancelled: Bool { lock.withLock { value } }
  func cancel() { lock.withLock { value = true } }
}

/// Shared bounded decoding, version-aware LRU cache and coalesced requests.
/// Cancelled views abandon queued decodes; an already-running ImageIO call may finish.
actor ThumbnailPipeline {
  enum Priority: Sendable { case visible, nearby }

  static let shared = ThumbnailPipeline()
  static let deletedImages = ThumbnailPipeline(
    byteLimit: 2_000_000, countLimit: 48, decoder: ThumbnailLoader.loadDeletedImage)
  private struct Key: Hashable, Sendable {
    let file: URL
    let version: ThumbnailFileVersion
    let pixels: Int
  }
  private struct Pending: Sendable {
    let id: UUID
    let task: Task<CGImage?, Never>
    let token: ThumbnailCancellation
    let operation: BlockOperation
    var subscribers: Set<UUID>
  }
  private struct MetadataEntry {
    let value: GalleryImageMetadata?
  }
  private let queue: OperationQueue
  private let decoder: @Sendable (URL, Int) -> CGImage?
  private let byteLimit: Int
  private let countLimit: Int
  private var pending: [Key: Pending] = [:]
  private var cache: [Key: CGImage] = [:]
  private var order: [Key] = []
  private var pendingMetadata: [Key: Task<GalleryImageMetadata?, Never>] = [:]
  private var metadataCache: [Key: MetadataEntry] = [:]
  private var metadataOrder: [Key] = []
  private(set) var cachedBytes = 0
  var inFlightSubscribers: Int { pending.values.reduce(0) { $0 + $1.subscribers.count } }
  init(
    byteLimit: Int = 32_000_000, countLimit: Int = 200,
    decoder: @escaping @Sendable (URL, Int) -> CGImage? = {
      ThumbnailLoader.load($0, maxPixelSize: $1)
    }
  ) {
    self.byteLimit = max(0, byteLimit)
    self.countLimit = max(0, countLimit)
    self.decoder = decoder
    queue = OperationQueue()
    queue.name = "designer-island.thumbnails"
    queue.maxConcurrentOperationCount = 2
    queue.qualityOfService = .utility
  }

  /// The gallery can lay out columns using orientation-aware size without decoding any pixels.
  func metadata(_ file: URL) async -> GalleryImageMetadata? {
    guard !Task.isCancelled, let version = ThumbnailFileVersion.read(file) else { return nil }
    let key = Key(file: file.standardizedFileURL, version: version, pixels: 0)
    if let cached = metadataCache[key] {
      touchMetadata(key)
      return cached.value
    }

    let task: Task<GalleryImageMetadata?, Never>
    if let pending = pendingMetadata[key] {
      task = pending
    } else {
      let queue = self.queue
      task = Task<GalleryImageMetadata?, Never> {
        await withCheckedContinuation { continuation in
          queue.addOperation {
            guard ThumbnailFileVersion.read(key.file) == key.version else {
              continuation.resume(returning: nil)
              return
            }
            continuation.resume(returning: ThumbnailLoader.metadata(key.file))
          }
        }
      }
      pendingMetadata[key] = task
    }

    let result = await task.value
    pendingMetadata.removeValue(forKey: key)
    guard ThumbnailFileVersion.read(key.file) == key.version else { return nil }
    if countLimit > 0 {
      metadataCache[key] = MetadataEntry(value: result)
      touchMetadata(key)
      while metadataCache.count > countLimit {
        metadataCache.removeValue(forKey: metadataOrder.removeFirst())
      }
    }
    return Task.isCancelled ? nil : result
  }

  private func touchMetadata(_ key: Key) {
    metadataOrder.removeAll { $0 == key }
    metadataOrder.append(key)
  }

  func bringForward(_ source: ThumbnailRequest, maxPixelSize: Int) {
    guard let file = source.file, let version = source.version else { return }
    promote(Key(file: file.standardizedFileURL, version: version, pixels: min(1600, max(1, maxPixelSize))))
  }

  private func promote(_ key: Key) {
    guard let operation = pending[key]?.operation, operation.queuePriority == .low else { return }
    operation.queuePriority = key.pixels > 96 ? .high : .normal
  }

  func load(_ file: URL, maxPixelSize: Int = 96, priority: Priority = .visible) async -> CGImage? {
    guard !Task.isCancelled, let version = ThumbnailFileVersion.read(file) else { return nil }
    let key = Key(
      file: file.standardizedFileURL, version: version, pixels: min(1600, max(1, maxPixelSize)))
    if let image = cache[key] {
      touch(key)
      return image
    }
    let subscriber = UUID()
    let job: Pending
    if var existing = pending[key], !existing.token.cancelled {
      if priority == .visible { promote(key) }
      existing.subscribers.insert(subscriber)
      pending[key] = existing
      job = existing
    } else {
      let token = ThumbnailCancellation()
      let queue = self.queue
      let decoder = self.decoder
      let operation = BlockOperation()
      operation.queuePriority = priority == .nearby ? .low : (key.pixels > 96 ? .high : .normal)
      operation.qualityOfService = key.pixels > 96 ? .userInitiated : .utility
      let task = Task<CGImage?, Never> {
        await withCheckedContinuation { continuation in
          operation.addExecutionBlock {
            guard !token.cancelled, ThumbnailFileVersion.read(key.file) == key.version else {
              continuation.resume(returning: nil)
              return
            }
            let image = decoder(key.file, key.pixels)
            guard !token.cancelled, ThumbnailFileVersion.read(key.file) == key.version else {
              continuation.resume(returning: nil)
              return
            }
            continuation.resume(returning: image)
          }
          queue.addOperation(operation)
        }
      }
      job = Pending(id: UUID(), task: task, token: token, operation: operation, subscribers: [subscriber])
      pending[key] = job
    }
    let image = await withTaskCancellationHandler {
      await job.task.value
    } onCancel: {
      Task { await self.abandon(key, jobID: job.id, subscriber: subscriber) }
    }
    if pending[key]?.id == job.id { pending.removeValue(forKey: key) }
    guard !Task.isCancelled, let image, ThumbnailFileVersion.read(key.file) == key.version else {
      return nil
    }
    insert(image, for: key)
    return image
  }
  private func abandon(_ key: Key, jobID: UUID, subscriber: UUID) {
    guard var job = pending[key], job.id == jobID else { return }
    job.subscribers.remove(subscriber)
    if job.subscribers.isEmpty { job.token.cancel() }
    pending[key] = job
  }
  private func touch(_ key: Key) {
    order.removeAll { $0 == key }
    order.append(key)
  }
  private func insert(_ image: CGImage, for key: Key) {
    guard image.height > 0, image.bytesPerRow <= Int.max / image.height else { return }
    let cost = image.bytesPerRow * image.height
    guard cost <= byteLimit, countLimit > 0 else { return }
    if let previous = cache.updateValue(image, forKey: key) {
      cachedBytes -= previous.bytesPerRow * previous.height
    }
    cachedBytes += cost
    touch(key)
    while cachedBytes > byteLimit || cache.count > countLimit {
      let first = order.removeFirst()
      if let old = cache.removeValue(forKey: first) { cachedBytes -= old.bytesPerRow * old.height }
    }
  }
}
