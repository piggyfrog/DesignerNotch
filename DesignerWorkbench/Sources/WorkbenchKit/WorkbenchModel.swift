import AppKit
import CoreGraphics
import ImageIO
import IslandCore
import UniformTypeIdentifiers

@MainActor final class WorkbenchModel: ObservableObject {
  @Published var items: [ShelfItem] = []
  @Published var pinnedImages: [PinnedImage] = []
  @Published var clipboardItems: [ShelfItem] = []
  @Published var clipboardIntents: [ClipboardPinIntent] = []
  @Published var clipboardNotice: String?
  @Published var clipboardQuery = ""
  @Published var clipboardPasteAvailable = false
  @Published var clipboardPasteOfferRevision: Int?
  @Published var clipboardNow = Date()
  var clipboardLibrary: ClipboardLibraryStore?
  var clipboardServiceTask: Task<Void, Never>?
  var clipboardAttempted = Set<UUID>()
  var clipboardPauseReasons = Set<String>()
  var clipboardRevision: Int?
  @Published var previewingImage: ShelfItem?
  @Published var error: String?
  @Published private(set) var assetRevision: UInt64 = 0
  @Published private(set) var pinRequestRevision: UInt64 = 0
  @Published var capturing = false
  @Published var presentingDialog = false
  @Published var confirmingClear = false
  @Published var selectedTab = 1
  @Published var draftText = ""
  @Published var shelfQuery = ""
  @Published var shelfNotice: String?
  @Published var imageSaveReceipt: ImageSaveReceipt?
  @Published var referenceNotice: String?
  @Published var referenceOpenCount = 0
  @Published var referenceRestoreCount = 0
  @Published private(set) var activePinDrag: PinDragTransaction?
  var referenceCoordinator: ReferenceWindowCoordinator?
  var pinDragCoordinator: PinDragCoordinator?
  var pinStripAccessory: PinStripAccessoryCoordinator?
  func prepareReferenceWindows() {
    if referenceCoordinator == nil {
      referenceCoordinator = ReferenceWindowCoordinator(model: self)
    }
  }
  @discardableResult func openReference(_ id: UUID, at point: CGPoint? = nil) -> Bool {
    guard !isPendingClipboardPin(id) else {
      referenceNotice = "图片正在固定。"
      return false
    }
    prepareReferenceWindows()
    let opened = referenceCoordinator?.open(id, at: point) == true
    if opened, point != nil, clipboardPauseReasons.contains("concealed") {
      pauseClipboard(false, reason: "concealed")
    }
    return opened
  }
  func restoreReferenceWindows() {
    prepareReferenceWindows()
    referenceCoordinator?.restore()
  }
  func setReferenceWindowsHidden(_ hidden: Bool) {
    cancelPinDrag()
    pauseClipboard(hidden, reason: "screenLock")
    referenceCoordinator?.setHidden(hidden)
  }
  func setReferenceWindowsConcealed(_ concealed: Bool) {
    cancelPinDrag()
    pauseClipboard(concealed, reason: "concealed")
    referenceCoordinator?.setHidden(concealed, reason: .islandConcealed)
  }
  func beginPinDrag(_ id: UUID, intent: PinDragIntent) -> PinDragTransaction? {
    guard activePinDrag == nil, !isPendingClipboardPin(id), isPinned(id), let file = pinnedFile(id),
      ThumbnailLoader.load(file) != nil
    else { return nil }
    let transaction = PinDragTransaction(itemID: id, intent: intent)
    activePinDrag = transaction
    // Install the drop window before AppKit enters native drag tracking.
    pinStripAccessory?.refresh()
    return transaction
  }
  func pinDropAction(_ payload: Data, target: PinDropTarget) -> PinDropAction {
    let action = PinDragPolicy.action(
      transaction: activePinDrag, payload: payload,
      pinnedIDs: Set(pinnedImages.map(\.id)), target: target)
    if !mayWrite {
      switch action {
      case .reorder, .unpin: return .none
      default: break
      }
    }
    return action
  }
  @discardableResult func completePinDrop(_ payload: Data, target: PinDropTarget) -> Bool {
    let action = pinDropAction(payload, target: target)
    guard action != .none else { return false }
    cancelPinDrag()
    switch action {
    case .reorder(let id, let target): movePin(id, to: target)
    case .unpin(let id): unpin(id)
    case .reference(let id, let point):
      WorkbenchInteractionLog.record("pin-drop-reference")
      return openReference(id, at: point)
    case .none: return false
    }
    return true
  }
  func cancelPinDrag(nonce: UUID? = nil) {
    if let nonce, activePinDrag?.nonce != nonce { return }
    activePinDrag = nil
    pinDragCoordinator?.stop()
  }
  @Published private(set) var recoveryItems: [ShelfItem] = []
  @Published var importRecoveryNotice: String?
  var galleryItems: [ShelfItem] { items.filter { ShelfGalleryCategory.kind(of: $0).isVisible } }

  func filteredItems(
    in category: ShelfGalleryCategory = .all, imageTags: [UUID: [String]] = [:],
    imageDescriptions: [UUID: String] = [:], requiredTag: String? = nil
  ) -> [ShelfItem] {
    let query = ShelfGalleryQuery(shelfQuery)
    return items.filter {
      category.matches($0, query: query, imageTags: imageTags[$0.id] ?? [],
        imageDescription: imageDescriptions[$0.id], requiredTag: requiredTag)
    }
  }
  @Published private(set) var pendingImports = 0
  private var importGeneration = UUID()
  private(set) var importCancellation = ImportCancellation()
  private var promisedBatches: [UUID: PromisedFileBatch] = [:]
  var webImageImports: [UUID: Task<Void, Never>] = [:]
  var latestWebImageImport: UUID?
  var webVideoImports: [UUID: Task<Void, Never>] = [:]
  let store: ShelfStore?
  let root: URL
  let storageWritable: Bool
  private let writeAccess: () -> Bool
  var mayWrite: Bool { storageWritable && writeAccess() }
  @Published var recentColors: [PickedColor] = []
  @Published var sampling = false
  @Published var colorNotice: String?
  var colorStore: RecentColorStore?
  let colorSampler: any ColorSampling
  var colorSampleGeneration = UUID()
  @Published var latestCaptureID: UUID?
  private var captureGeneration = UUID()
  private let capturePermission: ScreenshotPermission
  private let captureService: any ScreenCapturing
  @Published var captureNotice: String?
  @Published var captureFeedback: ScreenshotFeedback?
  @Published var capturePermissionRequired = false
  @Published private(set) var recoveryCaptureURL: URL?
  @Published private(set) var captureRecoveryBlocked = false
  let pinsStore: PinnedImageStore?
  private let recoveryStore: ShelfStore?

  init(
    root: URL, storageWritable: Bool = true, captureService: (any ScreenCapturing)? = nil,
    colorSampler: (any ColorSampling)? = nil,
    capturePermission: ScreenshotPermission = .system,
    writeAccess: @escaping () -> Bool = { true }
  ) {
    self.root = root
    let rootIsSafe = LocalStateIO.isPlainDirectoryOrMissing(root)
    self.storageWritable = storageWritable && rootIsSafe
    let validator = {
      storageWritable && rootIsSafe && writeAccess() && LocalStateIO.isPlainDirectoryOrMissing(root)
    }
    self.writeAccess = validator
    self.capturePermission = capturePermission
    self.captureService = captureService ?? SystemScreenshotCapture(permission: capturePermission.preflight)
    self.colorSampler = colorSampler ?? SystemColorSampler()
    do {
      guard rootIsSafe else { throw CocoaError(.fileReadNoPermission) }
      colorStore = try RecentColorStore(
        file: root.appendingPathComponent("recent-colors.json"), writeAccess: validator)
      recentColors = colorStore?.items ?? []
    } catch { colorNotice = "无法读取取色历史。" }
    do {
      guard rootIsSafe else { throw CocoaError(.fileReadNoPermission) }
      store = try ShelfStore(
        root: root.appendingPathComponent("Shelf"),
        createIfMissing: self.storageWritable && validator(), writeAccess: validator)
    } catch {
      store = nil
      self.error = "无法读取灵感库。"
    }
    items = store?.items ?? []
    do {
      guard rootIsSafe else { throw CocoaError(.fileReadNoPermission) }
      pinsStore = try PinnedImageStore(
        file: root.appendingPathComponent("pinned-images.json"), writeAccess: validator)
    } catch {
      pinsStore = nil
      self.error = "无法读取图钉栏。"
    }
    pinnedImages = pinsStore?.items ?? []
    do {
      guard rootIsSafe else { throw CocoaError(.fileReadNoPermission) }
      let recovery = try ShelfStore(
        root: root.appendingPathComponent("Recovery"),
        limits: ShelfLimits(
          maxItems: 8, maxFileBytes: 100_000_000, maxTotalBytes: 100_000_000, maxNoteBytes: 0),
        createIfMissing: self.storageWritable && validator(), writeAccess: validator)
      guard recovery.items.allSatisfy({ $0.filename != nil }) else {
        throw ShelfError.invalidMetadata
      }
      recoveryStore = recovery
    } catch {
      recoveryStore = nil
      importRecoveryNotice = "无法读取待恢复素材。"
    }
    recoveryItems = recoveryStore?.items ?? []
    if rootIsSafe {
      do {
        if let data = try LocalStateIO.readIfPresent(
          root.appendingPathComponent("pending-capture.json"), maxBytes: 16_384)
        {
          let url = try JSONDecoder().decode(URL.self, from: data)
          guard Self.isOwnedTemporaryCapture(url) else { throw CocoaError(.fileReadCorruptFile) }
          recoveryCaptureURL = url
          captureNotice = "上一张截图待另存。"
          selectedTab = 1
        }
      } catch {
        captureRecoveryBlocked = true
        captureNotice = "无法读取截图恢复记录。"
      }
    }
    do {
      guard rootIsSafe else { throw ShelfError.invalidMetadata }
      clipboardLibrary = try ClipboardLibraryStore(
        root: root.appendingPathComponent("ClipboardLibrary"),
        create: self.storageWritable && validator(), mayWrite: validator)
      refreshClipboard()
    } catch { clipboardNotice = "无法读取剪贴板库。" }

  }
  private static func isOwnedTemporaryCapture(_ url: URL) -> Bool {
    guard url.isFileURL,
      url.deletingLastPathComponent().standardizedFileURL
        == FileManager.default.temporaryDirectory.standardizedFileURL,
      url.lastPathComponent.range(
        of: "^designer-island-[A-Fa-f0-9-]{36}\\.png$", options: .regularExpression) != nil,
      (try? LocalStateIO.regularFileSize(url)) != nil
    else { return false }
    return true
  }

  @discardableResult func attempt(_ work: () throws -> Void) -> Bool {
    guard mayWrite, LocalStateIO.isPlainDirectoryOrMissing(root) else {
      error = "灵感库不可写。请检查目录或退出另一实例。"
      return false
    }
    defer {
      items = store?.items ?? []
      if let previewingImage, !(items + clipboardItems).contains(previewingImage) {
        self.previewingImage = nil
      }
    }
    do {
      try work()
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  @discardableResult func importFile(
    _ url: URL, title: String? = nil, revealShelf: Bool = true
  ) -> Bool {
    saveImportedFile(url, title: title, revealShelf: revealShelf) != nil
  }
  @discardableResult func saveImportedFile(
    _ url: URL, title: String? = nil, revealShelf: Bool = true, origin: ShelfImageOrigin = .file,
    sourceURL: URL? = nil, editedCopy: Bool = false
  ) -> ShelfImportResult? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let filenameExtension = url.pathExtension.lowercased()
    let isImage = ThumbnailLoader.supportedExtensions.contains(filenameExtension)
    let isVideo = !isImage && UTType(filenameExtension: filenameExtension)?.conforms(to: .movie) == true
    var result: ShelfImportResult?
    let success = attempt {
      result = try requireStore().importCopy(from: url, title: title, autoDescribeImage: isImage,
        autoDescribeVideo: isVideo && !editedCopy, imageOrigin: isImage ? origin : nil,
        sourceURL: sourceURL, editedCopy: editedCopy)
    }
    if success && revealShelf {
      selectedTab = 1
      shelfQuery = ""
    }
    if let result, isImage { imageSaveReceipt = ImageSaveReceipt(result: result) }
    return result
  }
  @discardableResult func importDroppedFile(
    _ url: URL, title: String? = nil, pinImage: Bool, sourceURL: URL? = nil
  ) -> Bool {
    guard let result = saveImportedFile(url, title: title, origin: .drop, sourceURL: sourceURL)
    else { return false }
    if pinImage, canPin(result.item) {
      if pin(result.item) {
        shelfNotice = "已固定到图钉栏。"
      } else {
        shelfNotice = "图片已保存，固定失败。"
      }
    }
    return true
  }

  func commitFormatConversion(
    _ output: URL, item: ShelfItem, version: ThumbnailFileVersion, destination: MediaConversionDestination
  ) throws -> (item: ShelfItem, cleanupIncomplete: Bool) {
    let shelf = try requireStore()
    guard let current = currentShelfItem(item), let original = shelf.fileURL(for: current),
      ThumbnailFileVersion.read(original) == version
    else { throw MediaConversionFailure.sourceChanged }
    let titlePath = current.title as NSString
    let stem = titlePath.pathExtension.caseInsensitiveCompare(original.pathExtension) == .orderedSame
      ? titlePath.deletingPathExtension : current.title
    let title = String(stem.prefix(144)) + "." + output.pathExtension

    if destination == .copy {
      let image = ShelfGalleryCategory.kind(of: current) == .images
      let copy = try shelf.importCopy(from: output, title: title, autoDescribeImage: image,
        imageOrigin: image ? current.imageOrigin ?? .file : nil, sourceURL: current.sourceURL, editedCopy: true)
      items = shelf.items
      return (copy.item, false)
    }
    let result = try shelf.replaceOwnedCopy(current, with: output, title: title)
    items = shelf.items
    if previewingImage?.id == current.id { previewingImage = result.item }
    refreshPins()
    refreshImageViews()
    return (result.item, !result.removedPreviousFile)
  }

  func refreshImageViews() { assetRevision &+= 1 }
  func requestPinStrip() { pinRequestRevision &+= 1 }
  func canPin(_ item: ShelfItem) -> Bool {
    guard let file = url(for: item) else { return false }
    return ThumbnailLoader.supportedExtensions.contains(file.pathExtension.lowercased())
  }
  func isPinned(_ id: UUID) -> Bool { pinnedImages.contains { $0.id == id } }
  func pinnedFile(_ id: UUID) -> URL? {
    (items + clipboardItems).first(where: { $0.id == id }).flatMap { url(for: $0) }
  }
  @discardableResult func pin(_ item: ShelfItem) -> Bool {
    if clipboardItems.contains(item) { return pinClipboardRecord(item) }
    let wasPinned = isPinned(item.id)
    let result = attempt {
      guard let pinsStore, let file = url(for: item), canPin(item),
        ThumbnailLoader.load(file) != nil
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      guard wasPinned || pinnedImages.count < 24 else { throw PinnedImageError.limit }
      try pinsStore.add(id: item.id, title: item.title)
      refreshPins()
    }
    if result {
      if !wasPinned { pinRequestRevision &+= 1 }
      shelfNotice = "已固定到图钉栏。"
    }
    return result
  }
  func unpin(_ id: UUID) {
    if let intent = clipboardIntents.first(where: { $0.clipboardID == id }) {
      cancelClipboardPin(intent.id)
      return
    }
    let saved = attempt {
      guard let pinsStore else { throw CocoaError(.fileReadCorruptFile) }
      try pinsStore.remove(id)
      refreshPins()
    }
    if saved { shelfNotice = "已取消固定。" }
  }
  @discardableResult func clearPinnedImages() -> Bool {
    guard !pinnedImages.isEmpty else { return true }
    let saved = attempt {
      guard let pinsStore else { throw CocoaError(.fileReadCorruptFile) }
      // A pending clipboard pin must not return after the strip was cleared.
      defer { refreshClipboard() }
      if !clipboardIntents.isEmpty {
        guard let clipboardLibrary else { throw CocoaError(.fileReadCorruptFile) }
        try clipboardLibrary.cancelAll()
        clipboardAttempted.removeAll()
      }
      if !pinsStore.items.isEmpty { try pinsStore.clear() }
    }
    if saved {
      cancelPinDrag()
      shelfNotice = "已清空图钉栏。"
      clipboardNotice = shelfNotice
    }
    return saved
  }
  func movePin(_ id: UUID, by offset: Int) {
    attempt {
      guard let pinsStore else { throw CocoaError(.fileReadCorruptFile) }
      try pinsStore.move(id, by: offset)
      refreshPins()
    }
  }
  func movePin(_ id: UUID, to target: UUID) {
    attempt {
      guard let pinsStore else { throw CocoaError(.fileReadCorruptFile) }
      try pinsStore.move(id, to: target)
      refreshPins()
    }
  }
  func previewPinnedImage(_ id: UUID) {
    selectedTab = isPendingClipboardPin(id) ? 4 : 1
    guard let item = (items + clipboardItems).first(where: { $0.id == id }),
      let file = url(for: item),
      ThumbnailLoader.load(file) != nil
    else {
      previewingImage = nil
      error = "无法打开该图片。请重新导入。"
      return
    }
    previewingImage = item
  }
  func copyImage(_ item: ShelfItem) {
    do {
      guard let file = url(for: item),
        let data = try LocalStateIO.readIfPresent(file, maxBytes: 100_000_000)
      else {
        throw CocoaError(.fileReadNoSuchFile)
      }
      let png = try ClipboardReader.normalizedImage(data)
      guard ClipboardWriter.write(png, for: .png) else {
        throw CocoaError(.fileWriteUnknown)
      }
      shelfNotice = "已复制图片。"
    } catch { self.error = error.localizedDescription }
  }
  @discardableResult func retainFailedTransfer(_ file: URL, title: String? = nil) -> Bool {
    guard mayWrite, let recoveryStore else {
      importRecoveryNotice = "无法保留待恢复素材。请重新导入。"
      return false
    }
    do {
      try recoveryStore.importCopy(from: file, title: title)
      recoveryItems = recoveryStore.items
      importRecoveryNotice = nil
      return true
    } catch {
      recoveryItems = recoveryStore.items
      importRecoveryNotice = "无法保留待恢复素材。请重新导入。"
      return false
    }
  }
  func recoveryFile(_ item: ShelfItem) -> URL? { recoveryStore?.fileURL(for: item) }
  @discardableResult func retryRecovery(_ item: ShelfItem) -> Bool {
    defer { recoveryItems = recoveryStore?.items ?? [] }
    let saved = attempt {
      guard let recoveryStore, let source = recoveryStore.fileURL(for: item) else {
        throw ImportRecoveryError.unavailable
      }
      let shelf = try requireStore()
      if let existing = shelf.items.first(where: { $0.recoveryID == item.id }) {
        // A previous shelf commit may have succeeded before recovery metadata failed.
        guard let copy = shelf.fileURL(for: existing),
          FileManager.default.contentsEqual(atPath: source.path, andPath: copy.path)
        else { throw ImportRecoveryError.conflict }
      } else {
        let filenameExtension = source.pathExtension.lowercased()
        let isImage = ThumbnailLoader.supportedExtensions.contains(filenameExtension)
        let isVideo = !isImage && UTType(filenameExtension: filenameExtension)?.conforms(to: .movie) == true
        try shelf.importCopy(from: source, title: item.title, recoveryID: item.id,
          autoDescribeImage: isImage, autoDescribeVideo: isVideo)
      }
      try recoveryStore.remove(item)
    }
    if saved {
      selectedTab = 1
      shelfQuery = ""
      importRecoveryNotice = "素材已恢复。"
    }
    return saved
  }
  func saveRecovery(_ item: ShelfItem) {
    guard mayWrite else {
      error = "灵感库为只读。"
      return
    }
    presentingDialog = true
    defer { presentingDialog = false }
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSSavePanel()
    WorkbenchAppearance.apply(to: panel)
    panel.nameFieldStringValue = item.title
    panel.title = "另存素材"
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    _ = saveRecovery(item, to: destination)
  }
  @discardableResult func saveRecovery(_ item: ShelfItem, to destination: URL) -> Bool {
    defer { recoveryItems = recoveryStore?.items ?? [] }
    let saved = attempt {
      guard let recoveryStore else { throw CocoaError(.fileReadCorruptFile) }
      let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        .standardizedFileURL
      guard
        !parent.pathComponents.starts(
          with: root.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
      else { throw CocoaError(.fileWriteInvalidFileName) }
      try recoveryStore.moveOwnedCopy(item, to: destination)
    }
    if saved { importRecoveryNotice = "素材已另存。" }
    return saved
  }
  func chooseFiles() {
    presentingDialog = true
    defer { presentingDialog = false }
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    WorkbenchAppearance.apply(to: panel)
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.prompt = "保存到灵感库"
    if panel.runModal() == .OK { for url in panel.urls { importFile(url) } }
  }
  private func requireStore() throws -> ShelfStore {
    guard let store else { throw CocoaError(.fileReadCorruptFile) }
    return store
  }
  @discardableResult func addText(_ text: String) -> Bool {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    let saved = attempt { try requireStore().add(text: text) }
    if saved {
      selectedTab = 1
      shelfQuery = ""
    }
    return saved
  }
  func saveDraft() {
    if addText(draftText) {
      draftText = ""
      shelfQuery = ""
      shelfNotice = "灵感已保存。"
    }
  }
  @discardableResult func importClipboard(
    from board: NSPasteboard = .general, onFailure: ((String) -> Void)? = nil
  ) -> Bool {
    do {
      // Content is accessed only through this explicitly invoked action.
      guard mayWrite, clipboardLibrary != nil else { throw ClipboardImportError.storageUnavailable }
      let revision = board.changeCount
      let contents = try ClipboardReader.read(board)
      guard board.changeCount == revision else { throw ClipboardImportError.changed }
      guard try saveClipboardContents(contents) else { throw CocoaError(.fileWriteUnknown) }
      clipboardRevision = revision
      if clipboardPasteOfferRevision != nil { clipboardPasteOfferRevision = nil }
      return true
    } catch {
      if let onFailure {
        onFailure(error.localizedDescription)
      } else {
        self.error = error.localizedDescription
      }
      return false
    }
  }

  func remove(_ item: ShelfItem) {
    attempt {
      try requireStore().remove(item)
      if let pinsStore, isPinned(item.id) {
        try pinsStore.remove(item.id)
        refreshPins()
      }
    }
  }
  func canBeginImports(count: Int) -> Bool {
    count > 0 && count <= 24 && pendingImports <= 48 - count
  }
  func beginImports(count: Int) -> UUID {
    pendingImports += count
    return importGeneration
  }
  func completeImport(_ generation: UUID, work: () -> Void) {
    guard generation == importGeneration else { return }
    defer { pendingImports = max(0, pendingImports - 1) }
    work()
  }
  func trackPromise(_ batch: PromisedFileBatch) { promisedBatches[batch.id] = batch }
  func untrackPromise(_ id: UUID) { promisedBatches.removeValue(forKey: id) }
  func cancelPendingImports() {
    for task in webImageImports.values { task.cancel() }
    for task in webVideoImports.values { task.cancel() }
    webImageImports.removeAll()
    webVideoImports.removeAll()
    latestWebImageImport = nil
    importCancellation.cancel()
    importCancellation = ImportCancellation()
    importGeneration = UUID()
    pendingImports = 0
    for batch in Array(promisedBatches.values) { batch.cancel() }
  }
  func clear() {
    cancelPendingImports()
    let saved = attempt {
      try clipboardLibrary?.cancelAll()
      refreshClipboard()
      try requireStore().clear()
      if let pinsStore {
        try pinsStore.clear()
        refreshPins()
      }
    }
    if saved { shelfNotice = "已清空灵感库。" }
  }
  func url(for item: ShelfItem) -> URL? {
    currentShelfItem(item).flatMap { store?.fileURL(for: $0) } ?? clipboardLibrary?.fileURL(for: item)
  }
  private func currentShelfItem(_ item: ShelfItem) -> ShelfItem? {
    store?.items.first { $0.id == item.id && $0.filename == item.filename }
  }
  func applyImageContentTitles(_ titles: [UUID: String], replacingExisting: Bool = false) throws {
    guard !titles.isEmpty else { return }
    let shelf = try requireStore()
    try shelf.applyImageContentTitles(titles, replacingExisting: replacingExisting)
    guard items != shelf.items else { return }
    items = shelf.items
    if let previewingImage, let current = currentShelfItem(previewingImage), current != previewingImage {
      self.previewingImage = current
    }
    refreshPins()
  }
  func applyVideoContentTitle(_ title: String, to item: ShelfItem) throws {
    let shelf = try requireStore()
    try shelf.applyVideoContentTitle(title, to: item)
    if items != shelf.items { items = shelf.items }
  }
  func export(_ item: ShelfItem, move: Bool) {
    presentingDialog = true
    defer { presentingDialog = false }
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSSavePanel()
    WorkbenchAppearance.apply(to: panel)
    let current = currentShelfItem(item) ?? item
    panel.nameFieldStringValue = current.title
    panel.title = move ? "移出暂存副本（原文件不变）" : "复制暂存文件"
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    _ = exportOwnedCopy(item, to: destination, move: move)
  }
  @discardableResult func exportOwnedCopy(_ item: ShelfItem, to destination: URL, move: Bool)
    -> Bool
  {
    attempt {
      let shelf = try requireStore()
      guard let item = currentShelfItem(item) else { throw ShelfError.staleItem }
      if move {
        try shelf.moveOwnedCopy(item, to: destination)
        if let pinsStore, isPinned(item.id) {
          try pinsStore.remove(item.id)
          refreshPins()
        }
      } else {
        try shelf.exportCopy(item, to: destination)
      }
    }
  }

  func open(_ url: URL) {
    guard ShortcutStore.isSupported(url) else {
      error = ShortcutError.unsupported.localizedDescription
      return
    }
    if !NSWorkspace.shared.open(url) { error = "无法打开该项目。" }
  }
  private func reconcileRecoveredCapture() {
    if let source = recoveryCaptureURL, !Self.isOwnedTemporaryCapture(source) {
      recoveryCaptureURL = nil
      if mayWrite, LocalStateIO.isPlainDirectoryOrMissing(root) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent("pending-capture.json"))
      }
      captureNotice = "待另存的截图已失效。"
    }
  }
  func saveRecoveredCapture(revealShelf: Bool = true) {
    guard mayWrite else {
      recoveredCaptureSaveFailed(
        "当前实例只读，不能移出另一实例的恢复截图。", retryable: false, revealShelf: revealShelf)
      return
    }
    reconcileRecoveredCapture()
    guard recoveryCaptureURL != nil else {
      if !revealShelf {
        captureProblem(.failure, "恢复截图已不可用。", revealShelf: false)
      }
      return
    }
    presentingDialog = true
    defer { presentingDialog = false }
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSSavePanel()
    WorkbenchAppearance.apply(to: panel)
    panel.nameFieldStringValue = "Recovered Screenshot.png"
    panel.title = "另存截图"
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    _ = saveRecoveredCapture(to: destination, revealShelf: revealShelf)
  }
  @discardableResult func saveRecoveredCapture(to destination: URL, revealShelf: Bool = true) -> Bool {
    guard let source = recoveryCaptureURL, Self.isOwnedTemporaryCapture(source) else {
      recoveredCaptureSaveFailed(
        "恢复截图已不可用，原文件没有改动。", retryable: false, revealShelf: revealShelf)
      return false
    }
    guard mayWrite, LocalStateIO.isPlainDirectoryOrMissing(root) else {
      recoveredCaptureSaveFailed(
        "灵感库不可写。请检查目录或退出另一实例。",
        retryable: false, revealShelf: revealShelf)
      return false
    }
    do {
      try FileManager.default.copyItem(at: source, to: destination)
      try FileManager.default.removeItem(at: source)
      recoveryCaptureURL = nil
      try? FileManager.default.removeItem(at: root.appendingPathComponent("pending-capture.json"))
      captureNotice = "截图已另存。"
      return true
    } catch {
      recoveredCaptureSaveFailed(
        "无法另存截图。\(error.localizedDescription)", retryable: true, revealShelf: revealShelf)
      return false
    }
  }
  private func recoveredCaptureSaveFailed(_ message: String, retryable: Bool, revealShelf: Bool) {
    if revealShelf {
      error = message
    } else {
      captureProblem(retryable ? .recovery : .failure, message, revealShelf: false)
    }
  }
  func revealRecoveredCapture() {
    if let url = recoveryCaptureURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
  }
  func revealDataFolder() { NSWorkspace.shared.activateFileViewerSelecting([root]) }
  @discardableResult func requestCapturePermission() -> Bool {
    let alreadyGranted = capturePermission.preflight()
    if !alreadyGranted { _ = capturePermission.request() }
    let granted = alreadyGranted || capturePermission.preflight()
    if !alreadyGranted { WorkbenchInteractionLog.record("screenshot permission-request granted=\(granted)") }
    capturePermissionRequired = !granted
    captureNotice = granted ? "已授予录屏权限。" : ScreenshotFeedback.permissionGuidance
    if granted, captureFeedback?.kind == .permission { captureFeedback = nil }
    return granted
  }
  func cancelCapture() {
    captureGeneration = UUID()
    if capturing { captureNotice = "截图已取消。" }
    capturing = false
    captureService.cancel()
    referenceCoordinator?.setHidden(false, reason: .screenshot)
  }
  private func captureProblem(_ kind: ScreenshotFeedback.Kind, _ message: String, revealShelf: Bool) {
    captureNotice = message
    if revealShelf {
      selectedTab = 1
    } else {
      captureFeedback = ScreenshotFeedback(kind: kind, message: message)
    }
  }
  func screenshot(revealShelf: Bool = true) {
    guard !sampling, !capturing, !presentingDialog, !confirmingClear, error == nil,
      previewingImage == nil
    else { return }
    captureFeedback = nil
    guard !colorSampler.isActive else {
      captureProblem(.failure, "请按 Esc 结束取色，然后重试。", revealShelf: revealShelf)
      return
    }
    guard !captureRecoveryBlocked else {
      captureProblem(
        .failure, "无法读取截图恢复记录。请检查数据目录。",
        revealShelf: revealShelf)
      return
    }
    reconcileRecoveredCapture()
    guard recoveryCaptureURL == nil else {
      captureProblem(.recovery, "请先另存上一张截图。", revealShelf: revealShelf)
      return
    }
    guard mayWrite, store != nil else {
      let message = "灵感库不可写，无法保存截图。"
      captureProblem(.failure, message, revealShelf: revealShelf)
      if revealShelf { error = message }
      return
    }
    cancelPinDrag()
    capturing = true
    referenceCoordinator?.setHidden(true, reason: .screenshot)
    captureNotice = nil
    latestCaptureID = nil
    capturePermissionRequired = false
    error = nil
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "designer-island-\(UUID().uuidString).png")
    let generation = UUID()
    captureGeneration = generation
    var preserveOutput = false
    captureService.capture(to: temp) { [weak self] result in
      guard let self, self.captureGeneration == generation else {
        if !preserveOutput { try? FileManager.default.removeItem(at: temp) }
        return
      }
      self.captureGeneration = UUID()
      var preserve = false
      defer {
        preserveOutput = preserve
        if !preserve { try? FileManager.default.removeItem(at: temp) }
      }
      if revealShelf { self.selectedTab = 1 }
      self.capturing = false
      self.referenceCoordinator?.setHidden(false, reason: .screenshot)
      switch result {
      case .saved:
        guard let image = CGImageSourceCreateWithURL(temp as CFURL, nil),
          CGImageSourceGetCount(image) > 0, CGImageSourceGetStatus(image) == .statusComplete
        else {
          let message = "无法读取截图。"
          self.captureProblem(.failure, message, revealShelf: revealShelf)
          if revealShelf { self.error = message }
          return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let saved = self.saveImportedFile(
          temp, title: "截图 " + formatter.string(from: Date()) + ".png",
          revealShelf: revealShelf, origin: .screenshot)
        if let saved {
          self.latestCaptureID = saved.item.id
          self.captureNotice = nil
        } else {
          preserve = true
          self.recoveryCaptureURL = temp
          let message: String
          do {
            guard self.mayWrite else { throw CocoaError(.fileWriteNoPermission) }
            try LocalStateIO.writeAtomic(
              JSONEncoder().encode(temp),
              to: self.root.appendingPathComponent("pending-capture.json"), maxBytes: 16_384)
            message = "未能入库。请另存截图。"
          } catch {
            message = "请在退出前另存截图。"
          }
          // Keep the gallery alert on the gallery path. A hidden gallery must not
          // hold an error alert that prevents the toolbar from accepting a retry.
          if !revealShelf { self.error = nil }
          self.captureProblem(.recovery, message, revealShelf: revealShelf)
        }
      case .cancelled: self.captureNotice = "截图已取消。"
      case .permissionRequired:
        self.capturePermissionRequired = true
        self.captureProblem(
          .permission, ScreenshotFeedback.permissionGuidance, revealShelf: revealShelf)
      case .failed:
        let message = "截图失败。请重试。"
        self.captureProblem(.failure, message, revealShelf: revealShelf)
        if revealShelf { self.error = message }
      }
    }
  }
}

private enum ImportRecoveryError: LocalizedError {
  case unavailable, conflict
  var errorDescription: String? {
    switch self {
    case .unavailable: return "无法读取恢复素材。请检查数据目录。"
    case .conflict: return "灵感库副本已变更。请另存恢复素材。"
    }
  }
}
