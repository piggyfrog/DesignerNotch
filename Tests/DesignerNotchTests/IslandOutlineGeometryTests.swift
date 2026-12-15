import XCTest
import IslandCore

@testable import DesignerNotch

final class IslandOutlineGeometryTests: XCTestCase {
  func testPinnedStripMeetsTheMenuBarAndKeepsEvenThumbnailInsets() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let presentation = NotchPresentation.pinnedStrip
    for menuBarHeight: CGFloat in [32, 34] {
      let visible = CGRect(x: 0, y: 24, width: screen.width, height: screen.height - 24 - menuBarHeight)
      var layout = NotchLayout(screen: screen, visible: visible, safeTop: 32, hardwareWidth: 185)
      layout.alignsWithMenuBar = presentation.usesMenuBarSeam

      let state = IslandVisualState(layout: layout, presentation: presentation, pinnedCount: 12,
        toolbarShown: true, actionsShown: false)
      let strip = state.pinStripFrame(in: layout, pinnedCount: 12)
      let inset = (strip.height - PinnedStripMetrics.thumbnail) / 2
      let thumbnailTop = strip.maxY - inset
      let thumbnailBottom = strip.minY + inset
      let path = state.outline.path(relativeTo: .zero)

      XCTAssertEqual(state.outline.header.minY, visible.maxY)
      XCTAssertEqual(strip.maxY, visible.maxY)
      XCTAssertEqual(visible.maxY - thumbnailTop, PinnedStripMetrics.inset)
      XCTAssertEqual(thumbnailBottom - state.outline.body.minY, PinnedStripMetrics.inset)
      for x in [strip.minX + 24, strip.maxX - 24] {
        XCTAssertTrue(path.contains(CGPoint(x: x, y: visible.maxY - 0.25)))
        XCTAssertFalse(path.contains(CGPoint(x: x, y: visible.maxY + 0.25)))
      }
    }
  }

  func testCompactMusicUsesTheMenuBarEdgeWhenItDiffersFromTheNotchInset() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 24, width: screen.width, height: screen.height - 24 - 34)
    var layout = NotchLayout(screen: screen, visible: visible, safeTop: 32, hardwareWidth: 185)
    layout.showsMusicActivity = true
    layout.showsFoldControl = true
    let original = layout
    layout.alignsWithMenuBar = true
    XCTAssertEqual(layout.toolbarContainerFrame.maxY, screen.maxY)
    XCTAssertEqual(layout.toolbarContainerFrame.minY, visible.maxY)
    XCTAssertEqual(layout.toolbarContainerFrame.width, original.toolbarContainerFrame.width)
    XCTAssertEqual(layout.toggleHandleFrame, original.toggleHandleFrame)
    XCTAssertEqual(layout.compactPinStripInset, original.compactPinStripInset)
    XCTAssertEqual(layout.outlinePaintFrame, original.outlinePaintFrame)

    let narrow = IslandVisualState(layout: layout, presentation: .musicCompact, pinnedCount: 9,
      toolbarShown: true, actionsShown: false)
    let wide = IslandVisualState(layout: layout, presentation: .musicCompact, pinnedCount: 9,
      toolbarShown: true, actionsShown: false, compactPinsVisible: true)
    XCTAssertGreaterThan(wide.bodyCanvas.width, narrow.bodyCanvas.width)
    for state in [narrow, narrow.interpolated(to: wide, progress: 0.5), wide] {
      let body = state.bodyCanvas
      XCTAssertEqual(body.maxY, visible.maxY)
      let header = state.outline.header
      let slot = layout.musicActionFrame(in: header, trailingInset: layout.musicActionSpacing)
      let leading = slot.minX - header.minX
      let row = CompactMusicRowMetrics(height: layout.toolbarHeight, columnWidth: slot.width,
        coverLeading: leading)
      let cover = CGRect(x: body.minX + row.coverTarget.midX - row.coverSize / 2,
        y: body.maxY - (layout.toolbarHeight + row.coverSize) / 2, width: row.coverSize, height: row.coverSize)
      XCTAssertEqual(cover.minX - body.minX, 9)
      XCTAssertTrue(row.coverTarget.offsetBy(dx: body.minX, dy: body.maxY - layout.toolbarHeight).contains(cover))
      XCTAssertEqual(body.maxY - cover.maxY, 9)
      XCTAssertEqual(cover.minY - (body.maxY - layout.toolbarHeight), 9)
      if body.minX + 20 < state.outline.header.minX {
        let path = state.outline.path(relativeTo: .zero)
        XCTAssertTrue(path.contains(CGPoint(x: body.minX + 20, y: visible.maxY - 0.25)))
        XCTAssertFalse(path.contains(CGPoint(x: body.minX + 20, y: visible.maxY + 0.25)))
      }
    }
  }

  func testExpandedMusicKeepsItsOriginalCornerSizes() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 24),
      safeTop: 32, hardwareWidth: 185, backingScale: 2)
    let music = IslandVisualState(layout: layout, presentation: .musicCard, pinnedCount: 9,
      toolbarShown: true, actionsShown: false)
    XCTAssertEqual(music.outline.flare, layout.toolbarFlareInset)
    XCTAssertEqual(music.outline.bottomRadius, 24)
    XCTAssertEqual(music.outline.raisedShoulders, 0)
  }

  func testWideLowerPanelHasLevelShouldersBetweenSmallRoundedCorners() {
    let outline = IslandOutlineGeometry(header: CGRect(x: 100, y: 100, width: 200, height: 32),
      body: CGRect(x: 0, y: 0, width: 400, height: 100), flare: 6, bottomRadius: 14)
    let path = outline.path(relativeTo: .zero)
    for x: CGFloat in [20, 50, 80, 320, 350, 380] {
      XCTAssertFalse(path.contains(CGPoint(x: x, y: 95)))
      XCTAssertTrue(path.contains(CGPoint(x: x, y: 93)))
    }
    XCTAssertTrue(path.contains(CGPoint(x: 399, y: 87)))
    XCTAssertTrue(path.contains(CGPoint(x: 1, y: 87)))
    XCTAssertFalse(path.contains(CGPoint(x: 399, y: 94)))
    XCTAssertFalse(path.contains(CGPoint(x: 1, y: 94)))
  }

  func testLyricsUpperOuterCornersMirrorTheBottomCornersWithTheTopEdgeAtTheSeam() {
    let outline = IslandOutlineGeometry(header: CGRect(x: 100, y: 100, width: 200, height: 32),
      body: CGRect(x: 0, y: 0, width: 400, height: 100), flare: 6, bottomRadius: 14,
      raisedShoulders: 1)
    let path = outline.path(relativeTo: .zero)
    for x: CGFloat in [0.25, 399.75] {
      XCTAssertFalse(path.contains(CGPoint(x: x, y: 99.75)))
      XCTAssertTrue(path.contains(CGPoint(x: x, y: 85)))
    }
    for x: CGFloat in [30, 370] {
      XCTAssertTrue(path.contains(CGPoint(x: x, y: 99.75)))
      XCTAssertFalse(path.contains(CGPoint(x: x, y: 100.25)))
    }
    for x: CGFloat in [0.25, 2, 5, 9, 12, 388, 391, 395, 398, 399.75] {
      for distance: CGFloat in [0.25, 2, 5, 9, 12] {
        XCTAssertEqual(path.contains(CGPoint(x: x, y: distance)),
          path.contains(CGPoint(x: x, y: 100 - distance)))
      }
    }
  }
  func testCompactWingsMeetTheCameraBottomWhileEmergingAndRetracting() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let layout = NotchLayout(
      screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 32, hardwareWidth: 185, backingScale: 2)
    let hardware = layout.toggleHandleFrame
    let folded = IslandVisualState(
      layout: layout, presentation: .compact,
      pinnedCount: 0, toolbarShown: false, actionsShown: false)
    let hovered = IslandVisualState(
      layout: layout, presentation: .compact,
      pinnedCount: 0, toolbarShown: true, actionsShown: false)

    for (start, end) in [(folded, hovered), (hovered, folded)] {
      for progress: CGFloat in [0.035, 0.08, 0.5, 0.92, 0.965] {
        let outline = start.interpolated(to: end, progress: progress).outline
        let path = outline.path(relativeTo: .zero)
        XCTAssertEqual(outline.header.minY, hardware.minY)
        XCTAssertEqual(outline.header.maxY, hardware.maxY)
        XCTAssertEqual(path.boundingBoxOfPath.minY, hardware.minY)
        for x in [hardware.minX - 0.25, hardware.maxX + 0.25] {
          XCTAssertTrue(path.contains(CGPoint(x: x, y: hardware.minY + 0.25)))
          XCTAssertFalse(path.contains(CGPoint(x: x, y: hardware.minY - 0.25)))
        }
      }
    }
  }

  func testClosingOutlineMeetsThePermanentBlackEntryWithOrWithoutPins() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 0, width: screen.width, height: screen.height - 34)
    let external = NotchLayout(screen: screen, visible: visible, safeTop: 0, hardwareWidth: 0,
      virtualNotchSize: CGSize(width: 185, height: 32))
    let mirrored = NotchLayout(screen: screen, visible: visible, safeTop: 32, hardwareWidth: 185,
      backingScale: 2)

    for layout in [external, mirrored] {
      let frame = layout.toggleHandleFrame
      let entry = IslandOutlineGeometry.blackEntryPath(in: frame)
      let folded = IslandVisualState(layout: layout, presentation: .compact, pinnedCount: 0,
        toolbarShown: false, actionsShown: false, showsBlackEntry: true)
      XCTAssertEqual(folded.outline.path(relativeTo: .zero), entry)

      for presentation: NotchPresentation in [.compact, .pinnedStrip] {
        var openLayout = layout
        openLayout.alignsWithMenuBar = presentation.usesMenuBarSeam
        let opened = IslandVisualState(layout: openLayout, presentation: presentation, pinnedCount: 12,
          toolbarShown: true, actionsShown: false, showsBlackEntry: true)
        let nearEnd = opened.interpolated(to: folded, progress: 0.999)
        if presentation == .pinnedStrip { XCTAssertGreaterThan(nearEnd.outline.body.height, 0) }

        let path = nearEnd.outline.path(relativeTo: .zero, topBleed: layout.outlineTopBleed)
        for offset: CGFloat in [1, 2, 4, 6] {
          for x in [frame.minX + offset, frame.maxX - offset] {
            let point = CGPoint(x: x, y: frame.minY + offset)
            XCTAssertEqual(path.contains(point), entry.contains(point),
              "The lower corner must match before the animated outline disappears")
          }
        }
      }
    }
  }

  func testAttachedBodyCornersAndShouldersNeverMoveAboveTheToolbarSeam() {
    let header = CGRect(x: -126, y: 950, width: 252, height: 32)
    for width: CGFloat in [185, 252, 432, 732] {
      for depth: CGFloat in [0.8, 2, 7, 15, 30, 72, 492] {
        let shape = IslandOutlineGeometry(
          header: header,
          body: CGRect(x: -width / 2, y: header.minY - depth, width: width, height: depth),
          flare: 6, bottomRadius: 24)
        let path = shape.path(relativeTo: .zero)
        for x in [header.minX + 0.25, header.maxX - 0.25] {
          XCTAssertTrue(path.contains(CGPoint(x: x, y: header.minY + 0.25)))
        }
        for x in [header.minX - 0.25, header.maxX + 0.25] {
          XCTAssertFalse(path.contains(CGPoint(x: x, y: header.minY + 0.25)))
        }
      }
    }
  }

  func testRetinaPaintCanvasAnchorsTopEdgeThroughFractionalAnimationFrames() {
    let screen = CGRect(x: -1512, y: 100, width: 1512, height: 982)
    var layout = NotchLayout(
      screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 32, hardwareWidth: 185, hardwareMidX: -755.75, backingScale: 2)
    let folded = IslandVisualState(
      layout: layout, presentation: .compact,
      pinnedCount: 12, toolbarShown: false, actionsShown: false)
    let canvas = layout.outlinePaintFrame
    layout.toolbarExpanded = true
    layout.expandedPinStrip = true
    layout.toolbarPinnedCount = 12
    let open = IslandVisualState(
      layout: layout, presentation: .expanded,
      pinnedCount: 12, toolbarShown: true, actionsShown: false)

    XCTAssertEqual(layout.outlinePaintFrame, canvas)
    XCTAssertEqual(canvas.maxY, screen.maxY + 0.5)
    XCTAssertEqual(canvas.minX * 2, (canvas.minX * 2).rounded())
    XCTAssertEqual(canvas.minY * 2, (canvas.minY * 2).rounded())
    for sample in 1...19 {
      let frame = folded.interpolated(to: open, progress: CGFloat(sample) / 20)
      let path = frame.outline.path(relativeTo: canvas, topBleed: layout.outlineTopBleed)
      XCTAssertEqual(path.boundingBoxOfPath.maxY + canvas.minY, screen.maxY + 0.5)
      XCTAssertTrue(
        path.contains(
          CGPoint(
            x: frame.outline.header.midX - canvas.minX,
            y: screen.maxY - canvas.minY + 0.25)))
    }
    let external = NotchLayout(
      screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 0, hardwareWidth: 0, backingScale: 1)
    XCTAssertEqual(external.outlinePaintFrame.maxY, external.visible.maxY)
  }

  func testSharedSilhouetteContainsTheSeamForWideAndNarrowBodies() {
    for bodyWidth: CGFloat in [120, 200, 380] {
      let outline = IslandOutlineGeometry(
        header: CGRect(x: -100, y: 200, width: 200, height: 32),
        body: CGRect(x: -bodyWidth / 2, y: 120, width: bodyWidth, height: 80),
        flare: 6, bottomRadius: 14)
      let canvas = outline.bounds
      let path = outline.path(relativeTo: canvas)
      XCTAssertEqual(path.boundingBoxOfPath, CGRect(origin: .zero, size: canvas.size))
      for x: CGFloat in [-50, 0, 50] {
        for y: CGFloat in [199.75, 200, 200.25] {
          XCTAssertTrue(path.contains(CGPoint(x: x - canvas.minX, y: y - canvas.minY)))
        }
      }
      XCTAssertFalse(path.contains(CGPoint(x: 0.5, y: 0.5)))
    }
  }

  func testInterpolatedBodyStaysAttachedToToolbarAndReversesFromCurrentGeometry() {
    let compact = IslandOutlineGeometry(
      header: CGRect(x: -93, y: 200, width: 186, height: 32),
      body: CGRect(x: -93, y: 200, width: 186, height: 0),
      flare: 0, bottomRadius: 8)
    let expanded = IslandOutlineGeometry(
      header: CGRect(x: -220, y: 200, width: 440, height: 32),
      body: CGRect(x: -250, y: 10, width: 500, height: 190),
      flare: 6, bottomRadius: 24)
    XCTAssertEqual(compact.interpolated(to: expanded, progress: -1), compact)
    XCTAssertEqual(compact.interpolated(to: expanded, progress: 2), expanded)
    for progress: CGFloat in [0.001, 0.125, 0.25, 0.5, 0.875, 0.999] {
      let forward = compact.interpolated(to: expanded, progress: progress)
      let backward = expanded.interpolated(to: compact, progress: 1 - progress)
      XCTAssertEqual(forward.header.minY, forward.body.maxY, accuracy: 0.0001)
      XCTAssertEqual(forward.bounds.minX, backward.bounds.minX, accuracy: 0.0001)
      XCTAssertEqual(forward.bounds.maxX, backward.bounds.maxX, accuracy: 0.0001)
      XCTAssertEqual(forward.bounds.height, backward.bounds.height, accuracy: 0.0001)
      let path = forward.path(relativeTo: forward.bounds)
      XCTAssertTrue(
        path.contains(
          CGPoint(
            x: forward.header.midX - forward.bounds.minX,
            y: forward.header.minY - forward.bounds.minY)))
    }
  }

  func testZeroHeightBodyAndNoNotchStayInsideTheirPaintBounds() {
    let headerOnly = IslandOutlineGeometry(
      header: CGRect(x: 153, y: 200, width: 186, height: 32),
      body: CGRect(x: 0, y: 0, width: 999, height: 0),
      flare: 6, bottomRadius: 8)
    let bounds = headerOnly.bounds
    XCTAssertEqual(bounds, CGRect(x: 147, y: 200, width: 198, height: 32))
    let path = headerOnly.path(relativeTo: bounds)
    XCTAssertEqual(path.boundingBoxOfPath, CGRect(origin: .zero, size: bounds.size))
    XCTAssertFalse(path.contains(CGPoint(x: 6.1, y: 0.1)))
    XCTAssertTrue(path.contains(CGPoint(x: 99, y: 1)))

    let collapsed = IslandOutlineGeometry(
      header: CGRect(x: 246, y: 200, width: 0, height: 32),
      body: CGRect(x: 246, y: 200, width: 0, height: 0),
      flare: 0, bottomRadius: 0)
    XCTAssertEqual(collapsed.bounds.width, 0)
    XCTAssertTrue(collapsed.path(relativeTo: collapsed.bounds).isEmpty)
    let opening = collapsed.interpolated(to: headerOnly, progress: 0.01)
    XCTAssertEqual(opening.body.maxY, opening.header.minY)
    XCTAssertFalse(opening.path(relativeTo: opening.bounds).isEmpty)
  }
}
