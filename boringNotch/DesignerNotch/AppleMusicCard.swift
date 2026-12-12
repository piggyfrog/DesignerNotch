import SwiftUI
import WorkbenchKit

private let musicSecondaryText = Color.white.opacity(0.78)

enum MusicCardMetrics {
  static let inset: CGFloat = 14
  static let coverSize: CGFloat = 102
  static let columnGap: CGFloat = 14
  static let playbackButtonSize: CGFloat = 34
  static let playbackButtonGap: CGFloat = 12
}

@MainActor struct AppleMusicCard: View {
  @ObservedObject var music: AppleMusicMonitor
  let usesHorizontalLayout: Bool
  let compact: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if music.state.showsActivity && usesHorizontalLayout {
        HStack(alignment: .top, spacing: MusicCardMetrics.columnGap) {
          cover(size: MusicCardMetrics.coverSize)
          VStack(alignment: .leading, spacing: 0) {
            trackInfo
            Spacer(minLength: 4)
            controls
            Spacer(minLength: 6)
            AppleMusicProgressBar(music: music)
          }
          .frame(height: MusicCardMetrics.coverSize)
        }
      } else {
        HStack(spacing: 12) {
          cover(size: 52)
          trackInfo
        }
        if music.state.showsActivity { AppleMusicProgressBar(music: music) }
        controls
      }
      if music.commandFailed {
        Text("播放控制失败。")
          .font(.caption).foregroundStyle(musicSecondaryText)
      }
    }
    .padding(MusicCardMetrics.inset)
    .frame(maxWidth: .infinity, alignment: .leading)
    .foregroundStyle(.white)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Apple Music 播放卡")
  }

  private var trackInfo: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(music.state.track?.title ?? music.state.statusText)
        .font(.system(size: 15, weight: .semibold)).lineLimit(1)
        .help(music.state.track?.title ?? music.state.statusText)
      if let artist = music.state.track?.artist {
        Text(artist).font(.caption).foregroundStyle(musicSecondaryText).lineLimit(1)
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
    Button { music.control(control) } label: {
      WorkbenchGlyph(image, size: prominent ? 17 : 14)
        .frame(width: MusicCardMetrics.playbackButtonSize, height: MusicCardMetrics.playbackButtonSize)
        .background(.white.opacity(prominent ? 0.17 : 0.06), in: Circle())
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(label).accessibilityLabel(label)
  }
}

@MainActor private struct AppleMusicProgressBar: View {
  @ObservedObject var music: AppleMusicMonitor
  @State private var draft: Scrub?

  private struct Scrub {
    let trackID: String
    var position: TimeInterval?
  }

  var body: some View {
    let details = music.state.track?.details
    let playing = music.state.playback == .playing
    if let progress = details?.progress {
      TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !playing || draft != nil)) { _ in
        let current = progress.displayedPosition(at: ProcessInfo.processInfo.systemUptime, playing: playing)
        let position = draft?.trackID == details?.trackID ? draft?.position ?? current : current
        VStack(spacing: 3) {
          if let trackID = details?.trackID {
            Slider(value: Binding(get: { position }, set: { value in
              if let draft {
                guard draft.trackID == trackID else { return }
                self.draft?.position = value
              } else {
                music.seek(to: value, trackID: trackID)
              }
            }), in: 0...progress.duration, onEditingChanged: { isEditing in
              if isEditing {
                draft = Scrub(trackID: trackID, position: nil)
              } else if let draft {
                self.draft = nil
                if let position = draft.position { music.seek(to: position, trackID: draft.trackID) }
              }
            })
            .disabled(music.busy)
            .accessibilityLabel("播放进度")
            .accessibilityValue(timecode(position) + " / " + timecode(progress.duration))
          } else {
            ProgressView(value: position, total: progress.duration).frame(height: 15)
              .accessibilityLabel("播放进度")
          }
          HStack {
            Text(timecode(position))
            Spacer(minLength: 8)
            Text(timecode(progress.duration))
          }
          .font(.caption2.monospacedDigit()).foregroundStyle(musicSecondaryText)
          .accessibilityHidden(true)
        }
        .controlSize(.small).tint(.white)
      }
    } else {
      Capsule().fill(.white.opacity(0.16)).frame(height: 3).padding(.vertical, 4)
        .accessibilityHidden(true)
    }
  }

  private func timecode(_ time: TimeInterval) -> String {
    let seconds = Int(time)
    let minutes = seconds / 60
    if minutes < 60 { return String(format: "%d:%02d", minutes, seconds % 60) }
    return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds % 60)
  }
}
