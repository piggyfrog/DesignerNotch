import SwiftUI

enum PhotoAdjustmentValue {
  static func snapped(_ amount: Double, step: Double, range: ClosedRange<Double>) -> Double {
    let rounded = (amount / step).rounded() * step
    return rounded == 0 ? 0 : min(range.upperBound, max(range.lowerBound, rounded))
  }

  static func label(_ value: Double, signed: Bool = true, precision: Int = 0, unit: String = "") -> String {
    let normalized = value == 0 ? 0.0 : value
    let number = normalized.formatted(.number.precision(.fractionLength(precision)))
    return (signed && normalized > 0 ? "+" : "") + number + unit
  }

  static func swatchHelp(_ color: PhotoColorBand, adjustment: PhotoColorAdjustment?) -> String {
    guard let adjustment else { return color.rawValue }
    let values = [("色相", adjustment.hue), ("饱和度", adjustment.saturation), ("明亮度", adjustment.luminance)]
    let changed = values.compactMap { name, amount in amount == 0 ? nil : "\(name) \(label(amount))" }
    return ([color.rawValue] + changed).joined(separator: " · ")
  }
}

/// Direction cues sit behind the native slider, including while its thumb is pressed.
enum PhotoSliderRamp {
  case temperature, tint, hue
  case bandHue(PhotoColorBand), bandSaturation(PhotoColorBand), bandLightness(PhotoColorBand)

  var colors: [Color] {
    let middle = Color(white: 0.42)
    func tone(_ angle: Double, saturation: Double = 0.76, brightness: Double = 0.91) -> Color {
      let unit = angle / 360
      return Color(hue: unit - floor(unit), saturation: saturation, brightness: brightness)
    }
    switch self {
    case .temperature:
      return [tone(214), middle, tone(39)]
    case .tint:
      return [tone(137), middle, tone(310)]
    case .hue:
      return stride(from: -180.0, through: 180.0, by: 30).map { tone($0, saturation: 0.69) }
    case .bandHue(let band):
      return [-30.0, 0, 30].map { tone(band.hueAngle + $0) }
    case .bandSaturation(let band):
      return [middle, tone(band.hueAngle, saturation: 1)]
    case .bandLightness(let band):
      return [Color(white: 0.09), tone(band.hueAngle), Color(white: 0.93)]
    }
  }
}

struct PhotoAdjustmentReadout: View {
  static let columnWidth: CGFloat = 54
  let title: String
  let display: String
  let changed: Bool
  let reset: () -> Void
  @State private var hovered = false
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    let active = hovered && enabled && changed
    let label = Text(display)
      .font(.caption.monospacedDigit())
      .foregroundStyle(changed ? LibraryStyle.accent : LibraryStyle.muted)
      .lineLimit(1).minimumScaleFactor(0.8)
      .padding(.horizontal, 4)
      .frame(width: Self.columnWidth, height: 23, alignment: .trailing)
      .background(active ? LibraryStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 5))
      .accessibilityHidden(true)
    if changed && enabled {
      label.contentShape(Rectangle())
        .onTapGesture(count: 2, perform: reset)
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .help("双击重置\(title)")
    } else {
      label
    }
  }
}

struct PhotoStudioControls: View {
  @Binding var edits: PhotoStudioEdits
  let onEditingChanged: (Bool) -> Void

  @State private var expanded: Set<Section> = [.light]
  @State private var band = PhotoColorBand.red
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorSchemeContrast) private var contrast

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
    var ramp: PhotoSliderRamp?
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
    Adjustment(name: "色温", key: \.temperature, ramp: .temperature),
    Adjustment(name: "色偏", key: \.tint, ramp: .tint),
  ]

  private static let color: [Adjustment] = [
    Adjustment(name: "自然饱和度", key: \.vibrance),
    Adjustment(name: "饱和度", key: \.saturation),
    Adjustment(name: "色相", key: \.hue, range: -180.0...180.0, unit: "°", ramp: .hue),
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
        .help(edited ? "重置\(section.rawValue)" : "\(section.rawValue)未调整")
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
        ), range: control.range, step: control.step, unit: control.unit, ramp: control.ramp)
      }
    }
  }

  private func slider(
    _ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
    step: Double = 1, unit: String = "", ramp: PhotoSliderRamp? = nil
  ) -> some View {
    let current = value.wrappedValue
    let display = PhotoAdjustmentValue.label(current, signed: range.lowerBound < 0,
      precision: step < 1 ? 2 : 0, unit: unit)
    let snapped = Binding(get: { value.wrappedValue }, set: { amount in
      value.wrappedValue = PhotoAdjustmentValue.snapped(amount, step: step, range: range)
    })
    return HStack(spacing: 6) {
      Text(title).font(.caption).foregroundStyle(LibraryStyle.text)
        .lineLimit(1).minimumScaleFactor(0.9)
        .frame(width: PhotoAdjustmentReadout.columnWidth, alignment: .leading)
        .accessibilityHidden(true)
      Slider(value: snapped, in: range, onEditingChanged: onEditingChanged)
        .controlSize(.small)
        .background {
          if let ramp, enabled, contrast != .increased {
            Capsule().fill(LinearGradient(colors: ramp.colors, startPoint: .leading, endPoint: .trailing))
              .frame(height: 4).allowsHitTesting(false).accessibilityHidden(true)
          }
          if range.lowerBound == -range.upperBound, current != 0, enabled, contrast != .increased {
            Rectangle().fill(LibraryStyle.muted.opacity(0.72))
              .frame(width: 1, height: 8).allowsHitTesting(false).accessibilityHidden(true)
          }
        }
        .accessibilityLabel(title)
        .accessibilityValue(display)
        .accessibilityAdjustableAction { direction in
          switch direction {
          case .increment: change { snapped.wrappedValue += step }
          case .decrement: change { snapped.wrappedValue -= step }
          @unknown default: break
          }
        }
        .accessibilityAction(named: Text("重置\(title)")) {
          if current != 0 { change { value.wrappedValue = 0 } }
        }
      PhotoAdjustmentReadout(title: title, display: display, changed: current != 0) {
        change { value.wrappedValue = 0 }
      }
    }
    .frame(minHeight: 25)
  }

  private func bandButton(_ color: PhotoColorBand) -> some View {
    let edited = edits.colorMixer[color] != nil
    return Button { band = color } label: {
      VStack(spacing: 3) {
        Circle().fill(swatch(color)).frame(width: 15, height: 15)
          .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
          .padding(3)
          .overlay(Circle().strokeBorder(color == band ? LibraryStyle.text : .clear, lineWidth: 1.5))
        Circle().fill(edited ? LibraryStyle.accent : .clear)
          .frame(width: 4, height: 4)
      }
      .frame(maxWidth: .infinity, minHeight: 28)
      .contentShape(Rectangle())
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28, padding: 0, cornerRadius: 6))
    .help(PhotoAdjustmentValue.swatchHelp(color, adjustment: edits.colorMixer[color]))
    .accessibilityLabel(color.rawValue)
    .accessibilityValue(edited ? "已调整" : "")
    .accessibilityAddTraits(color == band ? .isSelected : [])
  }

  private var colorMixer: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 0) {
        ForEach(PhotoColorBand.allCases) { color in bandButton(color) }
      }
      HStack(spacing: 4) {
        Text(band.rawValue).font(.caption.weight(.semibold)).foregroundStyle(LibraryStyle.text)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button("重置\(band.rawValue)", systemImage: "arrow.counterclockwise") {
          change { edits.colorMixer[band] = nil }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0))
        .help(edits.colorMixer[band] == nil ? "\(band.rawValue)未调整" : "重置\(band.rawValue)")
        .disabled(edits.colorMixer[band] == nil)
      }
      VStack(spacing: 2) {
        slider("色相", value: mixerValue(\.hue, for: band), ramp: .bandHue(band))
        slider("饱和度", value: mixerValue(\.saturation, for: band), ramp: .bandSaturation(band))
        slider("明亮度", value: mixerValue(\.luminance, for: band), ramp: .bandLightness(band))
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

struct PhotoStudioCurvePlot: View {
  let points: [CGPoint]

  // Match the natural cubic spline through the five evenly spaced tone controls.
  // The three inner coefficients solve a tridiagonal system with zero end curvature.
  nonisolated static func trace(_ points: [CGPoint]) -> [CGPoint] {
    guard points.count == 5 else { return points }
    let y = points.map(\.y)
    let left = y[0] - 2 * y[1] + y[2]
    let middle = y[1] - 2 * y[2] + y[3]
    let right = y[2] - 2 * y[3] + y[4]
    let center = (4 * middle - left - right) / 14
    let coefficients: [CGFloat] = [0, (left - center) / 4, center, (right - center) / 4, 0]
    let steps = 32
    var samples = [points[0]]
    for i in 0..<4 {
      for step in 1...steps {
        let b = CGFloat(step) / CGFloat(steps)
        let a = 1 - b
        let x = a * points[i].x + b * points[i + 1].x
        let value = a * y[i] + b * y[i + 1]
          + (a * a * a - a) * coefficients[i] + (b * b * b - b) * coefficients[i + 1]
        samples.append(CGPoint(x: x, y: min(1, max(0, value))))
      }
    }
    return samples
  }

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
      let curve = Path { $0.addLines(Self.trace(points).map(map)) }
      var adjustment = curve
      adjustment.closeSubpath()
      context.fill(adjustment, with: .color(LibraryStyle.accent.opacity(0.14)), style: FillStyle(eoFill: true))
      context.stroke(guide, with: .color(LibraryStyle.muted.opacity(0.65)),
        style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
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
