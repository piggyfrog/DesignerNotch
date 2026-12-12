import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class ReferenceDescriptionBadgeTests: XCTestCase {
  @MainActor func testStoredTagsHaveIndividualBottomLeftBackgrounds() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID()
    let tags = ["酸性", "平面几何"]
    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    try store.merge([id: tags], eligibleIDs: [id], existingFiles: [id])
    let manifest = root.appendingPathComponent("pinned-image-descriptions.json")
    let savedBytes = try Data(contentsOf: manifest)
    let reopened = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    let display = try XCTUnwrap(reopened.tagsByImage[id]).joined(separator: " · ")
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
    let chips = ReferenceDescriptionBadge.layout(display, in: bounds)

    XCTAssertEqual(chips.map { $0.text.string }, ["酸性", "平面几何"])
    let first = try XCTUnwrap(chips.first)
    let second = try XCTUnwrap(chips.last)
    XCTAssertEqual(first.background.minY, second.background.minY)
    XCTAssertLessThan(first.background.maxX, second.background.minX)
    XCTAssertEqual(reopened.tagsByImage[id], tags)
    XCTAssertEqual(try Data(contentsOf: manifest), savedBytes)
  }

  @MainActor func testNarrowAndShortReferenceWindowsWrapWithoutCoveringClose() {
    let constraints: [(size: CGSize, rowCount: Int?)] = [
      (CGSize(width: 32, height: 130), 3),
      (CGSize(width: 130, height: 32), 1),
      (CGSize(width: 96, height: 49), nil),
    ]
    for (size, rowCount) in constraints {
      let bounds = CGRect(origin: .zero, size: size)
      let close = ReferenceFrameGeometry.badgeRect(in: bounds)
      let chips = ReferenceDescriptionBadge.layout("插画 · 几何 · 扁平", in: bounds)
      XCTAssertEqual(chips.map { $0.text.string }, ["插画", "几何", "扁平"], "\(size)")
      if let rowCount {
        XCTAssertEqual(Set(chips.map { $0.background.minY }).count, rowCount, "\(size)")
      }
      for (index, chip) in chips.enumerated() {
        XCTAssertTrue(bounds.insetBy(dx: 4, dy: 4).contains(chip.background), "\(size)")
        XCTAssertTrue(chip.background.contains(chip.textRect), "\(size)")
        XCTAssertFalse(chip.background.intersects(close), "\(size)")
        for other in chips.dropFirst(index + 1) {
          XCTAssertFalse(chip.background.intersects(other.background), "\(size)")
        }
      }
    }
  }

  @MainActor func testOnlyFirstThreeTagsAreDrawnInStoredOrder() {
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
    let chips = ReferenceDescriptionBadge.layout("柔焦 · 矢量 · 亮黄 · 蜡封", in: bounds)
    XCTAssertEqual(chips.map { $0.text.string }, ["柔焦", "矢量", "亮黄"])
  }

  @MainActor func testChipTitleCanContainSpacesWithoutSplittingIntoSeparateTags() {
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
    let chips = ReferenceDescriptionBadge.layout("Paper Cut · 圆角几何", in: bounds)
    XCTAssertEqual(chips.map { $0.text.string }, ["Paper Cut", "圆角几何"])
    XCTAssertTrue(ReferenceDescriptionBadge.layout("", in: bounds).isEmpty)
  }
}
