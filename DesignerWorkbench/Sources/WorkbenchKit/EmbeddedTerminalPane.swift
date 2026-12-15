import AppKit
import SwiftUI

public struct EmbeddedTerminalPane: View {
  @ObservedObject var terminal: EmbeddedTerminalSession
  private let usesOwnBackground: Bool
  private let collapse: () -> Void
  public init(
    terminal: EmbeddedTerminalSession, usesOwnBackground: Bool = true,
    collapse: @escaping () -> Void
  ) {
    self.terminal = terminal
    self.usesOwnBackground = usesOwnBackground
    self.collapse = collapse
  }
  public var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        WorkbenchGlyph(.terminal, size: 14).frame(width: 16, height: 16).accessibilityHidden(true)
        Text("终端").font(.system(size: 13, weight: .semibold))
        WorkbenchFittingText(status, truncation: .tail)
          .font(.caption.monospacedDigit())
          .foregroundStyle(terminal.phase == .failed ? Color.orange : LibraryStyle.muted)
        Spacer()
        if terminal.hasLiveSession {
          Button("结束会话") { terminal.requestClose() }
            .disabled(terminal.phase != .running)
            .help(terminal.phase == .ending ? "等待当前会话结束" : "确认后结束会话，正在运行的程序可能中断")
        } else {
          Button(terminal.phase == .failed ? "重试启动" : "新建会话") { terminal.open() }
            .help(startHelp)
        }
        Button(action: collapse) {
          WorkbenchGlyph(.collapse, size: 11).frame(width: 26, height: 26)
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
        .help(terminal.phase == .running ? "收起终端，会话继续运行" : "收起终端")
        .accessibilityLabel("收起终端")
      }
      .buttonStyle(LibraryButtonStyle(height: 26))
      .controlSize(.small)
      .padding(.horizontal, 16)
      .frame(height: 44)
      if let backend = terminal.backend {
        TerminalNativeHost(view: backend.view, focusRevision: terminal.focusRevision)
          .padding(8)
          .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
          .clipShape(RoundedRectangle(cornerRadius: 10))
          .overlay {
            RoundedRectangle(cornerRadius: 10)
              .strokeBorder(.white.opacity(0.12))
              .allowsHitTesting(false)
          }
          .padding(.horizontal, 12)
          .padding(.bottom, 12)
      } else {
        WorkbenchGlyph(.terminal, size: 24)
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      if let notice = terminal.notice, terminal.phase != .failed {
        WorkbenchFittingText(notice, lines: 2, truncation: .tail)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16)
          .padding(.bottom, 12)
      }
    }.foregroundStyle(.primary)
      .background {
        if usesOwnBackground { Color(nsColor: WorkbenchAppearance.opaqueBackground) }
      }
      .preferredColorScheme(.dark)
      .confirmationDialog(
        "结束终端会话？正在运行的程序可能被中断。", isPresented: $terminal.confirmingClose, titleVisibility: .visible
      ) {
        Button("结束会话", role: .destructive) { terminal.end() }
        Button("取消", role: .cancel) { terminal.cancelClose() }
      }
  }
  private var status: String {
    switch terminal.phase {
    case .idle: "未启动"
    case .running: "运行中"
    case .ending: "正在结束…"
    case .exited(let code): code.map { "退出码 \($0)" } ?? "已结束"
    case .failed: terminal.notice ?? "未能启动"
    }
  }
  private var startHelp: String {
    if terminal.phase == .failed { return "重新尝试启动岛内终端" }
    if case .exited = terminal.phase, terminal.backend != nil {
      return "新建会话将清空上次的终端输出"
    }
    return "在设计岛内新建终端会话"
  }
}
private struct TerminalNativeHost: NSViewRepresentable {
  let view: NSView
  let focusRevision: UInt64
  final class Coordinator { var focusRevision: UInt64? }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSView { view }
  func updateNSView(_ nsView: NSView, context: Context) {
    guard context.coordinator.focusRevision != focusRevision else { return }
    context.coordinator.focusRevision = focusRevision
    DispatchQueue.main.async { [weak nsView] in
      guard let nsView, let window = nsView.window, window.isVisible, window.isKeyWindow else {
        return
      }
      window.makeFirstResponder(nsView)
    }
  }
}
