import CoreGraphics
import XCTest

@testable import IslandCore

final class ReferenceWindowStoreTests: XCTestCase {
  private func root() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  func testSettingsRoundTripAndFailedSavePreservesCommittedBytes() throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("reference.json")
    var writable = true
    let store = try ReferenceWindowStore(file: file, writeAccess: { writable })
    let state = ReferenceWindowState(
      id: UUID(), frame: CGRect(x: -1200, y: 130, width: 380, height: 420))
    try store.save([state])
    XCTAssertEqual(try ReferenceWindowStore(file: file).items, [state])
    let bytes = try Data(contentsOf: file)
    writable = false
    XCTAssertThrowsError(try store.save([]))
    XCTAssertEqual(store.items, [state])
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
  func testInvalidSettingsAndSymlinksNeverOverwriteExistingMetadata() throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("reference.json")
    let store = try ReferenceWindowStore(file: file)
    let state = ReferenceWindowState(id: UUID(), frame: CGRect(x: 0, y: 0, width: 380, height: 360))
    try store.save([state])
    let bytes = try Data(contentsOf: file)
    for value in [Double.nan, -.infinity, 0.0, 4.0] {
      var bad = state
      bad.frame.size.width = value
      XCTAssertThrowsError(try store.save([bad]))
    }
    XCTAssertThrowsError(try store.save([state, state]))
    let five = (0..<5).map { _ in ReferenceWindowState(id: UUID(), frame: state.frame) }
    XCTAssertThrowsError(try store.save(five))
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    let link = root.appendingPathComponent("link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try ReferenceWindowStore(file: link))
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
  func testGeometryRecoversOffscreenWindowOnNegativeOriginAndSmallDisplay() {
    let left = CGRect(x: -1920, y: 32, width: 1920, height: 1024)
    let right = CGRect(x: 0, y: 90, width: 1512, height: 859)
    let old = CGRect(x: -1800, y: 600, width: 600, height: 500)
    let adjusted = ReferenceWindowLayout.constrain(old, to: [left, right])
    XCTAssertTrue(left.insetBy(dx: 12, dy: 12).contains(adjusted))
    XCTAssertLessThan(adjusted.maxX, 0)
    let recovered = ReferenceWindowLayout.constrain(old, to: [right])
    XCTAssertTrue(right.insetBy(dx: 12, dy: 12).contains(recovered))
    let tiny = CGRect(x: 0, y: 30, width: 240, height: 220)
    XCTAssertTrue(
      tiny.insetBy(dx: 12, dy: 12).contains(ReferenceWindowLayout.constrain(old, to: [tiny])))
  }
  func testDragPolicyIsExactAndFailedOrExternalDropsAreNoOps() {
    let id = UUID()
    let other = UUID()
    let transaction = PinDragTransaction(itemID: id, intent: .reference)
    let pins: Set<UUID> = [id, other]
    func action(_ data: Data, _ target: PinDropTarget) -> PinDropAction {
      PinDragPolicy.action(transaction: transaction, payload: data, pinnedIDs: pins, target: target)
    }
    XCTAssertEqual(action(transaction.payload, .trash), .unpin(id))
    XCTAssertEqual(action(transaction.payload, .pin(other)), .reorder(id, other))
    XCTAssertEqual(action(transaction.payload, .pin(id)), .none)
    XCTAssertEqual(action(transaction.payload, .pin(UUID())), .none)
    XCTAssertEqual(
      action(transaction.payload, .reference(CGPoint(x: -300, y: 400))),
      .reference(id, CGPoint(x: -300, y: 400)))
    for target in [
      PinDropTarget.cancelled, .externalCopy, .reference(CGPoint(x: Double.nan, y: 0)),
    ] {
      XCTAssertEqual(action(transaction.payload, target), .none)
    }
    XCTAssertEqual(
      action(PinDragTransaction(itemID: id, intent: .reference).payload, .trash), .none)
    XCTAssertEqual(action(Data(repeating: 65, count: 10_000), .trash), .none)
    let export = PinDragTransaction(itemID: id, intent: .exportCopy)
    for target in [PinDropTarget.trash, .pin(other), .reference(.zero)] {
      XCTAssertEqual(
        PinDragPolicy.action(
          transaction: export, payload: export.payload, pinnedIDs: pins, target: target), .none)
    }
    XCTAssertEqual(
      PinDragPolicy.action(
        transaction: transaction, payload: transaction.payload, pinnedIDs: [other], target: .trash),
      .none)
  }
  func testSettingsChangedOutsideTheCoordinatorAreNotOverwritten() throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("reference.json")
    let store = try ReferenceWindowStore(file: file)
    try store.save([])
    let external = Data("externally changed metadata".utf8)
    try external.write(to: file)
    XCTAssertThrowsError(try store.save([]))
    XCTAssertEqual(try Data(contentsOf: file), external)
  }

  func testLegacyOpacityAndZoomAreIgnoredAndNotWrittenAgain() throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = ReferenceWindowState(
      id: UUID(), frame: CGRect(x: 120, y: 130, width: 308, height: 208))
    var legacy = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
    legacy["zoom"] = 2.5
    legacy["opacity"] = 0.25
    let file = root.appendingPathComponent("reference.json")
    try JSONSerialization.data(withJSONObject: [legacy]).write(to: file)
    let store = try ReferenceWindowStore(file: file)
    XCTAssertEqual(store.items, [state])
    try store.save(store.items)
    let data = try Data(contentsOf: file)
    let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    XCTAssertNil(saved[0]["zoom"])
    XCTAssertNil(saved[0]["opacity"])
    XCTAssertEqual(try ReferenceWindowStore(file: file).items, [state])
  }

}
