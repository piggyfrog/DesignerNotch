import AppKit
import Foundation
import IslandCore

extension WorkbenchModel {
  var filteredClipboardItems: [ShelfItem] {
    let query = clipboardQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty
      ? clipboardItems
      : clipboardItems.filter {
        $0.title.localizedStandardContains(query)
          || ($0.text?.localizedStandardContains(query) ?? false)
      }
  }
  func refreshPins() {
    let archived = Set(store?.deletionListing.map(\.id) ?? [])
    if mayWrite, let pinsStore {
      for pin in pinsStore.items where archived.contains(pin.id) {
        try? pinsStore.remove(pin.id)
      }
    }
    let formal = (pinsStore?.items ?? []).filter { !archived.contains($0.id) }.map { pin in
      store?.item(withID: pin.id).map { PinnedImage(id: pin.id, title: $0.title) } ?? pin
    }
    let pending = clipboardIntents.compactMap { intent -> PinnedImage? in
      if let promoted = store?.items.first(where: { $0.recoveryID == intent.clipboardID }),
        formal.contains(where: { $0.id == promoted.id })
      {
        return nil
      }
      guard let item = clipboardItems.first(where: { $0.id == intent.clipboardID }) else {
        return nil
      }
      return PinnedImage(id: item.id, title: item.title)
    }
    pinnedImages = formal + pending
  }
  func refreshClipboard() {
    clipboardItems = clipboardLibrary?.shelf.items ?? []
    clipboardIntents = clipboardLibrary?.intents ?? []
    clipboardAttempted.formIntersection(clipboardIntents.map(\.id))
    refreshPins()
  }
  // A failed journal write can leave the persisted phase at pending after the countdown expired.
  func clipboardNeedsRetry(_ intent: ClipboardPinIntent) -> Bool {
    intent.phase == .committing || clipboardAttempted.contains(intent.id)
  }
  var latestClipboardCountdown: ClipboardPinIntent? {
    clipboardIntents.last { !clipboardNeedsRetry($0) }
  }
  var clipboardRetryCount: Int {
    clipboardIntents.filter { clipboardNeedsRetry($0) }.count
  }
  func pinTargetID(_ item: ShelfItem) -> UUID {
    if clipboardItems.contains(item),
      let existing = store?.items.first(where: { $0.recoveryID == item.id }),
      pinsStore?.items.contains(where: { $0.id == existing.id }) == true
    {
      return existing.id
    }
    return item.id
  }
  func isPendingClipboardPin(_ id: UUID) -> Bool {
    clipboardIntents.contains { $0.clipboardID == id }
  }
  @discardableResult func saveClipboardContents(_ contents: ClipboardContents, now: Date = Date())
    throws -> Bool
  {
    guard mayWrite, let library = clipboardLibrary else { throw CocoaError(.fileWriteNoPermission) }
    defer { refreshClipboard() }
    clipboardNow = now
    switch contents {
    case .text(let text):
      _ = try library.addText(text)
      clipboardNotice = "文字已保存。"
    case .files(let urls):
      // Finder copies can represent images. Arbitrary files still use the explicit file importer.
      guard urls.count == 1,
        ThumbnailLoader.supportedExtensions.contains(urls[0].pathExtension.lowercased()),
        let bytes = try LocalStateIO.readIfPresent(urls[0], maxBytes: 100_000_000)
      else { throw ClipboardImportError.unsupportedFile }
      return try saveClipboardContents(.image(ClipboardReader.normalizedImage(bytes)), now: now)
    case .image(let data):
      let item = try library.addImage(data)
      refreshClipboard()
      if let existing = store?.items.first(where: { $0.recoveryID == item.id }),
        pinsStore?.items.contains(where: { $0.id == existing.id }) == true
      {
        clipboardNotice = "图片已固定。"
      } else {
        guard !pinBarFull || isPendingClipboardPin(item.id) else {
          clipboardNotice = "图片已保存。图钉栏已满。"
          selectedTab = 4
          return true
        }
        let previous = library.intents.contains { $0.clipboardID == item.id }
        _ = try library.beginPin(item, now: now)
        refreshClipboard()
        if !previous { requestPinStrip() }
        clipboardNotice = nil
      }
    }
    selectedTab = 4
    clipboardQuery = ""
    return true
  }
  @discardableResult func pinClipboardRecord(_ item: ShelfItem, now: Date = Date()) -> Bool {
    guard mayWrite, let library = clipboardLibrary, clipboardItems.contains(item) else {
      return false
    }
    if let existing = store?.items.first(where: { $0.recoveryID == item.id }),
      pinsStore?.items.contains(where: { $0.id == existing.id }) == true
    {
      clipboardNotice = "图片已固定。"
      return true
    }
    do {
      guard !pinBarFull || isPendingClipboardPin(item.id) else {
        throw PinnedImageError.limit
      }
      _ = try library.beginPin(item, now: now)
      clipboardNow = now
      refreshClipboard()
      requestPinStrip()
      clipboardNotice = nil
      return true
    } catch {
      clipboardNotice = error.localizedDescription
      return false
    }
  }
  func cancelClipboardPin(_ id: UUID) {
    do {
      guard let intent = clipboardIntents.first(where: { $0.id == id }) else { return }
      let retry = clipboardNeedsRetry(intent)
      guard mayWrite, let clipboardLibrary else { throw CocoaError(.fileWriteNoPermission) }
      try clipboardLibrary.cancel(id, includingCommitting: true)
      clipboardNotice = retry ? "已结束重试。" : "已取消固定。"
      refreshClipboard()
    } catch { clipboardNotice = "无法取消固定。请重试。" }
  }
  func removeClipboardItem(_ item: ShelfItem) {
    do {
      guard mayWrite, let library = clipboardLibrary else {
        throw CocoaError(.fileWriteNoPermission)
      }
      try library.remove(item)
      if previewingImage?.id == item.id { previewingImage = nil }
      refreshClipboard()
      clipboardNotice = "记录已删除。"
    } catch { clipboardNotice = "未删除记录：" + error.localizedDescription }
  }
  @discardableResult func copyClipboardItem(_ item: ShelfItem, to board: NSPasteboard = .general) -> Bool {
    guard clipboardItems.contains(item) else { return false }
    if let text = item.text { return ClipboardWriter.write(text, to: board) }
    return copyImage(item, to: board, showNotice: false)
  }
  func retryClipboardPromotions(only id: UUID? = nil) {
    guard mayWrite, clipboardPauseReasons.isEmpty else { return }
    if let id {
      guard clipboardIntents.contains(where: { $0.id == id && clipboardNeedsRetry($0) }) else { return }
      clipboardAttempted.remove(id)
    } else {
      clipboardAttempted.removeAll()
    }
    tickClipboard(now: Date(), only: id)
  }
  func tickClipboard(now: Date, only id: UUID? = nil) {
    guard mayWrite, clipboardPauseReasons.isEmpty, let library = clipboardLibrary else { return }
    if latestClipboardCountdown != nil { clipboardNow = now }
    for value in library.intents where value.phase == .committing || value.deadline <= now {
      guard id == nil || id == value.id, !clipboardAttempted.contains(value.id) else { continue }
      clipboardAttempted.insert(value.id)
      do {
        let intent = try library.beginCommit(value.id, now: now)
        guard let item = library.shelf.items.first(where: { $0.id == intent.clipboardID }),
          let file = library.shelf.fileURL(for: item), let store, let pinsStore
        else {
          throw ShelfError.staleItem
        }
        // The clipboard record ID is the durable idempotency key, even across later re-pastes.
        let promoted: ShelfItem
        if let existing = store.items.first(where: { $0.recoveryID == item.id }) {
          guard let copy = store.fileURL(for: existing),
            FileManager.default.contentsEqual(atPath: file.path, andPath: copy.path)
          else {
            throw ShelfError.invalidMetadata
          }
          promoted = existing
        } else {
          try store.importCopy(from: file, title: item.title, recoveryID: item.id,
            autoDescribeImage: true, imageOrigin: .clipboard)
          guard let existing = store.items.first(where: { $0.recoveryID == item.id }) else {
            throw ShelfError.invalidMetadata
          }
          promoted = existing
        }
        items = store.items
        try pinsStore.add(id: promoted.id, title: promoted.title)
        try library.finishCommit(intent.id)
        clipboardNotice = "图片已入库。"
      } catch {
        // The affected row offers retry without implying that the clipboard copy was lost.
        clipboardNotice = nil
      }
      refreshClipboard()
    }
  }
  func pauseClipboard(_ paused: Bool, reason: String) {
    if paused { clipboardPauseReasons.insert(reason) } else { clipboardPauseReasons.remove(reason) }
    if reason == "screenLock" {
      if paused { resetClipboardObservation() }
      if !paused, clipboardServiceTask != nil { pollClipboardMetadata(.general) }
    }
    if !paused, clipboardPauseReasons.isEmpty {
      do {
        let now = Date()
        try clipboardLibrary?.rearmPending(now: now, excluding: clipboardAttempted)
        clipboardNow = now
        refreshClipboard()
        if latestClipboardCountdown != nil { requestPinStrip() }
      } catch { clipboardNotice = "无法恢复入库倒计时。" }
    }
  }
  func pollClipboardMetadata(_ board: NSPasteboard) {
    guard !clipboardPauseReasons.contains("screenLock") else { return }
    let revision = board.changeCount
    let types = board.types ?? []
    guard board.changeCount == revision else {
      updateClipboardObservation(pasteAvailable: false, offer: nil)
      return
    }
    let previousRevision = clipboardRevision
    clipboardRevision = revision
    let writable = mayWrite && clipboardLibrary != nil
    let available =
      writable && clipboardPauseReasons.isEmpty && ClipboardReader.canOfferPaste(types: types)
    // Concealment pauses pending promotions. A new copy can still offer paste at the folded notch.
    let canNotify = writable && ClipboardReader.canNotifyPaste(types: types)
      && !ClipboardWriter.isOwnWrite(revision, on: board)
    let offer: Int?
    if !canNotify {
      // A producer can add a sensitive type without changing the revision.
      offer = nil
    } else if let previousRevision, previousRevision != revision {
      offer = revision
    } else {
      offer = clipboardPasteOfferRevision
    }
    updateClipboardObservation(pasteAvailable: available, offer: offer)
  }
  private func updateClipboardObservation(pasteAvailable: Bool, offer: Int?) {
    if clipboardPasteAvailable != pasteAvailable { clipboardPasteAvailable = pasteAvailable }
    if clipboardPasteOfferRevision != offer { clipboardPasteOfferRevision = offer }
  }
  private func resetClipboardObservation() {
    clipboardRevision = nil
    updateClipboardObservation(pasteAvailable: false, offer: nil)
  }
  func startClipboardServices() {
    guard clipboardServiceTask == nil else { return }
    pollClipboardMetadata(.general)
    do {
      if mayWrite {
        let now = Date()
        try clipboardLibrary?.rearmPending(now: now, excluding: clipboardAttempted)
        clipboardNow = now
        refreshClipboard()
        if latestClipboardCountdown != nil { requestPinStrip() }
      }
    } catch { clipboardNotice = "无法恢复剪贴板固定记录。" }
    clipboardServiceTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard self != nil else { return }
        self?.pollClipboardMetadata(.general)
        self?.tickClipboard(now: Date())
        try? await Task.sleep(for: .milliseconds(500))
      }
    }
  }
  func stopClipboardServices() {
    clipboardServiceTask?.cancel()
    clipboardServiceTask = nil
    resetClipboardObservation()
  }
}
