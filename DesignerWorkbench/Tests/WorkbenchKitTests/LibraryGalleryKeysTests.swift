import AppKit
import XCTest
@testable import WorkbenchKit

final class LibraryGalleryKeysTests: XCTestCase {
  @MainActor func testRepeatFindSelectsOnlyTheCommittedQueryInItsOwnWindow() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: .init(x: -6000, y: -5000, width: 280, height: 38),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let editor = NSTextView(frame: .init(x: 0, y: 0, width: 275, height: 38))
    window.contentView = editor
    let search = WorkbenchSearchEditor()
    XCTAssertTrue(window.makeFirstResponder(editor))
    editor.string = "橙色"
    let cursor = NSRange(location: 2, length: 0)
    editor.setSelectedRange(cursor)
    editor.isFieldEditor = true
    search.selectQuery("橙色")
    XCTAssertEqual(editor.selectedRange(), cursor)
    search.anchor = editor
    search.selectQuery("旧搜索")
    XCTAssertEqual(editor.selectedRange(), cursor)
    search.selectQuery("橙色")
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 2))
    let selection = NSRange(location: NSNotFound, length: 0)
    editor.setMarkedText("hai", selectedRange: .init(location: 3, length: 0), replacementRange: selection)
    XCTAssertTrue(editor.hasMarkedText())
    let marked = editor.selectedRange()
    search.selectQuery(editor.string)
    XCTAssertEqual(editor.selectedRange(), marked)
    XCTAssertTrue(editor.hasMarkedText())
    editor.insertText("海浪", replacementRange: selection)
    XCTAssertEqual(editor.string, "海浪")
    XCTAssertFalse(editor.hasMarkedText())
    editor.isFieldEditor = false
    editor.setSelectedRange(cursor)
    search.selectQuery("海浪")
    XCTAssertEqual(editor.selectedRange(), cursor)
  }

  func testVerticalMovementStaysInColumnAndHorizontalMovementFollowsThePicture() {
    let plan = ShelfGalleryLayout.plan(width: 314, aspectRatios: [0.5, 2, 2, 2, 2, 1])
    XCTAssertEqual(plan.columns.map { $0.map(\.index) }, [[0, 5], [1, 2, 3, 4]])
    XCTAssertEqual(plan.neighbor(of: 0, toward: .right), 2)
    XCTAssertEqual(plan.neighbor(of: 2, toward: .left), 0)
    XCTAssertEqual(plan.neighbor(of: 3, toward: .left), 0)
    XCTAssertEqual(plan.neighbor(of: 0, toward: .down), 5)
    XCTAssertEqual(plan.neighbor(of: 5, toward: .up), 0)
    XCTAssertEqual(plan.neighbor(of: 5, toward: .right), 4)
    XCTAssertEqual(plan.neighbor(of: 4, toward: .up), 3)
  }

  func testNoWrappingOrInvalidMovesInSparseColumns() {
    let plan = ShelfGalleryLayout.plan(width: 800, aspectRatios: [nil, 1])
    XCTAssertNil(plan.neighbor(of: 0, toward: .left))
    XCTAssertNil(plan.neighbor(of: 0, toward: .up))
    XCTAssertNil(plan.neighbor(of: 1, toward: .right))
    XCTAssertNil(plan.neighbor(of: 1, toward: .down))
    XCTAssertNil(plan.neighbor(of: -1, toward: .right))
    XCTAssertNil(plan.neighbor(of: 2, toward: .left))
    let empty = ShelfGalleryLayout.plan(width: 800, aspectRatios: [])
    XCTAssertNil(empty.neighbor(of: 0, toward: .down))
  }

  @MainActor func testOnlyPlainArrowsReturnAndSpaceAreConsumed() throws {
    func action(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [],
      type: NSEvent.EventType = .keyDown) throws -> LibraryGalleryKeys.Action? {
      let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero,
        modifierFlags: modifiers, timestamp: 1, windowNumber: 0, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
      return LibraryGalleryKeys.Action(event: event)
    }
    XCTAssertEqual(try action(126, [.function, .numericPad]), .move(.up))
    XCTAssertEqual(try action(49), .preview)
    XCTAssertEqual(try action(36), .open)
    XCTAssertEqual(try action(76), .open)
    for modifier in [NSEvent.ModifierFlags.shift, .option, .control, .command] {
      XCTAssertNil(try action(123, modifier))
      XCTAssertNil(try action(49, modifier))
    }
    XCTAssertNil(try action(126, type: .keyUp))
    for code: UInt16 in [8, 51, 53, 117] { XCTAssertNil(try action(code)) }
  }
}
