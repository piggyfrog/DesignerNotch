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
  @State private var contentBounds: CGRect = .zero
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
          let side = PinnedStripMetrics.sideInset(
            imageCount: imageCount, viewportWidth: geometry.size.width)
          ScrollView(.horizontal) {
            HStack(spacing: 0) {
              blank(width: side)
              ForEach(model.pinnedImages) { record in
                if record.id != model.pinnedImages.first?.id {
                  blank(width: PinnedStripMetrics.spacing)
                }
                if model.isPendingClipboardPin(record.id) {
                  Button {
                    expand()
                    model.previewPinnedImage(record.id)
                  } label: {
                    PinThumbnail(file: model.pinnedFile(record.id), revision: model.assetRevision)
                      .overlay(alignment: .bottomTrailing) {
                        WorkbenchGlyph(.clock, size: 10).padding(3)
                          .background(.black, in: Circle())
                      }
                  }.buttonStyle(.plain)
                    .frame(
                      width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail
                    )
                    .help("即将入库").id(record.id)
                } else {
                  PinDragTile(
                    model: model, id: record.id, title: record.title,
                    click: {
                      expand()
                      model.previewPinnedImage(record.id)
                    }
                  ) {
                    PinThumbnail(file: model.pinnedFile(record.id), revision: model.assetRevision)
                  }.frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
                    .id(record.id)
                }
              }
              ForEach(0..<max(0, PinnedStripMetrics.minimumSlots - imageCount), id: \.self) {
                index in
                if imageCount + index > 0 { blank(width: PinnedStripMetrics.spacing) }
                RoundedRectangle(cornerRadius: 8)
                  .strokeBorder(
                    .white.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                  )
                  .frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
                  .contentShape(Rectangle()).onTapGesture(count: 2, perform: expand)
                  .accessibilityLabel("空图片框，双击展开工作台")
                  .accessibilityAction(named: "展开工作台", expand)
              }
              blank(width: side)
            }
            .frame(height: PinnedStripMetrics.height)
            .background {
              GeometryReader { content in
                Color.clear.preference(
                  key: PinStripBounds.self,
                  value: content.frame(in: .named("pin-strip-viewport")))
              }
            }
          }
          .coordinateSpace(name: "pin-strip-viewport")
          .onPreferenceChange(PinStripBounds.self) { contentBounds = $0 }
          .scrollIndicators(.hidden)
          .mask {
            HStack(spacing: 0) {
              LinearGradient(
                colors: [contentBounds.minX < -0.5 ? .clear : .white, .white],
                startPoint: .leading, endPoint: .trailing
              ).frame(width: PinnedStripMetrics.inset)
              Color.white
              LinearGradient(
                colors: [.white, contentBounds.maxX > geometry.size.width + 0.5 ? .clear : .white],
                startPoint: .leading, endPoint: .trailing
              ).frame(width: PinnedStripMetrics.inset)
            }
          }
          .onChange(of: model.pinRequestRevision) { _, _ in
            if imageCount > PinnedStripMetrics.maximumVisibleSlots,
              let last = model.pinnedImages.last
            {
              proxy.scrollTo(last.id, anchor: .trailing)
            }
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

private struct PinStripBounds: PreferenceKey {
  static let defaultValue: CGRect = .zero
  static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private struct PinThumbnail: View {
  let file: URL?
  let revision: UInt64
  @State private var image: CGImage?
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08))
      if let image {
        Image(decorative: image, scale: 1).resizable().scaledToFill()
          .frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
          .clipped()
      } else {
        WorkbenchGlyph(.photoUnavailable).foregroundStyle(.secondary)
      }
    }.frame(width: PinnedStripMetrics.thumbnail, height: PinnedStripMetrics.thumbnail)
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .scaleEffect(hovering ? 1.18 : 1)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
      .onHover { hovering = $0 }
      .task(id: ThumbnailRequest(file: file, revision: revision)) {
        image = nil
        guard let file else { return }
        let result = await ThumbnailPipeline.shared.load(file)
        if !Task.isCancelled { image = result }
      }
  }
}

@MainActor struct PinnedImagePreview: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let item: ShelfItem
  var dismissPreview: (() -> Void)? = nil
  var size = CGSize(width: 480, height: 360)
  @State private var image: CGImage?
  @State private var finished = false
  @State private var editingTags = false
  var body: some View {
    VStack(spacing: 12) {
      Text(item.title).font(.headline).lineLimit(1)
      HStack(spacing: 8) {
        if let origin = item.imageOrigin { Text(origin.title) }
        Text(item.created, format: .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
        if let source = item.sourceURL {
          Button { model.open(source) } label: {
            WorkbenchSymbol.external.label(source.host ?? "打开来源")
          }.buttonStyle(.plain)
            .help(source.absoluteString)
            .accessibilityLabel("打开图片来源")
        }
      }.font(.caption).foregroundStyle(.secondary)
      ZStack {
        if let image {
          Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else if finished {
          WorkbenchSymbol.photoUnavailable.label("本地图片已失效或无法读取")
        } else {
          ProgressView()
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      HStack {
        Button("复制图片") { model.copyImage(item) }.disabled(image == nil)
        if model.items.contains(where: { $0.id == item.id }) {
          Button("编辑标签…") { editingTags = true }
            .disabled(!prompts.mayEditTags || prompts.isBusy || image == nil)
        }
        if let file = model.url(for: item) {
          WorkbenchSymbol.drag.label("拖出副本").onDrag {
            ShelfDragProvider.make(file: file, title: item.title)
          }
        }
        Spacer()
        Button(model.isPinned(model.pinTargetID(item)) ? "取消固定" : "固定到图条") {
          if model.isPinned(model.pinTargetID(item)) {
            model.unpin(model.pinTargetID(item))
          } else {
            model.pin(item)
          }
        }.disabled(image == nil)
        Button("悬浮参考") { _ = model.openReference(model.pinTargetID(item)) }
          .disabled(
            image == nil || !model.isPinned(model.pinTargetID(item))
              || model.isPendingClipboardPin(item.id)
          )
        Button("关闭") {
          if let dismissPreview { dismissPreview() } else { model.previewingImage = nil }
        }
        .keyboardShortcut(.cancelAction)
      }.font(.caption)
    }.padding(18).frame(width: size.width, height: size.height).preferredColorScheme(.dark)
      .sheet(isPresented: $editingTags) {
        ImageKeywordEditor(item: item, file: model.url(for: item), revision: model.assetRevision,
          tags: prompts.imageTags[item.id]) { tags, expected in
          try prompts.saveEditedTags(tags, for: item.id, expected: expected)
        }
      }
      .task(id: ThumbnailRequest(file: model.url(for: item), revision: model.assetRevision)) {
        image = nil
        finished = false
        guard let file = model.url(for: item) else {
          finished = true
          return
        }
        let result = await ThumbnailPipeline.shared.load(file, maxPixelSize: 1200)
        if !Task.isCancelled {
          image = result
          finished = true
        }
      }
  }
}
