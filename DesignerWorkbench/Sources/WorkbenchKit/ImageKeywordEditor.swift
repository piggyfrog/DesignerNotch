import SwiftUI
import IslandCore

@MainActor struct ImageKeywordEditor: View {
  @Environment(\.dismiss) private var dismiss
  let item: ShelfItem
  let file: URL?
  let revision: UInt64
  let original: [String]?
  let save: ([String], [String]?) throws -> Void
  @State private var tags: [String]
  @State private var input = ""
  @State private var error: String?

  init(item: ShelfItem, file: URL?, revision: UInt64, tags: [String]?,
    save: @escaping ([String], [String]?) throws -> Void
  ) {
    self.item = item
    self.file = file
    self.revision = revision
    original = tags
    self.save = save
    _tags = State(initialValue: tags ?? [])
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Group {
          if ShelfGalleryCategory.kind(of: item) == .videos {
            LibraryVideoPoster(file: file, revision: revision)
          } else {
            GalleryThumbnail(file: file, revision: revision)
          }
        }
        .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("素材标签").font(.headline)
          Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
      }

      HStack {
        TextField("添加关键词", text: $input).onSubmit(add)
        Button("添加", action: add).disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      if !tags.isEmpty {
        ScrollView {
          VStack(spacing: 4) {
            ForEach(Array(tags.enumerated()), id: \.element) { index, tag in
              HStack {
                Text(tag).lineLimit(1)
                Spacer()
                Button { tags.swapAt(index, index - 1) } label: { WorkbenchGlyph(.collapse) }
                  .disabled(index == 0).help("上移").accessibilityLabel("上移 \(tag)")
                Button { tags.swapAt(index, index + 1) } label: { WorkbenchGlyph(.openBelow) }
                  .disabled(index == tags.count - 1).help("下移").accessibilityLabel("下移 \(tag)")
                Button { tags.remove(at: index) } label: { WorkbenchGlyph(.close) }
                  .help("移除").accessibilityLabel("移除 \(tag)")
              }
              .buttonStyle(.borderless)
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
          }
        }
        .frame(height: min(220, CGFloat(tags.count) * 33))
      }
      if let error { Text(error).font(.caption).foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("保存标签") {
          do {
            try save(tags, original)
            dismiss()
          } catch {
            self.error = "无法保存标签。请重新打开素材后重试。"
          }
        }.disabled(tags == (original ?? []))
      }
    }
    .padding(20)
    .frame(width: 390)
    .background(Color(nsColor: WorkbenchAppearance.opaqueBackground))
    .preferredColorScheme(.dark)
  }

  private func add() {
    guard let label = PinnedImageDescriptionStore.manualTag(input) else {
      error = "请输入简短标签。"
      return
    }
    guard !tags.contains(where: {
      $0.compare(label, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }) else {
      error = "标签已存在。"
      return
    }
    guard tags.count < PinnedImageDescriptionStore.maximumTags else {
      error = "每项素材最多可保存 \(PinnedImageDescriptionStore.maximumTags) 个标签。"
      return
    }
    tags.append(label)
    input = ""
    error = nil
  }
}
