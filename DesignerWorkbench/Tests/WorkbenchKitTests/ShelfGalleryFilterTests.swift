import IslandCore
import XCTest

@testable import WorkbenchKit

final class ShelfGalleryFilterTests: XCTestCase {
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
