import AppKit

struct AppUpdatePage: Equatable {
  let current: AppReleaseVersion?
  let catalog: AppUpdateCatalog?
  let manual: Bool
  var automatic = true
  var linkFailed = false
  var retrying = false

  var newer: AppRelease? {
    guard let release = catalog?.release, let current, release.version > current else { return nil }
    return release
  }
  enum Retry: String {
    case release = "重新检查设计岛版本"
    case chrome = "重新检查 Chrome 扩展的上架状态"
    case both = "重新检查设计岛版本和 Chrome 扩展状态"
  }
  var retry: Retry? {
    guard manual, let catalog else { return nil }
    switch (catalog.release, catalog.chrome) {
    case (nil, nil): return .both
    case (nil, _): return .release
    case (_, nil): return .chrome
    default: return nil
    }
  }

  var hasBothAnnouncements: Bool { newer != nil && catalog?.chrome == .available }

  func remainder(after action: AppUpdateAction) -> Self? {
    guard hasBothAnnouncements else { return nil }
    let remaining: AppUpdateCatalog
    switch action {
    case .skip, .release: remaining = .init(release: nil, chrome: .available)
    case .store: remaining = .init(release: newer, chrome: nil)
    default: return nil
    }
    return Self(current: current, catalog: remaining, manual: false, automatic: automatic)
  }
}

enum AppUpdateAction { case close, later, skip, release, store, guide, retry }

struct AppUpdateHistory: Codable {
  static let interval: TimeInterval = 24 * 60 * 60
  var automatic = true
  var checkedAt: Date?
  var catalog: AppUpdateCatalog?
  var skipped: AppReleaseVersion?
  var postponed: AppReleaseVersion?
  var postponedAt: Date?
  var chromeSeen = false
  var chromePostponedAt: Date?

  private func recent(_ date: Date?, at now: Date) -> Bool {
    guard let date else { return false }
    return (0..<Self.interval).contains(now.timeIntervalSince(date))
  }

  func due(at now: Date) -> Bool { automatic && !recent(checkedAt, at: now) }

  func pending(current: AppReleaseVersion?, at now: Date) -> AppUpdatePage? {
    guard automatic, let catalog, recent(checkedAt, at: now) else { return nil }
    let update = catalog.release.flatMap { release -> AppRelease? in
      guard let current, release.version > current, release.version != skipped,
        release.version != postponed || !recent(postponedAt, at: now) else { return nil }
      return release
    }
    let chrome = catalog.chrome == .available && !chromeSeen && !recent(chromePostponedAt, at: now)
    guard update != nil || chrome else { return nil }
    return AppUpdatePage(current: current,
      catalog: AppUpdateCatalog(release: update, chrome: chrome ? .available : nil), manual: false)
  }

  mutating func dismiss(_ page: AppUpdatePage, action: AppUpdateAction, at now: Date) {
    if let update = page.newer, action != .store {
      if action == .skip {
        skipped = update.version
      } else {
        if action == .later, skipped == update.version { skipped = nil }
        postponed = update.version
        postponedAt = now
      }
    }
    if page.catalog?.chrome == .available, action != .skip, action != .release {
      if action == .later {
        chromeSeen = false
        chromePostponedAt = now
      } else {
        chromeSeen = true
      }
    }
  }
}

@MainActor final class AppUpdateController {
  typealias Fetch = @Sendable (AppUpdateCatalog?) async -> AppUpdateCatalog
  static let historyKey = "DesignerNotch.UpdateHistory.v1"
  private let current: AppReleaseVersion?
  private let defaults: UserDefaults
  private let now: () -> Date
  private let fetch: Fetch
  private let open: (URL) -> Bool
  private var history: AppUpdateHistory
  private var timer: Timer?
  private var request: Task<Void, Never>?
  private(set) var page: AppUpdatePage? { didSet { onPage?(page) } }
  var onPage: ((AppUpdatePage?) -> Void)?
  var onCheckFinished: (() -> Void)?
  var automatic: Bool { history.automatic }

  init(version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
    defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
    fetch: @escaping Fetch = { await AppUpdateCatalog.fetch(keeping: $0) },
    open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
  ) {
    current = version.flatMap(AppReleaseVersion.init)
    self.defaults = defaults
    self.now = now
    self.fetch = fetch
    self.open = open
    history = defaults.data(forKey: Self.historyKey).flatMap {
      try? JSONDecoder().decode(AppUpdateHistory.self, from: $0)
    } ?? AppUpdateHistory()
  }

  func start() {
    guard timer == nil, automatic else { return }
    checkIfDue()
    timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.checkIfDue() }
    }
    timer?.tolerance = 300
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    request?.cancel()
    request = nil
  }

  func setAutomatic(_ enabled: Bool) {
    history.automatic = enabled
    save()
    if page?.manual == true { page?.automatic = enabled }
    if enabled {
      start()
    } else {
      if page?.manual != true {
        stop()
        page = nil
      } else {
        timer?.invalidate()
        timer = nil
      }
    }
  }

  func checkIfDue() {
    guard page == nil, history.due(at: now()) else { return }
    check()
  }

  func presentPending() {
    guard page == nil, request == nil,
      let pending = history.pending(current: current, at: now()) else { return }
    page = pending
  }

  func checkNow() {
    page = AppUpdatePage(current: current, catalog: nil, manual: true, automatic: automatic)
    check()
  }

  private func check(keeping previous: AppUpdateCatalog? = nil) {
    guard request == nil else { return }
    request = Task { [weak self, fetch] in
      let result = await fetch(previous)
      guard let self, !Task.isCancelled else { return }
      request = nil
      history.catalog = result
      history.checkedAt = now()
      save()
      if page?.manual == true {
        page = AppUpdatePage(current: current, catalog: result, manual: true, automatic: automatic)
      } else {
        onCheckFinished?()
      }
    }
  }

  func perform(_ action: AppUpdateAction) {
    guard let displayed = page else { return }
    let destination: URL?
    switch action {
    case .retry:
      guard let retry = displayed.retry, request == nil else { return }
      if retry == .both {
        checkNow()
      } else {
        var partial = displayed
        partial.retrying = true
        partial.linkFailed = false
        page = partial
        check(keeping: displayed.catalog)
      }
      return
    case .release:
      guard let release = displayed.newer else { return }
      destination = release.page
    case .store:
      guard displayed.catalog?.chrome == .available else { return }
      destination = ChromeListing.store
    case .guide:
      destination = displayed.catalog?.chrome == .available ? ChromeListing.connection : ChromeListing.guide
    case .skip, .later, .close:
      destination = nil
    }
    if let destination, !open(destination) {
      page?.linkFailed = true
      return
    }
    // A guide is supplementary. Keep the install actions available when the user returns.
    if action == .guide {
      if displayed.linkFailed { page?.linkFailed = false }
      return
    }
    if displayed.catalog == nil || displayed.retrying { request?.cancel(); request = nil }
    history.dismiss(displayed, action: action, at: now())
    save()
    page = displayed.remainder(after: action)
  }

  private func save() {
    if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.historyKey) }
  }
}
