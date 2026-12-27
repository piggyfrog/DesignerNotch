import Foundation
import IslandCore

extension WorkbenchModel {
  static let storagePreference = "web-image-storage.json"

  func setStorageMode(_ mode: ImageStorageMode) throws {
    guard mayWrite, LocalStateIO.isPlainDirectoryOrMissing(root) else { throw CocoaError(.fileWriteNoPermission) }
    try LocalStateIO.writeAtomic(JSONEncoder().encode(mode), to: root.appendingPathComponent(Self.storagePreference),
      maxBytes: 128)
    if mode != imageStorageMode { onlineCandidates.removeAll() }
    imageStorageMode = mode
  }

  func stopOnlineJobs() {
    for job in onlineJobs.values { job.cancel() }
    onlineJobs.removeAll()
    onlineQueue = nil
    onlineCandidates.removeAll()
    downloadingOriginals.removeAll()
  }

  // Only a fresh, non-duplicate import from this session can surrender its local original.
  // No migration or scan of an existing library runs when preferences change.
  func finishOnlineImport(_ id: UUID, metadata: PinnedImageDescriptionStore) {
    guard let version = onlineCandidates[id], onlineJobs[id] == nil, mayWrite, metadata.hasSearchMetadata(for: id),
      let item = store?.item(withID: id), !item.needsImageContentTitle, !isPinned(id),
      let url = item.originalImageURL, let file = self.url(for: item), version.matches(file)
    else { return }
    let predecessor = onlineQueue
    let mode = imageStorageMode
    let pipeline = onlineImages
    let job = Task { @MainActor [weak self] in
      defer {
        self?.onlineCandidates[id] = nil
        self?.onlineJobs[id] = nil
      }
      await predecessor?.value
      guard !Task.isCancelled, self?.onlineCandidates[id] == version else { return }
      do {
        let prepared = try await pipeline.prepare(file, url: url, mode: mode)
        try Task.checkCancellation()
        guard let self, let shelf = self.store else { return }
        @MainActor func canReleaseOriginal() -> Bool {
          self.mayWrite && self.imageStorageMode == mode && self.onlineCandidates[id] == version
            && metadata.hasSearchMetadata(for: id) && self.previewingImage?.id != id && !self.isPinned(id)
            && shelf.item(withID: id) == item && version.matches(file)
        }
        guard canReleaseOriginal() else { return }
        let payload = ShelfStore.OnlinePayload.thumbnail(prepared.thumbnail, suffix: prepared.suffix,
          original: prepared.original, validate: { ThumbnailLoader.metadata($0) != nil })
        let saved = try await shelf.saveOnlinePayload(payload, for: item, canCommit: canReleaseOriginal)
        self.items = shelf.items
        if !saved.removedPreviousFile { self.shelfNotice = "缩略图已保存，原图未能释放。" }
      } catch OnlineImageFailure.invalid, ShelfError.staleItem {
        // Small or unsupported originals and assets edited or pinned meanwhile stay local.
      } catch {
        if !Task.isCancelled { self?.shelfNotice = "无法验证网页图片，已保留本地原图。" }
      }
    }
    onlineJobs[id] = job
    onlineQueue = job
  }

  private func originalIsCurrent(_ item: ShelfItem, deleted: ShelfDeletedItem?) -> Bool {
    if let deleted { return deleted.item == item && store?.fileURL(forDeleted: deleted) != nil }
    return store?.item(withID: item.id) == item
  }

  func fetchOriginal(
    _ item: ShelfItem, deleted: ShelfDeletedItem? = nil, completion: @escaping @MainActor (Data) async throws -> Void
  ) {
    guard let online = item.onlineImage, let link = item.originalImageURL,
      originalIsCurrent(item, deleted: deleted), !downloadingOriginals.contains(item.id) else { return }
    downloadingOriginals.insert(item.id)
    let pipeline = onlineImages
    onlineJobs[item.id] = Task { @MainActor [weak self] in
      defer {
        self?.downloadingOriginals.remove(item.id)
        self?.onlineJobs[item.id] = nil
      }
      do {
        let bytes = try await pipeline.originalData(online, at: link)
        try Task.checkCancellation()
        guard let self, self.originalIsCurrent(item, deleted: deleted) else { return }
        try await completion(bytes)
      } catch {
        if !Task.isCancelled { self?.error = error.localizedDescription }
      }
    }
  }

  func withLocalOriginal(_ item: ShelfItem, then action: @escaping @MainActor (ShelfItem) -> Void = { _ in }) {
    onlineCandidates[item.id] = nil
    guard item.onlineImage != nil else { action(item); return }
    fetchOriginal(item) { [weak self] bytes in
      guard let self, self.mayWrite, let shelf = self.store else { throw CocoaError(.fileWriteNoPermission) }
      let result = try await shelf.saveOnlinePayload(.original(bytes), for: item) { self.mayWrite }
      self.items = shelf.items
      if self.previewingImage?.id == item.id { self.previewingImage = result.item }
      self.shelfNotice = "原图已保存到本地。"
      action(result.item)
    }
  }
}
