import Combine
import Foundation
import IslandCore
import UniformTypeIdentifiers

struct LibraryImportIssue: Equatable, Sendable {
  let name: String
  let reason: String
  var line: String { "\(name) · \(reason)" }

  static func filtered(_ rows: [Self], by query: String) throws -> [Self] {
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return rows }
    return try rows.filter { row in
      try Task.checkCancellation()
      return words.allSatisfy { row.name.localizedStandardContains($0) || row.reason.localizedStandardContains($0) }
    }
  }
}

/// File selections and explicit Finder URLs need only one temporary copy
/// at a time. Browser and promised files have separate transfer lifetimes.
@MainActor final class SelectedFileImports: ObservableObject {
  enum Source {
    case panel
    case drop(pinImages: Bool)

    var origin: ShelfImageOrigin {
      switch self {
      case .panel: .file
      case .drop: .drop
      }
    }
  }
  // Keep only the incoming leaf names. The current title and thumbnail
  // come from the library, even if naming finishes after the import.
  struct Existing: Identifiable, Hashable, Sendable {
    let id: UUID
    var names: [String]

    func matches(_ term: String, currentTitle: String?) -> Bool {
      term.isEmpty || currentTitle?.localizedStandardContains(term) == true
        || names.contains { $0.localizedStandardContains(term) }
    }
  }

  struct Failure: Hashable {
    enum Limit {
      case items, file, disk

      var guidance: String {
        switch self {
        case .items:
          return "当前资料库已达 \(ShelfLimits.library.maxItems.formatted()) 项上限。可在「资料库管理」中新建或打开其他资料库。"
        case .file:
          let bytes = Int64(ShelfLimits.library.maxFileBytes)
          let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
          return "单个本地文件不能超过 \(size)。请压缩或拆分后再导入。"
        case .disk:
          return "请在资料库所在的磁盘腾出空间，再导入失败项。"
        }
      }
    }

    var name: String
    let folder: String
    let reason: String
    let limit: Limit?
    var issue: LibraryImportIssue { .init(name: name, reason: reason) }
    var line: String { issue.line }

    init(file: URL, error: Error) {
      // Keep the readable filename, not the source URL or a security-scoped
      // bookmark. One row in the copied list should always describe one file.
      func oneLine(_ value: String) -> String {
        value.components(separatedBy: CharacterSet.controlCharacters.union(.newlines)).joined(separator: " ")
      }
      name = oneLine(file.lastPathComponent)
      folder = oneLine(file.deletingLastPathComponent().lastPathComponent)
      switch error {
      case ShelfError.tooManyItems: limit = .items
      case ShelfError.fileTooLarge: limit = .file
      case CocoaError.fileWriteOutOfSpace: limit = .disk
      default: limit = nil
      }
      switch (error as? CocoaError)?.code {
      case .fileNoSuchFile, .fileReadNoSuchFile: reason = "找不到源文件"
      case .fileReadNoPermission: reason = "无法读取源文件"
      case .fileWriteNoPermission: reason = "无法写入灵感库"
      case .fileWriteOutOfSpace: reason = "资料库所在磁盘空间不足"
      case .fileReadCorruptFile: reason = "无法读取文件内容"
      default:
        reason = (error as? ShelfError)?.localizedDescription ?? "导入失败，请检查源文件和资料库是否可用"
      }
    }
  }

  struct Receipt: Identifiable, Hashable {
    let id = UUID()
    // A modal captures the finished selection. Its identity shouldn't require
    // hashing every filename again when the parent gallery redraws.
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    var total: Int
    var added = 0
    var duplicates = 0
    private(set) var existing: [Existing] = []
    private var existingIndex: [UUID: Int] = [:]
    var failures: [Failure] = []
    var failed: Int { failures.count }
    var firstError: String? { failures.first?.line }
    var latestID: UUID?
    var cancelled = false
    init(total: Int) { self.total = total }
    var processed: Int { added + duplicates + failed }
    var failureGuidance: String? {
      guard let limit = failures.first?.limit,
        failures.allSatisfy({ $0.limit == limit }) else { return nil }
      return limit.guidance
    }
    /// The footer can be read without opening a sheet. Don't reveal source
    /// names or paths when someone points at a failure count.
    var failureSummary: String? {
      guard let first = failures.first else { return nil }
      if let guidance = failureGuidance { return guidance }
      var counts: [String: Int] = [:]
      var reasons = [String]()
      for failure in failures {
        if counts[failure.reason] == nil { reasons.append(failure.reason) }
        counts[failure.reason, default: 0] += 1
      }
      guard reasons.count > 1 else { return first.reason }
      // Preserve first occurrence when counts are equal. Keep the tooltip
      // short even when an import has many different failure causes.
      reasons.sort { counts[$0, default: 0] > counts[$1, default: 0] }
      var remainder = failed
      var lines = reasons.prefix(2).map { reason in
        let count = counts[reason, default: 0]
        remainder -= count
        return "\(count) 项 · \(reason)"
      }
      if remainder > 0 { lines.append("另有 \(remainder) 项失败") }
      return lines.joined(separator: "\n")
    }
    var failureMessage: String? {
      guard let firstError else { return nil }
      if let failureGuidance, let first = failures.first {
        return "\(total == 1 ? first.name : summary)\n\(failureGuidance)"
      }
      return total == 1 ? firstError : "\(summary)\n\(firstError)"
    }
    var failureRows: [Failure] {
      var names = Set<String>()
      var repeated = Set<String>()
      for failure in failures where !names.insert(failure.name).inserted { repeated.insert(failure.name) }
      guard !repeated.isEmpty else { return failures }
      return failures.map { item in
        var row = item
        if repeated.contains(item.name), !item.folder.isEmpty, item.folder != "/" {
          row.name = item.folder + " / " + item.name
        }
        return row
      }
    }
    var failureList: String { failureRows.map(\.line).joined(separator: "\n") }

    var summary: String {
      var parts: [String] = []
      if cancelled { parts.append("已停止") }
      if added > 0 { parts.append("已导入 \(added) 项") }
      if duplicates > 0 { parts.append("\(duplicates) 项已在库中") }
      if failed > 0 { parts.append("\(failed) 项失败") }
      return parts.joined(separator: " · ")
    }

    mutating func record(_ result: ShelfImportResult, file: URL) {
      if result.wasDuplicate {
        duplicates += 1
        let id = result.item.id
        let name = file.lastPathComponent.components(separatedBy: CharacterSet.controlCharacters.union(.newlines))
          .joined(separator: " ")
        if let index = existingIndex[id] {
          existing[index].names.append(name)
        } else {
          existingIndex[id] = existing.count
          existing.append(Existing(id: id, names: [name]))
        }
        if latestID == nil { latestID = result.item.id }
      } else {
        added += 1
        latestID = result.item.id
      }
    }
  }

  private struct Batch {
    let files: [URL]
    let revealFromTab: Int?
    let originalQuery: String
    let source: Source
    let generation: UUID
  }

  @Published private(set) var importing = false
  @Published private(set) var receipt: Receipt?
  private var pending: [Batch] = []
  private var current: Receipt?
  private var task: Task<Void, Never>?

  func receipt(forError error: String) -> Receipt? {
    guard let receipt, receipt.failureMessage == error else { return nil }
    return receipt
  }

  func enqueue(_ files: [URL], model: WorkbenchModel, revealShelf: Bool, source: Source = .panel) {
    guard !files.isEmpty else { return }
    guard model.mayWrite, model.store != nil else { model.error = "灵感库不可写。"; return }
    enqueue(files, model: model, revealShelf: revealShelf, source: source,
      generation: model.beginImports(count: files.count))
  }

  /// SwiftUI providers already reserved their slots when the drag ended.
  func enqueueReservedDrop(_ files: [URL], model: WorkbenchModel, pinImages: Bool, generation: UUID) {
    guard !files.isEmpty else { return }
    enqueue(files, model: model, revealShelf: pinImages, source: .drop(pinImages: pinImages),
      generation: generation)
  }

  private func enqueue(_ files: [URL], model: WorkbenchModel, revealShelf: Bool, source: Source,
    generation: UUID) {
    pending.append(Batch(files: files, revealFromTab: revealShelf ? model.selectedTab : nil,
      originalQuery: model.shelfQuery, source: source, generation: generation))
    // The footer shows a result once the queue drains. Keep one running
    // total even when another selection arrives while a file is being copied.
    if task != nil {
      current?.total += files.count
      return
    }
    current = Receipt(total: files.count)
    receipt = nil
    task = Task { @MainActor [weak self, weak model] in
      // A cancelled task might first run after a new selection has already
      // been enqueued. It must never remove a batch from that new queue.
      guard !Task.isCancelled, let self, let model else { return }
      while !pending.isEmpty {
        guard !Task.isCancelled else { return }
        let batch = pending.removeFirst()
        var revealFromTab = batch.revealFromTab
        for url in batch.files {
          guard !Task.isCancelled else { return }
          do {
            guard let store = model.store, model.mayWrite else { throw CocoaError(.fileWriteNoPermission) }
            let ext = url.pathExtension.lowercased()
            let image = ThumbnailLoader.supportedExtensions.contains(ext)
            let video = !image && UTType(filenameExtension: ext)?.conforms(to: .movie) == true
            let result = try await store.importSelectedFile(from: url, isImage: image, isVideo: video,
              origin: batch.source.origin)
            guard !Task.isCancelled else { return }
            current?.record(result, file: url)
            if model.items != store.items { model.items = store.items }
            if let tab = revealFromTab {
              revealFromTab = nil
              if tab == model.selectedTab && batch.originalQuery == model.shelfQuery {
                model.selectedTab = 1
                model.shelfQuery = ""
              }
            }
            if model.shelfNotice != nil { model.shelfNotice = nil }
            model.imageSaveReceipt = image ? ImageSaveReceipt(result: result, origin: batch.source.origin) : nil
            if image, case .drop(pinImages: true) = batch.source {
              await preparePin(result.item, model: model)
              guard !Task.isCancelled else { return }
            }
          } catch {
            guard !Task.isCancelled else { return }
            current?.failures.append(Failure(file: url, error: error))
          }
          model.completeImport(batch.generation) {}
        }
      }
      guard !Task.isCancelled, let result = current else { return }
      current = nil
      task = nil
      importing = false
      receipt = result
      if let message = result.failureMessage { model.error = message }
    }
    importing = true
  }

  /// Decode once at the strip's actual size, outside the main thread. The
  /// user may have cancelled the queue, edited the image or removed it meanwhile.
  private func preparePin(_ item: ShelfItem, model: WorkbenchModel) async {
    guard !Task.isCancelled, let file = model.url(for: item) else { return }
    if model.isPinned(item.id) { model.requestPinStrip(showing: item.id); return }
    if let reason = model.pinActionUnavailableReason(for: item.id) {
      model.error = "图片已保存。\(reason)"
      return
    }
    let request = ThumbnailRequest(file: file, revision: model.assetRevision)
    var state = PinImageState.loading
    await state.load(request, maxPixelSize: PinThumbnailSizing.maxLongEdge, fillsPin: true) { state = $0 }
    guard !Task.isCancelled, model.mayWrite, let current = model.store?.item(withID: item.id),
      model.url(for: current) == file else { return }
    guard let preview = state.thumbnail else {
      model.error = "图片已保存，但无法读取缩略图，未固定到图钉栏。"
      return
    }
    model.pinDroppedImage(current, preview: preview)
  }

  /// Called together with the workbench import generation change.
  func stop() {
    guard let task else { return }
    task.cancel()
    self.task = nil
    var stopped = current ?? Receipt(total: pending.first?.files.count ?? 0)
    pending.removeAll()
    stopped.cancelled = true
    receipt = stopped
    current = nil
    importing = false
  }
}
