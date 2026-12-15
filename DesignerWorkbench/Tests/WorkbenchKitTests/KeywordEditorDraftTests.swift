import Foundation
import XCTest

@testable import WorkbenchKit

final class KeywordEditorDraftTests: XCTestCase {
  @MainActor func testSavingIncludesPendingTagAndPreservesOriginalForConflictDetection() {
    let original = ["柔光", "紫色"]
    var draft = KeywordEditorDraft(tags: original)
    XCTAssertFalse(draft.hasChanges)
    draft.move("紫色", up: true)
    draft.input = "  Chrome Reflection \n"
    var writes = 0
    XCTAssertTrue(draft.save { updated, expected in
      writes += 1
      XCTAssertEqual(updated, ["紫色", "柔光", "Chrome Reflection"])
      XCTAssertEqual(expected, original)
    })
    XCTAssertEqual(writes, 1)
    XCTAssertTrue(draft.input.isEmpty)
    XCTAssertNil(draft.error)
  }

  @MainActor func testFirstTagCanBeSavedDirectlyAndWhitespaceIsIgnored() {
    var draft = KeywordEditorDraft(tags: nil)
    draft.input = "  \n"
    XCTAssertFalse(draft.hasChanges)
    XCTAssertTrue(draft.save { _, _ in XCTFail("Empty edits must not replace missing metadata") })
    draft.input = "镜面"
    XCTAssertTrue(draft.hasChanges)
    XCTAssertTrue(draft.save { updated, expected in
      XCTAssertEqual(updated, ["镜面"])
      XCTAssertNil(expected)
    })
  }

  @MainActor func testDuplicateOrInvalidInputDoesNotSavePartialEdits() {
    var draft = KeywordEditorDraft(tags: ["Chrome", "柔光"])
    draft.remove("柔光")
    for value in ["chrome", "Ｃｈｒｏｍｅ", "标点，断句"] {
      draft.input = value
      XCTAssertNil(draft.error)
      XCTAssertFalse(draft.save { _, _ in XCTFail("Invalid input should keep the editor open") })
      XCTAssertNotNil(draft.error)
      XCTAssertEqual(draft.input, value)
      XCTAssertEqual(draft.tags, ["Chrome"])
    }
    draft.input = "雾面"
    XCTAssertNil(draft.error)
    XCTAssertTrue(draft.addInput())
    XCTAssertEqual(draft.tags, ["Chrome", "雾面"])
  }

  @MainActor func testAtCapacityInputCanBeRetriedAfterRemovingAnExistingTag() {
    let limit = PinnedImageDescriptionStore.maximumTags
    var draft = KeywordEditorDraft(tags: (0..<limit).map { "视觉\($0)" })
    draft.input = "纹理"
    XCTAssertFalse(draft.addInput())
    XCTAssertNotNil(draft.error)
    XCTAssertEqual(draft.input, "纹理")
    draft.remove("视觉3")
    XCTAssertNil(draft.error)
    XCTAssertTrue(draft.addInput())
    XCTAssertEqual(draft.tags.count, limit)
    XCTAssertEqual(draft.tags.last, "纹理")
  }

  @MainActor func testStaleRowActionsCannotMoveOrDeleteANeighbor() {
    var draft = KeywordEditorDraft(tags: ["夜景", "雨滴", "霓虹"])
    draft.move("夜景", up: true)
    draft.move("霓虹", up: false)
    draft.remove("雨滴")
    draft.move("雨滴", up: false)
    draft.remove("雨滴")
    XCTAssertEqual(draft.tags, ["夜景", "霓虹"])
    draft.move("夜景", up: false)
    XCTAssertEqual(draft.tags, ["霓虹", "夜景"])
  }

  @MainActor func testFailedWriteKeepsPendingTagForRetryWithoutDuplicatingIt() {
    var draft = KeywordEditorDraft(tags: ["平面"])
    draft.input = "几何"
    XCTAssertFalse(draft.save { _, _ in throw CocoaError(.fileWriteFileExists) })
    XCTAssertTrue(draft.error?.contains("已更改") == true)
    XCTAssertEqual(draft.tags, ["平面", "几何"])
    XCTAssertTrue(draft.hasChanges)
    XCTAssertTrue(draft.save { updated, expected in
      XCTAssertEqual(updated, ["平面", "几何"])
      XCTAssertEqual(expected, ["平面"])
    })
  }
}
