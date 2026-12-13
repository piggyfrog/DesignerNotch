import IslandCore
import SwiftUI

@MainActor struct PhotoBackgroundRemovalSheet: View {
  let item: ShelfItem
  let file: URL
  @ObservedObject var model: WorkbenchModel
  let dismiss: () -> Void
  let didSave: (ShelfItem) -> Void

  private static let renderer = PhotoStudioRenderer()
  @State private var result: PhotoBackgroundResult?
  @State private var comparesOriginal = false
  @State private var failure: String?
  @State private var saveError: String?

  var body: some View {
    VStack(spacing: 0) {
      header
      LibraryStyle.divider
      preview
      if let saveError {
        Text(saveError).font(.callout).foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.vertical, 8)
      }
      LibraryStyle.divider
      footer
    }
    .frame(width: 650, height: 500)
    .background(LibraryStyle.chrome)
    .tint(LibraryStyle.accent)
    .task {
      do {
        let prepared = try await Self.renderer.removeBackground(from: file)
        if !Task.isCancelled { result = prepared }
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text("去除背景").font(.headline).accessibilityAddTraits(.isHeader)
        Text(item.title).font(.caption).foregroundStyle(LibraryStyle.muted)
          .lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: 5)
      if let result, result.original.frameCount > 1 {
        Text("首帧").font(.caption).foregroundStyle(LibraryStyle.muted)
          .help("去除第一帧的背景")
      }
      Button(comparesOriginal ? "查看去背景效果" : "查看原图", systemImage: "rectangle.on.rectangle") {
        comparesOriginal.toggle()
      }
      .buttonStyle(LibraryButtonStyle(emphasis: comparesOriginal ? .selected : .control))
      .disabled(result == nil)
    }
    .padding(.horizontal, 16).frame(height: 54)
  }

  private var preview: some View {
    GeometryReader { geometry in
      ZStack {
        if let result {
          let image = comparesOriginal ? result.original.thumbnail : result.preview
          let width = CGFloat(image.width)
          let height = CGFloat(image.height)
          let scale = min(max(1, geometry.size.width - 36) / width,
            max(1, geometry.size.height - 36) / height)
          Image(decorative: image, scale: 1)
            .resizable().frame(width: width * scale, height: height * scale)
            .background { PhotoTransparencyGrid() }
        } else if let failure {
          LibraryEmptyState(title: "未能去除背景", symbol: "photo.badge.exclamationmark", detail: failure)
        } else {
          VStack(spacing: 12) {
            ProgressView()
            Text("正在识别前景").font(.callout).foregroundStyle(LibraryStyle.muted)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(LibraryStyle.canvas)
  }

  private var footer: some View {
    HStack {
      if let result {
        let size = result.original.size
        Text("\(Int(size.width)) × \(Int(size.height)) px")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      }
      Spacer()
      Button("关闭", action: dismiss).keyboardShortcut(.cancelAction)
      Button("另存 PNG 副本", action: save)
        .buttonStyle(LibraryButtonStyle(emphasis: .primary))
        .disabled(result == nil || !model.mayWrite)
    }
    .padding(.horizontal, 16).frame(height: 50)
  }

  private func save() {
    guard let result else { return }
    guard model.url(for: item) == file, ThumbnailFileVersion.read(file) == result.original.version
    else {
      saveError = "原图已变动，请重新打开去除背景。"
      return
    }
    let name = String((item.title as NSString).deletingPathExtension.prefix(144)) + " - 透明.png"
    if let copy = model.saveImportedFile(result.file, title: name, revealShelf: false,
      origin: item.imageOrigin ?? .file, sourceURL: item.sourceURL, editedCopy: true)
    {
      didSave(copy.item)
    } else {
      saveError = model.error ?? "无法保存透明 PNG 副本。"
      model.error = nil
    }
  }
}
