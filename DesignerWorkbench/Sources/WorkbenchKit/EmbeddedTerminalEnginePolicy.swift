@preconcurrency import SwiftTerm

/// Shared by the native adapter and headless escape-sequence regression tests.
enum EmbeddedTerminalEnginePolicy {
  static func configure(_ terminal: SwiftTerm.Terminal) {
    terminal.silentLog = true
    terminal.registerOscHandler(code: 52) { _ in }
    terminal.registerOscHandler(code: 1337) { _ in }
  }
}
