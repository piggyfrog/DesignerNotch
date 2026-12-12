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
}
