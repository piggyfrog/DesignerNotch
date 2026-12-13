import AppKit
import Combine
import IslandCore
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
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    WorkbenchAppearance.apply(to: NSApp)
    WorkbenchApplicationSupport.installEditingMenu(applicationName: "设计岛")
    let session = WorkbenchSession(root: WorkbenchSession.dataRoot())
    self.session = session
    NSApp.mainMenu?.items.first?.submenu?.insertItem(
      withTitle: "打开灵感库窗口", action: #selector(openShelf), keyEquivalent: "l", at: 0).target = self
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
  }
  func applicationDidBecomeActive(_ notification: Notification) { session?.refreshImageViews() }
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
    panel?.prepareForTermination()
    session?.shutdown()
    for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
  }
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
  @objc private func restoreReferences() {
    panel?.restoreVisibility()
    session?.restoreReferenceWindows()
  }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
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
  @objc private func pickColor() {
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
  private var togglePanel: BoringNotchWindow?
  private var colorHistoryPanel: BoringNotchWindow?
  private var captureFeedbackPanel: NSPanel?
  private var colorHistoryTask: Task<Void, Never>?
  private var displayGeneration = UUID()
  private var toolbarPanels: [BoringNotchWindow] = []
  private var stripActionPanels: [BoringNotchWindow] = []
  private var canToggleStripActions: Bool {
    (presentation == .pinnedStrip || interaction.compactPinsVisible) && canConceal && !isConcealed
  }

  private static func initialScreen() -> NSScreen? {
    NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
      ?? NSScreen.screens.first
  }
  private static func makeLayout(_ screen: NSScreen?) -> NotchLayout {
    guard let screen else {
      return NotchLayout(
        screen: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visible: CGRect(x: 0, y: 0, width: 1440, height: 875), safeTop: 0, hardwareWidth: 0)
    }
    let gap: CGFloat
    if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
      gap = max(0, right.minX - left.maxX)
    } else {
      gap = 0
    }
    return NotchLayout(
      screen: screen.frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top,
      hardwareWidth: gap,
      hardwareMidX: screen.auxiliaryTopLeftArea.flatMap { left in
        screen.auxiliaryTopRightArea.map { (left.maxX + $0.minX) / 2 }
      }, backingScale: screen.backingScaleFactor)
  }
  init(session: WorkbenchSession) {
    let initialLayout = Self.makeLayout(Self.initialScreen())
    self.session = session
    interaction = IslandInteractionState(hasImages: session.pinnedImageCount > 0)
    layout = initialLayout
    let folded = IslandVisualState(layout: initialLayout, presentation: .compact,
      pinnedCount: session.pinnedImageCount, toolbarShown: false, actionsShown: false)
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
    hosting.workbenchSession = session
    hosting.pinsDroppedImages = true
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
      wingHosting.didAcceptPromise = { [weak self] in self?.revealForDrop() }
      wingHosting.didEnterExternalDrag = { [weak self] in self?.revealForDrop() }
      wing.contentView = wingHosting
      toolbarPanels.append(wing)
    }
    let trigger = BoringNotchWindow(
      contentRect: initialLayout.toggleHandleFrame,
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    WorkbenchAppearance.apply(to: trigger)
    trigger.title = "刘海控制"
    let handle = NotchToggleHandle { [weak self] in self?.toggleFullyFolded() ?? false }
    handle.usesHardwareRegion = initialLayout.hasNotch
    handle.hoverChanged = { [weak self] in self?.hover($0) }
    handle.canSingleClick = { [weak self] in self?.canToggleStripActions == true }
    handle.singleClick = { [weak self] in self?.toggleStripActions() == true }
    handle.musicCard = { [weak self] in self?.openMusicCard() ?? false }
    handle.workbenchSession = session
    handle.dropEntered = { [weak self] in
      self?.restoreVisibility()
      self?.revealForDrop()
    }
    trigger.contentView = handle
    togglePanel = trigger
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
    session.$isPresentingDialog.filter { $0 }.sink { [weak self] _ in
      self?.hideColorHistory()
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
          (self.togglePanel?.contentView as? NotchToggleHandle)?.cancelPendingClick()
        }
        // Capture completion returns to the previous presentation, without expanding it.
        self.updateFrame(animated: false)
      }
    }.store(in: &subscriptions)
  }
  override var canBecomeKey: Bool { expanded }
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
    togglePanel?.orderFrontRegardless()
  }
  func openEmbeddedTerminal() {
    guard !locked, !session.isScreenInteracting, !session.isPresentingDialog, !session.isImporting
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
    (togglePanel?.contentView as? NotchToggleHandle)?.cancelPendingClick()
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
    } else if motionTask != nil {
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
    (togglePanel?.contentView as? NotchToggleHandle)?.cancelPendingClick()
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
  func hover(_ hovering: Bool) {
    guard !locked, !session.isScreenInteracting, !menuTracking, !isConcealed else { return }
    if hovering {
      // Keep the idle buttons under the pointer. Only the central notch reveals the capture tools.
      guard !interaction.waitsForPointerExit,
        interaction.toolbarShown || !canRevealMusicToolsByHover || pointerInMusicToolsHoverRegion
      else { return }
      hoverTask?.cancel(); hoverTask = nil
      interaction.pointerEntered()
      updateFrame(animated: true)
      return
    }
    guard !session.isPresentingDialog, !session.isImporting, NSEvent.pressedMouseButtons == 0 else { return }
    guard !session.isDraggingPinnedImage else { return }
    // Crossing between the island's windows does not start the exit timer.
    guard !pointerInsideIsland, !pointerInMusicToolsHoverRegion else { return }
    let immediate = interaction.mode == .closed
    interaction.pointerExited(at: ProcessInfo.processInfo.systemUptime)
    if immediate {
      hoverTask?.cancel(); hoverTask = nil
      hideColorHistory()
      updateFrame(animated: true)
      return
    }
    guard hoverTask == nil, let deadline = interaction.exitDeadline else { return }
    hoverRevision &+= 1
    let revision = hoverRevision
    hoverTask = Task { @MainActor [weak self] in
      let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
      try? await Task.sleep(for: .seconds(remaining))
      guard let self, self.hoverRevision == revision else { return }
      self.hoverTask = nil
      guard !Task.isCancelled, !self.locked, !self.isConcealed, !self.menuTracking,
        !self.session.isScreenInteracting, !self.session.isPresentingDialog,
        !self.session.isImporting, !self.session.isDraggingPinnedImage,
        !self.pointerInsideIsland, NSEvent.pressedMouseButtons == 0
      else { self.interaction.cancelExit(); return }
      if self.interaction.advance(to: ProcessInfo.processInfo.systemUptime) {
        self.hideColorHistory()
        WorkbenchInteractionLog.record("island-idle-1.5s images=\(self.interaction.hasImages)")
        self.updateFrame(animated: true)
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
    let windows: [NSWindow] = [self] + [togglePanel, colorHistoryPanel].compactMap { $0 }
      + stripActionPanels
    if windows.contains(where: {
      $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point)
    }) { return true }
    // The outline itself is paint. Only actual windows with visible controls extend the hit area.
    return toolbarPanels.contains(where: {
      $0.isVisible && !$0.ignoresMouseEvents && visual.outline.header.contains(point)
    })
  }
  private func reconcilePointer() {
    revealClipboardOfferIfNeeded()
    guard !locked, !isConcealed, !session.isScreenInteracting,
      !session.isPresentingDialog, !session.isImporting, !menuTracking,
      !session.isDraggingPinnedImage, NSEvent.pressedMouseButtons == 0 else { return }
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
    (togglePanel?.contentView as? NotchToggleHandle)?.cancelPendingClick()
    hideColorHistory()
    hoverTask?.cancel(); hoverTask = nil
    hideAnimatedWindows()
    togglePanel?.orderOut(nil)
  }
  func hideForLock() {
    displayGeneration = UUID()
    locked = true
    music.stop()
    closeCaptureFeedback()
    hideColorHistory()
    hoverTask?.cancel(); hoverTask = nil
    session.setReferenceWindowsHidden(true)
    session.cancelColorSample()
    session.cancelScreenshot()
    hideAnimatedWindows()
    togglePanel?.orderOut(nil)
  }
  func restoreAfterLock() {
    displayGeneration = UUID()
    locked = false
    music.start()
    session.setReferenceWindowsHidden(false)
    updateFrame(animated: false)
  }

  @objc private func menuBegan() {
    hideColorHistory()
    menuTracking = true
    hoverTask?.cancel(); hoverTask = nil
  }
  @objc private func menuEnded() {
    menuTracking = false
    let pointer = NSEvent.mouseLocation
    if !frame.contains(pointer) && !toolbarPanels.contains(where: { $0.frame.contains(pointer) }) {
      hover(false)
    }
  }
  @objc private func screenChanged() {
    hideColorHistory()
    layout = Self.makeLayout(Self.initialScreen())
    layout.showsRecentColor = !session.recentColors.isEmpty
    updateFrame(animated: false)
  }
  @objc private func displayAccessibilityChanged() {
    guard !locked, !isConcealed, !session.isScreenInteracting, outlinePanel?.isVisible == true else { return }
    applyVisual(visual)
  }
  func colorHistoryHover(_ hovering: Bool) {
    colorHistoryTask?.cancel()
    hoverTask?.cancel(); hoverTask = nil
    guard !locked, !isConcealed, !session.isScreenInteracting, !session.isPresentingDialog,
      !menuTracking
    else {
      hideColorHistory()
      return
    }
    colorHistoryTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(hovering ? 140 : 240))
      guard !Task.isCancelled, let self else { return }
      if hovering {
        guard !self.session.recentColors.isEmpty, self.interaction.toolbarShown,
          NSEvent.pressedMouseButtons == 0 else { return }
        self.colorHistoryPanel?.setFrame(
          self.layout.colorHistoryFrame(count: self.session.recentColors.count), display: true)
        self.colorHistoryPanel?.orderFrontRegardless()
      } else {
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
    if !layout.hasNotch { return header.width / 2 }
    return max(0, left ? hardware.minX - header.minX : header.maxX - hardware.maxX)
  }

  private func updateFrame(animated: Bool) {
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
    updated.alignsWithMenuBar = compactMusicShown
    layout = updated
    if expanded { expandedToolbarLayout = updated }

    // The image strip owns its drop area, including when the terminal is selected.
    (contentView as? PromiseAwareHostingView<DesignerNotchRoot>)?.workbenchSession =
      expanded && session.selectedTab != 3 ? session : nil
    let suspended = locked || isConcealed || session.isScreenInteracting
    music.setDetailsVisible(musicCardShown && !suspended, includesLyrics: compactMusicShown)
    if !interaction.toolbarShown || suspended { hideColorHistory() }
    if let togglePanel {
      if togglePanel.frame != layout.toggleHandleFrame {
        togglePanel.setFrame(layout.toggleHandleFrame, display: true)
      }
      (togglePanel.contentView as? NotchToggleHandle)?.usesHardwareRegion = layout.hasNotch
      if !locked && !session.isScreenInteracting && visibility.hasTrigger {
        togglePanel.orderFrontRegardless()
      } else {
        togglePanel.orderOut(nil)
      }
    }
    if suspended {
      hideAnimatedWindows()
      return
    }

    let target = IslandVisualState(layout: updated, presentation: presentation,
      pinnedCount: session.pinnedImageCount, toolbarShown: interaction.toolbarShown,
      actionsShown: interaction.showsStripActions,
      idleMusicShown: music.state.showsActivity && !interaction.waitsForPointerExit,
      compactPinsVisible: interaction.compactPinsVisible)
    let closing = target.toolbarOpacity == 0 && target.stripOpacity == 0
    let canAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && (closing || (!session.isImporting && NSEvent.pressedMouseButtons == 0))
    if target == visualTarget && motionTask != nil && animated { return }
    motionTask?.cancel()
    motionTask = nil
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

    let duration = start.duration(to: target)
    let time = ProcessInfo.processInfo.systemUptime
    motionTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - time
        let progress = IslandVisualState.easedProgress(elapsed, duration: duration)
        if elapsed >= duration {
          self.motionTask = nil
          self.applyVisual(target)
          return
        }
        self.applyVisual(start.interpolated(to: target, progress: progress))
        do { try await Task.sleep(for: .milliseconds(11)) } catch { return }
      }
    }
  }

  private func applyVisual(_ value: IslandVisualState) {
    if visual != value { visual = value }
    if !expanded && value.extraToolbarOpacity == 0 { expandedToolbarLayout = nil }
    let outlineVisible = value.toolbarOpacity > 0 || value.stripOpacity > 0
    if outlineVisible, let outlinePanel, let outlineView {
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
    if togglePanel?.isVisible == true { togglePanel?.orderFrontRegardless() }
    if colorHistoryPanel?.isVisible == true { colorHistoryPanel?.orderFrontRegardless() }
  }

  private func hideAnimatedWindows() {
    session.configurePinStripAccessory(frame: nil, level: level.rawValue + 2)
    motionTask?.cancel()
    motionTask = nil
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
  @State private var dropTargeted = false
  var body: some View {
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
        Color.clear.frame(height: panel.visual.pinStripTopInset(in: panel.layout))
          .allowsHitTesting(false).accessibilityHidden(true)
        PinnedImageStrip(
          session: session, showsControls: false, expand: { panel.expand(pinned: false) },
          hide: { panel.hidePinStrip() })
          .opacity(Double(panel.visual.pinStripOpacity))
          .accessibilityHidden(!panel.pinStripVisible)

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
    .overlay {
      if dropTargeted {
        Rectangle().strokeBorder(.purple, lineWidth: 1).allowsHitTesting(false)
      }
    }
    .clipShape(IslandOutlineSlice(outline: panel.visual.outline, canvas: panel.visual.bodyCanvas))
    .onChange(of: dropTargeted) { _, targeted in if targeted { panel.revealForDrop() } }
    .onDrop(
      of: panel.expanded && session.selectedTab != 3 ? WorkbenchSession.acceptedDropTypes : [],
      isTargeted: $dropTargeted
    ) { providers in
      guard panel.expanded, session.selectedTab != 3 else { return false }
      let accepted = session.acceptDrop(providers, pinImages: true)
      if accepted || session.isPresentingDialog { panel.revealForDrop() }
      return accepted
    }
    .contentShape(Rectangle()).onHover { panel.hover($0) }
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
