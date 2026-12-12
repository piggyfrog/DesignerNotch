import XCTest

@testable import DesignerNotch

final class NotchToolbarActionTests: XCTestCase {
  func testHoveredPinStripHidesCollapseWhenMusicIsNotPlaying() {
    let presentation = NotchPresentation.pinnedStrip
    for playback: AppleMusicPlayback? in [nil, .stopped, .paused, .playing] {
      let right = NotchToolbarAction.visible(
        left: false, expanded: false, availableWidth: 72, buttonWidth: 32,
        showsCollapse: presentation.showsToolbarCollapse(playback: playback))
      XCTAssertEqual(right, playback == .playing ? [.screenshot, .collapse] : [.screenshot])
    }

    XCTAssertTrue(NotchPresentation.expanded.showsToolbarCollapse(playback: nil))
    XCTAssertTrue(NotchPresentation.musicCard.showsToolbarCollapse(playback: nil))
  }

  func testCollapseStaysBesideScreenshotAcrossExpandedModes() {
    for expanded in [false, true] {
      let right = NotchToolbarAction.visible(left: false, expanded: expanded, availableWidth: 72,
        buttonWidth: 32, showsCollapse: true)
      XCTAssertEqual(right, [.screenshot, .collapse])
    }
    XCTAssertEqual(NotchToolbarAction.visible(left: false, expanded: true, availableWidth: 152,
      buttonWidth: 32, showsCollapse: true), [.screenshot, .collapse, .clipboard, .terminal])
    XCTAssertEqual(NotchToolbarAction.visible(left: true, expanded: false, availableWidth: 72,
      buttonWidth: 32, showsCollapse: true), [.eyedropper])
    XCTAssertEqual(NotchToolbarAction.visible(left: false, expanded: false, availableWidth: 72,
      buttonWidth: 32), [.screenshot])
  }

  func testCollapsedToolbarKeepsOnlyRequestedCaptureTools() {
    for width: CGFloat in [32, 182, 380] {
      XCTAssertEqual(
        NotchToolbarAction.visible(
          left: true, expanded: false, availableWidth: width, buttonWidth: 32), [.eyedropper])
      XCTAssertEqual(
        NotchToolbarAction.visible(
          left: false, expanded: false, availableWidth: width, buttonWidth: 32), [.screenshot])
    }
  }
  func testExpandedNavigationKeepsPrimaryToolsAgainstCameraAndUsesRealTabs() {
    let left = NotchToolbarAction.visible(
      left: true, expanded: true, availableWidth: 181.5, buttonWidth: 32)
    let right = NotchToolbarAction.visible(
      left: false, expanded: true, availableWidth: 181.5, buttonWidth: 32)
    XCTAssertEqual(left, [.library, .eyedropper])
    XCTAssertEqual(right, [.screenshot, .clipboard, .terminal])
    XCTAssertEqual(left.last, .eyedropper)
    XCTAssertEqual(right.first, .screenshot)
    XCTAssertEqual((left + right).compactMap(\.tab), [1, 4, 3])
    XCTAssertEqual(Set((left + right).map(\.title)).count, 5)
  }
  func testConstrainedWingNeverCrowdsCameraWithTooManyButtons() {
    for width: CGFloat in [32, 71, 72, 111, 112] {
      for left in [true, false] {
        let actions = NotchToolbarAction.visible(
          left: left, expanded: true, availableWidth: width, buttonWidth: 32)
        let needed =
          CGFloat(actions.count) * 32 + CGFloat(actions.count - 1) * NotchToolbarAction.spacing
        XCTAssertLessThanOrEqual(needed, width)
        XCTAssertEqual(left ? actions.last : actions.first, left ? .eyedropper : .screenshot)
      }
    }
    XCTAssertEqual(
      NotchToolbarAction.visible(left: true, expanded: true, availableWidth: 72, buttonWidth: 32),
      [.library, .eyedropper])
  }
}
