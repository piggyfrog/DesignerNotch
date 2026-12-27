import AppKit
import IslandCore
import SwiftUI
import WorkbenchKit
import XCTest
@testable import DesignerNotch

@MainActor final class GuideTests: XCTestCase {
  @MainActor private final class HelpTarget: NSObject, NSMenuItemValidation {
    var allowed = true
    var requests = 0
    @objc func replay() { requests += 1 }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { allowed }
  }

  func testLibraryHelpShortcutUsesTheSameValidatedReplayAction() throws {
    _ = NSApplication.shared
    let target = HelpTarget()
    let menu = GuideLaunch.helpMenu(target: target, action: #selector(HelpTarget.replay))
    XCTAssertEqual(menu.title, "帮助")
    let item = try XCTUnwrap(menu.items.first)
    XCTAssertEqual(item.title, "使用指南…")
    XCTAssertTrue(item.target === target)
    XCTAssertEqual(item.keyEquivalent, "/")
    XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
    func key(_ flags: NSEvent.ModifierFlags) throws -> Bool {
      let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
        characters: "/", charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44))
      return menu.performKeyEquivalent(with: event)
    }
    XCTAssertFalse(try key([]))
    XCTAssertTrue(try key(.command))
    XCTAssertEqual(target.requests, 1)
    target.allowed = false
    menu.update()
    XCTAssertFalse(item.isEnabled)
    _ = try key(.command)
    XCTAssertEqual(target.requests, 1)
  }

  private func withInstallation(_ exercise: (URL, UserDefaults) throws -> Void) throws {
    let id = "GuideTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
    defer {
      defaults.removePersistentDomain(forName: id)
      try? FileManager.default.removeItem(at: root)
    }
    try exercise(root, defaults)
  }

  func testNewInstallOffersGuideOnceWithoutCreatingLibraryFiles() throws {
    try withInstallation { root, defaults in
      XCTAssertTrue(GuideLaunch.prepare(root: root, defaults: defaults))
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
      GuideLaunch.didPresent(defaults: defaults)
      XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults))
      XCTAssertFalse(GuideLaunch.prepare(root: root.appendingPathComponent("Another"), defaults: defaults))
    }
  }

  func testInterruptedFirstLaunchRetriesEvenAfterSessionCreatedShelf() throws {
    try withInstallation { root, defaults in
      XCTAssertTrue(GuideLaunch.prepare(root: root, defaults: defaults))
      try FileManager.default.createDirectory(at: root.appendingPathComponent("Shelf"),
        withIntermediateDirectories: true)
      defaults.set([195.0, 37.0], forKey: NotchDisplaySet.hardwareSizeKey)
      XCTAssertTrue(GuideLaunch.prepare(root: root, defaults: defaults))
      GuideLaunch.didPresent(defaults: defaults)
      XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults))
    }
  }

  func testChromeColdStartDefersGuideUntilUserOpensApp() throws {
    try withInstallation { root, defaults in
      XCTAssertFalse(GuideLaunch.pending(defaults: defaults))
      let args = ["DesignerNotch", DesignerNotchChromeHost.captureLaunchArgument]
      XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults, arguments: args))
      XCTAssertTrue(GuideLaunch.pending(defaults: defaults))
      try FileManager.default.createDirectory(at: root.appendingPathComponent("Shelf"),
        withIntermediateDirectories: true)
      XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults, arguments: args))
      XCTAssertTrue(GuideLaunch.prepare(root: root, defaults: defaults, arguments: []))
      GuideLaunch.didPresent(defaults: defaults)
      XCTAssertFalse(GuideLaunch.pending(defaults: defaults))
      XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults, arguments: []))
    }
  }

  func testOldInstallationNeverShowsIntroDuringUpdateOrLibraryChange() throws {
    for key in [NotchDisplaySet.hardwareSizeKey, AppUpdateController.historyKey] {
      try withInstallation { root, defaults in
        defaults.set(Data(), forKey: key)
        XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults))
        defaults.removeObject(forKey: key)
        XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults))
      }
    }
    for marker in ["Shelf", ".writer-lock"] {
      try withInstallation { root, defaults in
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(marker)
        if marker == "Shelf" {
          try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } else {
          try Data().write(to: url)
        }
        XCTAssertFalse(GuideLaunch.prepare(root: root, defaults: defaults))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [marker])
      }
    }
  }

  func testNavigationStopsAtEndsAndManualReplayStartsFromEntry() {
    let navigation = GuideNavigation()
    navigation.move(forward: false)
    for step in GuideStep.allCases {
      XCTAssertEqual(navigation.step, step)
      navigation.move(forward: true)
    }
    XCTAssertEqual(navigation.step, .search)
    navigation.move(forward: false)
    XCTAssertEqual(navigation.step, .reference)
    XCTAssertEqual(GuideNavigation().step, .entry)
  }

  func testEmptyLibraryHelpTargetsImportWithoutResettingAnOpenExercise() {
    let navigation = GuideNavigation()
    navigation.showImportHelp(resumingPractice: false)
    XCTAssertEqual(navigation.lookup?.current?.id, .collect)
    XCTAssertEqual(navigation.lookup?.startsPractice, true)
    navigation.cancelLookup()
    XCTAssertNil(navigation.lookup)
    XCTAssertEqual(navigation.step, .collect)
    navigation.step = .search
    navigation.progress.query = "橙色"
    navigation.showImportHelp(resumingPractice: true)
    XCTAssertEqual(navigation.lookup?.current?.id, .collect)
    XCTAssertEqual(navigation.lookup?.startsPractice, false)
    navigation.cancelLookup()
    XCTAssertEqual(navigation.step, .search)
    XCTAssertEqual(navigation.progress.query, "橙色")
    XCTAssertEqual(GuideNavigation().step, .entry)
  }

  func testGuidePanelMovesFromDisconnectedDisplayAndKeepsItsPositionWhenPossible() {
    let builtIn = CGRect(x: 0, y: 66, width: 1512, height: 884)
    let external = CGRect(x: -1920, y: -150, width: 1920, height: 1040)
    let previous = CGRect(x: -1300, y: 175, width: 532, height: 460)
    XCTAssertEqual(GuidePanel.origin(for: previous, in: external, keepPosition: true), previous.origin)
    let returned = GuidePanel.origin(for: previous, in: builtIn, keepPosition: true)
    XCTAssertEqual(returned, CGPoint(x: 490, y: 278))
    XCTAssertTrue(builtIn.contains(CGRect(origin: returned, size: previous.size)))
    XCTAssertEqual(GuidePanel.origin(for: previous, in: external, keepPosition: false), CGPoint(x: -1226, y: 140))
    let shifted = CGRect(x: 480, y: 34, width: 532, height: 460)
    XCTAssertEqual(GuidePanel.origin(for: shifted, in: builtIn, keepPosition: true), CGPoint(x: 480, y: 66))
    let tiny = CGRect(x: -540, y: 32, width: 540, height: 430)
    XCTAssertEqual(GuidePanel.origin(for: previous, in: tiny, keepPosition: false).y + previous.height, tiny.maxY)
    XCTAssertEqual(GuidePanel.origin(for: previous, in: .zero, keepPosition: true), previous.origin)
  }

  func testBlockedLibraryHandoffKeepsThePracticeAtItsOriginalSize() {
    let navigation = GuideNavigation()
    navigation.step = .search
    let view = NSHostingView(rootView: GuideView(navigation: navigation, dismiss: {}, openLibrary: {}))
    let before = view.fittingSize
    let issue = GuideLaunch.handoffIssue(in: nil, application: .shared)
    XCTAssertNotNil(issue)
    navigation.handoffIssue = issue
    XCTAssertEqual(view.fittingSize, before)
    XCTAssertEqual(navigation.step, .search)
  }

  func testStepHeightsFitACompactScreenWithoutWindowJumps() {
    let sizes = GuideStep.allCases.map { step in
      let navigation = GuideNavigation()
      navigation.step = step
      let view = GuideView(navigation: navigation, dismiss: {}, openLibrary: {})
      return NSHostingView(rootView: view).fittingSize
    }
    XCTAssertTrue(sizes.allSatisfy { $0.width <= 560 && $0.height <= 460 && $0.height > 320 })
    XCTAssertTrue(sizes.allSatisfy { $0 == sizes.first })
  }

  func testPracticeSurvivesBackAndForwardWithoutLeakingIntoReplayOrOtherSteps() throws {
    let navigation = GuideNavigation()
    navigation.progress.foundEntry = true
    navigation.move(forward: true)
    navigation.progress.completed = true
    navigation.move(forward: true)
    XCTAssertFalse(navigation.progress.completed)
    navigation.progress.board.place(.wave, at: CGPoint(x: 330, y: 142))
    var wave = try XCTUnwrap(navigation.progress.board.single)
    wave.adjust(by: 12)
    navigation.progress.board.update(wave, for: .wave)
    navigation.progress.board.place(.sun, at: CGPoint(x: 142, y: 130))
    navigation.progress.board.unpin(.wave)
    navigation.progress.completed = true
    navigation.move(forward: true)
    navigation.progress.query = "橙色 不要阶梯"
    navigation.progress.tag = "几何"
    navigation.move(forward: false)
    XCTAssertEqual(navigation.progress.board.order, [.wave, .sun])
    XCTAssertEqual(navigation.progress.board.windows[.wave]?.rect, wave.rect)
    XCTAssertEqual(navigation.progress.board.pins, [.sun, .stairs])
    navigation.move(forward: false)
    XCTAssertTrue(navigation.progress.completed)
    XCTAssertFalse(navigation.progress.board.changed)
    navigation.move(forward: false)
    XCTAssertTrue(navigation.progress.foundEntry)
    navigation.step = .search
    XCTAssertEqual(navigation.progress.query, "橙色 不要阶梯")
    XCTAssertEqual(navigation.progress.tag, "几何")
    let reopened = GuideNavigation()
    XCTAssertFalse(reopened.progress.foundEntry)
    reopened.step = .reference
    XCTAssertFalse(reopened.progress.board.changed)
    reopened.step = .search
    XCTAssertTrue(reopened.progress.query.isEmpty)
    XCTAssertNil(reopened.progress.tag)
  }

  func testGuidePinboardKeepsWindowsIndependentOfPinsAndMovesDuplicates() throws {
    var board = GuidePinboard()
    XCTAssertEqual(board.pins.map(board.offset), [-50, 0, 50])
    XCTAssertFalse(board.changed)
    board.place(.stairs, at: CGPoint(x: 220, y: 150))
    var scaled = try XCTUnwrap(board.single)
    scaled.adjust(by: 22)
    board.update(scaled, for: .stairs)
    board.place(.wave, at: CGPoint(x: 375, y: 150))
    board.place(.sun, at: CGPoint(x: 100, y: 150))
    XCTAssertNil(board.single)
    XCTAssertEqual(board.order, [.stairs, .wave, .sun])
    board.place(.stairs, at: CGPoint(x: 254, y: 150))
    XCTAssertEqual(board.order, [.wave, .sun, .stairs])
    let moved = try XCTUnwrap(board.windows[.stairs])
    XCTAssertEqual(moved.rect.width, scaled.rect.width, accuracy: 0.01)
    XCTAssertEqual(moved.rect.midX, 254, accuracy: 0.5)
    board.unpin(.stairs)
    XCTAssertEqual(board.pins, [.sun, .wave])
    XCTAssertEqual(board.pins.map(board.offset), [-25, 25])
    board.place(.stairs, at: .zero)
    XCTAssertEqual(board.windows[.stairs]?.rect, moved.rect)
    board.close(.sun)
    XCTAssertEqual(board.pins, [.sun, .wave])
    XCTAssertEqual(board.order, [.wave, .stairs])
    board.unpin(.sun)
    XCTAssertEqual(board.pins.map(board.offset), [0])
    board.unpin(.wave)
    XCTAssertTrue(board.pins.isEmpty)
    XCTAssertEqual(board.windows.count, 2)
    board.close(.wave)
    XCTAssertEqual(board.single?.rect, moved.rect)
    board.close(.stairs)
    XCTAssertTrue(board.changed)
    board.update(scaled, for: .stairs)
    XCTAssertTrue(board.windows.isEmpty)
  }

  func testSampleColorsAreReadOnlyFromTheIllustration() throws {
    var practice = GuideToolPractice()
    let sun = CGPoint(x: 44, y: 42)
    let cream = CGPoint(x: 10, y: 10)
    let ink = CGPoint(x: 125, y: 106)
    let stairs = CGPoint(x: 105, y: 58)
    XCTAssertNil(GuideToolPractice.color(at: CGPoint(x: -0.01, y: 1)))
    XCTAssertNil(GuideToolPractice.color(at: CGPoint(x: 33, y: GuideToolPractice.side)))
    XCTAssertNil(GuideToolPractice.color(at: CGPoint(x: 0, y: 0)))
    let orange = try XCTUnwrap(GuideToolPractice.color(at: sun))
    XCTAssertEqual(orange.hex, "#FF571F")
    XCTAssertEqual(GuideToolPractice.color(at: cream)?.hex, "#FFE8B8")
    XCTAssertEqual(GuideToolPractice.color(at: ink)?.hex, "#121740")
    XCTAssertEqual(GuideToolPractice.color(at: stairs)?.hex, "#1A45F2")
    practice.finish(from: sun, to: sun)
    XCTAssertTrue(practice.history.isEmpty)
    practice.show(.color)
    practice.tryCopy(orange)
    XCTAssertNil(practice.copied)
    practice.demonstrate()
    XCTAssertEqual(practice.history, [orange])
    practice.tryCopy(orange)
    XCTAssertEqual(practice.copied, orange)
    for point in [cream, ink, stairs, sun, stairs] {
      practice.finish(from: point, to: point)
    }
    XCTAssertNil(practice.copied)
    XCTAssertEqual(practice.history, [stairs, sun, ink].compactMap(GuideToolPractice.color))
    XCTAssertEqual(practice.history.count, 3)
    let before = practice.history
    practice.finish(from: cream, to: CGPoint(x: -4, y: -4))
    XCTAssertEqual(practice.history, before)
    practice.show(.capture)
    practice.tryCopy(orange)
    XCTAssertNil(practice.copied)
    XCTAssertNil(practice.preview)
  }

  func testSampleCaptureHandlesEitherDirectionWithoutCapturingTheDesktop() throws {
    let side = GuideToolPractice.side
    let start = CGPoint(x: 95, y: 100), end = CGPoint(x: 12, y: 24)
    let area = CGRect(x: 12, y: 24, width: 83, height: 76)
    XCTAssertEqual(GuideToolPractice.selection(from: start, to: end), area)
    XCTAssertEqual(GuideToolPractice.selection(from: end, to: start), area)
    XCTAssertNil(GuideToolPractice.selection(from: start, to: start))
    XCTAssertNil(GuideToolPractice.selection(from: start, to: CGPoint(x: CGFloat.nan, y: 1)))
    XCTAssertEqual(GuideToolPractice.selection(from: end, to: CGPoint(x: -12, y: side + 1)),
      CGRect(x: 0, y: end.y, width: end.x, height: side - end.y))
    var practice = GuideToolPractice()
    practice.show(.capture)
    practice.finish(from: end, to: start)
    XCTAssertEqual(practice.area, area)
    let crop = try XCTUnwrap(practice.preview)
    XCTAssertEqual(crop.width, Int(area.width * 2))
    XCTAssertEqual(crop.height, Int(area.height * 2))
    practice.finish(from: end, to: CGPoint(x: 18, y: 140))
    XCTAssertTrue(practice.missed)
    XCTAssertEqual(practice.area, area)
    practice.demonstrate()
    XCTAssertFalse(practice.missed)
    XCTAssertNotEqual(practice.area, area)
    XCTAssertTrue(practice.history.isEmpty)
  }

  func testToolExerciseEscAndLookupPreserveOtherStepsAndAreLocalToTheGuide() {
    let nav = GuideNavigation()
    nav.progress.tools.show(.color)
    nav.progress.tools.demonstrate()
    let colors = nav.progress.tools.history
    nav.lookup = GuideLookup(.entry)
    nav.cancelLookup()
    XCTAssertEqual(nav.progress.tools.active, .color)
    nav.move(forward: true)
    XCTAssertNil(nav.progress.tools.active)
    XCTAssertFalse(nav.closeToolOrPreview())
    nav.move(forward: false)
    XCTAssertTrue(nav.closeToolOrPreview())
    XCTAssertNil(nav.progress.tools.active)
    XCTAssertFalse(nav.closeToolOrPreview())
    XCTAssertEqual(nav.progress.tools.history, colors)
    XCTAssertTrue(GuideNavigation().progress.tools.history.isEmpty)
  }

  func testPreviewSwitchingDoesNotCreateReferencesOrRemovePins() {
    var board = GuidePinboard()
    board.togglePreview(.sun)
    XCTAssertEqual(board.preview, .sun)
    board.togglePreview(.wave)
    XCTAssertEqual(board.preview, .wave)
    XCTAssertFalse(board.changed)
    XCTAssertTrue(board.windows.isEmpty)
    XCTAssertEqual(board.pins, GuidePractice.Print.allCases)
    XCTAssertTrue(board.dismissPreview())
    XCTAssertFalse(board.dismissPreview())
    board.togglePreview(.stairs)
    board.togglePreview(.stairs)
    XCTAssertNil(board.preview)
    board.togglePreview(.wave)
    board.unpin(.wave)
    XCTAssertNil(board.preview)
    board.togglePreview(.wave)
    XCTAssertNil(board.preview)
    XCTAssertEqual(board.pins, [.sun, .stairs])
  }

  func testOpeningFromPreviewsKeepsExistingWindowsVisibleAndPreservesResizing() throws {
    var board = GuidePinboard()
    for item in GuidePractice.Print.allCases {
      board.togglePreview(item)
      board.place(item)
      XCTAssertNil(board.preview)
      let rect = try XCTUnwrap(board.windows[item]?.rect)
      XCTAssertTrue(GuideReference.desktop.contains(rect))
      for (other, placement) in board.windows where other != item {
        XCTAssertFalse(placement.rect.intersects(rect))
      }
    }
    XCTAssertEqual(board.order, [.sun, .stairs, .wave])
    var sun = try XCTUnwrap(board.windows[.sun])
    sun.adjust(by: 8)
    board.update(sun, for: .sun)
    board.togglePreview(.sun)
    board.place(.sun)
    XCTAssertEqual(board.order, [.stairs, .wave, .sun])
    XCTAssertEqual(board.windows[.sun]?.rect, sun.rect)
    board.togglePreview(.sun)
    board.unpin(.sun)
    XCTAssertNil(board.preview)
    XCTAssertEqual(board.windows[.sun]?.rect, sun.rect)
    XCTAssertEqual(board.windows.count, 3)
  }

  func testUnpinExerciseOnlyAcceptsTheVisibleFloatingCircle() throws {
    let target = try XCTUnwrap(GuidePractice.trashFrame)
    let center = CGPoint(x: target.midX, y: target.midY)
    XCTAssertTrue(GuidePractice.targetsTrash(center))
    XCTAssertGreaterThan(target.minX, GuidePractice.size.width / 2 + 92)
    XCTAssertFalse(GuidePractice.accepts(center, for: .reference))
    XCTAssertFalse(GuidePractice.accepts(center, for: .collect))
    let corner = CGPoint(x: target.minX + 2, y: target.minY + 2)
    XCTAssertFalse(GuidePractice.targetsTrash(corner))
    XCTAssertFalse(GuidePractice.targetsTrash(.init(x: center.x, y: target.maxY)))
    XCTAssertFalse(GuidePractice.targetsTrash(.init(x: 242, y: 57)))
    XCTAssertFalse(GuidePractice.targetsTrash(.init(x: center.x, y: 140)))
    XCTAssertTrue(GuidePractice.accepts(.init(x: center.x, y: 140), for: .reference))
  }

  func testPracticeTagsOnlyUseTheThreeExamplesAndRespectTheTypedFilter() {
    typealias Art = GuidePractice.Print
    let exampleTitles = Set(Art.allCases.map(\.rawValue))
    XCTAssertEqual(Art.results(for: "", tag: "海报").titles, exampleTitles)
    XCTAssertEqual(Art.results(for: "", tag: "几何").titles, [Art.sun.rawValue, Art.stairs.rawValue])
    XCTAssertEqual(Art.results(for: "太阳", tag: "建筑").titles, [Art.stairs.rawValue])
    XCTAssertTrue(Art.results(for: "海浪", tag: "几何").titles.isEmpty)
    XCTAssertTrue(Art.results(for: "", tag: "橙色").titles.isEmpty)
    XCTAssertTrue(Art.results(for: "", tag: "几").titles.isEmpty)
  }

  func testPracticeRestoresAnEmptySubjectOnlyForAnActiveTag() {
    typealias Art = GuidePractice.Print
    let filtered = Art.results(for: "不要阶梯", tag: "几何")
    XCTAssertFalse(filtered.needsSubject)
    XCTAssertEqual(filtered.titles, [Art.sun.rawValue])
    XCTAssertEqual(filtered.excludedCount, 1)
    XCTAssertEqual(filtered.restoredQuery, "")
    let excluded = Art.results(for: "不要阶梯", tag: "建筑")
    XCTAssertTrue(excluded.titles.isEmpty)
    XCTAssertEqual(excluded.excludedCount, 1)
    XCTAssertEqual(excluded.restoredQuery, "")
    XCTAssertTrue(Art.results(for: "不要阶梯").needsSubject)
    XCTAssertNil(Art.results(for: "不要阶梯").restoredQuery)
  }

  func testPracticeSearchFindsOnlyExamplesByTitleTagOrDescription() {
    func search(_ text: String) -> [GuidePractice.Print] {
      let results = GuidePractice.Print.results(for: text)
      return GuidePractice.Print.allCases.filter { results.titles.contains($0.rawValue) }
    }
    XCTAssertEqual(search("海浪"), [.wave])
    XCTAssertEqual(search("楼梯"), [.stairs])
    XCTAssertEqual(search("阴影"), [.stairs])
    XCTAssertEqual(search("几何 海报"), [.sun, .stairs])
    XCTAssertEqual(search("橙色"), [.sun, .stairs])
    XCTAssertEqual(search(GuidePractice.filteredExample), [.sun])
    XCTAssertEqual(search("橙色，排除阶梯"), [.sun])
    XCTAssertEqual(search("海报，不要阶梯和海浪"), [.sun])
    XCTAssertEqual(search("海报，排除阶梯、落日"), [.wave])
    XCTAssertEqual(search("海报，不含海浪或落日"), [.stairs])
    XCTAssertTrue(GuidePractice.Print.results(for: "不要阶梯和海浪").needsSubject)
    XCTAssertEqual(search("建筑"), [.stairs])
    XCTAssertTrue(GuidePractice.Print.stairs.searchDetails.contains("建筑"))
    XCTAssertTrue(GuidePractice.Print.results(for: "不要阶梯").needsSubject)
    XCTAssertFalse(GuidePractice.Print.results(for: GuidePractice.filteredExample).needsSubject)
    XCTAssertEqual(search("曲线"), [.wave])
    XCTAssertEqual(search("雨伞"), [])
    XCTAssertEqual(search("  "), GuidePractice.Print.allCases)
  }

  func testPracticeUndoRetainsTheTypedSubjectAndDistinguishesNoMatches() throws {
    for (query, hidden) in [("海报，不要阶梯和海浪", 2), ("排除阶梯、落日和海浪的海报", 3)] {
      let result = GuidePractice.Print.results(for: query)
      XCTAssertEqual(result.excludedCount, hidden)
      XCTAssertEqual(result.titles.count, 3 - hidden)
      let subject = try XCTUnwrap(result.restoredQuery)
      XCTAssertEqual(subject, "海报")
      XCTAssertEqual(GuidePractice.Print.results(for: subject).titles.count, 3)
    }
    for query in ["雨伞，不要阶梯", "不要海浪", "橙色，不要海浪", ""] {
      XCTAssertNil(GuidePractice.Print.results(for: query).restoredQuery)
    }
  }

  func testDragTargetsExcludeSourceAndOutsidePractice() {
    let notch = CGPoint(x: 242, y: 15)
    let pin = CGPoint(x: 242, y: 57)
    let desk = CGPoint(x: 296, y: 168)
    for step in GuideStep.allCases {
      XCTAssertEqual(GuidePractice.accepts(notch, for: step), step == .collect)
      XCTAssertEqual(GuidePractice.accepts(desk, for: step), step == .reference)
      XCTAssertFalse(GuidePractice.accepts(pin, for: step))
      XCTAssertFalse(GuidePractice.accepts(.init(x: -1, y: 202), for: step))
      XCTAssertFalse(GuidePractice.accepts(.init(x: 100, y: 226), for: step))
      XCTAssertFalse(GuidePractice.accepts(.init(x: 92, y: 6), for: step))
    }
  }

  func testPracticeHitAreaFollowsBlackEntryThroughExpansionAndRoundedCorners() {
    let side = CGPoint(x: 172, y: 14)
    XCTAssertFalse(GuidePractice.containsEntry(side, expanded: false))
    XCTAssertTrue(GuidePractice.containsEntry(side, expanded: true))
    XCTAssertTrue(GuidePractice.accepts(side, for: .collect))
    for point in [CGPoint(x: 149, y: 11), .init(x: 335, y: 11), .init(x: 151, y: 28),
      .init(x: 333, y: 28), .init(x: 242, y: 29), .init(x: 242, y: 45)] {
      XCTAssertFalse(GuidePractice.accepts(point, for: .collect), "\(point)")
    }
    XCTAssertTrue(GuidePractice.accepts(CGPoint(x: 242, y: 28), for: .collect))
    XCTAssertFalse(GuidePractice.accepts(CGPoint(x: 242, y: 84), for: .reference))
    XCTAssertTrue(GuidePractice.accepts(CGPoint(x: 242, y: 85), for: .reference))
  }

  func testReferenceFollowsDropAndLeavesRoomForItsPracticeHint() {
    let point = CGPoint(x: 345, y: 153)
    let placed = GuideReference(at: point)
    XCTAssertEqual(placed.rect.midX, point.x)
    XCTAssertEqual(placed.rect.midY, point.y)
    for x in stride(from: 0, through: 480, by: 8) {
      var reference = GuideReference(at: CGPoint(x: x, y: 219))
      for delta: CGFloat in [0, 120, -100] {
        reference.adjust(by: delta)
        XCTAssertTrue(GuideReference.desktop.contains(reference.rect))
        XCTAssertEqual(reference.rect.width, reference.rect.height)
        let hint = CGRect(x: reference.hintX - 75, y: 115, width: 150, height: 64)
        XCTAssertFalse(hint.intersects(reference.rect))
        XCTAssertTrue(GuideReference.desktop.contains(hint))
      }
    }
  }

  func testGuideEscapeCancelsTheMouseGestureBeforeTheWindowShortcut() throws {
    _ = NSApplication.shared
    var closes = 0
    let panel = GuidePanel(onClose: { closes += 1 }, openLibrary: { XCTFail("Unexpected handoff") })
    defer { panel.close() }
    let host = try XCTUnwrap(panel.contentView as? NSHostingView<GuideView>)
    let navigation = host.rootView.navigation
    navigation.step = .reference
    let surface = GuideReferenceSurface.Surface(frame: .init(x: 50, y: 50, width: 92, height: 92))
    let container = NSView(frame: host.frame)
    panel.contentView = container
    container.addSubview(host)
    container.addSubview(surface)
    let initial = surface.placement.rect
    var states: [Bool] = []
    surface.changed = { _, moving in states.append(moving) }
    func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
      let point = surface.convert(CGPoint(x: x, y: surface.bounds.midY), to: nil)
      return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0.5))
    }
    func key(_ code: UInt16) throws -> Bool {
      let text = code == 53 ? "\u{1b}" : "\r"
      return panel.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
        characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
    }
    surface.mouseDown(with: try mouse(.leftMouseDown, x: surface.bounds.midX))
    surface.mouseDragged(with: try mouse(.leftMouseDragged, x: 0))
    XCTAssertTrue(panel.practiceDrag === surface)
    XCTAssertNotEqual(surface.placement.rect, initial)
    XCTAssertTrue(try key(36))
    XCTAssertEqual(navigation.step, .reference)
    XCTAssertTrue(try key(53))
    XCTAssertNil(panel.practiceDrag)
    surface.mouseUp(with: try mouse(.leftMouseUp, x: 0))
    XCTAssertEqual(surface.placement.rect, initial)
    XCTAssertEqual(states, [true, false])
    XCTAssertEqual(closes, 0)

    navigation.progress.board.togglePreview(.sun)
    XCTAssertTrue(try key(53))
    XCTAssertNil(navigation.progress.board.preview)
    XCTAssertEqual(closes, 0)
  }

  func testPracticeWindowUsesDesktopMoveResizeAndCancel() {
    var reference = GuideReference()
    let original = reference.rect
    var move = reference.begin(at: .zero, mode: .move)
    reference.update(&move, pointer: CGPoint(x: -238, y: 4))
    XCTAssertEqual(reference.rect.midX, original.midX - 238, accuracy: 0.001)
    XCTAssertEqual(reference.rect.midY, original.midY - 4, accuracy: 0.001)
    reference.update(&move, pointer: CGPoint(x: -900, y: -900))
    XCTAssertTrue(GuideReference.desktop.contains(reference.rect))
    reference.finish(&move, cancelled: true)
    XCTAssertEqual(reference.rect, original)

    var resize = reference.begin(at: .zero, mode: .resize([.bottom, .right]))
    reference.update(&resize, pointer: CGPoint(x: 12, y: -9))
    reference.finish(&resize, cancelled: false)
    XCTAssertEqual(reference.rect.minX, original.minX, accuracy: 0.001)
    XCTAssertEqual(reference.rect.minY, original.minY, accuracy: 0.001)
    XCTAssertEqual(reference.rect.width, original.width + 12, accuracy: 0.001)
    XCTAssertEqual(reference.rect.width, reference.rect.height)
  }
}
