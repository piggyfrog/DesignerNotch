import AppKit
import IslandCore
import SwiftUI

enum PinnedImageDrag { static let typeIdentifier = "io.github.piggyfrog.designernotch.pin" }

@MainActor public struct PinnedImageStrip: View {
  @ObservedObject private var model: WorkbenchModel
  private let expand: () -> Void
  private let hide: () -> Void
  private let showsControls: Bool
  public init(
    session: WorkbenchSession, showsControls: Bool = true, expand: @escaping () -> Void,
    hide: @escaping () -> Void
  ) {
    model = session.model
    self.expand = expand
    self.hide = hide
    self.showsControls = showsControls
  }
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var edges = ScrollEdgeFade(overflow: 0, distance: 0)
  @State private var indicator = PinStripIndicatorModel()
  private var imageCount: Int { model.pinnedImages.count }

  public var body: some View {
    PinnedStripDropHost(model: model, content: strip)
      .frame(maxWidth: .infinity)
      .frame(height: PinnedStripMetrics.height)
  }

  private var strip: some View {
    HStack(spacing: 0) {
      ScrollViewReader { proxy in
        GeometryReader { geometry in
          let width = geometry.size.width
          let side = PinnedStripMetrics.sideInset(
            imageCount: imageCount, viewportWidth: width)
          ScrollView(.horizontal) {
            HStack(spacing: 0) {
              blank(width: side)
              ForEach(model.pinnedImages) { record in
                if record.id != model.pinnedImages.first?.id {
                  blank(width: PinnedStripMetrics.spacing)
                }
                if let intent = model.clipboardIntents.first(where: { $0.clipboardID == record.id }) {
                  let pending = !model.clipboardNeedsRetry(intent)
                  Button {
                    expand()
                    model.previewPinnedImage(record.id)
                  } label: {
                    PinThumbnail(file: model.pinnedFile(record.id), revision: model.assetRevision)
                      .overlay(alignment: .bottomTrailing) {
                        WorkbenchGlyph(pending ? .clock : .warning, size: 10).padding(3)
                          .background(.black, in: Circle())
                      }
                  }.buttonStyle(.plain)
                    .frame(
                      width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail
                    )
                    .imageCopyMenu(enabled: model.pinnedFile(record.id) != nil) {
                      model.copyPinnedImage(record.id)
                    }
                    .accessibilityLabel("预览图片 · \(record.title)")
                    .help(record.title + "\n" + (pending ? "即将加入灵感库" : "入库未完成，可在剪贴板库重试"))
                    .id(record.id)
                } else {
                  PinDragTile(model: model, id: record.id, title: record.title, expand: expand) { source in
                    PinThumbnail(file: model.pinnedFile(record.id), revision: model.assetRevision) { [weak source] in
                      source?.updateImage($0)
                    }
                  }.frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
                    .id(record.id)
                }
              }
              ForEach(0..<max(0, PinnedStripMetrics.minimumSlots - imageCount), id: \.self) {
                index in
                if imageCount + index > 0 { blank(width: PinnedStripMetrics.spacing) }
                EmptyPinSlot()
                  .frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
                  .contentShape(Rectangle()).onTapGesture(count: 2, perform: expand)
                  .accessibilityLabel("空图片框，双击展开工作台")
                  .accessibilityAction(named: "展开工作台", expand)
              }
              blank(width: side)
            }
            .frame(height: PinnedStripMetrics.height)
            .onGeometryChange(for: ScrollEdgeFade.self) { proxy in
              let frame = proxy.frame(in: .named("pin-strip-viewport"))
              return ScrollEdgeFade(length: frame.width, viewport: width, offset: -frame.minX)
            } action: { fade in
              edges = fade
            }
            .onGeometryChange(for: PinStripThumb?.self) { proxy in
              let frame = proxy.frame(in: .named("pin-strip-viewport"))
              return PinStripThumb(length: frame.width, viewport: width, offset: -frame.minX)
            } action: { thumb in
              indicator.thumb = thumb
            }
          }
          .coordinateSpace(name: "pin-strip-viewport")
          .scrollIndicators(.hidden)
          .mask {
            edges.horizontalMask(width: width, reach: contrast == .increased ? 8 : PinnedStripMetrics.inset)
          }
          .overlay(alignment: .bottom) {
            PinStripIndicator(model: indicator)
              .padding(.bottom, 3)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
          }
          .onChange(of: model.pinRequestRevision, initial: true) { _, _ in
            guard let id = model.requestedPinID, model.isPinned(id),
              PinnedStripMetrics.rowWidth(slots: imageCount) + 2 * PinnedStripMetrics.inset > width
            else { return }
            proxy.scrollTo(id, anchor: .center)
          }
        }
      }
      if showsControls {
        VStack(spacing: 8) {
          Button(action: expand) { WorkbenchGlyph(.more) }.help("打开工作台")
          Button(action: hide) { WorkbenchGlyph(.collapse) }.help("收起固定图条")
        }.font(.system(size: 11)).buttonStyle(.plain).frame(width: 22)
      }

    }
    .frame(maxWidth: PinnedStripMetrics.preferredWidth(imageCount: imageCount))
    .frame(height: PinnedStripMetrics.height)
    .frame(maxWidth: .infinity)
    .background {
      Color.clear.contentShape(Rectangle()).onTapGesture(count: 2, perform: expand)
    }
  }

  /// Blank gaps handle double click without intercepting a native image drag.
  private func blank(width: CGFloat) -> some View {
    Color.clear.frame(width: width, height: PinnedStripMetrics.height)
      .contentShape(Rectangle()).onTapGesture(count: 2, perform: expand)
      .accessibilityLabel("图栏空白，双击展开工作台")
      .accessibilityAction(named: "展开工作台", expand)
  }

}

/// Aligned rows can hide both fades in the side gutters. Keep the indicator
/// below the enlarged thumbnail, and only publish whole-point changes.
struct PinStripThumb: Equatable, Sendable {
  let track: CGFloat
  let width: CGFloat
  let x: CGFloat

  init?(length: CGFloat, viewport: CGFloat, offset: CGFloat) {
    let overflow = length - viewport
    guard length.isFinite, viewport.isFinite, offset.isFinite, overflow > 0.5,
      viewport >= PinnedStripMetrics.thumbnail else { return nil }
    track = min(64, viewport - 2 * PinnedStripMetrics.inset).rounded(.down)
    width = min(track - 10, max(10, (track * viewport / length).rounded()))
    x = ((track - width) * min(1, max(0, offset / overflow))).rounded()
  }
}

// Only the indicator observes its position. Scrolling in the middle of a
// long row must not rebuild the native drag sources on every scroll event.
@MainActor private final class PinStripIndicatorModel: ObservableObject {
  @Published var thumb: PinStripThumb?
}

private struct PinStripIndicator: View {
  @ObservedObject var model: PinStripIndicatorModel
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    if let thumb = model.thumb {
      let high = contrast == .increased
      Capsule().fill(.white.opacity(high ? 0.3 : 0.15))
        .frame(width: thumb.track, height: 2)
        .overlay(alignment: .leading) {
          Capsule().fill(.white.opacity(high ? 0.94 : 0.52))
            .frame(width: thumb.width)
            .offset(x: thumb.x)
        }
        .transaction { $0.animation = nil }
    }
  }
}

private struct EmptyPinSlot: View {
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    let high = contrast == .increased
    let stroke = hovering ? (high ? 0.80 : 0.40) : (high ? 0.55 : 0.18)
    shape.fill(.white.opacity(hovering ? 0.10 : 0.045))
      .overlay {
        shape.strokeBorder(.white.opacity(stroke),
          style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 4]))
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovering)
      .onHover { hovering = $0 }
      .onDisappear { hovering = false }
  }
}

enum PinThumbnailSizing {
  static let hoverScale: CGFloat = 1.18
  static let maxLongEdge = 288

  // A square crop fills from the short side. Keep enough pixels for a 2x display
  // at hover size, without decoding the full length of panoramic screenshots.
  static func pixelLimit(for metadata: GalleryImageMetadata?) -> Int {
    let side = ceil(PinnedStripMetrics.thumbnail * hoverScale * 2)
    guard let ratio = metadata?.aspectRatio, ratio.isFinite, ratio > 0 else { return Int(side) }
    return Int(min(CGFloat(maxLongEdge), ceil(side * max(ratio, 1 / ratio))))
  }
}

enum PinImageState {
  case loading, unavailable, ready(PinDragThumbnail)

  var thumbnail: PinDragThumbnail? {
    if case .ready(let thumbnail) = self { return thumbnail }
    return nil
  }
  var problem: String? {
    if case .unavailable = self { return "无法读取图片" }
    return nil
  }

  @MainActor func load(
    _ request: ThumbnailRequest, maxPixelSize: Int, fillsPin: Bool = false, update: (Self) -> Void
  ) async {
    guard !Task.isCancelled else { return }
    guard let file = request.file, let version = request.version else {
      update(.unavailable)
      return
    }
    if let thumbnail, thumbnail.request.file == file, thumbnail.request.version == version {
      update(.ready(PinDragThumbnail(request: request, image: thumbnail.image)))
      return
    }
    update(.loading)
    var limit = maxPixelSize
    if fillsPin {
      let metadata = await ThumbnailPipeline.shared.metadata(file)
      guard !Task.isCancelled else { return }
      limit = min(limit, PinThumbnailSizing.pixelLimit(for: metadata))
    }
    let pixels = await ThumbnailPipeline.shared.load(file, maxPixelSize: limit)
    guard !Task.isCancelled else { return }
    guard let pixels, version.matches(file) else {
      update(.unavailable)
      return
    }
    update(.ready(PinDragThumbnail(request: request, image: pixels)))
  }
}

private struct PinThumbnail: View {
  let request: ThumbnailRequest
  let loaded: ((PinImageState) -> Void)?
  @State private var state = PinImageState.loading
  @State private var hovering = false
  @Environment(\.pixelLength) private var pixelLength
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  init(file: URL?, revision: UInt64, loaded: ((PinImageState) -> Void)? = nil) {
    request = ThumbnailRequest(file: file, revision: revision)
    self.loaded = loaded
  }
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    let active = hovering && state.thumbnail != nil
    ZStack {
      shape.fill(.white.opacity(0.08))
      if let image = state.thumbnail?.image {
        Image(decorative: image, scale: 1).resizable().scaledToFill()
          .frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
          .clipped()
          .background { ThumbnailTransparencyBackground(image: image, cell: 6) }
      } else if state.problem != nil {
        WorkbenchGlyph(.photoUnavailable).foregroundStyle(.secondary)
      }
    }.frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
      .clipShape(shape)
      .overlay {
        let high = contrast == .increased
        shape.strokeBorder(
          LinearGradient(colors: [
            .white.opacity(high ? 0.72 : (active ? 0.48 : 0.24)),
            .white.opacity(high ? 0.52 : (active ? 0.24 : 0.10))
          ], startPoint: .top, endPoint: .bottom),
          lineWidth: high ? 1 : pixelLength
        ).allowsHitTesting(false)
      }
      .scaleEffect(active ? PinThumbnailSizing.hoverScale : 1)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
      .onHover { hovering = $0 }
      .onDisappear { hovering = false }
      .task(id: request) {
        await state.load(request, maxPixelSize: PinThumbnailSizing.maxLongEdge, fillsPin: true) {
          state = $0
          loaded?($0)
        }
      }
  }
}

enum IslandPreviewLayout {
  static let buttonSize: CGFloat = 28
  static let inset: CGFloat = 8

  @MainActor static func size(for preview: PinDragThumbnail) -> CGSize {
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let available = screen?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
    // The strip thumbnail is downsampled. Use the oriented source dimensions to avoid rounding its ratio.
    let ratio = preview.request.file.flatMap(ThumbnailLoader.metadata)?.aspectRatio
      ?? CGFloat(preview.image.width) / CGFloat(preview.image.height)
    return size(aspectRatio: ratio, available: available)
  }

  static func size(aspectRatio: CGFloat, available: CGSize) -> CGSize {
    let width = min(480, available.width * 0.6)
    let height = min(400, available.height * 0.6)
    let fittedWidth = min(width, height * aspectRatio)
    // Match the sheet's minimum size so the controls stay at its corners on panoramas.
    return CGSize(
      width: max(100, fittedWidth.rounded()),
      height: max(80, (fittedWidth / aspectRatio).rounded()))
  }
}

@MainActor struct PinnedImagePreview: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let item: ShelfItem
  var dismissPreview: (() -> Void)? = nil
  var size = CGSize(width: 480, height: 360)
  var placeholder: PinDragThumbnail?
  var islandSize: CGSize?
  @State private var state = PinImageState.loading
  @State private var editingTags = false
  @State private var onlinePreview: CGImage?
  @State private var onlineIssue: String?
  private var imageIssue: String? {
    state.thumbnail == nil ? state.problem ?? "正在读取图片" : nil
  }
  private var tagIssue: String? {
    if let imageIssue { return imageIssue }
    guard prompts.mayEditTags else { return "当前无法保存标签" }
    guard let job = prompts.job else { return nil }
    return job == .download ? "正在安装本地模型" : "正在生成素材信息"
  }
  var body: some View {
    let request = ThumbnailRequest(file: model.displayURL(for: item), revision: model.assetRevision)
    Group {
      if let islandSize {
        islandPreview(request, size: islandSize)
      } else {
        libraryPreview(request)
      }
    }
    .preferredColorScheme(.dark)
    .sheet(isPresented: $editingTags) {
      ImageKeywordEditor(item: item, model: model, file: model.displayURL(for: item), revision: model.assetRevision,
        tags: prompts.imageTags[item.id]) { tags, expected in
        try prompts.saveEditedTags(tags, for: item.id, expected: expected)
      }
    }
    .task(id: request) {
      onlinePreview = nil
      onlineIssue = nil
      await state.load(request, maxPixelSize: islandSize == nil ? 1200 : 1440) { state = $0 }
      guard item.onlineImage != nil, !Task.isCancelled else { return }
      do {
        let image = try await model.onlineImages.preview(item)
        if !Task.isCancelled { onlinePreview = image }
      } catch {
        if !Task.isCancelled { onlineIssue = error.localizedDescription }
      }
    }
  }

  private func closePreview() {
    if let dismissPreview { dismissPreview() } else { model.previewingImage = nil }
  }

  private func libraryPreview(_ request: ThumbnailRequest) -> some View {
    VStack(spacing: 12) {
      WorkbenchFittingText(item.title).font(.headline)
      HStack(spacing: 8) {
        if let origin = item.imageOrigin { Text(origin.title).fixedSize() }
        Text(item.created, format: .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
          .fixedSize()
        if let source = item.sourceURL {
          LibrarySourceLink(source: source, open: model.open)
        }
      }.font(.caption).foregroundStyle(.secondary)
      picture(request)
        .imageCopyMenu(item: item, model: model, enabled: state.problem == nil)
      if item.onlineImage != nil {
        Text(onlineIssue ?? (onlinePreview == nil ? "正在获取高清预览…" : "在线收藏"))
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack(spacing: 6) {
        if item.onlineImage != nil {
          Button("复制图片") { model.copyImage(item) }.disabled(model.downloadingOriginals.contains(item.id))
        } else {
          LibraryCopyButton(title: "复制图片") { model.copyImage(item, showNotice: false) }
            .previewDisabled(because: imageIssue).id(item.id)
        }
        editTagsButton
        if item.onlineImage != nil {
          saveOriginalButton
        } else if let file = request.file {
          PreviewCopyDrag(file: file, title: item.title, unreadable: state.problem != nil)
        }
        Spacer(minLength: 3)
        pinActions
        Button("关闭", action: closePreview)
          .keyboardShortcut(.cancelAction)
          .help("关闭预览（Esc）")
      }
      .lineLimit(1)
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28, padding: 7))
      .font(.caption)
    }.padding(18).frame(width: size.width, height: size.height)
      .background(LibraryStyle.chrome)
  }

  private func picture(_ request: ThumbnailRequest) -> some View {
    let cover = state.thumbnail ?? (state.problem == nil ? placeholder : nil)
    return ZStack {
      if item.onlineImage != nil, let onlinePreview {
        Image(decorative: onlinePreview, scale: 1).resizable().scaledToFit()
          .background { ThumbnailTransparencyBackground(image: onlinePreview) }
      } else if let cover, cover.request.file == request.file, cover.request.version == request.version {
        Image(decorative: cover.image, scale: 1).resizable().scaledToFit()
          .background { ThumbnailTransparencyBackground(image: cover.image) }
      } else if state.problem != nil {
        WorkbenchSymbol.photoUnavailable.label("本地图片已失效或无法读取")
      } else {
        ProgressView()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
  }

  private func islandPreview(_ request: ThumbnailRequest, size: CGSize) -> some View {
    Group {
      if item.onlineImage == nil, let file = request.file {
        picture(request).onDrag { ShelfDragProvider.make(file: file, title: item.title) }
      } else {
        picture(request)
      }
    }
    .frame(width: size.width, height: size.height)
    .background(.black)
    .accessibilityLabel(item.title)
    .onTapGesture(perform: closePreview)
    .contextMenu { islandMenu }
    .overlay(alignment: .topLeading) { unpinButton }
    .overlay(alignment: .topTrailing) {
      previewButton(.close, label: "关闭预览", action: closePreview)
        .keyboardShortcut(.cancelAction)
        .help("关闭预览（Esc）")
    }
  }

  private func previewButton(_ symbol: WorkbenchSymbol, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      WorkbenchGlyph(symbol, size: 13)
        .foregroundStyle(.white)
        .frame(width: IslandPreviewLayout.buttonSize, height: IslandPreviewLayout.buttonSize)
        .background(WorkbenchButtonGlass(in: Circle(), tone: .overImage))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .padding(IslandPreviewLayout.inset)
  }

  @ViewBuilder private var unpinButton: some View {
    let target = model.pinTargetID(item)
    let intent = model.clipboardIntents.first { $0.clipboardID == item.id }
    if model.isPinned(target) || intent != nil {
      let id = intent?.clipboardID ?? target
      let reason = model.pinActionUnavailableReason(for: id)
      let help = pinHelp(pinned: true, intent: intent)
      previewButton(.unpin, label: help) {
        if model.unpin(id) { closePreview() }
      }
      .disabled(reason != nil)
      .help(reason ?? help)
    }
  }

  @ViewBuilder private var islandMenu: some View {
    let target = model.pinTargetID(item)
    let pinned = model.isPinned(target)
    Button("复制图片") { model.copyImage(item) }
      .disabled(state.problem != nil || model.downloadingOriginals.contains(item.id))
    if item.onlineImage != nil {
      if let onlineIssue { Text(onlineIssue) }
      saveOriginalButton
    } else if model.store?.item(withID: item.id) != nil {
      Button("导出副本…") { model.export(item, move: false) }
        .previewDisabled(because: model.exportUnavailableReason(for: item))
    }
    editTagsButton
    if let source = item.sourceURL {
      Button("打开来源网页") { model.open(source) }
    }
    Divider()
    if !pinned && !model.isPendingClipboardPin(item.id) {
      Button("固定到图钉栏") { model.pin(item, preview: state.thumbnail) }
        .previewDisabled(because: model.pinActionUnavailableReason(for: target, imageIssue: imageIssue))
    }
    referenceButton
    Divider()
    Button("关闭预览", action: closePreview).keyboardShortcut(.cancelAction)
  }

  @ViewBuilder private var editTagsButton: some View {
    if model.store?.item(withID: item.id) != nil {
      Button("编辑标签…") { editingTags = true }
        .previewDisabled(because: tagIssue)
    }
  }

  private var saveOriginalButton: some View {
    Button(model.downloadingOriginals.contains(item.id) ? "获取中…" : "保存原图") {
      model.withLocalOriginal(item)
    }.disabled(!model.mayWrite || model.downloadingOriginals.contains(item.id))
  }

  @ViewBuilder private var pinActions: some View {
    let target = model.pinTargetID(item)
    let pinned = model.isPinned(target)
    let intent = model.clipboardIntents.first { $0.clipboardID == item.id }
    let retry = intent.map { model.clipboardNeedsRetry($0) } ?? false
    let title = retry ? "结束重试" : pinned ? "取消固定" : "固定"
    let help = pinHelp(pinned: pinned, intent: intent)
    let reason = model.pinActionUnavailableReason(for: intent?.clipboardID ?? target, imageIssue: imageIssue)
    Button {
      if let intent { model.cancelClipboardPin(intent.id) }
      else if pinned { model.unpin(target) }
      else { model.pin(item, preview: state.thumbnail) }
    } label: {
      Text("取消固定").hidden().overlay { Text(title) }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: pinned ? .selected : .quiet, height: 28, padding: 7))
    .disabled(reason != nil)
    .help(reason ?? help)
    .accessibilityLabel(help)

    referenceButton
  }

  private func pinHelp(pinned: Bool, intent: ClipboardPinIntent?) -> String {
    if let intent {
      if model.clipboardNeedsRetry(intent) { return "结束重试，保留剪贴板副本" }
      return PinStripAccessoryMode.clipboardCancel.actionHelp ?? "取消固定"
    }
    return pinned ? "取消固定" : "固定到图钉栏"
  }

  private var referenceButton: some View {
    let target = model.pinTargetID(item)
    let pinned = model.isPinned(target)
    let intent = model.clipboardIntents.first { $0.clipboardID == item.id }
    let reference = model.referenceAction(for: target)
    return Button("悬浮参考") { _ = model.openReference(target, preview: state.thumbnail) }
      .disabled(imageIssue != nil || !pinned || intent != nil || !reference.available)
      .help(referenceHelp(pinned: pinned, intent: intent, action: reference))
  }

  private func referenceHelp(pinned: Bool, intent: ClipboardPinIntent?, action: ReferenceAction) -> String {
    if let imageIssue { return imageIssue }
    if let intent, model.clipboardNeedsRetry(intent) { return "入库未完成，可在剪贴板库重试" }
    if intent != nil { return "图片入库后可打开悬浮参考图" }
    guard pinned else { return "先将图片固定到图钉栏" }
    return action.unavailableReason ?? action.menuTitle
  }
}

private extension View {
  @ViewBuilder func previewDisabled(because reason: String?) -> some View {
    if let reason {
      disabled(true).help(reason).accessibilityHint(reason)
    } else {
      self
    }
  }
}

private struct PreviewCopyDrag: View {
  let file: URL
  let title: String
  let unreadable: Bool
  @State private var hovered = false
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.corner)
    WorkbenchSymbol.drag.label("拖出副本")
      .font(.subheadline.weight(.medium))
      .foregroundStyle(hovered ? LibraryStyle.text : LibraryStyle.muted)
      .padding(.horizontal, 7).frame(height: 28)
      .background(shape.fill(.white.opacity(hovered ? 0.07 : 0)))
      .contentShape(shape)
      .onHover { hovered = $0 }
      .onDisappear { hovered = false }
      .onDrag { ShelfDragProvider.make(file: file, title: title) }
      .help(unreadable ? "图片无法预览，仍可拖出原文件的副本" : "拖到访达或其他应用，保留库内原件")
      .accessibilityHint("拖到目标位置以创建副本")
  }
}
