import Foundation
import XCTest

@testable import WorkbenchKit

final class KeywordEditorDraftTests: XCTestCase {
  @MainActor func testCorrectionKeepsPositionAndOnlyWritesOnExplicitSave() {
    let original = ["时尚", "人像", "红色", "蓝天"]
    var draft = KeywordEditorDraft(tags: original)
    draft.beginCorrection("人像")
    XCTAssertEqual(draft.correction, "人像")
    XCTAssertFalse(draft.hasChanges)
    draft.correction = "  侧脸 "
    XCTAssertTrue(draft.hasChanges)
    XCTAssertTrue(draft.applyCorrection())
    XCTAssertNil(draft.editingTag)
    XCTAssertEqual(draft.tags, ["时尚", "侧脸", "红色", "蓝天"])
    XCTAssertEqual(draft.original, original)
    var writes = 0
    XCTAssertTrue(draft.save { next, expected in
      writes += 1
      XCTAssertEqual(expected, original)
      XCTAssertEqual(next, ["时尚", "侧脸", "红色", "蓝天"])
    })
    XCTAssertEqual(writes, 1)
  }

  @MainActor func testInvalidOrDuplicateCorrectionStaysEditableWithoutPartialSave() {
    let original = ["Studio", "夜景", "柔焦"]
    var draft = KeywordEditorDraft(tags: original)
    draft.input = "黄昏"
    draft.beginCorrection("夜景")
    for bad in ["STUDIO", "Ｓｔｕｄｉｏ", "柔焦", " ", "标签，说明", "一二三四五六七八九十十一二"] {
      draft.correction = bad
      XCTAssertFalse(draft.save { _, _ in XCTFail("Invalid edits cannot write") })
      XCTAssertNotNil(draft.error)
      XCTAssertEqual(draft.editingTag, "夜景")
      XCTAssertEqual(draft.correction, bad)
      XCTAssertEqual(draft.input, "黄昏")
      XCTAssertEqual(draft.tags, original)
    }
    draft.correction = "车轨"
    XCTAssertNil(draft.error)
    XCTAssertTrue(draft.save { next, previous in
      XCTAssertEqual(previous, original)
      XCTAssertEqual(next, ["Studio", "车轨", "柔焦", "黄昏"])
    })
  }

  @MainActor func testCancelOrStaleClickCannotReplacePendingTextOrASecondRow() {
    let original = ["海岸", "日落", "泡沫"]
    var draft = KeywordEditorDraft(tags: original)
    draft.beginCorrection("过期标签")
    XCTAssertNil(draft.editingTag)
    draft.input = "逆光"
    draft.beginCorrection("日落")
    draft.correction = "夕阳"
    draft.beginCorrection("海岸")
    draft.remove("日落")
    draft.move("海岸", up: false)
    XCTAssertFalse(draft.addInput())
    XCTAssertEqual(draft.editingTag, "日落")
    XCTAssertEqual(draft.correction, "夕阳")
    draft.cancelCorrection()
    XCTAssertNil(draft.editingTag)
    XCTAssertEqual(draft.tags, original)
    XCTAssertEqual(draft.input, "逆光")
    XCTAssertTrue(draft.save { next, _ in XCTAssertEqual(next, original + ["逆光"]) })
  }

  @MainActor func testCorrectingAnExistingTagIsAllowedAtCapacityAndPreservesCase() {
    let original = ["chrome"] + (1..<PinnedImageDescriptionStore.maximumTags).map { "设计\($0)" }
    var draft = KeywordEditorDraft(tags: original)
    draft.beginCorrection("chrome")
    draft.correction = "Chrome"
    XCTAssertTrue(draft.save { updated, _ in
      XCTAssertEqual(updated.first, "Chrome")
      XCTAssertEqual(updated.dropFirst(), original.dropFirst())
    })
    draft.beginCorrection("Chrome")
    draft.correction = "chrome"
    XCTAssertTrue(draft.applyCorrection())
    XCTAssertFalse(draft.hasChanges)
  }

  @MainActor func testUnchangedImportedLabelIsNotRevalidatedAsANewEntry() {
    var draft = KeywordEditorDraft(tags: ["The North Face", "服装"])
    draft.beginCorrection("The North Face")
    draft.correction = " The North Face "
    XCTAssertFalse(draft.hasChanges)
    XCTAssertTrue(draft.save { _, _ in XCTFail("Same label") })
    XCTAssertNil(draft.error)
    XCTAssertNil(draft.editingTag)
  }

  @MainActor func testCorrectionSurvivesAConcurrentMetadataChangeWithoutOverwritingIt() {
    let original = ["金属", "哑光"]
    var draft = KeywordEditorDraft(tags: original)
    draft.beginCorrection("哑光")
    draft.correction = "磨砂"
    XCTAssertFalse(draft.save { _, expected in
      XCTAssertEqual(expected, original)
      throw CocoaError(.fileWriteFileExists)
    })
    XCTAssertEqual(draft.tags, ["金属", "磨砂"])
    XCTAssertTrue(draft.error?.contains("已更改") == true)
    XCTAssertTrue(draft.save { next, expected in
      XCTAssertEqual(next, ["金属", "磨砂"])
      XCTAssertEqual(expected, original)
    })
  }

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
