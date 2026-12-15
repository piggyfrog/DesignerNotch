import XCTest

@testable import DesignerNotch

final class IslandVisualStateTests: XCTestCase {
  func testMusicMaterialKeepsTheJoinBlackAndFallsBackToOpaque() {
    let music = IslandMusicMaterial(musicOpacity: 1, reduceTransparency: false)
    XCTAssertTrue(music.showsBackdrop)
    XCTAssertEqual(Array(music.blackOpacities.prefix(2)), [1, 1])
    XCTAssertEqual(music.blackOpacities, music.blackOpacities.sorted(by: >))
    XCTAssertEqual(music.blackOpacities.last ?? 0, 0.52, accuracy: 0.001)
    XCTAssertEqual(music.blackOpacities.count, IslandMusicMaterial.gradientLocations.count)

    let transitioning = IslandMusicMaterial(musicOpacity: 0.5, reduceTransparency: false)
    XCTAssertEqual(transitioning.blackOpacities.last ?? 0, 0.76, accuracy: 0.001)

    let fallback = IslandMusicMaterial(musicOpacity: 1, reduceTransparency: true)
    let otherPanel = IslandMusicMaterial(musicOpacity: 0, reduceTransparency: false)
    for opaque in [fallback, otherPanel] {
      XCTAssertFalse(opaque.showsBackdrop)
      XCTAssertTrue(opaque.blackOpacities.allSatisfy { $0 == 1 })
    }
  }

  func testCollapseAndReopenRetainTheSameIntermediateOutlineAndContent() {
    let screen = CGRect(x: -1512, y: 0, width: 1512, height: 982)
    var layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 32, hardwareWidth: 185)
    let folded = IslandVisualState(layout: layout, presentation: .compact,
      pinnedCount: 9, toolbarShown: false, actionsShown: false)
    let strip = IslandVisualState(layout: layout, presentation: .pinnedStrip,
      pinnedCount: 9, toolbarShown: true, actionsShown: true)
    layout.expandedPinStrip = true
    layout.toolbarExpanded = true
    layout.toolbarPinnedCount = 9
    let open = IslandVisualState(layout: layout, presentation: .expanded,
      pinnedCount: 9, toolbarShown: true, actionsShown: false)
    let lap = IslandVisualState.easedProgress(0.10, duration: open.duration(to: folded))
    let closing = open.interpolated(to: folded, progress: lap)
    XCTAssertEqual(closing.outline.header.maxY, screen.maxY)
    XCTAssertEqual(closing.outline.header.minY, closing.outline.body.maxY)
    XCTAssertGreaterThan(closing.outline.body.height, 0)
    XCTAssertGreaterThan(closing.stripOpacity, 0)
    XCTAssertLessThan(closing.mainOpacity, 1)
    XCTAssertEqual(closing.interpolated(to: open, progress: 0), closing)
    XCTAssertEqual(closing.interpolated(to: open, progress: 1), open)
    let growing = strip.interpolated(to: open, progress: 0.45)
    XCTAssertEqual(growing.stripOpacity, 1, "The pinned row remains mounted while the workbench opens")
    XCTAssertEqual(growing.actionsOpacity, 0.55, accuracy: 0.001)
    let progress = (0...20).map { IslandVisualState.easedProgress(Double($0) / 20, duration: 1) }
    XCTAssertEqual(progress.first, 0)
    XCTAssertEqual(progress.last, 1)
    XCTAssertEqual(progress, progress.sorted())
    XCTAssertLessThan(progress[4], 0.06, "The first fifth remains a gradual ease-in")
    XCTAssertEqual(progress[10], 0.5, accuracy: 0.001)
    XCTAssertGreaterThan(progress[16], 0.94, "The final fifth is reserved for settling")
  }

  func testCompactLyricsHitAreaFollowsThePaintedBodyAsPinsRetract() {
    let screen = CGRect(x: -1512, y: 0, width: 1512, height: 982)
    let layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 32, hardwareWidth: 185, showsMusicActivity: true, alignsWithMenuBar: true)
    let lyrics = IslandVisualState(layout: layout, presentation: .musicCompact,
      pinnedCount: 9, toolbarShown: true, actionsShown: false)
    let lyricsWithPins = IslandVisualState(layout: layout, presentation: .musicCompact,
      pinnedCount: 9, toolbarShown: true, actionsShown: false, compactPinsVisible: true)

    XCTAssertEqual(lyrics.bodyCanvas.height, layout.toolbarHeight)
    XCTAssertGreaterThan(lyricsWithPins.bodyCanvas.height, lyrics.bodyCanvas.height)
    for progress: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
      let state = lyricsWithPins.interpolated(to: lyrics, progress: progress)
      let body = state.bodyCanvas
      XCTAssertTrue(state.bodyContains(CGPoint(x: body.midX, y: body.minY + 0.5)))
      XCTAssertFalse(state.bodyContains(CGPoint(x: body.midX, y: body.minY - 0.5)))
      XCTAssertFalse(state.bodyContains(CGPoint(x: body.minX + 1, y: body.minY + 1)))
      XCTAssertFalse(state.bodyContains(CGPoint(x: body.maxX - 1, y: body.minY + 1)))
    }
    let hiddenStrip = CGPoint(x: lyrics.bodyCanvas.midX, y: lyrics.bodyCanvas.minY - 10)
    XCTAssertTrue(lyricsWithPins.bodyContains(hiddenStrip))
    XCTAssertFalse(lyrics.bodyContains(hiddenStrip))
  }

  func testStripActionsAndRecentColorsExcludeTransparentCornersOnEitherScreen() {
    for width: CGFloat in [480, 1512] {
      let screen = CGRect(x: -width, y: -105, width: width, height: 900)
      let layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
        safeTop: 32, hardwareWidth: 185)
      let actions = layout.stripActionFrames(pinnedCount: 12, belowLyrics: true)
      let panels: [(IslandAccessoryShape, CGRect)] = [
        (.stripActions, actions.left.offsetBy(dx: 2.5, dy: 0)),
        (.stripActions, actions.right.offsetBy(dx: -2.5, dy: 0)),
        (.colorHistory, layout.colorHistoryFrame(count: 1)),
        (.colorHistory, layout.colorHistoryFrame(count: 5)),
      ]
      for (shape, frame) in panels {
        for x in [frame.minX + 1, frame.maxX - 1] {
          XCTAssertTrue(shape.contains(CGPoint(x: x, y: frame.midY), in: frame))
          for y in [frame.minY + 1, frame.maxY - 1] {
            XCTAssertFalse(shape.contains(CGPoint(x: x, y: y), in: frame))
            XCTAssertTrue(shape.contains(CGPoint(x: frame.midX, y: y), in: frame))
          }
        }
        XCTAssertFalse(shape.contains(CGPoint(x: frame.midX, y: frame.minY - 1), in: frame))
      }
    }
  }

  func testBodyCornersFollowTheOutlineWhileSwitchingBetweenStripAndWorkbench() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    var layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 32, hardwareWidth: 185)
    let strip = IslandVisualState(layout: layout, presentation: .pinnedStrip,
      pinnedCount: 12, toolbarShown: true, actionsShown: true)
    layout.expandedPinStrip = true
    layout.toolbarExpanded = true
    let workbench = IslandVisualState(layout: layout, presentation: .expanded,
      pinnedCount: 12, toolbarShown: true, actionsShown: false)
    for progress: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
      let state = strip.interpolated(to: workbench, progress: progress)
      let body = state.bodyCanvas
      for x in [body.minX + 1, body.maxX - 1] {
        XCTAssertFalse(state.bodyContains(CGPoint(x: x, y: body.minY + 1)))
        XCTAssertTrue(state.bodyContains(CGPoint(x: x, y: body.midY)))
      }
      XCTAssertTrue(state.bodyContains(CGPoint(x: body.midX, y: body.minY + 1)))
    }
  }

  func testHoverRetractionMatchesTheCorrespondingOpenDuration() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 32),
      safeTop: 32, hardwareWidth: 185)
    let strip = IslandVisualState(layout: layout, presentation: .pinnedStrip,
      pinnedCount: 9, toolbarShown: true, actionsShown: false)
    let folded = IslandVisualState(layout: layout, presentation: .compact,
      pinnedCount: 9, toolbarShown: false, actionsShown: false)
    let toolbar = IslandVisualState(layout: layout, presentation: .compact,
      pinnedCount: 0, toolbarShown: true, actionsShown: false)
    let workbench = IslandVisualState(layout: layout, presentation: .expanded,
      pinnedCount: 9, toolbarShown: true, actionsShown: false)
    let lyrics = IslandVisualState(layout: layout, presentation: .musicCompact,
      pinnedCount: 9, toolbarShown: false, actionsShown: false)
    let lyricsWithPins = IslandVisualState(layout: layout, presentation: .musicCompact,
      pinnedCount: 9, toolbarShown: true, actionsShown: false, compactPinsVisible: true)

    for (closed, opened, openingDuration) in [
      (folded, toolbar, 0.22), (folded, strip, 0.31),
      (lyrics, lyricsWithPins, 0.28), (folded, workbench, 0.38),
    ] {
      XCTAssertEqual(closed.duration(to: opened), openingDuration, accuracy: 0.001)
      XCTAssertEqual(opened.duration(to: closed, hoverRetraction: true), openingDuration, accuracy: 0.001)
    }

    let duration = strip.duration(to: folded, hoverRetraction: true)
    let progress = IslandVisualState.easedProgress(duration / 2, duration: duration)
    let midway = strip.interpolated(to: folded, progress: progress)
    XCTAssertEqual(midway.pinStripOpacity, 0.5, accuracy: 0.001)
    XCTAssertGreaterThan(midway.bodyCanvas.height, folded.bodyCanvas.height)
    XCTAssertLessThan(midway.bodyCanvas.height, strip.bodyCanvas.height)
  }
}
