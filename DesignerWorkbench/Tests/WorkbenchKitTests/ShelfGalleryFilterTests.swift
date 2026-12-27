import IslandCore
import SwiftUI
import XCTest

@testable import WorkbenchKit

final class ShelfGalleryFilterTests: XCTestCase {
  @MainActor func testOriginalNameRemainsSearchableAlongsideDetailsAfterAutomaticRenaming() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let book = root.appendingPathComponent("Orbit.png")
    try TestRaster.writePNG(to: book)
    let movie = root.appendingPathComponent("Tide.mov")
    try await TestVideo.write(to: movie)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let first = try store.importCopy(from: book, imageOrigin: .file).item
    let second = try store.importCopy(from: movie).item
    try store.applyImageContentTitles([first.id: "黄绿色几何图案"], replacingExisting: true)
    try store.applyVideoContentTitle("海岸的清晨", to: second)
    let renamed = try XCTUnwrap(store.item(withID: first.id))
    let clip = try XCTUnwrap(store.item(withID: second.id))
    XCTAssertTrue(ShelfGalleryCategory.images.matches(renamed, query: "Orbit 书籍 封面", imageTags: ["书籍"],
      legacyDescription: "黄绿色封面"))
    XCTAssertTrue(ShelfGalleryCategory.videos.matches(clip, query: "Tide 海浪 视频", imageTags: ["海浪"],
      legacyDescription: "清晨的礁石"))
    XCTAssertFalse(ShelfGalleryCategory.images.matches(renamed, query: "Tide 封面",
      legacyDescription: "黄绿色封面"))
    XCTAssertEqual(ShelfGalleryQuery("Orbit 封面").matchingOriginalName(renamed,
      tags: ["书籍"], description: "黄绿色封面"), "Orbit.png")
    XCTAssertNil(ShelfGalleryQuery("Orbit 封面").matchingOriginalName(renamed,
      tags: ["Orbit"], description: "黄绿色封面"))
    XCTAssertNil(ShelfGalleryQuery("").matchingOriginalName(renamed, tags: [], description: nil))
    XCTAssertEqual(ShelfGalleryQuery("Tide 海浪").matchingOriginalName(clip,
      tags: ["海浪"], description: "清晨的礁石"), "Tide.mov")
  }

  func testMatchHighlightsRespectGraphemesRepeatedTermsAndOriginalText() throws {
    let subject = "🌊 海浪与书籍 • Café • 海浪 • CAFE\u{301}。"
    let query = ShelfGalleryQuery("海浪 cafe，不要人像")
    let highlighted = try XCTUnwrap(query.highlighted(subject))
    let spans = highlighted.runs.compactMap { run -> String? in
      guard run.backgroundColor != nil else { return nil }
      return String(highlighted.characters[run.range])
    }
    XCTAssertEqual(spans, ["海浪", "Café", "海浪", "CAFE\u{301}"])
    XCTAssertEqual(Array(String(highlighted.characters).utf8), Array(subject.utf8))
    XCTAssertTrue(query.highlights("航拍海浪"))
    XCTAssertFalse(query.highlights("人像"))
    XCTAssertNil(query.highlighted("只有人像"))
    XCTAssertNil(ShelfGalleryQuery("").highlighted(subject))
    XCTAssertNil(query.highlighted(String(repeating: subject, count: 3_000)))
  }

  func testExclusionWithoutSearchSubjectNeverRevealsEveryItem() {
    let item = ShelfItem(title: "海报.jpg", filename: "poster.jpg")
    for text in ["不要人像", "排除人像、街景", "without a portrait"] {
      let query = ShelfGalleryQuery(text)
      XCTAssertTrue(query.needsSubject)
      XCTAssertFalse(query.isEmpty)
      XCTAssertFalse(ShelfGalleryCategory.all.matches(item, query: text, imageTags: ["海报"]))
    }
  }

  @MainActor func testWindowTagUsesExactSavedTagsAndIntersectsFolderTextOrPins() {
    let folder = UUID()
    let a = ShelfItem(title: "蓝天", filename: "a.jpg")
    let b = ShelfItem(title: "人像", filename: "b.jpg")
    let c = ShelfItem(title: "蓝天人像", filename: "c.mov")
    let note = ShelfItem(title: "人像", text: "蓝天")
    let cache = LibraryGalleryListing.Cache()
    func listing(_ section: LibraryGalleryListing.Section, _ tag: String?, _ search: String) -> LibraryGalleryListing {
      cache.listing(for: .init(items: [a,b,c,note], pinnedIDs: [a.id,b.id],
        assignments: [a.id: folder, b.id: folder, note.id: folder],
        presentation: .window(section, .name, requiredTag: tag), search: search,
        tags: [a.id: ["人像", "时尚"], b.id: ["人像摄影"], c.id: ["人像"], note.id: ["人像"]],
        descriptions: [b.id: "蓝天与人像摄影"], revision: 0))
    }
    let filtered = listing(.folder(folder), "人像", "蓝天")
    XCTAssertEqual(filtered.activeTag, "人像")
    XCTAssertEqual(filtered.scope.query, "蓝天")
    XCTAssertEqual(filtered.visibleIDs, [a.id])
    XCTAssertEqual(filtered.folderCounts[folder], 3)
    XCTAssertEqual(filtered.counts[.images], 2)
    XCTAssertEqual(filtered.pinnedCount, 2)
    XCTAssertEqual(Set(listing(.category(.all), "人像", "蓝天").visibleIDs), [a.id,c.id])
    XCTAssertEqual(listing(.pinned, "人像", "").visibleIDs, [a.id])
    XCTAssertEqual(listing(.category(.videos), "人像", "").visibleIDs, [c.id])
    XCTAssertEqual(listing(.category(.notes), "人像", "").visibleIDs, [note.id])
    XCTAssertEqual(listing(.folder(folder), "时尚", "海浪").visibleIDs, [])
    XCTAssertEqual(listing(.folder(folder), "人像摄影", "蓝天").visibleIDs, [b.id])
    XCTAssertEqual(Set(listing(.folder(folder), nil, "蓝天").visibleIDs), [a.id,b.id,note.id])
  }

  @MainActor func testTagActsAsSubjectForExclusionsWithoutChangingTheTypedQuery() throws {
    let person = ShelfItem(title: "人像", filename: "portrait.png")
    let poster = ShelfItem(title: "海报", filename: "poster.png")
    let other = ShelfItem(title: "人像", filename: "other.png")
    let cache = LibraryGalleryListing.Cache()
    func list(_ presentation: LibraryGalleryListing.Presentation, _ text: String) -> LibraryGalleryListing {
      cache.listing(for: .init(items: [person,poster,other], pinnedIDs: [], assignments: [:],
        presentation: presentation, search: text, tags: [person.id: ["暖色"], poster.id: ["暖色"]],
        descriptions: [:], revision: 0))
    }
    let query = "不要人像"
    for scope in [LibraryGalleryListing.Presentation.window(.category(.images), .newest, requiredTag: "暖色"),
        .island(.all, requiredTag: "暖色")] {
      let found = list(scope, query)
      XCTAssertEqual(found.visibleIDs, [poster.id])
      let removed = try XCTUnwrap(found.excludedResults)
      XCTAssertEqual(removed.tag, "暖色")
      XCTAssertEqual(removed.count, 1)
      XCTAssertNil(removed.restoredQuery(for: "不要海报"))
      let restored = try XCTUnwrap(removed.restoredQuery(for: query))
      XCTAssertTrue(restored.isEmpty)
      XCTAssertEqual(Set(list(scope, restored).visibleIDs), [person.id,poster.id])
      XCTAssertEqual(list(scope, "不要人像和海报").excludedResults?.count, 2)
    }
    let missing = list(.window(.category(.all), .newest), query)
    XCTAssertTrue(missing.visible.isEmpty)
    XCTAssertTrue(missing.query.needsSubject)
    XCTAssertNil(missing.excludedResults)
  }

  @MainActor func testTagSwitchIntersectsTheOriginalGridAndReturnsToItWithoutRebuilding() {
    typealias Listing = LibraryGalleryListing
    let cache = Listing.Cache()
    let rows = (0..<410).map { ShelfItem(title: "模特 \($0)", filename: "\($0).png") }
    let video = ShelfItem(title: "走秀", filename: "01.mov")
    let note = ShelfItem(title: "札记", text: "笔记")
    let items = rows + [video,note]
    let tags = [rows[0].id: ["人像","蓝天"], rows[9].id: ["蓝天"], video.id: ["人像"], note.id: ["人像"]]
    let size = Listing.Grid.Size.window(viewport: 620, preferred: 174)
    func input(_ tag: String?) -> Listing.Input {
      .init(items: items, pinnedIDs: [rows[0].id], assignments: [:],
        presentation: .window(.category(.all), .newest, requiredTag: tag),
        search: "", tags: tag == nil ? [:] : tags, descriptions: [:], revision: 0)
    }
    let initial = cache.display(for: input(nil)).listing
    let first = cache.grid(for: initial, ratios: [:], size: size)
    for tag in ["人像","蓝天","其他","人像"] {
      let request = input(tag)
      let filtered = cache.display(for: request)
      let expected = Listing.Cache().listing(for: request)
      XCTAssertFalse(filtered.pending)
      XCTAssertEqual(filtered.listing.visible, expected.visible)
      XCTAssertEqual(filtered.listing.results, expected.results)
      XCTAssertEqual(filtered.listing.counts, initial.counts)
      XCTAssertEqual(filtered.listing.aspectRequest, initial.aspectRequest)
      let grid = cache.grid(for: filtered.listing, ratios: [:], size: size)
      XCTAssertTrue(grid.columns.joined().allSatisfy { filtered.listing.visibleIDs[$0.index] == $0.id })
    }
    let restored = cache.display(for: input(nil))
    XCTAssertTrue(restored.listing === initial)
    XCTAssertTrue(cache.grid(for: restored.listing, ratios: [:], size: size) === first)
    _ = cache.display(for: input("人像"))
    cache.recordVideoAspect(0.75, filename: video.filename)
    let updated = cache.display(for: input(nil)).listing
    XCTAssertFalse(cache.grid(for: updated, ratios: [:], size: size) === first)
  }

  @MainActor func testRestoringAfterTagSelectionChecksEveryPartOfThePreviousView() {
    typealias Listing = LibraryGalleryListing
    let rows = (0..<401).map { ShelfItem(title: "参考 \($0)", filename: "\($0).png") }
    let folder = UUID(), tags = [rows[0].id: ["海边"]]
    func input(_ tag: String? = nil, _ updated: [ShelfItem]? = nil, folderOnly: Bool = false,
      moved: Bool = false, pinned: Bool = false, revision: UInt64 = 0, oldest: Bool = false) -> Listing.Input {
      .init(items: updated ?? rows, pinnedIDs: pinned ? [rows[0].id] : [],
        assignments: moved ? [rows[0].id: folder] : [:],
        presentation: .window(folderOnly ? .folder(folder) : .category(.all),
          oldest ? .oldest : .newest, requiredTag: tag),
        search: "", tags: tag == nil ? [:] : tags, descriptions: [:], revision: revision)
    }
    var changed = rows
    changed[0] = ShelfItem(id: rows[0].id, title: "改名", filename: "0.png")
    for request in [input(nil, Array(rows.dropFirst())), input(nil, changed), input(folderOnly: true),
      input(moved: true), input(pinned: true), input(revision: 1), input(oldest: true)] {
      let cache = Listing.Cache()
      let initial = cache.display(for: input()).listing
      XCTAssertEqual(cache.display(for: input("海边")).listing.visibleIDs, [rows[0].id])
      let restored = cache.display(for: request).listing
      let expected = Listing.Cache().listing(for: request)
      XCTAssertFalse(restored === initial)
      XCTAssertEqual(restored.visible, expected.visible)
      XCTAssertEqual(restored.folderCounts, expected.folderCounts)
      XCTAssertEqual(restored.pinnedCount, expected.pinnedCount)
      XCTAssertEqual(restored.aspectRequest, expected.aspectRequest)
    }
  }

  @MainActor func testLargeTagIntersectionUsesNewMetadataAndDoesNotLoseExclusionCounts() async {
    typealias Listing = LibraryGalleryListing
    let rows = (0..<301).map { ShelfItem(title: "封面 \($0)", filename: "\($0).png") }
    func input(_ tag: String?, _ text: String, _ first: Int) -> Listing.Input {
      .init(items: rows, pinnedIDs: [], assignments: [:], presentation: .window(.category(.all), .name, requiredTag: tag),
        search: text, tags: [rows[first].id: ["插画","天空"], rows[8].id: ["插画","人像"]],
        descriptions: [rows[first].id: "云层"], revision: 0)
    }
    let cache = Listing.Cache()
    _ = cache.listing(for: input(nil,"云层",0))
    XCTAssertEqual(cache.display(for: input("插画","云层",0)).listing.visibleIDs, [rows[0].id])
    let changed = input("插画","云层",1)
    XCTAssertTrue(cache.display(for: changed).listing.visible.isEmpty)
    await cache.resolve(changed)
    XCTAssertEqual(cache.display(for: changed).listing.visibleIDs, [rows[1].id])
    _ = cache.listing(for: input(nil,"封面，不要人像",1))
    let excluded = input("插画","封面，不要人像",1)
    XCTAssertTrue(cache.display(for: excluded).pending)
    await cache.resolve(excluded)
    let narrowed = cache.display(for: excluded).listing
    XCTAssertEqual(narrowed.visibleIDs, [rows[1].id])
    XCTAssertEqual(narrowed.excludedResults?.count, 1)
  }

  @MainActor func testLargeTagSwitchAndTagEditsNeverRetainAnUnrelatedGrid() async {
    let items = (0..<400).map { ShelfItem(title: "图 \($0)", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    func input(_ tag: String, moved: Bool = false) -> LibraryGalleryListing.Input {
      .init(items: items, pinnedIDs: [], assignments: [:],
        presentation: .window(.category(.all), .newest, requiredTag: tag), search: "",
        tags: [items[0].id: ["蓝天"], items[moved ? 2 : 1].id: ["人像"]], descriptions: [:], revision: 0)
    }
    let first = input("蓝天"), second = input("人像"), edited = input("人像", moved: true)
    for (index, value) in [first,second,edited].enumerated() {
      let display = cache.display(for: value)
      XCTAssertTrue(display.pending)
      XCTAssertTrue(display.listing.visibleIDs.isEmpty)
      await cache.resolve(value)
      XCTAssertEqual(cache.display(for: value).listing.visibleIDs, [items[index].id])
    }
  }

  func testRevealAfterRenameKeepsOnlyASectionThatStillContainsTheItem() {
    typealias Section = LibraryGalleryListing.Section
    let folder = UUID()
    for section in [Section.category(.images), .category(.all), .pinned, .online, .folder(folder)] {
      XCTAssertTrue(section.contains(.images, folder: folder, pinned: true, online: true))
      XCTAssertFalse(section.contains(.links, folder: folder, pinned: true, online: true))
    }
    for section in [Section.category(.images), .pinned, .online, .folder(folder)] {
      XCTAssertFalse(section.contains(.videos, folder: UUID(), pinned: false, online: false))
    }
    XCTAssertTrue(Section.category(.videos).contains(.videos, folder: nil, pinned: false, online: false))
    XCTAssertFalse(Section.folder(folder).contains(.images, folder: nil, pinned: false, online: true))
  }

  func testNeighbourSelectionDuringMoveRemovalOrBatchEdits() {
    let scope = LibraryGalleryListing.Scope(presentation: .window(.pinned, .newest), query: "")
    let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
    let old = LibraryGalleryListing.Results(scope: scope, ids: [a, b, c, d])
    func next(_ ids: [UUID], selected: UUID) -> UUID? {
      LibraryGalleryListing.Results(scope: scope, ids: ids).selection(after: old, current: selected)
    }
    XCTAssertEqual(next([e, a, c, d], selected: b), c)
    XCTAssertEqual(next([b, d], selected: a), b)
    XCTAssertEqual(next([a, b], selected: d), b)
    XCTAssertEqual(next([d, a, b, c], selected: c), c)
    XCTAssertEqual(next([d, b, e], selected: e), e)
    XCTAssertEqual(next([e], selected: c), e)
    XCTAssertNil(next([], selected: a))
  }

  func testNewResultsStartAtFirstMatchWhileExplicitCopiesRemainSelected() {
    let a = UUID(), b = UUID(), copy = UUID()
    let old = LibraryGalleryListing.Results(scope: .init(
      presentation: .window(.category(.all), .newest), query: ""), ids: [a, b])
    let scopes: [LibraryGalleryListing.Scope] = [
      .init(presentation: .window(.category(.all), .newest), query: "蓝天"),
      .init(presentation: .window(.category(.all), .name), query: ""),
      .init(presentation: .window(.folder(UUID()), .newest), query: ""),
      .init(presentation: .window(.category(.images), .newest), query: "")
    ]
    for scope in scopes {
      let result = LibraryGalleryListing.Results(scope: scope, ids: [a, b, copy])
      XCTAssertEqual(result.selection(after: old, current: b), a)
      XCTAssertEqual(result.selection(after: old, current: copy), copy)
    }
  }

  func testSortingAnActiveGridKeepsItsSelectionOnlyInTheRequestedResults() {
    let a = UUID(), b = UUID(), folder = UUID()
    let section = LibraryGalleryListing.Section.folder(folder)
    let old = LibraryGalleryListing.Results(scope: .init(
      presentation: .window(section, .newest, requiredTag: "摄影"), query: "蓝色"), ids: [a, b])
    let scope = LibraryGalleryListing.Scope(
      presentation: .window(section, .oldest, requiredTag: "摄影"), query: "蓝色")
    let intent = LibraryGalleryListing.Destination(action: .reordered(a), scope: scope)
    let sorted = LibraryGalleryListing.Results(scope: scope, ids: [b, a])
    XCTAssertEqual(sorted.selection(after: old, current: a, destination: intent), a)
    XCTAssertEqual(sorted.selection(after: old, current: a), b)
    let removed = LibraryGalleryListing.Results(scope: scope, ids: [b])
    XCTAssertEqual(removed.selection(after: old, current: a, destination: intent), b)
    for other in [
      LibraryGalleryListing.Scope(presentation: .window(section, .oldest), query: "蓝色"),
      .init(presentation: scope.presentation, query: "红色"),
      .init(presentation: .window(.category(.images), .oldest, requiredTag: "摄影"), query: "蓝色"),
    ] {
      let next = LibraryGalleryListing.Results(scope: other, ids: [b, a])
      XCTAssertEqual(next.selection(after: old, current: a, destination: intent), b)
    }
  }

  func testSavingAReplacementKeepsItsIdentityEvenAfterClearingSearch() {
    let first = UUID(), existing = UUID()
    let order = LibraryGalleryListing.Presentation.window(.category(.images), .oldest)
    let previous = LibraryGalleryListing.Results(scope: .init(presentation: order, query: "海报"), ids: [existing])
    let destination = LibraryGalleryListing.Scope(presentation: order, query: "")
    let saved = LibraryGalleryListing.Destination(action: .saved(existing), scope: destination)
    let result = LibraryGalleryListing.Results(scope: destination, ids: [first, existing])
    XCTAssertEqual(result.selection(after: previous, current: existing, destination: saved), existing)
    XCTAssertEqual(result.selection(after: previous, current: existing,
      destination: .init(action: .searchResults, scope: destination)), first)
    XCTAssertEqual(result.selection(after: previous, current: existing), first)
    let filtered = LibraryGalleryListing.Results(scope: .init(presentation: order, query: "红色"), ids: result.ids)
    XCTAssertEqual(filtered.selection(after: previous, current: existing, destination: saved), first)
    let removed = LibraryGalleryListing.Results(scope: destination, ids: [first])
    XCTAssertEqual(removed.selection(after: previous, current: existing, destination: saved), first)
  }

  @MainActor func testUndoExclusionsOnlyCountsRecoverableMatchesInEachScope() throws {
    let a = ShelfItem(title: "红色人像海报", filename: "a.jpg")
    let b = ShelfItem(title: "夕阳", filename: "b.jpg")
    let c = ShelfItem(title: "蓝色海报", filename: "c.jpg")
    let d = ShelfItem(title: "红色海报", filename: "d.mov")
    let e = ShelfItem(title: "窗户", filename: "e.jpg")
    let folder = UUID()
    let search = "红色，不要人像和海报"
    let cache = LibraryGalleryListing.Cache()
    func inspect(_ presentation: LibraryGalleryListing.Presentation, _ query: String) -> LibraryGalleryListing {
      cache.listing(for: .init(items: [a,b,c,d,e], pinnedIDs: [b.id,e.id], assignments: [a.id: folder, c.id: folder],
        presentation: presentation, search: query, tags: [b.id: ["红色", "旅行"], a.id: ["旅行"]],
        descriptions: [e.id: "红色人像"], revision: 0))
    }
    for (scope, visible, excluded) in [
      (LibraryGalleryListing.Presentation.window(.category(.all), .newest), 1, 3),
      (.window(.category(.images), .name), 1, 2),
      (.window(.category(.videos), .oldest), 0, 1),
      (.window(.folder(folder), .newest), 0, 1),
      (.window(.pinned, .newest), 1, 1),
      (.island(.all, requiredTag: "旅行"), 1, 1),
    ] {
      let filtered = inspect(scope, search)
      let removed = try XCTUnwrap(filtered.excludedResults)
      XCTAssertEqual(filtered.visible.count, visible)
      XCTAssertEqual(removed.count, excluded)
      XCTAssertEqual(removed.terms, ["人像", "海报"])
      XCTAssertNil(removed.restoredQuery(for: "蓝色，不要人像和海报"))
      let restored = try XCTUnwrap(removed.restoredQuery(for: "  " + search + "  "))
      XCTAssertEqual(restored, "红色")
      let all = inspect(scope, restored)
      XCTAssertEqual(all.visible.count, visible + excluded)
      XCTAssertTrue(Set(filtered.visibleIDs).isSubset(of: all.visibleIDs))
      XCTAssertNil(all.excludedResults)
      let exclusionOnly = inspect(scope, "不要人像")
      if filtered.activeTag == "旅行" {
        XCTAssertEqual(exclusionOnly.visibleIDs, [b.id])
        XCTAssertEqual(exclusionOnly.excludedResults?.count, 1)
      } else {
        XCTAssertNil(exclusionOnly.excludedResults)
        XCTAssertTrue(exclusionOnly.visible.isEmpty)
      }
      for request in ["橙色，不要人像", "红色，不要建筑", ""] {
        XCTAssertNil(inspect(scope, request).excludedResults)
      }
    }
  }

  @MainActor func testLargeSearchOnlyPublishesTheCurrentQueryAndClearsImmediately() async {
    let images = (0..<350).map { ShelfItem(title: "参考\($0)", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    func input(_ term: String) -> LibraryGalleryListing.Input {
      .init(items: images, pinnedIDs: [], assignments: [:], presentation: .window(.category(.all), .newest),
        search: term, tags: [images[0].id: ["海报"], images[1].id: ["风景"]], descriptions: [:], revision: 0)
    }
    let initial = cache.display(for: input(""))
    XCTAssertFalse(initial.pending)
    let poster = input("海报"), landscape = input("风景")
    let typing = cache.display(for: poster)
    XCTAssertTrue(typing.pending)
    XCTAssertTrue(typing.showsSearchActivity(for: poster.search))
    XCTAssertTrue(typing.listing === initial.listing)
    var changes = 0
    let observation = cache.objectWillChange.sink { changes += 1 }
    defer { observation.cancel() }
    let outdated = Task { await cache.resolve(poster) }
    await Task.yield()
    XCTAssertTrue(cache.display(for: landscape).pending)
    await cache.resolve(landscape)
    await outdated.value
    let results = cache.display(for: landscape)
    XCTAssertFalse(results.pending)
    XCTAssertFalse(results.showsSearchActivity(for: landscape.search))
    XCTAssertEqual(results.listing.visibleIDs, [images[1].id])
    XCTAssertEqual(changes, 1)
    let cancelled = Task { await cache.resolve(poster) }
    XCTAssertTrue(cache.display(for: poster).pending)
    cancelled.cancel()
    await cancelled.value
    let cleared = cache.display(for: input(""))
    XCTAssertFalse(cleared.pending)
    XCTAssertEqual(cleared.listing.visible.count, images.count)
    XCTAssertEqual(changes, 1)
  }

  @MainActor func testPendingSearchNeverDisplaysDeletedItemsOrResultsFromAnotherFolder() async {
    let folder = UUID()
    let images = (0..<320).map { ShelfItem(title: "选片 \($0)", filename: "\($0).jpg") }
    let cache = LibraryGalleryListing.Cache()
    func input(_ items: [ShelfItem], _ section: LibraryGalleryListing.Section) -> LibraryGalleryListing.Input {
      .init(items: items, pinnedIDs: [], assignments: [images[0].id: folder],
        presentation: .window(section, .name), search: "选片", tags: [:], descriptions: [:], revision: 0)
    }
    let initial = input(images, .category(.all))
    XCTAssertTrue(cache.display(for: initial).pending)
    await cache.resolve(initial)
    XCTAssertEqual(cache.display(for: initial).listing.visible, images)
    let scoped = input(images, .folder(folder))
    let changing = cache.display(for: scoped)
    XCTAssertTrue(changing.pending)
    XCTAssertTrue(changing.listing.visible.isEmpty)
    XCTAssertEqual(changing.listing.folderCounts[folder], 1)
    await cache.resolve(scoped)
    XCTAssertEqual(cache.display(for: scoped).listing.visible, [images[0]])
    let deleted = input(Array(images.dropFirst()), .folder(folder))
    XCTAssertTrue(cache.display(for: deleted).listing.visible.isEmpty)
    await cache.resolve(deleted)
    XCTAssertFalse(cache.display(for: deleted).pending)
    XCTAssertTrue(cache.display(for: deleted).listing.visible.isEmpty)
  }

  @MainActor func testLargeSearchKeepsItsGridWhileImportsPrependUnchangedRecords() async throws {
    let images = (0..<320).map { ShelfItem(title: "海岸 \($0)", filename: "\($0).png") }
    let first = ShelfItem(title: "几何海报", filename: "poster.png")
    let second = ShelfItem(title: "海岸落日", filename: "sunset.png")
    let folder = UUID()
    func input(_ items: [ShelfItem], pinned: Set<UUID> = [],
      category: LibraryGalleryListing.Section = .category(.all)) -> LibraryGalleryListing.Input {
      .init(items: items, pinnedIDs: pinned, assignments: [:], presentation: .window(category, .newest),
        search: "海岸", tags: [:], descriptions: [:], revision: 0)
    }
    let cache = LibraryGalleryListing.Cache()
    let original = input(images)
    _ = cache.display(for: original)
    await cache.resolve(original)
    let visible = cache.display(for: original).listing
    XCTAssertEqual(visible.visible.count, images.count)
    let selectedID = images[145].id
    let adding = input([first] + images)
    let updating = cache.display(for: adding)
    XCTAssertTrue(updating.pending)
    XCTAssertFalse(updating.showsSearchActivity(for: "  海岸 "))
    XCTAssertTrue(updating.listing === visible)
    let more = input([second, first] + images, pinned: [second.id])
    XCTAssertTrue(cache.display(for: more).listing === visible)
    await cache.resolve(adding)
    XCTAssertTrue(cache.display(for: more).listing === visible)
    await cache.resolve(more)
    let resolved = cache.display(for: more)
    XCTAssertFalse(resolved.pending)
    XCTAssertEqual(Set(resolved.listing.visibleIDs), Set([second.id] + images.map(\.id)))
    XCTAssertEqual(resolved.listing.pinnedCount, 1)
    XCTAssertEqual(resolved.listing.results.selection(after: visible.results, current: selectedID), selectedID)

    // Checking the count or the first and last ID alone would retain a
    // deleted or replaced image in the middle of the grid.
    var changed = images
    changed[145] = ShelfItem(id: selectedID, title: "已编辑", filename: "edited.png")
    XCTAssertFalse(input([second, first] + changed).canDisplayResults(from: original))
    changed.remove(at: 145)
    XCTAssertFalse(input([second, first] + changed).canDisplayResults(from: original))
    XCTAssertFalse(input([first] + images, pinned: [images[42].id]).canDisplayResults(from: original))
    XCTAssertFalse(input([first] + images, category: .folder(folder)).canDisplayResults(from: original))
    XCTAssertFalse(input(images).canDisplayResults(from: more))
  }

  @MainActor func testLargeImportAllowsANewQueryToFinishBeforeTheQueueDrains() async {
    let pictures = (0..<320).map { ShelfItem(title: "海岸摄影 \($0)", filename: "\($0).png") }
    let fresh = ShelfItem(title: "海岸摄影 42 副本", filename: "new.png")
    let extra = ShelfItem(title: "建筑", filename: "building.png")
    let cache = LibraryGalleryListing.Cache()
    let start = ContinuousClock.now
    func input(_ all: [ShelfItem], _ search: String = "", importing: Bool = true,
      after milliseconds: Int = 0) -> LibraryGalleryListing.Input {
      cache.inputForDisplay(.init(items: all, pinnedIDs: [], assignments: [:],
        presentation: .window(.category(.all), .newest), search: search,
        tags: [:], descriptions: [:], revision: 0),
        importing: importing, now: start.advanced(by: .milliseconds(milliseconds)))
    }
    let first = input(pictures)
    XCTAssertFalse(cache.display(for: first).pending)
    XCTAssertEqual(input([extra] + pictures, after: 22), first)
    XCTAssertEqual(input([extra] + pictures, after: 340).items.count, 321)
    let term = "海岸摄影 42"
    let typing = input([extra] + pictures, term, after: 370)
    XCTAssertTrue(cache.display(for: typing).pending)
    let latest = [fresh, extra] + pictures
    XCTAssertEqual(input(latest, term, after: 690), typing)
    await cache.resolve(typing)
    let result = cache.display(for: typing)
    XCTAssertFalse(result.pending)
    XCTAssertTrue(result.listing.visibleIDs.contains(pictures[42].id))
    let final = input(latest, term, importing: false, after: 700)
    XCTAssertEqual(final.items, latest)
    XCTAssertTrue(cache.display(for: final).listing === result.listing)
    await cache.resolve(final)
    XCTAssertTrue(cache.display(for: final).listing.visibleIDs.contains(fresh.id))
  }

  @MainActor func testUnfilteredLargeImportsDoNotBlockTheExistingGridOrDelayDeletes() async {
    let images = (0..<320).map { ShelfItem(title: "图 \($0)", filename: "\($0).png") }
    let new = ShelfItem(title: "新图", filename: "new.png")
    for mode: LibraryGalleryListing.Presentation in [
      .island(.images, requiredTag: nil), .window(.category(.all), .newest),
    ] {
      let cache = LibraryGalleryListing.Cache()
      func input(_ items: [ShelfItem]) -> LibraryGalleryListing.Input {
        .init(items: items, pinnedIDs: [], assignments: [:], presentation: mode, search: "",
          tags: [:], descriptions: [:], revision: 0)
      }
      let initial = cache.display(for: input(images))
      XCTAssertFalse(initial.pending)
      let prepended = input([new] + images)
      let incoming = cache.display(for: prepended)
      XCTAssertTrue(incoming.pending)
      XCTAssertFalse(incoming.showsSearchActivity(for: ""))
      XCTAssertTrue(incoming.listing === initial.listing)
      await cache.resolve(prepended)
      let loaded = cache.display(for: prepended)
      XCTAssertFalse(loaded.pending)
      XCTAssertTrue(loaded.listing.visibleIDs.contains(new.id))
      let removed = cache.display(for: input(images))
      XCTAssertFalse(removed.pending)
      XCTAssertFalse(removed.listing.visibleIDs.contains(new.id))
    }
  }

  @MainActor func testImportSnapshotImmediatelyReleasesUnavailableItemsAndChangedFilters() {
    let items = (0..<320).map { ShelfItem(title: "参考图 \($0)", filename: "\($0).png") }
    let added = ShelfItem(title: "新图", filename: "new.png")
    let cache = LibraryGalleryListing.Cache()
    let now = ContinuousClock.now
    func apply(_ all: [ShelfItem], tag: String? = nil,
      tags: [UUID: [String]] = [:], revision: UInt64 = 0) -> LibraryGalleryListing.Input {
      cache.inputForDisplay(.init(items: all, pinnedIDs: [], assignments: [:],
        presentation: .island(.images, requiredTag: tag), search: "",
        tags: tags, descriptions: [:], revision: revision), importing: true, now: now)
    }
    let base = apply(items)
    XCTAssertEqual(apply([added] + items), base)
    let removed = [added] + items.dropFirst()
    XCTAssertEqual(apply(removed).items, removed)
    XCTAssertEqual(apply(removed, tag: "建筑").presentation, .island(.images, requiredTag: "建筑"))
    XCTAssertEqual(apply(removed, tag: "建筑", tags: [added.id: ["建筑"]]).tags[added.id], ["建筑"])
    XCTAssertEqual(apply(removed, tag: "建筑", tags: [added.id: ["建筑"]], revision: 2).revision, 2)
    XCTAssertEqual(apply([added] + items.prefix(30)).items.count, 31)
  }

  @MainActor func testIslandBackgroundSearchHonorsTagsAndChangesToDescriptions() async {
    let items = (0..<320).map { ShelfItem(title: "作品 \($0)", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    func input(_ id: UUID) -> LibraryGalleryListing.Input {
      .init(items: items, pinnedIDs: [], assignments: [:], presentation: .island(.images, requiredTag: "设计"),
        search: "月亮", tags: [items[0].id: ["设计"], items[1].id: ["设计"], items[2].id: ["建筑"]],
        descriptions: [id: "一轮月亮", items[2].id: "月亮"], revision: 1)
    }
    for id in [items[0].id, items[1].id] {
      let query = input(id)
      XCTAssertTrue(cache.display(for: query).pending)
      await cache.resolve(query)
      let listing = cache.display(for: query).listing
      XCTAssertEqual(listing.visibleIDs, [id])
      XCTAssertEqual(listing.activeTag, "设计")
      XCTAssertEqual(Set(listing.tagOptions), ["建筑", "设计"])
    }
  }

  @MainActor func testIslandMenuKeepsSharedTagsAndDropsUnavailableTagsWithoutReorderingTheShelf() {
    let first = ShelfItem(title: "海报", filename: "a.png", created: .distantPast)
    let video = ShelfItem(title: "分镜", filename: "b.mov")
    let second = ShelfItem(title: "色板", filename: "c.png", created: .distantFuture)
    let note = ShelfItem(title: "备注", text: "说明")
    let link = ShelfItem(title: "网址", text: "https://example.invalid")
    let items = [first, video, second, note, link]
    let cache = LibraryGalleryListing.Cache()
    var tags = [first.id: ["琥珀", "静物"], video.id: ["琥珀", "动画"], note.id: ["隐藏"]]
    var descriptions = [first.id: "工作室中的花瓶"]
    func list(_ category: ShelfGalleryCategory, _ tag: String? = nil, _ search: String = "")
      -> LibraryGalleryListing
    {
      cache.listing(for: .init(items: items, pinnedIDs: [], assignments: [:],
        presentation: .island(category, requiredTag: tag), search: search,
        tags: tags, descriptions: descriptions, revision: 0))
    }
    let all = list(.all)
    XCTAssertTrue(all === list(.all))
    XCTAssertEqual(all.visible, [first, video, second, note])
    XCTAssertEqual(Set(all.tagOptions), ["琥珀", "静物", "动画"])
    XCTAssertEqual(all.incompleteImages, [second.id])
    let searched = list(.all, "琥珀", "花瓶")
    XCTAssertEqual(searched.tagOptions, all.tagOptions)
    XCTAssertEqual(searched.visible, [first])
    XCTAssertEqual(searched.incompleteImages, [second.id])
    let videos = list(.videos, "琥珀")
    XCTAssertEqual(videos.activeTag, "琥珀")
    XCTAssertEqual(Set(videos.tagOptions), ["琥珀", "动画"])
    XCTAssertEqual(videos.visible, [video])
    let images = list(.images, "动画")
    XCTAssertNil(images.activeTag)
    XCTAssertEqual(images.visible, [first, second])
    XCTAssertEqual(images.aspectRequest, all.aspectRequest)
    XCTAssertTrue(list(.notes, "琥珀").tagOptions.isEmpty)
    tags[second.id] = ["花瓶"]
    XCTAssertEqual(list(.images, "花瓶").visible, [second])
    XCTAssertEqual(list(.images).incompleteImages, [second.id])
    descriptions[second.id] = "工作室"
    XCTAssertTrue(list(.images).incompleteImages.isEmpty)
    tags.removeValue(forKey: second.id)
    XCTAssertNil(list(.images, "花瓶").activeTag)
  }

  @MainActor func testWindowCountsIgnoreHiddenLinksAndRemainGlobalWhileFiltering() {
    let folder = UUID()
    let now = Date()
    let photo = ShelfItem(title: "色卡10", filename: "a.png", created: now)
    let movie = ShelfItem(title: "色卡2", filename: "b.mov", created: now.addingTimeInterval(-1))
    let note = ShelfItem(title: "色卡3", text: "文字", created: now.addingTimeInterval(-2))
    let link = ShelfItem(title: "链接", text: "https://example.invalid")
    let cache = LibraryGalleryListing.Cache()
    func list(_ section: LibraryGalleryListing.Section, order: LibraryGalleryListing.Order = .newest)
      -> LibraryGalleryListing
    {
      cache.listing(for: .init(items: [note, link, photo, movie], pinnedIDs: [photo.id, link.id],
        assignments: [link.id: folder, movie.id: folder], presentation: .window(section, order),
        search: "", tags: [:], descriptions: [:], revision: 0))
    }
    let all = list(.category(.all))
    XCTAssertTrue(all === list(.category(.all)))
    XCTAssertEqual(all.visibleIDs, [photo.id, movie.id, note.id])
    XCTAssertEqual(all.aspects(using: ["a.png": 2]), [2, 16.0 / 9, nil])
    XCTAssertEqual(all.counts, [.images: 1, .videos: 1, .notes: 1])
    XCTAssertEqual(all.pinnedCount, 1)
    XCTAssertEqual(all.folderCounts, [folder: 1])
    let named = list(.category(.all), order: .name)
    XCTAssertEqual(named.visibleIDs, [movie.id, note.id, photo.id])
    XCTAssertEqual(named.aspects(using: [:]), [16.0 / 9, nil, 1])
    XCTAssertEqual(list(.category(.all), order: .oldest).visibleIDs, all.visibleIDs.reversed())
    XCTAssertEqual(list(.category(.videos)).visible, [movie])
    XCTAssertEqual(list(.category(.links)).visible, [])
    XCTAssertEqual(list(.pinned).visible, [photo])
    let folderView = list(.folder(folder))
    XCTAssertEqual(folderView.visible, [movie])
    XCTAssertEqual(folderView.counts, all.counts)
    XCTAssertEqual(folderView.aspectRequest, all.aspectRequest)
  }

  @MainActor func testWindowSearchUpdatesAfterMetadataMovePinRenameAndReplacement() {
    let folder = UUID()
    let cache = LibraryGalleryListing.Cache()
    var item = ShelfItem(title: "图 1", filename: "a.png")
    var tags: [UUID: [String]] = [:]
    var descriptions: [UUID: String] = [:]
    var pinned = Set<UUID>()
    var assignments: [UUID: UUID] = [:]
    func list(_ section: LibraryGalleryListing.Section = .category(.all), revision: UInt64 = 0)
      -> LibraryGalleryListing
    {
      cache.listing(for: .init(items: [item], pinnedIDs: pinned, assignments: assignments,
        presentation: .window(section, .newest), search: "琥珀", tags: tags, descriptions: descriptions, revision: revision))
    }
    let initial = list()
    XCTAssertTrue(initial.visible.isEmpty)
    tags[item.id] = ["琥珀"]
    XCTAssertEqual(list().visible, [item])
    tags.removeAll()
    XCTAssertTrue(list().visible.isEmpty)
    descriptions[item.id] = "桌上的琥珀色玻璃杯"
    XCTAssertEqual(list().visible, [item])
    XCTAssertTrue(list(.pinned).visible.isEmpty)
    pinned.insert(item.id)
    XCTAssertEqual(list(.pinned).visible, [item])
    XCTAssertTrue(list(.folder(folder)).visible.isEmpty)
    assignments[item.id] = folder
    XCTAssertEqual(list(.folder(folder)).visible, [item])
    descriptions.removeAll()
    XCTAssertTrue(list().visible.isEmpty)
    item = ShelfItem(id: item.id, title: "琥珀", filename: "a.png")
    XCTAssertEqual(list().visible, [item])
    XCTAssertEqual(list().aspectRequest, initial.aspectRequest)
    item = ShelfItem(id: item.id, title: item.title, filename: "b.png")
    let replaced = list()
    XCTAssertNotEqual(replaced.aspectRequest, initial.aspectRequest)
    XCTAssertEqual(replaced.aspects(using: ["a.png": 2, "b.png": 0.5]), [0.5])
    XCTAssertNotEqual(list(revision: 1).aspectRequest, replaced.aspectRequest)
  }

  func testTagMenuFollowsCategoryAndIncludesOnlySearchableMedia() {
    let image = ShelfItem(title: "封面", filename: "cover.jpg")
    let video = ShelfItem(title: "片头", filename: "intro.MOV")
    let note = ShelfItem(title: "笔记", text: "紫色")
    let link = ShelfItem(title: "网页", text: "https://example.invalid")
    let file = ShelfItem(title: "文档", filename: "storyboard.pdf")
    let items = [image, video, note, link, file]
    let saved = [
      image.id: ["紫色", "静物"], video.id: ["紫色", "镜头2", "镜头10"],
      note.id: ["笔记"], file.id: ["文档"], link.id: ["网页"], UUID(): ["已删除"],
    ]
    let all = ShelfGalleryCategory.all.availableTags(in: items, byID: saved)
    XCTAssertEqual(Set(all), ["紫色", "静物", "镜头2", "镜头10"])
    XCTAssertEqual(all.count, 4)
    XCTAssertEqual(Set(ShelfGalleryCategory.images.availableTags(in: items, byID: saved)), ["紫色", "静物"])
    let videoTags = ShelfGalleryCategory.videos.availableTags(in: items, byID: saved)
    XCTAssertEqual(Set(videoTags), ["紫色", "镜头2", "镜头10"])
    XCTAssertEqual(videoTags.filter { $0.hasPrefix("镜头") }, ["镜头2", "镜头10"])
    for category in [ShelfGalleryCategory.notes, .files, .links] {
      XCTAssertFalse(category.canFilterTags)
      XCTAssertTrue(category.availableTags(in: items, byID: saved).isEmpty)
    }
    for category in [ShelfGalleryCategory.all, .images, .videos] {
      XCTAssertTrue(category.canFilterTags)
      for tag in category.availableTags(in: items, byID: saved) {
        XCTAssertTrue(items.contains { item in
          category.matches(item, query: "", imageTags: saved[item.id] ?? [], requiredTag: tag)
        })
      }
    }
  }

  func testClassifiesStoredImagesVideosLinksNotesAndFilesWithoutReadingAssets() {
    let image = ShelfItem(title: "冷色参考", filename: "missing-reference.JPG")
    let link = ShelfItem(title: "设计工具", text: "https://example.invalid/design")
    let note = ShelfItem(title: "sketch", text: "sketch")
    let file = ShelfItem(title: "品牌说明", filename: "outline.pdf")
    let video = ShelfItem(title: "旧视频", filename: "video.MOV")
    XCTAssertEqual([image, link, note, file, video].map(ShelfGalleryCategory.kind(of:)), [
      .images, .links, .notes, .files, .videos,
    ])
    XCTAssertNil(ShelfGalleryCategory.webLink(for: note))
    XCTAssertNil(
      ShelfGalleryCategory.webLink(for: ShelfItem(title: "路径", text: "file:///tmp/file.txt")))
    XCTAssertNil(
      ShelfGalleryCategory.webLink(
        for: ShelfItem(title: "用户名", text: "https://login@example.invalid")))
  }

  func testRequestsCanCombineNameTagsAndDescriptionAcrossTheSameAsset() {
    let book = ShelfItem(title: "Orbit 装帧.png", filename: "book.png")
    let photo = ShelfItem(title: "海岸线.png", filename: "ocean.png")
    let kind = ShelfGalleryCategory.all
    for text in ["帮我找一下 Orbit 的书籍封面", "Orbit 书籍 封面", "一本黄绿色封面的装帧"] {
      XCTAssertTrue(kind.matches(book, query: text, imageTags: ["装帧", "书籍"], legacyDescription: "黄绿色封面和黑白几何图案"), text)
    }
    XCTAssertTrue(kind.matches(photo, query: "帮我找一张有红色冲浪板的海浪照片", imageTags: ["海浪"],
      legacyDescription: "俯瞰礁石间的红色冲浪板"))
    XCTAssertTrue(kind.matches(photo, query: "找一张海岸线上的航拍图", imageTags: ["航拍"]))
    XCTAssertFalse(kind.matches(photo, query: "帮我找一张日落的海岸线", imageTags: ["航拍"],
      legacyDescription: "俯瞰礁石间的红色冲浪板"))
    XCTAssertFalse(kind.matches(photo, query: "请帮我找一下", imageTags: ["航拍"]))
    XCTAssertFalse(kind.matches(photo, query: "帮我找张有海浪的图片", imageTags: ["海浪"],
      requiredTag: "花卉"))
  }

  func testRequestedMediumSeparatesStillAndVideoWithoutMatchingEveryAsset() {
    let still = ShelfItem(title: "Sunset.jpg", filename: "one.jpg")
    let clip = ShelfItem(title: "Sunset.mov", filename: "one.mov")
    func filtered(_ text: String) -> [ShelfItem] {
      [still, clip].filter { ShelfGalleryCategory.all.matches($0, query: text, imageTags: ["海浪", "Blue"],
        legacyDescription: "Sun above the sea, 海浪拍打岸边。") }
    }
    for text in ["海浪图片", "请找几张海浪照片", "Find a photo with blue sea", "show me a picture with blue sea"] {
      XCTAssertEqual(filtered(text), [still], text)
    }
    for text in ["海浪视频", "请找一段海浪的短片", "Find a video with blue sea", "a clip of the sea"] {
      XCTAssertEqual(filtered(text), [clip], text)
    }
    XCTAssertEqual(filtered("海浪"), [still, clip])
    XCTAssertEqual(filtered("blue sea"), [still, clip])
    XCTAssertEqual(filtered("show me a photo"), [])
    XCTAssertEqual(filtered("video"), [])
    XCTAssertTrue(ShelfGalleryCategory.images.matches(
      ShelfItem(title: "视频封面.jpg", filename: "cover.jpg"), query: "视频封面"))
  }

  func testExclusionsUseOnlySavedInformationWithoutTurningIntoPositiveKeywords() {
    let figure = ShelfItem(title: "红色人像.jpg", filename: "1.jpg")
    let letter = ShelfItem(title: "海报.jpg", filename: "2.jpg")
    let ad = ShelfItem(title: "背景墙.jpg", filename: "3.jpg")
    let simple = ShelfItem(title: "几何图案.jpg", filename: "4.jpg")
    let gallery = [(figure, ["红色"], "侧脸特写"), (letter, ["红色", "人像"], "海报"),
      (ad, ["红色"], "画面里有人像"), (simple, ["红色"], "只有几何图案")]
    for search in ["红色，不要人像", "不含人像的红色图片", "找一张红色的图片 排除人像",
      "红色 不要有 人像", "红色，排除动物、人像"] {
      let query = ShelfGalleryQuery(search)
      let results = gallery.filter { ShelfGalleryCategory.all.matches($0.0, query: query,
        imageTags: $0.1, imageDescription: $0.2, requiredTag: nil) }
      XCTAssertEqual(results.map(\.0), [simple], search)
    }
    let plain = ShelfItem(title: "solid red", filename: "5.jpg")
    XCTAssertTrue(ShelfGalleryCategory.images.matches(plain, query: "red without people", imageTags: ["red"]))
    XCTAssertFalse(ShelfGalleryCategory.images.matches(plain, query: "red without people", imageTags: ["red", "People"]))
    XCTAssertTrue(ShelfGalleryCategory.images.matches(
      ShelfItem(title: "project-v2_2026.png", filename: "6.png"), query: "project-v2_2026.png"))
    XCTAssertTrue(ShelfGalleryCategory.images.matches(
      ShelfItem(title: "不要删除.png", filename: "7.png"), query: "不要删除.png"))
  }

  func testNegativeListsKeepAllExclusionsOutOfThePositiveQuery() {
    for request in [
      "红色，不要人像和文字", "排除人像或文字的红色", "红色 不含人像以及文字",
      "红色，不要人像、 文字", "红色，不要人像 和 文字", "红色，不要人像，也不要文字",
      "红色，不要人像也不要文字", "红色，排除人像与文字",
    ] {
      let query = ShelfGalleryQuery(request)
      XCTAssertEqual(query.text, "红色", request)
      XCTAssertEqual(query.exclusions, ["人像", "文字"], request)
      XCTAssertEqual(query.searchTerms, ["红色"], request)
    }
    XCTAssertEqual(ShelfGalleryQuery("不含人像、街景和汽车的海报").exclusions, ["人像", "街景", "汽车"])
    XCTAssertEqual(ShelfGalleryQuery("red without a logo OR watermark and text").exclusions,
      ["logo", "watermark", "text"])
    XCTAssertTrue(ShelfGalleryQuery("不要文字和水印").needsSubject)
    XCTAssertTrue(ShelfGalleryQuery("without text or watermarks").needsSubject)
  }

  func testExclusionsRespectWordBoundariesAndLiteralFilenames() {
    for term in ["高饱和度", "蓝色和服", "和平鸽", "黑白", "FORM", "Nord"] {
      XCTAssertEqual(ShelfGalleryQuery("海报，不要\(term)").exclusions, [term], term)
    }
    for literal in [
      "不要删除的海报.jpg", "不要文字和水印.png", "不要X的文案_第3版.pdf", "red-without-text.mov",
      "http://example.invalid/不要文字和水印", "文案「不要文字和水印」", "名字与标志",
    ] {
      XCTAssertEqual(ShelfGalleryQuery(literal).text, literal)
      XCTAssertTrue(ShelfGalleryQuery(literal).exclusions.isEmpty)
    }
    let query = ShelfGalleryQuery("红色，排除高饱和度和人像")
    let image = ShelfItem(title: "暖调", filename: "demo.jpg")
    let clip = ShelfItem(title: "人像", filename: "demo.mov")
    let note = ShelfItem(title: "参考", text: "红色，画面上有人像")
    XCTAssertTrue(ShelfGalleryCategory.all.matches(image, query: query, imageTags: ["红色"],
      imageDescription: "红色和服的布料", requiredTag: nil))
    for (item, tags, text) in [(clip, ["红色"], ""), (image, ["红色", "人像"], ""),
      (image, ["红色"], "高饱和度的画面"), (note, [], "")] {
      XCTAssertFalse(ShelfGalleryCategory.all.matches(item, query: query, imageTags: tags,
        imageDescription: text, requiredTag: nil))
    }
  }

  func testCombinesCategoryWithTitleBodyAndImageDescriptionSearch() {
    let image = ShelfItem(title: "冷色参考", filename: "reference.png")
    let note = ShelfItem(title: "展览想法", text: "在入口加入投影和雾化")
    XCTAssertTrue(ShelfGalleryCategory.images.matches(image, query: "参考"))
    XCTAssertTrue(
      ShelfGalleryCategory.images.matches(image, query: "  椭圆\n", legacyDescription: "紫色背景上的椭圆"))
    XCTAssertFalse(
      ShelfGalleryCategory.links.matches(image, query: "椭圆", legacyDescription: "紫色背景上的椭圆"))
    XCTAssertTrue(ShelfGalleryCategory.notes.matches(note, query: "投影"))
    XCTAssertFalse(ShelfGalleryCategory.notes.matches(note, query: "椭圆", legacyDescription: "椭圆"))
    XCTAssertEqual(
      [image, note].filter { ShelfGalleryCategory.all.matches($0, query: "  \n") },
      [image, note])
  }

  func testHidesStandaloneLinksWhilePreservingImageSourcesAndNotes() throws {
    let source = try XCTUnwrap(URL(string: "https://example.invalid/campaign"))
    let link = ShelfItem(title: "站点", text: source.absoluteString)
    let shortcut = ShelfItem(title: "网址", filename: "campaign.webloc")
    let image = ShelfItem(title: "参考图", filename: "reference.png", imageOrigin: .web, sourceURL: source)
    let note = ShelfItem(title: "展览笔记", text: source.absoluteString + "\n入口色调可参考")
    let rows = [link, shortcut, image, note]

    XCTAssertEqual(ShelfGalleryCategory.visibleCategories, [.all, .images, .videos, .notes, .files])
    XCTAssertEqual(rows.filter { ShelfGalleryCategory.all.matches($0, query: "") }, [image, note])
    XCTAssertEqual(rows.filter { ShelfGalleryCategory.all.matches($0, query: "campaign") }, [image, note])
    XCTAssertEqual(rows.filter { ShelfGalleryCategory.images.matches($0, query: "campaign") }, [image])
    XCTAssertEqual(ShelfGalleryCategory.kind(of: note), .notes)
  }

  func testMultiTermSearchMatchesSeparateImageTagsInEitherOrder() {
    let image = ShelfItem(title: "封面参考", filename: "reference.png")
    let category = ShelfGalleryCategory.all
    let tags = ["摄影", "高对比", "柔焦渐变", "黄绿色蜡封"]

    XCTAssertTrue(category.matches(image, query: "摄影 高对比", imageTags: tags))
    XCTAssertTrue(category.matches(image, query: "高对比\n摄影", imageTags: tags))
    XCTAssertTrue(category.matches(image, query: "高对比 · 摄影", imageTags: tags))
    XCTAssertFalse(category.matches(image, query: "摄影 涂鸦", imageTags: tags))
    XCTAssertFalse(category.matches(image, query: "摄影 封面", imageTags: tags))
  }

  func testVideoSearchFindsTagsDescriptionsAndSources() throws {
    let source = try XCTUnwrap(URL(string: "https://example.invalid/movie-source"))
    let video = ShelfItem(title: "Untitled", filename: "reference.mov", sourceURL: source)
    let tags = ["Neon", "Rain"]
    let description = "Reflections on wet pavement."

    XCTAssertTrue(ShelfGalleryCategory.videos.matches(video, query: "rain neon", imageTags: tags))
    XCTAssertTrue(ShelfGalleryCategory.all.matches(video, query: "", imageTags: tags, requiredTag: "Neon"))
    XCTAssertTrue(ShelfGalleryCategory.videos.matches(video, query: "wet pavement", legacyDescription: description))
    XCTAssertTrue(ShelfGalleryCategory.all.matches(video, query: "Find a video with neon reflections",
      imageTags: tags, legacyDescription: description))
    XCTAssertFalse(ShelfGalleryCategory.images.matches(video, query: "neon", imageTags: tags))
    XCTAssertFalse(ShelfGalleryCategory.videos.matches(video, query: "rain", imageTags: tags, requiredTag: "Snow"))
    XCTAssertTrue(ShelfGalleryCategory.videos.matches(video, query: "movie-source"))
  }

  func testTagFilterMatchesExactCanonicalImageTagsAcrossMixedAssets() {
    let image = ShelfItem(title: "封面参考", filename: "reference.png")
    let legacy = ShelfItem(title: "旧封面", filename: "legacy.png")
    let untagged = ShelfItem(title: "摄影", filename: "untagged.jpg")
    let note = ShelfItem(title: "摄影", text: "记录 高对比")
    let link = ShelfItem(title: "摄影", text: "https://example.invalid/high-contrast")
    let file = ShelfItem(title: "摄影", filename: "reference.pdf")
    let tags = ["摄影", "高对比", "柔焦渐变", "黄绿色蜡封"]
    let oldCaption = "摄影作品，使用高对比灯光。"
    let rows: [(ShelfItem, [String])] = [
      (image, tags), (legacy, []), (untagged, []), (note, tags),
      (link, tags), (file, tags),
    ]
    let category = ShelfGalleryCategory.all
    XCTAssertEqual(rows.filter { item, tags in
      category.matches(item, query: "", imageTags: tags, requiredTag: "摄影")
    }.map { $0.0 }, [image])
    XCTAssertTrue(category.matches(image, query: "", imageTags: tags, requiredTag: "黄绿色蜡封"))
    XCTAssertTrue(category.matches(image, query: "柔焦渐变 黄绿色蜡封", imageTags: tags))
    XCTAssertFalse(category.matches(image, query: "", imageTags: tags, requiredTag: "对比"))
    XCTAssertFalse(category.matches(image, query: "无匹配", imageTags: tags, requiredTag: "摄影"))
    XCTAssertFalse(ShelfGalleryCategory.notes.matches(
      image, query: "高对比", imageTags: tags, requiredTag: "摄影"))

    XCTAssertTrue(category.matches(image, query: "封面参考", imageTags: tags))
    XCTAssertTrue(category.matches(legacy, query: "高对比灯光", legacyDescription: oldCaption))
    XCTAssertTrue(category.matches(legacy, query: "高对比灯光", imageTags: ["插画"],
      legacyDescription: oldCaption, requiredTag: "插画"))
    XCTAssertFalse(category.matches(legacy, query: "高对比灯光", imageTags: ["插画"],
      legacyDescription: oldCaption, requiredTag: "摄影"))
    XCTAssertTrue(category.matches(note, query: "记录 高对比", imageTags: tags))
  }
}
