import SwiftUI
import WorkbenchKit

struct NotchStripActions: View {
  let panel: DesignerNotchPanel
  @ObservedObject var session: WorkbenchSession
  @ObservedObject var prompts: ImagePromptCoordinator
  let left: Bool

  var body: some View {
    HStack(spacing: 4) {
      if left {
        tool(
          "关闭全部悬浮参考图",
          detail: session.referenceOpenCount == 0 ? "暂无打开的参考图" : nil,
          glyph: {
            WorkbenchGlyph(.closeWindows, size: 14)
          }, action: { _ = session.closeAllReferenceWindows() }
        )
        .disabled(session.referenceOpenCount == 0)

        descriptionTool
      } else {
        tool(
          "清空图钉栏",
          detail: session.clearPinnedImagesHelp,
          glyph: {
            WorkbenchGlyph(.trash, size: 14)
          }, action: { _ = session.clearPinnedImages() }
        )
        .disabled(session.pinnedImageCount == 0 || session.isImporting)

        tool(
          "展开主界面",
          glyph: {
            WorkbenchGlyph(.expand, size: 14)
          }, action: { panel.expand(pinned: false) })
      }
    }
    .padding(4)
    .background(.black, in: IslandAccessoryShape.stripActions)
    .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(IslandAccessoryHover(shape: .stripActions, changed: panel.hover))
    .preferredColorScheme(.dark)
  }

  @ViewBuilder private var descriptionTool: some View {
    switch prompts.pinDescriptionAction {
    case .cancel:
      tool("取消生成固定图片信息", detail: prompts.pinnedDescriptionStatus,
        glyph: { ProgressView().controlSize(.small).scaleEffect(0.8) },
        action: prompts.cancelPinnedImageDescriptions)
    case .showInstallation:
      tool("查看本地模型安装选项", glyph: { WorkbenchGlyph(.tag, size: 14) }) {
        guard prompts.pinDescriptionAction == .showInstallation else { return }
        prompts.describePinnedImages()
        panel.selectFunction(1)
      }
    case .generate:
      tool("补全固定图片的标签和描述", glyph: { WorkbenchGlyph(.tag, size: 14) },
        action: prompts.describePinnedImages)
    case .disabled(let reason):
      tool("补全固定图片的标签和描述", detail: reason, glyph: { WorkbenchGlyph(.tag, size: 14) },
        action: {}).disabled(true)
    }
  }

  private func tool<Glyph: View>(
    _ title: String, detail: String? = nil, @ViewBuilder glyph: () -> Glyph,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      glyph().font(.system(size: 14, weight: .medium))
        .frame(width: 28, height: 28)
    }
    .buttonStyle(IslandRoundButtonStyle())
    .help(detail.map { title + "\n" + $0 } ?? title)
    .accessibilityLabel(title)
  }
}
