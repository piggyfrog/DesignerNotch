import IslandCore
import SwiftUI

/// Capture the record the user actually picked. A delayed sheet must not
/// silently begin editing a replacement file or a newly generated title.
struct LibraryRenameTarget: Hashable {
  let item: ShelfItem

  func hash(into hasher: inout Hasher) { hasher.combine(item.id) }

  @MainActor func unavailableReason(in model: WorkbenchModel, prompts: ImagePromptCoordinator) -> String? {
    guard model.mayWrite else {
      return model.libraryOperationActive ? "资料库操作进行中" : "资料库不可写"
    }
    if prompts.isRegeneratingAsset(item.id) { return "正在重新生成素材信息" }
    if model.downloadingOriginals.contains(item.id) { return "正在获取原图" }
    guard model.store?.item(withID: item.id) == item else { return "素材已变更，请关闭后重新打开。" }
    guard model.displayURL(for: item) != nil else { return "找不到素材文件。" }
    return nil
  }
}

struct LibraryRenameChange: Identifiable {
  let id = UUID()
  let before: ShelfItem
  let item: ShelfItem
}

@MainActor struct LibraryRenameSheet: View {
  let target: LibraryRenameTarget
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let finish: (LibraryRenameChange?) -> Void
  private let name: ShelfMediaName?
  @State private var draft: String
  @State private var failure: String?
  @FocusState private var editing: Bool

  init(target: LibraryRenameTarget, model: WorkbenchModel, prompts: ImagePromptCoordinator,
    finish: @escaping (LibraryRenameChange?) -> Void
  ) {
    self.target = target
    self.model = model
    self.prompts = prompts
    self.finish = finish
    let name = ShelfMediaName(target.item)
    self.name = name
    _draft = State(initialValue: name?.stem ?? "")
  }

  private var item: ShelfItem { target.item }

  var body: some View {
    let file = model.displayURL(for: item)
    let unavailable = target.unavailableReason(in: model, prompts: prompts)
    let result = Result { try name?.title(for: draft) }
    let title = try? result.get()
    let message = unavailable ?? failure ?? validationMessage(result)
    let canSave = unavailable == nil && title != nil && title != item.title && draft != name?.stem

    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Group {
          if name?.isVideo == true { LibraryVideoPoster(file: file, revision: model.assetRevision) }
          else { GalleryThumbnail(file: file, revision: model.assetRevision) }
        }
        .frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 8))
        .imageCopyMenu(item: item, model: model, enabled: file != nil && unavailable == nil)
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text(name?.isVideo == true ? "重命名视频" : "重命名图片").font(.headline)
          if let message {
            WorkbenchFittingText(message, lines: 2, truncation: .tail)
              .font(.caption).foregroundStyle(.orange)
          } else {
            WorkbenchFittingText(item.title).font(.caption).foregroundStyle(LibraryStyle.muted)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack(spacing: 6) {
        TextField("素材名称", text: $draft)
          .textFieldStyle(.plain).focused($editing)
          .accessibilityLabel("素材名称")
          .accessibilityHint(message ?? "仅更改灵感库中的显示名称，保留源文件")
          .onChange(of: draft) { _, _ in failure = nil }
        if let name, title == nil || title?.lowercased() != draft.lowercased() {
          Text(verbatim: name.suffix).font(.callout).foregroundStyle(LibraryStyle.muted)
            .fixedSize().help("扩展名保持不变")
        }
      }
      .padding(.horizontal, 10).frame(height: 32)
      .libraryField(focused: editing)
      HStack(spacing: 8) {
        if let original = name?.originalStem, original != name?.stem {
          Button("填入原名", systemImage: "clock.arrow.circlepath") {
            draft = original
            editing = true
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet, padding: 6))
          .disabled(unavailable != nil || draft == original)
          .help("填入「\(original)」，保存后生效")
        }
        Spacer(minLength: 0)
        Button("取消") { finish(nil) }
          .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
        Button("保存") {
          guard canSave else { return }
          do {
            let updated = try model.renameMedia(item, to: draft)
            finish(LibraryRenameChange(before: item, item: updated))
          } catch { failure = error.localizedDescription }
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .primary))
        .keyboardShortcut(.defaultAction)
        .help("只更改灵感库里的显示名称")
        .disabled(!canSave)
      }
    }
    .padding(20).frame(width: 414)
    .background(LibraryStyle.chrome)
    .onAppear { editing = true }
  }

  private func validationMessage(_ result: Result<String?, Error>) -> String? {
    switch result {
    case .failure(let error): error.localizedDescription
    case .success(nil): "该素材不支持重命名。"
    case .success: nil
    }
  }
}
