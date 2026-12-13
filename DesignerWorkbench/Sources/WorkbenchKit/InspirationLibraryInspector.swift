import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationLibraryInspector: View {
  let item: ShelfItem
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let preview: () -> Void
  let editPhoto: () -> Void
  let editVideo: () -> Void
  let editTags: () -> Void
  let filter: (String) -> Void
  @State private var metadata: GalleryImageMetadata?

  var body: some View {
    let file = model.url(for: item)
    let kind = ShelfGalleryCategory.kind(of: item)
    let isImage = kind == .images
    ScrollView {
      VStack(alignment: .leading, spacing: 17) {
        if isImage || kind == .videos {
          Button(action: preview) {
            Group {
              if isImage { GalleryThumbnail(file: file, revision: model.assetRevision) }
              else { LibraryVideoPoster(file: file, revision: model.assetRevision) }
            }
            .frame(height: 154).frame(maxWidth: .infinity)
              .background(LibraryStyle.well)
              .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
              .overlay(RoundedRectangle(cornerRadius: LibraryStyle.cardCorner).strokeBorder(LibraryStyle.stroke)
                .allowsHitTesting(false))
          }
          .buttonStyle(.plain).disabled(file == nil)
          .accessibilityLabel(isImage ? "预览图片" : "预览视频").help(isImage ? "预览图片" : "预览视频")
        }

        VStack(alignment: .leading, spacing: 10) {
          Text(item.title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(LibraryStyle.text).lineLimit(3).textSelection(.enabled)
            .accessibilityAddTraits(.isHeader)
          if let file {
            if isImage {
              Button("编辑图片…", systemImage: "slider.horizontal.3", action: editPhoto)
                .buttonStyle(LibraryButtonStyle(emphasis: .selected))
            }
            fileActions(file, kind: kind)
          } else if let text = item.text, text != item.title {
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }

        LibraryStyle.divider
        VStack(alignment: .leading, spacing: 10) {
          let date = item.created.formatted(.dateTime.year().month().day().hour().minute())
          property("添加时间", value: date)
          if let origin = item.imageOrigin { property("来源", value: origin.title) }
          if let source = item.sourceURL {
            LabeledContent("来源网址") {
              Button {
                model.open(source)
              } label: {
                HStack(spacing: 4) {
                  Text(source.host ?? "打开来源").lineLimit(1).truncationMode(.middle)
                  Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
              }
              .buttonStyle(.plain).foregroundStyle(LibraryStyle.accent)
              .help(source.absoluteString)
            }
            .font(.caption).foregroundStyle(LibraryStyle.muted)
          }
          if let metadata {
            property("尺寸", value: "\(Int(metadata.pixelWidth)) × \(Int(metadata.pixelHeight)) px")
          }
        }

        if isImage {
          LibraryStyle.divider
          imageTags
          LibraryStyle.divider
          imageDescription
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(LibraryStyle.panel)
    .task(id: ThumbnailRequest(file: file, revision: model.assetRevision)) {
      metadata = nil
      if isImage, let file {
        let result = await ThumbnailPipeline.shared.metadata(file)
        if !Task.isCancelled { metadata = result }
      }
    }
  }

  private func fileActions(_ file: URL, kind: ShelfGalleryCategory) -> some View {
    HStack(spacing: 7) {
      if kind == .images {
        let pinned = model.isPinned(item.id)
        Button(pinned ? "取消固定" : "固定", systemImage: pinned ? "pin.slash" : "pin") {
          if pinned { model.unpin(item.id) } else { model.pin(item) }
        }
        .buttonStyle(LibraryButtonStyle(emphasis: pinned ? .selected : .control, height: 26, padding: 7))
        .disabled(!model.mayWrite)
      } else if kind == .videos {
        Button("裁剪…", systemImage: "scissors", action: editVideo)
          .buttonStyle(LibraryButtonStyle(height: 26, padding: 7))
      } else {
        Button("打开", systemImage: "arrow.up.right") { model.open(file) }
          .buttonStyle(LibraryButtonStyle(height: 26, padding: 7))
      }
      Button("导出…", systemImage: "square.and.arrow.up") { model.export(item, move: false) }
        .buttonStyle(LibraryButtonStyle(height: 26, padding: 7))
      Menu {
        if kind == .images {
          Button("复制图片") { model.copyImage(item) }
          if model.isPinned(item.id) {
            Button("打开悬浮参考图") { _ = model.openReference(item.id) }
          }
        } else if kind == .videos {
          Button("用默认播放器打开") { model.open(file) }
        }
        if let source = item.sourceURL {
          Button("复制来源网址") { ClipboardWriter.write(source.absoluteString) }
        }
        Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
      } label: {
        Image(systemName: "ellipsis").foregroundStyle(LibraryStyle.muted).frame(width: 18, height: 26)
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
    .foregroundStyle(LibraryStyle.muted)
  }

  private var imageTags: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("标签").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button("编辑", systemImage: "pencil", action: editTags)
          .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0))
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
                .background(LibraryStyle.selection, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(tag)
          }
        }
      } else {
        Text("暂无标签").font(.caption).foregroundStyle(LibraryStyle.muted)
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
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0)).disabled(!model.canPin(item))
        .help("打开图片描述").accessibilityLabel("打开图片描述")
      }
      if let description = prompts.savedImageDescriptions[item.id] {
        Text(description).font(.callout).foregroundStyle(LibraryStyle.muted).lineSpacing(3)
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
