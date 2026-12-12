import XCTest

@testable import IslandCore

final class CodexBoundaryRegressionTests: XCTestCase {
  func frame(_ value: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: value)
  }
  func initialized() throws -> CodexReadOnlyProtocol {
    var wire = CodexReadOnlyProtocol()
    _ = wire.begin()
    _ = wire.accept(try frame(["id": 1, "result": [:]]))
    return wire
  }
  func testBooleanResponseIDCannotInitializeAConnection() throws {
    var wire = CodexReadOnlyProtocol()
    _ = wire.begin()
    XCTAssertTrue(wire.accept(try frame(["id": true, "result": [:]])).isEmpty)
    XCTAssertFalse(wire.initialized)
    _ = wire.accept(try frame(["id": 1, "result": [:]]))
    XCTAssertTrue(wire.initialized)
  }
  func testMissingOrFutureActiveFlagsAreNotGuessedAsRunning() {
    XCTAssertEqual(AgentState.parse(["type": "active"]), .unavailable)
    XCTAssertEqual(
      AgentState.parse(["type": "active", "activeFlags": ["futureFlag"]]), .unavailable)
    XCTAssertEqual(AgentState.parse(["type": "active", "activeFlags": [] as [String]]), .running)
  }
  func testOversizedThreadIDIsNotEchoedIntoAnotherRequest() throws {
    var wire = try initialized()
    let outgoing = wire.accept(
      try frame(["id": 2, "result": ["data": [String(repeating: "a", count: 2048)]]]))
    XCTAssertTrue(outgoing.isEmpty)
    XCTAssertFalse(wire.initialized)
    XCTAssertNotNil(wire.errorMessage)
  }
  func testSingleHugeGraphemeCannotBypassTitleByteLimit() throws {
    var wire = try initialized()
    _ = wire.accept(try frame(["id": 2, "result": ["data": ["test"]]]))
    let title = "A" + String(repeating: "\u{0301}", count: 2048)
    _ = wire.accept(
      try frame([
        "id": 3, "result": ["thread": ["id": "test", "name": title, "status": ["type": "idle"]]],
      ]))
    XCTAssertLessThanOrEqual(try XCTUnwrap(wire.tasks.first).title.utf8.count, 1024)
  }
}
