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
  @State private var requestedModelInstallation = false

  var body: some View {
    let file = model.url(for: item)
    let kind = ShelfGalleryCategory.kind(of: item)
    let isImage = kind == .images
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if isImage || kind == .videos {
          Button(action: preview) {
            Group {
              if isImage { GalleryThumbnail(file: file, revision: model.assetRevision) }
              else { LibraryVideoPoster(file: file, revision: model.assetRevision) }
            }
            .frame(height: 166).frame(maxWidth: .infinity)
              .background(LibraryStyle.well)
              .overlay(alignment: .bottomTrailing) {
                if isImage && file != nil {
                  Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                    .padding(8)
                    .accessibilityHidden(true)
                }
              }
              .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
              .overlay(RoundedRectangle(cornerRadius: LibraryStyle.cardCorner).strokeBorder(LibraryStyle.stroke)
                .allowsHitTesting(false))
              .contentShape(RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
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
            fileActions(file, kind: kind)
          } else if let text = item.text, text != item.title {
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }

        LibraryStyle.divider
        VStack(alignment: .leading, spacing: 7) {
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

        if kind.supportsTags {
          let canReadVideo = !isImage && file.map { FileManager.default.isReadableFile(atPath: $0.path) } == true
          LibraryStyle.divider
          regenerateAssetInfo(isImage: isImage, canRegenerate: isImage ? model.canPin(item) : canReadVideo)
          assetTags(canEdit: isImage ? model.canPin(item) : file != nil)
          LibraryStyle.divider
          assetDescription(isImage: isImage, canReadVideo: canReadVideo)
        }
      }
      .padding(14)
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
    VStack(spacing: 4) {
      primaryFileAction(file, kind: kind)
      HStack(spacing: 4) {
        if kind == .images {
          let pinned = model.isPinned(item.id)
          Button(pinned ? "取消固定" : "固定", systemImage: pinned ? "pin.slash" : "pin") {
            if pinned { model.unpin(item.id) } else { model.pin(item) }
          }
          .buttonStyle(LibraryButtonStyle(emphasis: pinned ? .selected : .quiet, height: 28, padding: 8))
          .disabled(!model.mayWrite)
        }
        Button("导出…", systemImage: "square.and.arrow.up") { model.export(item, move: false) }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28, padding: 8))
        Spacer(minLength: 0)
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
          Image(systemName: "ellipsis").frame(width: 28, height: 28)
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .help("更多素材操作").accessibilityLabel("更多素材操作")
      }
    }
    .controlSize(.small)
    .labelStyle(.titleAndIcon)
  }

  private func primaryFileAction(_ file: URL, kind: ShelfGalleryCategory) -> some View {
    let title: String
    let symbol: String
    let action: () -> Void
    switch kind {
    case .images:
      (title, symbol, action) = ("编辑图片…", "square.and.pencil", editPhoto)
    case .videos:
      (title, symbol, action) = ("裁剪视频…", "scissors", editVideo)
    default:
      (title, symbol, action) = ("打开", "arrow.up.right", { model.open(file) })
    }
    return Button(action: action) {
      Label(title, systemImage: symbol)
        .frame(maxWidth: .infinity)
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 32))
  }

  private func property(_ name: String, value: String) -> some View {
    LabeledContent(name) {
      Text(value).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
    }
    .font(.caption)
    .foregroundStyle(LibraryStyle.muted)
  }

  private func regenerateAssetInfo(isImage: Bool, canRegenerate: Bool) -> some View {
    let regenerating = prompts.isRegeneratingAsset(item.id)
    let assetName = isImage ? "图片" : "视频"
    let actionHelp = "重新生成名称、标签和\(assetName)描述"
    let replacementHint = isImage ? "替换这张图片的名称、标签和描述" : "替换这段视频的名称、标签和描述"
    return Button {
      if prompts.installed { prompts.regenerateGalleryAsset(item.id) }
      else if isImage { prompts.present(item, inLibraryWindow: true) }
    } label: {
      HStack(spacing: 7) {
        if regenerating { ProgressView().controlSize(.small) }
        else { Image(systemName: "arrow.clockwise").accessibilityHidden(true) }
        Text(regenerating ? "正在重新生成…" : "重新生成\(assetName)信息")
        Spacer(minLength: 0)
      }
    }
    .buttonStyle(LibraryButtonStyle(height: 30))
    .disabled(prompts.isBusy || !prompts.available || !prompts.mayEditTags || !canRegenerate
      || (!isImage && !prompts.installed))
    .help(prompts.installed ? actionHelp : "安装本地 Qwen 后可重新生成\(assetName)信息")
    .accessibilityHint(replacementHint)
  }

  private func assetTags(canEdit: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("标签").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button("编辑", systemImage: "pencil", action: editTags)
          .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0))
          .accessibilityLabel("编辑标签").help("编辑标签")
          .disabled(!prompts.mayEditTags || !canEdit)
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

  private func assetDescription(isImage: Bool, canReadVideo: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(isImage ? "图片描述" : "视频描述")
          .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        if isImage {
          Button {
            prompts.present(item, inLibraryWindow: true)
          } label: {
            Image(systemName: "pencil")
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0))
          .disabled(!model.canPin(item))
          .help("打开图片描述").accessibilityLabel("打开图片描述")
        }
      }
      if let description = prompts.savedImageDescriptions[item.id] {
        Text(description).font(.callout).foregroundStyle(LibraryStyle.muted).lineSpacing(3)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      } else {
        Text("暂无描述").font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      if canReadVideo && !prompts.installed && prompts.available {
        if prompts.job == .download {
          ProgressView("下载模型中", value: prompts.progress).font(.caption)
        } else {
          let bytes = PromptModelCatalog.manifest(ImagePromptCoordinator.modelID).bytes
          let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
          Button("安装本地模型 · \(size)", systemImage: "arrow.down.circle") {
            requestedModelInstallation = true
            prompts.download()
          }
          .buttonStyle(LibraryButtonStyle(height: 30))
          .disabled(prompts.isBusy || !prompts.mayEditTags)
          if requestedModelInstallation, let notice = prompts.notice {
            Text(notice).font(.caption).foregroundStyle(LibraryStyle.muted)
          }
        }
      }
    }
  }
}
