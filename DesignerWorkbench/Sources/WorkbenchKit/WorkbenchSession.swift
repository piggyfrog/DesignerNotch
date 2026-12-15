import AppKit
import Combine
import IslandCore

/// Shared state between a host notch shell and the workbench.
@MainActor public final class WorkbenchSession: ObservableObject {
  public let terminal = EmbeddedTerminalSession()
  public let imagePrompts: ImagePromptCoordinator
  public var onRequestLibrarySwitch: ((URL) -> Void)?
  lazy var libraryManagement = LibraryManagement(model: model, prompts: imagePrompts, folders: inspirationFolders,
    terminal: terminal) { [weak self] root in
    self?.onRequestLibrarySwitch?(root)
  }
  public var canSwitchLibrary: Bool {
    model.mayWrite && !isScreenInteracting && !isImporting && !imagePrompts.isBusy
      && !terminal.hasLiveSession && !model.presentingDialog && model.previewingImage == nil && !model.hasPendingBrowserImport
  }
  public var libraryReady: Bool {
    model.mayWrite && model.store != nil && inspirationFolders.readable
      && model.clipboardLibrary != nil
  }
  public func openLibraryManagement() {
    openInspirationLibrary()
    libraryManagement.showing = true
  }
  public func reportLibrarySwitchError(_ message: String) { libraryManagement.reportSwitchFailure(message) }
  public static func selectLibraryLocation(_ root: URL) throws {
    try LibraryLocation.select(root)
  }
  let model: WorkbenchModel
  let inspirationFolders: InspirationFolders
  private let lease: DirectoryLease?
  @Published public private(set) var isCapturing = false
  @Published public private(set) var screenshotAction = ScreenshotFeedback.Action.capture
  @Published public private(set) var captureFeedback: ScreenshotFeedback?
  @Published public private(set) var isSampling = false
  @Published public private(set) var isScreenInteracting = false
  @Published public private(set) var recentColors: [PickedColor] = []
  @Published public private(set) var colorNotice: String?
  public var colorHistoryAvailable: Bool { model.colorStore != nil }
  public var colorSamplingUnavailableReason: String? {
    if isPresentingDialog { return "请先关闭当前对话框" }
    return model.colorSamplingUnavailableReason
  }
  @Published public private(set) var isImporting = false
  @Published public private(set) var isPresentingDialog = false
  @Published public private(set) var clipboardPasteAvailable = false
  @Published public private(set) var clipboardPasteOfferRevision: Int?
  @Published public private(set) var itemCount = 0
  @Published public private(set) var selectedTab = 1
  @Published public private(set) var pinnedImageCount = 0
  @Published public private(set) var referenceRestoreCount = 0
  @Published public private(set) var referenceOpenCount = 0
  @Published public private(set) var pinRequestRevision: UInt64 = 0
  public var isDraggingPinnedImage: Bool { model.activePinDrag != nil }
  private var lockObservers: [NSObjectProtocol] = []
  private var screenObserver: NSObjectProtocol?
  private var subscriptions = Set<AnyCancellable>()
  private var inspirationLibrary: InspirationLibraryWindow?
  private var chromeCapture: ChromeCaptureImport?

  public init(root: URL) {
    let obtainedLease = try? DirectoryLease(root: root)
    lease = obtainedLease
    model = WorkbenchModel(
      root: root, storageWritable: obtainedLease != nil,
      writeAccess: { obtainedLease?.isValid == true })
    inspirationFolders = InspirationFolders(model: model)
    imagePrompts = ImagePromptCoordinator(
      model: model, root: root.appendingPathComponent("LocalModels"),
      writeAccess: { [weak model] in
        obtainedLease?.isValid == true && model?.libraryOperationActive == false
      })
    model.prepareReferenceWindows()
    imagePrompts.$imageTags.sink { [weak model] tags in
      model?.referenceCoordinator?.updateImageTags(tags)
    }.store(in: &subscriptions)
    let center = DistributedNotificationCenter.default()
    for (name, hidden) in [
      ("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false),
    ] {
      lockObservers.append(
        center.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) {
          [weak self] _ in
          Task { @MainActor [weak self] in self?.setReferenceWindowsHidden(hidden) }
        })
    }
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.referenceScreensChanged() }
    }
    if obtainedLease == nil { model.error = "数据目录不可写。请检查目录或退出另一实例。" }
    model.$clipboardPasteAvailable.assign(to: &$clipboardPasteAvailable)
    model.$clipboardPasteOfferRevision.assign(to: &$clipboardPasteOfferRevision)
    model.$items.map(\.count).assign(to: &$itemCount)
    model.$selectedTab.assign(to: &$selectedTab)
    model.$pinnedImages.map(\.count).assign(to: &$pinnedImageCount)
    model.$referenceRestoreCount.assign(to: &$referenceRestoreCount)
    model.$referenceOpenCount.assign(to: &$referenceOpenCount)
    model.$pinRequestRevision.assign(to: &$pinRequestRevision)
    model.$pendingImports.combineLatest(model.$libraryOperationActive)
      .map { $0 > 0 || $1 }.assign(to: &$isImporting)
    model.$capturing.assign(to: &$isCapturing)
    model.$recoveryCaptureURL.combineLatest(model.$captureRecoveryBlocked)
      .map { ScreenshotFeedback.Action(recoveryURL: $0, blocked: $1) }
      .removeDuplicates().assign(to: &$screenshotAction)
    model.$captureFeedback.assign(to: &$captureFeedback)
    model.$sampling.assign(to: &$isSampling)
    model.$recentColors.assign(to: &$recentColors)
    model.$colorNotice.assign(to: &$colorNotice)
    Publishers.CombineLatest(model.$capturing, model.$sampling).map { $0 || $1 }.assign(
      to: &$isScreenInteracting)
    Publishers.CombineLatest4(
      model.$presentingDialog, model.$confirmingClear, model.$error, model.$previewingImage
    )
    .map { $0 || $1 || $2 != nil || $3 != nil }
    .combineLatest(terminal.$confirmingClose, imagePrompts.$showing).map { $0 || $1 || $2 }
    .combineLatest(imagePrompts.$editingTagsFor).map { $0 || $1 != nil }.assign(
      to: &$isPresentingDialog)
  }
  public static var acceptedDropTypes: [String] { WorkbenchDropReceiver.types }
  public func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
    acceptDrop(providers, pinImages: false)
  }
  public func acceptDrop(_ providers: [NSItemProvider], pinImages: Bool) -> Bool {
    WorkbenchDropReceiver.accept(providers, model: model, pinImages: pinImages)
  }
  public func restoreReferenceWindows() { model.restoreReferenceWindows() }
  @discardableResult public func closeAllReferenceWindows() -> Bool {
    model.referenceCoordinator?.closeAllOpenWindows() == true
  }
  @discardableResult public func clearPinnedImages() -> Bool {
    model.clearPinnedImages()
  }
  public var clearPinnedImagesHelp: String {
    if pinnedImageCount == 0 { return "暂无固定图片" }
    if isImporting { return "请等待导入完成" }
    let pending = model.latestClipboardCountdown != nil
    let retry = model.clipboardRetryCount > 0
    if pending && retry { return "同时取消入库和重试，保留剪贴板副本" }
    if pending { return "同时取消尚未完成的入库，保留剪贴板副本" }
    if retry { return "同时结束入库重试，保留剪贴板副本" }
    return "保留灵感库素材和剪贴板副本"
  }
  public func setReferenceWindowsConcealed(_ concealed: Bool) {
    model.setReferenceWindowsConcealed(concealed)
  }
  public func setReferenceWindowsHidden(_ hidden: Bool) {
    model.setReferenceWindowsHidden(hidden)
    if hidden {
      model.cancelColorSample()
      model.cancelCapture()
    }
  }
  public func referenceScreensChanged() {
    model.referenceCoordinator?.screensChanged()
    model.cancelPinDrag()
  }
  public func refreshImageViews() { model.refreshImageViews() }
  public func selectTab(_ index: Int) {
    guard [1, 3, 4].contains(index), !isPresentingDialog else { return }
    model.selectedTab = index
  }
  public func stashClipboard() { _ = model.importClipboard() }
  public func showShelf() { model.selectedTab = 1 }
  public func openInspirationLibrary() {
    guard !isScreenInteracting, !model.presentingDialog, !model.confirmingClear,
      model.previewingImage == nil, imagePrompts.editingTagsFor == nil, !terminal.confirmingClose,
      !imagePrompts.showing || imagePrompts.editingInLibraryWindow
    else { return }
    if inspirationLibrary == nil { inspirationLibrary = InspirationLibraryWindow(session: self) }
    inspirationLibrary?.bringToFront()
  }
  public func openTerminal() {
    guard !isScreenInteracting, !isPresentingDialog, !isImporting else { return }
    terminal.open()
  }
  public func startClipboardServices() { model.startClipboardServices() }
  public func startChromeCapture() {
    if chromeCapture == nil { chromeCapture = ChromeCaptureImport(model: model, folders: inspirationFolders, prompts: imagePrompts) }
    chromeCapture?.start()
  }
  public func shutdown() {
    libraryManagement.cancel()
    inspirationLibrary?.close()
    inspirationLibrary?.window?.contentView = nil
    inspirationLibrary = nil
    chromeCapture?.stop()
    chromeCapture = nil
    model.stopClipboardServices()
    model.stopOnlineJobs()
    imagePrompts.shutdown()
    terminal.end()
    for observer in lockObservers {
      DistributedNotificationCenter.default().removeObserver(observer)
    }
    lockObservers.removeAll()
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    screenObserver = nil
    model.cancelPinDrag()
    model.referenceCoordinator?.shutdown()
    model.cancelPendingImports()
    model.cancelCapture()
    model.cancelColorSample()
    lease?.release()
  }
  public func pickColor() {
    guard !isPresentingDialog else { return }
    model.pickColor()
  }
  @discardableResult public func copyColor(_ color: PickedColor, showNotice: Bool = true) -> Bool {
    model.copyColor(color, showNotice: showNotice)
  }
  public func cancelColorSample() { model.cancelColorSample() }
  public func cancelScreenshot() { model.cancelCapture() }
  public func startScreenshot(revealShelf: Bool = true) { model.screenshot(revealShelf: revealShelf) }
  public func dismissCaptureFeedback() { model.captureFeedback = nil }
  public func saveRecoveredScreenshot() { model.saveRecoveredCapture(revealShelf: false) }
  /// Call from an explicit user action. Returns whether this process can capture now.
  @discardableResult public func requestCapturePermission() -> Bool { model.requestCapturePermission() }
  @discardableResult public func openScreenRecordingSettings() -> Bool {
    if let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),
      NSWorkspace.shared.open(pane)
    { return true }
    return NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
  }
  public func importFiles(_ urls: [URL]) { for url in urls { model.importFile(url) } }
  public static func validateSelectedLibrary(bundle: Bundle = .main) throws {
    if ProcessInfo.processInfo.environment["DESIGNER_ISLAND_DATA_ROOT"] == nil,
      bundle.object(forInfoDictionaryKey: "DesignerIslandDataRoot") == nil {
      _ = try LibraryLocation.selected()
    }
  }
  public static func dataRoot(bundle: Bundle = .main) -> URL {
    ProcessInfo.processInfo.environment["DESIGNER_ISLAND_DATA_ROOT"].map {
      URL(fileURLWithPath: $0)
    }
      ?? (bundle.object(forInfoDictionaryKey: "DesignerIslandDataRoot") as? String).map {
        URL(fileURLWithPath: $0)
      }
      ?? (try? LibraryLocation.selected())
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/DesignerIsland")
  }
}
