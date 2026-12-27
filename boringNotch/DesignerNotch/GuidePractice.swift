import AppKit
import IslandCore
import SwiftUI
import WorkbenchKit

/// Each step owns a small record for this window only. Pointer tracking, focus,
/// pending animations and failed drops stay local to the visible practice view.
@MainActor final class GuideProgress: ObservableObject {
  @Published var completed = false
  @Published var foundEntry = false
  @Published var showingStatus = false
  @Published var tools = GuideToolPractice()
  @Published var activePrint: GuidePractice.Print = .stairs
  @Published var board = GuidePinboard()
  @Published var query = ""
  @Published var tag: String?
}

/// A local exercise. Drag gestures never put data on the pasteboard or
/// register a drop destination with the live library.
struct GuidePractice: View {
  let step: GuideStep
  @ObservedObject var progress: GuideProgress
  @State private var hovering = false
  @State private var missedTarget = false
  @State private var drag: CGSize = .zero
  @State private var hoveringTrash = false
  @State private var demonstrating = false
  @State private var referenceHovered: Print?
  @State private var adjustingReference = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let size = CGSize(width: 484, height: 222)
  private static let barHeight: CGFloat = 29
  private static let openWidth: CGFloat = 184
  private static let closedWidth: CGFloat = 108
  private static let strip = CGRect(x: (size.width - openWidth) / 2, y: barHeight,
    width: openWidth, height: 56)
  static let trashFrame = PinStripAccessoryPolicy.frame(strip: strip, screen: CGRect(origin: .zero, size: size))

  static func targetsTrash(_ point: CGPoint) -> Bool {
    guard let trashFrame else { return false }
    return PinStripAccessoryPolicy.contains(point, in: trashFrame)
  }

  private static func notch(pins: Bool = false) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(bottomLeadingRadius: pins ? 0 : 10, bottomTrailingRadius: pins ? 0 : 10)
  }

  static func containsEntry(_ point: CGPoint, expanded: Bool) -> Bool {
    let width = expanded ? openWidth : closedWidth
    let frame = CGRect(x: (size.width - width) / 2, y: 0, width: width, height: barHeight)
    return frame.contains(point) && notch().path(in: frame).contains(point)
  }

  static func accepts(_ point: CGPoint, for step: GuideStep) -> Bool {
    guard CGRect(origin: .zero, size: size).contains(point) else { return false }
    switch step {
    case .collect: return containsEntry(point, expanded: true)
    case .reference: return point.y >= strip.maxY
    default: return false
    }
  }

  private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }
  private var showingTools: Bool { step != .entry || hovering || (progress.completed && !progress.showingStatus) }
  private var entryWidth: CGFloat { showingTools ? Self.openWidth : Self.closedWidth }
  private var hasStrip: Bool { (step == .reference && !progress.board.pins.isEmpty) || (step == .collect && progress.completed) }
  private var isCollecting: Bool { step == .collect }
  private var isDragging: Bool { drag != .zero }

  var body: some View {
    ZStack(alignment: .top) {
      LinearGradient(colors: [Color(red: 0.27, green: 0.25, blue: 0.52),
        Color(red: 0.10, green: 0.10, blue: 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing)
      RadialGradient(colors: [Color(red: 0.58, green: 0.46, blue: 0.92).opacity(0.68), .clear],
        center: .init(x: 0.68, y: 1.18), startRadius: 0, endRadius: 234)
      if step == .search {
        search
      } else {
        desktop
        if step == .entry {
          entry
        } else {
          exercise
        }
      }
    }
    .foregroundStyle(.white)
    .frame(width: Self.size.width, height: Self.size.height)
    .animation(motion, value: progress.completed)
    .task(id: demonstrating) {
      guard demonstrating else { return }
      do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
      finishDemo()
      demonstrating = false
    }
  }

  private var desktop: some View {
    ZStack(alignment: .top) {
      HStack(spacing: 11) {
        Image(systemName: "apple.logo").accessibilityHidden(true)
        Text("访达").fontWeight(.semibold).accessibilityHidden(true)
        Spacer()
        if step == .entry {
          Button {
            progress.tools.show(nil)
            progress.showingStatus.toggle()
            if progress.showingStatus { progress.completed = true }
          } label: {
            appIcon.frame(width: 30, height: 25)
              .background(.white.opacity(progress.showingStatus ? 0.25 : 0), in: RoundedRectangle(cornerRadius: 6))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .padding(.horizontal, -6)
          .accessibilityLabel("菜单栏的设计岛图标")
          .accessibilityHint("练习找到打开灵感库和重看指南的入口")
        } else {
          appIcon.accessibilityHidden(true)
        }
        Image(systemName: "wifi").accessibilityHidden(true)
        Image(systemName: "battery.100percent").accessibilityHidden(true)
      }
      .font(.system(size: 11)).padding(.horizontal, 16)
      .frame(height: Self.barHeight).background(.white.opacity(0.1))
      VStack(spacing: 0) {
        HStack {
          WorkbenchGlyph(.eyedropper, size: 13)
          Spacer()
          WorkbenchGlyph(.screenshot, size: 12)
        }
        .opacity(showingTools ? 1 : 0)
        .padding(.horizontal, 12)
        .frame(width: entryWidth, height: Self.barHeight)
        .background(.black, in: Self.notch(pins: hasStrip))
        if hasStrip {
          HStack(spacing: 10) {
            ForEach(progress.board.pins, id: \.self) { item in
              if step == .reference && item == progress.activePrint && (isDragging || demonstrating) {
                Color.clear.frame(width: 40, height: 40)
              } else {
                Self.artwork(item, side: 40)
                  .overlay {
                    if step == .reference && progress.board.preview == item {
                      RoundedRectangle(cornerRadius: 8).strokeBorder(GuideView.accent, lineWidth: 2)
                    }
                  }
              }
            }
          }
          .frame(width: Self.strip.width, height: Self.strip.height)
          .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 11, bottomTrailingRadius: 11))
        }
      }
      .accessibilityHidden(true)
    }
    .animation(motion, value: showingTools)
  }

  private var appIcon: some View {
    Image(nsImage: WorkbenchApplicationSupport.statusBarIcon()).renderingMode(.template)
  }

  private var entryHint: String {
    if progress.showingStatus { return "从这里打开灵感库，或重看使用指南" }
    if showingTools { return "左侧取色，右侧截图" }
    if progress.foundEntry { return "再点一下右上方的设计岛图标" }
    return "试着把指针移到上方刘海"
  }

  private func toolButton(_ tool: GuideToolPractice.Tool) -> some View {
    Button {
      progress.completed = true
      progress.foundEntry = true
      progress.showingStatus = false
      progress.tools.show(tool)
    } label: {
      RoundedRectangle(cornerRadius: 5)
        .fill(.white.opacity(progress.tools.active == tool ? 0.2 : 0))
        .frame(width: 29, height: 22)
        .frame(width: 38, height: Self.barHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(tool.rawValue + "练习")
    .help("在示例图上练习" + tool.rawValue)
  }

  @ViewBuilder private var entry: some View {
    let pointToIcon = progress.showingStatus || (progress.foundEntry && !showingTools)
    ZStack {
      Button {
        progress.tools.show(nil)
        progress.completed = progress.showingStatus || !progress.completed
        progress.foundEntry = true
        progress.showingStatus = false
      } label: {
        Color.clear.frame(width: entryWidth, height: Self.barHeight).contentShape(Self.notch())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("展开取色和截图工具")
      .accessibilityHidden(showingTools)
      if showingTools {
        HStack(spacing: 0) {
          toolButton(.color)
          Spacer()
          toolButton(.capture)
        }
        .frame(width: Self.openWidth, height: Self.barHeight)
      }
    }
    .onContinuousHover { phase in
      switch phase {
      case .active(let point):
        hovering = Self.notch().path(in: CGRect(x: 0, y: 0, width: entryWidth, height: Self.barHeight)).contains(point)
        if hovering {
          progress.foundEntry = true
          progress.showingStatus = false
        }
      case .ended: hovering = false
      }
    }
    if let tool = progress.tools.active {
      GuideToolSample(tool: tool, practice: $progress.tools)
        .id(tool).padding(.top, 41)
    } else {
      VStack(spacing: 12) {
        Image(systemName: "cursorarrow")
          .font(.system(size: 30, weight: .bold))
          .rotationEffect(.degrees(22))
          .shadow(color: .black.opacity(0.44), radius: 3, y: 2)
          .offset(x: pointToIcon ? 158 : 0, y: showingTools || pointToIcon ? -17 : 0)
          .animation(motion, value: showingTools)
          .animation(motion, value: pointToIcon)
          .accessibilityHidden(true)
        Text(entryHint)
          .font(.system(size: 14, weight: .medium))
        demoButton
      }
      .padding(.top, 61)
    }
  }

  @ViewBuilder private var exercise: some View {
    if !isCollecting && progress.board.preview == nil {
      ForEach(progress.board.order, id: \.self) { item in
        if let placement = progress.board.windows[item] {
          practiceReference(item, placement: placement)
        }
      }
    }
    if !progress.completed || !isCollecting {
      if !progress.completed && !isDragging && !demonstrating && progress.board.preview == nil {
        Image(systemName: isCollecting ? "arrow.up" : "arrow.down")
          .font(.system(size: 22, weight: .medium))
          .foregroundStyle(.white.opacity(0.78))
          .padding(.top, isCollecting ? 42 : 107).accessibilityHidden(true)
      }
      if !isCollecting, isDragging, let frame = Self.trashFrame {
        trashTarget(frame)
      }
      let start = origin(for: progress.activePrint)
      let example = GuideReference().rect
      let end = isCollecting ? CGPoint(x: start.x, y: 22) : CGPoint(x: example.midX, y: example.midY)
      let side: CGFloat = isCollecting ? 77 : 40
      Self.artwork(progress.activePrint, side: demonstrating ? (isCollecting ? 40 : example.width - 6) : side)
        .shadow(color: .black.opacity(0.32), radius: isDragging ? 10 : 5, y: 4)
        .opacity(hoveringTrash ? 0.18 : isCollecting || isDragging || demonstrating ? 1 : 0)
        .offset(drag)
        .position(demonstrating ? end : start)
        .animation(motion, value: demonstrating)
        .allowsHitTesting(false).accessibilityHidden(true)
      if !demonstrating {
        ForEach(isCollecting ? [.stairs] : progress.board.pins, id: \.self) { item in
          dragSurface(for: item, side: side)
        }
      }
    }
    if let item = progress.board.preview, !isCollecting {
      preview(item)
    } else if !isDragging && !demonstrating && !adjustingReference {
      let comparing = progress.board.order.count > 1
      VStack(spacing: comparing ? 4 : 9) {
        if comparing {
          Text(progress.board.removed != nil ? "已取消固定" : "对照 \(progress.board.order.count) 张参考图")
            .font(.system(size: 11, weight: .medium))
        } else if progress.completed {
          completedHint.font(.system(size: 14, weight: .medium))
        } else {
          Text(dragHint)
            .font(.system(size: 13, weight: .medium))
        }
        demoButton
      }
      .offset(x: comparing ? -166 : (progress.board.single?.hintX ?? Self.size.width / 2) - Self.size.width / 2,
        y: comparing ? 36 : progress.completed ? 115 : isCollecting ? 161 : 143)
    }
  }

  private func origin(for item: Print) -> CGPoint {
    if isCollecting { return CGPoint(x: Self.size.width / 2, y: 117) }
    return CGPoint(x: Self.strip.midX + progress.board.offset(item), y: Self.strip.midY)
  }

  private func dragSurface(for item: Print, side: CGFloat) -> some View {
    let start = origin(for: item)
    func location(_ point: CGPoint) -> CGPoint {
      CGPoint(x: start.x + point.x - side / 2, y: start.y + point.y - side / 2)
    }
    func showPreview() {
      missedTarget = false
      referenceHovered = nil
      progress.board.togglePreview(item)
    }
    let pressed: (() -> Void)? = isCollecting ? nil : { showPreview() }
    let surface = GuideDragSurface(pressed: pressed, moved: { offset, point in
      if offset != .zero && progress.board.preview != nil { progress.board.dismissPreview() }
      drag = offset
      if progress.activePrint != item { progress.activePrint = item }
      hoveringTrash = !isCollecting && point.map { Self.targetsTrash(location($0)) } == true
    }) { _, point in
      let target = location(point)
      progress.activePrint = item
      if !isCollecting && Self.targetsTrash(target) {
        unpin(item)
      } else if Self.accepts(target, for: step) {
        missedTarget = false
        if !isCollecting { progress.board.place(item, at: target) }
        progress.completed = true
      } else {
        missedTarget = true
      }
    }
    return surface.frame(width: side, height: side).accessibilityRepresentation {
      if isCollecting {
        Button("收藏示例图片，\(item.rawValue)") { finishDemo() }
      } else {
        Button("预览图钉，\(item.rawValue)") { showPreview() }
          .accessibilityActions {
            Button("悬浮参考") { showReference(item) }
            Button("取消固定") { unpin(item) }
          }
      }
    }
    .position(start)
  }

  private func showReference(_ item: Print) {
    progress.board.place(item)
    progress.completed = progress.board.changed
    missedTarget = false
  }

  private func unpin(_ item: Print) {
    progress.board.unpin(item)
    progress.completed = progress.board.changed
    missedTarget = false
  }

  private func preview(_ item: Print) -> some View {
    ZStack {
      Button { progress.board.dismissPreview() } label: {
        Color.clear.contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityHidden(true)
      HStack(spacing: 14) {
        Self.artwork(item, side: 86).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(item.rawValue).font(.system(size: 14, weight: .semibold))
            Spacer()
            Button { progress.board.dismissPreview() } label: {
              Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel("关闭示例预览")
            .help("关闭预览（Esc）")
          }
          Text(item.tags.prefix(3).joined(separator: " · "))
            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.72))
          Spacer(minLength: 0)
          HStack(spacing: 8) {
            Button("取消固定") { unpin(item) }
              .help("保留已打开的参考图")
            Button("悬浮参考") { showReference(item) }
              .buttonStyle(.borderedProminent)
              .tint(Color(red: 0.38, green: 0.28, blue: 0.76))
              .help(progress.board.windows[item] == nil ? "打开示例参考图" : "显示已打开的参考图")
          }
        }
        .frame(width: 164, height: 86)
      }
      .padding(12)
      .background(.black.opacity(0.94), in: RoundedRectangle(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.14)).allowsHitTesting(false))
      .shadow(color: .black.opacity(0.32), radius: 6, y: 3)
    }
    .frame(width: Self.size.width, height: Self.size.height - Self.strip.maxY)
    .position(x: Self.size.width / 2, y: (Self.size.height + Self.strip.maxY) / 2)
  }

  private func trashTarget(_ frame: CGRect) -> some View {
    WorkbenchGlyph(.trash, size: 17)
      .frame(width: frame.width, height: frame.height)
      .background {
        Circle().inset(by: 1).fill(hoveringTrash ? Color(nsColor: .systemRed) : .black)
          .overlay(Circle().inset(by: 1).stroke(.white.opacity(hoveringTrash ? 0.5 : 0.2), lineWidth: 1))
      }
      .overlay(alignment: .bottom) {
        Text(hoveringTrash ? "松开取消固定" : "取消固定")
          .font(.system(size: 11, weight: .medium)).fixedSize().offset(y: 21)
      }
      .position(x: frame.midX, y: frame.midY)
      .allowsHitTesting(false).accessibilityHidden(true)
  }

  private var dragHint: String {
    if missedTarget {
      return isCollecting ? "把指针移到黑色刘海内再松手" : "拖到图钉栏下方的桌面再松手"
    }
    return isCollecting ? "把示例图片拖到刘海" : "把任意图钉拖到下方"
  }

  @ViewBuilder private var completedHint: some View {
    if isCollecting {
      Label("已固定示例图片", systemImage: "checkmark.circle.fill")
    } else if progress.board.removed != nil && progress.board.single != nil {
      Label("仅取消固定", systemImage: "checkmark.circle.fill")
    } else if progress.board.single == nil {
      Label("已取消固定，原图仍在灵感库", systemImage: "checkmark.circle.fill")
    } else if let rect = progress.board.single?.rect, abs(rect.width - GuideReference.initialSide) >= 1 {
      Label("已等比缩放", systemImage: "checkmark.circle.fill")
    } else {
      Label("拖动黑框试试缩放", systemImage: "arrow.up.left.and.arrow.down.right")
    }
  }

  private func practiceReference(_ item: Print, placement: GuideReference) -> some View {
    let rect = placement.rect
    let reference = Binding(get: { progress.board.windows[item] ?? placement }, set: { next in
      progress.board.raise(item)
      progress.board.update(next, for: item)
    })
    let hovered = Binding(get: { referenceHovered == item }, set: { active in
      if active { referenceHovered = item }
      else if referenceHovered == item { referenceHovered = nil }
    })
    return Self.artwork(item, side: rect.width - 6)
      .padding(3).background(.black, in: RoundedRectangle(cornerRadius: 9))
      .shadow(color: .black.opacity(0.38), radius: 12, y: 5)
      .overlay {
        GuideReferenceSurface(placement: reference, dragging: $adjustingReference, hovered: hovered)
      }
      .overlay(alignment: .topTrailing) {
        if referenceHovered == item && !adjustingReference {
          Button { closeReference(item) } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
              .frame(width: 20, height: 20).background(.black.opacity(0.72), in: Circle())
          }
          .buttonStyle(.plain).padding(8).help("关闭示例参考图")
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("示例参考图，\(item.rawValue)")
      .accessibilityValue("\(Int((rect.width / GuideReference.initialSide * 100).rounded()))%")
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: reference.wrappedValue.adjust(by: 10)
        case .decrement: reference.wrappedValue.adjust(by: -10)
        @unknown default: break
        }
      }
      .accessibilityAction(named: "关闭示例参考图") { closeReference(item) }
      .accessibilityActions {
        if progress.board.pins.contains(item) { Button("取消固定") { unpin(item) } }
      }
      .position(x: rect.midX, y: rect.midY)
  }

  private func closeReference(_ item: Print) {
    progress.board.close(item)
    if referenceHovered == item { referenceHovered = nil }
    progress.completed = progress.board.changed
    missedTarget = false
  }

  private func finishDemo() {
    if step == .reference { progress.board.place(progress.activePrint) }
    progress.completed = true
  }

  private func resetPractice() {
    progress.completed = false
    progress.foundEntry = false
    progress.showingStatus = false
    progress.tools = GuideToolPractice()
    missedTarget = false
    progress.activePrint = .stairs
    progress.board = GuidePinboard()
    hoveringTrash = false
    referenceHovered = nil
    adjustingReference = false
  }

  private var demoButton: some View {
    Button {
      if progress.completed { resetPractice() }
      else if step == .entry || reduceMotion { finishDemo() }
      else { demonstrating = true }
    } label: {
      Label(progress.completed ? "再试一次" : "查看演示", systemImage: progress.completed ? "arrow.counterclockwise" : "play.fill")
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 12).frame(height: 24)
        .background(.black.opacity(0.26), in: Capsule())
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityHint(progress.completed ? "重置示例" : step.headline)
  }

  private var search: some View {
    let text = progress.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let tag = progress.tag
    let filtering = tag != nil || !text.isEmpty
    let results = Print.results(for: text, tag: tag)
    let matches = results.titles
    return VStack(spacing: 11) {
      LibrarySearchPractice(query: $progress.query, tag: $progress.tag, examples: Print.examples)
        .frame(width: 318)
        .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 8))
      HStack(spacing: 14) {
        ForEach(Print.allCases, id: \.self) { item in
          let selected = filtering && matches.contains(item.rawValue)
          Button {
            withAnimation(motion) {
              if let tag, !item.tags.contains(tag) { progress.tag = nil }
              progress.query = selected && text == item.rawValue ? "" : item.rawValue
            }
          } label: {
            Self.artwork(item, side: 90)
              .padding(3)
              .overlay(RoundedRectangle(cornerRadius: 11)
                .strokeBorder(.white.opacity(selected ? 1 : 0), lineWidth: 2))
              .opacity(selected || !filtering ? 1 : 0.4)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(item.rawValue)
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityHint(item.searchDetails)
          .help(item.searchDetails)
        }
      }
      HStack(spacing: 8) {
        if !filtering {
          Text("按 ⌘F 搜索，或试试")
          examples
        } else if let subject = results.restoredQuery {
          if matches.isEmpty {
            Text("已排除全部 \(results.excludedCount) 张示例图").monospacedDigit()
          } else {
            Text("找到 \(matches.count) 张示例图").monospacedDigit()
          }
          searchExample("撤销排除", query: subject)
        } else if let tag, matches.isEmpty {
          Text("「\(tag)」下没有匹配的示例图")
          searchExample("清除搜索词", query: "")
        } else if matches.count > 1 && matches.contains(Print.stairs.rawValue)
          && (text == "橙色" || (tag != nil && text.isEmpty)) {
          Text("找到 \(matches.count) 张示例图").monospacedDigit()
          searchExample("排除阶梯", query: text.isEmpty ? "不要阶梯" : Self.filteredExample)
        } else if results.needsSubject {
          Text("补充想找的内容，例如")
          searchExample(Self.filteredExample)
        } else if matches.isEmpty {
          Text("没找到示例图，试试")
          examples
        } else {
          Text("找到 \(matches.count) 张示例图").monospacedDigit()
        }
      }
      .font(.system(size: 12))
      .frame(height: 26)
    }
    .frame(height: Self.size.height)
  }

  static let filteredExample = "橙色，不要阶梯"

  @ViewBuilder private var examples: some View {
    searchExample("橙色")
    searchExample("建筑")
    searchExample("海浪")
  }

  private func searchExample(_ label: String, query example: String? = nil) -> some View {
    let value = example ?? label
    let help = value.isEmpty ? "清除搜索词，保留标签筛选" : "搜索「\(value)」"
    return Button { withAnimation(motion) { progress.query = value } } label: {
      Text(label).fontWeight(.medium)
        .padding(.horizontal, 10).frame(height: 24)
        .background(.black.opacity(0.26), in: Capsule())
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityHint(help)
  }

  typealias Print = LibraryPracticeImage

  static func artwork(_ item: Print, side: CGFloat) -> some View {
    item.artwork(side: side)
  }
}

/// The hit area stays at the start point while the artwork follows the pointer.
/// This keeps coordinates stable even when the user grabs a corner of the tile.
struct GuideDragSurface: NSViewRepresentable {
  let pressed: (() -> Void)?
  var cursor: NSCursor = .openHand
  let moved: (CGSize, CGPoint?) -> Void
  let dropped: (CGPoint, CGPoint) -> Void

  func makeNSView(context: Context) -> Surface { Surface() }

  func updateNSView(_ view: Surface, context: Context) {
    view.cursor = cursor
    view.pressed = pressed
    view.moved = moved
    view.dropped = dropped
  }

  final class Surface: NSView {
    var pressed: (() -> Void)?
    var moved: ((CGSize, CGPoint?) -> Void)?
    var dropped: ((CGPoint, CGPoint) -> Void)?
    var cursor: NSCursor = .openHand
    private var origin: CGPoint?
    private var dragged = false
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func mouseDown(with event: NSEvent) {
      origin = convert(event.locationInWindow, from: nil)
      dragged = false
      (window as? GuidePanel)?.practiceDrag = self
    }
    override func mouseDragged(with event: NSEvent) {
      guard let origin else { return }
      let point = convert(event.locationInWindow, from: nil)
      // Match the four-point drag threshold used by the live pin strip.
      guard dragged || hypot(point.x - origin.x, point.y - origin.y) >= 4 else { return }
      dragged = true
      moved?(CGSize(width: point.x - origin.x, height: point.y - origin.y), point)
    }
    override func mouseUp(with event: NSEvent) {
      guard let start = origin else { return }
      (window as? GuidePanel)?.practiceDrag = nil
      let point = convert(event.locationInWindow, from: nil)
      origin = nil
      if !dragged, let pressed, bounds.contains(point), hypot(point.x - start.x, point.y - start.y) < 4 {
        pressed()
        return
      }
      moved?(.zero, nil)
      dropped?(start, point)
    }
    override func cancelOperation(_ sender: Any?) {
      (window as? GuidePanel)?.practiceDrag = nil
      origin = nil
      moved?(.zero, nil)
    }
  }
}
