import IslandCore
import XCTest

@testable import WorkbenchKit

final class LibraryTagBrowserTests: XCTestCase {
  private typealias Listing = LibraryGalleryListing
  private typealias Choice = LibraryTagIndex.Choice

  private let folder = UUID()
  private let red = ShelfItem(title: "红色海报", filename: "a.png")
  private let sea = ShelfItem(title: "海岸", filename: "b.jpg")
  private let movie = ShelfItem(title: "人像", filename: "c.mov")
  private let ink = ShelfItem(title: "水墨", filename: "d.heic")
  private let note = ShelfItem(title: "人像", text: "蓝天")
  private let link = ShelfItem(title: "海报", text: "https://example.org/article")
  private let file = ShelfItem(title: "海报", filename: "docs.pdf")
  private let untagged = ShelfItem(title: "海报", filename: "e.jpg")

  private func input(_ section: Listing.Section = .category(.all), _ search: String = "",
    selecting tag: String? = nil) -> Listing.Input
  {
    .init(items: [red, sea, movie, ink, note, link, file, untagged], pinnedIDs: [sea.id, movie.id, link.id],
      assignments: [red.id: folder, ink.id: folder, movie.id: folder, note.id: folder],
      presentation: .window(section, .name, requiredTag: tag), search: search,
      tags: [red.id: ["海报", "红色", "艺术", "艺术"], sea.id: ["蓝天", "海报", "café"],
        movie.id: ["人像", "蓝天", "蓝天", "蓝天白云"], ink.id: ["艺术", "蓝天白云"],
        link.id: ["网页"], note.id: ["笔记"], file.id: ["文档"], UUID(): ["已删除"]],
      descriptions: [ink.id: "不规则的红色圆点", movie.id: "海边的短片", sea.id: "油画般的海边"], revision: 0)
  }

  func testNoCountsFromHiddenLinksNotesFilesOrDeletedRecords() throws {
    let rows = try LibraryTagIndex(input()).choices
    XCTAssertEqual(Set(rows.map(\.tag)), ["海报", "红色", "艺术", "蓝天", "café", "人像", "蓝天白云"])
    XCTAssertEqual(rows.map(\.count), [2, 2, 2, 2, 1, 1, 1])
    XCTAssertTrue(try LibraryTagIndex(input(.category(.notes))).choices.isEmpty)
    XCTAssertTrue(try LibraryTagIndex(input(.category(.files))).choices.isEmpty)
    XCTAssertTrue(try LibraryTagIndex(input(.folder(UUID()))).choices.isEmpty)
  }

  @MainActor func testEveryBadgePredictsReplacingTheTagInTheGrid() async throws {
    let cache = Listing.Cache()
    let scopes: [Listing.Section] = [
      .folder(folder), .category(.all), .category(.images), .category(.videos), .pinned,
    ]
    let filters = ["海报", "红色", "蓝天", "蓝天白云", "艺术", "café", "人像", "已移除"]
    for section in scopes {
      for text in ["", "海报", "红色", "海边", "不要人像", "海边，不要短片", "没有结果"] {
        let rows = try LibraryTagIndex(input(section, text, selecting: "红色")).choices
        XCTAssertEqual(rows.first?.tag, "红色")
        let counts = Dictionary(uniqueKeysWithValues: rows.map { ($0.tag, $0.count) })
        for tag in filters {
          let actual = cache.listing(for: input(section, text, selecting: tag))
          XCTAssertEqual(counts[tag, default: 0], actual.visible.count, "\(section), \(text), \(tag)")
        }
      }
    }
  }

  func testPinnedTagIsAlwaysAvailableToRemoveAndAllowsSwitchingWhenThereAreNoMatches() throws {
    let missing = try LibraryTagIndex(input(.pinned, "海边", selecting: "艺术")).choices
    XCTAssertEqual(missing.first, Choice(tag: "艺术", count: 0))
    XCTAssertEqual(missing[1], Choice(tag: "蓝天", count: 2))
    let other = try LibraryTagIndex(input(.folder(folder), "不要人像", selecting: "红色")).choices
    XCTAssertEqual(other.first, Choice(tag: "红色", count: 1))
    XCTAssertFalse(other.contains { $0.tag == "人像" })
    XCTAssertEqual(other[1], Choice(tag: "艺术", count: 2))
  }

  func testSearchOnlyMatchesNamesAndOffersExactTagFirst() throws {
    let index = try LibraryTagIndex(input(selecting: "蓝天白云"))
    XCTAssertEqual(try index.matching(""), index.choices)
    XCTAssertEqual(try index.matching("蓝天").map(\.tag), ["蓝天", "蓝天白云"])
    XCTAssertEqual(try index.matching("CAFE").map(\.tag), ["café"])
    XCTAssertTrue(try index.matching("海岸").isEmpty)
    XCTAssertEqual(try index.matching("天白").first?.count, 2)
  }

  func testEqualCountsFollowTheOrderOnTheFirstMatchingItem() throws {
    let source = input(.category(.images))
    let rows = try LibraryTagIndex(source).choices
    XCTAssertEqual(rows.map(\.tag), ["海报", "艺术", "红色", "蓝天", "café", "蓝天白云"])
    let active = try LibraryTagIndex(input(.category(.images), selecting: "蓝天")).choices
    XCTAssertEqual(active.map(\.tag), ["蓝天", "海报", "艺术", "红色", "café", "蓝天白云"])
  }

  func testRareTagsRemainSearchableAndDuplicateTagsCannotChangeCountsInLargeFolders() throws {
    let records = (0..<1_000).map { ShelfItem(title: String($0), filename: "\($0).png") }
    var labels = [UUID: [String]]()
    for (index, item) in records.enumerated() {
      labels[item.id] = ["摄影", "摄影"] + (0..<10).map { "系列\(index)图\($0)" }
    }
    let source = Listing.Input(items: records, pinnedIDs: [], assignments: [:],
      presentation: .window(.category(.all), .newest), search: "", tags: labels,
      descriptions: [:], revision: 0)
    let lookup = try LibraryTagIndex(source)
    XCTAssertEqual(lookup.choices.count, 10_001)
    XCTAssertEqual(lookup.choices.first, Choice(tag: "摄影", count: 1_000))
    XCTAssertEqual(try lookup.matching("系列999图9"), [Choice(tag: "系列999图9", count: 1)])
  }

  @MainActor func testOnlineUsesThumbnailMetadataWithoutOriginal() async throws {
    let folder = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try ShelfStore(root: folder.appendingPathComponent("Shelf"))
    let full = Data(repeating: 1, count: 8000)
    let original = folder.appendingPathComponent("coast.png")
    let preview = folder.appendingPathComponent("preview.jpg")
    try full.write(to: original)
    try Data(repeating: 2, count: 500).write(to: preview)
    let item = try store.importCopy(from: original, title: "橙色海岸.png", imageOrigin: .web,
      originalImageURL: URL(string: "https://static.example.org/coast.png")).item
    let online = try store.keepThumbnail(item, preview: preview,
      original: OnlineImage(data: full, width: 200, height: 180, fileExtension: "png")).item
    let records = Listing.Input(items: [online, sea], pinnedIDs: [], assignments: [:],
      presentation: .window(.online, .oldest), search: "海岸",
      tags: [online.id: ["海浪"], sea.id: ["蓝天"]], descriptions: [:], revision: 0)
    XCTAssertEqual(try LibraryTagIndex(records).choices, [Choice(tag: "海浪", count: 1)])
    XCTAssertEqual(try XCTUnwrap(store.item(withID: item.id)), online)
  }
}
