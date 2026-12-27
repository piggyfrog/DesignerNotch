import CoreGraphics
import Dispatch
import SwiftUI

@MainActor struct LibraryVideoTimeline: View {
  /// Sample the newest hover point at a bounded rate. A continuous stream of
  /// pointer events must not keep restarting the initial delay. While dragging,
  /// give the player priority and only decode when the pointer rests.
  @MainActor final class PreviewSampler {
    private(set) var target: Double?
    private var worker: Task<Void, Never>?
    private var ready = ContinuousClock.now
    private var nextSample = ContinuousClock.now

    func request(_ fraction: Double, dragging: Bool, sample: @escaping @MainActor (Double) async -> Void) {
      let now = ContinuousClock.now
      if target == nil { ready = now.advanced(by: .milliseconds(30)) }
      if dragging { ready = now.advanced(by: .milliseconds(80)) }
      target = fraction
      guard worker == nil else { return }
      worker = Task { @MainActor [weak self] in
        guard let self else { return }
        defer { if !Task.isCancelled { worker = nil } }
        while !Task.isCancelled, let fraction = target {
          let deadline = max(ready, nextSample)
          if ContinuousClock.now < deadline {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            continue
          }
          nextSample = .now.advanced(by: .milliseconds(50))
          await sample(fraction)
          if target == fraction { return }
        }
      }
    }

    func cancel(keepingTarget: Bool = false) {
      worker?.cancel()
      worker = nil
      if !keepingTarget { target = nil }
    }
  }

  struct Preview {
    let fraction: Double
    let image: CGImage
    let timeLabel: String

    // The bubble stays anchored to the sample's real time. Hide it on a
    // larger jump, or immediately when the user starts a precise seek.
    static func showsSample(_ sample: Double, at pointer: Double, width: CGFloat, tracking: Bool) -> Bool {
      guard sample.isFinite, pointer.isFinite, width.isFinite, width > 0 else { return false }
      if sample == pointer { return true }
      return !tracking && abs(pointer - sample) * width <= min(width * 0.075, 36)
    }

    // Keep the familiar 16:9 footprint, fitting other ratios into a similar area.
    // Cap portrait height so it stays below the decoded frame's 144-pixel limit.
    static func size(for pixels: CGSize, trackWidth: CGFloat) -> CGSize {
      guard trackWidth.isFinite, trackWidth > 0, pixels.width > 0, pixels.height > 0 else { return .zero }
      let ratio = pixels.width / pixels.height
      guard ratio.isFinite, ratio > 0 else { return .zero }
      let maxWidth: CGFloat = 168
      let area = maxWidth * maxWidth * 9 / 16
      let width = min(trackWidth, maxWidth, sqrt(area * ratio), 132 * ratio)
      return CGSize(width: width, height: width / ratio)
    }
  }

  let playbackFraction: Double
  let duration: Double
  let preview: Preview?
  var precision: LibraryVideo.TimePrecision = .centiseconds
  var isEnabled: Bool = true
  let onHover: (Double?) -> Void
  let onScrub: (Double) -> Void
  let onScrubCancel: () -> Void
  let onSeek: (Double) -> Void

  private struct Scrub {
    let id = UUID()
    var fraction: Double
  }

  @State private var hoverFraction: Double?
  @State private var pointerOverTrack = false
  @State private var scrub: Scrub?
  @GestureState private var isTracking = false

  private var position: Double { scrub?.fraction ?? clamped(playbackFraction) }
  private var availableDuration: Double { duration.isFinite ? max(0, duration) : 0 }

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let height = geometry.size.height
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.16)).frame(height: 4)
        Capsule().fill(LibraryStyle.accent).frame(width: width * position, height: 4)
        if let hoverFraction {
          Capsule().fill(LibraryStyle.text.opacity(0.65)).frame(width: 2, height: 10)
            .position(x: width * hoverFraction, y: height / 2)
        }
        Circle().fill(LibraryStyle.accent).frame(width: 9, height: 9)
          .position(x: width * position, y: height / 2)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .onContinuousHover { phase in
        switch phase {
        case .active(let location):
          pointerOverTrack = true
          if isEnabled, !isTracking, width > 0 { setHover(clamped(location.x / width)) }
        case .ended:
          pointerOverTrack = false
          if !isTracking { setHover(nil) }
        }
      }
      .gesture(scrubGesture(in: geometry.size))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("视频进度条")
      .accessibilityValue("\(timeLabel(position)) / \(timeLabel(1))")
      .accessibilityAdjustableAction(adjust)
      .overlay(alignment: .bottomLeading) {
        if isEnabled, let hoverFraction {
          let frame = preview.flatMap {
            Preview.showsSample($0.fraction, at: hoverFraction, width: width, tracking: isTracking) ? $0 : nil
          }
          thumbnail(at: frame?.fraction ?? hoverFraction, width: width, frame: frame)
            .offset(y: -height - 5)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("时间轴预览 \(frame?.timeLabel ?? timeLabel(hoverFraction))")
            .accessibilityAddTraits(.isImage)
            .accessibilityHidden(frame == nil)
        }
      }
    }
    .frame(height: 24)
    .disabled(!isEnabled)
    .onChange(of: isEnabled) { _, enabled in
      if !enabled {
        cancelScrub()
        setHover(nil)
      }
    }
    .onChange(of: isTracking) { _, tracking in
      guard !tracking else { return }
      if let endingID = scrub?.id {
        // The gesture state may reset before the release handler commits the seek.
        DispatchQueue.main.async {
          if scrub?.id == endingID { cancelScrub() }
        }
      }
      if !pointerOverTrack { setHover(nil) }
    }
    .onDisappear {
      cancelScrub()
      setHover(nil)
    }
  }

  private func scrubGesture(in size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .updating($isTracking) { _, tracking, _ in tracking = true }
      .onChanged { value in
        guard isEnabled, size.width > 0 else { return }
        let fraction = clamped(value.location.x / size.width)
        setHover(fraction)
        guard scrub != nil || abs(value.translation.width) >= 3 else { return }
        guard scrub?.fraction != fraction else { return }
        if scrub == nil { scrub = Scrub(fraction: fraction) }
        else { scrub?.fraction = fraction }
        onScrub(fraction)
      }
      .onEnded { value in
        guard isEnabled, size.width > 0 else { return }
        let fraction = clamped(value.location.x / size.width)
        pointerOverTrack = CGRect(origin: .zero, size: size).contains(value.location)
        scrub = nil
        setHover(fraction)
        onSeek(fraction)
        if !pointerOverTrack { setHover(nil) }
      }
  }

  private func cancelScrub() {
    guard scrub != nil else { return }
    scrub = nil
    onScrubCancel()
  }

  private func thumbnail(at fraction: Double, width: CGFloat, frame: Preview?) -> some View {
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.corner)
    let labelWidth = min(width, (availableDuration >= 3600 ? 94 : 74) + (precision == .milliseconds ? 7 : 0))
    // Clamp each element separately so decoding a frame never shifts the time under the pointer.
    func leading(_ elementWidth: CGFloat) -> CGFloat {
      min(max(0, width * fraction - elementWidth / 2), width - elementWidth)
    }
    return VStack(alignment: .leading, spacing: 4) {
      if let frame {
        let size = Preview.size(for: CGSize(width: frame.image.width, height: frame.image.height), trackWidth: width)
        let anchorWidth = max(size.width, labelWidth)
        Image(decorative: frame.image, scale: 1)
          .resizable().scaledToFit()
          .frame(width: size.width, height: size.height)
          .background(LibraryStyle.panel)
          .clipShape(shape)
          .overlay(shape.strokeBorder(LibraryStyle.stroke))
          .offset(x: leading(anchorWidth) + (anchorWidth - size.width) / 2)
      }
      Text(frame?.timeLabel ?? timeLabel(fraction))
        .font(.caption2.monospacedDigit().weight(.medium))
        .lineLimit(1).minimumScaleFactor(0.85)
        .foregroundStyle(LibraryStyle.text)
        .frame(width: labelWidth, height: 24)
        .background(LibraryStyle.panel, in: Capsule())
        .overlay(Capsule().strokeBorder(LibraryStyle.stroke))
        .offset(x: leading(labelWidth))
    }
    .fixedSize()
    .shadow(color: .black.opacity(0.48), radius: 9, y: 4)
  }

  private func adjust(_ direction: AccessibilityAdjustmentDirection) {
    guard isEnabled, availableDuration > 0 else { return }
    let step = min(0.05, 5 / availableDuration)
    switch direction {
    case .increment: onSeek(clamped(position + step))
    case .decrement: onSeek(clamped(position - step))
    @unknown default: break
    }
  }

  private func setHover(_ fraction: Double?) {
    guard hoverFraction != fraction else { return }
    hoverFraction = fraction
    onHover(fraction)
  }

  private func clamped(_ fraction: Double) -> Double {
    fraction.isFinite ? min(max(fraction, 0), 1) : 0
  }

  private func timeLabel(_ fraction: Double) -> String {
    precision.label(fraction * availableDuration)
  }
}
