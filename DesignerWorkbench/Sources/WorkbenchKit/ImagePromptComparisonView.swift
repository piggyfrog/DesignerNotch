import AppKit
import IslandCore
import SwiftUI

struct MediaDescriptionView: View {
  @ObservedObject var coordinator: ImagePromptCoordinator
  var onSave: (ImagePromptCoordinator.MetadataEdit) -> Void = { _ in }
  @State private var receipt: ImagePromptCoordinator.MetadataEdit?
  @State private var confirmingRemoval = false
  @State private var confirmingDiscard = false
  @State private var confirmingReplacement = false
  @FocusState private var editing: Bool

  private var online: Bool { coordinator.selectedItem?.onlineImage != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let item = coordinator.selectedItem {
        HStack(spacing: 12) {
          if coordinator.editingVideo {
            LibraryVideoPoster(file: coordinator.selectedFile, revision: 0, cropsToFill: true)
              .frame(width: 56, height: 56)
              .clipShape(RoundedRectangle(cornerRadius: 8))
              .accessibilityHidden(true)
          } else {
            GalleryThumbnail(file: coordinator.selectedFile, revision: 0)
              .frame(width: 56, height: 56)
              .imageCopyMenu(when: true, enabled: coordinator.selectedFile != nil) { coordinator.copySelectedImage() }
              .clipShape(RoundedRectangle(cornerRadius: 8))
              .accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 4) {
            Text(coordinator.descriptionTitle).font(.headline).accessibilityAddTraits(.isHeader)
            WorkbenchFittingText(item.title).foregroundStyle(LibraryStyle.muted)
          }
          Spacer()
          Button("关闭") {
            if coordinator.hasDraftEdits { confirmingDiscard = true }
            else { coordinator.dismiss() }
          }
          .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
          .confirmationDialog("放弃未保存的描述？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { coordinator.dismiss() }
            Button("继续编辑", role: .cancel) { editing = true }
          }
        }
      }

      TextEditor(text: $coordinator.draft)
        .font(.body)
        .scrollContentBackground(.hidden)
        .padding(8)
        .frame(height: 170)
        .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
          RoundedRectangle(cornerRadius: 8)
            .strokeBorder(editing ? LibraryStyle.accent.opacity(0.74) : LibraryStyle.stroke)
            .allowsHitTesting(false)
        }
        .focused($editing)
        .accessibilityLabel(coordinator.descriptionTitle)
        .disabled(coordinator.job == .draft || !coordinator.mayEditTags)

      if !coordinator.displayedTags.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 5) {
            ForEach(coordinator.displayedTags, id: \.self) { tag in
              Text(tag).font(.caption)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(LibraryStyle.selection, in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(LibraryStyle.accent)
            }
          }
        }.scrollIndicators(.hidden)
      }

      if !online {
        if !coordinator.installed || !coordinator.available || coordinator.showsModelInstallation {
          PromptModelInstallationView(coordinator: coordinator)
        }
        if coordinator.installed && coordinator.available { modelControls }
      }
      LibraryStyle.divider
      HStack(spacing: 9) {
        Button("复制描述") { ClipboardWriter.write(coordinator.draft) }
          .buttonStyle(LibraryButtonStyle())
          .disabled(coordinator.draft.isEmpty)
        if let receipt, coordinator.matchesMetadataEdit(receipt) {
          Button { undo(receipt) } label: {
            Image(systemName: "arrow.uturn.backward")
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet, padding: 0))
          .help("撤销本次描述保存")
          .accessibilityLabel("撤销本次描述保存")
          .disabled(coordinator.job == .draft || coordinator.hasDraftEdits || !coordinator.mayEditTags)
        }
        Spacer(minLength: 0)
        if let problem = coordinator.draftProblem {
          Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else if let notice = coordinator.notice {
          Text(notice).font(.caption).foregroundStyle(LibraryStyle.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        Button("保存描述") {
          if let saved = coordinator.saveDraft() {
            receipt = saved
            onSave(saved)
          }
        }
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .disabled(!coordinator.canSaveDescription)
          .fixedSize().keyboardShortcut("s")
          .help("保存描述  ⌘S")
      }
    }
    .padding(18)
    .frame(width: min(540, (NSScreen.main?.visibleFrame.width ?? 1024) - 44))
    .background(LibraryStyle.chrome)
    .preferredColorScheme(.dark)
    .interactiveDismissDisabled(coordinator.hasDraftEdits)
    .onAppear { editing = coordinator.mayEditTags }
    .confirmationDialog("移除本地 Qwen 模型？", isPresented: $confirmingRemoval) {
      Button("移除模型", role: .destructive) { coordinator.removeModel() }
    } message: {
      Text("只移除当前资料库的 Qwen 文件。素材、名称、标签和描述都会保留。")
    }
  }

  private func undo(_ change: ImagePromptCoordinator.MetadataEdit) {
    if coordinator.undoDraftSave(change) { receipt = nil }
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
        if coordinator.hasDraftEdits { confirmingReplacement = true }
        else { coordinator.generateDraft() }
      }
      .disabled(coordinator.isBusy || !coordinator.mayEditTags)
      .confirmationDialog("用生成结果替换未保存的描述？", isPresented: $confirmingReplacement,
        titleVisibility: .visible) {
        Button("继续生成") { coordinator.generateDraft() }
        Button("取消", role: .cancel) {}
      }
      Menu {
        Button("移除模型…", role: .destructive) { confirmingRemoval = true }
      } label: {
        WorkbenchGlyph(.more, size: 14)
      }
      .menuStyle(.borderlessButton).fixedSize()
      .disabled(!coordinator.canRemoveModel).accessibilityLabel("本地模型选项")
    }
  }
}
