import AppKit
import XCTest

@testable import WorkbenchKit

final class WorkbenchAppearanceTests: XCTestCase {
  private func luminance(_ color: NSColor) throws -> Double {
    let rgb = try XCTUnwrap(color.usingColorSpace(.deviceRGB))
    let c = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { value in
      let v = Double(value)
      return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
  }
  @MainActor func testOpaqueBackgroundRemainsDarkInsideLightAppearance() throws {
    let aqua = try XCTUnwrap(NSAppearance(named: .aqua))
    var background: NSColor?
    aqua.performAsCurrentDrawingAppearance { background = WorkbenchAppearance.opaqueBackground }
    XCTAssertEqual(WorkbenchAppearance.dark.name, .darkAqua)
    let color = try XCTUnwrap(background)
    XCTAssertEqual(color.alphaComponent, 1)
    XCTAssertLessThan(try luminance(color), 0.1)
  }
  @MainActor func testSemanticTextIsReadableOnOpaqueDarkFallback() throws {
    let background = try XCTUnwrap(WorkbenchAppearance.opaqueBackground.usingColorSpace(.deviceRGB))
    let bg = try luminance(background)
    var primary: NSColor?
    var secondary: NSColor?
    WorkbenchAppearance.dark.performAsCurrentDrawingAppearance {
      primary = NSColor.labelColor.usingColorSpace(.deviceRGB)
      secondary = NSColor.secondaryLabelColor.usingColorSpace(.deviceRGB)
    }
    // Dynamic label colors may carry alpha; composite against the actual fallback.
    for color in [try XCTUnwrap(primary), try XCTUnwrap(secondary)] {
      let a = color.alphaComponent
      let composite = NSColor(
        deviceRed: color.redComponent * a + background.redComponent * (1 - a),
        green: color.greenComponent * a + background.greenComponent * (1 - a),
        blue: color.blueComponent * a + background.blueComponent * (1 - a), alpha: 1)
      let foreground = try luminance(composite)
      XCTAssertGreaterThanOrEqual((foreground + 0.05) / (bg + 0.05), 4.5)
    }
  }
}
