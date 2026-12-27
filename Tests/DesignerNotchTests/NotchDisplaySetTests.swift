import AppKit
import XCTest

@testable import DesignerNotch

final class NotchDisplaySetTests: XCTestCase {
  func testExtendedDisplayKeepsHardwareWidthButUsesItsOwnMenuBarHeight() throws {
    let builtIn = display(id: 1, x: 0, safeTop: 38, notchWidth: 196)
    let external = display(id: 2, x: -1600)
    let configuration = NotchDisplaySet(connected: [external, builtIn])

    XCTAssertEqual(configuration.preferredDisplay(retaining: nil)?.id, builtIn.id)
    let selected = try XCTUnwrap(configuration.preferredDisplay(retaining: external.id))
    XCTAssertEqual(selected.id, external.id)
    XCTAssertTrue(selected.showsBlackNotch)
    XCTAssertEqual(configuration.notchSize, CGSize(width: 196, height: 38))
    XCTAssertEqual(selected.layout.toggleHandleFrame.size, CGSize(width: 196, height: 34))
    XCTAssertEqual(selected.layout.toggleHandleFrame.midX, external.layout.screen.midX)
    XCTAssertEqual(selected.layout.toggleHandleFrame.maxY, external.layout.screen.maxY)
    XCTAssertEqual(selected.layout.toggleHandleFrame.minY, external.layout.visible.maxY)

    let disconnected = NotchDisplaySet(connected: [builtIn], rememberedSize: configuration.notchSize)
    XCTAssertEqual(disconnected.preferredDisplay(retaining: external.id)?.id, builtIn.id)
  }

  func testMirroringUsesOneVisibleNotchInTheSharedCoordinateSpace() throws {
    var builtIn = display(id: 1, x: 0, safeTop: 38, notchWidth: 196)
    builtIn.isMirrored = true
    var mirror = display(id: 2, x: 0)
    mirror.mirrorSource = builtIn.id
    mirror.isMirrored = true

    let configuration = NotchDisplaySet(connected: [mirror, builtIn])
    XCTAssertEqual(configuration.displays.map(\.id), [builtIn.id])
    XCTAssertTrue(try XCTUnwrap(configuration.preferredDisplay(retaining: nil)).showsBlackNotch)
  }

  func testNotchlessMacUsesItsMenuBarWithDefaultOrRememberedWidth() throws {
    let external = display(id: 7, x: 0)
    let rememberedSize = CGSize(width: 196, height: 38)
    let remembered = NotchDisplaySet(connected: [external], rememberedSize: rememberedSize)
    let new = NotchDisplaySet(connected: [external])
    XCTAssertEqual(try XCTUnwrap(remembered.displays.first).layout.toggleHandleFrame.size,
      CGSize(width: rememberedSize.width, height: 34))
    let handle = try XCTUnwrap(new.displays.first).layout.toggleHandleFrame
    XCTAssertEqual(handle.size, CGSize(width: NotchDisplaySet.defaultNotchSize.width, height: 34))
    XCTAssertEqual(handle.maxY, external.layout.screen.maxY)
    XCTAssertEqual(handle.minY, external.layout.visible.maxY)
  }

  @MainActor func testExternalEntryRendersOpaqueBlackWhileIdle() throws {
    let bounds = CGRect(x: 0, y: 0, width: 185, height: 32)
    let entry = NotchToggleHandle { false }
    entry.frame = bounds
    entry.showsBlackNotch = true
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 185, pixelsHigh: 32,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.cgContext.clear(bounds)

    entry.draw(bounds)

    let pixel = try XCTUnwrap(bitmap.colorAt(x: 92, y: 16))
    XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.01)
    XCTAssertEqual(pixel.redComponent, 0, accuracy: 0.01)
    XCTAssertEqual(pixel.greenComponent, 0, accuracy: 0.01)
    XCTAssertEqual(pixel.blueComponent, 0, accuracy: 0.01)
    XCTAssertEqual(entry.accessibilityLabel(), "设计岛入口")
  }

  private func display(id: UInt32, x: CGFloat, safeTop: CGFloat = 0, notchWidth: CGFloat = 0) -> NotchDisplay {
    let screen = CGRect(x: x, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: x, y: 20, width: screen.width, height: 928)
    return NotchDisplay(id: id,
      layout: NotchLayout(screen: screen, visible: visible, safeTop: safeTop, hardwareWidth: notchWidth))
  }
}
