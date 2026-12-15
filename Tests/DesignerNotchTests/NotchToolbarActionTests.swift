import XCTest

@testable import DesignerNotch

final class NotchToolbarActionTests: XCTestCase {
  func testToolbarSymbolsFitShortDisplaysWithoutChangingTheClickArea() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    for height: CGFloat in [24, 26, 28, 32, 38, 40] {
      let visible = screen.insetBy(dx: 0, dy: height)
      let mac = NotchLayout(screen: screen, visible: visible, safeTop: height, hardwareWidth: 185)
      let external = NotchLayout(screen: screen, visible: visible, safeTop: 0, hardwareWidth: 0,
        virtualNotchSize: CGSize(width: 185, height: height))
      for layout in [mac, external] {
        XCTAssertEqual(layout.toolbarActionWidth, height)
        XCTAssertEqual(layout.primaryActionFrame(left: true).size, CGSize(width: height, height: height))
        for normal: CGFloat in [12, 13, 14, 16] {
          let rendered = layout.toolbarSymbolSize(normal)
          if height >= 28 { XCTAssertEqual(rendered, normal) }
          else { XCTAssertLessThan(rendered, normal) }
          XCTAssertLessThanOrEqual(rendered * 18 / normal, height - 10 + 0.001)
        }
      }
    }
  }

  func testMusicHelpDistinguishesPendingCommandsFromPlaybackAndSharedBlocks() {
    let playing = NotchToolInformation.playback(.playing, busy: false, unavailable: nil)
    XCTAssertEqual(playing.help, "暂停")
    XCTAssertTrue(playing.enabled)
    let paused = NotchToolInformation.playback(.paused, busy: true, unavailable: nil)
    XCTAssertFalse(paused.enabled)
    XCTAssertEqual(paused.label, "播放")
    XCTAssertEqual(paused.help, "播放\n正在更新播放状态")
    let blocked = NotchToolInformation.playback(.playing, busy: true, unavailable: "正在选择歌词文件")
    XCTAssertFalse(blocked.enabled)
    XCTAssertEqual(blocked.help, "暂停\n正在选择歌词文件")
    for state: AppleMusicPlayback? in [nil, .stopped] {
      XCTAssertFalse(NotchToolInformation.playback(state, busy: false, unavailable: nil).enabled)
    }
  }

  func testTerminalOnlyDisablesItsOwnButtonWhileEnding() {
    let terminal = NotchToolbarAction.terminal
    let ending = terminal.information(screenshot: .capture, hasRecentColors: false, unavailable: nil,
      terminalPhase: .ending)
    XCTAssertFalse(ending.enabled)
    XCTAssertEqual(ending.help, "终端\n正在结束会话")
    XCTAssertEqual(terminal.information(screenshot: .capture, hasRecentColors: false, unavailable: nil,
      terminalPhase: .running).help, "聚焦当前终端")
    XCTAssertEqual(terminal.information(screenshot: .capture, hasRecentColors: false, unavailable: nil,
      terminalPhase: .exited(0)).help, "重新打开终端")
    XCTAssertTrue(NotchToolbarAction.library.information(screenshot: .capture, hasRecentColors: false,
      unavailable: nil, terminalPhase: .ending).enabled)
  }

  func testEyedropperKeepsItsAccessibleNameWithoutCoveringRecentColors() {
    let picker = NotchToolbarAction.eyedropper
    let history = picker.information(screenshot: .capture, hasRecentColors: true, unavailable: nil)
    XCTAssertEqual(history.label, "取色")
    XCTAssertNil(history.help)
    XCTAssertEqual(picker.information(screenshot: .capture, hasRecentColors: false, unavailable: nil).help, "取色")
    let busy = picker.information(screenshot: .capture, hasRecentColors: true, unavailable: "正在截图")
    XCTAssertEqual(busy.help, "取色\n正在截图")
  }

  func testScreenshotHelpReflectsRecoveryAndDoesNotRenameOtherTools() {
    let scissors = NotchToolbarAction.screenshot
    XCTAssertEqual(scissors.information(screenshot: .capture, hasRecentColors: true, unavailable: nil).help,
      "区域截图并保存到灵感库")
    let recovery = scissors.information(screenshot: .recovery, hasRecentColors: false, unavailable: nil)
    XCTAssertEqual(recovery.label, "上一张截图待另存")
    XCTAssertEqual(recovery.help, recovery.label)
    XCTAssertEqual(scissors.information(screenshot: .blocked, hasRecentColors: false, unavailable: nil).help,
      "无法读取截图恢复记录")
    XCTAssertEqual(NotchToolbarAction.library.information(
      screenshot: .recovery, hasRecentColors: true, unavailable: nil).help, "灵感库")
  }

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

  func testCollapseStaysOutermostAcrossExpandedModes() {
    for expanded in [false, true] {
      let right = NotchToolbarAction.visible(left: false, expanded: expanded, availableWidth: 72,
        buttonWidth: 32, showsCollapse: true)
      XCTAssertEqual(right, [.screenshot, .collapse])
    }
    XCTAssertEqual(NotchToolbarAction.visible(left: false, expanded: true, availableWidth: 112,
      buttonWidth: 32, showsCollapse: true), [.screenshot, .clipboard, .collapse])
    XCTAssertEqual(NotchToolbarAction.visible(left: false, expanded: true, availableWidth: 152,
      buttonWidth: 32, showsCollapse: true), [.screenshot, .clipboard, .terminal, .collapse])
    XCTAssertEqual(NotchToolbarAction.visible(left: true, expanded: false, availableWidth: 72,
      buttonWidth: 32, showsCollapse: true), [.eyedropper])
    XCTAssertEqual(NotchToolbarAction.visible(left: false, expanded: false, availableWidth: 72,
      buttonWidth: 32), [.screenshot])
  }

  func testCollapseTracksTheOuterEdgeWithoutCrowdingTheScreenshot() {
    let gap = NotchToolbarAction.spacing
    for button: CGFloat in [24, 32, 38, 40] {
      let minimum = 2 * button + gap
      for width in stride(from: minimum, through: 380, by: 0.5) {
        let right = NotchToolbarAction.visible(left: false, expanded: true,
          availableWidth: width, buttonWidth: button, showsCollapse: true)
        XCTAssertEqual(right.first, .screenshot)
        XCTAssertEqual(right.last, .collapse)
        let tools = NotchToolbarAction.toolsWidth(for: right, wingWidth: width, buttonWidth: button)
        XCTAssertGreaterThanOrEqual(tools, CGFloat(right.count - 1) * (button + gap) - gap)
        let inset = width - tools - gap - button
        XCTAssertTrue((0...4).contains(inset))
        if width >= 4 * button + 3 * gap + 4 { XCTAssertEqual(inset, 4) }
      }
      // During retraction the expanded tools may still be fading out.
      let fading: [NotchToolbarAction] = [.screenshot, .clipboard, .terminal, .collapse]
      XCTAssertEqual(NotchToolbarAction.toolsWidth(for: fading, wingWidth: minimum, buttonWidth: button), button)
      XCTAssertEqual(NotchToolbarAction.toolsWidth(for: [.screenshot], wingWidth: button, buttonWidth: button), button)
      XCTAssertEqual(NotchToolbarAction.toolsWidth(for: [.screenshot, .playPause],
        wingWidth: minimum + 4, buttonWidth: button), minimum + 4)
    }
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
