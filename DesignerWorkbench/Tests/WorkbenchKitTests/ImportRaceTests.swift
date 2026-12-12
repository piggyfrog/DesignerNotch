import XCTest

@testable import WorkbenchKit

final class ImportRaceTests: XCTestCase {
  @MainActor func testClearedGenerationCannotResurrectItemsAndNewImportsSurvive() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    model.addText("old")
    let pending = model.beginImports(count: 1)
    model.clear()
    XCTAssertEqual(model.pendingImports, 0)
    let new = model.beginImports(count: 1)
    model.completeImport(new) { model.addText("new import") }
    model.completeImport(pending) { model.addText("stale import must not return") }
    XCTAssertEqual(model.items.map(\.text), ["new import"])
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertEqual(WorkbenchModel(root: root).items.map(\.text), ["new import"])
  }
}
