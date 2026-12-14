import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

enum PhotoColorBand: String, CaseIterable, Identifiable, Sendable {
  case red = "红色", orange = "橙色", yellow = "黄色", green = "绿色"
  case aqua = "青色", blue = "蓝色", purple = "紫色", magenta = "洋红"

  var id: Self { self }

  var hueAngle: Double {
    switch self {
    case .red: 0
    case .orange: 30
    case .yellow: 60
    case .green: 120
    case .aqua: 180
    case .blue: 240
    case .purple: 270
    case .magenta: 315
    }
  }
}

struct PhotoColorAdjustment: Equatable, Sendable {
  var hue = 0.0
  var saturation = 0.0
  var luminance = 0.0

  fileprivate var amounts: SIMD3<Float> {
    func unit(_ value: Double) -> Float {
      value.isFinite ? Float(min(100, max(-100, value)) / 100) : 0
    }
    return SIMD3(unit(hue), unit(saturation), unit(luminance))
  }
}

enum PhotoColorMixer {
  private static let dimension = 33
  private static let bands = PhotoColorBand.allCases
  private static let bandCenters = bands.map { Float($0.hueAngle / 360) }

  private struct Sample {
    let rgb: SIMD4<Float>
    let hsl: SIMD3<Float>
    let lowerBand: Int
    let upperBand: Int
    let mix: Float
    let chromaWeight: Float

    init(red: Float, green: Float, blue: Float) {
      rgb = SIMD4(red, green, blue, 1)
      let high = max(red, green, blue)
      let low = min(red, green, blue)
      let chroma = high - low
      let lightness = (high + low) / 2

      // Keep the whole lookup cell around the gray diagonal neutral.
      let neutralMargin = 1 / Float(dimension - 1)
      if chroma <= neutralMargin {
        hsl = SIMD3(0, 0, lightness)
        lowerBand = 0
        upperBand = 0
        mix = 0
        chromaWeight = 0
        return
      }

      let huePosition: Float
      if high == red {
        huePosition = (green - blue) / chroma
      } else if high == green {
        huePosition = (blue - red) / chroma + 2
      } else {
        huePosition = (red - green) / chroma + 4
      }
      let hue = (huePosition < 0 ? huePosition + 6 : huePosition) / 6
      let saturation = chroma / (1 - abs(2 * lightness - 1))
      hsl = SIMD3(hue, saturation, lightness)

      let left = bandCenters.lastIndex(where: { $0 <= hue }) ?? 0
      let right = (left + 1) % bandCenters.count
      let upperHue = right == 0 ? 1 : bandCenters[right]
      lowerBand = left
      upperBand = right
      mix = smooth((hue - bandCenters[left]) / (upperHue - bandCenters[left]))
      chromaWeight = smooth((chroma - neutralMargin) / (0.16 - neutralMargin))
    }

    func adjusted(by amounts: [SIMD3<Float>]) -> SIMD4<Float> {
      let low = amounts[lowerBand]
      let high = amounts[upperBand]
      let change = (low + (high - low) * mix) * chromaWeight
      guard change != .zero else { return rgb }

      let shifted = hsl.x + change.x / 12
      let hue = shifted - floor(shifted)
      let saturation = adjustUnit(hsl.y, by: change.y)
      let lightness = adjustUnit(hsl.z, by: change.z)
      let amplitude = saturation * min(lightness, 1 - lightness)
      func channel(_ offset: Float) -> Float {
        let sector = (offset + hue * 12).truncatingRemainder(dividingBy: 12)
        let shape = max(-1, min(sector - 3, 9 - sector, 1))
        return lightness - amplitude * shape
      }
      return SIMD4(channel(0), channel(8), channel(4), 1)
    }
  }

  // Core Image addresses the cube in red, green, blue order, with red varying fastest.
  private static let samples: [Sample] = {
    let levels = (0..<dimension).map { Float($0) / Float(dimension - 1) }
    var samples: [Sample] = []
    samples.reserveCapacity(dimension * dimension * dimension)
    for blue in levels {
      for green in levels {
        for red in levels {
          samples.append(Sample(red: red, green: green, blue: blue))
        }
      }
    }
    return samples
  }()

  static func apply(to source: CIImage, adjustments: [PhotoColorBand: PhotoColorAdjustment]) -> CIImage {
    let amounts = bands.map { adjustments[$0]?.amounts ?? .zero }
    guard amounts.contains(where: { $0 != .zero }) else { return source }

    var table = Data(count: samples.count * MemoryLayout<SIMD4<Float>>.stride)
    table.withUnsafeMutableBytes { data in
      let cells = data.bindMemory(to: SIMD4<Float>.self)
      for (index, sample) in samples.enumerated() {
        cells[index] = sample.adjusted(by: amounts)
      }
    }
    let filter = CIFilter.colorCubeWithColorSpace()
    filter.inputImage = source
    filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    filter.cubeDimension = Float(dimension)
    filter.cubeData = table
    filter.extrapolate = true
    return filter.outputImage ?? source
  }

  private static func smooth(_ value: Float) -> Float {
    let unit = min(1, max(0, value))
    return unit * unit * (3 - 2 * unit)
  }

  private static func adjustUnit(_ value: Float, by amount: Float) -> Float {
    min(1, max(0, value + amount * (amount > 0 ? 1 - value : value)))
  }
}
