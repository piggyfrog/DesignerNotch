import SwiftTerm
import XCTest

@testable import WorkbenchKit

private final class EmbeddedEngineDelegate: TerminalDelegate {
  var replies: [[UInt8]] = []
  var clipboardReads = 0, clipboardWrites = 0, transfers = 0
  func clipboardRead(source: Terminal) -> Data? {
    clipboardReads += 1
    return Data("TEST-private".utf8)
  }
  func clipboardCopy(source: Terminal, content: Data) { clipboardWrites += 1 }
  func iTermContent(source: Terminal, content: ArraySlice<UInt8>) { transfers += 1 }
  func send(source: Terminal, data: ArraySlice<UInt8>) { replies.append(Array(data)) }
}
final class EmbeddedTerminalEngineTests: XCTestCase {
  func testANSIUnicodeCursorAndAlternateScreenUseRealTerminalEmulator() throws {
    let delegate = EmbeddedEngineDelegate()
    let terminal = Terminal(
      delegate: delegate, options: TerminalOptions(cols: 30, rows: 6, scrollback: 10))
    terminal.silentLog = true
    terminal.feed(text: "TEST \u{1b}[31mRED\u{1b}[0m\r\n中文 café")
    XCTAssertEqual(terminal.getCharacter(col: 0, row: 0), "T")
    XCTAssertEqual(terminal.getCharacter(col: 5, row: 0), "R")
    XCTAssertEqual(terminal.getCharacter(col: 0, row: 1), "中")
    terminal.feed(text: "\u{1b}[1;1HX")
    XCTAssertEqual(terminal.getCharacter(col: 0, row: 0), "X")
    terminal.feed(text: "\u{1b}[?1049hALT")
    terminal.feed(text: "\u{1b}[?1049l")
    XCTAssertEqual(terminal.getCharacter(col: 0, row: 0), "X")
    terminal.resize(cols: 50, rows: 10)
    XCTAssertEqual(terminal.getDims().cols, 50)
    XCTAssertEqual(terminal.getDims().rows, 10)
    terminal.feed(text: "\u{1b}[6n")
    XCTAssertFalse(delegate.replies.isEmpty)
  }
  func testHostDisablesClipboardAndFileEscapeHandlersWithoutPastingOrProcesses() {
    let delegate = EmbeddedEngineDelegate()
    let terminal = Terminal(delegate: delegate)
    terminal.silentLog = true
    EmbeddedTerminalEnginePolicy.configure(terminal)
    XCTAssertTrue(terminal.silentLog)
    terminal.feed(text: "\u{1b}]52;c;VEVTVC1jbGlwYm9hcmQ=\u{7}")
    for byte in "\u{1b}]52;c;?\u{7}".utf8 { terminal.feed(byteArray: [byte]) }
    terminal.feed(text: "\u{1b}]1337;File=name=VEVTVA==:VEVTVA==\u{7}")
    XCTAssertEqual(delegate.clipboardReads, 0)
    XCTAssertEqual(delegate.clipboardWrites, 0)
    XCTAssertEqual(delegate.transfers, 0)
    XCTAssertTrue(delegate.replies.isEmpty)
  }
}
