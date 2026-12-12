import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationLibraryInspector: View {
  let item: ShelfItem
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let preview: () -> Void
  let editTags: () -> Void
  let filter: (String) -> Void
  @State private var metadata: GalleryImageMetadata?

  var body: some View {
    let file = model.url(for: item)
    let isImage = ShelfGalleryCategory.kind(of: item) == .images
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if isImage {
          Button(action: preview) {
            GalleryThumbnail(file: file, revision: model.assetRevision)
              .frame(height: 138).frame(maxWidth: .infinity)
              .background(.black.opacity(0.25))
              .clipShape(RoundedRectangle(cornerRadius: 8))
              .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LibraryStyle.stroke))
          }
          .buttonStyle(.plain).disabled(file == nil)
          .accessibilityLabel("预览图片").help("预览图片")
        }

        VStack(alignment: .leading, spacing: 7) {
          Text(item.title)
            .font(.headline).lineLimit(3).textSelection(.enabled)
            .accessibilityAddTraits(.isHeader)
          if let file {
            fileActions(file, isImage: isImage)
          } else if let text = item.text, text != item.title {
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }

        Divider()
        VStack(alignment: .leading, spacing: 8) {
          let date = item.created.formatted(.dateTime.year().month().day().hour().minute())
          property("添加时间", value: date)
          if let origin = item.imageOrigin { property("来源", value: origin.title) }
          if let source = item.sourceURL {
            Button(source.host ?? "打开来源", systemImage: "arrow.up.right") { model.open(source) }
              .buttonStyle(.plain).foregroundStyle(LibraryStyle.accent)
              .lineLimit(1).help(source.absoluteString)
          }
          if let metadata {
            property("尺寸", value: "\(Int(metadata.pixelWidth)) × \(Int(metadata.pixelHeight)) px")
          }
        }

        if isImage {
          Divider()
          imageTags
          Divider()
          imageDescription
        }
      }
      .padding(15)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(LibraryStyle.chrome)
    .task(id: ThumbnailRequest(file: file, revision: model.assetRevision)) {
      metadata = nil
      if isImage, let file {
        let result = await ThumbnailPipeline.shared.metadata(file)
        if !Task.isCancelled { metadata = result }
      }
    }
  }

  private func fileActions(_ file: URL, isImage: Bool) -> some View {
    HStack(spacing: 7) {
      if isImage {
        let pinned = model.isPinned(item.id)
        Button(pinned ? "取消固定" : "固定", systemImage: pinned ? "pin.slash" : "pin") {
          if pinned { model.unpin(item.id) } else { model.pin(item) }
        }
        .disabled(!model.mayWrite)
      } else {
        Button("打开", systemImage: "arrow.up.right") { model.open(file) }
      }
      Button("导出…", systemImage: "square.and.arrow.up") { model.export(item, move: false) }
      Menu {
        if isImage {
          Button("复制图片") { model.copyImage(item) }
          if model.isPinned(item.id) {
            Button("打开悬浮参考图") { _ = model.openReference(item.id) }
          }
        }
        if let source = item.sourceURL {
          Button("复制来源网址") { ClipboardWriter.write(source.absoluteString) }
        }
        Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
      } label: {
        Image(systemName: "ellipsis").frame(width: 18)
      }
      .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
      .accessibilityLabel("更多素材操作")
      Spacer(minLength: 0)
    }
    .controlSize(.small)
    .labelStyle(.titleAndIcon)
  }

  private func property(_ name: String, value: String) -> some View {
    LabeledContent(name) {
      Text(value).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  private var imageTags: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("标签").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button("编辑", systemImage: "pencil", action: editTags)
          .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
          .accessibilityLabel("编辑标签").help("编辑标签")
          .disabled(!prompts.mayEditTags || !model.canPin(item))
      }
      if let tags = prompts.imageTags[item.id], !tags.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 67), spacing: 6)], alignment: .leading, spacing: 6) {
          ForEach(tags, id: \.self) { tag in
            Button { filter(tag) } label: {
              Text(tag).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(LibraryStyle.accent)
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 24)
                .background(LibraryStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(tag)
          }
        }
      } else {
        Text("暂无标签").font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private var imageDescription: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("图片描述").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button {
          prompts.present(item, inLibraryWindow: true)
        } label: {
          Image(systemName: "pencil")
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).disabled(!model.canPin(item))
        .help("打开图片描述").accessibilityLabel("打开图片描述")
      }
      if let description = prompts.savedImageDescriptions[item.id] {
        Text(description).font(.caption).foregroundStyle(.secondary)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      } else if prompts.installed {
        Button("生成描述和标签") { prompts.describeGalleryImages([item.id]) }
          .buttonStyle(.link).disabled(prompts.isBusy || !prompts.mayEditTags || !model.canPin(item))
      } else {
        Button("设置本地识图") { prompts.present(item, inLibraryWindow: true) }
          .buttonStyle(.link).disabled(!model.canPin(item))
      }
    }
  }
}
