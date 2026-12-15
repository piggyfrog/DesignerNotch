import IslandCore
import SwiftUI

@MainActor struct LibraryRecentlyDeletedView: View {
  @ObservedObject var model: WorkbenchModel
  let dismiss: () -> Void
  @State private var selectedID: UUID?
  @State private var restored: String?
  @State private var failure: String?
  @State private var storage = ""

  var body: some View {
    let entries = model.deletedItems
    let selected = entries.first { $0.id == selectedID }
    let reason = unavailableReason(selected)
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .firstTextBaseline) {
        Text("最近删除").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Text(storage).font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      }
      LibraryStyle.divider
      if entries.isEmpty {
        LibraryEmptyState(title: "没有已删除的素材", symbol: "trash")
          .frame(minHeight: 220)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 5) {
              ForEach(entries) { entry in
                row(entry, selected: entry.id == selectedID)
              }
            }
            .padding(2)
          }
          .frame(height: CGFloat(min(5, entries.count)) * 63 - 1)
          .onChange(of: selectedID) { _, id in
            if let id { proxy.scrollTo(id) }
          }
        }
      }
      if let restored {
        Label {
          WorkbenchFittingText(restored, lines: 2)
        } icon: {
          Image(systemName: "checkmark.circle")
        }
        .font(.caption).foregroundStyle(LibraryStyle.accent)
      }
      if let failure {
        WorkbenchFittingText(failure, lines: 2, truncation: .tail)
          .font(.callout).foregroundStyle(.orange)
      }
      LibraryStyle.divider
      HStack(spacing: 8) {
        if let selected {
          if let reason {
            Text(reason).font(.caption).foregroundStyle(.orange)
          } else if selected.wasPinned {
            Text(pinHint).font(.caption).foregroundStyle(LibraryStyle.muted)
          }
        }
        Spacer(minLength: 8)
        Button("关闭", action: dismiss)
          .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
        if let selected {
          Button("恢复") { restore(selected) }
            .buttonStyle(LibraryButtonStyle(emphasis: .primary))
            .keyboardShortcut(.defaultAction)
            .disabled(reason != nil)
            .help(reason ?? "恢复「\(selected.item.title)」到灵感库")
            .accessibilityLabel("恢复「\(selected.item.title)」")
        }
      }
    }
    .padding(20).frame(width: 570)
    .background(LibraryStyle.chrome)
    .preferredColorScheme(.dark)
    .onChange(of: entries.map(\.id), initial: true) { previous, ids in
      selectedID = Self.selection(after: previous, current: ids, selected: selectedID)
      let bytes = model.deletedBytes
      let size = bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
      storage = "\(ids.count) 项 · \(size)"
    }
  }

  static func selection(after previous: [UUID], current: [UUID], selected: UUID?) -> UUID? {
    guard !current.isEmpty else { return nil }
    guard let selected else { return current.first }
    if current.contains(selected) { return selected }
    let index = previous.firstIndex(of: selected) ?? 0
    return current[min(index, current.count - 1)]
  }

  private var pinHint: String {
    guard model.pinsStore != nil else { return "图钉栏不可用，仅恢复素材" }
    return model.pinBarFull ? "图钉栏已满，仅恢复素材" : "同时恢复到图钉栏"
  }

  private func unavailableReason(_ selected: ShelfDeletedItem?) -> String? {
    guard let selected else { return nil }
    guard model.mayWrite else { return model.libraryOperationActive ? "资料库操作进行中" : "资料库不可写" }
    if selected.item.filename != nil && model.store?.fileURL(forDeleted: selected) == nil {
      return "找不到已删除的素材文件"
    }
    return nil
  }

  private func restore(_ entry: ShelfDeletedItem) {
    restored = nil
    failure = nil
    if model.restoreDeleted(entry.id) {
      let suffix = entry.wasPinned && !model.isPinned(entry.id) ? "，未恢复图钉" : ""
      restored = "已恢复「\(entry.item.title)」" + suffix
    } else {
      failure = model.error ?? "无法恢复这项素材，请重试。"
      model.error = nil
    }
  }

  private func row(_ entry: ShelfDeletedItem, selected: Bool) -> some View {
    Button {
      selectedID = entry.id
      restored = nil
      failure = nil
    } label: {
      HStack(spacing: 10) {
        DeletedAssetThumbnail(entry: entry, store: model.store)
        VStack(alignment: .leading, spacing: 4) {
          WorkbenchFittingText(entry.item.title)
            .font(.subheadline.weight(.medium)).foregroundStyle(LibraryStyle.text)
          HStack(spacing: 6) {
            if entry.wasPinned {
              Image(systemName: "pin.fill").foregroundStyle(LibraryStyle.accent)
                .help("删除前已固定到图钉栏")
            }
            Text(entry.deletedAt.formatted(date: .abbreviated, time: .shortened))
              .help("删除时间 \(entry.deletedAt.formatted(date: .complete, time: .standard))")
          }
          .font(.caption).foregroundStyle(LibraryStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "checkmark.circle.fill").foregroundStyle(LibraryStyle.accent)
          .opacity(selected ? 1 : 0).accessibilityHidden(true)
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: selected ? .selected : .quiet, height: 58, padding: 8))
    .background(selected ? .clear : LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
    .imageCopyMenu(when: ShelfGalleryCategory.kind(of: entry.item) == .images,
      enabled: !model.downloadingOriginals.contains(entry.id) && model.store?.fileURL(forDeleted: entry) != nil) {
      model.copyImage(entry.item, deleted: entry)
    }
    .accessibilityLabel(entry.item.title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityValue("删除于 \(entry.deletedAt.formatted())" + (entry.wasPinned ? "，原图钉" : ""))
  }
}

private struct DeletedAssetThumbnail: View {
  let entry: ShelfDeletedItem
  let store: ShelfStore?
  @State private var file: URL?

  var body: some View {
    let kind = ShelfGalleryCategory.kind(of: entry.item)
    Group {
      if let file, kind == .images {
        GalleryThumbnail(file: file, pipeline: .deletedImages)
      } else if let file, kind == .videos {
        LibraryVideoPoster(file: file, revision: 0, cropsToFill: true,
          originalExtension: entry.item.filename.map { ($0 as NSString).pathExtension })
      } else {
        Image(systemName: symbol(for: kind))
          .font(.system(size: 20)).foregroundStyle(LibraryStyle.muted)
      }
    }
    .frame(width: 42, height: 42)
    .background(LibraryStyle.well).clipShape(RoundedRectangle(cornerRadius: 6))
    .accessibilityHidden(true)
    .task(id: entry.deletedAt) {
      file = kind.supportsTags ? store?.fileURL(forDeleted: entry) : nil
    }
  }

  private func symbol(for kind: ShelfGalleryCategory) -> String {
    switch kind {
    case .images: "photo"
    case .videos: "film"
    case .notes: "text.alignleft"
    case .links: "link"
    case .all, .files: "doc"
    }
  }
}
