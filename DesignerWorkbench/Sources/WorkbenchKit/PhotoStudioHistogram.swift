import SwiftUI

struct PhotoStudioHistogram: Sendable {
  let red: [Int]
  let green: [Int]
  let blue: [Int]
  let blackPercent: Double
  let whitePercent: Double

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
    var red = [Int](repeating: 0, count: 64)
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
      red[r / 4] += 1
      green[g / 4] += 1
      blue[b / 4] += 1
      if max(r, g, b) <= 1 { black += 1 }
      if min(r, g, b) >= 254 { white += 1 }
      count += 1
    }
    guard count > 0 else { return nil }
    return Self(red: red, green: green, blue: blue,
      blackPercent: Double(black) / Double(count), whitePercent: Double(white) / Double(count))
  }
}

struct PhotoStudioHistogramView: View {
  let histogram: PhotoStudioHistogram?

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("RGB 直方图").font(.caption.weight(.semibold))
        Spacer()
        if let histogram {
          let black = histogram.blackPercent.formatted(.percent.precision(.fractionLength(1)))
          let white = histogram.whitePercent.formatted(.percent.precision(.fractionLength(1)))
          Text("黑 \(black)  白 \(white)").font(.caption2.monospacedDigit())
            .help("预览中接近纯黑和纯白的像素比例")
        }
      }
      .foregroundStyle(LibraryStyle.muted)
      Canvas { context, bounds in
        let guide = Path { path in
          for division in 1...3 {
            let x = bounds.width * CGFloat(division) / 4
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
          }
        }
        context.stroke(guide, with: .color(LibraryStyle.stroke), lineWidth: 1)
        guard let histogram else { return }
        let maximum = max(histogram.red.max() ?? 0, histogram.green.max() ?? 0, histogram.blue.max() ?? 0, 1)
        let channels: [([Int], Color)] = [
          (histogram.red, Color(red: 0.97, green: 0.37, blue: 0.46)),
          (histogram.green, Color(red: 0.39, green: 0.86, blue: 0.64)),
          (histogram.blue, Color(red: 0.40, green: 0.64, blue: 1)),
        ]
        for (values, color) in channels {
          let path = Path { path in
            path.move(to: CGPoint(x: 0, y: bounds.height))
            for (index, value) in values.enumerated() {
              let x = bounds.width * CGFloat(index) / CGFloat(values.count - 1)
              let y = bounds.height * (1 - sqrt(CGFloat(value) / CGFloat(maximum)) * 0.93)
              path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: bounds.width, y: bounds.height))
            path.closeSubpath()
          }
          context.fill(path, with: .color(color.opacity(0.38)))
        }
      }
      .frame(height: 59)
      .background(LibraryStyle.canvas, in: RoundedRectangle(cornerRadius: 6))
      .clipShape(RoundedRectangle(cornerRadius: 6))
      .accessibilityHidden(true)
    }
    .accessibilityElement(children: .combine)
  }
}
