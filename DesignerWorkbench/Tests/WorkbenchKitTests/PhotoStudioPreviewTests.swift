import AppKit
import CoreGraphics
import SwiftUI
import XCTest

@testable import WorkbenchKit

final class PhotoStudioPreviewTests: XCTestCase {
  func testCurvePlotMatchesSampledSRGBTonesAndClampsClippedEnds() throws {
    var edits = PhotoStudioEdits()
    let neutral = PhotoStudioCurvePlot.trace(edits.toneCurvePoints)
    XCTAssertTrue(neutral.allSatisfy { $0.x == $0.y })

    // Eight equal intervals of an sRGB ramp through the studio's Core Image tone curve.
    edits.curveShadows = -100
    edits.curveDarks = 100
    edits.curveLights = 100
    edits.curveHighlights = -100
    let trace = PhotoStudioCurvePlot.trace(edits.toneCurvePoints)
    let levels: [CGFloat] = [0, 13, 48, 117, 173, 180, 176, 204, 255]
    for (index, level) in levels.enumerated() {
      let x = CGFloat(index) / 8
      let sample = try XCTUnwrap(trace.first { $0.x == x })
      XCTAssertEqual(sample.y * 255, level, accuracy: 0.51)
    }
    edits.curveDarks = -100
    edits.curveHighlights = 100
    let steep = PhotoStudioCurvePlot.trace(edits.toneCurvePoints)
    XCTAssertTrue(steep.allSatisfy { (0...1).contains($0.y) })
    XCTAssertTrue(steep.contains { $0.x > 0 && $0.y == 0 })
    XCTAssertTrue(steep.contains { $0.x < 1 && $0.y == 1 })
    for control in edits.toneCurvePoints { XCTAssertTrue(steep.contains(control)) }
  }

  func testColorSliderRampsFollowWhiteBalanceAndEachMixerBand() throws {
    let environment = EnvironmentValues()
    func endpoints(_ ramp: PhotoSliderRamp) throws -> (Color.Resolved, Color.Resolved) {
      let colors = ramp.colors
      return (try XCTUnwrap(colors.first).resolve(in: environment),
        try XCTUnwrap(colors.last).resolve(in: environment))
    }
    let (cool, warm) = try endpoints(.temperature)
    XCTAssertGreaterThan(cool.blue, cool.red)
    XCTAssertGreaterThan(warm.red, warm.blue)
    let (green, magenta) = try endpoints(.tint)
    XCTAssertGreaterThan(green.green, max(green.red, green.blue))
    XCTAssertLessThan(magenta.green, min(magenta.red, magenta.blue))
    let (low, high) = try endpoints(.hue)
    XCTAssertEqual(low, high)
    for band in PhotoColorBand.allCases {
      let hues = PhotoSliderRamp.bandHue(band).colors
      XCTAssertEqual(hues.count, 3)
      let center = Color(hue: band.hueAngle / 360, saturation: 0.76, brightness: 0.91)
      XCTAssertEqual(hues[1].resolve(in: environment), center.resolve(in: environment))
      XCTAssertNotEqual(hues.first, hues.last)
      let (neutral, strong) = try endpoints(.bandSaturation(band))
      XCTAssertEqual(neutral.red, neutral.green, accuracy: 0.01)
      XCTAssertEqual(neutral.green, neutral.blue, accuracy: 0.01)
      XCTAssertGreaterThan(max(strong.red, strong.green, strong.blue), 0.8)
      XCTAssertLessThan(min(strong.red, strong.green, strong.blue), 0.1)
      let (dark, light) = try endpoints(.bandLightness(band))
      XCTAssertLessThan(dark.red, light.red)
    }
  }

  @MainActor func testCropGuidesRemainVisibleOverHighlightsAndShadows() throws {
    let size = CGSize(width: 96, height: 72)
    for ground in [Color.white, .black] {
      let overlay = PhotoCropOverlay(crop: .constant(PhotoCrop.full), size: size,
        ratio: nil, onEditingChanged: { _ in })
      let renderer = ImageRenderer(content: overlay.background(ground))
      for scale: CGFloat in [1, 2] {
        renderer.scale = scale
        let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        func value(_ x: Int, _ y: Int) throws -> CGFloat {
          try XCTUnwrap(pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent)
        }
        let x = pixels.pixelsWide / 2
        let y = pixels.pixelsHigh / 2
        let center = try value(x, y)
        for third in 1...2 {
          let vertical = pixels.pixelsWide * third / 3
          let horizontal = pixels.pixelsHigh * third / 3
          let offsets = -2...2
          let dx = try offsets.map { abs(try value(vertical + $0, y) - center) }
          let dy = try offsets.map { abs(try value(x, horizontal + $0) - center) }
          XCTAssertGreaterThan(dx.max() ?? 0, 0.08)
          XCTAssertGreaterThan(dy.max() ?? 0, 0.08)
        }
      }
    }
  }

  func testCropHandlesDoNotOverlapOrBlockTheCenterOfSmallSelections() {
    for width: CGFloat in [0.5, 4, 11, 21, 26, 52, 540] {
      for height: CGFloat in [0.25, 3, 12, 22, 25, 52, 308] {
        let box = CGRect(x: 18, y: 9, width: width, height: height)
        let center = CGPoint(x: box.midX, y: box.midY)
        for corner in PhotoCrop.Corner.allCases {
          let handle = corner.handle(in: box)
          XCTAssertTrue(handle.hit.contains(corner.point(in: box)))
          XCTAssertTrue(handle.hit.contains(handle.mark))
          XCTAssertFalse(handle.hit.contains(center))
          XCTAssertLessThanOrEqual(handle.hit.width, 26)
          XCTAssertLessThanOrEqual(handle.hit.height, 26)
          if width >= 52 && height >= 52 {
            XCTAssertEqual(handle.hit.size, CGSize(width: 26, height: 26))
            XCTAssertEqual(handle.mark.size, CGSize(width: 11, height: 11))
          }
          for other in PhotoCrop.Corner.allCases where corner != other {
            XCTAssertFalse(handle.hit.intersects(other.handle(in: box).hit))
          }
        }
      }
    }
  }

  func testNewEditsShowEffectsAndCroppingOnlyTemporarilyChangesZoom() {
    var display = PhotoStudioDisplay()
    display.zoom = .quadruple
    display.comparison = .original
    display.showChanges()
    XCTAssertEqual(display.comparison, .edited)
    display.comparison = .split
    display.showChanges()
    XCTAssertEqual(display.comparison, .split)
    display.panel = .crop
    XCTAssertEqual(display.comparison, .edited)
    XCTAssertEqual(display.zoom, .fit)
    display.zoom = .double
    XCTAssertEqual(display.zoom.factor, 1)
    display.comparison = .original
    display.showChanges()
    XCTAssertEqual(display.comparison, .edited)
    display.panel = .adjust
    XCTAssertEqual(display.zoom, .quadruple)
  }

  func testReadoutsHaveNeutralZeroAndSwatchHoverOnlyIncludesChanges() {
    let zero = PhotoAdjustmentValue.snapped(-0.01, step: 0.05, range: -3...3)
    XCTAssertEqual(zero.sign, .plus)
    XCTAssertEqual(PhotoAdjustmentValue.label(-0.0, precision: 2, unit: " EV"),
      PhotoAdjustmentValue.label(0.0, precision: 2, unit: " EV"))
    XCTAssertEqual(PhotoAdjustmentValue.snapped(-0.08, step: 0.05, range: -3...3), -0.1)
    XCTAssertEqual(PhotoAdjustmentValue.snapped(100, step: 0.1, range: -15...15), 15)
    XCTAssertEqual(PhotoAdjustmentValue.swatchHelp(.blue, adjustment: nil), "蓝色")
    let edit = PhotoColorAdjustment(hue: -12, luminance: 8)
    let summary = PhotoAdjustmentValue.swatchHelp(.blue, adjustment: edit)
    XCTAssertTrue(summary.contains("蓝色 · 色相"))
    XCTAssertTrue(summary.contains("明亮度 +8"))
    XCTAssertFalse(summary.contains("饱和度"))
  }

  func testHistogramIgnoresTransparentPixelsAndReportsTonalExtremes() throws {
    let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 1, bitsPerComponent: 8,
      bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 2, y: 0, width: 1, height: 1))

    let histogram = try XCTUnwrap(PhotoStudioHistogram.measure(try XCTUnwrap(context.makeImage())))
    XCTAssertEqual(histogram.red.reduce(0, +), 128 * 96)
    XCTAssertEqual(histogram.red[63], 128 * 64)
    XCTAssertEqual(histogram.green[63], 128 * 32)
    XCTAssertEqual(histogram.blackPercent, 1.0 / 3, accuracy: 0.01)
    XCTAssertEqual(histogram.whitePercent, 1.0 / 3, accuracy: 0.01)
    let highlights = try XCTUnwrap(histogram.readout(at: 63))
    XCTAssertEqual(highlights.levels, 252...255)
    XCTAssertEqual(highlights.red, 2.0 / 3, accuracy: 0.001)
    XCTAssertEqual(highlights.green, 1.0 / 3, accuracy: 0.001)
    XCTAssertEqual(highlights.blue, highlights.green)
    XCTAssertEqual(histogram.readout(at: 0)?.levels, 0...3)
    XCTAssertNil(histogram.readout(at: -1))
    XCTAssertNil(histogram.readout(at: 64))
    context.clear(CGRect(x: 0, y: 0, width: 4, height: 1))
    XCTAssertNil(PhotoStudioHistogram.measure(try XCTUnwrap(context.makeImage())))
  }

  @MainActor func testHistogramOverlapIsNeutralAndVisibleAtBothExtremes() throws {
    var channel = [Int](repeating: 0, count: 64)
    channel[0] = 1
    channel[32] = 1
    channel[63] = 1
    let histogram = PhotoStudioHistogram(red: channel, green: channel, blue: channel, sampleCount: 3,
      blackPercent: 1.0 / 3, whitePercent: 1.0 / 3)
    let renderer = ImageRenderer(content: PhotoStudioHistogramView(histogram: histogram)
      .frame(width: 266).environment(\.colorScheme, .dark))
    renderer.scale = 2
    let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    for bin in [0, 32, 63] {
      let peak = PhotoStudioHistogram.position(of: bin, width: 266)
      for offset in [-2, 0, 2] {
        let sample = try XCTUnwrap(image.colorAt(x: Int((peak * 2).rounded()) + offset,
          y: image.pixelsHigh - 40)?.usingColorSpace(.sRGB))
        let components = [sample.redComponent, sample.greenComponent, sample.blueComponent]
        let low = try XCTUnwrap(components.min())
        XCTAssertGreaterThan(low, 0.25)
        XCTAssertLessThan(try XCTUnwrap(components.max()) - low, 0.07)
      }
    }
  }

  func testHistogramHoverUsesTheNearestDrawnBinAndRejectsInvalidGeometry() {
    for width: CGFloat in [0.25, 63, 233.5, 266] {
      XCTAssertGreaterThan(PhotoStudioHistogram.position(of: 0, width: width), 0)
      XCTAssertLessThan(PhotoStudioHistogram.position(of: 63, width: width), width)
      XCTAssertEqual(PhotoStudioHistogram.bin(at: 0, width: width), 0)
      XCTAssertEqual(PhotoStudioHistogram.bin(at: width, width: width), 63)
      for bin in 0..<64 {
        let x = PhotoStudioHistogram.position(of: bin, width: width)
        XCTAssertEqual(PhotoStudioHistogram.bin(at: x, width: width), bin)
        if bin > 0 {
          let previous = PhotoStudioHistogram.position(of: bin - 1, width: width)
          let span = x - previous
          XCTAssertEqual(PhotoStudioHistogram.bin(at: previous + span * 0.49, width: width), bin - 1)
          XCTAssertEqual(PhotoStudioHistogram.bin(at: previous + span * 0.51, width: width), bin)
        }
      }
      XCTAssertNil(PhotoStudioHistogram.bin(at: -0.01, width: width))
      XCTAssertNil(PhotoStudioHistogram.bin(at: width + 0.01, width: width))
    }
    XCTAssertNil(PhotoStudioHistogram.bin(at: .nan, width: 266))
    XCTAssertNil(PhotoStudioHistogram.bin(at: 0, width: 0))
    XCTAssertNil(PhotoStudioHistogram.bin(at: 0, width: .infinity))
  }

  func testEnteringCropRejectsPreviouslyCroppedEffectsUntilTheFullRenderIsReady() {
    var display = PhotoStudioDisplay()
    var edits = PhotoStudioEdits()
    edits.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.75)
    XCTAssertTrue(display.showsEffect(edits))
    display.comparison = .split
    XCTAssertTrue(display.showsEffect(edits))
    display.panel = .crop
    XCTAssertFalse(display.showsEffect(edits))
    XCTAssertTrue(display.showsEffect(edits.withoutCrop))
    display.comparison = .original
    XCTAssertFalse(display.showsEffect(edits.withoutCrop))
  }

  func testRotatingAndMirroringKeepTheSelectedRegionInImageCoordinates() {
    let crop = CGRect(x: 0.125, y: 0.25, width: 0.375, height: 0.5)
    let turned = PhotoCrop.rotated(crop, clockwise: true)
    XCTAssertEqual(turned, CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.375))
    XCTAssertEqual(PhotoCrop.rotated(turned, clockwise: false), crop)
    XCTAssertEqual(PhotoCrop.flipped(crop, horizontal: true),
      CGRect(x: 0.5, y: 0.25, width: 0.375, height: 0.5))
    XCTAssertEqual(PhotoCrop.flipped(crop, horizontal: false), crop)
    XCTAssertEqual(PhotoCropPreset.wide.rotated, .vertical)
  }
}
