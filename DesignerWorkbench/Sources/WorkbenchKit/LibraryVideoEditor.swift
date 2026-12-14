import AVKit
import Combine
import IslandCore
import SwiftUI
import UniformTypeIdentifiers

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
  @State private var playbackTime = CMTime.zero
  @State private var isPlaying = false
  @State private var isMuted = false
  @State private var volume = 1.0
  @State private var timeObserver: Any?
  @State private var start = 0.0
  @State private var end = 0.0
  @State private var editing = false
  @State private var loadError: String?
  @State private var actionError: String?
  @State private var exportTask: Task<Void, Never>?
  @State private var frameTask: Task<Void, Never>?
  @State private var frameStepTask: Task<Void, Never>?
  @State private var pendingFrameSteps: [Int] = []
  @State private var frameNotice: String?
  @State private var hoverFraction: Double?
  @State private var timelinePreview: (fraction: Double, time: CMTime, display: LibraryVideoTimeline.Preview)?
  @State private var timelinePreviewTask: Task<Void, Never>?
  @State private var timelineSeekID: UUID?
  @State private var timelineSeekTask: Task<Void, Never>?
  @State private var isScrubbingTimeline = false
  @State private var pendingScrubTime: CMTime?

  private var isSaving: Bool { exportTask != nil }
  private var canSave: Bool { model.mayWrite && !isSaving && (start > 0 || end < duration.seconds) }
  private var canUsePreviewControls: Bool { source != nil && frameTask == nil && !editing }
  private var canScrubTimeline: Bool { canUsePreviewControls && frameStepTask == nil }
  private var isSeekingTimeline: Bool { isScrubbingTimeline || timelineSeekTask != nil }
  private var canStepFrame: Bool { canUsePreviewControls && !isSeekingTimeline }
  private var canCaptureFrame: Bool { canStepFrame && frameStepTask == nil }

  var body: some View {
    VStack(spacing: 0) {
      header
      playerSurface
        .frame(height: editing ? 300 : 358)
        .background(.black)
      if source != nil {
        if editing { trimControls }
        else { previewTransport.zIndex(1) }
      }
      if let message = actionError ?? frameNotice {
        Text(message).font(.caption).foregroundStyle(actionError == nil ? LibraryStyle.muted : .orange)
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
    .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
      isPlaying = status != .paused
    }
    .task { await load() }
    .onDisappear {
      exportTask?.cancel()
      frameTask?.cancel()
      frameStepTask?.cancel()
      timelinePreviewTask?.cancel()
      cancelTimelineSeek()
      if let timeObserver { player.removeTimeObserver(timeObserver) }
      timeObserver = nil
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
        let current = LibraryVideo.timeLabel(playbackTime.seconds, precise: true)
        let total = LibraryVideo.timeLabel(duration.seconds, precise: true)
        Text("\(current) / \(total)").monospacedDigit()
          .font(.caption).foregroundStyle(LibraryStyle.muted)
          .accessibilityLabel("播放位置 \(current)，总时长 \(total)")
      }
    }
    .padding(.horizontal, 18).frame(height: 46)
  }

  @ViewBuilder private var playerSurface: some View {
    if source != nil {
      LibraryMoviePlayer(player: player, showsNativeControls: editing, stepWhilePaused: stepWhilePaused)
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

  private var previewTransport: some View {
    HStack(spacing: 10) {
      Button(isPlaying ? "暂停" : "播放", systemImage: isPlaying ? "pause.fill" : "play.fill") {
        if player.timeControlStatus == .paused { player.play() }
        else { player.pause() }
      }
      .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet))
      .disabled(frameStepTask != nil || isSeekingTimeline)
      LibraryVideoTimeline(playbackFraction: playbackTime.seconds / duration.seconds,
        duration: duration.seconds, preview: timelinePreview?.display, isEnabled: canScrubTimeline,
        onHover: previewTimeline, onScrub: scrubTimeline, onScrubCancel: cancelTimelineScrub,
        onSeek: seekTimeline)
        .zIndex(1)
      Button(isMuted ? "取消静音" : "静音",
        systemImage: isMuted || volume == 0 ? "speaker.slash" : "speaker.wave.2") {
        player.isMuted.toggle()
        isMuted = player.isMuted
      }
      .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet, padding: 3))
      Slider(value: $volume, in: 0...1)
        .controlSize(.small).frame(width: 62)
        .accessibilityLabel("音量")
        .onChange(of: volume) { _, value in player.volume = Float(value) }
    }
    .padding(.horizontal, 18).frame(height: 38)
    .background(LibraryStyle.panel)
  }

  private func timelineTime(at fraction: Double) -> CMTime {
    CMTime(seconds: duration.seconds * fraction, preferredTimescale: 600_000)
  }

  private func previewTimeline(_ fraction: Double?) {
    guard hoverFraction != fraction else { return }
    hoverFraction = fraction
    timelinePreviewTask?.cancel()
    timelinePreviewTask = nil
    timelinePreview = nil
    guard let fraction, let source, canScrubTimeline else { return }
    let requestedTime = timelineTime(at: fraction)
    timelinePreviewTask = Task { @MainActor in
      // Decode the frame under the pointer once it settles, rather than decoding along its entire path.
      do {
        try await Task.sleep(for: .milliseconds(65))
        let frame = try await LibraryVideo.timelinePreview(at: requestedTime, in: source)
        try Task.checkCancellation()
        guard hoverFraction == fraction else { return }
        let display = LibraryVideoTimeline.Preview(image: frame.image,
          timeLabel: LibraryVideo.timeLabel(frame.time.seconds, precise: true))
        timelinePreview = (fraction, frame.time, display)
      } catch {
        // Leave the timestamp visible when a thumbnail isn't available at this point.
      }
    }
  }

  private func scrubTimeline(_ fraction: Double) {
    guard canScrubTimeline, let playerItem = player.currentItem else { return }
    if !isScrubbingTimeline {
      cancelTimelineSeek()
      isScrubbingTimeline = true
      player.pause()
      actionError = nil
      frameNotice = nil
    }
    pendingScrubTime = timelineTime(at: fraction)
    guard timelineSeekTask == nil else { return }

    // Let the frame in progress display, then service the newest pointer position.
    let tolerance = CMTime(value: 1, timescale: 12)
    runTimelineSeek { seekID in
      while !Task.isCancelled, timelineSeekID == seekID, isScrubbingTimeline,
        player.currentItem === playerItem, let time = pendingScrubTime
      {
        pendingScrubTime = nil
        let didSeek = await player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
        if didSeek, !Task.isCancelled, timelineSeekID == seekID {
          playbackTime = player.currentTime()
        }
      }
    }
  }

  private func cancelTimelineScrub() {
    guard isScrubbingTimeline else { return }
    cancelTimelineSeek()
    playbackTime = player.currentTime()
  }

  private func seekTimeline(_ fraction: Double) {
    guard canScrubTimeline, let source, let playerItem = player.currentItem else { return }
    let requestedTime = timelineTime(at: fraction)
    let previewTime = timelinePreview.flatMap { $0.fraction == fraction ? $0.time : nil }
    let unfinishedScrub = isScrubbingTimeline ? timelineSeekTask : nil
    if isScrubbingTimeline {
      pendingScrubTime = nil
      isScrubbingTimeline = false
    } else {
      cancelTimelineSeek()
    }
    player.pause()
    actionError = nil
    frameNotice = nil
    playbackTime = previewTime ?? requestedTime
    runTimelineSeek { _ in
      await unfinishedScrub?.value
      do {
        try Task.checkCancellation()
        let time: CMTime
        if let previewTime { time = previewTime }
        else { time = try await LibraryVideo.timelinePreview(at: requestedTime, in: source).time }
        try Task.checkCancellation()
        guard player.currentItem === playerItem else { return }
        _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        try Task.checkCancellation()
        playbackTime = player.currentTime()
      } catch {
        if !Task.isCancelled {
          playbackTime = player.currentTime()
          actionError = "无法定位到当前帧。"
        }
      }
    }
  }

  private func runTimelineSeek(_ operation: @escaping @MainActor (UUID) async -> Void) {
    let seekID = UUID()
    timelineSeekID = seekID
    timelineSeekTask = Task { @MainActor in
      defer {
        if timelineSeekID == seekID {
          timelineSeekID = nil
          timelineSeekTask = nil
        }
      }
      await operation(seekID)
    }
  }

  private func cancelTimelineSeek() {
    isScrubbingTimeline = false
    pendingScrubTime = nil
    if let timelineSeekTask {
      timelineSeekTask.cancel()
      player.currentItem?.cancelPendingSeeks()
    }
    timelineSeekID = nil
    timelineSeekTask = nil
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
      } else if source != nil {
        frameStepControls
        frameControls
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
            .disabled(frameTask != nil || frameStepTask != nil || isSeekingTimeline)
        }
      }
    }
    .padding(.horizontal, 18).frame(height: 49)
  }

  private var frameStepControls: some View {
    HStack(spacing: 3) {
      Button("上一帧", systemImage: "backward.end") { stepFrame(-1) }
        .buttonStyle(LibraryButtonStyle()).help("上一帧 · 暂停时按左方向键")
      Button("下一帧", systemImage: "forward.end") { stepFrame(1) }
        .buttonStyle(LibraryButtonStyle()).help("下一帧 · 暂停时按右方向键")
    }
    .disabled(!canStepFrame)
  }

  private func stepWhilePaused(_ count: Int) -> Bool {
    guard source != nil, !editing, player.timeControlStatus == .paused else { return false }
    stepFrame(count)
    return true
  }

  private func stepFrame(_ count: Int) {
    guard canStepFrame, let source, let playerItem = player.currentItem else { return }
    player.pause()
    pendingFrameSteps.append(count)
    guard frameStepTask == nil else { return }
    actionError = nil
    frameNotice = nil
    frameStepTask = Task { @MainActor in
      defer {
        pendingFrameSteps.removeAll()
        frameStepTask = nil
      }
      do {
        while let direction = pendingFrameSteps.first {
          try Task.checkCancellation()
          let repeats = pendingFrameSteps.prefix { $0 == direction }.count
          pendingFrameSteps.removeFirst(repeats)
          let startTime = player.currentTime()
          let target = try await LibraryVideo.frameStepTarget(
            from: startTime, count: direction * repeats, in: source)
          try Task.checkCancellation()
          guard player.currentItem === playerItem, player.timeControlStatus == .paused,
            player.currentTime() == startTime else { return }
          switch target {
          case .time(let time):
            guard await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) else { return }
            try Task.checkCancellation()
            playbackTime = player.currentTime()
          case .boundary:
            continue
          case .unsupported:
            actionError = "无法读取这段视频的帧时间。"
            return
          }
        }
      } catch {
        if !Task.isCancelled { actionError = error.localizedDescription }
      }
    }
  }

  private var frameControls: some View {
    HStack(spacing: 7) {
      Button("拷贝当前帧", systemImage: "document.on.document") { captureFrame(.clipboard) }
        .buttonStyle(LibraryButtonStyle())
      HStack(spacing: 1) {
        Button("保存当前帧", systemImage: "square.and.arrow.down") { captureFrame(.library) }
          .buttonStyle(LibraryButtonStyle()).disabled(!model.mayWrite)
          .help("保存为灵感库图片")
        Menu {
          Button("另存为 PNG…") { captureFrame(.file) }
        } label: {
          Image(systemName: "chevron.down").frame(width: 20)
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .help("更多保存方式").accessibilityLabel("更多保存方式")
      }
      if frameTask != nil {
        ProgressView().controlSize(.small).accessibilityLabel("正在提取当前帧")
      }
    }
    .disabled(!canCaptureFrame)
  }

  private enum FrameDestination { case clipboard, library, file }

  private func captureFrame(_ destination: FrameDestination) {
    guard canCaptureFrame, let source else { return }
    let time = player.currentTime()
    guard time.seconds.isFinite, let version = ThumbnailFileVersion.read(file) else {
      actionError = "无法读取当前帧。"
      return
    }
    frameNotice = nil
    actionError = nil
    frameTask = Task { @MainActor in
      defer { frameTask = nil }
      do {
        let png = try await LibraryVideo.framePNG(at: time, in: source)
        try Task.checkCancellation()
        guard let current = model.items.first(where: { $0.id == item.id }),
          model.url(for: current) == file, ThumbnailFileVersion.read(file) == version
        else { throw LibraryVideoError.missingSource }

        switch destination {
        case .clipboard:
          guard ClipboardWriter.write(png, for: .png) else { throw CocoaError(.fileWriteUnknown) }
          frameNotice = "已拷贝当前帧"
        case .library:
          let folder = try LibraryVideo.temporaryFolder()
          defer { try? FileManager.default.removeItem(at: folder) }
          let output = folder.appendingPathComponent("Frame.png")
          try png.write(to: output, options: .atomic)
          guard let result = model.saveImportedFile(output, title: frameName(at: time),
            revealShelf: false, sourceURL: current.sourceURL, editedCopy: true)
          else {
            actionError = model.error ?? "无法保存当前帧。"
            model.error = nil
            return
          }
          frameNotice = result.wasDuplicate ? "当前帧已在灵感库中" : "当前帧已保存到灵感库"
        case .file:
          try exportFrame(png, name: frameName(at: time))
        }
      } catch {
        if !Task.isCancelled { actionError = error.localizedDescription }
      }
    }
  }

  private func frameName(at time: CMTime) -> String {
    let title = (item.title as NSString).deletingPathExtension
    let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
    let cleanTitle = title.components(separatedBy: invalid).joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let stamp = LibraryVideo.timeLabel(min(time.seconds, duration.seconds), precise: true)
      .replacingOccurrences(of: ":", with: "-")
    return "\(cleanTitle.isEmpty ? "视频" : String(cleanTitle.prefix(120))) - 帧 \(stamp).png"
  }

  private func exportFrame(_ png: Data, name: String) throws {
    let wasPresenting = model.presentingDialog
    model.presentingDialog = true
    defer { model.presentingDialog = wasPresenting }
    let panel = NSSavePanel()
    WorkbenchAppearance.apply(to: panel)
    panel.title = "另存当前帧"
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = name
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    try Task.checkCancellation()
    try png.write(to: destination, options: .atomic)
    frameNotice = "已另存当前帧"
  }

  private func load() async {
    do {
      let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
      let loadedDuration = try await LibraryVideo.loadDuration(of: asset)
      try Task.checkCancellation()
      duration = loadedDuration
      end = loadedDuration.seconds
      player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
      timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10),
        queue: .main) { time in
        MainActor.assumeIsolated {
          if time.isNumeric && frameStepTask == nil && !isSeekingTimeline { playbackTime = time }
        }
      }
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
    actionError = nil
    frameNotice = nil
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
        if let result = model.saveImportedFile(output, title: name, revealShelf: false, editedCopy: true) {
          didSave(result.item)
        } else {
          actionError = model.error ?? LibraryVideoError.cannotExport.localizedDescription
          model.error = nil
        }
      } catch {
        if !Task.isCancelled { actionError = error.localizedDescription }
      }
    }
  }
}

private struct LibraryMoviePlayer: NSViewRepresentable {
  let player: AVPlayer
  let showsNativeControls: Bool
  let stepWhilePaused: (Int) -> Bool

  func makeCoordinator() -> Coordinator { Coordinator(stepWhilePaused: stepWhilePaused) }

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = showsNativeControls ? .inline : .none
    view.videoGravity = .resizeAspect
    view.showsFullScreenToggleButton = false
    view.player = player
    context.coordinator.observeKeys(in: view)
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
    let controlsStyle: AVPlayerViewControlsStyle = showsNativeControls ? .inline : .none
    if view.controlsStyle != controlsStyle { view.controlsStyle = controlsStyle }
    context.coordinator.stepWhilePaused = stepWhilePaused
  }

  static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
    coordinator.stopObservingKeys()
  }

  @MainActor final class Coordinator {
    var stepWhilePaused: (Int) -> Bool
    private var keyMonitor: Any?

    init(stepWhilePaused: @escaping (Int) -> Bool) { self.stepWhilePaused = stepWhilePaused }

    func observeKeys(in view: AVPlayerView) {
      keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak view] event in
        guard let window = view?.window, event.window === window, window.isKeyWindow,
          !(window.firstResponder is NSTextView),
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        else { return event }
        switch event.specialKey {
        case .leftArrow: return self?.stepWhilePaused(-1) == true ? nil : event
        case .rightArrow: return self?.stepWhilePaused(1) == true ? nil : event
        default: return event
        }
      }
    }

    func stopObservingKeys() {
      if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
      keyMonitor = nil
    }
  }
}
