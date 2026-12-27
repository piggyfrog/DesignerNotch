import AppKit
import Combine
import IslandCore
import QuartzCore
import SwiftUI
import WorkbenchKit

@main enum DesignerNotchApp {
  @MainActor static func main() {
    let app = NSApplication.shared
    let delegate = DesignerNotchDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}

@MainActor
final class DesignerNotchDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  private var panel: DesignerNotchPanel?
  private var statusItem: NSStatusItem?
  private var observers: [NSObjectProtocol] = []
  private var session: WorkbenchSession?
  private let updates = AppUpdateController()
  private var updatePanel: AppUpdatePanel?
  private var guidePanel: GuidePanel?
  private var openedAt: TimeInterval?
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    WorkbenchAppearance.apply(to: NSApp)
    WorkbenchApplicationSupport.installEditingMenu(applicationName: "设计岛")
    let library = WorkbenchSession.initialLibrary()
    let needsGuide = GuideLaunch.prepare(root: library.root)
    let session = WorkbenchSession(root: library.root, createIfMissing: library.createIfMissing)
    self.session = session
    configureLibraryActions(in: session)
    NSApp.mainMenu?.items.first?.submenu?.insertItem(
      withTitle: "打开灵感库窗口", action: #selector(openShelf), keyEquivalent: "l", at: 0).target = self
    if let main = NSApp.mainMenu {
      let help = GuideLaunch.helpMenu(target: self, action: #selector(showGuide))
      main.addItem(withTitle: help.title, action: nil, keyEquivalent: "").submenu = help
      NSApp.helpMenu = help
    }
    panel = DesignerNotchPanel(session: session)
    session.startClipboardServices()
    session.startChromeCapture()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image = WorkbenchApplicationSupport.statusBarIcon()
    let menu = NSMenu()
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let identity = NSMenuItem(
      title: version.map { "设计岛 \($0)" } ?? "设计岛", action: nil, keyEquivalent: "")
    identity.isEnabled = false
    menu.addItem(identity)
    menu.addItem(.separator())
    menu.addItem(withTitle: "完全收起设计岛", action: #selector(toggleFold), keyEquivalent: "")
    menu.addItem(withTitle: "完全隐藏（从菜单恢复）", action: #selector(hideIsland), keyEquivalent: "")
    menu.addItem(withTitle: "打开工作台", action: #selector(openWorkbench), keyEquivalent: "")
    menu.addItem(withTitle: "打开灵感库窗口", action: #selector(openShelf), keyEquivalent: "")
    menu.addItem(withTitle: "资料库管理…", action: #selector(openLibraryManagement), keyEquivalent: "")
    menu.addItem(withTitle: "剪贴板库", action: #selector(openClipboardLibrary), keyEquivalent: "")
    menu.addItem(withTitle: "打开内嵌终端", action: #selector(openTerminal), keyEquivalent: "")
    menu.addItem(withTitle: "恢复上次参考窗", action: #selector(restoreReferences), keyEquivalent: "")
    menu.addItem(withTitle: "音乐播放卡", action: #selector(openMusicCard), keyEquivalent: "")
    menu.addItem(withTitle: "为当前歌曲导入 LRC…", action: #selector(importMusicLyrics), keyEquivalent: "")
    menu.addItem(withTitle: "区域截图", action: #selector(capture), keyEquivalent: "")
    menu.addItem(withTitle: "截屏权限…", action: #selector(showCapturePermission), keyEquivalent: "")
    menu.addItem(withTitle: "取色", action: #selector(pickColor), keyEquivalent: "")
    menu.addItem(withTitle: "显示／隐藏固定图条", action: #selector(toggleStrip), keyEquivalent: "")
    menu.addItem(.separator())
    menu.addItem(withTitle: "使用指南…", action: #selector(showGuide), keyEquivalent: "")
    menu.addItem(withTitle: "检查更新…", action: #selector(checkUpdates), keyEquivalent: "")
    menu.addItem(withTitle: "自动检查更新", action: #selector(toggleUpdates), keyEquivalent: "")
      .toolTip = "每天从 GitHub 检查设计岛新版本和 Chrome 扩展上架状态"
    menu.addItem(.separator())
    menu.addItem(withTitle: "退出设计岛", action: #selector(quit), keyEquivalent: "q")
    for entry in menu.items { entry.target = self }
    item.menu = menu
    statusItem = item
    let center = DistributedNotificationCenter.default()
    observers.append(
      center.addObserver(
        forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in self?.panel?.hideForLock() }
      })
    observers.append(
      center.addObserver(
        forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in self?.panel?.restoreAfterLock() }
      })
    panel?.show()
    if library.reconnectPrevious {
      session.openLibraryManagement(reconnectPrevious: true)
    } else if needsGuide && session.libraryReady {
      showGuide()
    }
    updates.onPage = { [weak self] page in self?.showUpdate(page) }
    updates.onCheckFinished = { [weak self] in self?.presentUpdatesIfOpening() }
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
      name: NSWindow.didBecomeKeyNotification, object: nil)
    updates.start()
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    session?.refreshImageViews()
    updates.checkIfDue()
    windowBecameKey(notification)
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    // A visible notch panel doesn't mean a normal window is on screen.
    // An explicit second launch should bring back the same guide or library.
    guard let session, panel?.canConceal == true, sender.modalWindow == nil,
      updatePanel?.isVisible != true, !sender.windows.contains(where: { $0.attachedSheet != nil })
    else { return true }
    if guidePanel != nil || (session.libraryReady && GuideLaunch.pending()) {
      showGuide()
    } else {
      openShelf()
    }
    return false
  }
  @objc private func windowBecameKey(_ notification: Notification) {
    openedAt = ProcessInfo.processInfo.systemUptime
    // Let AppKit finish making the new window key and attaching any sheets.
    Task { @MainActor [weak self] in self?.presentUpdatesIfOpening() }
  }
  private func presentUpdatesIfOpening() {
    guard guidePanel == nil, let openedAt, ProcessInfo.processInfo.systemUptime - openedAt < 3,
      NSApp.isActive, NSApp.modalWindow == nil, let key = NSApp.keyWindow,
      key.attachedSheet == nil, !(key.firstResponder is NSTextView),
      let panel, panel.canConceal, let session, session.libraryReady,
      key.identifier?.rawValue == "inspiration-library"
        || (key === panel && panel.expanded && !panel.isConcealed && session.selectedTab != 3)
    else { return }
    updates.presentPending()
  }
  private func showUpdate(_ page: AppUpdatePage?) {
    guard let page else {
      updatePanel?.orderOut(nil)
      updatePanel = nil
      return
    }
    if updatePanel == nil {
      updatePanel = AppUpdatePanel { [weak self] action in self?.updates.perform(action) }
    }
    updatePanel?.show(page)
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let session, session.terminal.hasLiveSession else { return .terminateNow }
    guard !session.isPresentingDialog, !session.isScreenInteracting else { return .terminateCancel }
    if session.terminal.phase == .ending {
      session.terminal.end { sender.reply(toApplicationShouldTerminate: true) }
      return .terminateLater
    }
    let alert = NSAlert()
    alert.messageText = "结束终端会话并退出？"
    alert.informativeText = "正在运行的程序可能被中断。"
    alert.addButton(withTitle: "结束并退出")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
    session.terminal.end { sender.reply(toApplicationShouldTerminate: true) }
    return .terminateLater
  }
  func applicationWillTerminate(_ notification: Notification) {
    NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
    updates.stop()
    updatePanel?.orderOut(nil)
    guidePanel?.orderOut(nil)
    panel?.prepareForTermination()
    session?.shutdown()
    for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
  }
  private func configureLibraryActions(in session: WorkbenchSession) {
    session.onRequestLibrarySwitch = { [weak self] root in self?.switchLibrary(to: root) }
    session.onRequestGuide = { [weak self] in self?.presentGuide($0) }
  }

  private func switchLibrary(to root: URL) {
    guard let current = session, current.canSwitchLibrary else {
      session?.reportLibrarySwitchError("请先完成正在进行的操作，再切换资料库。")
      return
    }
    if current.isUsingLibrary(root) { return }
    let replacement = WorkbenchSession(root: root, createIfMissing: false)
    guard replacement.libraryReady else {
      replacement.shutdown()
      current.reportLibrarySwitchError("目标资料库不可写、正在使用或记录不完整。")
      return
    }
    do {
      try WorkbenchSession.selectLibraryLocation(root)
    } catch {
      replacement.shutdown()
      current.reportLibrarySwitchError("无法保存资料库位置。\(error.localizedDescription)")
      return
    }
    replacement.rememberPreviousLibrary(current)
    panel?.prepareForTermination()
    current.shutdown()
    panel?.closeLibraryWindows()
    panel = nil
    session = replacement
    configureLibraryActions(in: replacement)
    panel = DesignerNotchPanel(session: replacement)
    replacement.startClipboardServices()
    replacement.startChromeCapture()
    panel?.show()
    replacement.openInspirationLibrary()
  }

  @objc private func openLibraryManagement() { session?.openLibraryManagement() }
  @objc private func openMusicCard() { _ = panel?.openMusicCard() }
  @objc private func importMusicLyrics() { panel?.music.chooseTimedLyrics() }
  @objc private func openTerminal() { panel?.openEmbeddedTerminal() }
  @objc private func openWorkbench() {
    panel?.restoreVisibility()
    if session?.selectedTab == 3 { panel?.selectFunction(1) } else { panel?.expand(pinned: false) }
  }
  @objc private func openShelf() {
    if panel?.expanded == true { panel?.collapse() }
    session?.openInspirationLibrary()
  }
  @objc private func openClipboardLibrary() { panel?.restoreVisibility(); panel?.selectFunction(4) }
  @objc private func toggleFold() { _ = panel?.toggleFullyFolded() }
  @objc private func hideIsland() { panel?.temporarilyHide() }
  @objc private func showGuide() { presentGuide(.overview) }
  private func presentGuide(_ destination: WorkbenchSession.GuideDestination) {
    guard canShowGuide else { return }
    if guidePanel == nil {
      guidePanel = GuidePanel(
        onClose: { [weak self] in self?.guidePanel = nil },
        libraryIssue: { [weak self] in GuideLaunch.handoffIssue(in: self?.session, application: NSApp) },
        openLibrary: { [weak self] in self?.openShelf() })
    }
    if destination == .importHelp { guidePanel?.showImportHelp() }
    guidePanel?.place(on: GuideLaunch.targetScreen(in: NSApp))
    NSApp.activate(ignoringOtherApps: true)
    guidePanel?.makeKeyAndOrderFront(nil)
    if guidePanel?.isVisible == true { GuideLaunch.didPresent() }
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) {
    guard let guidePanel, guidePanel.isVisible else { return }
    guidePanel.place(on: guidePanel.screen ?? GuideLaunch.targetScreen(in: NSApp))
  }
  private var canShowGuide: Bool {
    GuideLaunch.canPresent(in: session, application: NSApp)
  }
  @objc private func checkUpdates() { updates.checkNow() }
  @objc private func toggleUpdates() { updates.setAutomatic(!updates.automatic) }
  @objc private func restoreReferences() {
    panel?.restoreVisibility()
    session?.restoreReferenceWindows()
  }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(toggleUpdates) {
      menuItem.state = updates.automatic ? .on : .off
      return true
    }
    if menuItem.action == #selector(showGuide) {
      return canShowGuide
    }
    if menuItem.action == #selector(checkUpdates) {
      return panel?.canConceal == true && NSApp.modalWindow == nil
    }
    if menuItem.action == #selector(pickColor) {
      menuItem.toolTip = colorPickerIssue ?? "取色并保存到最近颜色"
      return colorPickerIssue == nil
    }
    if menuItem.action == #selector(capture) {
      guard let session else { return false }
      menuItem.title = session.screenshotAction.rawValue
      return !session.isScreenInteracting && !session.isPresentingDialog && !session.isImporting
    }
    if menuItem.action == #selector(importMusicLyrics) {
      return panel?.music.canImportLyrics == true && panel?.canConceal == true
    }
    if menuItem.action == #selector(openTerminal) {
      return session.map {
        !$0.isScreenInteracting && !$0.isPresentingDialog && !$0.isImporting
          && $0.terminal.phase != .ending
      } ?? false
    }
    if menuItem.action == #selector(toggleFold) {
      menuItem.title = panel?.isFullyCollapsed == true ? "展开设计岛" : "完全收起设计岛"
      return panel?.canToggleVisibility == true
    }
    if menuItem.action == #selector(hideIsland) { return panel?.canConceal == true }
    if menuItem.action == #selector(restoreReferences) {
      return (session?.referenceRestoreCount ?? 0) > 0
    }
    return true
  }
  private var colorPickerIssue: String? {
    guard let session, let panel else { return "设计岛尚未就绪" }
    if panel.music.choosingLyrics { return "正在选择歌词文件" }
    if let issue = session.colorSamplingUnavailableReason { return issue }
    return panel.canConceal && NSApp.modalWindow == nil ? nil : "请先完成当前操作"
  }
  @objc private func pickColor() {
    guard colorPickerIssue == nil else { return }
    panel?.expand(pinned: false, activate: false)
    session?.pickColor()
  }
  @objc private func capture() {
    panel?.restoreVisibility()
    session?.startScreenshot(revealShelf: false)
  }
  @objc private func showCapturePermission() { panel?.showCapturePermission() }
  @objc private func toggleStrip() { panel?.togglePinStrip() }
  @objc private func quit() { NSApp.terminate(nil) }
}

/// Uses the upstream panel's window level, collection behavior and transparency.
/// This subclass deliberately allows keyboard focus for notes, unlike the media-only original.
@MainActor final class DesignerNotchPanel: BoringNotchWindow, ObservableObject {
  @Published private(set) var interaction: IslandInteractionState
  var expanded: Bool { interaction.mode == .expanded }
  var pinStripVisible: Bool { presentation.showsPinStrip || interaction.compactPinsVisible }
  var musicCardShown: Bool { interaction.mode.isMusic }
  var compactMusicShown: Bool { interaction.mode == .musicCompact }
  let music = AppleMusicMonitor()
  var pinned = false // Legacy snapshot compatibility; idle transitions no longer have a sticky override.
  var isFullyCollapsed: Bool { interaction.mode == .closed || isConcealed }
  var presentation: NotchPresentation {
    switch interaction.mode {
    case .closed: .compact
    case .strip: .pinnedStrip
    case .expanded: .expanded
    case .music: .musicCard
    case .musicCompact: .musicCompact
    }
  }
  @Published private(set) var layout: NotchLayout
  @Published private(set) var visual: IslandVisualState
  @Published private(set) var expandedToolbarLayout: NotchLayout?
  private var visualTarget: IslandVisualState
  private var motionTask: Task<Void, Never>?
  private var hoverMotionLink: CADisplayLink?
  private var isAnimating: Bool { motionTask != nil || hoverMotionLink != nil }
  private var outlinePanel: BoringNotchWindow?
  private var outlineView: IslandOutlineView?
  private var requestedOutlineFrame: CGRect?
  var retainsExpandedContent: Bool { visual.mainOpacity > 0 || visualTarget.mainOpacity > 0 }
  var toolbarReservesMusicSlot: Bool { (expandedToolbarLayout ?? layout).canFitMusicBesideEyedropper }
  var musicToolbarInset: CGFloat { toolbarReservesMusicSlot ? layout.musicActionSpacing * visual.toolsOpacity : 0 }
  let session: WorkbenchSession
  private var hoverTask: Task<Void, Never>?
  private var hoverRevision: UInt64 = 0
  private var lastRevealedClipboardOffer: Int?
  private var pointerTimer: Timer?
  private var localMouseMonitor: Any?
  private var globalMouseMonitor: Any?
  private var subscriptions = Set<AnyCancellable>()
  private var locked = false
  private var menuTracking = false
  @Published private(set) var visibility = IslandVisibilityState()
  var isConcealed: Bool { visibility.isConcealed }
  var canConceal: Bool {
    !locked && !session.isScreenInteracting && !session.isPresentingDialog && !session.isImporting
      && !session.isDraggingPinnedImage && !music.choosingLyrics
  }
  var canToggleVisibility: Bool {
    isConcealed ? !locked && !session.isScreenInteracting : canConceal
  }
  private var displays: NotchDisplaySet
  private var activeDisplayID: CGDirectDisplayID?
  private var togglePanels: [CGDirectDisplayID: BoringNotchWindow] = [:]
  private var activeTogglePanel: BoringNotchWindow? { activeDisplayID.flatMap { togglePanels[$0] } }
  private var colorHistoryPanel: BoringNotchWindow?
  private var captureFeedbackPanel: NSPanel?
  private var colorHistoryTask: Task<Void, Never>?
  private var displayGeneration = UUID()
  private var toolbarPanels: [BoringNotchWindow] = []
  private var stripActionPanels: [BoringNotchWindow] = []
  private var canToggleStripActions: Bool {
    (presentation == .pinnedStrip || interaction.compactPinsVisible) && canConceal && !isConcealed
  }

  init(session: WorkbenchSession) {
    let configuration = NotchDisplaySet.current()
    displays = configuration
    let preferred = configuration.preferredDisplay(retaining: nil)
    activeDisplayID = preferred?.id
    let initialLayout = preferred?.layout ?? NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1440, height: 900),
      visible: CGRect(x: 0, y: 0, width: 1440, height: 875), safeTop: 0, hardwareWidth: 0)
    self.session = session
    interaction = IslandInteractionState(hasImages: session.pinnedImageCount > 0)
    layout = initialLayout
    let folded = IslandVisualState(layout: initialLayout, presentation: .compact,
      pinnedCount: session.pinnedImageCount, toolbarShown: false, actionsShown: false,
      showsBlackEntry: preferred?.showsBlackNotch == true)
    visual = folded
    visualTarget = folded
    super.init(
      contentRect: initialLayout.frame(expanded: false),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    WorkbenchAppearance.apply(to: self)
    title = "设计岛"
    let paintFrame = initialLayout.outlinePaintFrame
    let surface = BoringNotchWindow(
      contentRect: paintFrame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    requestedOutlineFrame = paintFrame
    surface.level = NSWindow.Level(rawValue: level.rawValue - 1)
    surface.ignoresMouseEvents = true
    surface.setAccessibilityElement(false)
    let paint = IslandOutlineView()
    outlineView = paint
    surface.contentView = paint
    outlinePanel = surface
    let hosting = PromiseAwareHostingView(
      rootView: DesignerNotchRoot(panel: self, session: session))
    // The body follows the painted frame during animation, even when its contents need more room.
    hosting.sizingOptions = []
    hosting.workbenchSession = session
    hosting.pinsDroppedImages = true
    hosting.acceptsChromeNotchDrag = true
    hosting.didAcceptPromise = { [weak self] in self?.revealForDrop() }
    hosting.didEnterExternalDrag = { [weak self] in self?.revealForDrop() }
    contentView = hosting
    do {
      let wing = BoringNotchWindow(
        contentRect: initialLayout.toolbarWindowFrame,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      WorkbenchAppearance.apply(to: wing)
      wing.title = "设计岛 · 刘海功能栏"
      let wingHosting = PromiseAwareHostingView(
        rootView: NotchUnifiedToolbar(panel: self, session: session))
      wingHosting.workbenchSession = session
      wingHosting.pinsDroppedImages = true
      wingHosting.acceptsChromeNotchDrag = true
      wingHosting.didAcceptPromise = { [weak self] in self?.revealForDrop() }
      wingHosting.didEnterExternalDrag = { [weak self] in self?.revealForDrop() }
      wing.contentView = wingHosting
      toolbarPanels.append(wing)
    }
    refreshTogglePanels()
    for left in [true, false] {
      let tools = BoringNotchWindow(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      WorkbenchAppearance.apply(to: tools)
      tools.title = left ? "设计岛 · 图片栏左侧工具" : "设计岛 · 图片栏右侧工具"
      tools.contentView = NSHostingView(rootView: NotchStripActions(
        panel: self, session: session, prompts: session.imagePrompts, left: left))
      stripActionPanels.append(tools)
    }
    installOutsideClickMonitoring()
    let history = BoringNotchWindow(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    WorkbenchAppearance.apply(to: history)
    history.title = "设计岛 · 最近颜色"
    history.hasShadow = true
    history.contentView = NSHostingView(
      rootView: RecentColorHistoryView(
        session: session,
        hover: { [weak self] in self?.colorHistoryHover($0) },
        close: { [weak self] in self?.hideColorHistory() }))
    colorHistoryPanel = history
    pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in self?.reconcilePointer() }
    }
    music.$state.map(\.playback).removeDuplicates()
      .combineLatest(music.$commandFailed.removeDuplicates()).dropFirst().sink { [weak self] _ in
        Task { @MainActor [weak self] in self?.updateFrame(animated: true) }
      }.store(in: &subscriptions)
    session.$isPresentingDialog.combineLatest(music.$choosingLyrics)
      .map { $0 || $1 }.removeDuplicates().filter { $0 }.sink { [weak self] _ in
        self?.suspendHover()
      }.store(in: &subscriptions)
    session.$clipboardPasteOfferRevision.removeDuplicates().sink { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.revealClipboardOfferIfNeeded()
      }
    }.store(in: &subscriptions)
    session.$captureFeedback.compactMap { $0 }.sink { [weak self] feedback in
      Task { @MainActor [weak self] in self?.presentCaptureFeedback(feedback) }
    }.store(in: &subscriptions)
    session.$recentColors.sink { [weak self] colors in
      Task { @MainActor [weak self] in
        guard let self, self.session.recentColors == colors else { return }
        self.layout.showsRecentColor = !colors.isEmpty
        self.updateFrame(animated: false)
      }
    }.store(in: &subscriptions)
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(displayAccessibilityChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(menuBegan),
      name: NSMenu.didBeginTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(menuEnded),
      name: NSMenu.didEndTrackingNotification, object: nil)
    session.$selectedTab.dropFirst().removeDuplicates().sink { [weak self] tab in
      Task { @MainActor [weak self] in
        guard let self, self.session.selectedTab == tab else { return }
        self.updateFrame(animated: true)
      }
    }.store(in: &subscriptions)
    session.$pinRequestRevision.dropFirst().sink { [weak self] revision in
      Task { @MainActor [weak self] in
        guard let self, self.session.pinRequestRevision == revision,
          self.session.pinnedImageCount > 0, !self.isConcealed,
          self.interaction.mode != .closed
        else { return }
        self.interaction.imageAdded(hasImages: self.session.pinnedImageCount > 0)
        self.updateFrame(animated: true)
      }
    }.store(in: &subscriptions)
    session.$pinnedImageCount.dropFirst().removeDuplicates().sink { [weak self] count in
      Task { @MainActor [weak self] in
        guard let self, self.session.pinnedImageCount == count else { return }
        self.interaction.hasImages = count > 0
        self.updateFrame(animated: true)
      }
    }.store(in: &subscriptions)
    session.$isScreenInteracting.dropFirst().removeDuplicates().sink { [weak self] value in
      guard let self else { return }
      let generation = self.displayGeneration
      // @Published emits in willSet; sync windows after the wrapped value is committed.
      Task { @MainActor [weak self] in
        guard let self, self.displayGeneration == generation,
          self.session.isScreenInteracting == value
        else { return }
        self.hoverTask?.cancel(); self.hoverTask = nil
        self.interaction.cancelExit()
        if value {
          self.closeCaptureFeedback()
          self.cancelToggleClicks()
        }
        // Capture completion returns to the previous presentation, without expanding it.
        self.updateFrame(animated: false)
      }
    }.store(in: &subscriptions)
  }
  override var canBecomeKey: Bool { expanded }

  private func refreshTogglePanels() {
    let connected = Set(displays.displays.map(\.id))
    for id in togglePanels.keys.filter({ !connected.contains($0) }) {
      if let panel = togglePanels.removeValue(forKey: id) {
        (panel.contentView as? NotchToggleHandle)?.cancelPendingClick()
        panel.orderOut(nil)
      }
    }

    for display in displays.displays {
      let panel = togglePanels[display.id] ?? makeTogglePanel(for: display)
      let frame = display.layout.toggleHandleFrame
      if panel.frame != frame { panel.setFrame(frame, display: true) }
      panel.title = display.showsBlackNotch ? "设计岛入口" : "刘海控制"
      (panel.contentView as? NotchToggleHandle)?.showsBlackNotch = display.showsBlackNotch
      togglePanels[display.id] = panel
    }
  }

  private func makeTogglePanel(for display: NotchDisplay) -> BoringNotchWindow {
    let id = display.id
    let trigger = BoringNotchWindow(
      contentRect: display.layout.toggleHandleFrame,
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    WorkbenchAppearance.apply(to: trigger)
    trigger.identifier = NSUserInterfaceItemIdentifier("designer-notch-entry-\(id)")
    trigger.hidesOnDeactivate = false
    let handle = NotchToggleHandle { [weak self] in
      guard let self, self.selectDisplay(id) else { return false }
      if self.isVirtualDisplay(id), self.presentation == .pinnedStrip, self.canConceal {
        self.expand(pinned: false)
        return true
      }
      return self.toggleFullyFolded()
    }
    handle.hoverChanged = { [weak self] hovering in
      guard let self else { return }
      if hovering {
        guard self.selectDisplay(id) else { return }
      } else if self.activeDisplayID != id {
        return
      }
      self.hover(hovering)
    }
    handle.canSingleClick = { [weak self] in
      guard let self else { return false }
      return self.canToggleStripActions || self.canOpenVirtualStrip(id)
    }
    handle.singleClick = { [weak self] in
      guard let self, self.selectDisplay(id) else { return false }
      if self.canOpenVirtualStrip(id) {
        self.togglePinStrip()
        return true
      }
      return self.toggleStripActions()
    }
    handle.musicCard = { [weak self] in
      guard let self, self.selectDisplay(id) else { return false }
      return self.openMusicCard()
    }
    handle.workbenchSession = session
    handle.dropEntered = { [weak self] in
      guard let self, self.selectDisplay(id) else { return }
      self.restoreVisibility()
      self.revealForDrop()
    }
    trigger.contentView = handle
    return trigger
  }

  private func isVirtualDisplay(_ id: CGDirectDisplayID) -> Bool {
    displays.displays.first(where: { $0.id == id })?.layout.hasNotch == false
  }

  private func canOpenVirtualStrip(_ id: CGDirectDisplayID) -> Bool {
    isVirtualDisplay(id) && canConceal && !isConcealed && interaction.mode == .closed
  }

  @discardableResult private func selectDisplay(_ id: CGDirectDisplayID) -> Bool {
    if activeDisplayID == id { return true }
    guard canConceal, !menuTracking,
      let display = displays.displays.first(where: { $0.id == id })
    else { return false }
    cancelToggleClicks()
    hoverTask?.cancel()
    hoverTask = nil
    if interaction.waitsForPointerExit {
      interaction.pointerExited(at: ProcessInfo.processInfo.systemUptime)
    }
    interaction.cancelExit()
    hideColorHistory()
    activeDisplayID = id
    layout = display.layout
    layout.showsRecentColor = !session.recentColors.isEmpty
    updateFrame(animated: false)
    return true
  }

  private func cancelToggleClicks() {
    for panel in togglePanels.values {
      (panel.contentView as? NotchToggleHandle)?.cancelPendingClick()
    }
  }

  private func updateToggleVisibility() {
    let visible = !locked && !session.isScreenInteracting && visibility.hasTrigger
    for panel in togglePanels.values where panel.isVisible != visible {
      if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
    }
  }

  func show() {
    guard !locked else { return }
    music.start()
    updateFrame(animated: false)
  }
  func expand(pinned: Bool, activate: Bool = true) {
    guard !locked, !session.isScreenInteracting else { return }
    hoverTask?.cancel(); hoverTask = nil
    restoreVisibility()
    session.setReferenceWindowsConcealed(false)
    self.pinned = false
    interaction.openMain()
    WorkbenchInteractionLog.record("island-expanded sticky=\(pinned)")
    updateFrame(animated: true)
    if activate {
      NSApp.activate(ignoringOtherApps: true)
      if isVisible { makeKey() }
    }
    activeTogglePanel?.orderFrontRegardless()
  }
  func openEmbeddedTerminal() {
    guard !locked, !session.isScreenInteracting, !session.isPresentingDialog, !session.isImporting,
      session.terminal.phase != .ending
    else { return }
    restoreVisibility()
    session.selectTab(3)
    expand(pinned: false)
    session.openTerminal()
  }
  func selectFunction(_ tab: Int) {
    guard !isConcealed, !session.isPresentingDialog else { return }
    if tab == 3 {
      openEmbeddedTerminal()
      return
    }
    session.selectTab(tab)
    expand(pinned: false)
  }
  @discardableResult func openMusicCard() -> Bool {
    guard canConceal else { return false }
    restoreVisibility()
    hideColorHistory()
    hoverTask?.cancel()
    hoverTask = nil
    interaction.openMusic()
    updateFrame(animated: true)
    return true
  }

  func closeMusicCard() {
    guard musicCardShown, canConceal else { return }
    hoverTask?.cancel()
    hoverTask = nil
    interaction.closeMusic()
    updateFrame(animated: true)
  }
  func toggleMusicSize() {
    guard musicCardShown, canConceal else { return }
    interaction.toggleMusicSize()
    updateFrame(animated: true)
  }
  func foldFromToolbar() {
    guard canConceal, interaction.foldFromToolbar() else { return }
    cancelToggleClicks()
    hoverTask?.cancel()
    hoverTask = nil
    hideColorHistory()
    pinned = false
    updateFrame(animated: true)
  }
  func revealForDrop() {
    guard !isConcealed else { return }
    hideColorHistory()
    // Rebuilding the visible destination on drag-enter can break the active native drag.
    if interaction.mode == .closed || presentation == .musicCard || (compactMusicShown && !pinStripVisible) {
      session.setReferenceWindowsConcealed(false)
      hoverTask?.cancel(); hoverTask = nil
      interaction.dragEntered()
      updateFrame(animated: false)
    } else if isAnimating {
      // An external drag should land on a stable target even if it arrives during hover reveal.
      updateFrame(animated: false)
    }
  }
  func collapse() {
    guard !isConcealed, !session.isPresentingDialog else { return }
    if musicCardShown { closeMusicCard(); return }
    hoverTask?.cancel(); hoverTask = nil
    interaction.settle()
    pinned = false
    WorkbenchInteractionLog.record("island-collapsed")
    updateFrame(animated: true)
  }
  func togglePinStrip() {
    restoreVisibility()
    guard !isConcealed else { return }
    hoverTask?.cancel(); hoverTask = nil
    if interaction.mode == .closed { interaction.showStrip() } else { interaction.close() }
    pinned = false
    updateFrame(animated: true)
  }
  private var snapshot: IslandPresentationSnapshot {
    IslandPresentationSnapshot(
      expanded: expanded, pinned: pinned,
      pinStripVisible: pinStripVisible || (presentation == .musicCard && !interaction.compactMusicPinned),
      selectedTab: session.selectedTab,
      compactMusicPinned: interaction.compactMusicPinned)
  }
  @discardableResult func toggleFullyFolded() -> Bool {
    guard canToggleVisibility else { return false }
    if isConcealed { restoreVisibility(); interaction.close() }
    let opening = interaction.cameraDoubleClickOpensMain
    interaction.cameraDoubleClick()
    hideColorHistory()
    session.setReferenceWindowsConcealed(!opening)
    hoverTask?.cancel(); hoverTask = nil
    updateFrame(animated: true)
    if opening {
      NSApp.activate(ignoringOtherApps: true)
      if isVisible { makeKey() }
    }
    return true
  }
  @discardableResult private func toggleStripActions() -> Bool {
    guard canToggleStripActions, interaction.cameraSingleClick() else { return false }
    hideColorHistory()
    updateFrame(animated: true)
    return true
  }

  private func installOutsideClickMonitoring() {
    let mouseDowns: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDowns) { [weak self] event in
      let point = event.window?.convertPoint(toScreen: event.locationInWindow)
        ?? event.locationInWindow
      self?.outsideMouseDown(at: point)
      return event
    }
    // A read-only mouse monitor complements the local monitor when another app receives the click.
    globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDowns) { [weak self] event in
      let point = event.locationInWindow
      MainActor.assumeIsolated { self?.outsideMouseDown(at: point) }
    }
  }

  private func outsideMouseDown(at point: CGPoint) {
    guard !locked, !isConcealed, !session.isScreenInteracting,
      !session.isPresentingDialog, !session.isDraggingPinnedImage, !music.busy, !music.choosingLyrics,
      !menuTracking, !isInsideIsland(point),
      interaction.closeOnOutsideClick()
    else { return }
    cancelToggleClicks()
    hoverTask?.cancel(); hoverTask = nil
    hideColorHistory()
    updateFrame(animated: true)
  }

  private func conceal(completely: Bool) {
    guard visibility.conceal(snapshot, completely: completely, blocked: !canConceal) else { return }
    displayGeneration = UUID()
    hoverTask?.cancel(); hoverTask = nil
    hideColorHistory()
    closeCaptureFeedback()
    session.setReferenceWindowsConcealed(true)
    updateFrame(animated: false)
  }
  func restoreVisibility() {
    guard !locked, !session.isScreenInteracting, let saved = visibility.restore() else { return }
    displayGeneration = UUID()
    hoverTask?.cancel(); hoverTask = nil
    interaction.restore(expanded: saved.expanded, stripVisible: saved.pinStripVisible,
      compactMusicPinned: saved.compactMusicPinned)
    pinned = false
    session.selectTab(saved.selectedTab)
    session.setReferenceWindowsConcealed(false)
    updateFrame(animated: false)
  }
  func temporarilyHide() { conceal(completely: true) }
  func hidePinStrip() {
    hoverTask?.cancel(); hoverTask = nil
    interaction.close()
    updateFrame(animated: true)
  }
  private var acceptsHover: Bool {
    !locked && !isConcealed && !menuTracking && !session.isScreenInteracting
      && !session.isPresentingDialog && !music.choosingLyrics
  }
  private func suspendHover() {
    hideColorHistory()
    // AppKit may resume a delayed exit after its menu or file panel closes.
    hoverRevision &+= 1
    hoverTask?.cancel()
    hoverTask = nil
    if interaction.exitDeadline != nil { interaction.cancelExit() }
  }
  func hover(_ hovering: Bool) {
    guard acceptsHover else { return }
    if hovering {
      // Keep the idle buttons under the pointer. Only the central notch reveals the capture tools.
      guard !interaction.waitsForPointerExit, !compactMusicShown || pointerInsideIsland,
        interaction.toolbarShown || !canRevealMusicToolsByHover || pointerInMusicToolsHoverRegion
      else { return }
      hoverTask?.cancel(); hoverTask = nil
      interaction.pointerEntered()
      updateFrame(animated: true)
      return
    }
    guard !session.isImporting, NSEvent.pressedMouseButtons == 0 else { return }
    guard !session.isDraggingPinnedImage else { return }
    // Crossing between the island's windows does not start the exit timer.
    guard !pointerInsideIsland, !pointerInMusicToolsHoverRegion, !crossingColorHistoryGap else { return }
    interaction.pointerExited(at: ProcessInfo.processInfo.systemUptime)
    guard hoverTask == nil, let deadline = interaction.exitDeadline else { return }
    hoverRevision &+= 1
    let revision = hoverRevision
    hoverTask = Task { @MainActor [weak self] in
      let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
      try? await Task.sleep(for: .seconds(remaining))
      guard let self, self.hoverRevision == revision else { return }
      self.hoverTask = nil
      guard !Task.isCancelled, self.acceptsHover,
        !self.session.isImporting, !self.session.isDraggingPinnedImage,
        !self.pointerInsideIsland, !self.pointerInMusicToolsHoverRegion, !self.crossingColorHistoryGap,
        NSEvent.pressedMouseButtons == 0
      else { self.interaction.cancelExit(); return }
      if self.interaction.advance(to: ProcessInfo.processInfo.systemUptime) {
        self.hideColorHistory()
        WorkbenchInteractionLog.record("island-hover-retracted images=\(self.interaction.hasImages)")
        self.updateFrame(animated: true, hoverRetraction: true)
      }
    }
  }
  private var pointerInsideIsland: Bool { isInsideIsland(NSEvent.mouseLocation) }
  private var canRevealMusicToolsByHover: Bool {
    interaction.mode == .closed && music.state.showsActivity
  }
  private var pointerInMusicToolsHoverRegion: Bool {
    canRevealMusicToolsByHover && layout.musicToolsHoverRegion.contains(NSEvent.mouseLocation)
  }

  private func isInsideIsland(_ point: CGPoint) -> Bool {
    if session.pinStripAccessoryContains(point) { return true }
    if displayEntry(at: point) != nil { return true }
    if isVisible && !ignoresMouseEvents && frame.contains(point) && visual.bodyContains(point) { return true }
    if let history = colorHistoryPanel, history.isVisible, !history.ignoresMouseEvents,
      IslandAccessoryShape.colorHistory.contains(point, in: history.frame) { return true }
    if stripActionPanels.contains(where: {
      $0.isVisible && !$0.ignoresMouseEvents && IslandAccessoryShape.stripActions.contains(point, in: $0.frame)
    }) { return true }
    // The outline itself is paint. Only actual windows with visible controls extend the hit area.
    return toolbarPanels.contains(where: {
      $0.isVisible && !$0.ignoresMouseEvents && visual.outline.header.contains(point)
    })
  }

  private func displayEntry(at point: CGPoint) -> CGDirectDisplayID? {
    togglePanels.first {
      $0.value.isVisible && !$0.value.ignoresMouseEvents && $0.value.frame.contains(point)
    }?.key
  }

  private func reconcilePointer() {
    revealClipboardOfferIfNeeded()
    guard acceptsHover, !session.isImporting,
      !session.isDraggingPinnedImage, NSEvent.pressedMouseButtons == 0 else { return }
    if let id = displayEntry(at: NSEvent.mouseLocation), id != activeDisplayID, selectDisplay(id) {
      hover(true)
      return
    }
    if pointerInsideIsland || pointerInMusicToolsHoverRegion {
      let needsReveal = !interaction.toolbarShown || interaction.exitDeadline != nil
        || (compactMusicShown && !pinStripVisible)
      if !interaction.waitsForPointerExit && needsReveal {
        hover(true)
      }
    } else if interaction.needsIdleTransition && hoverTask == nil {
      hover(false)
    }
  }

  private func revealClipboardOfferIfNeeded() {
    guard canConceal, !isConcealed, !menuTracking, NSEvent.pressedMouseButtons == 0,
      let offer = session.clipboardPasteOfferRevision, offer != lastRevealedClipboardOffer
    else { return }
    lastRevealedClipboardOffer = offer
    guard interaction.revealClipboardOffer(at: ProcessInfo.processInfo.systemUptime) else { return }
    hoverTask?.cancel(); hoverTask = nil
    updateFrame(animated: true)
  }

  private func presentCaptureFeedback(_ feedback: ScreenshotFeedback) {
    guard !locked, !isConcealed, session.captureFeedback?.id == feedback.id else { return }
    session.dismissCaptureFeedback()
    showCaptureFeedback(kind: feedback.kind, message: feedback.message)
  }

  func showCapturePermission() {
    guard !locked, !session.isScreenInteracting else { return }
    showCaptureFeedback(kind: .permission, message: ScreenshotFeedback.permissionGuidance)
  }

  private func showCaptureFeedback(kind: ScreenshotFeedback.Kind, message: String) {
    closeCaptureFeedback()
    let window = NSPanel(
      contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow],
      backing: .buffered, defer: false)
    window.title = kind == .permission ? "截屏权限" : "截图未完成"
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    WorkbenchAppearance.apply(to: window)
    let view = CaptureFeedbackView(
      kind: kind, message: message,
      requestPermission: { [weak self] in self?.session.requestCapturePermission() == true },
      openSettings: { [weak self] in
        self?.closeCaptureFeedback()
        self?.session.openScreenRecordingSettings()
      },
      revealApplication: {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL.resolvingSymlinksInPath()])
      },
      saveRecovery: { [weak self] in
        self?.closeCaptureFeedback()
        self?.session.saveRecoveredScreenshot()
      },
      dismiss: { [weak self] in self?.closeCaptureFeedback() })
    let host = NSHostingController(rootView: view)
    window.contentViewController = host
    window.setContentSize(host.view.fittingSize)
    captureFeedbackPanel = window
    window.center()
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  private func closeCaptureFeedback() {
    captureFeedbackPanel?.close()
    captureFeedbackPanel = nil
  }
  func prepareForTermination() {
    NSWorkspace.shared.notificationCenter.removeObserver(self,
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    displayGeneration = UUID()
    locked = true
    music.stop()
    closeCaptureFeedback()
    pointerTimer?.invalidate()
    pointerTimer = nil
    if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
    if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
    localMouseMonitor = nil
    globalMouseMonitor = nil
    cancelToggleClicks()
    hideColorHistory()
    hoverTask?.cancel(); hoverTask = nil
    hideAnimatedWindows()
    updateToggleVisibility()
  }
  func closeLibraryWindows() {
    NotificationCenter.default.removeObserver(self)
    subscriptions.removeAll()
    for window in toolbarPanels + stripActionPanels + Array(togglePanels.values) {
      window.contentView = nil
      window.close()
    }
    colorHistoryPanel?.contentView = nil
    colorHistoryPanel?.close()
    outlinePanel?.contentView = nil
    outlinePanel?.close()
    contentView = nil
    close()
  }
  func hideForLock() {
    displayGeneration = UUID()
    locked = true
    cancelToggleClicks()
    music.stop()
    closeCaptureFeedback()
    hideColorHistory()
    hoverTask?.cancel(); hoverTask = nil
    session.setReferenceWindowsHidden(true)
    session.cancelColorSample()
    session.cancelScreenshot()
    hideAnimatedWindows()
    updateToggleVisibility()
  }
  func restoreAfterLock() {
    displayGeneration = UUID()
    locked = false
    music.start()
    session.setReferenceWindowsHidden(false)
    updateFrame(animated: false)
  }

  @objc private func menuBegan() {
    menuTracking = true
    suspendHover()
  }
  @objc private func menuEnded() {
    menuTracking = false
    let pointer = NSEvent.mouseLocation
    if !isInsideIsland(pointer) {
      hover(false)
    }
  }
  @objc private func screenChanged() {
    hideColorHistory()
    displays = NotchDisplaySet.current()
    let display = displays.preferredDisplay(retaining: activeDisplayID)
    activeDisplayID = display?.id
    if let display {
      layout = display.layout
      layout.showsRecentColor = !session.recentColors.isEmpty
    }
    refreshTogglePanels()
    updateFrame(animated: false)
  }
  @objc private func displayAccessibilityChanged() {
    guard !locked, !isConcealed, !session.isScreenInteracting, outlinePanel?.isVisible == true else { return }
    applyVisual(visual)
  }
  private var crossingColorHistoryGap: Bool {
    guard let history = colorHistoryPanel, history.isVisible, colorHistoryTask != nil else { return false }
    return layout.crossesColorHistoryGap(NSEvent.mouseLocation, history: history.frame)
  }

  func enteredOtherToolbarTool() {
    guard colorHistoryTask != nil || colorHistoryPanel?.isVisible == true,
      layout.shouldDismissColorHistoryForTool(at: NSEvent.mouseLocation)
    else { return }
    hideColorHistory()
  }

  func colorHistoryHover(_ hovering: Bool) {
    colorHistoryTask?.cancel()
    colorHistoryTask = nil
    guard canConceal, !isConcealed, !menuTracking, interaction.toolbarShown,
      !session.recentColors.isEmpty, let history = colorHistoryPanel else {
      hideColorHistory()
      return
    }
    if hovering {
      hoverTask?.cancel(); hoverTask = nil
      interaction.cancelExit()
      guard !history.isVisible else { return }
    } else if !history.isVisible {
      return
    }
    colorHistoryTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(hovering ? 140 : 240))
      guard !Task.isCancelled, let self else { return }
      self.colorHistoryTask = nil
      let pointer = NSEvent.mouseLocation
      let overPicker = self.layout.primaryActionFrame(left: true).contains(pointer)
      if hovering {
        guard overPicker, self.canConceal, !self.isConcealed, !self.menuTracking,
          !self.session.recentColors.isEmpty, self.interaction.toolbarShown,
          NSEvent.pressedMouseButtons == 0 else { return }
        history.setFrame(
          self.layout.colorHistoryFrame(count: self.session.recentColors.count), display: true)
        history.orderFrontRegardless()
      } else {
        // AppKit can deliver the picker exit after the history window's entry.
        guard !overPicker, !IslandAccessoryShape.colorHistory.contains(pointer, in: history.frame) else { return }
        self.hideColorHistory()
        self.hover(false)
      }
    }
  }
  func hideColorHistory() {
    colorHistoryTask?.cancel()
    colorHistoryTask = nil
    colorHistoryPanel?.orderOut(nil)
  }
  func visualWingWidth(left: Bool) -> CGFloat {
    let header = visual.outline.header
    let hardware = layout.toggleHandleFrame
    if !layout.hasNotchRegion { return header.width / 2 }
    return max(0, left ? hardware.minX - header.minX : header.maxX - hardware.maxX)
  }

  private func updateFrame(animated: Bool, hoverRetraction: Bool = false) {
    var updated = layout
    updated.terminalExpanded = expanded && session.selectedTab == 3
    updated.expandedPinStrip = expanded
    updated.toolbarExpanded = expanded
    updated.toolbarPinnedCount = session.pinnedImageCount
    updated.showsMusicActivity = music.state.showsActivity
    updated.showsFoldControl = presentation.showsToolbarCollapse(playback: music.state.playback)
      || compactMusicShown
    updated.showsPausedMusicWithPins = presentation == .pinnedStrip && music.state.playback == .paused
    updated.musicCommandFailed = music.commandFailed
    updated.alignsWithMenuBar = presentation.usesMenuBarSeam
    layout = updated
    if expanded { expandedToolbarLayout = updated }

    // The image strip owns its drop area, including when the terminal is selected.
    (contentView as? PromiseAwareHostingView<DesignerNotchRoot>)?.workbenchSession =
      expanded && session.selectedTab != 3 ? session : nil
    let suspended = locked || isConcealed || session.isScreenInteracting || activeDisplayID == nil
    music.setDetailsVisible(musicCardShown && !suspended, includesLyrics: compactMusicShown)
    if !interaction.toolbarShown || suspended { hideColorHistory() }
    updateToggleVisibility()
    if suspended {
      hideAnimatedWindows()
      return
    }

    let showsBlackEntry = displays.displays.first { $0.id == activeDisplayID }?.showsBlackNotch == true
    let target = IslandVisualState(layout: updated, presentation: presentation,
      pinnedCount: session.pinnedImageCount, toolbarShown: interaction.toolbarShown,
      actionsShown: interaction.showsStripActions,
      idleMusicShown: music.state.showsActivity && !interaction.waitsForPointerExit,
      compactPinsVisible: interaction.compactPinsVisible, showsBlackEntry: showsBlackEntry)
    let closing = target.toolbarOpacity == 0 && target.stripOpacity == 0
    let canAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && (closing || (!session.isImporting && NSEvent.pressedMouseButtons == 0))
    if target == visualTarget && isAnimating && animated { return }
    let followsDisplay = hoverRetraction || hoverMotionLink != nil
    cancelMotion()
    visualTarget = target

    // Dismissed controls stop receiving clicks at the start of the motion, not at its last frame.
    ignoresMouseEvents = target.stripOpacity == 0
    toolbarPanels.forEach { $0.ignoresMouseEvents = target.toolbarOpacity == 0 }
    stripActionPanels.forEach { $0.ignoresMouseEvents = target.actionsOpacity == 0 }
    let start = visual
    guard canAnimate, start != target else {
      applyVisual(target)
      return
    }

    let duration = start.duration(to: target, hoverRetraction: hoverRetraction)
    let startedAt = CACurrentMediaTime()
    let renderFrame: @MainActor (CFTimeInterval) -> Bool = { [weak self] timestamp in
      guard let self else { return false }
      let elapsed = timestamp - startedAt
      if elapsed >= duration {
        self.motionTask = nil
        self.hoverMotionLink = nil
        self.applyVisual(target)
        return false
      }
      let progress = IslandVisualState.easedProgress(elapsed, duration: duration)
      self.applyVisual(start.interpolated(to: target, progress: progress))
      return true
    }

    if followsDisplay, let screen = activeTogglePanel?.screen {
      // The entry stays on the active display while the animated body is resized and hidden.
      let driver = HoverMotionFrames(renderFrame: renderFrame)
      let link = screen.displayLink(target: driver, selector: #selector(HoverMotionFrames.update(_:)))
      let maximumRate = Float(screen.maximumFramesPerSecond)
      if maximumRate > 0 {
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximumRate),
          maximum: maximumRate, preferred: maximumRate)
      }
      hoverMotionLink = link
      link.add(to: .main, forMode: .common)
      return
    }

    motionTask = Task { @MainActor in
      while !Task.isCancelled && renderFrame(CACurrentMediaTime()) {
        do { try await Task.sleep(for: .milliseconds(11)) } catch { return }
      }
    }
  }

  private final class HoverMotionFrames: NSObject {
    private let renderFrame: @MainActor (CFTimeInterval) -> Bool

    init(renderFrame: @escaping @MainActor (CFTimeInterval) -> Bool) {
      self.renderFrame = renderFrame
    }

    @MainActor @objc func update(_ link: CADisplayLink) {
      if !renderFrame(link.targetTimestamp) { link.invalidate() }
    }
  }

  private func cancelMotion() {
    motionTask?.cancel()
    motionTask = nil
    hoverMotionLink?.invalidate()
    hoverMotionLink = nil
  }

  private func applyVisual(_ value: IslandVisualState) {
    if visual != value { visual = value }
    if !expanded && value.extraToolbarOpacity == 0 { expandedToolbarLayout = nil }
    let outlineVisible = value.toolbarOpacity > 0 || value.stripOpacity > 0
    if outlineVisible, let outlinePanel, let outlineView {
      // Fade the nearly coincident paint before hiding the window so the shared edge
      // doesn't darken from antialiasing twice as the shapes come together.
      outlinePanel.alphaValue = min(1, (1 - value.outline.blackEntryBlend) / 0.05)
      let canvas = layout.outlinePaintFrame
      if requestedOutlineFrame != canvas {
        outlinePanel.setFrame(canvas, display: false)
        requestedOutlineFrame = canvas
      }
      outlineView.render(value.outline, in: outlinePanel.frame, backingScale: layout.backingScale,
        topBleed: layout.outlineTopBleed, musicOpacity: value.musicOpacity,
        reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
          || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
      if !outlinePanel.isVisible { outlinePanel.orderFrontRegardless() }
    } else {
      outlinePanel?.orderOut(nil)
    }

    if value.stripOpacity > 0 && value.outline.body.height >= 1 {
      let body = value.bodyCanvas
      if frame != body { setFrame(body, display: false) }
      if !isVisible {
        orderFrontRegardless()
        if expanded && NSApp.isActive { makeKey() }
      }
    } else if isVisible {
      orderOut(nil)
    }

    for toolbar in toolbarPanels {
      let canvas = value.toolbarCanvas
      if value.toolbarOpacity > 0 && canvas.width >= 1 {
        if toolbar.frame != canvas { toolbar.setFrame(canvas, display: false) }
        if !toolbar.isVisible { toolbar.orderFrontRegardless() }
      } else if toolbar.isVisible {
        toolbar.orderOut(nil)
      }
    }

    let travel = 6 * (1 - value.actionsOpacity)
    let frames = [value.leftActions.offsetBy(dx: travel, dy: 0),
      value.rightActions.offsetBy(dx: -travel, dy: 0)]
    for (panel, frame) in zip(stripActionPanels, frames) {
      if value.actionsOpacity > 0 {
        panel.alphaValue = value.actionsOpacity
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
      } else if panel.isVisible {
        panel.orderOut(nil)
      }
    }
    let stripArea = value.pinStripFrame(in: layout, pinnedCount: session.pinnedImageCount)
    let accessoryFrame = pinStripVisible && value.pinStripOpacity > 0.99
      ? PinStripAccessoryPolicy.frame(strip: stripArea, screen: layout.screen,
        avoiding: value.actionsOpacity > 0 ? [frames[1]] : []) : nil
    session.configurePinStripAccessory(frame: accessoryFrame, level: level.rawValue + 2)
    if activeTogglePanel?.isVisible == true { activeTogglePanel?.orderFrontRegardless() }
    if colorHistoryPanel?.isVisible == true { colorHistoryPanel?.orderFrontRegardless() }
  }

  private func hideAnimatedWindows() {
    session.configurePinStripAccessory(frame: nil, level: level.rawValue + 2)
    cancelMotion()
    // Reappearing after capture or a display lock uses the current logical state directly.
    orderOut(nil)
    outlinePanel?.orderOut(nil)
    toolbarPanels.forEach { $0.orderOut(nil) }
    stripActionPanels.forEach { $0.orderOut(nil) }
  }

}

private struct DesignerNotchRoot: View {
  @ObservedObject var panel: DesignerNotchPanel
  @ObservedObject var session: WorkbenchSession
  var body: some View {
    let silhouette = IslandOutlineSlice(outline: panel.visual.outline, canvas: panel.visual.bodyCanvas)
    ZStack(alignment: .top) {
      if panel.musicCardShown || panel.visual.musicOpacity > 0 {
        ZStack(alignment: .top) {
          if panel.presentation == .musicCard || panel.visual.expandedMusicOpacity > 0 {
            VStack(spacing: 0) {
              Color.clear.frame(height: panel.layout.recoveryBandHeight)
              AppleMusicCard(music: panel.music, usesHorizontalLayout: panel.layout.usesHorizontalMusicCard,
                compact: { panel.toggleMusicSize() })
            }
            .opacity(Double(panel.visual.expandedMusicOpacity))
            .allowsHitTesting(panel.presentation == .musicCard)
            .accessibilityHidden(panel.presentation != .musicCard)
          }
          if panel.compactMusicShown || panel.visual.compactMusicOpacity > 0 {
            let header = panel.visual.outline.header
            let body = panel.visual.bodyCanvas
            let musicSlot = panel.layout.musicActionFrame(in: header,
              trailingInset: panel.musicToolbarInset)
            AppleMusicCompactRow(music: panel.music, height: panel.layout.toolbarHeight,
              coverColumnWidth: musicSlot.width,
              coverLeading: max(0, musicSlot.minX - header.minX),
              expand: { panel.toggleMusicSize() })
              .frame(width: body.width)
              .opacity(Double(panel.visual.compactMusicOpacity))
              .allowsHitTesting(panel.compactMusicShown)
              .accessibilityHidden(!panel.compactMusicShown)
          }
        }
        .zIndex(1)
      }
      VStack(spacing: 0) {
        if !panel.compactMusicShown || panel.pinStripVisible || panel.visual.pinStripOpacity > 0 {
          Color.clear.frame(height: panel.visual.pinStripTopInset(in: panel.layout))
            .allowsHitTesting(false).accessibilityHidden(true)
          PinnedImageStrip(
            session: session, showsControls: false, expand: { panel.expand(pinned: false) },
            hide: { panel.hidePinStrip() })
            .opacity(Double(panel.visual.pinStripOpacity))
            .accessibilityHidden(!panel.pinStripVisible)
        }

        if panel.retainsExpandedContent {
          Group {
            if session.selectedTab == 3 {
              EmbeddedTerminalPane(terminal: session.terminal, usesOwnBackground: false,
                collapse: { panel.collapse() })
            } else {
              DesignerWorkbenchView(session: session, acceptsDrops: false, showsNavigation: true,
                usesOwnBackground: false, openLibraryWindow: {
                  panel.collapse()
                  session.openInspirationLibrary()
                })
            }
          }
          .opacity(Double(panel.visual.mainOpacity))
          .allowsHitTesting(panel.expanded)
          .accessibilityHidden(!panel.expanded)
        }
      }
      .allowsHitTesting(panel.pinStripVisible)
      .accessibilityHidden(!panel.pinStripVisible)
    }
    .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .clipShape(silhouette)
    .contentShape(silhouette)
    .onHover { inside in
      panel.hover(inside && panel.visual.bodyContains(NSEvent.mouseLocation))
    }
    .modifier(
      WorkbenchExitCommand(enabled: session.selectedTab != 3, collapse: { panel.collapse() })
    )
    .preferredColorScheme(.dark)
  }
}

/// Do not install a SwiftUI Escape command around the native terminal's input responder.
private struct WorkbenchExitCommand: ViewModifier {
  let enabled: Bool
  let collapse: () -> Void
  @ViewBuilder func body(content: Content) -> some View {
    if enabled { content.onExitCommand(perform: collapse) } else { content }
  }
}
