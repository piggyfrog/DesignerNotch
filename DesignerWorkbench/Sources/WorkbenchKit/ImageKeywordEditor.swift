import SwiftUI
import IslandCore

@MainActor struct KeywordEditorDraft {
  let original: [String]?
  private(set) var tags: [String]
  private(set) var error: String?
  var input = "" {
    didSet { if input != oldValue { error = nil } }
  }

  init(tags: [String]?) {
    original = tags
    self.tags = tags ?? []
  }

  var hasInput: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var hasChanges: Bool { hasInput || tags != (original ?? []) }

  @discardableResult mutating func addInput() -> Bool {
    guard hasInput else { return true }
    guard let label = PinnedImageDescriptionStore.manualTag(input) else {
      error = "请输入简短标签。"
      return false
    }
    guard !tags.contains(where: {
      $0.compare(label, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }) else {
      error = "标签已存在。"
      return false
    }
    guard tags.count < PinnedImageDescriptionStore.maximumTags else {
      error = "最多可添加 \(PinnedImageDescriptionStore.maximumTags) 个标签。"
      return false
    }
    tags.append(label)
    input = ""
    return true
  }

  mutating func move(_ tag: String, up: Bool) {
    guard let index = tags.firstIndex(of: tag) else { return }
    let target = up ? index - 1 : index + 1
    guard tags.indices.contains(target) else { return }
    tags.swapAt(index, target)
  }

  mutating func remove(_ tag: String) {
    guard let index = tags.firstIndex(of: tag) else { return }
    tags.remove(at: index)
    error = nil
  }

  mutating func save(using write: ([String], [String]?) throws -> Void) -> Bool {
    guard addInput() else { return false }
    guard tags != (original ?? []) else { return true }
    do {
      try write(tags, original)
      return true
    } catch CocoaError.fileWriteFileExists {
      error = "标签已更改，请重新打开后再编辑。"
    } catch {
      self.error = "无法保存标签，请重试。"
    }
    return false
  }
}

@MainActor struct ImageKeywordEditor: View {
  @Environment(\.dismiss) private var dismiss
  let item: ShelfItem
  let model: WorkbenchModel
  let file: URL?
  let revision: UInt64
  let save: ([String], [String]?) throws -> Void
  @State private var draft: KeywordEditorDraft
  @State private var revealTag: String?
  @FocusState private var editing: Bool

  init(item: ShelfItem, model: WorkbenchModel, file: URL?, revision: UInt64, tags: [String]?,
    save: @escaping ([String], [String]?) throws -> Void
  ) {
    self.item = item
    self.model = model
    self.file = file
    self.revision = revision
    self.save = save
    _draft = State(initialValue: KeywordEditorDraft(tags: tags))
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
        .imageCopyMenu(item: item, model: model, enabled: file != nil)
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(ShelfGalleryCategory.kind(of: item) == .videos ? "视频标签" : "图片标签").font(.headline)
            Text("\(draft.tags.count)/\(PinnedImageDescriptionStore.maximumTags)")
              .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
              .accessibilityLabel("已添加 \(draft.tags.count) 个标签，最多 \(PinnedImageDescriptionStore.maximumTags) 个")
          }
          WorkbenchFittingText(item.title).font(.caption).foregroundStyle(LibraryStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      HStack(spacing: 8) {
        TextField("添加标签", text: $draft.input)
          .textFieldStyle(.plain).focused($editing)
          .onSubmit(add)
          .padding(.horizontal, 10).frame(height: 28)
          .libraryField(focused: editing)
        Button("添加", action: add)
          .buttonStyle(LibraryButtonStyle())
          .disabled(!draft.hasInput)
      }
      if !draft.tags.isEmpty { tagList }
      HStack(spacing: 8) {
        if let error = draft.error {
          WorkbenchFittingText(error, lines: 2, truncation: .tail)
            .font(.caption).foregroundStyle(.orange)
        }
        Spacer(minLength: 0)
        Button("取消") { dismiss() }
          .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
        Button("保存标签") {
          if draft.save(using: save) { dismiss() }
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .primary))
        .disabled(!draft.hasChanges)
      }
    }
    .padding(20)
    .frame(width: 390)
    .background(LibraryStyle.panel)
    .preferredColorScheme(.dark)
  }

  private var tagList: some View {
    let rowHeight: CGFloat = 30
    let spacing: CGFloat = 4
    let rows = CGFloat(min(6, draft.tags.count))
    return ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: spacing) {
          ForEach(draft.tags, id: \.self) { tag in
            HStack(spacing: 2) {
              WorkbenchFittingText(tag, truncation: .tail)
                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
              moveButton(tag, up: true)
              moveButton(tag, up: false)
              Button { draft.remove(tag) } label: { WorkbenchGlyph(.close, size: 11) }
                .help("移除标签「\(tag)」").accessibilityLabel("移除标签「\(tag)」")
            }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 0, cornerRadius: 5))
            .padding(.leading, 10).padding(.trailing, 4)
            .frame(height: rowHeight)
            .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
          }
        }
      }
      .frame(height: rows * (rowHeight + spacing) - spacing)
      .onChange(of: draft.tags) { old, new in
        if let revealTag { proxy.scrollTo(revealTag) }
        else if new.count > old.count, let last = new.last { proxy.scrollTo(last, anchor: .bottom) }
        revealTag = nil
      }
    }
  }

  private func moveButton(_ tag: String, up: Bool) -> some View {
    let edge = tag == (up ? draft.tags.first : draft.tags.last)
    let title = (up ? "上移" : "下移") + "「\(tag)」"
    return Button {
      revealTag = tag
      draft.move(tag, up: up)
    } label: {
      WorkbenchGlyph(up ? .collapse : .openBelow, size: 11)
    }
    .disabled(edge)
    .help(edge ? (up ? "已在最上方" : "已在最下方") : title)
    .accessibilityLabel(title)
  }

  private func add() {
    draft.addInput()
    editing = true
  }
}
