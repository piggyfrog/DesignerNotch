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
        WorkbenchGlyph(.terminal, size: 14).frame(width: 16, height: 16)
        Text("终端").font(.system(size: 13, weight: .semibold))
        Text(status)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
        Spacer()
        if terminal.hasLiveSession {
          Button("结束会话") { terminal.requestClose() }.disabled(terminal.phase != .running)
        } else {
          Button("新建会话") { terminal.open() }
        }
        Button(action: collapse) {
          WorkbenchGlyph(.collapse, size: 11)
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 26)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
          .help("收起终端")
          .accessibilityLabel("收起终端")
      }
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
      if let notice = terminal.notice {
        Text(notice)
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
    case .exited(let code): code.map { "退出 \($0)" } ?? "已结束"
    case .failed: "未能启动"
    }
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
