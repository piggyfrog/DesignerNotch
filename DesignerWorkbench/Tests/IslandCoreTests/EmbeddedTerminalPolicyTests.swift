import XCTest

@testable import IslandCore

final class EmbeddedTerminalPolicyTests: XCTestCase {
  func testTeardownNeverSignalsInvalidReapedOrOtherSessionPID() {
    var child = OwnedTerminalChild()
    for invalid: Int32 in [-1, 0, 1] { XCTAssertFalse(child.attach(invalid)) }
    XCTAssertNil(child.beginEnding())
    XCTAssertTrue(child.attach(12345))
    XCTAssertFalse(child.attach(23456))
    XCTAssertNil(child.killCandidate(expected: 12345))
    XCTAssertEqual(child.beginEnding(), 12345)
    XCTAssertNil(child.beginEnding())
    XCTAssertNil(child.killCandidate(expected: 23456))
    XCTAssertFalse(child.didReap(23456))
    XCTAssertEqual(child.killCandidate(expected: 12345), 12345)
    XCTAssertTrue(child.didReap(12345))
    XCTAssertNil(child.killCandidate(expected: 12345))
    XCTAssertTrue(child.attach(23456))
    XCTAssertEqual(child.beginEnding(), 23456)
    XCTAssertNil(child.killCandidate(expected: 12345))
  }
  func testIsolatedShellHasNoCommandAndOnlyExplicitEnvironment() throws {
    let spec = try XCTUnwrap(
      EmbeddedShellLaunch(
        home: "/Users/TEST", username: "TEST", configurationDirectory: "/tmp/TEST-zsh"))
    XCTAssertEqual(spec.executable, "/bin/zsh")
    XCTAssertEqual(spec.arguments, ["-f", "-i"])
    XCTAssertFalse(spec.arguments.contains("-c"))
    XCTAssertFalse(spec.arguments.contains("-l"))
    let environment = Dictionary(
      uniqueKeysWithValues: spec.environment.map { item -> (String, String) in
        let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(parts[0]), String(parts[1]))
      })
    XCTAssertEqual(
      Set(environment.keys),
      Set([
        "TERM", "COLORTERM", "PATH", "HOME", "USER", "LOGNAME", "LANG", "HISTFILE", "HISTSIZE",
        "SAVEHIST", "ZDOTDIR",
      ]))
    XCTAssertEqual(environment["ZDOTDIR"], "/tmp/TEST-zsh")
    XCTAssertEqual(environment["HISTFILE"], "/dev/null")
    XCTAssertEqual(environment["HISTSIZE"], "0")
    XCTAssertEqual(environment["SAVEHIST"], "0")
    XCTAssertEqual(spec.directory, "/Users/TEST")
  }
  func testInvalidEnvironmentInputsAndExtremeResizeAreSafe() {
    XCTAssertNil(
      EmbeddedShellLaunch(home: "relative", username: "TEST", configurationDirectory: "/tmp/test"))
    XCTAssertNil(
      EmbeddedShellLaunch(
        home: "/Users/TEST", username: "TEST\nINJECTED=1", configurationDirectory: "/tmp/test"))
    XCTAssertNil(
      EmbeddedShellLaunch(
        home: "/Users/TEST", username: "TEST", configurationDirectory: "/tmp/a\0b"))
    let small = EmbeddedTerminalSize.clamped(cols: Int.min, rows: Int.min)
    let large = EmbeddedTerminalSize.clamped(cols: Int.max, rows: Int.max)
    XCTAssertEqual(small.cols, 10)
    XCTAssertEqual(small.rows, 4)
    XCTAssertEqual(large.cols, 240)
    XCTAssertEqual(large.rows, 120)
  }
}
