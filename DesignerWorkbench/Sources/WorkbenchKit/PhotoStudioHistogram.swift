import SwiftUI

struct PhotoStudioHistogram: Sendable {
  private static let levelsPerBin = 4
  private static let binCount = 256 / levelsPerBin
  let red: [Int]
  let green: [Int]
  let blue: [Int]
  let sampleCount: Int
  let blackPercent: Double
  let whitePercent: Double

  struct Readout {
    let levels: ClosedRange<Int>
    let red: Double
    let green: Double
    let blue: Double
  }

  // Leave room for both sides of the first and last peaks inside the rounded plot.
  static func plotInset(width: CGFloat) -> CGFloat { min(5, width / 4) }

  static func position(of bin: Int, width: CGFloat) -> CGFloat {
    let inset = plotInset(width: width)
    return inset + (width - 2 * inset) * CGFloat(bin) / CGFloat(binCount - 1)
  }

  static func bin(at x: CGFloat, width: CGFloat) -> Int? {
    guard width.isFinite, width > 0, x >= 0, x <= width else { return nil }
    let inset = plotInset(width: width)
    let fraction = min(1, max(0, (x - inset) / (width - 2 * inset)))
    return Int((fraction * CGFloat(binCount - 1)).rounded())
  }

  func readout(at bin: Int) -> Readout? {
    guard red.indices.contains(bin), sampleCount > 0 else { return nil }
    let start = bin * Self.levelsPerBin
    let total = Double(sampleCount)
    return Readout(levels: start...(start + Self.levelsPerBin - 1),
      red: Double(red[bin]) / total, green: Double(green[bin]) / total, blue: Double(blue[bin]) / total)
  }

  static func measure(_ image: CGImage) -> Self? {
    let width = 128
    let height = 128
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
      let data = context.data
    else { return nil }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    var red = [Int](repeating: 0, count: binCount)
    var green = red
    var blue = red
    var black = 0
    var white = 0
    var count = 0
    for offset in stride(from: 0, to: width * height * 4, by: 4) {
      let alpha = Int(pixels[offset + 3])
      guard alpha >= 128 else { continue }
      let r = min(255, (Int(pixels[offset]) * 255 + alpha / 2) / alpha)
      let g = min(255, (Int(pixels[offset + 1]) * 255 + alpha / 2) / alpha)
      let b = min(255, (Int(pixels[offset + 2]) * 255 + alpha / 2) / alpha)
      red[r / levelsPerBin] += 1
      green[g / levelsPerBin] += 1
      blue[b / levelsPerBin] += 1
      if max(r, g, b) <= 1 { black += 1 }
      if min(r, g, b) >= 254 { white += 1 }
      count += 1
    }
    guard count > 0 else { return nil }
    return Self(red: red, green: green, blue: blue, sampleCount: count,
      blackPercent: Double(black) / Double(count), whitePercent: Double(white) / Double(count))
  }
}

struct PhotoStudioHistogramHeader: View {
  let histogram: PhotoStudioHistogram?
  let bin: Int?

  var body: some View {
    HStack(spacing: 4) {
      if let bin, let value = histogram?.readout(at: bin) {
        Text("\(value.levels.lowerBound)–\(value.levels.upperBound)")
          .frame(width: 54, alignment: .leading)
        channel("R", value.red, .init(red: 1, green: 0.58, blue: 0.61))
        channel("G", value.green, .init(red: 0.45, green: 0.89, blue: 0.71))
        channel("B", value.blue, .init(red: 0.53, green: 0.74, blue: 1))
      } else {
        Text("RGB 直方图").font(.caption.weight(.semibold))
        Spacer()
        if let histogram {
          let black = histogram.blackPercent.formatted(.percent.precision(.fractionLength(1)))
          let white = histogram.whitePercent.formatted(.percent.precision(.fractionLength(1)))
          Text("黑 \(black)  白 \(white)")
            .help("预览中接近纯黑和纯白的像素比例")
        }
      }
    }
    .font(.caption2.monospacedDigit()).lineLimit(1)
    .foregroundStyle(LibraryStyle.muted)
    .frame(height: 15)
  }

  private func channel(_ name: String, _ fraction: Double, _ color: Color) -> some View {
    Text("\(name) \(fraction.formatted(.percent.precision(.fractionLength(1))))")
      .foregroundStyle(color)
      .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

struct PhotoStudioHistogramView: View {
  let histogram: PhotoStudioHistogram?
  @Environment(\.isEnabled) private var isEnabled
  @State private var hoveredBin: Int?

  var body: some View {
    let interactive = histogram != nil && isEnabled
    VStack(alignment: .leading, spacing: 5) {
      PhotoStudioHistogramHeader(histogram: histogram, bin: interactive ? hoveredBin : nil)
      Canvas(colorMode: .linear) { context, bounds in
        let inset = PhotoStudioHistogram.plotInset(width: bounds.width)
        let guide = Path { path in
          for division in 1...3 {
            let x = inset + (bounds.width - 2 * inset) * CGFloat(division) / 4
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
          }
        }
        context.stroke(guide, with: .color(LibraryStyle.stroke), lineWidth: 1)
        guard let histogram else { return }
        let maximum = max(histogram.red.max() ?? 0, histogram.green.max() ?? 0, histogram.blue.max() ?? 0, 1)
        // Equal contributions add to neutral gray regardless of draw order.
        context.blendMode = .plusLighter
        let channels: [([Int], Color)] = [
          (histogram.red, Color(.sRGBLinear, red: 0.80, green: 0.085, blue: 0.11)),
          (histogram.green, Color(.sRGBLinear, red: 0.05, green: 0.67, blue: 0.20)),
          (histogram.blue, Color(.sRGBLinear, red: 0.12, green: 0.215, blue: 0.66)),
        ]
        for (values, color) in channels {
          let path = Path { path in
            path.move(to: CGPoint(x: 0, y: bounds.height))
            for (index, value) in values.enumerated() {
              let x = PhotoStudioHistogram.position(of: index, width: bounds.width)
              let y = bounds.height * (1 - sqrt(CGFloat(value) / CGFloat(maximum)) * 0.93)
              path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: bounds.width, y: bounds.height))
            path.closeSubpath()
          }
          let fill = Gradient(colors: [color.opacity(0.44), color.opacity(0.32)])
          context.fill(path, with: .linearGradient(fill, startPoint: .zero,
            endPoint: CGPoint(x: 0, y: bounds.height)))
        }
      }
      .frame(height: 59)
      .background(LibraryStyle.canvas, in: RoundedRectangle(cornerRadius: 6))
      .overlay {
        GeometryReader { proxy in
          let width = proxy.size.width
          Color.clear.overlay(alignment: .leading) {
            if interactive, let hoveredBin {
              let x = PhotoStudioHistogram.position(of: hoveredBin, width: width)
              Rectangle().fill(.white.opacity(0.88)).frame(width: 1)
                .frame(width: 2).background(.black.opacity(0.4))
                .offset(x: max(0, min(x - 1, width - 2)))
            }
          }
          .contentShape(RoundedRectangle(cornerRadius: 6))
          .onContinuousHover { phase in
            var bin: Int?
            if interactive, case .active(let point) = phase {
              bin = PhotoStudioHistogram.bin(at: point.x, width: width)
            }
            if hoveredBin != bin { hoveredBin = bin }
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 6))
      .accessibilityHidden(true)
    }
    .onChange(of: interactive) { _, active in if !active { hoveredBin = nil } }
    .onDisappear { hoveredBin = nil }
    .accessibilityElement(children: .combine)
  }
}
