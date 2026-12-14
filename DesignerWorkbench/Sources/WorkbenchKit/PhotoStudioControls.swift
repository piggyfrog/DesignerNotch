import SwiftUI

struct PhotoStudioControls: View {
  @Binding var edits: PhotoStudioEdits
  let onEditingChanged: (Bool) -> Void

  @State private var expanded: Set<Section> = [.light]
  @State private var band = PhotoColorBand.red

  private enum Section: String {
    case light = "光线"
    case color = "颜色"
    case curve = "色调曲线"
    case mixer = "颜色混合器"
    case detail = "细节与效果"

    var symbol: String {
      switch self {
      case .light: "sun.max"
      case .color: "circle.lefthalf.filled"
      case .curve: "chart.xyaxis.line"
      case .mixer: "slider.horizontal.3"
      case .detail: "sparkles"
      }
    }
  }

  private struct Adjustment: Identifiable {
    let name: String
    let key: WritableKeyPath<PhotoStudioEdits, Double>
    var range = -100.0...100.0
    var step = 1.0
    var unit = ""
    var id: String { name }
  }

  private static let light: [Adjustment] = [
    Adjustment(name: "曝光", key: \.exposure, range: -3.0...3.0, step: 0.05, unit: " EV"),
    Adjustment(name: "对比度", key: \.contrast),
    Adjustment(name: "高光", key: \.highlights),
    Adjustment(name: "阴影", key: \.shadows),
    Adjustment(name: "白色色阶", key: \.whites),
    Adjustment(name: "黑色色阶", key: \.blacks),
  ]

  private static let whiteBalance: [Adjustment] = [
    Adjustment(name: "色温", key: \.temperature),
    Adjustment(name: "色偏", key: \.tint),
  ]

  private static let color: [Adjustment] = [
    Adjustment(name: "自然饱和度", key: \.vibrance),
    Adjustment(name: "饱和度", key: \.saturation),
    Adjustment(name: "色相", key: \.hue, range: -180.0...180.0, unit: "°"),
  ]

  private static let curve: [Adjustment] = [
    Adjustment(name: "高光", key: \.curveHighlights),
    Adjustment(name: "亮调", key: \.curveLights),
    Adjustment(name: "暗调", key: \.curveDarks),
    Adjustment(name: "阴影", key: \.curveShadows),
  ]

  private static let detail: [Adjustment] = [
    Adjustment(name: "纹理", key: \.texture),
    Adjustment(name: "清晰度", key: \.clarity),
    Adjustment(name: "锐化", key: \.sharpening, range: 0...100),
    Adjustment(name: "降噪", key: \.noiseReduction, range: 0...100),
    Adjustment(name: "暗角", key: \.vignette),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      adjustmentGroup(.light, controls: Self.light)
      LibraryStyle.divider
      colorGroup
      LibraryStyle.divider
      group(.curve, edited: hasChanges(Self.curve), reset: { reset(Self.curve) }) {
        PhotoStudioCurvePlot(points: edits.toneCurvePoints)
        adjustmentRows(Self.curve)
      }
      LibraryStyle.divider
      group(.mixer, edited: !edits.colorMixer.isEmpty, reset: { edits.colorMixer.removeAll() }) {
        colorMixer
      }
      LibraryStyle.divider
      adjustmentGroup(.detail, controls: Self.detail)
    }
  }

  private var colorGroup: some View {
    let controls = Self.whiteBalance + Self.color
    return group(.color, edited: edits.monochrome || hasChanges(controls), reset: {
      reset(controls)
      edits.monochrome = false
    }) {
      Toggle("黑白", isOn: Binding(get: { edits.monochrome }, set: { enabled in
        change { edits.monochrome = enabled }
      }))
      .toggleStyle(.switch)
      .controlSize(.mini)
      .font(.callout)
      .frame(maxWidth: .infinity, alignment: .leading)
      Text("白平衡").font(.caption.weight(.medium)).foregroundStyle(LibraryStyle.muted)
        .accessibilityAddTraits(.isHeader)
      adjustmentRows(Self.whiteBalance)
      LibraryStyle.divider
      adjustmentRows(Self.color)
    }
  }

  private func adjustmentGroup(_ section: Section, controls: [Adjustment]) -> some View {
    group(section, edited: hasChanges(controls), reset: { reset(controls) }) { adjustmentRows(controls) }
  }

  private func group<Content: View>(
    _ section: Section, edited: Bool, reset: @escaping () -> Void, @ViewBuilder content: () -> Content
  ) -> some View {
    let isExpanded = expanded.contains(section)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 3) {
        Button {
          if isExpanded { expanded.remove(section) }
          else { expanded.insert(section) }
        } label: {
          HStack(spacing: 8) {
            Image(systemName: section.symbol).frame(width: 14)
              .foregroundStyle(edited ? LibraryStyle.accent : LibraryStyle.muted)
              .accessibilityHidden(true)
            Text(section.rawValue).foregroundStyle(LibraryStyle.text)
            Spacer(minLength: 0)
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
              .font(.system(size: 8, weight: .semibold))
              .foregroundStyle(LibraryStyle.muted)
              .accessibilityHidden(true)
          }
          .padding(.leading, 5).padding(.trailing, 6)
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 34, padding: 0))
        .accessibilityValue(isExpanded ? "已展开" : "已折叠")

        Button {
          change(reset)
        } label: {
          Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .medium))
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
        .accessibilityLabel("重置\(section.rawValue)")
        .help("重置\(section.rawValue)")
        .disabled(!edited)
      }

      if isExpanded {
        VStack(alignment: .leading, spacing: 7, content: content)
          .padding(.horizontal, 6).padding(.top, 3).padding(.bottom, 11)
      }
    }
  }

  private func adjustmentRows(_ controls: [Adjustment]) -> some View {
    VStack(spacing: 2) {
      ForEach(controls) { control in
        slider(control.name, value: Binding(
          get: { edits[keyPath: control.key] },
          set: { edits[keyPath: control.key] = $0 }
        ), range: control.range, step: control.step, unit: control.unit)
      }
    }
  }

  private func slider(
    _ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
    step: Double = 1, unit: String = ""
  ) -> some View {
    let current = value.wrappedValue
    let formatted = current.formatted(.number.precision(.fractionLength(step < 1 ? 2 : 0)))
    let display = (current > 0 && range.lowerBound < 0 ? "+" : "") + formatted + unit
    let snapped = Binding(get: { value.wrappedValue }, set: { amount in
      let rounded = (amount / step).rounded() * step
      value.wrappedValue = min(range.upperBound, max(range.lowerBound, rounded))
    })
    return HStack(spacing: 8) {
      Text(title).font(.caption).foregroundStyle(LibraryStyle.text)
        .frame(width: 62, alignment: .leading).lineLimit(1)
        .accessibilityHidden(true)
      Slider(value: snapped, in: range, onEditingChanged: onEditingChanged)
        .controlSize(.small)
        .accessibilityLabel(title)
        .accessibilityValue(display)
        .accessibilityAdjustableAction { direction in
          switch direction {
          case .increment: change { snapped.wrappedValue += step }
          case .decrement: change { snapped.wrappedValue -= step }
          @unknown default: break
          }
        }
      Text(display)
        .font(.caption.monospacedDigit())
        .foregroundStyle(current == 0 ? LibraryStyle.muted : LibraryStyle.accent)
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(width: 54, alignment: .trailing)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
          if current != 0 { change { value.wrappedValue = 0 } }
        }
        .help("双击数值可重置\(title)")
        .accessibilityHidden(true)
    }
    .frame(minHeight: 25)
  }

  private var colorMixer: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 0) {
        ForEach(PhotoColorBand.allCases) { color in
          Button { band = color } label: {
            Circle().fill(swatch(color)).frame(width: 15, height: 15)
              .overlay {
                Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
              }
              .padding(3)
              .overlay {
                Circle().strokeBorder(color == band ? LibraryStyle.text : .clear, lineWidth: 1.5)
              }
              .overlay(alignment: .bottomTrailing) {
                if edits.colorMixer[color] != nil {
                  Circle().fill(LibraryStyle.text).frame(width: 5, height: 5)
                }
              }
              .frame(maxWidth: .infinity, minHeight: 28)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(color.rawValue)
          .accessibilityLabel(color.rawValue)
          .accessibilityAddTraits(color == band ? .isSelected : [])
        }
      }
      HStack(spacing: 4) {
        Text(band.rawValue).font(.caption.weight(.medium)).foregroundStyle(LibraryStyle.muted)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button("重置\(band.rawValue)", systemImage: "arrow.counterclockwise") {
          change { edits.colorMixer[band] = nil }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0))
        .help("重置\(band.rawValue)")
        .disabled(edits.colorMixer[band] == nil)
      }
      VStack(spacing: 2) {
        slider("色相", value: mixerValue(\.hue, for: band))
        slider("饱和度", value: mixerValue(\.saturation, for: band))
        slider("明亮度", value: mixerValue(\.luminance, for: band))
      }
    }
  }

  private func mixerValue(_ key: WritableKeyPath<PhotoColorAdjustment, Double>, for band: PhotoColorBand)
    -> Binding<Double> {
    Binding(get: {
      edits.colorMixer[band]?[keyPath: key] ?? 0
    }, set: { value in
      var adjustment = edits.colorMixer[band] ?? PhotoColorAdjustment()
      adjustment[keyPath: key] = value
      edits.colorMixer[band] = adjustment == PhotoColorAdjustment() ? nil : adjustment
    })
  }

  private func swatch(_ color: PhotoColorBand) -> Color {
    Color(hue: color.hueAngle / 360, saturation: 0.71, brightness: 0.94)
  }

  private func hasChanges(_ controls: [Adjustment]) -> Bool {
    controls.contains { edits[keyPath: $0.key] != 0 }
  }

  private func reset(_ controls: [Adjustment]) {
    var updated = edits
    for control in controls { updated[keyPath: control.key] = 0 }
    edits = updated
  }

  private func change(_ action: () -> Void) {
    onEditingChanged(true)
    action()
    onEditingChanged(false)
  }
}

private struct PhotoStudioCurvePlot: View {
  let points: [CGPoint]

  var body: some View {
    Canvas { context, size in
      let area = CGRect(origin: .zero, size: size).insetBy(dx: 9, dy: 9)
      func map(_ point: CGPoint) -> CGPoint {
        CGPoint(x: area.minX + point.x * area.width, y: area.maxY - point.y * area.height)
      }
      let grid = Path { path in
        for step in 0...4 {
          let tick = CGFloat(step) / 4
          path.move(to: map(CGPoint(x: tick, y: 0)))
          path.addLine(to: map(CGPoint(x: tick, y: 1)))
          path.move(to: map(CGPoint(x: 0, y: tick)))
          path.addLine(to: map(CGPoint(x: 1, y: tick)))
        }
      }
      context.stroke(grid, with: .color(LibraryStyle.stroke), lineWidth: 1)
      let guide = Path { path in
        path.move(to: map(.zero))
        path.addLine(to: map(CGPoint(x: 1, y: 1)))
      }
      context.stroke(guide, with: .color(LibraryStyle.muted.opacity(0.55)),
        style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
      let curve = Path { $0.addLines(points.map(map)) }
      context.stroke(curve, with: .color(LibraryStyle.accent), lineWidth: 1.5)
      for point in points {
        let center = map(point)
        let node = CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4)
        context.fill(Path(ellipseIn: node), with: .color(LibraryStyle.accent))
      }
    }
    .frame(height: 94)
    .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
    .accessibilityHidden(true)
  }
}
