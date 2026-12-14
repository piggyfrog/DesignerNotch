import CoreGraphics
import Dispatch
import SwiftUI

@MainActor struct LibraryVideoTimeline: View {
  struct Preview {
    let image: CGImage
    let timeLabel: String
  }

  let playbackFraction: Double
  let duration: Double
  let preview: Preview?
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
          let bubbleWidth = min(width, preview == nil ? 74 : 168)
          let edge = min(max(0, width * hoverFraction - bubbleWidth / 2), width - bubbleWidth)
          thumbnail(at: hoverFraction, width: bubbleWidth)
            .offset(x: edge, y: -height - 5)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("时间轴预览 \(preview?.timeLabel ?? "")")
            .accessibilityAddTraits(.isImage)
            .accessibilityHidden(preview == nil)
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

  private func thumbnail(at fraction: Double, width: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.corner)
    return VStack(spacing: 0) {
      if let preview {
        Image(decorative: preview.image, scale: 1)
          .resizable().scaledToFit()
          .frame(width: width, height: width * 9 / 16)
          .background(LibraryStyle.well)
      }
      Text(preview?.timeLabel ?? timeLabel(fraction))
        .font(.caption2.monospacedDigit().weight(.medium))
        .foregroundStyle(LibraryStyle.text)
        .frame(width: width, height: 24)
    }
    .background(LibraryStyle.panel)
    .clipShape(shape)
    .overlay(shape.strokeBorder(LibraryStyle.stroke))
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
    LibraryVideo.timeLabel(fraction * availableDuration, precise: true)
  }
}
