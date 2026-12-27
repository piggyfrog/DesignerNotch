import AppKit
import SwiftUI
import WorkbenchKit

enum GuideStep: Int, CaseIterable, Identifiable {
  case entry, collect, reference, search
  var id: Int { rawValue }

  var headline: String {
    switch self {
    case .entry: "从屏幕顶部找到设计岛"
    case .collect: "拖进刘海，收藏图片"
    case .reference: "拖出图钉，放在桌面上对照"
    case .search: "用画面里的细节找回图片"
    }
  }

  var instructions: String {
    switch self {
    case .entry: "把指针移到刘海，点吸管或剪刀练习。外接屏顶部也有黑色入口。\n点菜单栏的设计岛图标，可以打开灵感库或重看指南。"
    case .collect: "从访达把一张图片拖到屏幕顶部的黑色区域，松手即可收藏。\n图片会存进灵感库，同时出现在刘海下方的图钉栏。"
    case .reference: "点图钉可预览，拖出多张并排对照。拉动黑框可等比缩放。\n把图钉拖进右侧垃圾桶只取消固定，参考图和原图都会保留。"
    case .search: "按 ⌘F 搜索画面细节，或点搜索框右侧的标签图标，选「几何」。\n可选装本地 Qwen，为图片和视频自动生成名称、标签和描述。"
    }
  }

  var exerciseTitle: String {
    switch self {
    case .entry: "找入口"
    case .collect: "练习拖图"
    case .reference: "练习图钉"
    case .search: "练习搜图"
    }
  }

  var previous: Self? { Self(rawValue: rawValue - 1) }
  var next: Self? { Self(rawValue: rawValue + 1) }
}

@MainActor final class GuideNavigation: ObservableObject {
  @Published var step = GuideStep.entry
  @Published var lookup: GuideLookup?
  @Published var handoffIssue: String?
  private let exercises = GuideStep.allCases.map { _ in GuideProgress() }
  var progress: GuideProgress { exercises[step.rawValue] }

  func move(forward: Bool) {
    guard lookup == nil else { return }
    if let target = forward ? step.next : step.previous { step = target }
  }

  func showImportHelp(resumingPractice: Bool) {
    if !resumingPractice { step = .collect }
    lookup = GuideLookup(.collect, startsPractice: !resumingPractice)
  }

  func openExercise() {
    guard let lookup, lookup.batch == nil, !lookup.showingModelExample,
      let target = lookup.current?.exercise else { return }
    step = target
    if lookup.current?.id == .capture {
      progress.completed = true
      progress.showingStatus = false
    }
    self.lookup = nil
  }

  func cancelLookup() {
    if lookup?.goBack() == true { return }
    if let lookup, !lookup.query.isEmpty { lookup.query = "" }
    else { lookup = nil }
  }

  func closeToolOrPreview() -> Bool {
    if step == .entry, progress.tools.active != nil {
      progress.tools.show(nil)
      return true
    }
    if step == .reference, progress.board.preview != nil {
      progress.board.dismissPreview()
      return true
    }
    return false
  }
}

struct GuideView: View {
  @ObservedObject var navigation: GuideNavigation
  let dismiss: () -> Void
  let openLibrary: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AccessibilityFocusState private var headingFocused: Bool

  private var step: GuideStep { navigation.step }
  static let accent = Color(red: 0.78, green: 0.71, blue: 0.99)

  var body: some View {
    // Keep the current practice mounted. Returning from a lookup must not
    // undo a resize, a drag or an in-progress search.
    let reading = navigation.lookup != nil
    practice
      .disabled(reading).allowsHitTesting(!reading).accessibilityHidden(reading)
      .opacity(reading ? 0 : 1)
      .overlay {
        if let lookup = navigation.lookup {
          GuideLookupView(lookup: lookup, back: { navigation.lookup = nil },
            openExercise: navigation.openExercise)
        }
      }
      .background(Color(red: 0.106, green: 0.109, blue: 0.127))
      .preferredColorScheme(.dark)
  }

  private var practice: some View {
    VStack(spacing: 0) {
      GuidePractice(step: step, progress: navigation.progress)
        .id(step)
        .frame(width: GuidePractice.size.width, height: GuidePractice.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false))
      VStack(alignment: .leading, spacing: 9) {
        Text(step.headline)
          .font(.system(size: 21, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
          .accessibilityFocused($headingFocused)
        Text(navigation.handoffIssue ?? step.instructions).font(.system(size: 14)).lineSpacing(4)
          .foregroundStyle(Color(white: 0.79)).fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, minHeight: 91, alignment: .topLeading)
      .padding(.top, 22)
      .id(step)
      controls.padding(.top, 12)
    }
    .frame(width: GuidePractice.size.width)
    .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 22)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: step)
    .onChange(of: step) { _, _ in
      navigation.handoffIssue = nil
      headingFocused = true
    }
    .task(id: navigation.handoffIssue) {
      guard navigation.handoffIssue != nil else { return }
      do { try await Task.sleep(for: .seconds(4)) } catch { return }
      navigation.handoffIssue = nil
    }
  }

  private var controls: some View {
    HStack(spacing: 12) {
      Button(step.next == nil ? "完成" : "跳过", action: dismiss)
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .keyboardShortcut(.cancelAction)
        .help("关闭后，可从菜单栏的「使用指南」重新打开")
      Button { navigation.lookup = GuideLookup(step) } label: {
        Label("操作速查", systemImage: "book").frame(height: 30).contentShape(Rectangle())
      }
      .buttonStyle(.plain).foregroundStyle(Self.accent)
      .help(step == .search ? "查找使用方法和快捷键" : "查找使用方法和快捷键  ⌘F")
      Spacer(minLength: 0)
      if step.previous != nil {
        Button("上一步") { navigation.move(forward: false) }
          .keyboardShortcut(.leftArrow, modifiers: [])
      }
      Button {
        if step.next == nil { openLibrary() }
        else { navigation.move(forward: true) }
      } label: {
        Text(step.next == nil ? "打开灵感库" : "下一步").frame(minWidth: 68)
      }
      .buttonStyle(.borderedProminent)
      .tint(Color(red: 0.38, green: 0.28, blue: 0.76))
      .keyboardShortcut(.defaultAction)
    }
    .controlSize(.large)
    .overlay {
      HStack(spacing: 0) {
        ForEach(GuideStep.allCases) { page in
          let selected = page == step
          Button { navigation.step = page } label: {
            Capsule().fill(selected ? Self.accent : .white.opacity(0.32))
              .frame(width: selected ? 18 : 6, height: 6)
              .frame(width: selected ? 28 : 20, height: 30)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("第 \(page.id + 1) 步，共 \(GuideStep.allCases.count) 步，\(page.headline)")
          .accessibilityAddTraits(selected ? .isSelected : [])
          .help(page.headline)
        }
      }
    }
  }
}

@MainActor final class GuidePanel: NSPanel {
  private let navigation = GuideNavigation()
  private let onClose: () -> Void
  // A mouse gesture does not make its NSView first responder. Keep it local
  // to this panel so Escape reaches the gesture before the Skip shortcut.
  weak var practiceDrag: NSView?

  @discardableResult private func cancelDrag() -> Bool {
    guard let view = practiceDrag else { return false }
    practiceDrag = nil
    view.cancelOperation(nil)
    return true
  }

  override func resignKey() {
    cancelDrag()
    super.resignKey()
  }

  init(onClose: @escaping () -> Void, libraryIssue: @escaping () -> String? = { nil },
    openLibrary: @escaping () -> Void) {
    self.onClose = onClose
    super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    WorkbenchAppearance.apply(to: self)
    identifier = NSUserInterfaceItemIdentifier("designer-notch-guide")
    title = "设计岛使用指南"
    titlebarAppearsTransparent = true
    titlebarSeparatorStyle = .none
    backgroundColor = NSColor(srgbRed: 0.106, green: 0.109, blue: 0.127, alpha: 1)
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    let host = NSHostingView(rootView: GuideView(navigation: navigation,
      dismiss: { [weak self] in self?.close() },
      openLibrary: { [weak self] in
        guard let self else { return }
        // A sheet or a capture may have started since the guide was shown.
        if let issue = libraryIssue() {
          self.navigation.handoffIssue = issue
          return
        }
        self.close()
        openLibrary()
      }))
    contentView = host
    setContentSize(host.fittingSize)
    center()
  }

  func showImportHelp() {
    navigation.showImportHelp(resumingPractice: isVisible)
  }

  func place(on display: NSScreen?) {
    guard let display else { return }
    let area = display.visibleFrame
    let top = min(area.maxY, display.frame.maxY - display.safeAreaInsets.top)
    let visible = NSRect(x: area.minX, y: area.minY, width: area.width, height: max(0, top - area.minY))
    let position = Self.origin(for: frame, in: visible, keepPosition: isVisible)
    if position != frame.origin { setFrameOrigin(position) }
  }

  static func origin(for frame: CGRect, in visible: CGRect, keepPosition: Bool) -> CGPoint {
    guard !visible.isEmpty, !frame.isEmpty else { return frame.origin }
    if keepPosition && visible.contains(frame) { return frame.origin }
    // A change in Dock size should only nudge the panel back into view.
    let adjust = keepPosition && visible.intersects(frame)
    let x = adjust ? frame.minX : (visible.midX - frame.width / 2).rounded()
    let y = adjust ? frame.minY : (visible.midY - frame.height / 2).rounded()
    return CGPoint(x: max(visible.minX, min(visible.maxX - frame.width, x)),
      y: min(visible.maxY - frame.height, max(visible.minY, y)))
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
    if event.type == .keyDown, modifiers.isEmpty, practiceDrag != nil {
      if event.keyCode == 53 { return cancelDrag() }
      if [36, 76, 123, 124].contains(event.keyCode) { return true }
    }
    if event.type == .keyDown, modifiers == .command, event.charactersIgnoringModifiers == "w" {
      close()
      return true
    }
    if let lookup = navigation.lookup {
      if event.type == .keyDown, modifiers.isEmpty {
        if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        switch event.keyCode {
        case 125, 126: lookup.move(by: event.keyCode == 125 ? 1 : -1); return true
        case 53: navigation.cancelLookup(); return true
        case 36, 76, 123, 124: return false
        default: break
        }
      }
      return super.performKeyEquivalent(with: event)
    }
    if event.type == .keyDown, modifiers == .command, event.charactersIgnoringModifiers == "f",
      navigation.step != .search {
      if practiceDrag == nil { navigation.lookup = GuideLookup(navigation.step) }
      return true
    }
    if event.type == .keyDown, modifiers.isEmpty, event.keyCode == 53,
      navigation.closeToolOrPreview() { return true }
    if firstResponder is NSTextView, event.type == .keyDown, modifiers.isEmpty,
      [36, 53, 76, 123, 124].contains(event.keyCode) {
      return false // Keep cursor movement and input method commands in the practice field.
    }
    if event.type == .keyDown, modifiers.isEmpty, event.keyCode == 123 || event.keyCode == 124 {
      navigation.move(forward: event.keyCode == 124)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func cancelOperation(_ sender: Any?) {
    if cancelDrag() { return }
    if navigation.lookup != nil { navigation.cancelLookup() }
    else if !navigation.closeToolOrPreview() { close() }
  }
  override func close() {
    cancelDrag()
    super.close()
    onClose()
  }
}
