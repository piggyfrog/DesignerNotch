import XCTest

@testable import DesignerNotch

final class IslandInteractionStateTests: XCTestCase {
  func testEmptyFoldedHoverRevealsOnlyIconsUntilTheExitDeadline() {
    var state = IslandInteractionState()
    state.pointerEntered()
    XCTAssertEqual(state.mode, .closed)
    XCTAssertTrue(state.toolbarShown)
    state.pointerExited(at: 10)
    XCTAssertEqual(state.exitDeadline, 10.15)
    XCTAssertFalse(state.advance(to: 10.149))
    XCTAssertTrue(state.toolbarShown)
    XCTAssertTrue(state.advance(to: 10.15))
    XCTAssertFalse(state.toolbarShown)
    XCTAssertNil(state.exitDeadline)
    XCTAssertFalse(state.needsIdleTransition)
  }

  func testSavedPinsHoverRevealsBothBarsAndReentryCancelsClose() {
    var state = IslandInteractionState(hasImages: true)
    XCTAssertEqual(state.mode, .closed)
    XCTAssertFalse(state.toolbarShown)
    state.pointerEntered()
    XCTAssertEqual(state.mode, .strip)
    XCTAssertTrue(state.toolbarShown)
    state.pointerExited(at: 10)
    state.pointerExited(at: 10.1)
    XCTAssertEqual(state.exitDeadline, 10.15)
    XCTAssertFalse(state.advance(to: 10.149))
    state.pointerEntered()
    XCTAssertFalse(state.advance(to: 12))
    XCTAssertEqual(state.mode, .strip)
    state.pointerExited(at: 20)
    XCTAssertTrue(state.advance(to: 20.15))
    XCTAssertEqual(state.mode, .closed)
    XCTAssertFalse(state.toolbarShown)
    XCTAssertTrue(state.hasImages)
  }

  func testExitAfterMenuOrPickerUsesANewDelayAndPreservesCompactLyrics() {
    for withLyrics in [false, true] {
      var state = IslandInteractionState(hasImages: true)
      if withLyrics {
        state.openMusic()
        state.toggleMusicSize()
      } else {
        state.pointerEntered()
      }
      state.pointerExited(at: 1)
      XCTAssertNotNil(state.exitDeadline)
      state.cancelExit()
      XCTAssertFalse(state.advance(to: 20))
      XCTAssertEqual(state.mode, withLyrics ? .musicCompact : .strip)
      XCTAssertEqual(state.compactPinsVisible, withLyrics)
      state.pointerExited(at: 20)
      XCTAssertFalse(state.advance(to: 20.149))
      XCTAssertTrue(state.advance(to: 20.15))
      XCTAssertFalse(state.compactPinsVisible)
      XCTAssertEqual(state.mode, withLyrics ? .musicCompact : .closed)
      XCTAssertEqual(state.compactMusicPinned, withLyrics)
    }
  }

  func testDragRevealsEmptyStripAndPinRemainsAfterTimedClose() {
    var state = IslandInteractionState()
    state.dragEntered()
    XCTAssertEqual(state.mode, .strip)
    state.imageAdded(hasImages: true)
    state.pointerExited(at: 0)
    XCTAssertTrue(state.advance(to: 0.15))
    XCTAssertEqual(state.mode, .closed)
    XCTAssertFalse(state.toolbarShown)
    XCTAssertTrue(state.hasImages)
    state.pointerEntered()
    XCTAssertEqual(state.mode, .strip)
  }

  func testExpandedIdleClosesBothWithOrWithoutPins() {
    for images in [false, true] {
      var state = IslandInteractionState(hasImages: images)
      state.openMain()
      state.pointerExited(at: 20)
      XCTAssertFalse(state.advance(to: 20.149))
      XCTAssertTrue(state.advance(to: 20.15))
      XCTAssertEqual(state.mode, .closed)
      XCTAssertFalse(state.toolbarShown)
      XCTAssertFalse(state.needsIdleTransition)
      XCTAssertEqual(state.hasImages, images)
    }
  }

  func testManualDoubleClickCloseWaitsForPointerExitWithoutHidingPins() {
    var state = IslandInteractionState(hasImages: true)
    state.pointerEntered()
    state.cameraDoubleClick()
    XCTAssertTrue(state.waitsForPointerExit)
    XCTAssertTrue(state.needsIdleTransition)
    state.pointerEntered()
    XCTAssertEqual(state.mode, .closed)
    XCTAssertFalse(state.toolbarShown)
    state.cameraDoubleClick()
    XCTAssertEqual(state.mode, .expanded)
    state.cameraDoubleClick()
    state.pointerExited(at: 1)
    XCTAssertFalse(state.waitsForPointerExit)
    state.pointerEntered()
    XCTAssertEqual(state.mode, .strip)
    XCTAssertTrue(state.hasImages)
  }

  func testBlankDoubleClickExpandsOnlyVisibleImageStrip() {
    var state = IslandInteractionState()
    state.stripBlankDoubleClick()
    XCTAssertEqual(state.mode, .closed)
    state.dragEntered()
    state.stripBlankDoubleClick()
    XCTAssertEqual(state.mode, .expanded)
    XCTAssertTrue(state.toolbarShown)
  }

  func testSingleClickTogglesActionsAndCollapseClearsThem() {
    var state = IslandInteractionState(hasImages: true)
    XCTAssertFalse(state.cameraSingleClick())
    state.pointerEntered()
    XCTAssertTrue(state.cameraSingleClick())
    XCTAssertTrue(state.showsStripActions)
    XCTAssertTrue(state.cameraSingleClick())
    XCTAssertFalse(state.showsStripActions)
    state.cameraSingleClick()
    state.imageAdded(hasImages: true)
    XCTAssertTrue(state.showsStripActions)
    state.openMain()
    XCTAssertFalse(state.showsStripActions)
    state.cameraSingleClick()
    state.pointerExited(at: 0)
    XCTAssertTrue(state.advance(to: 0.15))
    XCTAssertFalse(state.showsStripActions)
  }

  func testOutsideClickClosesVisibleStripOrMainImmediately() {
    for openMain in [false, true] {
      var state = IslandInteractionState(hasImages: true)
      state.pointerEntered()
      if openMain { state.openMain() }
      state.cameraSingleClick()
      state.pointerExited(at: 0)
      XCTAssertTrue(state.closeOnOutsideClick())
      XCTAssertEqual(state.mode, .closed)
      XCTAssertFalse(state.toolbarShown)
      XCTAssertFalse(state.showsStripActions)
      XCTAssertNil(state.exitDeadline)
      XCTAssertTrue(state.hasImages)
      XCTAssertFalse(state.closeOnOutsideClick())
    }
  }

  func testCancelledEmptyDropClosesOnIdle() {
    var state = IslandInteractionState()
    state.dragEntered()
    state.pointerExited(at: 0)
    XCTAssertTrue(state.advance(to: 0.15))
    XCTAssertEqual(state.mode, .closed)
    state.pointerEntered()
    XCTAssertEqual(state.mode, .closed)
    XCTAssertTrue(state.toolbarShown)
  }

  func testClipboardOfferMakesAnEmptyStripReachableAndAutoCloses() {
    var state = IslandInteractionState()
    XCTAssertTrue(state.revealClipboardOffer(at: 10))
    XCTAssertEqual(state.mode, .strip)
    XCTAssertTrue(state.toolbarShown)
    state.pointerExited(at: 10.2)
    XCTAssertEqual(state.exitDeadline, 14)
    XCTAssertFalse(state.advance(to: 13.9))
    XCTAssertTrue(state.advance(to: 14))
    XCTAssertEqual(state.mode, .closed)
    XCTAssertFalse(state.hasImages)
  }

  func testClipboardOfferPreservesExpandedModeAndOutsideClickStillCloses() {
    var state = IslandInteractionState(hasImages: true)
    state.openMain()
    XCTAssertFalse(state.revealClipboardOffer(at: 4))
    XCTAssertEqual(state.mode, .expanded)
    XCTAssertTrue(state.closeOnOutsideClick())
    XCTAssertTrue(state.revealClipboardOffer(at: 5))
    state.pointerExited(at: 5.2)
    XCTAssertTrue(state.closeOnOutsideClick())
    XCTAssertNil(state.exitDeadline)
    XCTAssertTrue(state.hasImages)
  }

  func testPointerEntryRestoresNormalIdleAfterClipboardReveal() {
    var state = IslandInteractionState()
    XCTAssertTrue(state.revealClipboardOffer(at: 0))
    state.pointerExited(at: 0.1)
    state.pointerEntered()
    state.pointerExited(at: 0.8)
    XCTAssertFalse(state.advance(to: 0.949))
    XCTAssertTrue(state.advance(to: 0.8 + IslandInteractionState.exitDelay))
  }

  func testSettleAndRestoreRespectDisplayedStrip() {
    var state = IslandInteractionState(hasImages: true)
    state.openMain()
    state.settle()
    XCTAssertEqual(state.mode, .strip)
    XCTAssertTrue(state.toolbarShown)
    state.restore(expanded: false, stripVisible: false)
    XCTAssertEqual(state.mode, .closed)
    XCTAssertFalse(state.toolbarShown)
    state.restore(expanded: false, stripVisible: true)
    XCTAssertEqual(state.mode, .strip)
    XCTAssertTrue(state.toolbarShown)
    state.hasImages = false
    state.pointerExited(at: 5)
    XCTAssertTrue(state.advance(to: 5.15))
    XCTAssertEqual(state.mode, .closed)
  }
}
