import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class ReferenceDescriptionBadgeTests: XCTestCase {
  @MainActor func testMissingReferenceFitsThinWindowsWithoutCoveringCloseOrResizeTargets() throws {
    XCTAssertNil(ReferenceMissingImageBadge(in: .zero))
    for width: CGFloat in [32, 42, 54, 92, 104, 180, 600] {
      for height: CGFloat in [32, 40, 54, 104, 180, 500] where max(width, height) >= 104 {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let badge = try XCTUnwrap(ReferenceMissingImageBadge(in: bounds))
        XCTAssertTrue(bounds.insetBy(dx: 8, dy: 8).contains(badge.frame))
        XCTAssertFalse(ReferenceFrameGeometry.badgeRect(in: bounds).insetBy(dx: -4, dy: -4).intersects(badge.frame))
        XCTAssertEqual(badge.frame.midX, bounds.midX, accuracy: 1)
        XCTAssertEqual(badge.frame.midY, bounds.midY, accuracy: 1)
        XCTAssertTrue(badge.hoverHelp.contains("重新载入"))
        if width < 64 { XCTAssertTrue(badge.usesIcon) }
        if width >= 180 { XCTAssertFalse(badge.usesIcon) }
      }
    }
  }

  @MainActor func testOnlyClippedChipInteriorsOfferHelpAndNeverTheResizeBorderOrCloseButton() throws {
    let label = "Editorial Architecture"
    let regular = CGRect(x: 0, y: 0, width: 420, height: 180)
    let full = try XCTUnwrap(ReferenceDescriptionBadge.layout(label, in: regular).first)
    XCTAssertNil(full.helpRect(in: regular))
    XCTAssertNil(full.help(at: CGPoint(x: full.background.midX, y: full.background.midY), in: regular))
    for width: CGFloat in [32, 52, 93, 108] {
      let bounds = CGRect(x: 0, y: 0, width: width, height: 145)
      let chips = ReferenceDescriptionBadge.layout(label + " · 红 · 橙 · 第四项", in: bounds)
      let clipped = try XCTUnwrap(chips.first(where: { $0.text.string == label }))
      let rect = try XCTUnwrap(clipped.helpRect(in: bounds))
      let center = CGPoint(x: rect.midX, y: rect.midY)
      XCTAssertEqual(clipped.help(at: center, in: bounds), label)
      XCTAssertEqual(ReferenceFrameGeometry.hit(center, in: bounds), .move)
      XCTAssertFalse(rect.intersects(ReferenceFrameGeometry.badgeRect(in: bounds)))
      XCTAssertNil(clipped.help(at: clipped.background.origin, in: bounds))
      XCTAssertNil(clipped.help(at: CGPoint(x: 6, y: rect.midY), in: bounds))
      XCTAssertNil(clipped.help(at: CGPoint(x: rect.midX, y: 6), in: bounds))
      XCTAssertFalse(chips.contains { $0.text.string == "第四项" })
    }
  }

  @MainActor func testReferenceCursorMatchesAllEightResizeRegions() {
    let bounds = CGRect(x: 0, y: 0, width: 280, height: 160)
    let points: [CGPoint] = [
      .init(x: 4, y: 156), .init(x: 276, y: 156), .init(x: 4, y: 4), .init(x: 276, y: 4),
      .init(x: 4, y: 80), .init(x: 276, y: 80), .init(x: 140, y: 156), .init(x: 140, y: 4),
    ]
    var edges: [ReferenceResizeEdges] = []
    for point in points {
      guard case .resize(let edge)? = ReferenceFrameGeometry.hit(point, in: bounds) else {
        return XCTFail("Expected a resize region at \(point)")
      }
      edges.append(edge)
    }
    if #available(macOS 15, *) {
      XCTAssertEqual(edges.map { ReferenceResizeCursor.position(for: $0) },
        [.topLeft, .topRight, .bottomLeft, .bottomRight, .left, .right, .top, .bottom])
    }
    let fallback = edges.map { ReferenceResizeCursor.fallback(for: $0) }
    XCTAssertTrue(fallback[0] === fallback[3])
    XCTAssertTrue(fallback[1] === fallback[2])
    XCTAssertFalse(fallback[0] === fallback[1])
    XCTAssertEqual(fallback[0].hotSpot, CGPoint(x: 10, y: 10))
    XCTAssertEqual(fallback[1].hotSpot, fallback[0].hotSpot)
    XCTAssertEqual(fallback[4], .resizeLeftRight)
    XCTAssertEqual(fallback[5], .resizeLeftRight)
    XCTAssertEqual(fallback[6], .resizeUpDown)
    XCTAssertEqual(fallback[7], .resizeUpDown)
  }

  func testHoverFollowsTheRoundedFrameAndTheCloseCircle() {
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
    func hover(_ point: CGPoint?) -> ReferenceOverlayState {
      ReferenceOverlayState(pointer: point, in: bounds, gesture: nil)
    }
    XCTAssertEqual(hover(nil), .hidden)
    XCTAssertEqual(hover(CGPoint(x: 0.5, y: 0.5)), .hidden)
    XCTAssertEqual(hover(CGPoint(x: -1, y: 90)), .hidden)
    XCTAssertEqual(hover(CGPoint(x: 3, y: 90)), .details)
    XCTAssertEqual(hover(CGPoint(x: 159, y: 90)), .details)
    let close = ReferenceFrameGeometry.badgeRect(in: bounds)
    XCTAssertEqual(hover(close.origin), .details)
    let center = hover(CGPoint(x: close.midX, y: close.midY))
    XCTAssertEqual(center, .closeHovered)
    XCTAssertTrue(center.showsDetails)
  }

  func testDraggingAndResizingKeepLabelsAndCloseButtonOutOfTheWay() {
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
    let pointer = CGPoint(x: 140, y: 80)
    let areas = [CGRect(x: -640, y: -360, width: 1280, height: 720)]
    for mode in [ReferenceFrameHit.move, .resize(.left)] {
      var gesture = ReferenceFrameGesture(
        frame: bounds, pointer: pointer, mode: mode, imageSize: bounds.size)
      XCTAssertEqual(ReferenceOverlayState(pointer: pointer, in: bounds, gesture: gesture), .hidden)
      _ = gesture.update(pointer: CGPoint(x: 160, y: 80), areas: areas)
      let state = ReferenceOverlayState(pointer: pointer, in: bounds, gesture: gesture)
      XCTAssertFalse(state.showsDetails)
      XCTAssertEqual(state, mode == .move ? .moving : .hidden)
      XCTAssertEqual(ReferenceOverlayState(pointer: nil, in: bounds, gesture: gesture), state)
    }
  }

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
