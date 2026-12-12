import XCTest

@testable import IslandCore

final class CodexReadOnlyProtocolTests: XCTestCase {
  func frame(_ value: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: value)
  }
  func initialized() throws -> CodexReadOnlyProtocol {
    var wire = CodexReadOnlyProtocol()
    let start = wire.begin()
    XCTAssertEqual(start.first?["method"] as? String, "initialize")
    let out = wire.accept(try frame(["id": 1, "result": [:]]))
    XCTAssertEqual(
      out.compactMap { $0["method"] as? String }, ["initialized", "thread/loaded/list"])
    return wire
  }
  func testOnlySummaryReadsAndRealStateNotifications() throws {
    var wire = try initialized()
    let requests = wire.accept(try frame(["id": 2, "result": ["data": ["task1"]]]))
    XCTAssertEqual(requests.first?["method"] as? String, "thread/read")
    XCTAssertEqual((requests.first?["params"] as? [String: Any])?["includeTurns"] as? Bool, false)
    _ = wire.accept(
      try frame([
        "id": 3,
        "result": [
          "thread": [
            "id": "task1", "name": "Test task", "preview": "secret that must not be retained",
            "turns": [["secret": "do not retain"]],
            "status": ["type": "active", "activeFlags": []],
          ]
        ],
      ]))
    XCTAssertEqual(
      wire.tasks, [AgentTaskMetadata(id: "task1", title: "Test task", state: .running)])
    let ignored = wire.accept(
      try frame([
        "method": "item/commandExecution/requestApproval", "id": 4,
        "params": ["command": "sensitive"],
      ]))
    XCTAssertTrue(ignored.isEmpty)
    _ = wire.accept(
      try frame([
        "method": "thread/status/changed",
        "params": [
          "threadId": "task1", "status": ["type": "active", "activeFlags": ["waitingOnApproval"]],
        ],
      ]))
    XCTAssertEqual(wire.tasks.first?.state, .waitingApproval)
    _ = wire.accept(
      try frame([
        "method": "thread/status/changed",
        "params": ["threadId": "task1", "status": ["type": "idle"]],
      ]))
    XCTAssertEqual(wire.tasks.first?.state, .idle)
    XCTAssertFalse(String(describing: wire.tasks).contains("secret"))
  }
  func testMismatchedThreadAndUnsolicitedResponseNotAdopted() throws {
    var wire = try initialized()
    _ = wire.accept(try frame(["id": 2, "result": ["data": ["expected"]]]))
    _ = wire.accept(
      try frame(["id": 3, "result": ["thread": ["id": "other", "status": ["type": "active"]]]]))
    XCTAssertTrue(wire.tasks.isEmpty)
    _ = wire.accept(
      try frame([
        "id": 999, "result": ["thread": ["id": "expected", "status": ["type": "active"]]],
      ]))
    XCTAssertTrue(wire.tasks.isEmpty)
  }
  func testFailedProtocolClearsStatusAndStopsPolling() throws {
    var wire = try initialized()
    _ = wire.accept(try frame(["id": 2, "error": ["message": "private backend detail"]]))
    XCTAssertFalse(wire.initialized)
    XCTAssertTrue(wire.tasks.isEmpty)
    XCTAssertTrue(wire.poll().isEmpty)
    XCTAssertFalse(wire.errorMessage?.contains("private") ?? true)
  }
  func testPaginationBoundAndUnloadedTasksRemoved() throws {
    var wire = try initialized()
    let reads = wire.accept(try frame(["id": 2, "result": ["data": (0..<30).map { "t\($0)" }]]))
    XCTAssertEqual(reads.count, 20)
    XCTAssertEqual(wire.loadedCount, 30)
    for read in reads {
      let id = read["id"] as! Int
      let task = (read["params"] as! [String: Any])["threadId"] as! String
      _ = wire.accept(
        try frame(["id": id, "result": ["thread": ["id": task, "status": ["type": "idle"]]]]))
    }
    XCTAssertEqual(wire.tasks.count, 20)
    let query = try XCTUnwrap(wire.poll().first)
    _ = wire.accept(try frame(["id": query["id"]!, "result": ["data": [] as [String]]]))
    XCTAssertTrue(wire.tasks.isEmpty)
    XCTAssertTrue(wire.begin().count == 1)
    XCTAssertFalse(wire.initialized)
  }
  func testNewerNotificationWinsOverOlderReadSnapshot() throws {
    var wire = try initialized()
    _ = wire.accept(try frame(["id": 2, "result": ["data": ["task1"]]]))
    // A live status arrives while the initial metadata query is still pending.
    _ = wire.accept(
      try frame([
        "method": "thread/status/changed",
        "params": [
          "threadId": "task1", "status": ["type": "active", "activeFlags": ["waitingOnApproval"]],
        ],
      ]))
    _ = wire.accept(
      try frame([
        "id": 3,
        "result": ["thread": ["id": "task1", "status": ["type": "active", "activeFlags": []]]],
      ]))
    XCTAssertEqual(wire.tasks.first?.state, .waitingApproval)
  }

}
