import IslandCore
import SwiftUI
import WorkbenchKit

/// Toolbar controls share the contour drawn beneath the content windows.
/// The camera gap and its adjacent icons stay anchored as the wings resize.
struct NotchUnifiedToolbar: View {
  @ObservedObject var panel: DesignerNotchPanel
  @ObservedObject var session: WorkbenchSession

  var body: some View {
    let outline = panel.visual.outline
    let canvas = panel.visual.toolbarCanvas

    HStack(spacing: 0) {
      NotchFunctionWing(panel: panel, session: session, music: panel.music, terminal: session.terminal, left: true)
      Color.clear
        .frame(width: min(panel.layout.notchWidth, outline.header.width))
        .allowsHitTesting(false).accessibilityHidden(true)
      NotchFunctionWing(panel: panel, session: session, music: panel.music, terminal: session.terminal, left: false)
    }
    .padding(.leading, max(0, outline.header.minX - canvas.minX))
    .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
    .clipShape(IslandOutlineSlice(outline: outline, canvas: canvas))
    .ignoresSafeArea()
    .preferredColorScheme(.dark)
  }
}

/// Primary capture tools stay beside the camera; expanded space exposes workbench navigation.
struct NotchFunctionWing: View {
  @ObservedObject var panel: DesignerNotchPanel
  @ObservedObject var session: WorkbenchSession
  @ObservedObject var music: AppleMusicMonitor
  @ObservedObject var terminal: EmbeddedTerminalSession
  let left: Bool
  @State private var dropTargeted = false

  private var fitsMusicAndEyedropper: Bool { left && panel.toolbarReservesMusicSlot }
  private var unavailableReason: String? {
    if session.isScreenInteracting { return session.isCapturing ? "正在截图" : "正在取色" }
    if music.choosingLyrics { return "正在选择歌词文件" }
    if session.isPresentingDialog { return "请先关闭当前对话框" }
    if session.isImporting { return "资料库正在处理素材" }
    return nil
  }

  private var actions: [NotchToolbarAction] {
    let capacity = panel.expandedToolbarLayout ?? panel.layout
    return NotchToolbarAction.visible(
      left: left, expanded: panel.retainsExpandedContent,
      availableWidth: left
        ? capacity.wingWidth - (fitsMusicAndEyedropper ? panel.layout.musicActionSpacing : 0) : capacity.rightWingWidth,
      buttonWidth: panel.layout.toolbarActionWidth,
      showsCollapse: panel.presentation.showsToolbarCollapse(playback: music.state.playback),
      compactMusic: panel.compactMusicShown)
  }

  var body: some View {
    let visible = actions
    let width = max(0, panel.visualWingWidth(left: left))
    let toolsWidth = NotchToolbarAction.toolsWidth(
      for: visible, wingWidth: width, buttonWidth: panel.layout.toolbarActionWidth)
    HStack(spacing: NotchToolbarAction.spacing) {
      toolButtons(visible.filter { $0 != .collapse })
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: toolsWidth, alignment: left ? .trailing : .leading)
        .clipped()
        .contentShape(Rectangle())
      if visible.last == .collapse { functionButton(.collapse) }
    }
    .frame(
      width: width, height: panel.visual.outline.header.height,
      alignment: left ? .trailing : .leading)
    .overlay(alignment: left ? .trailing : .leading) {
      if left { musicButton } else { idlePlaybackButton }
    }
    .clipped()
    .contentShape(Rectangle())
    .foregroundStyle(.white)
    .disabled(unavailableReason != nil)
    .onHover { panel.hover($0) }
    .onChange(of: dropTargeted) { _, targeted in if targeted { panel.revealForDrop() } }
    .onDrop(of: WorkbenchSession.acceptedDropTypes, isTargeted: $dropTargeted) { providers in
      let accepted = session.acceptDrop(providers, pinImages: true)
      if accepted || session.isPresentingDialog { panel.revealForDrop() }
      return accepted
    }
  }

  private func toolButtons(_ actions: [NotchToolbarAction]) -> some View {
    HStack(spacing: NotchToolbarAction.spacing) {
      ForEach(actions) { action in
        if action == .eyedropper && fitsMusicAndEyedropper {
          Color.clear.frame(width: panel.layout.toolbarActionWidth)
            .accessibilityHidden(true).allowsHitTesting(false)
        }
        if action == .playPause {
          playbackButton(opacity: panel.visual.toolsOpacity, interactive: panel.interaction.toolbarShown)
        } else {
          functionButton(action)
        }
      }
    }
  }

  private var musicButton: some View {
    let reason = unavailableReason ?? (session.isDraggingPinnedImage ? "正在拖动图钉" : nil)
    let info = NotchToolInformation("Apple Music 播放卡", help: "打开 Apple Music 播放卡", unavailable: reason)
    let tools = panel.visual.toolsOpacity
    let idle = music.state.showsActivity ? 1 - tools : 0
    let active = fitsMusicAndEyedropper ? tools * (music.state.showsActivity ? 1 : panel.visual.extraToolbarOpacity) : 0
    let opacity = min(panel.visual.toolbarOpacity, idle + active)
    return Button {
      _ = panel.openMusicCard()
    } label: {
      WorkbenchGlyph(.music, size: panel.layout.toolbarSymbolSize(16))
    }
    .buttonStyle(NotchToolStyle(restingOpacity: 0.16 * panel.visual.expandedMusicOpacity,
      interactive: opacity > 0.5))
    .frame(width: panel.layout.toolbarActionWidth, height: panel.layout.toolbarHeight)
    .modifier(NotchToolHelp(text: info.help))
    .accessibilityLabel(info.label)
    .disabled(!info.enabled)
    .onHover { if $0 && opacity > 0.5 { panel.enteredOtherToolbarTool() } }
    .padding(.trailing, panel.musicToolbarInset)
    .opacity(Double(opacity))
    .allowsHitTesting(opacity > 0.5)
    .accessibilityHidden(opacity <= 0.5)
  }

  @ViewBuilder private var idlePlaybackButton: some View {
    if music.state.canControl {
      let opacity = min(panel.visual.toolbarOpacity, 1 - panel.visual.toolsOpacity)
      playbackButton(opacity: opacity, interactive: !panel.interaction.toolbarShown)
    }
  }

  private func playbackButton(opacity: CGFloat, interactive: Bool) -> some View {
    let playback = music.state.playback
    let info = NotchToolInformation.playback(playback, busy: music.busy, unavailable: unavailableReason)
    let visible = interactive && opacity > 0.5
    return Button { music.control(.playPause) } label: {
      WorkbenchGlyph(playback?.playPauseSymbol ?? .play, size: panel.layout.toolbarSymbolSize(14))
    }
    .buttonStyle(NotchToolStyle(interactive: visible))
    .frame(width: panel.layout.toolbarActionWidth, height: panel.layout.toolbarHeight)
    .modifier(NotchToolHelp(text: info.help)).accessibilityLabel(info.label)
    .onHover { if $0 && visible { panel.enteredOtherToolbarTool() } }
    .disabled(!info.enabled)
    .opacity(Double(opacity))
    .allowsHitTesting(visible)
    .accessibilityHidden(!visible)
  }

  private func functionButton(_ action: NotchToolbarAction) -> some View {
    let isContextual = action.tab != nil
    let opacity = action == .collapse ? panel.visual.stripOpacity :
      isContextual ? panel.visual.extraToolbarOpacity : panel.visual.toolsOpacity
    let isInteractive = opacity > 0.1 && panel.interaction.toolbarShown
      && (!isContextual || panel.expanded)
      && (action != .collapse || panel.presentation != .compact)

    let selected = action.tab.map { panel.expanded && session.selectedTab == $0 } ?? false
    let pickerIssue = action == .eyedropper ? session.colorSamplingUnavailableReason : nil
    let info = action.information(screenshot: session.screenshotAction,
      hasRecentColors: !session.recentColors.isEmpty,
      unavailable: unavailableReason ?? pickerIssue,
      terminalPhase: terminal.phase)
    return Button {
      switch action {
      case .eyedropper: session.pickColor()
      case .screenshot: session.startScreenshot(revealShelf: false)
      case .collapse: panel.foldFromToolbar()
      default:
        if let tab = action.tab { panel.selectFunction(tab) }
      }
    } label: {
      WorkbenchGlyph(action.symbol, size: panel.layout.toolbarSymbolSize(action.symbolSize))
        .frame(width: 18, height: 18)
    }
    .buttonStyle(NotchToolStyle(selected: selected, interactive: isInteractive))
    .modifier(NotchToolHelp(text: info.help))
    .accessibilityLabel(info.label)
    .disabled(!info.enabled)
    .accessibilityAddTraits(selected ? [.isSelected] : [])
    .frame(width: panel.layout.toolbarActionWidth, height: panel.layout.toolbarHeight)
    .opacity(Double(opacity))
    .onHover { hovering in
      if action == .eyedropper { panel.colorHistoryHover(hovering) }
      else if hovering && isInteractive { panel.enteredOtherToolbarTool() }
    }
    .contextMenu {
      if action == .eyedropper {
        if session.recentColors.isEmpty { Text("暂无最近取色") }
        ForEach(session.recentColors) { color in
          Button("复制 " + color.hex) { session.copyColor(color) }
        }
      }
    }
    .allowsHitTesting(isInteractive)
    .accessibilityHidden(!isInteractive)
  }
}

private struct NotchToolHelp: ViewModifier {
  let text: String?
  @ViewBuilder func body(content: Content) -> some View {
    if let text { content.help(text) } else { content }
  }
}

struct IslandRoundButtonStyle: ButtonStyle {
  var restingOpacity: Double = 0

  func makeBody(configuration: Configuration) -> some View {
    IslandRoundButtonFace(configuration: configuration, restingOpacity: restingOpacity)
  }
}

private struct IslandRoundButtonFace: View {
  let configuration: ButtonStyleConfiguration
  let restingOpacity: Double
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false

  var body: some View {
    let high = contrast == .increased
    let highlight = configuration.isPressed ? (high ? 0.30 : 0.22) : hovering ? (high ? 0.20 : 0.12) : 0
    configuration.label
      .background(.white.opacity(restingOpacity + (enabled ? highlight : 0)), in: Circle())
      .contentShape(Circle())
      .opacity(enabled ? 1 : 0.45)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovering)
      .onHover { hovering = $0 }
      .onDisappear { hovering = false }
  }
}

private struct NotchToolStyle: ButtonStyle {
  var selected = false
  var restingOpacity: Double = 0
  let interactive: Bool

  func makeBody(configuration: Configuration) -> some View {
    NotchToolFace(configuration: configuration, style: self)
  }
}

/// The idle and expanded playback controls coexist during transitions. Each owns its hover.
private struct NotchToolFace: View {
  let configuration: ButtonStyleConfiguration
  let style: NotchToolStyle
  @State private var hovering = false
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.pixelLength) private var pixelLength
  @Environment(\.isEnabled) private var isEnabled
  private var active: Bool { isEnabled && style.interactive }
  private var fill: Double {
    let high = contrast == .increased
    let base = style.selected ? (high ? 0.28 : 0.18) : style.restingOpacity
    guard active else { return base }
    if configuration.isPressed { return high ? 0.42 : 0.32 }
    if hovering { return base > 0 ? (high ? 0.35 : 0.24) : (high ? 0.20 : 0.12) }
    return base
  }

  var body: some View {
    configuration.label
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let high = contrast == .increased
        shape.fill(.white.opacity(fill))
          .overlay {
            if style.selected {
              shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(high ? 0.8 : 0.25), .white.opacity(high ? 0.6 : 0.08)],
                  startPoint: .top, endPoint: .bottom),
                lineWidth: high ? 1 : pixelLength)
            }
          }
          .frame(maxWidth: 28, maxHeight: 28)
          .padding(2)
          .allowsHitTesting(false)
      }
      .contentShape(Rectangle())
      .opacity(isEnabled ? 1 : 0.45)
      .onHover { hovering = $0 && style.interactive }
      .onChange(of: style.interactive) { _, interactive in if !interactive { hovering = false } }
      .onDisappear { hovering = false }
  }
}
