import SwiftUI
import WorkbenchKit

struct NotchStripActions: View {
  @ObservedObject var panel: DesignerNotchPanel
  @ObservedObject var session: WorkbenchSession
  @ObservedObject var prompts: ImagePromptCoordinator
  let left: Bool

  var body: some View {
    HStack(spacing: 4) {
      if left {
        tool(
          "关闭全部悬浮参考图",
          glyph: {
            WorkbenchGlyph(.closeWindows, size: 14)
          }, action: { _ = session.closeAllReferenceWindows() }
        )
        .disabled(session.referenceOpenCount == 0)

        tool(
          prompts.isDescribingPinnedImages ? "取消打标" : "为固定图片生成标签",
          detail: prompts.pinnedDescriptionStatus,
          glyph: {
            if prompts.isDescribingPinnedImages {
              ProgressView().controlSize(.small).scaleEffect(0.8)
            } else {
              WorkbenchGlyph(.tag, size: 14)
            }
          },
          action: {
            if prompts.isDescribingPinnedImages {
              prompts.cancelPinnedImageDescriptions()
            } else {
              prompts.describePinnedImages()
            }
          }
        )
        .disabled(session.pinnedImageCount == 0 && !prompts.isDescribingPinnedImages)
      } else {
        tool(
          "清空图片栏",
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
    .background(.black, in: Capsule())
    .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onHover { panel.hover($0) }
    .preferredColorScheme(.dark)
  }

  private func tool<Glyph: View>(
    _ title: String, detail: String? = nil, @ViewBuilder glyph: () -> Glyph,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      glyph().font(.system(size: 14, weight: .medium))
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .help(detail.map { title + "\n" + $0 } ?? title)
    .accessibilityLabel(title)
  }
}
