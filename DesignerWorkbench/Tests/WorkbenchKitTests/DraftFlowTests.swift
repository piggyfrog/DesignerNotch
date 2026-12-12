import XCTest

@testable import WorkbenchKit

final class DraftFlowTests: XCTestCase {
  @MainActor func testFailedSaveKeepsDraftAndSuccessfulSaveClearsIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let locked = WorkbenchModel(root: root, storageWritable: false)
    locked.draftText = "do not lose this idea"
    locked.saveDraft()
    XCTAssertEqual(locked.draftText, "do not lose this idea")
    XCTAssertTrue(locked.items.isEmpty)
    let writable = WorkbenchModel(root: root)
    writable.draftText = "中文设计灵感"
    writable.selectedTab = 1
    writable.saveDraft()
    XCTAssertEqual(writable.items.first?.text, "中文设计灵感")
    XCTAssertEqual(writable.draftText, "")
    // Navigation/draft lives in the model, so rebuilding the collapsed view cannot discard it.
    writable.draftText = "next idea"
    XCTAssertEqual(writable.selectedTab, 1)
    XCTAssertEqual(writable.draftText, "next idea")
  }
  @MainActor func testEmptyDraftDoesNotClaimSaveOrClearFilter() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    model.shelfQuery = "keep filter"
    model.draftText = "  \n  "
    model.saveDraft()
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.shelfQuery, "keep filter")
    XCTAssertNil(model.shelfNotice)
    XCTAssertEqual(model.draftText, "  \n  ")
  }

}
