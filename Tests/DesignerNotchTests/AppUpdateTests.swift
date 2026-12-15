import XCTest
@testable import DesignerNotch

@MainActor final class AppUpdateTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let current = AppReleaseVersion("0.14.47")!
  private let newer = AppRelease(version: AppReleaseVersion("0.14.48")!, prerelease: true)

  func testDecimalComponentsAndUntrustedTags() throws {
    XCTAssertLessThan(AppReleaseVersion("0.14.9")!, current)
    XCTAssertLessThan(AppReleaseVersion("0.14.99")!, AppReleaseVersion("0.15.0")!)
    XCTAssertLessThan(current, AppReleaseVersion("0.14.100")!)
    for bad in ["", "v0.14.47", "1", "0.14", "0..3", "0.14.-1", "0.14.047", "1.2.3.4",
      "1.2.3-beta", "1.2.3/../x", "1.2.3?url=a", "1.2.3 ", "999999999.0.0"] {
      XCTAssertNil(AppReleaseVersion(bad))
    }
    XCTAssertEqual(newer.page.absoluteString, "https://github.com/piggyfrog/DesignerNotch/releases/tag/v0.14.48")
    let data = try JSONEncoder().encode(current)
    XCTAssertEqual(try JSONDecoder().decode(AppReleaseVersion.self, from: data), current)
    XCTAssertThrowsError(try JSONDecoder().decode(AppReleaseVersion.self, from: Data(#""invalid""#.utf8)))
  }

  func testPreviewMustHaveBothCompletedAssetsAndNeverSuppliesTheDestination() throws {
    func entry(_ version: String, draft: Bool = false, state: String = "uploaded",
      size: Int = 42, checksum: Bool = true, preview: Bool = true) -> [String: Any] {
      let name = "DesignerNotch-\(version)-arm64.dmg"
      var assets: [[String: Any]] = [["name": name, "state": state, "size": size]]
      if checksum { assets.append(["name": name + ".sha256", "state": "uploaded", "size": 95]) }
      return ["tag_name": "v" + version, "draft": draft, "prerelease": preview, "assets": assets,
        "html_url": "https://example.invalid/other"]
    }
    let entries = [entry("1.0.0", draft: true), entry("0.14.50", state: "starter"),
      entry("0.14.49", size: 0), entry("0.15.1", checksum: false), entry("0.15.2+evil"),
      entry("0.14.9", preview: false), entry("0.14.48"), entry("0.14.47", preview: false)]
    let data = try JSONSerialization.data(withJSONObject: entries)
    XCTAssertEqual(AppUpdateCatalog.latestRelease(from: data), newer)
    XCTAssertNil(AppUpdateCatalog.latestRelease(from: Data("[]".utf8)))
    XCTAssertNil(AppUpdateCatalog.latestRelease(from: Data("Forbidden".utf8)))
  }

  func testChromeOnlyAcceptsTheKnownSchemaAndStoreID() {
    for state in [ChromeListing.reviewing, .available, .unavailable] {
      let json = #"{"schema":1,"extensionID":"\#(ChromeListing.id)","status":"\#(state.rawValue)","url":"https://example.invalid/"}"#
      XCTAssertEqual(AppUpdateCatalog.listing(from: Data(json.utf8)), state)
      XCTAssertNil(AppUpdateCatalog.listing(from: Data(json.replacingOccurrences(of: "1,", with: "2,").utf8)))
      XCTAssertNil(AppUpdateCatalog.listing(from: Data(json.replacingOccurrences(of: ChromeListing.id, with: "other").utf8)))
    }
    XCTAssertEqual(ChromeListing.store.absoluteString,
      "https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd")
    XCTAssertEqual(ChromeListing.migration.fragment(percentEncoded: false), "退出测试或切回商店版")
    for source in [AppUpdateCatalog.Source.releases, .chrome] {
      XCTAssertEqual(source.request.url?.host, "api.github.com")
      XCTAssertEqual(source.request.url?.scheme, "https")
      XCTAssertNil(source.request.httpBody)
      XCTAssertNil(source.request.value(forHTTPHeaderField: "Authorization"))
    }
  }

  func testPartialFailuresStayIndependent() async {
    let store = await AppUpdateCatalog.fetch { source in
      guard source == .chrome else { throw URLError(.timedOut) }
      return Data(#"{"schema":1,"extensionID":"dgpabhjfibiflookbppmkecahclbdhbd","status":"available"}"#.utf8)
    }
    XCTAssertNil(store.release)
    XCTAssertEqual(store.chrome, .available)
    let app = await AppUpdateCatalog.fetch { source in
      guard source == .releases else { throw URLError(.badServerResponse) }
      return Data(#"[{"tag_name":"v0.14.48","draft":false,"prerelease":true,"assets":[{"name":"DesignerNotch-0.14.48-arm64.dmg","size":42,"state":"uploaded"},{"name":"DesignerNotch-0.14.48-arm64.dmg.sha256","size":95,"state":"uploaded"}]}]"#.utf8)
    }
    XCTAssertEqual(app.release, newer)
    XCTAssertNil(app.chrome)
    XCTAssertEqual(AppUpdatePage(current: current, catalog: store, manual: true).retry, .release)
    XCTAssertEqual(AppUpdatePage(current: current, catalog: app, manual: true).retry, .chrome)
    XCTAssertNil(AppUpdatePage(current: current, catalog: nil, manual: true).retry)
    XCTAssertNil(AppUpdatePage(current: current, catalog: app, manual: false).retry)
    XCTAssertEqual(AppUpdatePage(current: current, catalog: .init(release: nil, chrome: nil),
      manual: true).retry, .both)
  }

  func testPartialRetryNeverRequestsTheAlreadySuccessfulSource() async {
    let stored = AppUpdateCatalog(release: newer, chrome: nil)
    let app = await AppUpdateCatalog.fetch(keeping: stored) { source in
      XCTAssertEqual(source, .chrome)
      return Data(#"{"schema":1,"extensionID":"dgpabhjfibiflookbppmkecahclbdhbd","status":"reviewing"}"#.utf8)
    }
    XCTAssertEqual(app, .init(release: newer, chrome: .reviewing))
    let store = await AppUpdateCatalog.fetch(keeping: .init(release: nil, chrome: .available)) { source in
      XCTAssertEqual(source, .releases)
      throw URLError(.timedOut)
    }
    XCTAssertEqual(store, .init(release: nil, chrome: .available))
  }

  func testRetryKeepsReleaseVisibleAndCloseCancelsPendingRefresh() async throws {
    let id = "DesignerNotchTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    let partial = AppUpdateCatalog(release: newer, chrome: nil)
    let complete = AppUpdateCatalog(release: newer, chrome: .reviewing)
    let controller = AppUpdateController(version: current.description, defaults: defaults, fetch: { previous in
      if previous == nil { return partial }
      XCTAssertEqual(previous, partial)
      return complete
    })
    defer { controller.stop() }
    controller.checkNow()
    try await waitForResult { controller.page?.catalog == partial }
    controller.perform(.retry)
    XCTAssertEqual(controller.page?.newer, newer)
    XCTAssertEqual(controller.page?.retrying, true)
    try await waitForResult { controller.page?.catalog == complete }
    XCTAssertNil(controller.page?.retry)
    controller.checkNow()
    try await waitForResult { controller.page?.catalog == partial }
    controller.perform(.retry)
    controller.perform(.close)
    await Task.yield()
    XCTAssertNil(controller.page)
  }

  func testNoAutomaticPopupForReviewOfflineCurrentOrOlderVersions() {
    for listing in [ChromeListing.reviewing, .unavailable, nil] {
      for release in [AppRelease(version: current, prerelease: true),
        AppRelease(version: AppReleaseVersion("0.13.31")!, prerelease: false), nil] {
        let history = AppUpdateHistory(checkedAt: now, catalog: .init(release: release, chrome: listing))
        XCTAssertNil(history.pending(current: current, at: now))
      }
    }
    let history = AppUpdateHistory(checkedAt: now, catalog: .init(release: newer, chrome: .reviewing))
    XCTAssertNil(history.pending(current: nil, at: now))
    XCTAssertEqual(history.pending(current: current, at: now)?.newer, newer)
    XCTAssertNil(history.pending(current: current, at: now)?.catalog?.chrome)
  }

  func testDailyExpiryAndClockRollbackRequireRevalidation() {
    let data = AppUpdateCatalog(release: newer, chrome: .available)
    let history = AppUpdateHistory(checkedAt: now, catalog: data)
    XCTAssertFalse(history.due(at: now.addingTimeInterval(86399)))
    for offset in [-1.0, 86400, 172800] {
      let date = now.addingTimeInterval(offset)
      XCTAssertTrue(history.due(at: date))
      XCTAssertNil(history.pending(current: current, at: date))
    }
  }

  func testLaterSurvivesRelaunchAndDoesNotHideANewerRelease() throws {
    let data = AppUpdateCatalog(release: newer, chrome: .available)
    var history = AppUpdateHistory(checkedAt: now, catalog: data)
    let page = try XCTUnwrap(history.pending(current: current, at: now))
    history.dismiss(page, action: .later, at: now)
    history = try JSONDecoder().decode(AppUpdateHistory.self, from: JSONEncoder().encode(history))
    let next = now.addingTimeInterval(86399)
    history.checkedAt = next
    XCTAssertNil(history.pending(current: current, at: next))
    XCTAssertEqual(history.pending(current: current, at: next.addingTimeInterval(1)), page)
    let upcoming = AppRelease(version: AppReleaseVersion("0.15.0")!, prerelease: false)
    history.catalog = .init(release: upcoming, chrome: .available)
    XCTAssertEqual(history.pending(current: current, at: next)?.newer, upcoming)
    XCTAssertNil(history.pending(current: current, at: next)?.catalog?.chrome)
  }

  func testManualLaterRestoresOnlyTheRequestedNotifications() throws {
    let both = AppUpdateCatalog(release: newer, chrome: .available)
    for target in [both, .init(release: newer, chrome: nil), .init(release: nil, chrome: .available)] {
      var history = AppUpdateHistory(checkedAt: now, catalog: both, skipped: newer.version, chromeSeen: true)
      let manual = AppUpdatePage(current: current, catalog: target, manual: true)
      XCTAssertNil(history.pending(current: current, at: now))
      history.dismiss(manual, action: .later, at: now)
      history = try JSONDecoder().decode(AppUpdateHistory.self, from: JSONEncoder().encode(history))
      let next = now.addingTimeInterval(86400)
      history.checkedAt = next.addingTimeInterval(-60)
      XCTAssertNil(history.pending(current: current, at: next.addingTimeInterval(-1)))
      XCTAssertEqual(history.pending(current: current, at: next)?.catalog, target)
    }
  }

  func testManualVisitDoesNotCancelASkipWithoutChoosingLater() {
    let data = AppUpdateCatalog(release: newer, chrome: .available)
    for action in [AppUpdateAction.close, .release, .store] {
      var history = AppUpdateHistory(checkedAt: now, catalog: data, skipped: newer.version, chromeSeen: true)
      history.dismiss(AppUpdatePage(current: current, catalog: data, manual: true), action: action, at: now)
      history.checkedAt = now.addingTimeInterval(86400)
      XCTAssertNil(history.pending(current: current, at: now.addingTimeInterval(86400)))
    }
  }

  func testSkipOnlyHidesTheSelectedVersionAndChromeAppearsOnce() throws {
    var history = AppUpdateHistory(checkedAt: now, catalog: .init(release: newer, chrome: .reviewing))
    let page = try XCTUnwrap(history.pending(current: current, at: now))
    history.dismiss(page, action: .skip, at: now)
    XCTAssertNil(history.pending(current: current, at: now))
    history.catalog = .init(release: newer, chrome: .available)
    let store = try XCTUnwrap(history.pending(current: current, at: now))
    XCTAssertNil(store.newer)
    XCTAssertEqual(store.catalog?.chrome, .available)
    history.dismiss(store, action: .close, at: now)
    let next = now.addingTimeInterval(172800)
    history.checkedAt = next
    XCTAssertNil(history.pending(current: current, at: next))
    let upcoming = AppRelease(version: AppReleaseVersion("0.15.0")!, prerelease: false)
    history.catalog = .init(release: upcoming, chrome: .available)
    XCTAssertEqual(history.pending(current: current, at: next)?.newer, upcoming)
    XCTAssertNil(history.pending(current: current, at: next)?.catalog?.chrome)
  }

  func testOpeningOneAnnouncementKeepsTheOtherAvailable() async throws {
    let data = AppUpdateCatalog(release: newer, chrome: .available)
    for first in [AppUpdateAction.skip, .release, .store] {
      let id = "DesignerNotchTests." + UUID().uuidString
      let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
      defer { defaults.removePersistentDomain(forName: id) }
      var links = [URL]()
      let controller = AppUpdateController(version: current.description, defaults: defaults,
        fetch: { _ in data }, open: { links.append($0); return true })
      defer { controller.stop() }
      controller.checkNow()
      try await waitForResult { controller.page?.catalog == data }
      controller.perform(first)
      let remainder = try XCTUnwrap(controller.page)
      XCTAssertFalse(remainder.linkFailed)
      if first == .store {
        XCTAssertEqual(links, [ChromeListing.store])
        XCTAssertEqual(remainder.newer, newer)
        XCTAssertNil(remainder.catalog?.chrome)
      } else {
        XCTAssertEqual(links, first == .release ? [newer.page] : [])
        XCTAssertNil(remainder.newer)
        XCTAssertEqual(remainder.catalog?.chrome, .available)
      }
      let reopened = AppUpdateController(version: current.description, defaults: defaults, fetch: { _ in data })
      reopened.presentPending()
      XCTAssertEqual(reopened.page, remainder)
      controller.perform(.close)
      controller.presentPending()
      XCTAssertNil(controller.page)
    }
  }

  private func waitForResult(_ test: () -> Bool) async throws {
    for _ in 0..<200 {
      if test() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out waiting for update state")
  }

  func testManualAndAutomaticShareOneRequestAndRespectDisabledSettingAfterRestart() async throws {
    actor Source {
      var calls = 0
      func read(_ value: AppUpdateCatalog) -> AppUpdateCatalog { calls += 1; return value }
    }
    let source = Source()
    let id = "DesignerNotchTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    let data = AppUpdateCatalog(release: newer, chrome: .reviewing)
    let fetch: AppUpdateController.Fetch = { _ in await source.read(data) }
    let controller = AppUpdateController(version: current.description, defaults: defaults, fetch: fetch)
    defer { controller.stop() }
    controller.start()
    controller.checkIfDue()
    controller.checkNow()
    XCTAssertTrue(controller.page?.manual == true)
    try await waitForResult { controller.page?.catalog != nil }
    let count = await source.calls
    XCTAssertEqual(count, 1)
    controller.perform(.store)
    XCTAssertNotNil(controller.page)
    controller.perform(.skip)
    controller.presentPending()
    XCTAssertNil(controller.page)
    controller.setAutomatic(false)
    let restarted = AppUpdateController(version: current.description, defaults: defaults,
      now: { Date.distantFuture }, fetch: fetch)
    defer { restarted.stop() }
    XCTAssertFalse(restarted.automatic)
    restarted.start()
    restarted.checkIfDue()
    restarted.presentPending()
    XCTAssertNil(restarted.page)
    await Task.yield()
    let unchanged = await source.calls
    XCTAssertEqual(unchanged, 1)
    restarted.checkNow()
    try await waitForResult { restarted.page?.catalog != nil }
    XCTAssertEqual(restarted.page?.newer, newer)
    XCTAssertEqual(restarted.page?.automatic, false)
    let manualCount = await source.calls
    XCTAssertEqual(manualCount, 2)
  }

  func testBackgroundDoesNotRaiseWindowAndManualLinksRequireAction() async throws {
    let id = "DesignerNotchTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    let data = AppUpdateCatalog(release: newer, chrome: .available)
    var urls = [URL]()
    var finished = false
    let controller = AppUpdateController(version: current.description, defaults: defaults, fetch: { _ in data },
      open: { urls.append($0); return urls.count > 1 })
    defer { controller.stop() }
    controller.onCheckFinished = { finished = true }
    controller.start()
    try await waitForResult { finished }
    XCTAssertNil(controller.page)
    controller.presentPending()
    XCTAssertEqual(controller.page?.catalog, data)
    XCTAssertTrue(urls.isEmpty)
    controller.perform(.release)
    XCTAssertTrue(controller.page?.linkFailed == true)
    controller.perform(.guide)
    XCTAssertEqual(controller.page?.linkFailed, false)
    controller.perform(.store)
    XCTAssertEqual(urls, [newer.page, ChromeListing.migration, ChromeListing.store])
    controller.checkNow()
    try await waitForResult { controller.page?.catalog != nil }
    controller.perform(.release)
    XCTAssertEqual(urls.last, newer.page)
    XCTAssertEqual(controller.page?.catalog?.chrome, .available)
    controller.perform(.close)
    XCTAssertNil(controller.page)
  }

  func testCancellationDoesNotRedisplayResultsOrPersistACancelledCheck() async throws {
    let id = "DesignerNotchTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    let data = AppUpdateCatalog(release: newer, chrome: .available)
    let controller = AppUpdateController(version: current.description, defaults: defaults, fetch: { _ in data })
    defer { controller.stop() }
    controller.checkNow()
    controller.perform(.close)
    controller.start()
    controller.setAutomatic(false)
    await Task.yield()
    controller.presentPending()
    XCTAssertNil(controller.page)
    var checks = 0
    controller.onCheckFinished = { checks += 1 }
    controller.setAutomatic(true)
    try await waitForResult { checks > 0 }
    controller.presentPending()
    XCTAssertEqual(controller.page?.catalog, data)
    controller.setAutomatic(false)
    XCTAssertNil(controller.page)
  }
}
