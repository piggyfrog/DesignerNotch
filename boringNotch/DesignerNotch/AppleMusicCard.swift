import SwiftUI
import WorkbenchKit

private let musicSecondaryText = Color.white.opacity(0.78)

enum MusicCardMetrics {
  static let inset: CGFloat = 14
  static let coverSize: CGFloat = 102
  static let idleRowHeight: CGFloat = 68
  static let columnGap: CGFloat = 14
  static let playbackButtonSize: CGFloat = 34
  static let playbackButtonGap: CGFloat = 12
  // Reserve the two text lines and the time readout while track details load.
  static let trackInfoHeight: CGFloat = 35
  static let progressTrackHeight: CGFloat = 15
  static let rowGap: CGFloat = 9
  static let feedbackHeight: CGFloat = 24
}

@MainActor struct AppleMusicCard: View {
  @ObservedObject var music: AppleMusicMonitor
  let usesHorizontalLayout: Bool
  let compact: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: MusicCardMetrics.rowGap) {
      if !music.state.showsActivity {
        HStack(spacing: MusicCardMetrics.columnGap) {
          cover(size: usesHorizontalLayout ? MusicCardMetrics.idleRowHeight : 56)
          VStack(alignment: .leading, spacing: 7) {
            trackInfo
            controls
          }
        }
        .frame(height: MusicCardMetrics.idleRowHeight)
      } else if usesHorizontalLayout {
        HStack(alignment: .top, spacing: MusicCardMetrics.columnGap) {
          cover(size: MusicCardMetrics.coverSize)
          VStack(alignment: .leading, spacing: 0) {
            trackInfo
              .frame(minHeight: MusicCardMetrics.trackInfoHeight, alignment: .topLeading)
            Spacer(minLength: 1)
            controls
            Spacer(minLength: 2)
            progressBar
          }
          .frame(height: MusicCardMetrics.coverSize)
        }
      } else {
        HStack(spacing: 12) {
          cover(size: 52)
          trackInfo.frame(minHeight: MusicCardMetrics.trackInfoHeight, alignment: .topLeading)
        }
        progressBar
        controls
      }
      if music.commandFailed {
        Text("播放控制失败")
          .font(.caption).foregroundStyle(musicSecondaryText)
          .frame(height: MusicCardMetrics.feedbackHeight - MusicCardMetrics.rowGap)
      }
    }
    .padding(MusicCardMetrics.inset)
    .frame(maxWidth: .infinity, alignment: .leading)
    .foregroundStyle(.white)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Apple Music 播放卡")
  }

  private var progressBar: some View {
    let details = music.state.track?.details
    return AppleMusicProgressBar(progress: details?.progress, trackID: details?.trackID,
      playing: music.state.playback == .playing, interaction: music.interaction, seek: music.seek)
      // A drag belongs to the original track, even when the player advances under the pointer.
      .id(details?.trackID)
  }

  private var trackInfo: some View {
    VStack(alignment: .leading, spacing: 3) {
      WorkbenchFittingText(music.state.track?.title ?? music.state.statusText, truncation: .tail)
        .font(.system(size: 15, weight: .semibold))
      if let subtitle = music.lyricImportMessage ?? music.state.track?.artist {
        WorkbenchFittingText(subtitle, truncation: .tail)
          .font(.caption).foregroundStyle(musicSecondaryText)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func cover(size: CGFloat) -> some View {
    AppleMusicCoverButton(data: music.state.track?.details?.artwork, size: size, targetSize: size,
      compact: false, action: compact)
  }

  @ViewBuilder private var controls: some View {
    switch music.state {
    case .notRunning:
      Button("打开音乐", action: AppleMusicMonitor.openMusic)
        .buttonStyle(.bordered)
    case .needsPermission:
      Button("允许音乐访问") { music.requestAccess() }
        .buttonStyle(.bordered).disabled(music.busy)
    case .denied:
      Button("打开自动化设置", action: AppleMusicMonitor.openAutomationSettings)
        .buttonStyle(.bordered)
    case .unavailable:
      Button("重新读取") { music.refresh() }.buttonStyle(.bordered)
    case .checking:
      ProgressView().controlSize(.small).accessibilityLabel("正在读取播放状态")
    case .player(.stopped, _):
      Button("打开音乐", action: AppleMusicMonitor.openMusic)
        .buttonStyle(.bordered)
    case .player(let playback, _):
      HStack(spacing: MusicCardMetrics.playbackButtonGap) {
        playbackButton(.previous, image: .previous, label: "上一首")
        playbackButton(.playPause, image: playback.playPauseSymbol, label: playback.playPauseLabel,
          prominent: true)
        playbackButton(.next, image: .next, label: "下一首")
      }
      .frame(maxWidth: .infinity)
      .disabled(!music.state.canControl || music.busy)
    }
  }

  private func playbackButton(
    _ control: AppleMusicControl, image: WorkbenchSymbol, label: String, prominent: Bool = false
  ) -> some View {
    let info = NotchToolInformation.musicControl(label, busy: music.busy)
    return Button { music.control(control) } label: {
      WorkbenchGlyph(image, size: prominent ? 17 : 14)
        .frame(width: MusicCardMetrics.playbackButtonSize, height: MusicCardMetrics.playbackButtonSize)
    }
    .buttonStyle(IslandRoundButtonStyle(restingOpacity: prominent ? 0.17 : 0.06))
    .help(info.help ?? label).accessibilityLabel(label)
  }
}

@MainActor struct AppleMusicProgressBar: View {
  let progress: AppleMusicProgress?
  let trackID: String?
  let playing: Bool
  let interaction: AppleMusicInteraction?
  let seek: (TimeInterval, String) -> Void
  @State private var draft: MusicProgressDraft?
  @State private var showsRemaining = false

  var body: some View {
    if let progress {
      let target = interaction?.seekTarget(for: trackID, duration: progress.duration)
      TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !playing || draft != nil || target != nil)) { _ in
        let current = progress.displayedPosition(at: ProcessInfo.processInfo.systemUptime, playing: playing)
        // Keep the thumb and both labels together until Music has answered the seek.
        let position = min(draft?.position ?? target ?? current, progress.duration)
        let times = MusicProgressTimes(position: position, duration: progress.duration)
        VStack(spacing: 3) {
          if let trackID {
            Slider(value: Binding(get: { position }, set: { value in
              if draft != nil {
                draft?.position = value
              } else {
                seek(value, trackID)
              }
            }), in: 0...progress.duration, onEditingChanged: { isEditing in
              if isEditing {
                draft = MusicProgressDraft()
              } else {
                let value = draft?.position
                draft = nil
                if let value { seek(value, trackID) }
              }
            })
            .frame(height: MusicCardMetrics.progressTrackHeight)
            .disabled(interaction != nil)
            .overlay {
              if interaction != nil {
                Color.clear.contentShape(Rectangle())
                  .help(target == nil ? "正在更新播放状态" : "正在跳转到 \(times.elapsed)")
                  .accessibilityHidden(true)
              }
            }
            .accessibilityLabel("播放进度")
            .accessibilityValue(times.accessibilityValue)
          } else {
            ProgressView(value: position, total: progress.duration)
              .frame(height: MusicCardMetrics.progressTrackHeight)
              .contentShape(Rectangle())
              .help("当前曲目无法调整进度")
              .accessibilityLabel("播放进度")
              .accessibilityValue(times.accessibilityValue)
          }
          MusicProgressLabels(times: times, showsRemaining: showsRemaining) { showsRemaining = $0 }
        }
        .controlSize(.small).tint(.white)
      }
      .onChange(of: interaction != nil) { _, busy in
        if busy { draft = nil }
      }
      .onDisappear {
        draft = nil
        showsRemaining = false
      }
    } else {
      VStack(spacing: 3) {
        Capsule().fill(.white.opacity(0.16)).frame(height: 3)
          .frame(height: MusicCardMetrics.progressTrackHeight)
          .contentShape(Rectangle())
          .help("暂时无法读取播放进度")
          .accessibilityLabel("暂时无法读取播放进度")
        Text("0:00").font(.caption2.monospacedDigit()).hidden().allowsHitTesting(false)
      }
    }
  }

  private struct MusicProgressDraft {
    var position: TimeInterval?
  }
}

struct MusicProgressTimes {
  let elapsed: String
  let total: String
  let remaining: String

  init(position: TimeInterval, duration: TimeInterval) {
    let seconds = Int(min(max(0, position), duration))
    elapsed = Self.timecode(seconds)
    total = Self.timecode(Int(duration))
    remaining = Self.timecode(Int(duration) - seconds)
  }

  var accessibilityValue: String { "\(elapsed) / \(total)，剩余 \(remaining)" }

  private static func timecode(_ seconds: Int) -> String {
    let minutes = seconds / 60
    if minutes < 60 { return String(format: "%d:%02d", minutes, seconds % 60) }
    return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds % 60)
  }
}

struct MusicProgressLabels: View {
  let times: MusicProgressTimes
  let showsRemaining: Bool
  let hover: (Bool) -> Void

  var body: some View {
    HStack {
      Text(times.elapsed)
      Spacer(minLength: 8)
      // Reserve the widest countdown so crossing a digit boundary never toggles hover.
      Text("−" + times.total).hidden()
        .overlay(alignment: .trailing) {
          Text(showsRemaining ? "−" + times.remaining : times.total)
            .foregroundStyle(showsRemaining ? .white : musicSecondaryText)
        }
        .contentShape(Rectangle())
        .onHover(perform: hover)
    }
    .lineLimit(1)
    .font(.caption2.monospacedDigit()).foregroundStyle(musicSecondaryText)
    .accessibilityHidden(true)
  }
}
