import AVKit
import IslandCore
import SwiftUI

@MainActor struct LibraryVideoEditor: View {
  let item: ShelfItem
  let file: URL
  @ObservedObject var model: WorkbenchModel
  let startsEditing: Bool
  let dismiss: () -> Void
  let didSave: (ShelfItem) -> Void

  @State private var player = AVPlayer()
  @State private var source: AVURLAsset?
  @State private var duration = CMTime.invalid
  @State private var start = 0.0
  @State private var end = 0.0
  @State private var editing = false
  @State private var loadError: String?
  @State private var exportError: String?
  @State private var exportTask: Task<Void, Never>?

  private var isSaving: Bool { exportTask != nil }
  private var canSave: Bool { model.mayWrite && !isSaving && (start > 0 || end < duration.seconds) }

  var body: some View {
    VStack(spacing: 0) {
      header
      playerSurface
        .frame(height: editing ? 300 : 358)
        .background(.black)
      if editing, source != nil {
        trimControls
      }
      if let exportError {
        Text(exportError).font(.callout).foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 18).padding(.bottom, 12)
      }
      LibraryStyle.divider
      footer
    }
    .frame(width: 680)
    .background(LibraryStyle.chrome)
    .tint(LibraryStyle.accent)
    .onAppear { editing = startsEditing }
    .task { await load() }
    .onDisappear {
      exportTask?.cancel()
      player.pause()
      player.replaceCurrentItem(with: nil)
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: "film").foregroundStyle(LibraryStyle.muted).accessibilityHidden(true)
      Text(item.title)
        .font(.headline).lineLimit(1).truncationMode(.middle)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 10)
      if source != nil {
        Text(LibraryVideo.timeLabel(duration.seconds)).monospacedDigit()
          .font(.caption).foregroundStyle(LibraryStyle.muted)
          .accessibilityLabel("总时长 " + LibraryVideo.timeLabel(duration.seconds, precise: true))
      }
    }
    .padding(.horizontal, 18).frame(height: 46)
  }

  @ViewBuilder private var playerSurface: some View {
    if source != nil {
      LibraryMoviePlayer(player: player)
        .onReceive(NotificationCenter.default.publisher(
          for: .AVPlayerItemDidPlayToEndTime, object: player.currentItem)
        ) { _ in
          player.currentItem?.forwardPlaybackEndTime = .invalid
        }
    } else if let loadError {
      LibraryEmptyState(title: "无法播放视频", symbol: "exclamationmark.circle", detail: loadError)
    } else {
      ProgressView().accessibilityLabel("正在加载视频")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var trimControls: some View {
    VStack(spacing: 8) {
      trimRow("起点", value: start, mark: "设为起点", isStart: true)
      trimRow("终点", value: end, mark: "设为终点", isStart: false)
    }
    .padding(.horizontal, 18).padding(.vertical, 13)
    .disabled(isSaving)
  }

  private func trimRow(_ label: String, value: Double, mark: String, isStart: Bool) -> some View {
    HStack(spacing: 10) {
      Text(label).font(.callout).foregroundStyle(LibraryStyle.muted)
      Slider(value: Binding(get: { value }, set: { setBoundary($0, isStart: isStart, seek: true) }),
        in: 0...duration.seconds)
        .accessibilityLabel(label)
        .accessibilityValue(LibraryVideo.timeLabel(value, precise: true))
      Text(LibraryVideo.timeLabel(value, precise: true))
        .font(.caption.monospacedDigit()).frame(minWidth: 65, alignment: .trailing)
        .accessibilityHidden(true)
      Button(mark) {
        setBoundary(player.currentTime().seconds, isStart: isStart, seek: false)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24))
      .help("使用当前播放位置")
    }
  }

  private var footer: some View {
    HStack(spacing: 9) {
      if editing, source != nil {
        Button("播放选段", systemImage: "play.fill", action: playSelection)
          .buttonStyle(LibraryButtonStyle())
          .disabled(isSaving)
        Text("选段 \(LibraryVideo.timeLabel(end - start, precise: true))")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      }
      Spacer()
      if isSaving {
        ProgressView().controlSize(.small).accessibilityLabel("正在导出")
        Button("取消导出") { exportTask?.cancel() }
          .keyboardShortcut(.cancelAction)
      } else {
        Button("关闭", action: dismiss).keyboardShortcut(.cancelAction)
        if editing, source != nil {
          Button("另存片段", action: export)
            .buttonStyle(LibraryButtonStyle(emphasis: .primary))
            .disabled(!canSave)
        } else if source != nil {
          Button("裁剪…", systemImage: "scissors") { editing = true }
            .buttonStyle(LibraryButtonStyle())
        }
      }
    }
    .padding(.horizontal, 18).frame(height: 49)
  }

  private func load() async {
    do {
      let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
      let loadedDuration = try await LibraryVideo.loadDuration(of: asset)
      try Task.checkCancellation()
      duration = loadedDuration
      end = loadedDuration.seconds
      player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
      source = asset
    } catch {
      if !Task.isCancelled { loadError = LibraryVideoError.unplayable.localizedDescription }
    }
  }

  private func setBoundary(_ value: Double, isStart: Bool, seek: Bool) {
    guard value.isFinite else { return }
    let minimum = min(0.1, duration.seconds)
    let position: Double
    if isStart {
      start = max(0, min(value, end - minimum))
      position = start
    } else {
      end = min(duration.seconds, max(value, start + minimum))
      position = end
    }
    player.pause()
    player.currentItem?.forwardPlaybackEndTime = .invalid
    if seek {
      player.seek(to: CMTime(seconds: position, preferredTimescale: 600_000),
        toleranceBefore: .zero, toleranceAfter: .zero)
    }
  }

  private func playSelection() {
    guard let range = try? LibraryVideo.trimRange(start: start, end: end, duration: duration)
    else { return }
    player.pause()
    player.currentItem?.forwardPlaybackEndTime = range.end
    let player = player
    player.seek(to: range.start, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
      guard finished else { return }
      Task { @MainActor in
        if player.currentItem?.forwardPlaybackEndTime == range.end { player.play() }
      }
    }
  }

  private func export() {
    guard canSave, let source else { return }
    player.pause()
    player.currentItem?.forwardPlaybackEndTime = .invalid
    exportError = nil
    exportTask = Task { @MainActor in
      defer { exportTask = nil }
      do {
        let range = try LibraryVideo.trimRange(start: start, end: end, duration: duration)
        let folder = try LibraryVideo.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("Clip.mp4")
        try await LibraryVideo.export(source, range: range, to: output)
        try Task.checkCancellation()
        guard model.items.contains(where: { $0.id == item.id }), model.url(for: item) == file else {
          throw LibraryVideoError.missingSource
        }
        let name = (item.title as NSString).deletingPathExtension + " - 片段.mp4"
        if let result = model.saveImportedFile(output, title: name, revealShelf: false) {
          didSave(result.item)
        } else {
          exportError = model.error ?? LibraryVideoError.cannotExport.localizedDescription
          model.error = nil
        }
      } catch {
        if !Task.isCancelled { exportError = error.localizedDescription }
      }
    }
  }
}

private struct LibraryMoviePlayer: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .inline
    view.videoGravity = .resizeAspect
    view.showsFullScreenToggleButton = false
    view.player = player
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
  }
}
