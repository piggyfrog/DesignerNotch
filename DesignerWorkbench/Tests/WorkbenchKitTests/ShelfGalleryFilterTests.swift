import IslandCore
import XCTest

@testable import WorkbenchKit

final class ShelfGalleryFilterTests: XCTestCase {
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
