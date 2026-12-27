import SwiftUI
import XCTest

@testable import WorkbenchKit

final class LibraryFittingTextTests: XCTestCase {
  @MainActor func testButtonRoundingPreservesRowsAndSplitControls() {
    for emphasis in [LibraryButtonStyle.Emphasis.primary, .control, .tinted, .tag] {
      let button = LibraryButtonStyle(emphasis: emphasis, height: 32)
      XCTAssertEqual(button.radius, 16)
      XCTAssertEqual(button.hitRadius, LibraryStyle.corner)
    }
    for emphasis in [LibraryButtonStyle.Emphasis.quiet, .selected] {
      XCTAssertEqual(LibraryButtonStyle(emphasis: emphasis, height: 58).radius, LibraryStyle.corner)
    }
    for emphasis in [LibraryButtonStyle.Emphasis.primary, .segment] {
      let split = LibraryButtonStyle(emphasis: emphasis, cornerRadius: 0)
      XCTAssertEqual(split.radius, 0)
      XCTAssertEqual(split.hitRadius, 0)
    }
  }

  @MainActor func testButtonStatesKeepTheSameFootprint() throws {
    func size(_ emphasis: LibraryButtonStyle.Emphasis, enabled: Bool, height: CGFloat) throws -> CGSize {
      let button = Button("重新生成图片信息") {}
        .buttonStyle(LibraryButtonStyle(emphasis: emphasis, height: height))
        .disabled(!enabled)
        .fixedSize()
      let image = try XCTUnwrap(ImageRenderer(content: button).cgImage)
      return CGSize(width: image.width, height: image.height)
    }
    for height: CGFloat in [22, 24, 28, 30, 32] {
      let reference = try size(.quiet, enabled: true, height: height)
      XCTAssertEqual(reference.height, height)
      for emphasis in [LibraryButtonStyle.Emphasis.primary, .control, .tinted, .selected, .segment, .tag] {
        XCTAssertEqual(try size(emphasis, enabled: true, height: height), reference)
        XCTAssertEqual(try size(emphasis, enabled: false, height: height), reference)
      }
    }
  }

  @MainActor func testSourceTooltipKeepsShortAddressesAndBoundsLongQueriesAndPaths() throws {
    let base = "https://example.org/photos/42"
    let short = try XCTUnwrap(URL(string: base + "?size=large"))
    XCTAssertEqual(LibrarySourceLink.hoverAddress(short), short.absoluteString)
    let tail = String(repeating: "a", count: 300)
    let query = try XCTUnwrap(URL(string: base + "?token=" + tail))
    XCTAssertEqual(LibrarySourceLink.hoverAddress(query), base + "…")
    let path = try XCTUnwrap(URL(string: base + "/" + tail))
    let display = LibrarySourceLink.hoverAddress(path)
    XCTAssertEqual(display.count, 112)
    XCTAssertTrue(display.hasPrefix(base))
    XCTAssertTrue(display.hasSuffix("…"))
  }

  @MainActor func testSourceHoverReadsChineseFileNamesAndOmitsShortShareParameters() throws {
    let base = "https://example.org/设计参考/冷色 静物.png"
    let encoded = try XCTUnwrap(URL(string: base)).absoluteString
    let normal = try XCTUnwrap(URL(string: encoded + "?width=640"))
    XCTAssertEqual(LibrarySourceLink.hoverAddress(normal), base + "?width=640")
    for suffix in ["?token=short", "?size=300&sig=abc", "?t%6fken=short", "#access_token=abc"] {
      let source = try XCTUnwrap(URL(string: encoded + suffix))
      XCTAssertEqual(LibrarySourceLink.hoverAddress(source), base + "…")
      XCTAssertEqual(source.absoluteString, encoded + suffix)
    }
    let escaped = try XCTUnwrap(URL(string: "https://example.org/A%2FB/a%0Ab/%23note"))
    XCTAssertEqual(LibrarySourceLink.hoverAddress(escaped), escaped.absoluteString)
    let clipped = try XCTUnwrap(URL(string: "https://example.org/" + String(repeating: "x", count: 90) + "%2Fmore"))
    XCTAssertFalse(LibrarySourceLink.hoverAddress(clipped).contains("%"))
  }

  func testInspectorTagsWrapBeforeTruncatingAndKeepTheirOrder() {
    let sizes = [42, 60, 60, 132, 86, 60, 294].map { CGSize(width: $0, height: 24) }
    let wide = LibraryTagFlow.arrange(sizes, width: 224)
    XCTAssertEqual(wide.frames.map(\.minY), [0, 0, 0, 30, 30, 60, 90])
    XCTAssertEqual(wide.frames.map(\.width), [42, 60, 60, 132, 86, 60, 224])
    XCTAssertEqual(wide.size, CGSize(width: 224, height: 114))
    for width: CGFloat in [1, 90, 207, 224, 512] {
      let layout = LibraryTagFlow.arrange(sizes, width: width)
      for (index, frame) in layout.frames.enumerated() {
        XCTAssertLessThanOrEqual(frame.maxX, width)
        XCTAssertEqual(frame.width, min(sizes[index].width, width))
        for other in layout.frames.dropFirst(index + 1) { XCTAssertFalse(frame.intersects(other)) }
      }
    }
    XCTAssertEqual(LibraryTagFlow.arrange([], width: 200).size, .zero)
    XCTAssertEqual(LibraryTagFlow.arrange(sizes, width: nil).size.height, 24)
  }

  @MainActor private func render(_ view: some View, width: CGFloat) throws -> CGImage {
    let renderer = ImageRenderer(content: view
      .font(.system(size: 13))
      .foregroundStyle(.white)
      .frame(width: width, alignment: .leading)
      .background(Color.black))
    renderer.scale = 2
    return try XCTUnwrap(renderer.cgImage)
  }

  @MainActor func testHelpDoesNotChangeVisibleTextOrRowHeight() throws {
    for (title, width, lines) in [
      ("图标", 82, 1),
      ("2026 秋季灵感 · 工业设计与材料参考 – 第十二期", 82, 1),
      ("第一行\n第二行", 146, 1),
      ("蓝色玻璃和金属材质", 146, 2),
      ("第一行\n第二行\n第三行", 146, 2),
      (String(repeating: "自然光下的室内静物与植物。", count: 8), 160, 2),
      (String(repeating: "品牌视觉与包装设计 ", count: 16), 260, 4),
    ] {
      let mode: Text.TruncationMode = lines == 1 ? .middle : .tail
      let actual = try render(WorkbenchFittingText(title, lines: lines, truncation: mode), width: CGFloat(width))
      let original = try render(
        Text(verbatim: title).lineLimit(lines).truncationMode(mode), width: CGFloat(width))
      XCTAssertEqual(actual.height, original.height, title)
      let pixels = try XCTUnwrap(actual.dataProvider?.data) as Data
      XCTAssertEqual(pixels, try XCTUnwrap(original.dataProvider?.data) as Data, title)
    }
  }
}
