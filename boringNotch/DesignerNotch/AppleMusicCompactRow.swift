import SwiftUI
import WorkbenchKit

@MainActor struct AppleMusicCoverButton: View {
  let data: Data?
  let size: CGFloat
  let targetSize: CGFloat
  let compact: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    let title = compact ? "展开音乐卡片" : "缩小音乐卡片"
    let compactIcon = min(11, size * 0.75)
    Button(action: action) {
      ZStack {
        Rectangle().fill(.white.opacity(0.09))
        if let data, let cover = NSImage(data: data) {
          let artwork = Image(nsImage: cover).resizable()
          if compact { artwork.scaledToFit() } else { artwork.scaledToFill() }
        } else {
          WorkbenchGlyph(.music, size: compact ? compactIcon : 24)
            .foregroundStyle(.white.opacity(0.72))
        }
        if hovering {
          Rectangle().fill(.black.opacity(0.55))
          WorkbenchGlyph(compact ? .expand : .shrink, size: compact ? compactIcon : 19)
            .foregroundStyle(.white)
        }
      }
      .frame(width: size, height: size)
      .clipShape(RoundedRectangle(cornerRadius: compact ? 4 : 11))
      .accessibilityHidden(true)
      .frame(width: targetSize, height: targetSize)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .accessibilityHint("通过歌曲封面切换尺寸")
    .help(title)
    .onHover { hovering = $0 }
    .onDisappear { hovering = false }
  }
}

@MainActor struct AppleMusicCompactRow: View {
  @ObservedObject var music: AppleMusicMonitor
  let height: CGFloat
  let coverColumnWidth: CGFloat
  let coverLeading: CGFloat
  let expand: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let metrics = CompactMusicRowMetrics(height: height, columnWidth: coverColumnWidth,
      coverLeading: coverLeading)
    HStack(spacing: 6) {
      if metrics.coverTarget.width > 0 {
        AppleMusicCoverButton(data: music.state.track?.details?.artwork,
          size: metrics.coverSize, targetSize: metrics.coverTarget.width, compact: true,
          action: expand)
          .padding(.leading, metrics.coverTarget.minX)
          .frame(width: metrics.coverColumnSpan, alignment: .leading)
      }
      lyrics(height: metrics.lyricHeight)
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: metrics.lyricHeight)
    }
    .padding(.trailing, metrics.edgeInset)
    .frame(maxWidth: .infinity).frame(height: height)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("紧凑音乐卡片")
  }

  @ViewBuilder private func lyrics(height: CGFloat) -> some View {
    if !music.state.showsActivity {
      status(music.state.statusText)
    } else if let message = music.lyricImportMessage {
      status(message)
    } else {
      switch music.currentLyrics {
      case .none:
        Color.clear.accessibilityHidden(true)
      case .untimed:
        status("歌词无法同步")
      case .unavailable:
        status("暂无同步歌词")
      case .timed(let lines):
        if let progress = music.state.track?.details?.progress {
          synchronizedLine(lines, progress: progress, height: height)
            .id(music.state.track?.details?.trackID)
        } else {
          status("歌词暂不可用")
        }
      }
    }
  }

  private func status(_ message: String) -> some View {
    HStack(spacing: 7) {
      if let title = music.state.track?.title {
        WorkbenchFittingText(title, truncation: .tail).foregroundStyle(.white)
      }
      WorkbenchFittingText(message, truncation: .tail).foregroundStyle(.white.opacity(0.72)).layoutPriority(1)
    }
    .font(.caption)
  }

  private func synchronizedLine(
    _ lines: [AppleMusicLyrics.Line], progress: AppleMusicProgress, height: CGFloat
  ) -> some View {
    let playing = music.state.playback == .playing
    let tint = music.state.track?.details?.lyricTint
    return TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !playing)) { _ in
      let elapsed = progress.displayedPosition(at: ProcessInfo.processInfo.systemUptime, playing: playing)
      let line = AppleMusicLyrics.activeLine(in: lines, at: elapsed)
      ZStack {
        if let line {
          let scroll = CompactLyricMotion.interval(for: line, trackDuration: progress.duration)
          CompactLyricLine(text: line.text, elapsed: elapsed - scroll.lowerBound,
            duration: scroll.upperBound - scroll.lowerBound, tint: tint, reduceMotion: reduceMotion)
            .id(line.time)
            .transition(CompactLyricFlip.transition(reduceMotion: reduceMotion))
        }
      }
      .frame(maxWidth: .infinity).frame(height: height)
      .clipped()
      .animation(reduceMotion ? nil : .timingCurve(0.24, 0.64, 0.28, 1, duration: 0.28), value: line)
    }
  }
}

struct CompactMusicRowMetrics {
  let coverSize: CGFloat
  let coverTarget: CGRect
  let coverColumnSpan: CGFloat
  let lyricHeight: CGFloat
  let edgeInset: CGFloat

  init(height: CGFloat, columnWidth: CGFloat, coverLeading: CGFloat) {
    let referenceCoverSize = max(1, min(columnWidth - 8, height - 10))
    let coverColumnCenter = coverLeading + columnWidth / 2
    edgeInset = min(12, max(0, coverColumnCenter - referenceCoverSize / 2))
    let inset = min(max(0, (height - 1) / 2), max(edgeInset, (height - columnWidth) / 2))
    coverSize = max(1, height - 2 * inset)
    // Reserve the original lyric column, but center all button interactions on the artwork.
    coverColumnSpan = max(0, coverLeading + columnWidth)
    let side = max(0, min(columnWidth, height, max(coverSize, 2 * coverColumnSpan - height)))
    let margin = (height - side) / 2
    coverTarget = CGRect(x: min(margin, coverColumnSpan - side), y: margin, width: side, height: side)
    lyricHeight = max(1, height - 8)
  }
}

struct CompactLyricFlip: ViewModifier, Animatable {
  let isInsertion: Bool
  nonisolated var progress: CGFloat

  nonisolated var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  var appearance: (offset: CGFloat, blur: CGFloat, opacity: Double) {
    let amount = min(1, max(0, progress))
    return ((isInsertion ? 9 : -9) * amount, (isInsertion ? 6 : 7) * amount, Double(1 - amount))
  }

  func body(content: Content) -> some View {
    content.blur(radius: appearance.blur)
      .opacity(appearance.opacity)
      .offset(y: appearance.offset)
  }

  static func transition(reduceMotion: Bool) -> AnyTransition {
    guard !reduceMotion else { return .identity }
    return .asymmetric(insertion: transition(isInsertion: true), removal: transition(isInsertion: false))
  }

  private static func transition(isInsertion: Bool) -> AnyTransition {
    .modifier(active: Self(isInsertion: isInsertion, progress: 1),
      identity: Self(isInsertion: isInsertion, progress: 0))
  }
}

private struct CompactLyricLine: View {
  let text: String
  let elapsed: TimeInterval
  let duration: TimeInterval
  let tint: LyricArtworkTint?
  let reduceMotion: Bool
  @State private var measuredWidth: CGFloat = 0
  @Environment(\.colorSchemeContrast) private var contrast

  private var textColor: Color {
    let opacity = contrast == .increased ? 0.98 : 0.90
    guard let tint else { return .white.opacity(opacity) }
    return Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue, opacity: opacity)
  }

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let overflow = CompactLyricMotion.overflow(textWidth: measuredWidth, viewportWidth: width)
      let distance = CompactLyricMotion.distance(overflow: overflow, elapsed: elapsed, duration: duration)
      let label = Text(text).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        .foregroundStyle(textColor)
      if reduceMotion {
        ViewThatFits(in: .horizontal) {
          label.fixedSize(horizontal: true, vertical: false)
          label.truncationMode(.tail).help(text)
        }
        .frame(width: width, height: geometry.size.height)
      } else {
        label
          .fixedSize(horizontal: true, vertical: false)
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { measuredWidth = $0 }
          .offset(x: -distance)
          .animation(nil, value: distance)
          .frame(width: width, height: geometry.size.height, alignment: overflow > 0 ? .leading : .center)
          .clipped()
          .opacity(measuredWidth > 0 ? 1 : 0)
          .overlay {
            if overflow > 0 {
              // Keep help inside the lyric viewport even as the long line scrolls.
              Color.clear.contentShape(Rectangle()).help(text)
            }
          }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(text)
  }
}

enum CompactLyricMotion {
  static func interval(for line: AppleMusicLyrics.Line, trackDuration: TimeInterval) -> ClosedRange<TimeInterval> {
    let start = max(0, line.time)
    // Preserve explicit TTML timing. Long instrumental gaps shouldn't slow an LRC line down.
    let end = line.end ?? min(line.nextTime ?? trackDuration, start + 4)
    return start...max(start, min(end, trackDuration))
  }

  static func overflow(textWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
    let overflow = textWidth - viewportWidth
    return overflow > 0.5 ? overflow : 0
  }

  static func distance(overflow: CGFloat, elapsed: TimeInterval, duration: TimeInterval) -> CGFloat {
    guard overflow > 0, duration > 0 else { return 0 }
    let lead = min(0.45, duration * 0.18)
    let tail = min(0.28, duration * 0.12)
    let progress = min(1, max(0, (elapsed - lead) / (duration - lead - tail)))
    return overflow * CGFloat(progress * progress * (3 - 2 * progress))
  }
}
