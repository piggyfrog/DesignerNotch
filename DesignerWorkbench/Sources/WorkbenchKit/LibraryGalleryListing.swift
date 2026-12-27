import Combine
import Foundation
import IslandCore

/// Both galleries observe several models. A clipboard update, a selection
/// change or a resize shouldn't re-sort the library or run the current search again.
final class LibraryGalleryListing: Sendable {
  enum Section: Hashable {
    case category(ShelfGalleryCategory), pinned, online, folder(UUID)

    var supportsTagFiltering: Bool {
      if case .category(let category) = self { return category.canFilterTags }
      return true
    }

    /// Revealing an item after a filter stops matching must use exactly
    /// the same section membership as the grid.
    func contains(_ kind: ShelfGalleryCategory, folder: UUID?, pinned: Bool, online: Bool) -> Bool {
      guard kind.isVisible else { return false }
      switch self {
      case .category(let category): return category == .all || category == kind
      case .folder(let id): return folder == id
      case .pinned: return pinned
      case .online: return online
      }
    }
  }

  enum Order: String, CaseIterable {
    case newest = "最近添加"
    case oldest = "最早添加"
    case name = "名称"

    func precedes(_ left: ShelfItem, _ right: ShelfItem) -> Bool {
      switch self {
      case .newest: left.created > right.created
      case .oldest: left.created < right.created
      case .name: left.title.localizedStandardCompare(right.title) == .orderedAscending
      }
    }
  }

  enum Presentation: Hashable {
    case window(Section, Order, requiredTag: String? = nil)
    case island(ShelfGalleryCategory, requiredTag: String?)
  }

  /// A new user-selected view should start at its first item. A metadata
  /// refresh or a different selection in that view should keep its scroll.
  struct Scope: Hashable {
    let presentation: Presentation
    let query: String
  }

  struct Destination: Equatable {
    enum Action: Equatable {
      case saved(UUID)
      case reordered(UUID)
      case searchResults
    }

    var itemID: UUID? {
      switch action {
      case .saved(let id), .reordered(let id): id
      case .searchResults: nil
      }
    }

    let action: Action
    let scope: Scope
  }

  struct Results: Equatable {
    let scope: Scope
    let ids: [UUID]

    func selection(after old: Self?, current: UUID?, destination: Destination? = nil) -> UUID? {
      if let destination, destination.scope == scope, let id = destination.itemID,
        ids.contains(id) { return id }
      guard let current, let old else { return ids.first }
      if ids.contains(current) {
        // Editing or creating an item can explicitly select its new copy.
        return old.scope == scope || !old.ids.contains(current) ? current : ids.first
      }
      guard old.scope == scope, !ids.isEmpty, let index = old.ids.firstIndex(of: current)
      else { return ids.first }
      let remaining = Set(ids)
      return old.ids.dropFirst(index + 1).first(where: remaining.contains)
        ?? old.ids.prefix(index).reversed().first(where: remaining.contains) ?? ids.first
    }
  }

  struct Input: Equatable, Sendable {
    let items: [ShelfItem]
    let pinnedIDs: Set<UUID>
    let assignments: [UUID: UUID]
    let presentation: Presentation
    let search: String
    let tags: [UUID: [String]]
    let descriptions: [UUID: String]
    let revision: UInt64
    static let largeCount = 300

    var needsBackgroundWork: Bool {
      guard items.count >= Self.largeCount else { return false }
      if case .window(_, let order, let tag) = presentation, order == .name || tag != nil { return true }
      return !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Keep the previous results in place while typing, but never offer
    /// actions on deleted items or items from a different folder or tag.
    func canDisplayResults(from other: Input) -> Bool {
      guard assignments == other.assignments else { return false }
      if case .window(let section, _, let tag) = presentation,
        case .window(let old, _, let oldTag) = other.presentation {
        guard section == old, tag == oldTag, tag == nil || tags == other.tags else { return false }
      } else if presentation != other.presentation {
        return false
      }
      let added = items.count - other.items.count
      if added == 0 { return items == other.items && pinnedIDs == other.pinnedIDs }
      // Imports prepend records. A search may safely keep its grid and
      // scroll position while new matches are being computed, provided
      // every earlier record (including its owned file) is unchanged.
      guard added > 0, pinnedIDs.isSuperset(of: other.pinnedIDs) else { return false }
      if pinnedIDs != other.pinnedIDs {
        let newIDs = Set(items.prefix(added).map(\.id))
        guard pinnedIDs.subtracting(other.pinnedIDs).isSubset(of: newIDs) else { return false }
      }
      return items.dropFirst(added).elementsEqual(other.items)
    }
  }

  struct Display {
    let listing: LibraryGalleryListing
    let pending: Bool

    // A background refresh can be pending even while the current query
    // is fully displayed. Only replace the magnifier for a new search.
    func showsSearchActivity(for query: String) -> Bool {
      pending && !listing.visible.isEmpty
        && listing.scope.query != query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  struct ExcludedResults: Equatable {
    let search: String
    let subject: String
    let tag: String?
    let terms: [String]
    let count: Int

    init?(search: String, query: ShelfGalleryQuery, count: Int, tag: String? = nil) {
      guard count > 0, !query.exclusions.isEmpty, !query.needsSubject || tag != nil else { return nil }
      self.search = search.trimmingCharacters(in: .whitespacesAndNewlines)
      self.tag = tag
      subject = query.text
      terms = query.exclusions
      self.count = count
    }

    // A new request may be showing the preceding results while it runs.
    func restoredQuery(for current: String) -> String? {
      current.trimmingCharacters(in: .whitespacesAndNewlines) == search ? subject : nil
    }
  }

  /// Geometry stores item IDs and positions. Item content and URLs are
  /// read from the current listing as the viewport requests each tile.
  final class Grid {
    enum Size: Equatable {
      case island(width: CGFloat)
      case window(viewport: CGFloat, preferred: Double)

      var captionHeight: CGFloat {
        switch self {
        case .island: ShelfCaptionLayout.islandHeight
        case .window: ShelfCaptionLayout.windowHeight
        }
      }
    }

    fileprivate weak var owner: LibraryGalleryListing?
    fileprivate let size: Size
    fileprivate let ratios: [String: CGFloat]
    let plan: ShelfGalleryLayout.Plan
    let padding: CGFloat
    let spacing: CGFloat
    let columns: [[ShelfGalleryLayout.Tile]]

    fileprivate init(listing: LibraryGalleryListing, ratios: [String: CGFloat],
      videoRatios: [String: CGFloat], size: Size) {
      self.owner = listing
      self.ratios = ratios
      self.size = size
      let aspects = listing.aspects(using: ratios, videoRatios: videoRatios)
      // Keep the time badge and hover caption in separate rows even for
      // panoramic movies. The poster still fits the entire original frame.
      let minimumVideoHeight = VideoPosterBadgeLayout.minimumHeight(captionHeight: size.captionHeight)
      func minimumHeight(_ index: Int) -> CGFloat { listing.kinds[index] == .videos ? minimumVideoHeight : 0 }
      let layout: ShelfGalleryLayout.Plan
      switch size {
      case .island(let width):
        padding = 0
        spacing = ShelfGalleryLayout.defaultSpacing
        layout = ShelfGalleryLayout.plan(width: width, aspectRatios: aspects, minimumMediaHeight: minimumHeight)
      case .window(let viewport, let preferred):
        padding = LibraryGallerySizing.padding
        spacing = LibraryGallerySizing.spacing
        layout = LibraryGallerySizing(viewport: viewport).layout(aspects, preferred: preferred,
          minimumMediaHeight: minimumHeight)
      }
      plan = layout
      columns = layout.columns.indices.map { layout.tiles(in: $0, items: listing.visible) }
    }
  }

  @MainActor final class Cache: ObservableObject {
    private var last: (input: Input, listing: LibraryGalleryListing)? {
      didSet {
        retainedInput = nil
        if !videoRatios.isEmpty, let last, oldValue?.input.items != last.input.items {
          videoRatios = videoRatios.filter { last.listing.videoFiles.contains($0.key) }
        }
      }
    }
    private var requested: Input?
    private var retainedInput: Input?
    private var placeholder: (input: Input, listing: LibraryGalleryListing)?
    private var importSnapshot: (input: Input, checked: Input, refresh: ContinuousClock.Instant)?
    private var grid: Grid?
    // While narrowing a large window by tag, keep just its unfiltered view.
    // Switching tags must start from that view, never from a narrower result.
    private var beforeTag: (input: Input, listing: LibraryGalleryListing, grid: Grid?)?
    private var videoRatios: [String: CGFloat] = [:]

    /// Use the poster that the visible cell needed anyway. Scrolling through
    /// photos must never open every movie in a large library to plan the grid.
    func recordVideoAspect(_ ratio: CGFloat, filename: String?) {
      guard let filename, ratio.isFinite, ratio > 0,
        last?.listing.videoFiles.contains(filename) == true,
        videoRatios[filename] != ratio
      else { return }
      objectWillChange.send()
      videoRatios[filename] = ratio
      grid = nil
      beforeTag?.grid = nil
    }

    func grid(for listing: LibraryGalleryListing, ratios: [String: CGFloat], size: Grid.Size) -> Grid {
      if let grid, grid.owner === listing, grid.size == size, grid.ratios == ratios { return grid }
      let next = Grid(listing: listing, ratios: ratios, videoRatios: videoRatios, size: size)
      grid = next
      return next
    }

    /// Keep a query alive while a large local import publishes one file
    /// after another. Refresh in short groups, or immediately on navigation,
    /// an edit, a deletion or the end of the queue.
    func inputForDisplay(_ input: Input, importing: Bool,
      now: ContinuousClock.Instant = .now) -> Input {
      guard importing, input.items.count >= Input.largeCount else {
        importSnapshot = nil
        return input
      }
      if let batch = importSnapshot,
        now < batch.refresh || (batch.input.needsBackgroundWork && last?.input != batch.input),
        input.presentation == batch.input.presentation, input.search == batch.input.search,
        input.revision == batch.input.revision, input.tags == batch.input.tags,
        input.descriptions == batch.input.descriptions,
        input == batch.checked || input.canDisplayResults(from: batch.input)
      {
        importSnapshot?.checked = input
        return batch.input
      }
      importSnapshot = (input, input, now.advanced(by: .milliseconds(300)))
      return input
    }

    func display(for input: Input) -> Display {
      requested = input
      if let last, last.input == input {
        placeholder = nil
        return Display(listing: last.listing, pending: false)
      }
      if let listing = updateTagFilter(input) {
        placeholder = nil
        last = (input, listing)
        return Display(listing: listing, pending: false)
      }
      let background = input.needsBackgroundWork
      if let last {
        // Rebuilding all categories and the ordered list of IDs on every
        // insertion can stall a large open gallery even with no search.
        let incremental = input.items.count >= Input.largeCount && input.items.count > last.input.items.count
          && input.presentation == last.input.presentation && input.search == last.input.search
          && !last.listing.visible.isEmpty
        if (background || incremental),
          retainedInput == input || input.canDisplayResults(from: last.input)
        {
          retainedInput = input
          placeholder = nil
          return Display(listing: last.listing, pending: true)
        }
      }
      if !background {
        placeholder = nil
        return Display(listing: listing(for: input), pending: false)
      }
      if let placeholder, input.canDisplayResults(from: placeholder.input),
        input.tags == placeholder.input.tags, input.descriptions == placeholder.input.descriptions,
        input.revision == placeholder.input.revision
      {
        return Display(listing: placeholder.listing, pending: true)
      }
      let empty = LibraryGalleryListing(input, tagOptions: options(for: input), countsOnly: true)
      placeholder = (input, empty)
      return Display(listing: empty, pending: true)
    }

    private func updateTagFilter(_ input: Input) -> LibraryGalleryListing? {
      guard input.items.count >= Input.largeCount,
        case .window(let section, let order, let tag) = input.presentation,
        section.supportsTagFiltering else { beforeTag = nil; return nil }
      guard let tag else {
        defer { beforeTag = nil }
        guard let original = beforeTag, original.input == input else { return nil }
        grid = original.grid
        return original.listing
      }
      if beforeTag == nil, let last, last.input.presentation == .window(section, order) {
        beforeTag = (last.input, last.listing, grid?.owner === last.listing ? grid : nil)
      }
      // A negative query also needs the excluded rows to calculate Undo.
      // Folder changes and metadata edits must use the regular listing path.
      guard let original = beforeTag,
        original.listing.query.exclusions.isEmpty,
        original.input.presentation == .window(section, order), original.input.search == input.search,
        original.input.revision == input.revision, original.input.pinnedIDs == input.pinnedIDs,
        original.input.assignments == input.assignments, original.input.items == input.items,
        original.listing.query.isEmpty ||
          (original.input.tags == input.tags && original.input.descriptions == input.descriptions)
      else { beforeTag = nil; return nil }
      return LibraryGalleryListing(original.listing, input: input, filtering: tag)
    }

    /// Called from a SwiftUI task keyed by the entire input. New keystrokes,
    /// a different folder and metadata updates must all supersede older work.
    func resolve(_ input: Input) async {
      guard requested == input, last?.input != input else { return }
      if !input.search.isEmpty {
        do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
      }
      guard !Task.isCancelled, requested == input else { return }
      let options = options(for: input)
      let task = Task.detached(priority: .userInitiated) {
        LibraryGalleryListing(input, tagOptions: options, cancellable: true)
      }
      let result = await withTaskCancellationHandler {
        await task.value
      } onCancel: { task.cancel() }
      guard !Task.isCancelled, requested == input else { return }
      objectWillChange.send()
      last = (input, result)
      placeholder = nil
    }

    func listing(for input: Input) -> LibraryGalleryListing {
      if let last, last.input == input { return last.listing }
      beforeTag = nil
      let listing = LibraryGalleryListing(input, tagOptions: options(for: input))
      last = (input, listing)
      return listing
    }

    private func options(for input: Input) -> [String] {
      guard case .island(let category, _) = input.presentation else { return [] }
      // Text searches and the selected tag narrow the grid, never the menu itself.
      if let last, case .island(category, _) = last.input.presentation,
        last.input.items == input.items, last.input.tags == input.tags
      {
        return last.listing.tagOptions
      }
      return category.availableTags(in: input.items, byID: input.tags)
    }
  }

  let counts: [ShelfGalleryCategory: Int]
  let scope: Scope
  let query: ShelfGalleryQuery
  var results: Results { Results(scope: scope, ids: visibleIDs) }
  let folderCounts: [UUID: Int]
  let pinnedCount: Int
  let onlineCount: Int
  let visible: [ShelfItem]
  let visibleIDs: [UUID]
  let excludedResults: ExcludedResults?
  let aspectRequest: GalleryAspectRequest
  let tagOptions: [String]
  let activeTag: String?
  let incompleteImages: [UUID]
  private let kinds: [ShelfGalleryCategory]
  private let videoFiles: Set<String>

  /// A single exact tag intersects already sorted, visible rows. Reuse all
  /// other immutable data, including the image metadata request.
  private init(_ source: LibraryGalleryListing, input: Input, filtering tag: String) {
    scope = Scope(presentation: input.presentation, query: source.scope.query)
    query = source.query
    activeTag = tag
    counts = source.counts
    folderCounts = source.folderCounts
    pinnedCount = source.pinnedCount
    onlineCount = source.onlineCount
    videoFiles = source.videoFiles
    aspectRequest = source.aspectRequest
    incompleteImages = source.incompleteImages
    tagOptions = source.tagOptions
    excludedResults = nil
    var items: [ShelfItem] = []
    var ids: [UUID] = []
    var categories: [ShelfGalleryCategory] = []
    for index in source.visible.indices where source.kinds[index].supportsTags {
      let id = source.visibleIDs[index]
      guard input.tags[id]?.contains(tag) == true else { continue }
      ids.append(id)
      items.append(source.visible[index])
      categories.append(source.kinds[index])
    }
    visible = items
    visibleIDs = ids
    kinds = categories
  }

  private init(
    _ input: Input, tagOptions: [String], countsOnly: Bool = false, cancellable: Bool = false
  ) {
    self.tagOptions = tagOptions
    scope = Scope(presentation: input.presentation,
      query: input.search.trimmingCharacters(in: .whitespacesAndNewlines))
    let section: Section
    switch input.presentation {
    case .window(let selected, _, let tag):
      section = selected
      activeTag = selected.supportsTagFiltering ? tag : nil
    case .island(let category, let tag):
      section = .category(category)
      activeTag = tag.flatMap { tagOptions.contains($0) ? $0 : nil }
    }
    var counts: [ShelfGalleryCategory: Int] = [:]
    var folderCounts: [UUID: Int] = [:]
    var pinnedCount = 0
    var onlineCount = 0
    var images: [ShelfItem] = []
    var movies = Set<String>()
    var matches: [(item: ShelfItem, kind: ShelfGalleryCategory)] = []
    var excluded = 0
    query = ShelfGalleryQuery(countsOnly ? "" : input.search)
    for item in input.items {
      if cancellable && Task.isCancelled { break }
      let kind = ShelfGalleryCategory.kind(of: item)
      guard kind.isVisible else { continue }
      counts[kind, default: 0] += 1
      if kind == .images { images.append(item) }
      if kind == .videos, let filename = item.filename { movies.insert(filename) }
      let folder = input.assignments[item.id]
      if let folder { folderCounts[folder, default: 0] += 1 }
      let pinned = input.pinnedIDs.contains(item.id)
      if pinned { pinnedCount += 1 }
      if item.onlineImage != nil { onlineCount += 1 }
      if countsOnly { continue }
      guard section.contains(kind, folder: folder, pinned: pinned, online: item.onlineImage != nil)
      else { continue }
      if query.isEmpty && activeTag == nil {
        matches.append((item, kind))
        continue
      }
      switch ShelfGalleryCategory.all.match(
        item, query: query, imageTags: input.tags[item.id] ?? [],
        imageDescription: input.descriptions[item.id], requiredTag: activeTag, kind: kind)
      {
      case .visible: matches.append((item, kind))
      case .excluded: excluded += 1
      case .unrelated: break
      }
    }
    switch input.presentation {
    case .window(_, let order, _):
      if !cancellable || !Task.isCancelled { matches.sort { order.precedes($0.item, $1.item) } }
      incompleteImages = []
    case .island:
      // The island keeps the shelf's storage order. Batch completion covers all images.
      incompleteImages = images.compactMap {
        input.tags[$0.id] == nil || input.descriptions[$0.id] == nil ? $0.id : nil
      }
    }
    self.counts = counts
    videoFiles = movies
    self.folderCounts = folderCounts
    self.pinnedCount = pinnedCount
    self.onlineCount = onlineCount
    excludedResults = ExcludedResults(search: scope.query, query: query, count: excluded, tag: activeTag)
    visible = matches.map(\.item)
    visibleIDs = matches.map(\.item.id)
    kinds = matches.map(\.kind)
    aspectRequest = GalleryAspectRequest(images: images, revision: input.revision)
  }

  func aspects(using ratios: [String: CGFloat], videoRatios: [String: CGFloat] = [:]) -> [CGFloat?] {
    visible.indices.map { index in
      switch kinds[index] {
      case .images: visible[index].filename.flatMap { ratios[$0] } ?? 1
      case .videos: visible[index].filename.flatMap { videoRatios[$0] } ?? 16.0 / 9
      default: nil
      }
    }
  }
}
