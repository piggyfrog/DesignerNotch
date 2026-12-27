import AppKit
import CoreGraphics
import CoreMedia
import ImageIO
import IslandCore
import UniformTypeIdentifiers

@MainActor final class WorkbenchModel: ObservableObject {
  let galleryAspectCache = GalleryAspectCache()
  weak var libraryDragSource: InspirationFolders?
  @Published var libraryDropTargeted = false
  @Published var items: [ShelfItem] = []
  @Published var deletedItems: [ShelfDeletedItem] = []
  @Published var libraryOperationActive = false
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
  @Published var previewingImage: ShelfItem? {
    didSet { if previewingImage == nil { previewPlaceholder = nil } }
  }
  private(set) var previewPlaceholder: PinDragThumbnail?
  @Published var error: String?
  @Published private(set) var assetRevision: UInt64 = 0
  @Published private(set) var pinRequestRevision: UInt64 = 0
  private(set) var requestedPinID: UUID?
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
  private var activePinPreview: PinDragThumbnail?
  var referenceCoordinator: ReferenceWindowCoordinator?
  var pinDragCoordinator: PinDragCoordinator?
  var pinStripAccessory: PinStripAccessoryCoordinator?
  func prepareReferenceWindows() {
    if referenceCoordinator == nil {
      referenceCoordinator = ReferenceWindowCoordinator(model: self)
    }
  }
  func referenceAction(for id: UUID, placement: Bool = false) -> ReferenceAction {
    referenceCoordinator?.action(for: id, placement: placement) ?? .open
  }
  @discardableResult func openReference(
    _ id: UUID, at point: CGPoint? = nil, preview: PinDragThumbnail? = nil
  ) -> Bool {
    guard !isPendingClipboardPin(id) else {
      referenceNotice = "图片正在固定。"
      return false
    }
    prepareReferenceWindows()
    let opened = referenceCoordinator?.open(id, at: point, preview: preview) == true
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
    beginPinDrag(id, intent: intent, thumbnail: nil)?.transaction
  }
  func beginPinDrag(_ id: UUID, intent: PinDragIntent, thumbnail: PinDragThumbnail?)
    -> (transaction: PinDragTransaction, file: URL, pixels: CGImage)?
  {
    guard activePinDrag == nil, !isPendingClipboardPin(id), isPinned(id), let file = pinnedFile(id)
    else { return nil }
    guard let preview = PinDragThumbnail.verified(for: file, revision: assetRevision, reusing: thumbnail)
    else { return nil }
    let transaction = PinDragTransaction(itemID: id, intent: intent)
    activePinPreview = intent == .reference ? preview : nil
    activePinDrag = transaction
    // Install the drop window before AppKit enters native drag tracking.
    pinStripAccessory?.refresh()
    return (transaction, file, preview.image)
  }
  func pinDropAction(_ payload: Data, target: PinDropTarget) -> PinDropAction {
    let action = validatedPinDrop(payload, target: target)
    if case .reference(let id, _) = action, !referenceAction(for: id, placement: true).available {
      return .none
    }
    return action
  }
  private func validatedPinDrop(_ payload: Data, target: PinDropTarget) -> PinDropAction {
    // Pending clipboard thumbnails are appended for display only and have no stored position.
    if case .pin(let id) = target, isPendingClipboardPin(id) { return .none }
    let action = PinDragPolicy.action(
      transaction: activePinDrag, payload: payload,
      pinnedIDs: Set(pinnedImages.map(\.id)), target: target)
    switch action {
    case .reorder, .unpin: return mayWrite ? action : .none
    case .none, .reference: return action
    }
  }
  @discardableResult func completePinDrop(_ payload: Data, target: PinDropTarget) -> Bool {
    // Consume a valid transaction on release. openReference rechecks the window limit and visibility.
    let action = validatedPinDrop(payload, target: target)
    guard action != .none else { return false }
    let preview = activePinPreview
    cancelPinDrag()
    switch action {
    case .reorder(let id, let target): return movePin(id, to: target)
    case .unpin(let id): return unpin(id)
    case .reference(let id, let point):
      WorkbenchInteractionLog.record("pin-drop-reference")
      return openReference(id, at: point, preview: preview)
    case .none: return false
    }
  }
  func cancelPinDrag(nonce: UUID? = nil) {
    if let nonce, activePinDrag?.nonce != nonce { return }
    activePinPreview = nil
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
  let selectedFiles = SelectedFileImports()
  private var importGeneration = UUID()
  private(set) var importCancellation = ImportCancellation()
  private var promisedBatches: [UUID: PromisedFileBatch] = [:]
  @Published var webImageImports: [UUID: Task<Void, Never>] = [:]
  var latestWebImageImport: UUID?
  @Published var webVideoImports: [UUID: Task<Void, Never>] = [:]
  let onlineImages: OnlineImagePipeline
  @Published var imageStorageMode: ImageStorageMode = .local
  @Published var downloadingOriginals: Set<UUID> = []
  var onlineCandidates: [UUID: ThumbnailFileVersion] = [:]
  var onlineJobs: [UUID: Task<Void, Never>] = [:]
  var onlineQueue: Task<Void, Never>?
  let store: ShelfStore?
  let root: URL
  let storageWritable: Bool
  private let writeAccess: () -> Bool
  var mayWrite: Bool { storageWritable && writeAccess() && !libraryOperationActive }
  @Published var recentColors: [PickedColor] = []
  @Published var sampling = false
  @Published var colorNotice: String?
  var colorStore: RecentColorStore?
  let colorSampler: any ColorSampling
  var colorSampleGeneration = UUID()
  var latestCaptureID: UUID? {
    guard let receipt = imageSaveReceipt, receipt.isScreenshot else { return nil }
    return receipt.itemID
  }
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
    capturePermission: ScreenshotPermission = .system, onlinePipeline: OnlineImagePipeline? = nil,
    writeAccess: @escaping () -> Bool = { true }
  ) {
    self.root = root
    self.onlineImages = onlinePipeline ?? OnlineImagePipeline(root: root)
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
        root: root.appendingPathComponent("Shelf"), limits: .library,
        createIfMissing: self.storageWritable && validator(), keepsDeletedItems: true, writeAccess: validator)
    } catch {
      store = nil
      self.error = "无法读取灵感库。"
    }
    if rootIsSafe, let data = try? LocalStateIO.readIfPresent(
      root.appendingPathComponent(Self.storagePreference), maxBytes: 128) {
      imageStorageMode = (try? JSONDecoder().decode(ImageStorageMode.self, from: data)) ?? .local
    }
    items = store?.items ?? []
    deletedItems = store?.deletionListing ?? []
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
      // Pin changes have their own publisher. Avoid refreshing every library
      // observer (including reference windows) if its records did not change.
      let live = store?.items ?? []
      let deleted = store?.deletionListing ?? []
      if live != items { items = live }
      if deleted != deletedItems { deletedItems = deleted }
      if let previewingImage, store?.item(withID: previewingImage.id) != previewingImage,
        !clipboardItems.contains(previewingImage) {
        self.previewingImage = nil
      }
      if let imageSaveReceipt, store?.item(withID: imageSaveReceipt.itemID) == nil {
        self.imageSaveReceipt = nil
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
    sourceURL: URL? = nil, originalImageURL: URL? = nil, editedCopy: Bool = false
  ) -> ShelfImportResult? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let filenameExtension = url.pathExtension.lowercased()
    let isImage = ThumbnailLoader.supportedExtensions.contains(filenameExtension)
    let isVideo = !isImage && UTType(filenameExtension: filenameExtension)?.conforms(to: .movie) == true
    // A transfer with no referring page can supply a signed URL in both fields.
    let page = isImage && sourceURL == originalImageURL && originalImageURL?.query != nil ? nil : sourceURL
    var result: ShelfImportResult?
    let success = attempt {
      result = try requireStore().importCopy(from: url, title: title, autoDescribeImage: isImage,
        autoDescribeVideo: isVideo && !editedCopy, imageOrigin: isImage ? origin : nil,
        sourceURL: page, originalImageURL: isImage ? originalImageURL : nil, editedCopy: editedCopy)
    }
    if success && revealShelf {
      selectedTab = 1
      shelfQuery = ""
    }
    if let result {
      if !result.wasDuplicate, imageStorageMode != .local, result.item.originalImageURL != nil,
        let file = store?.fileURL(for: result.item), let version = ThumbnailFileVersion.read(file) {
        onlineCandidates[result.item.id] = version
      }
      if shelfNotice != nil { shelfNotice = nil }
      imageSaveReceipt = isImage ? ImageSaveReceipt(result: result, origin: origin) : nil
    }
    return result
  }
  func sourceVideo(for frame: ShelfItem.VideoFrame) -> ShelfItem? {
    guard let source = store?.item(withID: frame.videoID), frame.belongs(to: source),
      ShelfGalleryCategory.kind(of: source) == .videos, let file = url(for: source),
      LibraryMediaIssue.check(file, kind: .videos) == nil else { return nil }
    return source
  }

  func saveVideoFrame(
    _ frame: LibraryVideo.CapturedFrame, from video: ShelfItem, version: ThumbnailFileVersion
  ) async throws -> ShelfImportResult {
    let shelf = try requireStore()
    guard mayWrite else { throw CocoaError(.fileWriteNoPermission) }
    guard let source = shelf.fileURL(for: video), version.matches(source) else { throw ShelfError.staleItem }
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let output = folder.appendingPathComponent("Frame.png")
    try Task.checkCancellation()
    try await Task.detached(priority: .userInitiated) { try frame.png.write(to: output, options: .atomic) }.value
    let result = try await shelf.importVideoFrame(from: output, video: video,
      timeValue: frame.time.value, timescale: frame.time.timescale, usesMilliseconds: frame.precision == .milliseconds,
      title: frame.fileName(for: video.title)) {
        self.mayWrite && self.store === shelf && version.matches(source)
      }
    if items != shelf.items { items = shelf.items }
    if shelfNotice != nil { shelfNotice = nil }
    imageSaveReceipt = ImageSaveReceipt(result: result, origin: .file)
    return result
  }

  @discardableResult func importDroppedFile(
    _ url: URL, title: String? = nil, pinImage: Bool, sourceURL: URL? = nil, originalImageURL: URL? = nil
  ) -> Bool {
    guard let result = saveImportedFile(url, title: title, origin: .drop, sourceURL: sourceURL, originalImageURL: originalImageURL)
    else { return false }
    if pinImage { pinDroppedImage(result.item) }
    return true
  }
  func pinDroppedImage(_ item: ShelfItem, preview: PinDragThumbnail? = nil) {
    guard canPin(item) else { return }
    if isPinned(item.id) {
      requestPinStrip(showing: item.id)
    } else if !pin(item, preview: preview) {
      shelfNotice = "图片已保存，固定失败。"
    }
  }

  func commitFormatConversion(
    _ output: URL, item: ShelfItem, version: ThumbnailFileVersion, destination: MediaConversionDestination
  ) throws -> (item: ShelfItem, cleanupIncomplete: Bool) {
    let shelf = try requireStore()
    guard let current = currentShelfItem(item), current.onlineImage == nil, let original = shelf.fileURL(for: current),
      version.matches(original)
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
  func requestPinStrip(showing id: UUID? = nil) {
    requestedPinID = id ?? pinnedImages.last?.id
    pinRequestRevision &+= 1
  }
  func canPin(_ item: ShelfItem) -> Bool {
    guard let file = url(for: item) else { return false }
    return ThumbnailLoader.supportedExtensions.contains(file.pathExtension.lowercased())
  }
  func isPinned(_ id: UUID) -> Bool { pinnedImages.contains { $0.id == id } }
  /// A clipboard image in its cancellation window already occupies a place in the strip.
  var pinBarFull: Bool {
    pinnedImages.count >= PinnedImageStore.maximumCount
      || (pinsStore?.items.count ?? 0) >= PinnedImageStore.maximumCount
  }

  func pinActionUnavailableReason(for target: UUID, imageIssue: String? = nil) -> String? {
    guard mayWrite else { return libraryOperationActive ? "资料库操作进行中" : "资料库不可写" }
    if isPendingClipboardPin(target) { return nil }
    guard pinsStore != nil else { return "图钉栏不可用" }
    if isPinned(target) { return nil }
    if let imageIssue { return imageIssue }
    return pinBarFull ? "图钉栏已满，请先取消固定一张图片" : nil
  }

  private func pinItem(_ id: UUID) -> ShelfItem? {
    store?.item(withID: id) ?? clipboardLibrary?.shelf.item(withID: id)
  }
  func pinnedFile(_ id: UUID) -> URL? {
    pinItem(id).flatMap { url(for: $0) }
  }
  @discardableResult func pin(_ item: ShelfItem, preview: PinDragThumbnail? = nil) -> Bool {
    if clipboardItems.contains(item) { return pinClipboardRecord(item) }
    if item.onlineImage != nil {
      withLocalOriginal(item) { [weak self] saved in self?.pin(saved) }
      return false
    }
    let wasPinned = isPinned(item.id)
    let result = attempt {
      guard let pinsStore, let file = url(for: item), canPin(item),
        PinDragThumbnail.verified(for: file, revision: assetRevision, reusing: preview) != nil
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      guard wasPinned || !pinBarFull else { throw PinnedImageError.limit }
      try pinsStore.add(id: item.id, title: item.title)
      refreshPins()
    }
    if result {
      onlineCandidates[item.id] = nil
      if !wasPinned { requestPinStrip(showing: item.id) }
      reportPinChange(item.id, message: "已固定到图钉栏。")
    }
    return result
  }
  @discardableResult func unpin(_ id: UUID) -> Bool {
    if let intent = clipboardIntents.first(where: { $0.clipboardID == id }) {
      cancelClipboardPin(intent.id)
      return !isPendingClipboardPin(id)
    }
    guard isPinned(id) else { return false }
    let saved = attempt {
      guard let pinsStore else { throw CocoaError(.fileReadCorruptFile) }
      try pinsStore.remove(id)
      refreshPins()
    }
    if saved { reportPinChange(id, message: "已取消固定。") }
    return saved
  }
  private func reportPinChange(_ id: UUID, message: String) {
    // A visible receipt reflects its own pin state; a separate notice describes another asset.
    if imageSaveReceipt?.itemID == id {
      shelfNotice = nil
    } else {
      if imageSaveReceipt != nil { imageSaveReceipt = nil }
      shelfNotice = message
    }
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
  @discardableResult func movePin(_ id: UUID, to target: UUID) -> Bool {
    guard id != target, !isPendingClipboardPin(id), !isPendingClipboardPin(target),
      isPinned(id), isPinned(target) else { return false }
    return attempt {
      guard let pinsStore else { throw CocoaError(.fileReadCorruptFile) }
      try pinsStore.move(id, to: target)
      refreshPins()
    }
  }
  func previewPinnedImage(_ id: UUID, preview: PinDragThumbnail? = nil) {
    guard let item = pinItem(id),
      let file = displayURL(for: item),
      let thumbnail = PinDragThumbnail.verified(for: file, revision: assetRevision, reusing: preview)
    else {
      previewingImage = nil
      error = "无法打开该图片。请重新导入。"
      return
    }
    let tab = isPendingClipboardPin(id) ? 4 : 1
    if selectedTab != tab { selectedTab = tab }
    previewPlaceholder = thumbnail
    previewingImage = item
  }
  @discardableResult func copyPinnedImage(_ id: UUID, to board: NSPasteboard = .general) -> Bool {
    guard let item = pinItem(id), isPinned(id) || isPendingClipboardPin(id) else { return false }
    return copyImage(item, to: board)
  }
  @discardableResult func copyImage(
    _ item: ShelfItem, to board: NSPasteboard = .general, showNotice: Bool = true,
    deleted: ShelfDeletedItem? = nil
  ) -> Bool {
    guard deleted == nil || deleted?.item == item else { return false }
    if item.onlineImage != nil {
      let revision = board.changeCount
      fetchOriginal(item, deleted: deleted) { [weak self] data in
        guard board.changeCount == revision else {
          self?.shelfNotice = "剪贴板已更新，未覆盖新内容。"
          return
        }
        try ClipboardWriter.writeImage(data, to: board)
        if showNotice { self?.shelfNotice = "已复制图片。" }
      }
      return false
    }
    do {
      let source: URL?
      if let deleted { source = store?.fileURL(forDeleted: deleted) }
      else { source = url(for: item) }
      guard let source else { throw CocoaError(.fileReadNoSuchFile) }
      try ClipboardWriter.writeImage(at: source, to: board)
      if showNotice { shelfNotice = "已复制图片。" }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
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
    if let reason = recoveryWriteUnavailableReason {
      error = reason
      return
    }
    guard recoveryFile(item) != nil else {
      error = ImportRecoveryError.unavailable.localizedDescription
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
  // The gallery hides legacy web links, but each record still uses a slot in
  // the shelf index. Only the store can decide if an import needs a new one.
  var remainingLibraryItems: Int? {
    guard let store else { return nil }
    return max(0, ShelfLimits.library.maxItems - store.items.count)
  }
  var fileImportCapacityHint: String? {
    guard let remaining = remainingLibraryItems, remaining <= Self.importBatchLimit else { return nil }
    if remaining == 0 { return "当前资料库已满。仍可识别库中已有的图片和视频。" }
    return "当前资料库还可新增 \(remaining) 项。复用已有素材不占名额。"
  }
  func chooseFiles(revealShelf: Bool = true) {
    presentingDialog = true
    defer { presentingDialog = false }
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    WorkbenchAppearance.apply(to: panel)
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.prompt = "保存到灵感库"
    if let hint = fileImportCapacityHint { panel.message = hint }
    if panel.runModal() == .OK {
      selectedFiles.enqueue(panel.urls, model: self, revealShelf: revealShelf)
    }
  }
  private func requireStore() throws -> ShelfStore {
    guard let store else { throw CocoaError(.fileReadCorruptFile) }
    return store
  }
  @discardableResult func addText(_ text: String) -> Bool {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    let saved = attempt { try requireStore().add(text: text) }
    if saved {
      if imageSaveReceipt != nil { imageSaveReceipt = nil }
      if shelfNotice != nil { shelfNotice = nil }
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
    onlineCandidates[item.id] = nil
    onlineJobs[item.id]?.cancel()
    defer { refreshPins() }
    attempt {
      try requireStore().remove(item, wasPinned: isPinned(item.id))
      if let pinsStore, isPinned(item.id) {
        try pinsStore.remove(item.id)
        refreshPins()
      }
    }
  }
  @discardableResult func restoreDeleted(_ id: UUID) -> Bool {
    let entry = deletedItems.first { $0.id == id }
    let restored = attempt {
      let shelf = try requireStore()
      let item = try shelf.restoreDeleted(id)
      if entry?.wasPinned == true, let pinsStore {
        if !pinBarFull {
          do { try pinsStore.add(id: item.id, title: item.title) }
          catch { shelfNotice = "素材已恢复，未能恢复图钉。"+error.localizedDescription }
        } else {
          shelfNotice = "素材已恢复，图钉栏已满。"
        }
      }
      refreshPins()
    }
    return restored
  }

  var hasPendingBrowserImport: Bool {
    ChromeCaptureInbox(root: root).jobs().contains { job in
      let modified = try? job.directory.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      return modified.map { $0 > Date().addingTimeInterval(-300) } == true
        && (try? job.reply()) == nil
    }
  }

  static let importBatchLimit = 24
  static let importQueueLimit = 48
  func importLimitReason(count: Int) -> String? {
    guard count > 0 else { return "请选择要导入的素材" }
    guard count <= Self.importBatchLimit else {
      return "每次最多拖入 \(Self.importBatchLimit) 项。请分批拖入，或在灵感库点「导入素材…」选择更多文件。"
    }
    let remaining = Self.importQueueLimit - pendingImports
    guard remaining > 0 else { return "导入队列已满，请稍后重试" }
    return count > remaining ? "当前还可导入 \(remaining) 项，请分批导入或稍后重试" : nil
  }
  func canBeginImports(count: Int) -> Bool { importLimitReason(count: count) == nil }

  func webImportUnavailableReason(video: Bool) -> String? {
    guard mayWrite else { return libraryOperationActive ? "资料库操作进行中" : "资料库不可写" }
    if video, !webVideoImports.isEmpty { return "正在从网址导入视频" }
    if !video, !webImageImports.isEmpty { return "正在从网址导入图片" }
    return importLimitReason(count: 1)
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
    selectedFiles.stop()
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
    defer { refreshPins() }
    cancelPendingImports()
    let saved = attempt {
      try clipboardLibrary?.cancelAll()
      refreshClipboard()
      let shelf = try requireStore()
      for item in shelf.items { try shelf.remove(item, wasPinned: isPinned(item.id)) }
      if let pinsStore {
        try pinsStore.clear()
        refreshPins()
      }
    }
    if saved { shelfNotice = "素材已移入最近删除。" }
  }
  func url(for item: ShelfItem) -> URL? {
    guard item.onlineImage == nil else { return nil }
    return displayURL(for: item)
  }
  func displayURL(for item: ShelfItem) -> URL? {
    currentShelfItem(item).flatMap { store?.fileURL(for: $0) } ?? clipboardLibrary?.fileURL(for: item)
  }
  private func currentShelfItem(_ item: ShelfItem) -> ShelfItem? {
    guard let current = store?.item(withID: item.id), current.filename == item.filename else { return nil }
    return current
  }
  func applyImageContentTitles(_ titles: [UUID: String], replacingExisting: Bool = false) throws {
    guard !titles.isEmpty else { return }
    let shelf = try requireStore()
    try shelf.applyImageContentTitles(titles, replacingExisting: replacingExisting)
    publishNames(from: shelf, includesImages: true)
  }

  @discardableResult func renameMedia(_ item: ShelfItem, to draft: String) throws -> ShelfItem {
    guard mayWrite else { throw CocoaError(.fileWriteNoPermission) }
    let shelf = try requireStore()
    let kind = ShelfGalleryCategory.kind(of: item)
    guard kind.supportsTags else { throw ShelfError.staleItem }
    let renamed = try shelf.renameMedia(item, to: draft)
    publishNames(from: shelf, includesImages: kind == .images)
    return renamed
  }

  func applyPendingContentTitles(images: [UUID: String], videos: [UUID: String]) throws {
    guard !images.isEmpty || !videos.isEmpty else { return }
    let shelf = try requireStore()
    try shelf.applyPendingContentTitles(images: images, videos: videos)
    publishNames(from: shelf, includesImages: !images.isEmpty)
  }

  private func publishNames(from shelf: ShelfStore, includesImages: Bool) {
    guard items != shelf.items else { return }
    items = shelf.items
    guard includesImages else { return }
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
  func restoreContentTitle(_ previous: ShelfItem, replacing expected: ShelfItem) throws {
    let shelf = try requireStore()
    try shelf.restoreContentTitle(previous, replacing: expected)
    publishNames(from: shelf, includesImages: ShelfGalleryCategory.kind(of: previous) == .images)
  }
  func exportUnavailableReason(for item: ShelfItem) -> String? {
    guard mayWrite else { return libraryOperationActive ? "资料库操作进行中" : "资料库不可写" }
    guard let current = currentShelfItem(item), let source = store?.fileURL(for: current),
      FileManager.default.isReadableFile(atPath: source.path) else { return "无法读取素材文件" }
    return nil
  }

  func export(_ item: ShelfItem, move: Bool) {
    if item.onlineImage != nil {
      withLocalOriginal(item) { [weak self] saved in self?.export(saved, move: move) }
      return
    }
    if let reason = exportUnavailableReason(for: item) {
      error = reason
      return
    }
    presentingDialog = true
    defer { presentingDialog = false }
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSSavePanel()
    WorkbenchAppearance.apply(to: panel)
    let current = currentShelfItem(item) ?? item
    panel.nameFieldStringValue = current.title
    panel.title = move ? "导出并移出灵感库" : "导出副本"
    panel.prompt = move ? "导出并移出" : "导出"
    if move {
      panel.message = isPinned(item.id)
        ? "导出成功后，库内素材将移到「最近删除」并取消固定。"
        : "导出成功后，库内素材将移到「最近删除」。"
    }
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    _ = exportOwnedCopy(item, to: destination, move: move)
  }
  @discardableResult func exportOwnedCopy(_ item: ShelfItem, to destination: URL, move: Bool)
    -> Bool
  {
    let wasPinned = move && isPinned(item.id)
    let exported = attempt {
      let shelf = try requireStore()
      guard let item = currentShelfItem(item) else { throw ShelfError.staleItem }
      if move {
        try shelf.moveOwnedCopy(item, to: destination, wasPinned: wasPinned)
      } else {
        try shelf.exportCopy(item, to: destination)
      }
    }
    if wasPinned {
      // Refresh removes archived pins and hides them even when the pin index cannot be saved.
      refreshPins()
      if exported, pinsStore?.items.contains(where: { $0.id == item.id }) == true {
        shelfNotice = "文件已导出，素材已移到「最近删除」，图钉状态未能保存。"
      }
    }
    return exported
  }

  func open(_ url: URL) {
    guard ShortcutStore.isSupported(url) else {
      error = ShortcutError.unsupported.localizedDescription
      return
    }
    if !NSWorkspace.shared.open(url) { error = "无法打开该项目。" }
  }
  var recoveryWriteUnavailableReason: String? {
    if libraryOperationActive { return "资料库操作进行中，请稍后重试" }
    return mayWrite ? nil : "资料库不可写，无法移出待恢复的文件"
  }
  private func reconcileRecoveredCapture() {
    if let source = recoveryCaptureURL, !Self.isOwnedTemporaryCapture(source) {
      recoveryCaptureURL = nil
      if captureFeedback?.kind == .recovery { captureFeedback = nil }
      let record = root.appendingPathComponent("pending-capture.json")
      if mayWrite, let data = try? LocalStateIO.readIfPresent(record, maxBytes: 16_384),
        (try? JSONDecoder().decode(URL.self, from: data)) == source
      {
        try? FileManager.default.removeItem(at: record)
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
    reconcileRecoveredCapture()
    guard let source = recoveryCaptureURL else {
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
    reconcileRecoveredCapture()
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
    if latestCaptureID != nil { imageSaveReceipt = nil }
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
      // Keep the warning about saving before quitting if the recovery record couldn't be written.
      captureProblem(.recovery, captureNotice ?? "请先另存上一张截图。", revealShelf: revealShelf)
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
        if saved != nil {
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
