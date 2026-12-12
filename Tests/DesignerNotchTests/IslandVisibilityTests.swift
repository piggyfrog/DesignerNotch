import XCTest

@testable import DesignerNotch

final class IslandVisibilityTests: XCTestCase {
  func testRestorePreservesEveryPresentationWithoutMutatingSnapshot() {
    for expanded in [false, true] {
      for pinned in [false, true] {
        for strip in [false, true] {
          let snapshot = IslandPresentationSnapshot(
            expanded: expanded, pinned: pinned,
            pinStripVisible: strip, selectedTab: 2)
          var visibility = IslandVisibilityState()
          XCTAssertNil(visibility.restore())
          XCTAssertTrue(visibility.conceal(snapshot))
          XCTAssertTrue(visibility.isConcealed)
          XCTAssertTrue(visibility.hasTrigger)
          XCTAssertEqual(visibility.restore(), snapshot)
          XCTAssertEqual(visibility.mode, .visible)
          XCTAssertNil(visibility.saved)
        }
      }
    }
  }
  func testCompleteHideRetainsOriginalStateAndMenuRestore() {
    let original = IslandPresentationSnapshot(
      expanded: true, pinned: true, pinStripVisible: true, selectedTab: 1)
    let later = IslandPresentationSnapshot(
      expanded: false, pinned: false, pinStripVisible: false, selectedTab: 0)
    var visibility = IslandVisibilityState()
    XCTAssertTrue(visibility.conceal(original))
    XCTAssertTrue(visibility.conceal(later, completely: true))
    XCTAssertFalse(visibility.hasTrigger)
    XCTAssertEqual(visibility.mode, .hidden)
    XCTAssertEqual(visibility.restore(), original)
    XCTAssertTrue(visibility.hasTrigger)
  }
  func testBusyConcealDoesNotChangeStateOrDiscardSavedState() {
    let snapshot = IslandPresentationSnapshot(
      expanded: false, pinned: false, pinStripVisible: true, selectedTab: 1)
    var visibility = IslandVisibilityState()
    XCTAssertFalse(visibility.conceal(snapshot, blocked: true))
    XCTAssertFalse(visibility.isConcealed)
    XCTAssertNil(visibility.saved)
    visibility.conceal(snapshot)
    XCTAssertFalse(visibility.conceal(snapshot, completely: true, blocked: true))
    XCTAssertEqual(visibility.mode, .folded)
    XCTAssertEqual(visibility.restore(), snapshot)
  }
  func testDoubleClickRequiresTwoLeftClicksWithinDedicatedHandle() {
    let rect = CGRect(x: 0, y: 0, width: 96, height: 12)
    let down = CGPoint(x: 48, y: 6)
    func accepts(
      _ count: Int = 2, _ button: Int = 0, _ modifiers: Bool = false,
      _ start: CGPoint? = CGPoint(x: 48, y: 6), _ end: CGPoint = CGPoint(x: 48, y: 6)
    ) -> Bool {
      NotchToggleClickPolicy.accepts(
        clickCount: count, button: button, hasModifiers: modifiers,
        down: start, up: end, bounds: rect)
    }
    XCTAssertTrue(accepts())
    for count in [0, 1, 3, 4] { XCTAssertFalse(accepts(count)) }
    XCTAssertFalse(accepts(2, 1))
    XCTAssertFalse(accepts(2, 0, true))
    XCTAssertFalse(accepts(2, 0, false, nil))
    XCTAssertFalse(accepts(2, 0, false, down, CGPoint(x: 52, y: 6)))
    XCTAssertFalse(accepts(2, 0, false, CGPoint(x: -1, y: 6)))
    XCTAssertFalse(accepts(2, 0, false, down, CGPoint(x: 48, y: 13)))
  }
  func testHandleLivesInsideHardwareReservationWithExternalScreenFallback() {
    for safe: CGFloat in [0, 32, 38] {
      let layout = NotchLayout(
        screen: CGRect(x: -1512, y: 100, width: 1512, height: 982),
        visible: CGRect(x: -1512, y: 190, width: 1512, height: 859),
        safeTop: safe, hardwareWidth: safe > 0 ? 185 : 0)
      let handle = layout.toggleHandleFrame
      XCTAssertEqual(handle.midX, layout.centerX)
      if layout.hasNotch {
        XCTAssertEqual(handle.minY, layout.contentTop)
        XCTAssertEqual(handle.maxY, layout.screen.maxY)
        XCTAssertEqual(handle.width, 185)
        XCTAssertEqual(handle.height, safe)
        XCTAssertEqual(layout.recoveryBandHeight, 0)
        XCTAssertEqual(handle.minX, layout.toolbarFrame(left: true).maxX)
        XCTAssertEqual(handle.maxX, layout.toolbarFrame(left: false).minX)
        for mode in [NotchPresentation.pinnedStrip, .expanded] {
          XCTAssertEqual(layout.frame(presentation: mode, pinnedCount: 3).maxY, handle.minY)
        }
      } else {
        XCTAssertLessThanOrEqual(handle.maxY, layout.visible.maxY)
        XCTAssertEqual(handle.width, 96)
        XCTAssertEqual(handle.height, 12)
        XCTAssertTrue(layout.frame(presentation: .pinnedStrip, pinnedCount: 3).contains(handle))
      }
    }
  }
  func testNotchedPinStripHasNoExtraRecoveryRowBelowCamera() {
    var layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 90, width: 1512, height: 859),
      safeTop: 32, hardwareWidth: 185)
    XCTAssertEqual(layout.frame(presentation: .pinnedStrip, pinnedCount: 2).height, 72)
    XCTAssertEqual(layout.expandedSize.height, 420)
    layout.expandedPinStrip = true
    XCTAssertEqual(layout.expandedSize.height, 492)
  }
  func testHardwareHotspotDoubleClickStillRejectsDragAndModifiedClicks() {
    let rect = CGRect(x: 0, y: 0, width: 185, height: 32)
    let point = CGPoint(x: 92.5, y: 16)
    XCTAssertTrue(NotchToggleClickPolicy.accepts(clickCount: 2, button: 0,
      hasModifiers: false, down: point, up: point, bounds: rect))
    XCTAssertFalse(NotchToggleClickPolicy.accepts(clickCount: 1, button: 0,
      hasModifiers: false, down: point, up: point, bounds: rect))
    XCTAssertFalse(NotchToggleClickPolicy.accepts(clickCount: 2, button: 0,
      hasModifiers: false, down: point, up: CGPoint(x: 98, y: 16), bounds: rect))
  }
}
