import IslandCore
import XCTest

@testable import WorkbenchKit

final class ShelfSearchCaptionTests: XCTestCase {
  private let image = ShelfItem(title: "Café 日落.png", filename: "a.png")
  private let clip = ShelfItem(title: "玻璃杯.mov", filename: "a.mov")
  private let tags = ["产品", "柔焦渐变", "高对比", "摄影"]
  private let notes = "海浪打在岩石上，深蓝色太阳伞和红色冲浪板。"

  private func evidence(_ text: String, for item: ShelfItem? = nil) -> ShelfSearchEvidence? {
    let media = item ?? image
    return ShelfSearchEvidence(media, kind: .kind(of: media), query: .init(text),
      tags: tags, description: notes)
  }

  func testLiteralTitleWinsAndHiddenMatchesShowTheirSource() throws {
    XCTAssertEqual(evidence("CAFE")?.field, .title)
    XCTAssertEqual(evidence("日落")?.field, .title)
    XCTAssertEqual(evidence("柔焦")?.excerpt, "柔焦渐变")
    XCTAssertEqual(evidence("高对比")?.field, .tag)
    let result = try XCTUnwrap(evidence("冲浪板"))
    XCTAssertEqual(result.field, .description)
    XCTAssertEqual(result.excerpt, "…红色冲浪板。")
    XCTAssertEqual(evidence("产品", for: clip)?.field, .tag)
    XCTAssertEqual(evidence("杯", for: clip)?.field, .title)
    XCTAssertEqual(evidence("冲浪板", for: clip)?.field, .description)
  }

  func testMultipleTagsKeepQueryOrderAndDoNotRepeatOneTag() {
    XCTAssertEqual(evidence("摄影 · 高对比")?.excerpt, "摄影 · 高对比")
    XCTAssertEqual(evidence("渐变 柔焦 摄影")?.excerpt, "柔焦渐变 · 摄影")
    XCTAssertEqual(evidence("产品 摄影 高对比 柔焦")?.excerpt, "产品 · 摄影 · 高对比")
    XCTAssertEqual(evidence("摄影 · 高对比")?.field, .tag)
    XCTAssertNil(evidence("摄影 · 未收录"))
  }

  func testCompoundAndNegativeSearchNeverUseTheRejectedSubject() {
    XCTAssertEqual(evidence("日落 伞")?.field, .description)
    XCTAssertEqual(evidence("日落 摄影")?.field, .tag)
    XCTAssertEqual(evidence("玻璃杯 摄影 视频", for: clip)?.field, .tag)
    XCTAssertEqual(evidence("冲浪板，不要绿色")?.field, .description)
    XCTAssertNil(evidence("冲浪板，不要摄影"))
    XCTAssertNil(evidence("摄影，不要日落"))
    XCTAssertNil(evidence("摄影，不要海浪"))
    XCTAssertNil(evidence("不要海浪"))
    XCTAssertNil(evidence("   "))
    XCTAssertNil(evidence("日落", for: ShelfItem(title: "日落", text: "海报")))
  }

  func testOriginalNamesAreDistinctFromCurrentNamesForImagesAndVideo() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let book = root.appendingPathComponent("Orbit.png")
    let film = root.appendingPathComponent("Tide.mov")
    try TestRaster.writePNG(to: book)
    try await TestVideo.write(to: film)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let original = try store.importCopy(from: book, imageOrigin: .file).item
    let movie = try store.importCopy(from: film).item
    try store.applyImageContentTitles([original.id: "黄色图案"], replacingExisting: true)
    try store.applyVideoContentTitle("清晨的海岸", to: movie)
    let renamed = try XCTUnwrap(store.item(withID: original.id))
    let video = try XCTUnwrap(store.item(withID: movie.id))
    XCTAssertEqual(evidence("orbit", for: renamed)?.field, .original)
    XCTAssertEqual(evidence("orbit", for: renamed)?.excerpt, "Orbit.png")
    XCTAssertEqual(evidence("Tide", for: video)?.field, .original)
    XCTAssertEqual(evidence("Tide 视频", for: video)?.excerpt, "Tide.mov")
    XCTAssertNil(evidence("Orbit", for: video))
  }

  func testSourceMatchesOnlyIdentifyTheField() throws {
    let url = try XCTUnwrap(URL(string: "https://example.invalid/album/237?ticket=private"))
    let item = ShelfItem(title: "素材", filename: "a.png", imageOrigin: .web, sourceURL: url)
    for word in ["album", "private", "ticket"] {
      let reason = try XCTUnwrap(evidence(word, for: item))
      XCTAssertEqual(reason.field, .source)
      XCTAssertEqual(reason.summary, "匹配来源链接")
      XCTAssertTrue(reason.excerpt.isEmpty)
    }
  }

  func testExcerptsCenterOnTheMatchAndFlattenWhitespaceWithoutSplittingGraphemes() throws {
    let before = String(repeating: "长", count: 900) + "👩🏽‍🎨好"
    let after = String(repeating: " 绿\n树", count: 80)
    let result = try XCTUnwrap(ShelfSearchEvidence(image, kind: .images, query: .init("needle"),
      tags: [], description: before + "NEEDLE" + after))
    XCTAssertTrue(result.excerpt.hasPrefix("…👩🏽‍🎨好NEEDLE 绿 树"))
    XCTAssertTrue(result.excerpt.hasSuffix("…"))
    XCTAssertLessThanOrEqual(result.excerpt.count, 44)
    XCTAssertFalse(result.excerpt.contains("\n"))
    let legacy = try XCTUnwrap(ShelfSearchEvidence(image, kind: .images, query: .init("needle"),
      tags: [before + "Needle"], description: nil))
    XCTAssertEqual(legacy.excerpt, "…👩🏽‍🎨好Needle")
  }

  func testBothSurfacesPreserveVideoGeometryAndUseOneLineForShortOrNarrowMedia() {
    for baseline in [ShelfCaptionLayout.islandHeight, ShelfCaptionLayout.windowHeight] {
      func layout(_ kind: ShelfGalleryCategory = .images, title: String = "图",
        width: CGFloat = 120, height: CGFloat = 160, query: String = "蓝色", available: Bool = true
      ) -> ShelfSearchCaption {
        ShelfSearchCaption(query: .init(query), kind: kind, title: title, textWidth: width,
          mediaHeight: height, baseline: baseline, available: available)
      }
      XCTAssertEqual(layout().height, 46)
      XCTAssertFalse(layout(width: 89).showsDetail)
      XCTAssertTrue(layout(width: 97).showsDetail)
      XCTAssertFalse(layout(height: 63).showsDetail)
      XCTAssertFalse(layout(query: "").showsDetail)
      XCTAssertFalse(layout(title: "蓝色椅子").showsDetail)
      XCTAssertFalse(layout(available: false).showsDetail)
      XCTAssertFalse(layout(.notes).showsDetail)
      XCTAssertTrue(layout(.videos, height: 92).showsDetail)
      for height in [CGFloat(70), 95, 112, 143, 200, 640] {
        let size = CGSize(width: 160, height: height)
        let poster = layout(.videos, height: height)
        let room = ShelfCaptionLayout(height: poster.height)
        XCTAssertEqual(VideoPosterBadgeLayout(size: size, captionInset: room.height + room.fade),
          VideoPosterBadgeLayout(size: size, captionInset: baseline + 10))
        XCTAssertEqual(poster.height, baseline)
      }
    }
  }
}
