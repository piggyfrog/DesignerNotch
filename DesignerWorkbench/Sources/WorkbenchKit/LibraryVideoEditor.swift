import AVKit
import Combine
import IslandCore
import SwiftUI
import UniformTypeIdentifiers

struct VideoPlayerVolume {
  private(set) var level = 1.0
  private(set) var isMuted = false
  private var dragStart: Double?

  var sliderValue: Double { isMuted ? 0 : level }
  var isAdjusting: Bool { dragStart != nil }
  var percentage: String { isMuted ? "0%" : "\(max(1, Int((level * 100).rounded())))%" }
  var muteAction: String { isMuted ? "取消静音" : "静音" }
  var symbol: String {
    if isMuted { return "speaker.slash" }
    if level < 0.34 { return "speaker.wave.1" }
    return level < 0.67 ? "speaker.wave.2" : "speaker.wave.3"
  }

  mutating func toggleMute() { isMuted.toggle() }

  mutating func editingChanged(_ editing: Bool) {
    dragStart = editing ? level : nil
  }

  mutating func adjust(to value: Double) {
    guard value.isFinite else { return }
    isMuted = value <= 0
    // Dragging to zero should remember the level before this gesture, not the last 1% tick.
    level = isMuted ? dragStart ?? level : min(1, value)
  }

  @MainActor func apply(to player: AVPlayer) {
    if isMuted { player.isMuted = true }
    player.volume = Float(level)
    if !isMuted { player.isMuted = false }
  }

  @MainActor mutating func sync(from player: AVPlayer) {
    dragStart = nil
    adjust(to: Double(player.volume))
    isMuted = player.isMuted || isMuted
  }
}

enum VideoPlaybackAction {
  case play, pause, replay

  init(playing: Bool, position: CMTime, duration: CMTime) {
    if playing { self = .pause }
    else if position.isNumeric, duration.isNumeric, duration > .zero, position >= duration { self = .replay }
    else { self = .play }
  }

  var title: String {
    switch self {
    case .play: "播放"
    case .pause: "暂停"
    case .replay: "从头播放"
    }
  }

  var symbol: String {
    switch self {
    case .play: "play.fill"
    case .pause: "pause.fill"
    case .replay: "arrow.counterclockwise"
    }
  }

  @MainActor static func replay(_ player: AVPlayer) async throws {
    try Task.checkCancellation()
    guard let item = player.currentItem else { throw LibraryVideoError.missingSource }
    let ready = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    try Task.checkCancellation()
    guard player.currentItem === item else { throw CancellationError() }
    guard ready else { throw LibraryVideoError.unplayable }
    player.play()
  }
}

struct VideoTrimSelection {
  private static let minimum = 0.1
  let duration: CMTime
  private(set) var start = 0.0
  private(set) var end: Double

  init(duration: CMTime) {
    self.duration = duration
    end = duration.seconds
  }

  var canTrim: Bool { duration.isNumeric && duration.seconds > Self.minimum }
  var lengthIssue: String? { canTrim ? nil : "视频不超过 0.1 秒，无法再裁剪" }
  var saveIssue: String? {
    if let lengthIssue { return lengthIssue }
    return start > 0 || end < duration.seconds ? nil : "先调整起点或终点，再另存片段"
  }

  mutating func setBoundary(_ seconds: Double, isStart: Bool) -> Double? {
    guard seconds.isFinite, canTrim else { return nil }
    if isStart {
      start = max(0, min(seconds, end - Self.minimum))
      return start
    }
    end = min(duration.seconds, max(seconds, start + Self.minimum))
    return end
  }

  func range() throws -> CMTimeRange {
    try LibraryVideo.trimRange(start: start, end: end, duration: duration)
  }
}

@MainActor struct LibraryVideoEditor: View {
  let item: ShelfItem
  let file: URL
  @ObservedObject var model: WorkbenchModel
  let startsEditing: Bool
  var initialFrame: ShelfItem.VideoFrame?
  let dismiss: () -> Void
  let didSave: (ShelfItem) -> Void

  @State private var player = AVPlayer()
  @State private var source: AVURLAsset?
  @State private var trim = VideoTrimSelection(duration: .zero)
  @State private var playbackTime = CMTime.zero
  @State private var precision: LibraryVideo.TimePrecision = .centiseconds
  @State private var isPlaying = false
  @State private var volume = VideoPlayerVolume()
  @State private var hoveringVolume = false
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var timeObserver: Any?
  @State private var editing = false
  @State private var loadError: String?
  @State private var actionError: String?
  @State private var exportTask: Task<Void, Never>?
  @State private var frameTask: Task<Void, Never>?
  @State private var frameStepTask: Task<Void, Never>?
  @State private var frameEdges: LibraryVideo.FrameEdges?
  @State private var pendingFrameSteps: [Int] = []
  @State private var frameNotice: String?
  @State private var timelinePreview: (time: CMTime, display: LibraryVideoTimeline.Preview)?
  @State private var previewSampler = LibraryVideoTimeline.PreviewSampler()
  @State private var timelineSeekID: UUID?
  @State private var timelineSeekTask: Task<Void, Never>?
  @State private var isScrubbingTimeline = false
  @State private var pendingScrubTime: CMTime?

  private var isSaving: Bool { exportTask != nil }
  private var duration: CMTime { trim.duration }
  private var writeIssue: String? {
    if model.mayWrite { return nil }
    return model.libraryOperationActive ? "资料库操作进行中" : "资料库不可写"
  }
  private var saveIssue: String? { writeIssue ?? trim.saveIssue }
  private var frameIssue: String? {
    if frameTask != nil { return "正在提取当前帧" }
    if frameStepTask != nil || isSeekingTimeline { return "正在定位画面" }
    return nil
  }
  private var canUsePreviewControls: Bool { source != nil && frameTask == nil && !editing }
  private var canScrubTimeline: Bool { canUsePreviewControls && frameStepTask == nil }
  private var isSeekingTimeline: Bool { isScrubbingTimeline || timelineSeekTask != nil }
  private var canStepFrame: Bool { canUsePreviewControls && !isSeekingTimeline }
  private var canCaptureFrame: Bool { canStepFrame && frameStepTask == nil }

  var body: some View {
    VStack(spacing: 0) {
      header
      VStack(spacing: 0) {
        playerSurface
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.black)
          .overlay(alignment: .top) { feedback }
        if source != nil {
          if editing { trimControls }
          else { previewTransport.zIndex(1) }
        }
      }
      .frame(height: 396)
      LibraryStyle.divider
      footer
    }
    .frame(width: 680)
    .background(LibraryStyle.chrome)
    .tint(LibraryStyle.accent)
    .onAppear { editing = startsEditing }
    .onChange(of: editing) { _, _ in
      actionError = nil
      frameNotice = nil
    }
    .task(id: frameNotice) {
      guard let notice = frameNotice else { return }
      do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
      if frameNotice == notice { frameNotice = nil }
    }
    .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
      isPlaying = status != .paused
      if !isPlaying, !isSeekingTimeline, frameStepTask == nil, player.currentTime().isNumeric {
        playbackTime = player.currentTime()
      }
    }
    .task { await load() }
    .onDisappear {
      exportTask?.cancel()
      frameTask?.cancel()
      frameStepTask?.cancel()
      previewSampler.cancel()
      cancelTimelineSeek()
      if let timeObserver { player.removeTimeObserver(timeObserver) }
      timeObserver = nil
      player.pause()
      player.replaceCurrentItem(with: nil)
    }
  }

  @ViewBuilder private var feedback: some View {
    if let message = actionError ?? frameNotice {
      HStack(spacing: 6) {
        Image(systemName: actionError == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
          .accessibilityHidden(true)
        WorkbenchFittingText(message, lines: 2, truncation: .tail)
        if actionError != nil {
          Button("关闭提示", systemImage: "xmark") { actionError = nil }
            .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 22, padding: 0))
            .help("关闭提示")
        }
      }
      .font(.caption.weight(.medium))
      .foregroundStyle(actionError == nil ? .white : .orange)
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
      .padding(12)
      .allowsHitTesting(actionError != nil)
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: "film").foregroundStyle(LibraryStyle.muted).accessibilityHidden(true)
      WorkbenchFittingText(item.title)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 10)
      if source != nil {
        let current = precision.label(playbackTime.seconds)
        let total = precision.label(duration.seconds)
        Text("\(current) / \(total)").monospacedDigit()
          .font(.caption).foregroundStyle(LibraryStyle.muted)
          .fixedSize()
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
    let action = VideoPlaybackAction(playing: isPlaying, position: playbackTime, duration: duration)
    let locating = frameStepTask != nil || isSeekingTimeline
    return HStack(spacing: 10) {
      Button(action.title, systemImage: action.symbol, action: togglePlayback)
        .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet, padding: 0))
        .keyboardShortcut(.space, modifiers: [])
        .disabled(locating)
        .help(locating ? "正在定位画面" : "\(action.title) · 空格")
      LibraryVideoTimeline(playbackFraction: playbackTime.seconds / duration.seconds,
        duration: duration.seconds, preview: timelinePreview?.display, precision: precision, isEnabled: canScrubTimeline,
        onHover: previewTimeline, onScrub: scrubTimeline, onScrubCancel: cancelTimelineScrub,
        onSeek: seekTimeline)
        .zIndex(1)
      Button(volume.muteAction, systemImage: volume.symbol) {
        volume.toggleMute()
        volume.apply(to: player)
      }
      .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet, padding: 0))
      .help(volume.muteAction)
      Slider(value: Binding(get: { volume.sliderValue }, set: { value in
        volume.adjust(to: value)
        volume.apply(to: player)
      }), in: 0...1, onEditingChanged: { volume.editingChanged($0) })
      .controlSize(.small).frame(width: 62, height: 24)
      .contentShape(Rectangle())
      .accessibilityLabel("音量").accessibilityValue(volume.percentage)
      .onHover { hoveringVolume = $0 }
      .overlay(alignment: .top) {
        if hoveringVolume || volume.isAdjusting {
          Text(volume.percentage).font(.caption.monospacedDigit()).foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 6))
            .offset(y: -32).allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .onDisappear {
        hoveringVolume = false
        volume.editingChanged(false)
      }
    }
    .padding(.horizontal, 18).frame(height: 38)
    .background(LibraryStyle.panel)
  }

  private func togglePlayback() {
    guard frameStepTask == nil, !isSeekingTimeline else { return }
    let action = VideoPlaybackAction(playing: player.timeControlStatus != .paused,
      position: player.currentTime(), duration: duration)
    switch action {
    case .pause: player.pause()
    case .play: player.play()
    case .replay:
      actionError = nil
      frameNotice = nil
      runTimelineSeek { seekID in
        do {
          try await VideoPlaybackAction.replay(player)
          if timelineSeekID == seekID { playbackTime = player.currentTime() }
        } catch is CancellationError {
          return
        } catch {
          if !Task.isCancelled, timelineSeekID == seekID { actionError = "无法从头播放视频。" }
        }
      }
    }
  }

  private func timelineTime(at fraction: Double) -> CMTime {
    CMTime(seconds: duration.seconds * fraction, preferredTimescale: 600_000)
  }

  private func previewTimeline(_ fraction: Double?) {
    guard let fraction, let source, canScrubTimeline else {
      previewSampler.cancel()
      timelinePreview = nil
      return
    }
    previewSampler.request(fraction, dragging: isScrubbingTimeline) { position in
      do {
        let frame = try await LibraryVideo.timelinePreview(at: timelineTime(at: position), in: source)
        try Task.checkCancellation()
        displayPreview(frame, at: position)
      } catch {
        if !Task.isCancelled { timelinePreview = nil }
      }
    }
  }

  private func displayPreview(_ frame: (image: CGImage, time: CMTime), at fraction: Double) {
    let display = LibraryVideoTimeline.Preview(fraction: fraction, image: frame.image,
      timeLabel: precision.label(frame.time.seconds))
    timelinePreview = (frame.time, display)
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
    let previewTime = timelinePreview.flatMap { $0.display.fraction == fraction ? $0.time : nil }
    // A release resolves its own exact frame. Don't decode it again in the hover worker.
    if previewSampler.target == fraction {
      previewSampler.cancel(keepingTarget: true)
      if previewTime == nil { timelinePreview = nil }
    }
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
        if let previewTime {
          time = previewTime
        } else if let frame = try? await LibraryVideo.timelinePreview(at: requestedTime, in: source) {
          try Task.checkCancellation()
          if previewSampler.target == fraction { displayPreview(frame, at: fraction) }
          time = frame.time
        } else {
          // A playable track can still fail to provide a still image. Use the
          // player's seek and avoid landing in an audio-only tail if possible.
          time = min(requestedTime, frameEdges?.lastFrame ?? duration)
        }
        try Task.checkCancellation()
        guard player.currentItem === playerItem else { return }
        let completed = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        try Task.checkCancellation()
        guard completed, player.currentItem === playerItem else { throw LibraryVideoError.unplayable }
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
      trimRow("起点", value: trim.start, mark: "设为起点", isStart: true)
      trimRow("终点", value: trim.end, mark: "设为终点", isStart: false)
    }
    .padding(.horizontal, 18).padding(.vertical, 13)
    .disabled(isSaving || !trim.canTrim)
  }

  private func trimRow(_ label: String, value: Double, mark: String, isStart: Bool) -> some View {
    HStack(spacing: 10) {
      Text(label).font(.callout).foregroundStyle(LibraryStyle.muted)
      Slider(value: Binding(get: { value }, set: { setBoundary($0, isStart: isStart, seek: true) }),
        in: 0...duration.seconds)
        .accessibilityLabel(label)
        .accessibilityValue(precision.label(value))
        .help(trim.lengthIssue ?? "拖动调整裁剪\(label)")
      Text(precision.label(value))
        .font(.caption.monospacedDigit()).frame(minWidth: 65, alignment: .trailing)
        .accessibilityHidden(true)
      Button(mark) {
        setBoundary(player.currentTime().seconds, isStart: isStart, seek: false)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24))
      .help(trim.lengthIssue ?? "将当前播放位置设为裁剪\(label)")
    }
  }

  private var footer: some View {
    HStack(spacing: 9) {
      if editing, source != nil {
        Button("返回预览", systemImage: "chevron.left", action: returnToPreview)
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
          .disabled(isSaving)
          .help("返回逐帧预览，保留本次裁剪起止点")
        Button("播放选段", systemImage: "play.fill", action: playSelection)
          .buttonStyle(LibraryButtonStyle())
          .disabled(isSaving)
        Text("选段 \(precision.label(trim.end - trim.start))")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      } else if source != nil {
        frameStepControls
        frameControls
      }
      Spacer()
      if isSaving {
        ProgressView().controlSize(.small).accessibilityLabel("正在导出")
        Button("取消导出") { exportTask?.cancel() }
          .buttonStyle(LibraryButtonStyle())
          .keyboardShortcut(.cancelAction)
      } else {
        Button("关闭", action: dismiss).buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
        if editing, source != nil {
          Button("另存片段", action: export)
            .buttonStyle(LibraryButtonStyle(emphasis: .primary))
            .disabled(saveIssue != nil)
            .help(saveIssue ?? "将选段另存为 MP4，保留原视频")
        } else if source != nil {
          Button("裁剪…", systemImage: "scissors") { editing = true }
            .buttonStyle(LibraryButtonStyle())
            .disabled(frameIssue != nil)
            .help(frameIssue ?? "调整片段的起点和终点")
        }
      }
    }
    .padding(.horizontal, 18).frame(height: 49)
  }

  private var frameStepControls: some View {
    pairedControls {
      frameStepButton(-1)
    } trailing: {
      frameStepButton(1)
    }
  }

  private func pairedControls<First: View, Second: View>(
    @ViewBuilder _ first: () -> First, @ViewBuilder trailing: () -> Second
  ) -> some View {
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.corner)
    let stroke = contrast == .increased ? Color.white.opacity(0.50) : LibraryStyle.stroke
    return HStack(spacing: 0) {
      first()
      Rectangle().fill(stroke).frame(width: 1, height: 16)
      trailing()
    }
    .background(LibraryStyle.card, in: shape)
    .clipShape(shape)
    .overlay(shape.strokeBorder(stroke).allowsHitTesting(false))
  }

  private func frameStepButton(_ direction: Int) -> some View {
    let previous = direction < 0
    let title = previous ? "上一帧" : "下一帧"
    let atBoundary = !isPlaying && frameStepTask == nil
      && frameEdges?.boundary(at: playbackTime, direction: direction) == true
    let hint = isPlaying ? "暂停并跳到" + title : title + (previous ? " · ←" : " · →")
    let help = atBoundary ? (previous ? "已是第一帧" : "已是最后一帧") : hint
    return Button(title, systemImage: previous ? "backward.frame.fill" : "forward.frame.fill") {
      stepFrame(direction)
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .segment, cornerRadius: 0))
    .help(canStepFrame ? help : frameIssue ?? help)
    .disabled(!canStepFrame || atBoundary)
  }

  private func stepWhilePaused(_ count: Int) -> Bool {
    guard source != nil, !editing, player.timeControlStatus == .paused else { return false }
    stepFrame(count)
    return true
  }

  private func stepFrame(_ count: Int) {
    guard canStepFrame, let source, let playerItem = player.currentItem else { return }
    // Don't reject a quick reversal while a previous step is still in flight.
    if frameStepTask == nil, player.timeControlStatus == .paused,
      frameEdges?.boundary(at: player.currentTime(), direction: count) == true { return }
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
        .help(frameIssue ?? "将当前帧作为图片拷贝到剪贴板")
      pairedControls {
        Button("保存当前帧", systemImage: "square.and.arrow.down") { captureFrame(.library) }
          .buttonStyle(LibraryButtonStyle(emphasis: .segment, cornerRadius: 0))
          .disabled(!model.mayWrite)
          .help(frameIssue ?? writeIssue ?? "将当前帧保存到灵感库")
      } trailing: {
        Menu {
          Button("另存为 PNG…") { captureFrame(.file) }
        } label: {
          Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .frame(width: 28, height: 28)
        }
        .menuIndicator(.hidden).menuStyle(.button)
        .buttonStyle(LibraryButtonStyle(emphasis: .segment, padding: 0, cornerRadius: 0))
        .help(frameIssue ?? "另存当前帧为 PNG 文件").accessibilityLabel("更多保存方式")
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
    guard time.seconds.isFinite, let version = ThumbnailFileVersion.read(file, for: .videos) else {
      actionError = "无法读取当前帧。"
      return
    }
    frameNotice = nil
    actionError = nil
    frameTask = Task { @MainActor in
      defer { frameTask = nil }
      do {
        let frame = try await LibraryVideo.captureFrame(at: time, in: source)
        try Task.checkCancellation()
        guard let current = model.items.first(where: { $0.id == item.id }),
          model.url(for: current) == file, version.matches(file)
        else { throw LibraryVideoError.missingSource }

        switch destination {
        case .clipboard:
          guard ClipboardWriter.write(frame.png, for: .png) else { throw CocoaError(.fileWriteUnknown) }
          frameNotice = "已拷贝当前帧 · \(frame.timestamp)"
        case .library:
          let result = try await model.saveVideoFrame(frame, from: current, version: version)
          let message = result.wasDuplicate ? "当前帧已在灵感库中" : "当前帧已保存到灵感库"
          frameNotice = message + " · " + frame.timestamp
        case .file:
          try exportFrame(frame, videoTitle: current.title)
        }
      } catch {
        if !Task.isCancelled { actionError = error.localizedDescription }
      }
    }
  }

  private func exportFrame(_ frame: LibraryVideo.CapturedFrame, videoTitle: String) throws {
    let wasPresenting = model.presentingDialog
    model.presentingDialog = true
    defer { model.presentingDialog = wasPresenting }
    let panel = NSSavePanel()
    WorkbenchAppearance.apply(to: panel)
    panel.title = "另存当前帧"
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = frame.fileName(for: videoTitle)
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    try Task.checkCancellation()
    try frame.png.write(to: destination, options: .atomic)
    frameNotice = "已另存当前帧 · \(frame.timestamp)"
  }

  private func load() async {
    do {
      let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
      let loadedDuration = try await LibraryVideo.loadDuration(of: asset)
      let loadedPrecision = await LibraryVideo.framePrecision(in: asset)
      try Task.checkCancellation()
      precision = loadedPrecision
      trim = VideoTrimSelection(duration: loadedDuration)
      player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
      if let initialFrame, !startsEditing {
        let target = CMTime(value: initialFrame.value, timescale: initialFrame.timescale)
        if initialFrame.belongs(to: item), target.isNumeric, target >= .zero, target < loadedDuration,
          await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) {
          playbackTime = player.currentTime()
        } else {
          actionError = "已打开视频，无法定位到保存的帧。"
        }
        try Task.checkCancellation()
      }
      timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10),
        queue: .main) { time in
        MainActor.assumeIsolated {
          if time.isNumeric && frameStepTask == nil && !isSeekingTimeline { playbackTime = time }
        }
      }
      source = asset
      let edges = try? await LibraryVideo.frameEdges(in: asset)
      if !Task.isCancelled, source === asset { frameEdges = edges }
    } catch {
      if !Task.isCancelled { loadError = LibraryVideoError.unplayable.localizedDescription }
    }
  }

  private func setBoundary(_ value: Double, isStart: Bool, seek: Bool) {
    guard let position = trim.setBoundary(value, isStart: isStart) else { return }
    actionError = nil
    player.pause()
    player.currentItem?.forwardPlaybackEndTime = .invalid
    if seek {
      player.seek(to: CMTime(seconds: position, preferredTimescale: 600_000),
        toleranceBefore: .zero, toleranceAfter: .zero)
    }
  }

  private func returnToPreview() {
    player.pause()
    player.currentItem?.forwardPlaybackEndTime = .invalid
    if player.currentTime().isNumeric { playbackTime = player.currentTime() }
    volume.sync(from: player)
    editing = false
  }

  private func playSelection() {
    guard let range = try? trim.range() else { return }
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
    guard !isSaving, saveIssue == nil, let source else { return }
    player.pause()
    player.currentItem?.forwardPlaybackEndTime = .invalid
    actionError = nil
    frameNotice = nil
    exportTask = Task { @MainActor in
      defer { exportTask = nil }
      do {
        let range = try trim.range()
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
