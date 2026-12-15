import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

@MainActor final class MockColorSampler: ColorSampling {
  var calls = 0
  var isActive = false
  var callback: (@MainActor (ColorSampleOutcome) -> Void)?
  func sample(completion: @escaping @MainActor (ColorSampleOutcome) -> Void) {
    calls += 1
    callback = completion
  }
  func cancel() { callback?(.cancelled) }
}
final class ColorSamplingTests: XCTestCase {
  @MainActor func testSamplerAvailabilityAgreesWithHistoryAndOngoingWork() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    XCTAssertNil(session.colorSamplingUnavailableReason)
    session.model.capturing = true
    XCTAssertEqual(session.colorSamplingUnavailableReason, "正在截图")
    session.model.capturing = false
    session.model.sampling = true
    XCTAssertEqual(session.colorSamplingUnavailableReason, "正在取色")
    session.model.sampling = false
    session.model.libraryOperationActive = true
    XCTAssertEqual(session.colorSamplingUnavailableReason, "资料库正在处理素材")
    session.model.libraryOperationActive = false
    session.model.presentingDialog = true
    XCTAssertEqual(session.colorSamplingUnavailableReason, "请先关闭当前对话框")
    session.model.presentingDialog = false
    XCTAssertNil(session.colorSamplingUnavailableReason)
    session.model.colorStore = nil
    XCTAssertEqual(session.colorSamplingUnavailableReason, "无法读取取色历史")
  }

  @MainActor func testReadOnlyHistoryStillAllowsExplicitHexCopy() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let color = try XCTUnwrap(PickedColor(hex: "#10AABB"))
    let file = root.appendingPathComponent("recent-colors.json")
    try RecentColorStore(file: file).record(color)
    let before = try Data(contentsOf: file)
    let sampler = MockColorSampler()
    let model = WorkbenchModel(root: root, storageWritable: false, colorSampler: sampler)
    XCTAssertEqual(model.colorSamplingUnavailableReason, "取色历史不可写")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    model.pickColor()
    XCTAssertEqual(sampler.calls, 0)
    XCTAssertTrue(model.copyColor(color, to: board))
    XCTAssertEqual(board.string(forType: .string), color.hex)
    XCTAssertEqual(try Data(contentsOf: file), before)
  }

  @MainActor func testColorsPersistSeparatelyAndCopyOnlyOnExplicitClick() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let sampler = MockColorSampler()
    let model = WorkbenchModel(root: root, colorSampler: sampler)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.setString("TEST-original-clipboard", forType: .string)
    let color = try XCTUnwrap(PickedColor(hex: "#91A2F3"))
    model.pickColor()
    model.pickColor()
    XCTAssertEqual(sampler.calls, 1)
    sampler.callback?(.selected(color))
    XCTAssertEqual(model.recentColors, [color])
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertEqual(pasteboard.string(forType: .string), "TEST-original-clipboard")
    XCTAssertTrue(model.copyColor(color, to: pasteboard))
    XCTAssertEqual(pasteboard.string(forType: .string), color.hex)
    XCTAssertEqual(model.colorNotice, "已复制 " + color.hex)
    model.colorNotice = "无法保存颜色。"
    XCTAssertTrue(model.copyColor(color, to: pasteboard, showNotice: false))
    XCTAssertEqual(pasteboard.string(forType: .string), color.hex)
    XCTAssertEqual(model.colorNotice, "无法保存颜色。")
    XCTAssertFalse(model.copyColor(try XCTUnwrap(PickedColor(hex: "#000000")), to: pasteboard))
    XCTAssertEqual(WorkbenchModel(root: root).recentColors, [color])
    // Duplicated completion cannot record another color.
    sampler.callback?(.selected(try XCTUnwrap(PickedColor(hex: "#FFFFFF"))))
    XCTAssertEqual(model.recentColors, [color])
  }
  @MainActor func testCancelFailureAndLateSelectionDoNotChangeHistory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let sampler = MockColorSampler()
    let model = WorkbenchModel(root: root, colorSampler: sampler)
    let color = try XCTUnwrap(PickedColor(hex: "#123456"))
    model.pickColor()
    sampler.callback?(.selected(color))
    let file = root.appendingPathComponent("recent-colors.json")
    let saved = try Data(contentsOf: file)
    for result in [ColorSampleOutcome.cancelled, .failed, .unavailable] {
      model.pickColor()
      sampler.callback?(result)
      XCTAssertFalse(model.sampling)
      XCTAssertEqual(model.recentColors, [color])
      XCTAssertEqual(try Data(contentsOf: file), saved)
    }
    model.pickColor()
    let late = sampler.callback
    model.cancelColorSample()
    late?(.selected(try XCTUnwrap(PickedColor(hex: "#FFFFFF"))))
    XCTAssertFalse(model.sampling)
    XCTAssertEqual(model.recentColors, [color])
    XCTAssertEqual(try Data(contentsOf: file), saved)
  }
  @MainActor func testBusyReadOnlyAndLeaseLossNeverWriteOrOverlapCapture() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let sampler = MockColorSampler()
    let capture = MockCapture()
    var writable = true
    let model = WorkbenchModel(
      root: root, captureService: capture, colorSampler: sampler, writeAccess: { writable })
    model.screenshot()
    model.pickColor()
    XCTAssertEqual(sampler.calls, 0)
    capture.finish(.cancelled)
    model.pickColor()
    model.screenshot()
    XCTAssertEqual(capture.calls, 1)
    writable = false
    sampler.callback?(.selected(try XCTUnwrap(PickedColor(hex: "#123456"))))
    XCTAssertTrue(model.recentColors.isEmpty)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("recent-colors.json").path)
    )
    model.pickColor()
    XCTAssertEqual(sampler.calls, 1)
    let readOnly = WorkbenchModel(root: root, storageWritable: false, colorSampler: sampler)
    readOnly.pickColor()
    XCTAssertEqual(sampler.calls, 1)
  }
  @MainActor func testUnfinishedSystemSamplerBlocksScreenshotAfterResultCancellation() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let sampler = MockColorSampler()
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture, colorSampler: sampler)
    sampler.isActive = true
    model.cancelColorSample()
    model.screenshot()
    XCTAssertEqual(capture.calls, 0)
    XCTAssertNotNil(model.captureNotice)
    XCTAssertTrue(model.items.isEmpty)
    sampler.isActive = false
    model.screenshot()
    XCTAssertEqual(capture.calls, 1)
    model.cancelCapture()
  }
  @MainActor func testAppKitColorConversionUsesSRGBAndRejectsPatterns() throws {
    XCTAssertEqual(
      SystemColorSampler.converted(.init(srgbRed: 0.1, green: 0.5, blue: 1, alpha: 1))?.hex,
      "#1A80FF")
    XCTAssertEqual(SystemColorSampler.converted(.init(white: 0.5, alpha: 1))?.hex, "#808080")
    let p3 = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
    let expected = try XCTUnwrap(p3.usingColorSpace(.sRGB))
    XCTAssertEqual(
      SystemColorSampler.converted(p3),
      PickedColor(
        red: Double(expected.redComponent), green: Double(expected.greenComponent),
        blue: Double(expected.blueComponent)))
    XCTAssertNil(
      SystemColorSampler.converted(
        NSColor(patternImage: NSImage(size: NSSize(width: 2, height: 2)))))
  }
}
