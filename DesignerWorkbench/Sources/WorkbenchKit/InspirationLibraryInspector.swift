import AppKit
import IslandCore
import SwiftUI

enum LibraryMediaIssue: Equatable {
  case unreadable
  case tooLarge(ShelfGalleryCategory)

  static func check(_ file: URL?, kind: ShelfGalleryCategory) -> Self? {
    guard kind.supportsTags || kind == .files else { return nil }
    guard let file, let bytes = try? LocalStateIO.regularFileSize(file),
      FileManager.default.isReadableFile(atPath: file.path) else { return .unreadable }
    // Empty documents are valid. Only images and movies have preview size limits.
    guard kind.supportsTags else { return nil }
    guard bytes > 0 else { return .unreadable }
    return bytes > ThumbnailFileVersion.byteLimit(for: kind) ? .tooLarge(kind) : nil
  }

  var help: String {
    switch self {
    case .unreadable: return "无法读取素材文件"
    case .tooLarge(let kind):
      let bytes = Int64(ThumbnailFileVersion.byteLimit(for: kind))
      return "\(kind.title)超过 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }
  }
}

enum LibraryRegenerationState: Equatable {
  case ready, generating, busy, fileIssue(LibraryMediaIssue), cannotSave, unavailable

  @MainActor init(prompts: ImagePromptCoordinator, id: UUID, issue: LibraryMediaIssue?) {
    if prompts.isRegeneratingAsset(id) { self = .generating }
    else if let issue { self = .fileIssue(issue) }
    else if !prompts.mayEditTags { self = .cannotSave }
    else if prompts.isBusy { self = .busy }
    else if !prompts.available || !prompts.installed { self = .unavailable }
    else { self = .ready }
  }

  var help: String {
    switch self {
    case .ready: "重新生成并替换名称、标签和描述"
    case .generating: "正在生成名称、标签和描述"
    case .busy: "本地模型正在处理其他任务"
    case .fileIssue(let issue): issue.help
    case .cannotSave: "当前无法保存素材信息"
    case .unavailable: "本地模型暂不可用"
    }
  }
}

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
    let file = model.displayURL(for: item)
    let kind = ShelfGalleryCategory.kind(of: item)
    let isImage = kind == .images
    let issue = LibraryMediaIssue.check(file, kind: kind)
    WorkbenchScrollView(surface: LibraryStyle.panel, inset: LibraryStyle.inspectorInset, reach: 9) {
      VStack(alignment: .leading, spacing: 14) {
        if kind.supportsTags {
          LibraryInspectorPreview(file: file, revision: model.assetRevision, isImage: isImage,
            issue: issue, preview: preview)
            .imageCopyMenu(item: item, model: model, enabled: issue == nil)
        }

        VStack(alignment: .leading, spacing: 10) {
          WorkbenchFittingText(item.title, lines: 3)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(LibraryStyle.text).textSelection(.enabled)
            .accessibilityAddTraits(.isHeader)
          if kind == .files, let issue {
            Text(issue.help).font(.caption).foregroundStyle(LibraryStyle.muted)
          } else if let file {
            fileActions(file, kind: kind, issue: issue)
          } else if let text = item.text, text != item.title {
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }

        LibraryStyle.divider
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
          let date = item.created.formatted(.dateTime.year().month().day().hour().minute())
          property("添加时间", value: date)
          if let origin = item.imageOrigin { property("来源", value: origin.title) }
          if let source = item.sourceURL {
            GridRow(alignment: .firstTextBaseline) {
              Text("来源网址").fixedSize().accessibilityHidden(true)
              LibrarySourceLink(source: source, open: model.open)
            }
          }
          if let online = item.onlineImage {
            property("尺寸", value: "\(online.width) × \(online.height) px")
            property("保存方式", value: "在线收藏")
          } else if let metadata {
            property("尺寸", value: "\(Int(metadata.pixelWidth)) × \(Int(metadata.pixelHeight)) px")
          }
        }
        .font(.caption)
        .foregroundStyle(LibraryStyle.muted)

        if kind.supportsTags {
          LibraryStyle.divider
          if prompts.installed {
            regenerateAssetInfo(isImage: isImage, issue: issue)
          } else if issue == nil && !prompts.showsModelInstallation {
            PromptModelInstallationView(coordinator: prompts)
          }
          assetTags(canEdit: file != nil)
          LibraryStyle.divider
          assetDescription(isImage: isImage, issue: issue)
        }
      }
      .padding(.horizontal, LibraryStyle.inspectorInset)
      .padding(.top, LibraryGallerySizing.padding)
      .padding(.bottom, LibraryStyle.inspectorInset)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(LibraryStyle.panel)
    .task(id: ThumbnailRequest(file: file, revision: model.assetRevision)) {
      metadata = nil
      if isImage, issue == nil, let file {
        let result = await ThumbnailPipeline.shared.metadata(file)
        if !Task.isCancelled { metadata = result }
      }
    }
  }

  private func fileActions(_ file: URL, kind: ShelfGalleryCategory, issue: LibraryMediaIssue?) -> some View {
    VStack(spacing: 4) {
      if item.onlineImage != nil {
        let busy = model.downloadingOriginals.contains(item.id)
        Button(busy ? "正在获取原图…" : "保存原图到本地", systemImage: "arrow.down.circle") {
          model.withLocalOriginal(item)
        }.buttonStyle(LibraryButtonStyle(emphasis: .quiet)).disabled(busy || !model.mayWrite)
      }
      primaryFileAction(file, kind: kind)
        .disabled(issue != nil)
        .help(issue?.help ?? (kind == .images ? "裁切和调整图片" : kind == .videos ? "设置片段起止时间" : "用默认应用打开"))
      HStack(spacing: 4) {
        if kind == .images {
          let pinned = model.isPinned(item.id)
          let pinIssue = model.pinActionUnavailableReason(for: item.id, imageIssue: issue?.help)
          Button {
            if pinned { model.unpin(item.id) } else { model.pin(item) }
          } label: {
            Label(pinned ? "取消固定" : "固定", systemImage: pinned ? "pin.slash" : "pin")
              .lineLimit(1).frame(maxWidth: .infinity)
          }
          .buttonStyle(LibraryButtonStyle(emphasis: pinned ? .selected : .quiet, height: 28, padding: 5))
          .disabled(pinIssue != nil)
          .help(pinIssue ?? (pinned ? "从图钉栏移除，保留灵感库原图" : "固定到图钉栏"))
        }
        let exportIssue = model.exportUnavailableReason(for: item)
        Button { model.export(item, move: false) } label: {
          Label("导出…", systemImage: "square.and.arrow.up").lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28, padding: 5))
        .disabled(exportIssue != nil)
        .help(exportIssue ?? "导出副本，保留灵感库中的素材")
        .accessibilityLabel("导出副本")
        Menu {
          if kind == .images {
            Button("复制图片") { model.copyImage(item) }
              .disabled(issue != nil || model.downloadingOriginals.contains(item.id))
            if model.isPinned(item.id) {
              let reference = model.referenceAction(for: item.id)
              Button(reference.menuTitle) { _ = model.openReference(item.id) }
                .disabled(issue != nil || !reference.available)
            }
          } else if kind == .videos {
            Button("用默认播放器打开") { model.open(file) }.disabled(issue == .unreadable)
          }
          if let source = item.sourceURL {
            Button("复制来源网址") { ClipboardWriter.write(source.absoluteString) }
          }
          if item.onlineImage == nil {
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
          }
        } label: {
          Image(systemName: "ellipsis").frame(width: 28, height: 28)
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .frame(width: 28, height: 28)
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
    GridRow(alignment: .firstTextBaseline) {
      Text(name).fixedSize().accessibilityHidden(true)
      WorkbenchFittingText(value)
        .foregroundStyle(LibraryStyle.text)
        .accessibilityLabel(name).accessibilityValue(value)
    }
  }

  private func regenerateAssetInfo(isImage: Bool, issue: LibraryMediaIssue?) -> some View {
    let state = LibraryRegenerationState(prompts: prompts, id: item.id, issue: issue)
    let regenerating = state == .generating
    let assetName = isImage ? "图片" : "视频"
    return Button {
      model.withLocalOriginal(item) { prompts.regenerateGalleryAsset($0.id) }
    } label: {
      HStack(spacing: 7) {
        if regenerating { ProgressView().controlSize(.small) }
        else { Image(systemName: "arrow.clockwise").accessibilityHidden(true) }
        Text(regenerating ? "正在重新生成…" : "重新生成\(assetName)信息")
        Spacer(minLength: 0)
      }
    }
    .buttonStyle(LibraryButtonStyle(height: 30))
    .disabled(state != .ready)
    .help(state.help)
    .accessibilityHint(state.help)
  }

  private func assetTags(canEdit: Bool) -> some View {
    let editHelp = !canEdit ? "无法读取素材文件" : prompts.mayEditTags ? "编辑标签" : "当前无法保存标签"
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("标签").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button("编辑", systemImage: "pencil", action: editTags)
          .labelStyle(.iconOnly).buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0))
          .accessibilityLabel("编辑标签")
          .disabled(!prompts.mayEditTags || !canEdit)
          .help(editHelp)
      }
      if let tags = prompts.imageTags[item.id], !tags.isEmpty {
        LibraryTagFlow {
          ForEach(tags, id: \.self) { tag in
            Button { filter(tag) } label: {
              Text(verbatim: tag).font(.caption).lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 24, padding: 7, cornerRadius: 6))
            .help("在全部素材中搜索「\(tag)」")
            .accessibilityHint("在全部素材中搜索此标签")
          }
        }
      } else {
        Text("暂无标签").font(.caption).foregroundStyle(LibraryStyle.muted)
      }
    }
  }

  private func assetDescription(isImage: Bool, issue: LibraryMediaIssue?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(isImage ? "图片描述" : "视频描述")
          .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        if isImage {
          Button {
            model.withLocalOriginal(item) { prompts.present($0, inLibraryWindow: true) }
          } label: {
            Image(systemName: "pencil")
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 23, padding: 0))
          .disabled(issue != nil)
          .help(issue?.help ?? "打开图片描述").accessibilityLabel("打开图片描述")
        }
      }
      if let description = prompts.savedImageDescriptions[item.id] {
        Text(description).font(.callout).foregroundStyle(LibraryStyle.muted).lineSpacing(3)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      } else {
        Text("暂无描述").font(.caption).foregroundStyle(LibraryStyle.muted)
      }
    }
  }
}

private struct LibraryInspectorPreview: View {
  let file: URL?
  let revision: UInt64
  let isImage: Bool
  let issue: LibraryMediaIssue?
  let preview: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
    let title = isImage ? "预览图片" : "预览视频"
    Group {
      if let issue {
        VStack(spacing: 8) {
          Image(systemName: isImage ? "photo" : "film").font(.title2).accessibilityHidden(true)
          Text(issue.help).font(.caption)
        }
        .foregroundStyle(LibraryStyle.muted)
      } else {
        Button(action: preview) {
          Group {
            if isImage { GalleryThumbnail(file: file, revision: revision) }
            else { LibraryVideoPoster(file: file, revision: revision) }
          }
          .overlay(alignment: .bottomTrailing) {
            if isImage {
              Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.black.opacity(hovered ? 0.85 : 0.65), in: RoundedRectangle(cornerRadius: 6))
                .padding(8)
                .accessibilityHidden(true)
            }
          }
          .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).help(title)
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
      }
    }
    .frame(maxWidth: .infinity).frame(height: 166)
    .background(LibraryStyle.well)
    .clipShape(shape)
    .overlay {
      shape.strokeBorder(hovered && issue == nil ? LibraryStyle.accent : LibraryStyle.stroke)
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
  }
}

/// Preserve tag order and only shorten a chip if it cannot fit on a line by itself.
struct LibraryTagFlow: Layout {
  struct Arrangement {
    var size = CGSize.zero
    var frames: [CGRect] = []
  }

  static func arrange(_ sizes: [CGSize], width: CGFloat?) -> Arrangement {
    let limit = width.flatMap { $0.isFinite ? max(0, $0) : nil }
    let gap: CGFloat = 6
    var result = Arrangement()
    var next = CGPoint.zero
    for size in sizes {
      let chipWidth = min(size.width, limit ?? size.width)
      if let limit, next.x > 0, next.x + chipWidth > limit {
        next = CGPoint(x: 0, y: result.size.height + gap)
      }
      let frame = CGRect(origin: next, size: CGSize(width: chipWidth, height: size.height))
      result.frames.append(frame)
      result.size.width = max(result.size.width, frame.maxX)
      result.size.height = max(result.size.height, frame.maxY)
      next.x = frame.maxX + gap
    }
    return result
  }

  func makeCache(subviews: Subviews) -> [CGSize] {
    subviews.map { $0.sizeThatFits(.unspecified) }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
    Self.arrange(cache, width: proposal.width).size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]
  ) {
    let frames = Self.arrange(cache, width: bounds.width).frames
    for (view, frame) in zip(subviews, frames) {
      view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        anchor: .topLeading, proposal: ProposedViewSize(frame.size))
    }
  }
}
