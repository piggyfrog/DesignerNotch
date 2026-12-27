import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

final class PinnedImageDescriptionStoreTests: XCTestCase {
  private struct StoredEntry: Codable {
    let text: String?
    let updated: Date
    var tags: [String]? = nil
  }

  @MainActor func testSavedNamesReadOnlyCurrentEntryAndKeepVideoCompletenessRequirement() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = UUID(), movie = UUID(), empty = UUID()
    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertNil(store.savedImageTitle(for: empty))
    XCTAssertNil(store.savedVideoTitle(for: empty))
    try store.merge([image: ["蓝色", "楼梯"]], descriptions: [image: "晴天下的蓝色楼梯。"],
      titles: [movie: "海岸慢镜头"], eligibleIDs: [image, movie], existingFiles: nil)
    XCTAssertEqual(store.savedImageTitle(for: image), "晴天下的蓝色楼梯")
    XCTAssertNil(store.savedVideoTitle(for: movie))
    try store.merge([movie: ["海浪"]], eligibleIDs: [movie], existingFiles: nil)
    XCTAssertNil(store.savedVideoTitle(for: movie))
    try store.merge([:], descriptions: [movie: "海浪拍打岸边。"], titles: [image: "蓝色台阶"],
      eligibleIDs: [image, movie], existingFiles: nil)
    XCTAssertEqual(store.savedImageTitle(for: image), "蓝色台阶")
    XCTAssertEqual(store.savedVideoTitle(for: movie), "海岸慢镜头")
  }

  @MainActor func testTagsRemainAvailableWhenUnpinnedAcrossTwentyFourAndRepinned() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let oldPins = (0..<24).map { _ in UUID() }
    let newPin = UUID()
    let sources = Set(oldPins + [newPin])
    var store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    try store.merge(
      Dictionary(uniqueKeysWithValues: oldPins.map { ($0, ["插画"]) }),
      eligibleIDs: Set(oldPins), existingFiles: sources)
    try store.merge([newPin: ["平面设计"]], eligibleIDs: [newPin], existingFiles: sources)

    store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    let repinned = try XCTUnwrap(oldPins.first)
    try store.merge([repinned: ["摄影"]], eligibleIDs: [repinned], existingFiles: sources)
    XCTAssertEqual(store.tagsByImage.count, 25)
    XCTAssertEqual(store.tagsByImage[repinned], ["插画"])
    XCTAssertEqual(store.tagsByImage[newPin], ["平面设计"])
  }

  @MainActor func testLegacyTextBytesSurviveReopenAndIncompleteSourceInventory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let old = UUID()
    let new = UUID()
    let legacy = "旧描述：cafe\u{301} · 淡绿色椭圆。"
    let manifest = root.appendingPathComponent("pinned-image-descriptions.json")
    let bytes = try JSONEncoder().encode([old: StoredEntry(text: legacy, updated: Date())])
    try bytes.write(to: manifest)

    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertEqual(
      try Data(contentsOf: manifest), bytes, "Opening the old format must not rewrite it.")
    try store.merge([new: ["平面几何"]], eligibleIDs: [new], existingFiles: nil)
    let reopened = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertEqual(Data(try XCTUnwrap(reopened.legacyDescriptions[old]).utf8), Data(legacy.utf8))
    XCTAssertEqual(reopened.tagsByImage[new], ["平面几何"])

    try reopened.merge([new: ["插画"]], eligibleIDs: [new], existingFiles: [new])
    XCTAssertNil(
      reopened.legacyDescriptions[old], "Only a complete inventory may remove missing sources.")
    XCTAssertEqual(reopened.tagsByImage[new], ["平面几何"])
  }

  @MainActor func testLegacyProseKeepsItsTextWhileACompactTagCanBeAdded() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let proseID = UUID()
    let manualID = UUID()
    let shortProseID = UUID()
    let englishProseID = UUID()
    let prose = "旧描述：画面左侧有 cafe\u{301} 的招牌，右侧有一块绿色区域和一道弯曲的线。"
    let manual = "柠檬黄 · 圆角几何"
    let shortProse = "图中有一只猫"
    let englishProse = "A cat sits"
    let updated = Date(timeIntervalSinceReferenceDate: 42)
    let manifest = root.appendingPathComponent("pinned-image-descriptions.json")
    let bytes = try JSONEncoder().encode([
      proseID: StoredEntry(text: prose, updated: updated),
      manualID: StoredEntry(text: manual, updated: updated),
      shortProseID: StoredEntry(text: shortProse, updated: updated),
      englishProseID: StoredEntry(text: englishProse, updated: updated),
    ])
    try bytes.write(to: manifest)

    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertEqual(store.tagsByImage, [manualID: ["柠檬黄", "圆角几何"]])
    XCTAssertEqual(try Data(contentsOf: manifest), bytes)
    XCTAssertEqual(
      try store.merge(
        [proseID: ["插画", "平面几何"], manualID: ["摄影"]],
        eligibleIDs: [proseID, manualID],
        existingFiles: [proseID, manualID, shortProseID, englishProseID]),
      [proseID])

    let stored = try JSONDecoder().decode([UUID: StoredEntry].self, from: Data(contentsOf: manifest))
    XCTAssertEqual(Data(try XCTUnwrap(stored[proseID]?.text).utf8), Data(prose.utf8))
    XCTAssertEqual(stored[proseID]?.updated, updated)
    XCTAssertEqual(stored[proseID]?.tags, ["插画", "平面几何"])
    XCTAssertNil(stored[manualID]?.tags)
    let reopened = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertEqual(reopened.tagsByImage, [proseID: ["插画", "平面几何"], manualID: ["柠檬黄", "圆角几何"]])
    XCTAssertEqual(reopened.legacyDescriptions, [
      proseID: prose, shortProseID: shortProse, englishProseID: englishProse,
    ])
  }

  @MainActor func testNewRecordsRequireCompactTagsAndAnEligibleExistingAsset() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let accepted = UUID()
    let proseID = UUID()
    let alias = UUID()
    let ineligible = UUID()
    let removed = UUID()
    let file = root.appendingPathComponent("pinned-image-descriptions.json")
    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    let label = ["插画", "柔焦渐变"]

    XCTAssertEqual(
      try store.merge(
        [accepted: label, proseID: ["摄影", "画面中央有一只猫。"], alias: [],
         ineligible: label, removed: label],
        eligibleIDs: [accepted, proseID, alias, removed],
        existingFiles: [accepted, proseID, alias, ineligible]),
      [accepted])

    let stored = try JSONDecoder().decode([UUID: StoredEntry].self, from: Data(contentsOf: file))
    XCTAssertEqual(stored[accepted]?.tags, label)
    XCTAssertEqual(store.legacyDescriptions, [:])
    XCTAssertEqual(store.tagsByImage, [accepted: label])
  }
  @MainActor func testManualEditClearsLegacyKeywordInSearchAndDoesNotRegenerateAfterEmpty() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID()
    let original = ["插画", "高对比"]
    let manifest = root.appendingPathComponent("pinned-image-descriptions.json")
    let legacy = StoredEntry(text: "插画 · 高对比", updated: Date(), tags: original)
    try JSONEncoder().encode([id: legacy]).write(to: manifest)

    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    let edited = ["黄绿蜡封", "柔焦渐变", "磨砂玻璃", "插画"]
    XCTAssertThrowsError(try store.replaceTags(edited, for: id, expected: ["摄影"]))
    try store.replaceTags(edited, for: id, expected: original)
    let reopened = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    let item = ShelfItem(id: id, title: "测试图片", filename: "fixture.png")
    let tags = try XCTUnwrap(reopened.tagsByImage[id])
    XCTAssertEqual(tags, edited)
    XCTAssertTrue(ShelfGalleryCategory.images.matches(item, query: "插画 黄绿蜡封", imageTags: tags))
    XCTAssertFalse(ShelfGalleryCategory.images.matches(item, query: "高对比", imageTags: tags,
      legacyDescription: reopened.legacyDescriptions[id]))
    XCTAssertFalse(ShelfGalleryCategory.images.matches(item, query: "", imageTags: tags, requiredTag: "高对比"))

    try reopened.replaceTags([], for: id, expected: edited)
    let cleared = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertEqual(cleared.tagsByImage[id], [])
    XCTAssertEqual(try cleared.merge([id: ["摄影"]], eligibleIDs: [id], existingFiles: [id]), [])
    XCTAssertEqual(cleared.tagsByImage[id], [])
  }
}
