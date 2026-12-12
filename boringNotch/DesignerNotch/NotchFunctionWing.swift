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
      NotchFunctionWing(panel: panel, session: session, music: panel.music, left: true)
      Color.clear
        .frame(width: panel.layout.hasNotch ? min(panel.layout.hardwareWidth, outline.header.width) : 0)
        .allowsHitTesting(false).accessibilityHidden(true)
      NotchFunctionWing(panel: panel, session: session, music: panel.music, left: false)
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
  let left: Bool
  @State private var dropTargeted = false
  @State private var hoveringPlayback = false

  private var fitsMusicAndEyedropper: Bool { left && panel.toolbarReservesMusicSlot }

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
    .fixedSize(horizontal: true, vertical: false)
    .frame(
      width: max(0, panel.visualWingWidth(left: left)), height: panel.visual.outline.header.height,
      alignment: left ? .trailing : .leading)
    .overlay(alignment: left ? .trailing : .leading) {
      if left { musicButton } else { idlePlaybackButton }
    }
    .clipped()
    .contentShape(Rectangle())
    .foregroundStyle(.white)
    .disabled(session.isPresentingDialog || session.isScreenInteracting || session.isImporting)
    .onHover { panel.hover($0) }
    .onChange(of: dropTargeted) { _, targeted in if targeted { panel.revealForDrop() } }
    .onDrop(of: WorkbenchSession.acceptedDropTypes, isTargeted: $dropTargeted) { providers in
      let accepted = session.acceptDrop(providers, pinImages: true)
      if accepted || session.isPresentingDialog { panel.revealForDrop() }
      return accepted
    }
    .overlay(Rectangle().stroke(dropTargeted ? Color.purple : .clear, lineWidth: 1))
  }

  private var musicButton: some View {
    let tools = panel.visual.toolsOpacity
    let idle = music.state.showsActivity ? 1 - tools : 0
    let active = fitsMusicAndEyedropper ? tools * (music.state.showsActivity ? 1 : panel.visual.extraToolbarOpacity) : 0
    let opacity = min(panel.visual.toolbarOpacity, idle + active)
    return Button {
      _ = panel.openMusicCard()
    } label: {
      WorkbenchGlyph(.music, size: 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(0.16 * panel.visual.expandedMusicOpacity), in: RoundedRectangle(cornerRadius: 5))
        .padding(3).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .frame(width: panel.layout.toolbarActionWidth, height: panel.layout.toolbarHeight)
    .padding(.trailing, panel.musicToolbarInset)
    .opacity(Double(opacity))
    .allowsHitTesting(opacity > 0.5)
    .accessibilityHidden(opacity <= 0.5)
    .help("打开 Apple Music 播放卡")
    .accessibilityLabel("Apple Music 播放卡")
  }

  @ViewBuilder private var idlePlaybackButton: some View {
    if music.state.canControl {
      let opacity = min(panel.visual.toolbarOpacity, 1 - panel.visual.toolsOpacity)
      playbackButton(opacity: opacity, interactive: !panel.interaction.toolbarShown)
    }
  }

  private func playbackButton(opacity: CGFloat, interactive: Bool) -> some View {
    let playback = music.state.playback
    let available = music.state.canControl
    let label = available ? playback?.playPauseLabel ?? "播放或暂停" : "播放或暂停不可用"
    return Button { music.control(.playPause) } label: {
      WorkbenchGlyph(playback?.playPauseSymbol ?? .play, size: 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(available && hoveringPlayback ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 5))
        .padding(3).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .frame(width: panel.layout.toolbarActionWidth, height: panel.layout.toolbarHeight)
    .disabled(!available || music.busy)
    .onHover { hoveringPlayback = $0 }
    .opacity(Double(opacity) * (available ? 1 : 0.42))
    .allowsHitTesting(interactive && opacity > 0.5)
    .accessibilityHidden(!interactive || opacity <= 0.5)
    .help(label).accessibilityLabel(label)
  }

  private func functionButton(_ action: NotchToolbarAction) -> some View {
    let isContextual = action.tab != nil
    let opacity = action == .collapse ? panel.visual.stripOpacity :
      isContextual ? panel.visual.extraToolbarOpacity : panel.visual.toolsOpacity
    let isInteractive = opacity > 0.1 && panel.interaction.toolbarShown
      && (!isContextual || panel.expanded)
      && (action != .collapse || panel.presentation != .compact)

    return NotchFunctionButton(
      title: action.title,
      selected: action.tab.map { panel.expanded && session.selectedTab == $0 } ?? false,
      action: {
        switch action {
        case .eyedropper: session.pickColor()
        case .screenshot: session.startScreenshot(revealShelf: false)
        case .collapse: panel.foldFromToolbar()
        default:
          if let tab = action.tab { panel.selectFunction(tab) }
        }
      }
    ) {
      WorkbenchGlyph(action.symbol, size: action.symbolSize)
    }
    .frame(width: panel.layout.toolbarActionWidth, height: panel.layout.toolbarHeight)
    .opacity(Double(opacity))
    .onHover { hovering in
      if action == .eyedropper { panel.colorHistoryHover(hovering) }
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

private struct NotchFunctionButton<Glyph: View>: View {
  let title: String
  let selected: Bool
  let action: () -> Void
  @ViewBuilder var glyph: () -> Glyph
  @State private var hovering = false
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.isEnabled) private var isEnabled
  var body: some View {
    Button(action: action) {
      glyph().frame(width: 18, height: 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
          .white.opacity(selected ? (contrast == .increased ? 0.28 : 0.18) : hovering ? 0.10 : 0),
          in: RoundedRectangle(cornerRadius: 5)
        )
        .overlay(alignment: .bottom) {
          if selected { Capsule().fill(.white).frame(width: 9, height: 2).padding(.bottom, 2) }
        }.padding(3).contentShape(Rectangle())
    }.buttonStyle(.plain).opacity(isEnabled ? 1 : 0.45).help(title).accessibilityLabel(title)
      .accessibilityAddTraits(selected ? [.isSelected] : [])
      .onHover { hovering = $0 }
  }
}
