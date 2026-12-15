import AppKit
import IslandCore
import SwiftUI

struct ImageDescriptionView: View {
  @ObservedObject var coordinator: ImagePromptCoordinator
  @State private var confirmingRemoval = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let item = coordinator.selectedItem {
        HStack(spacing: 12) {
          GalleryThumbnail(file: coordinator.selectedFile, revision: 0)
            .frame(width: 56, height: 56)
            .imageCopyMenu(when: ShelfGalleryCategory.kind(of: item) == .images,
              enabled: coordinator.selectedFile != nil) { coordinator.copySelectedImage() }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            Text("图片描述").font(.headline)
            Text(item.title).lineLimit(1).foregroundStyle(.secondary)
          }
          Spacer()
          Button("关闭") { coordinator.dismiss() }.keyboardShortcut(.cancelAction)
        }
      }

      TextEditor(text: $coordinator.draft)
        .font(.body)
        .scrollContentBackground(.hidden)
        .padding(8)
        .frame(minHeight: 140, idealHeight: 190)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("图片描述")
        .disabled(coordinator.job == .draft || !coordinator.mayEditTags)

      if !coordinator.displayedTags.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 5) {
            ForEach(coordinator.displayedTags, id: \.self) { tag in
              Text(tag).font(.caption)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.white.opacity(0.09), in: Capsule())
            }
          }
        }.scrollIndicators(.hidden)
      }

      if let notice = coordinator.notice {
        Text(notice).font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !coordinator.installed || !coordinator.available || coordinator.showsModelInstallation {
        PromptModelInstallationView(coordinator: coordinator)
      }
      if coordinator.installed && coordinator.available {
        modelControls
      }
      Divider()
      HStack {
        Button("复制描述") { ClipboardWriter.write(coordinator.draft) }
          .disabled(coordinator.draft.isEmpty)
        Spacer()
        Button("保存描述") { coordinator.saveDraft() }
          .disabled(!coordinator.canSaveDescription || coordinator.job == .draft)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(width: min(540, (NSScreen.main?.visibleFrame.width ?? 1024) - 44))
    .background(Color(nsColor: WorkbenchAppearance.opaqueBackground))
    .preferredColorScheme(.dark)
    .confirmationDialog("移除本地 Qwen 模型？", isPresented: $confirmingRemoval) {
      Button("移除模型", role: .destructive) { coordinator.removeModel() }
    }
  }

  private var modelControls: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        modelLabel
        Spacer(minLength: 6)
        modelActions
      }
      VStack(alignment: .leading, spacing: 6) {
        modelLabel
        HStack(spacing: 8) { modelActions }
      }
    }
  }

  private var modelLabel: some View {
    let model = ImagePromptCoordinator.modelID
    return Text(model.title)
      .font(.caption).foregroundStyle(.secondary)
  }

  @ViewBuilder private var modelActions: some View {
    if coordinator.job == .draft {
      ProgressView().controlSize(.small)
      Button("取消") { coordinator.cancel() }
    } else {
      Button(coordinator.savedDescription == nil ? "生成描述和标签" : "重新生成") {
        coordinator.generateDraft()
      }.disabled(coordinator.isBusy || !coordinator.mayEditTags)
      Menu {
        Button("移除模型…", role: .destructive) { confirmingRemoval = true }
      } label: {
        WorkbenchGlyph(.more, size: 14)
      }
      .menuStyle(.borderlessButton).fixedSize()
      .disabled(coordinator.isBusy).accessibilityLabel("本地模型选项")
    }
  }
}
