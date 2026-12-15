import Foundation
import IslandCore

/// Both galleries observe several models. A clipboard update, a selection
/// change or a resize shouldn't re-sort the library or run the current search again.
final class LibraryGalleryListing {
  enum Section: Hashable {
    case category(ShelfGalleryCategory), pinned, folder(UUID)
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

  enum Presentation: Equatable {
    case window(Section, Order)
    case island(ShelfGalleryCategory, requiredTag: String?)
  }

  struct Input: Equatable {
    let items: [ShelfItem]
    let pinnedIDs: Set<UUID>
    let assignments: [UUID: UUID]
    let presentation: Presentation
    let search: String
    let tags: [UUID: [String]]
    let descriptions: [UUID: String]
    let revision: UInt64
  }

  @MainActor final class Cache {
    private var last: (input: Input, listing: LibraryGalleryListing)?

    func listing(for input: Input) -> LibraryGalleryListing {
      if let last, last.input == input { return last.listing }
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
  let folderCounts: [UUID: Int]
  let pinnedCount: Int
  let visible: [ShelfItem]
  let visibleIDs: [UUID]
  let aspectRequest: GalleryAspectRequest
  let tagOptions: [String]
  let activeTag: String?
  let incompleteImages: [UUID]
  private let kinds: [ShelfGalleryCategory]

  private init(_ input: Input, tagOptions: [String]) {
    self.tagOptions = tagOptions
    let section: Section
    switch input.presentation {
    case .window(let selected, _):
      section = selected
      activeTag = nil
    case .island(let category, let tag):
      section = .category(category)
      activeTag = tag.flatMap { tagOptions.contains($0) ? $0 : nil }
    }
    var counts: [ShelfGalleryCategory: Int] = [:]
    var folderCounts: [UUID: Int] = [:]
    var pinnedCount = 0
    var images: [ShelfItem] = []
    var matches: [(item: ShelfItem, kind: ShelfGalleryCategory)] = []
    let query = ShelfGalleryQuery(input.search)
    for item in input.items {
      let kind = ShelfGalleryCategory.kind(of: item)
      guard kind.isVisible else { continue }
      counts[kind, default: 0] += 1
      if kind == .images { images.append(item) }
      let folder = input.assignments[item.id]
      if let folder { folderCounts[folder, default: 0] += 1 }
      let pinned = input.pinnedIDs.contains(item.id)
      if pinned { pinnedCount += 1 }
      switch section {
      case .category(let category) where category != .all && category != kind: continue
      case .folder(let id) where folder != id: continue
      case .pinned where !pinned: continue
      default: break
      }
      if (query.text.isEmpty && activeTag == nil) || ShelfGalleryCategory.all.matches(
        item, query: query, imageTags: input.tags[item.id] ?? [],
        imageDescription: input.descriptions[item.id], requiredTag: activeTag)
      {
        matches.append((item, kind))
      }
    }
    switch input.presentation {
    case .window(_, let order):
      matches.sort { order.precedes($0.item, $1.item) }
      incompleteImages = []
    case .island:
      // The island keeps the shelf's storage order. Batch completion covers all images.
      incompleteImages = images.compactMap {
        input.tags[$0.id] == nil || input.descriptions[$0.id] == nil ? $0.id : nil
      }
    }
    self.counts = counts
    self.folderCounts = folderCounts
    self.pinnedCount = pinnedCount
    visible = matches.map(\.item)
    visibleIDs = matches.map(\.item.id)
    kinds = matches.map(\.kind)
    aspectRequest = GalleryAspectRequest(images: images, revision: input.revision)
  }

  func aspects(using ratios: [String: CGFloat]) -> [CGFloat?] {
    visible.indices.map { index in
      switch kinds[index] {
      case .images: visible[index].filename.flatMap { ratios[$0] } ?? 1
      case .videos: 16.0 / 9
      default: nil
      }
    }
  }
}
