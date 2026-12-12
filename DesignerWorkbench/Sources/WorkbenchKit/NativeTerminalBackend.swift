import AppKit
import IslandCore
@preconcurrency import SwiftTerm

@MainActor final class NativeTerminalCanvas: SwiftTerm.TerminalView {
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
  override func copy(_ sender: Any) {
    guard let text = getSelection() else { return }
    ClipboardWriter.write(text)
  }
}

@MainActor
final class NativeTerminalBackend: EmbeddedTerminalBackend, @preconcurrency TerminalViewDelegate {
  let canvas: NativeTerminalCanvas
  var view: NSView { canvas }
  var onExit: ((Int32?) -> Void)?
  var onIssue: ((String) -> Void)?
  private let transport: any EmbeddedPTYTransport
  init(transport: any EmbeddedPTYTransport = NativeEmbeddedPTY()) {
    self.transport = transport
    let options = TerminalOptions(
      cols: 80, rows: 24, termName: "xterm-256color", cursorStyle: .steadyBar, scrollback: 500,
      enableSixelReported: false, kittyImageCacheLimitBytes: 8 * 1024 * 1024)
    canvas = NativeTerminalCanvas(
      frame: CGRect(x: 0, y: 0, width: 720, height: 400),
      font: .monospacedSystemFont(ofSize: 13, weight: .regular), options: options)
    canvas.nativeBackgroundColor = .black
    canvas.nativeForegroundColor = NSColor(white: 0.9, alpha: 1)
    canvas.terminalDelegate = self
    EmbeddedTerminalEnginePolicy.configure(canvas.getTerminal())
    transport.onOutput = { [weak self] in self?.canvas.feed(byteArray: $0[...]) }
    transport.onExit = { [weak self] in self?.onExit?($0) }
    transport.onIssue = { [weak self] in self?.onIssue?($0) }
  }
  func start(_ launch: EmbeddedShellLaunch) -> Bool {
    let dimensions = canvas.getTerminal().getDims()
    return transport.start(launch, cols: dimensions.cols, rows: dimensions.rows)
  }
  func end() { transport.end() }
  func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
    transport.resize(cols: newCols, rows: newRows)
  }
  func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { transport.send(data) }
  func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
  func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
  func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
  func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {}
  func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {}
  func clipboardRead(source: SwiftTerm.TerminalView) -> Data? { nil }
  func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
  func bell(source: SwiftTerm.TerminalView) {}
}
