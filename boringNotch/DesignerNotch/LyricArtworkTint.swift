import Foundation
import ImageIO

/// A light sRGB tint for text on the island's dark material.
struct LyricArtworkTint: Equatable, Sendable {
  let red: Double
  let green: Double
  let blue: Double

  init?(thumbnail: Data) {
    let side = 24
    guard let source = CGImageSourceCreateWithData(thumbnail as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: side,
      ] as CFDictionary),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: side * 4, space: colorSpace,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
      let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    bitmap.clear(CGRect(x: 0, y: 0, width: side, height: side))
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

    // Use the dominant hue rather than averaging opposing hues into gray.
    let binCount = 12
    var bins = [(weight: Double, red: Double, green: Double, blue: Double)](
      repeating: (0, 0, 0, 0), count: binCount)
    for offset in stride(from: 0, to: side * side * 4, by: 4) {
      let alpha = Double(pixels[offset + 3])
      guard alpha >= 180 else { continue }
      let r = Double(pixels[offset]) / alpha
      let g = Double(pixels[offset + 1]) / alpha
      let b = Double(pixels[offset + 2]) / alpha
      let brightest = max(r, g, b)
      let chroma = brightest - min(r, g, b)
      guard brightest >= 0.18, chroma >= 0.10 else { continue }
      let hue: Double
      if brightest == r { hue = (g - b) / chroma }
      else if brightest == g { hue = 2 + (b - r) / chroma }
      else { hue = 4 + (r - g) / chroma }
      let bin = (Int((hue * 2).rounded()) + binCount) % binCount
      let weight = chroma * alpha / 255
      bins[bin].weight += weight
      bins[bin].red += weight * r
      bins[bin].green += weight * g
      bins[bin].blue += weight * b
    }
    let sample = bins.max { $0.weight < $1.weight }
    guard let sample, sample.weight >= Double(side * side) * 0.025 else { return nil }
    red = 0.82 + 0.18 * sample.red / sample.weight
    green = 0.82 + 0.18 * sample.green / sample.weight
    blue = 0.82 + 0.18 * sample.blue / sample.weight
  }
}
