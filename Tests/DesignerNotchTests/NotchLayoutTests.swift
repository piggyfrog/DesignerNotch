import XCTest

@testable import DesignerNotch

final class NotchLayoutTests: XCTestCase {
  func testPinStripToolbarShrinksWithTheCollapseButton() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    var layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 32, hardwareWidth: 185)
    layout.showsMusicActivity = true
    layout.showsFoldControl = true
    let playing = layout.toolbarContainerFrame
    let screenshot = layout.primaryActionFrame(left: false)
    let pinStrip = layout.frame(presentation: .pinnedStrip, pinnedCount: 4)

    layout.showsFoldControl = false
    layout.showsPausedMusicWithPins = true
    XCTAssertEqual(layout.toolbarContainerFrame.minX, playing.minX)
    XCTAssertEqual(layout.toolbarContainerFrame.maxX, playing.maxX - layout.musicActionSpacing)
    XCTAssertTrue(layout.canFitMusicBesideEyedropper)
    XCTAssertEqual(layout.primaryActionFrame(left: false), screenshot)

    layout.showsMusicActivity = false
    layout.showsPausedMusicWithPins = false
    let stopped = layout.toolbarContainerFrame
    XCTAssertEqual(stopped.width, 252)
    XCTAssertEqual(stopped.midX, layout.centerX)
    XCTAssertEqual(layout.primaryActionFrame(left: false), screenshot)
    XCTAssertLessThan(layout.frame(presentation: .pinnedStrip, pinnedCount: 4).width, pinStrip.width)
    XCTAssertEqual(layout.frame(presentation: .pinnedStrip, pinnedCount: 12).width, 732)
  }

  func testStripToolWindowsStayOutsideTheStripAndFitNarrowScreens() {
    for width: CGFloat in [480, 1512] {
      let screen = CGRect(x: -width, y: 0, width: width, height: 800)
      let layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
        safeTop: 32, hardwareWidth: 185)
      let body = layout.frame(presentation: .pinnedStrip, pinnedCount: 12)
      let tools = layout.stripActionFrames(pinnedCount: 12)
      XCTAssertTrue(layout.visible.contains(tools.left))
      XCTAssertTrue(layout.visible.contains(tools.right))
      XCTAssertFalse(tools.left.intersects(body))
      XCTAssertFalse(tools.right.intersects(body))
      XCTAssertLessThan(tools.left.maxX, tools.right.minX)
      if width > 1000 {
        XCTAssertEqual(tools.left.midY, body.midY)
        XCTAssertEqual(tools.right.midY, body.midY)
      } else {
        XCTAssertLessThan(tools.left.maxY, body.minY)
        XCTAssertLessThan(tools.right.maxY, body.minY)
      }
    }
  }
  func testLowerPanelUsesToolbarAsMinimumAndMayGrowWithoutWideningHeader() {
    for width: CGFloat in [500, 1512] {
      for safe: CGFloat in [0, 32, 38] {
        for extra in [false, true] {
          var layout = NotchLayout(
            screen: CGRect(x: -1512, y: 100, width: width, height: 982),
            visible: CGRect(x: -1512, y: 190, width: width, height: 859),
            safeTop: safe, hardwareWidth: safe > 0 ? 185 : 0)
          layout.showsPaste = extra
          layout.showsRecentColor = extra
          let upper = layout.toolbarContainerFrame
          for terminal in [false, true] {
            layout.terminalExpanded = terminal
            for mode in [NotchPresentation.pinnedStrip, .expanded] {
              for count in [1, 6, 8, 24] {
                let lower = layout.frame(presentation: mode, pinnedCount: count)
                XCTAssertEqual(layout.toolbarContainerFrame, upper)
                XCTAssertGreaterThanOrEqual(lower.width, upper.width)
                XCTAssertEqual(upper.minY, lower.maxY)
                XCTAssertLessThanOrEqual(lower.minX, upper.minX)
                XCTAssertGreaterThanOrEqual(lower.maxX, upper.maxX)
                XCTAssertLessThanOrEqual(lower.width, width - 24)
                XCTAssertGreaterThanOrEqual(lower.minX, layout.screen.minX + 12)
                XCTAssertLessThanOrEqual(lower.maxX, layout.screen.maxX - 12)
                let radius = layout.lowerTopCornerRadius(presentation: mode, pinnedCount: count)
                XCTAssertLessThanOrEqual(radius, max(0, upper.minX - lower.minX))
                XCTAssertLessThanOrEqual(radius, max(0, lower.maxX - upper.maxX))
              }
            }
          }
        }
      }
    }
  }
  func testMinimumPanelAlignsWithTwoButtonHeaderAndLargerPanelsKeepTheirSpace() {
    var layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 90, width: 1512, height: 859),
      safeTop: 32, hardwareWidth: 185)
    layout.showsRecentColor = true
    let header = layout.toolbarContainerFrame
    let small = layout.frame(presentation: .pinnedStrip, pinnedCount: 2)
    XCTAssertEqual(header.width, 252)
    XCTAssertEqual(small.width, 252)
    XCTAssertEqual(small.midX, header.midX)
    XCTAssertEqual(layout.lowerTopCornerRadius(presentation: .pinnedStrip, pinnedCount: 2), 0)
    XCTAssertEqual(layout.frame(presentation: .expanded).width, 548)
    XCTAssertEqual(layout.frame(presentation: .expanded).midX, header.midX)
    XCTAssertEqual(layout.lowerTopCornerRadius(presentation: .expanded), 14)
    layout.terminalExpanded = true
    XCTAssertEqual(layout.frame(presentation: .expanded).width, 760)
    XCTAssertEqual(layout.toolbarContainerFrame, header)
  }
  func testContinuousToolbarFillsHardwareGapWithoutMovingControlsOrCoveringMoreMenuArea() {
    for origin: CGFloat in [-1512, 0] {
      for safe: CGFloat in [0, 28, 32, 38] {
        for extra in [false, true] {
          var layout = NotchLayout(
            screen: CGRect(x: origin, y: 100, width: 1512, height: 982),
            visible: CGRect(x: origin, y: 190, width: 1512, height: 859),
            safeTop: safe, hardwareWidth: safe > 0 ? 185 : 0,
            hardwareMidX: origin + 755.5)
          layout.showsPaste = extra
          layout.showsRecentColor = extra
          let left = layout.toolbarFrame(left: true)
          let right = layout.toolbarFrame(left: false)
          let joined = layout.toolbarContainerFrame
          let hardware = layout.hasNotch ? layout.hardwareWidth : 0
          XCTAssertEqual(joined.minX, left.minX)
          XCTAssertEqual(joined.maxX, right.maxX)
          XCTAssertEqual(joined.height, layout.toolbarHeight)
          XCTAssertEqual(joined.maxY, left.maxY)
          XCTAssertEqual(joined.width, left.width + hardware + right.width)
          XCTAssertEqual(right.minX - left.maxX, hardware)
          XCTAssertTrue(joined.contains(left))
          XCTAssertTrue(joined.contains(right))
          XCTAssertTrue(layout.toolbarContainsControl(at: CGPoint(x: left.midX, y: left.midY)))
          XCTAssertTrue(layout.toolbarContainsControl(at: CGPoint(x: right.midX, y: right.midY)))
          XCTAssertGreaterThanOrEqual(joined.minX, layout.screen.minX + 12)
          XCTAssertLessThanOrEqual(joined.maxX, layout.screen.maxX - 12)
          if layout.hasNotch {
            XCTAssertEqual(joined.maxY, layout.screen.maxY)
            XCTAssertFalse(
              layout.toolbarContainsControl(at: CGPoint(x: layout.centerX, y: joined.midY)))
          } else {
            XCTAssertEqual(joined.maxY, layout.visible.maxY)
          }
        }
      }
    }
  }
  func testExpandedPinsKeepToolbarStableAndPreserveWorkbenchRoom() {
    for height: CGFloat in [600, 982] {
      var layout = NotchLayout(
        screen: CGRect(x: 0, y: 0, width: 1512, height: height),
        visible: CGRect(x: 0, y: 24, width: 1512, height: height - 56),
        safeTop: 32, hardwareWidth: 185)
      let without = layout.frame(presentation: .expanded)
      let wing = layout.toolbarFrame(left: true)
      layout.expandedPinStrip = true
      let withPins = layout.frame(presentation: .expanded)
      XCTAssertEqual(withPins.maxY, without.maxY)
      XCTAssertEqual(withPins.width, without.width)
      XCTAssertEqual(layout.toolbarFrame(left: true), wing)
      XCTAssertGreaterThanOrEqual(withPins.minY, layout.visible.minY + 16)
      XCTAssertGreaterThan(withPins.height, without.height)
      if height == 982 { XCTAssertEqual(withPins.height, without.height + 72) }
    }
  }
  func testClipboardAndColorMetadataDoNotAddToolbarTargetsAndSmallScreensFit() {
    for width: CGFloat in [500, 1512] {
      var layout = NotchLayout(
        screen: CGRect(x: -1512, y: 0, width: width, height: 982),
        visible: CGRect(x: -1512, y: 90, width: width, height: 859), safeTop: 32, hardwareWidth: 185
      )
      let before = layout.toolbarFrame(left: false)
      layout.showsPaste = true
      layout.showsRecentColor = true
      let after = layout.toolbarFrame(left: false)
      XCTAssertEqual(after.minX, before.minX)
      XCTAssertEqual(after.height, 32)
      XCTAssertEqual(after, before)
      XCTAssertEqual(layout.primaryActionFrame(left: false).width, layout.toolbarHeight)
      XCTAssertLessThanOrEqual(after.maxX, layout.screen.maxX - 12)
      XCTAssertLessThanOrEqual(
        layout.frame(presentation: .pinnedStrip, pinnedCount: 24).width, width - 24)
    }
  }
  func testEmbeddedTerminalExpandsDownwardWithoutMovingToolbarAndFitsSmallScreens() {
    for width: CGFloat in [500, 1512] {
      var layout = NotchLayout(
        screen: CGRect(x: -1512, y: 0, width: width, height: 982),
        visible: CGRect(x: -1512, y: 90, width: width, height: 859), safeTop: 32, hardwareWidth: 185
      )
      let normal = layout.frame(presentation: .expanded)
      let wing = layout.toolbarFrame(left: true)
      layout.terminalExpanded = true
      let terminal = layout.frame(presentation: .expanded)
      XCTAssertLessThanOrEqual(terminal.width, width - 24)
      XCTAssertGreaterThanOrEqual(terminal.width, normal.width)
      XCTAssertGreaterThan(terminal.height, normal.height)
      XCTAssertEqual(terminal.maxY, normal.maxY)
      XCTAssertEqual(layout.toolbarFrame(left: true), wing)
      XCTAssertGreaterThanOrEqual(terminal.minY, layout.visible.minY)
    }
  }
  func testColorHistoryOnlySoftensTheClippedPartOfARow() {
    for offset: CGFloat in [-8, 0, 32, 96, 224, 240] {
      XCTAssertEqual(ColorHistoryRange(count: 12, offset: offset, height: 160)?.fadeHeight, 0)
    }
    for offset: CGFloat in [1, 2.5, 5, 6, 9, 16] {
      for top in [32 - offset, 32 + offset] {
        let fade = ColorHistoryRange(count: 12, offset: top, height: 160)?.fadeHeight
        XCTAssertEqual(fade, min(offset, 6))
      }
    }
    XCTAssertEqual(ColorHistoryRange(count: 12, offset: 0, height: 140)?.fadeHeight, 6)
    XCTAssertEqual(ColorHistoryRange.rowHeight - 12, ColorHistoryRange.swatchSize)
  }

  func testColorHistoryShowsOnlyScrollableRangesAndClampsElasticScrolling() {
    XCTAssertEqual(ColorHistoryRange.height(count: 1), 60)
    XCTAssertEqual(ColorHistoryRange.height(count: .max), 188)
    XCTAssertNil(ColorHistoryRange(count: 5, offset: 0, height: 160))
    XCTAssertNil(ColorHistoryRange(count: 12, offset: .nan, height: 160))
    XCTAssertNil(ColorHistoryRange(count: 12, offset: 0, height: 0))
    XCTAssertEqual(ColorHistoryRange(count: 12, offset: -10, height: 160)?.text, "1–5 / 12")
    XCTAssertEqual(ColorHistoryRange(count: 12, offset: 47, height: 160)?.text, "2–7 / 12")
    XCTAssertEqual(ColorHistoryRange(count: 12, offset: 96, height: 160)?.text, "4–8 / 12")
    XCTAssertEqual(ColorHistoryRange(count: 12, offset: 224, height: 160)?.text, "8–12 / 12")
    XCTAssertEqual(ColorHistoryRange(count: 12, offset: 255, height: 160)?.text, "8–12 / 12")
    XCTAssertEqual(ColorHistoryRange(count: 3, offset: 32, height: 32)?.text, "2 / 3")
  }
  func testRecentColorHistoryUsesPickerSideWithoutAddingAnIcon() {
    for origin: CGFloat in [-1512, 0] {
      var layout = NotchLayout(
        screen: CGRect(x: origin, y: 0, width: 1512, height: 982),
        visible: CGRect(x: origin, y: 90, width: 1512, height: 859), safeTop: 32, hardwareWidth: 185
      )
      let before = layout.toolbarFrame(left: false)
      let left = layout.primaryActionFrame(left: true)
      layout.showsRecentColor = true
      XCTAssertEqual(layout.toolbarFrame(left: false), before)
      XCTAssertEqual(layout.toolbarFrame(left: false).minX, before.minX)
      XCTAssertEqual(layout.primaryActionFrame(left: true), left)
      for count in [1, 12, Int.max] {
        let history = layout.colorHistoryFrame(count: count)
        XCTAssertTrue(layout.visible.contains(history))
        XCTAssertLessThanOrEqual(history.maxY, layout.toolbarFrame(left: false).minY)
        XCTAssertLessThanOrEqual(history.height, 208)
        XCTAssertEqual(history.midX, left.midX)
      }
    }
  }
  func testOnlyTheGapDirectlyBelowThePickerDefersHistoryRetraction() {
    for origin: CGFloat in [0, -1512] {
      let screen = CGRect(x: origin, y: 100, width: 1512, height: 982)
      for safeTop: CGFloat in [0, 32] {
        let layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
          safeTop: safeTop, hardwareWidth: safeTop > 0 ? 185 : 0)
        let picker = layout.primaryActionFrame(left: true)
        let history = layout.colorHistoryFrame(count: 8)
        let gapY = (picker.minY + history.maxY) / 2
        XCTAssertTrue(layout.crossesColorHistoryGap(CGPoint(x: picker.midX, y: gapY), history: history))
        for point in [CGPoint(x: picker.maxX + 1, y: gapY), CGPoint(x: picker.minX - 1, y: gapY),
          CGPoint(x: picker.midX, y: picker.midY), CGPoint(x: history.midX, y: history.midY),
          CGPoint(x: history.midX, y: history.minY - 1)] {
          XCTAssertFalse(layout.crossesColorHistoryGap(point, history: history))
        }
      }
    }
  }
  func testMovingToAnotherToolDismissesHistoryWithoutInterruptingThePathToItsSwatches() {
    for origin: CGFloat in [0, -1512] {
      let screen = CGRect(x: origin, y: 100, width: 1512, height: 982)
      for safeTop: CGFloat in [0, 32] {
        var layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
          safeTop: safeTop, hardwareWidth: safeTop > 0 ? 185 : 0)
        layout.showsMusicActivity = true
        layout.showsFoldControl = true
        for expanded in [false, true] {
          layout.toolbarExpanded = expanded
          let picker = layout.primaryActionFrame(left: true)
          let screenshot = layout.primaryActionFrame(left: false)
          let history = layout.colorHistoryFrame(count: 8)
          let music = layout.musicActionFrame(in: layout.toolbarContainerFrame, trailingInset: layout.musicActionSpacing)
          for tool in [screenshot, music] {
            XCTAssertTrue(layout.shouldDismissColorHistoryForTool(at: CGPoint(x: tool.midX, y: tool.midY)))
          }
          for point in [CGPoint(x: picker.midX, y: picker.midY),
            CGPoint(x: picker.midX, y: (picker.minY + history.maxY) / 2),
            CGPoint(x: history.midX, y: history.midY), CGPoint(x: screen.minX, y: screen.minY)] {
            XCTAssertFalse(layout.shouldDismissColorHistoryForTool(at: point))
          }
        }
      }
    }
  }

  func testHardwareAreaIsReservedAndFrameCentered() {
    let layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 24, width: 1512, height: 920), safeTop: 38, hardwareWidth: 196)
    XCTAssertTrue(layout.hasNotch)
    XCTAssertEqual(layout.compactSize.width, 292)
    XCTAssertGreaterThanOrEqual(layout.topInset, 38)
    for expanded in [false, true] {
      let frame = layout.frame(expanded: expanded)
      XCTAssertEqual(frame.midX, 756)
      XCTAssertEqual(frame.maxY, expanded ? 944 : 982)
      XCTAssertGreaterThan(frame.minY, 24)
    }
  }
  func testRecoveryWithoutAnEntryUsesVisibleAreaAndNegativeOrigin() {
    let layout = NotchLayout(
      screen: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
      visible: CGRect(x: -1920, y: 32, width: 1920, height: 1024), safeTop: 0, hardwareWidth: 0)
    XCTAssertFalse(layout.hasNotch)
    XCTAssertEqual(layout.topInset, 0)
    XCTAssertEqual(layout.frame(expanded: true).midX, -960)
    XCTAssertEqual(layout.frame(expanded: true).maxY, 1024)
  }
  func testVirtualNotchMatchesHardwareWidthAndFitsInsideTheExternalMenuBar() {
    let hardwareDisplay = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 25, width: 1512, height: 919),
      safeTop: 38, hardwareWidth: 188)
    let external = NotchLayout(
      screen: CGRect(x: -1920, y: 180, width: 1920, height: 1080),
      visible: CGRect(x: -1920, y: 230, width: 1920, height: 1006), safeTop: 0, hardwareWidth: 0,
      backingScale: 2, virtualNotchSize: hardwareDisplay.toggleHandleFrame.size)
    let handle = external.toggleHandleFrame
    let toolbar = external.toolbarContainerFrame
    XCTAssertFalse(external.hasNotch)
    XCTAssertTrue(external.hasNotchRegion)
    XCTAssertEqual(handle, CGRect(x: -1054, y: 1236, width: 188, height: 24))
    XCTAssertEqual(external.notchWidth, hardwareDisplay.hardwareWidth)
    XCTAssertEqual(external.notchHeight, 24)
    XCTAssertEqual(external.topInset, 0)
    XCTAssertEqual(external.recoveryBandHeight, 0)
    XCTAssertEqual(toolbar.maxY, external.screen.maxY)
    XCTAssertEqual(toolbar.minY, external.visible.maxY)
    XCTAssertEqual(toolbar.minY, handle.minY)
    XCTAssertEqual(external.outlinePaintFrame.maxY, external.screen.maxY)
    XCTAssertFalse(external.toolbarContainsControl(at: CGPoint(x: handle.midX, y: handle.midY)))
    XCTAssertEqual(external.primaryActionFrame(left: true).maxX, handle.minX)
    XCTAssertEqual(external.primaryActionFrame(left: false).minX, handle.maxX)

    let closed = IslandVisualState(
      layout: external, presentation: .compact, pinnedCount: 12, toolbarShown: false, actionsShown: false)
    let open = IslandVisualState(
      layout: external, presentation: .pinnedStrip, pinnedCount: 12, toolbarShown: true, actionsShown: false)
    XCTAssertEqual(closed.outline.header, handle)
    XCTAssertEqual(open.outline.cameraFrame, handle)
    XCTAssertEqual(open.pinStripFrame(in: external, pinnedCount: 12).maxY, handle.minY)
    let path = open.outline.path(relativeTo: .zero)
    XCTAssertFalse(path.contains(CGPoint(x: handle.midX, y: handle.maxY + 0.25)))
    XCTAssertTrue(path.contains(CGPoint(x: open.bodyCanvas.minX + 20, y: handle.minY - 0.25)))
  }

  func testEachScreenUsesItsOwnMenuBarAcrossResolutionsAndOrigins() {
    let desktop = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    for (origin, bar, scale) in [
      (CGPoint(x: 0, y: 0), 22.0, 1.0), (CGPoint(x: -1920, y: 180), 24.0, 1.0),
      (CGPoint(x: 1512, y: -340), 25.0, 2.0), (CGPoint(x: -320, y: 982), 28.0, 2.0),
      (CGPoint(x: 0, y: -1080), 34.0, 2.0), (CGPoint(x: 0, y: 0), 37.5, 2.0)
    ] {
      let screen = desktop.offsetBy(dx: origin.x, dy: origin.y)
      // A Dock along the side must not change the top edge or the horizontal center.
      let visible = CGRect(x: screen.minX + 80, y: screen.minY, width: screen.width - 80,
        height: screen.height - bar)
      let menu = CGRect(x: screen.minX, y: visible.maxY, width: screen.width, height: bar)
      var layout = NotchLayout(screen: screen, visible: visible, safeTop: 0, hardwareWidth: 0,
        backingScale: scale, virtualNotchSize: CGSize(width: 196, height: 38))
      let entry = layout.toggleHandleFrame
      XCTAssertEqual(entry.midX, screen.midX)
      XCTAssertEqual(entry.maxY, screen.maxY)
      XCTAssertEqual(entry.minY, visible.maxY)
      XCTAssertEqual(entry.width, 196)
      XCTAssertFalse(layout.musicToolsHoverRegion.contains(CGPoint(x: entry.midX, y: visible.maxY - 1)))
      for mode: NotchPresentation in [.compact, .pinnedStrip, .musicCompact, .musicCard, .expanded] {
        layout.alignsWithMenuBar = mode.usesMenuBarSeam
        layout.toolbarExpanded = mode == .expanded
        layout.showsMusicActivity = mode.isMusic
        XCTAssertEqual(layout.toggleHandleFrame, entry)
        XCTAssertTrue(menu.contains(layout.toolbarContainerFrame))
        XCTAssertEqual(layout.toolbarContainerFrame.minY, visible.maxY)
        for left in [true, false] {
          let action = layout.primaryActionFrame(left: left)
          XCTAssertTrue(menu.contains(action))
          XCTAssertEqual(action.size, CGSize(width: bar, height: bar))
          XCTAssertFalse(action.intersects(entry))
        }
        if mode != .compact {
          XCTAssertEqual(layout.frame(presentation: mode, pinnedCount: 5).maxY, visible.maxY)
        }
      }
    }
  }

  func testHiddenMenuBarKeepsAUsableEntryAtTheScreenEdge() {
    let screen = CGRect(x: -1780, y: -1080, width: 1920, height: 1080)
    for inset: CGFloat in [0, 0.5, 1] {
      let visible = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: screen.height - inset)
      let size = CGSize(width: 185, height: 32)
      let layout = NotchLayout(screen: screen, visible: visible, safeTop: 0, hardwareWidth: 0,
        virtualNotchSize: size)
      XCTAssertEqual(layout.toggleHandleFrame.maxY, screen.maxY)
      XCTAssertEqual(layout.toggleHandleFrame.size, size)
      XCTAssertEqual(layout.toolbarContainerFrame.maxY, screen.maxY)
      XCTAssertEqual(layout.frame(presentation: .pinnedStrip).maxY, screen.maxY - size.height)
    }
  }

  func testVirtualNotchLeavesRoomForWingsOnNarrowDisplays() {
    for width: CGFloat in [12, 140] {
      let screen = CGRect(x: -260, y: -380, width: width, height: 260)
      let visible = CGRect(x: screen.minX, y: screen.minY, width: width, height: 236)
      var layout = NotchLayout(screen: screen, visible: visible, safeTop: 0, hardwareWidth: 0,
        virtualNotchSize: CGSize(width: 188, height: 38))
      let handle = layout.toggleHandleFrame
      XCTAssertTrue(screen.contains(handle))
      XCTAssertEqual(handle.minY, visible.maxY)
      XCTAssertEqual(handle.midX, screen.midX)
      XCTAssertLessThan(handle.width, screen.width)
      for left in [true, false] {
        let wing = layout.primaryActionFrame(left: left)
        XCTAssertGreaterThan(wing.width, 0)
        XCTAssertTrue(screen.contains(wing))
        XCTAssertEqual(wing.minY, visible.maxY)
        XCTAssertEqual(left ? wing.maxX : wing.minX, left ? handle.minX : handle.maxX)
      }

      layout.virtualNotchSize = CGSize(width: CGFloat.infinity, height: 32)
      XCTAssertFalse(layout.hasNotchRegion)
      XCTAssertEqual(layout.toggleHandleFrame.height, NotchLayout.recoveryBand)
    }
  }

  func testSmallScreenFitsWithinAvailableWidth() {
    let layout = NotchLayout(
      screen: CGRect(x: 100, y: 200, width: 500, height: 500),
      visible: CGRect(x: 100, y: 220, width: 500, height: 450), safeTop: 0, hardwareWidth: 0)
    XCTAssertLessThanOrEqual(layout.frame(expanded: true).width, 476)
    XCTAssertLessThanOrEqual(layout.frame(expanded: true).height, 434)
  }
  func testPinnedStripSitsBelowHardwareBandAndCapsWidthForManyImages() {
    let layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 90, width: 1512, height: 859), safeTop: 32, hardwareWidth: 185)
    for count in [1, 4, 24, Int.max] {
      let strip = layout.frame(presentation: .pinnedStrip, pinnedCount: count)
      XCTAssertEqual(strip.maxY, 950)
      XCTAssertEqual(strip.midX, 756)
      XCTAssertEqual(strip.height, 72 + layout.recoveryBandHeight)
      XCTAssertGreaterThanOrEqual(strip.width, layout.toolbarContainerFrame.width)
      XCTAssertLessThanOrEqual(strip.width, 732)
    }
    let external = NotchLayout(
      screen: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
      visible: CGRect(x: -1920, y: 32, width: 1920, height: 1024), safeTop: 0, hardwareWidth: 0)
    XCTAssertEqual(external.frame(presentation: .pinnedStrip, pinnedCount: 2).maxY, 1024)
    XCTAssertEqual(
      external.frame(presentation: .pinnedStrip, pinnedCount: 2).height,
      72 + external.recoveryBandHeight)
  }

  func testImageCountGrowsLowerStripToTwelveWithoutMovingToolbar() {
    var layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 90, width: 1512, height: 859), safeTop: 32, hardwareWidth: 185)
    let header = layout.toolbarContainerFrame
    for (count, width): (Int, CGFloat) in [(4, 252), (5, 312), (12, 732), (13, 732)] {
      let strip = layout.frame(presentation: .pinnedStrip, pinnedCount: count)
      XCTAssertEqual(strip.width, width)
      XCTAssertEqual(strip.midX, header.midX)
      XCTAssertEqual(strip.maxY, header.minY)
      XCTAssertEqual(layout.toolbarContainerFrame, header)
    }
    XCTAssertEqual(
      layout.frame(presentation: .expanded, pinnedCount: 12).width, 548,
      "A hidden image strip must not widen the workbench")
    layout.expandedPinStrip = true
    XCTAssertEqual(layout.frame(presentation: .expanded, pinnedCount: 4).width, 548)
    XCTAssertEqual(layout.frame(presentation: .expanded, pinnedCount: 12).width, 732)
    XCTAssertEqual(layout.frame(presentation: .expanded, pinnedCount: 13).width, 732)
  }

  func testTwelveImageStripFitsNarrowViewportAndExpandedWorkbench() {
    var layout = NotchLayout(
      screen: CGRect(x: -500, y: 100, width: 500, height: 800),
      visible: CGRect(x: -500, y: 124, width: 500, height: 744), safeTop: 32, hardwareWidth: 185)
    layout.expandedPinStrip = true
    for mode in [NotchPresentation.pinnedStrip, .expanded] {
      for count in [12, 13] {
        let frame = layout.frame(presentation: mode, pinnedCount: count)
        XCTAssertEqual(frame.width, 476)
        XCTAssertEqual(frame.midX, layout.toolbarContainerFrame.midX)
        XCTAssertGreaterThanOrEqual(frame.minX, layout.screen.minX + 12)
        XCTAssertLessThanOrEqual(frame.maxX, layout.screen.maxX - 12)
      }
    }
  }

  func testFunctionWingsMatchHardwareHeightAndNeverCoverHardwareGap() {
    for height: CGFloat in [28, 32, 38] {
      let layout = NotchLayout(
        screen: CGRect(x: -1512, y: 100, width: 1512, height: 982),
        visible: CGRect(x: -1512, y: 190, width: 1512, height: 859),
        safeTop: height, hardwareWidth: 185)
      let left = layout.toolbarFrame(left: true)
      let right = layout.toolbarFrame(left: false)
      XCTAssertEqual(left.height, height)
      XCTAssertEqual(layout.primaryActionFrame(left: true).width, height)
      XCTAssertEqual(left.maxX, layout.centerX - 92.5)
      XCTAssertEqual(right.minX, layout.centerX + 92.5)
      XCTAssertEqual(left.maxY, layout.screen.maxY)
      XCTAssertEqual(right.maxY, layout.screen.maxY)
      for state in [NotchPresentation.pinnedStrip, .expanded] {
        XCTAssertEqual(layout.frame(presentation: state, pinnedCount: 1).maxY, left.minY)
        XCTAssertFalse(layout.frame(presentation: state).intersects(left))
      }
    }
  }
  func testNoNotchToolbarIsBelowMenuAndBodyBelowToolbar() {
    let layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1920, height: 1080),
      visible: CGRect(x: 0, y: 32, width: 1920, height: 1024), safeTop: 0, hardwareWidth: 0)
    let left = layout.toolbarFrame(left: true)
    let right = layout.toolbarFrame(left: false)
    XCTAssertEqual(left.maxY, layout.visible.maxY)
    XCTAssertEqual(left.maxX, right.minX)
    XCTAssertEqual(left.height, 32)
    XCTAssertEqual(layout.frame(presentation: .expanded).maxY, left.minY)
  }
  func testAuxiliaryGapCenterAndConstrainedWingsStayOnScreen() {
    let layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 500, height: 700),
      visible: CGRect(x: 0, y: 24, width: 500, height: 644), safeTop: 32,
      hardwareWidth: 150, hardwareMidX: 160)
    XCTAssertEqual(layout.centerX, 160)
    XCTAssertGreaterThanOrEqual(layout.toolbarFrame(left: true).minX, 12)
    XCTAssertLessThanOrEqual(layout.toolbarFrame(left: false).maxX, 488)
    XCTAssertGreaterThanOrEqual(layout.frame(presentation: .expanded).minX, 12)
    XCTAssertLessThanOrEqual(layout.frame(presentation: .expanded).maxX, 488)
  }

  func testDefaultFourSlotHeaderAddsOnlyOuterMarginToOriginalPrimaryTargets() {
    let layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 90, width: 1512, height: 859), safeTop: 32, hardwareWidth: 185)
    let header = layout.toolbarContainerFrame
    let lower = layout.frame(presentation: .pinnedStrip, pinnedCount: 4)
    XCTAssertEqual(header.minX, lower.minX)
    XCTAssertEqual(header.maxX, lower.maxX)
    let left = layout.primaryActionFrame(left: true)
    let right = layout.primaryActionFrame(left: false)
    XCTAssertEqual(left.width, 32)
    XCTAssertEqual(right.width, 32)
    XCTAssertEqual(left.maxX, layout.centerX - 92.5)
    XCTAssertEqual(right.minX, layout.centerX + 92.5)
    XCTAssertEqual(left.minX - header.minX, 1.5)
    XCTAssertEqual(header.maxX - right.maxX, 1.5)
  }

  func testExpandedHeaderMatchesBodyAndKeepsActionsOutsideHardwareAcrossScreens() {
    for origin: CGFloat in [-1512, 0] {
      for width: CGFloat in [320, 500, 1512] {
        for safe: CGFloat in [0, 32, 38] {
          var layout = NotchLayout(
            screen: CGRect(x: origin, y: 100, width: width, height: 982),
            visible: CGRect(x: origin, y: 190, width: width, height: 859),
            safeTop: safe, hardwareWidth: safe > 0 ? 185 : 0,
            hardwareMidX: origin + (width == 500 ? 160 : width / 2))
          let compact = layout.toolbarContainerFrame
          let primaryBefore = layout.primaryActionFrame(left: true)
          layout.toolbarExpanded = true
          layout.expandedPinStrip = true
          for terminal in [false, true] {
            layout.terminalExpanded = terminal
            for count in [0, 4, 12, 24] {
              layout.toolbarPinnedCount = count
              let header = layout.toolbarContainerFrame
              let body = layout.frame(presentation: .expanded, pinnedCount: count)
              XCTAssertEqual(header.minX, body.minX)
              XCTAssertEqual(header.maxX, body.maxX)
              XCTAssertEqual(header.minY, body.maxY)
              XCTAssertGreaterThanOrEqual(header.minX, layout.screen.minX + 12)
              XCTAssertLessThanOrEqual(header.maxX, layout.screen.maxX - 12)
              for left in [false, true] {
                XCTAssertTrue(
                  layout.toolbarFrame(left: left).contains(layout.primaryActionFrame(left: left)))
              }
              if layout.hasNotch {
                XCTAssertEqual(layout.primaryActionFrame(left: true), primaryBefore)
                let gap = layout.toggleHandleFrame
                XCTAssertEqual(layout.toolbarFrame(left: true).maxX, gap.minX)
                XCTAssertEqual(layout.toolbarFrame(left: false).minX, gap.maxX)
                XCTAssertFalse(layout.toolbarContainsControl(at: CGPoint(x: gap.midX, y: gap.midY)))
              }
            }
          }
          layout.toolbarExpanded = false
          XCTAssertEqual(layout.toolbarContainerFrame, compact)
        }
      }
    }
  }

  func testExpandedColorHistoryRemainsAnchoredToEyedropperBesideCamera() {
    var layout = NotchLayout(
      screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 90, width: 1512, height: 859), safeTop: 32, hardwareWidth: 185)
    let before = layout.colorHistoryFrame(count: 5)
    layout.toolbarExpanded = true
    layout.terminalExpanded = true
    XCTAssertEqual(layout.colorHistoryFrame(count: 5), before)
    XCTAssertEqual(before.midX, layout.primaryActionFrame(left: true).midX)
    XCTAssertNotEqual(before.midX, layout.toolbarFrame(left: true).midX)
  }

}
