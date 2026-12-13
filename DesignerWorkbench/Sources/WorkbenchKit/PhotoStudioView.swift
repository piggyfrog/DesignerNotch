import IslandCore
import SwiftUI

@MainActor struct PhotoStudioView: View {
  let item: ShelfItem
  let file: URL
  @ObservedObject var model: WorkbenchModel
  let dismiss: () -> Void
  let didSave: (ShelfItem) -> Void

  private enum Panel: String, CaseIterable {
    case adjust = "调色", crop = "裁切"
  }

  private struct PreviewRequest: Equatable {
    let source: ThumbnailFileVersion?
    let edits: PhotoStudioEdits
  }

  private struct RenderedPreview {
    let image: CGImage
    let crop: CGRect
  }

  private struct Adjustment: Identifiable {
    let name: String
    let key: WritableKeyPath<PhotoStudioEdits, Double>
    var range = -100.0...100.0
    var step = 1.0
    var unit = ""
    var id: String { name }

    func label(_ value: Double) -> String {
      let formatted = value.formatted(.number.precision(.fractionLength(step < 1 ? 2 : 0)))
      return (value > 0 ? "+" : "") + formatted + unit
    }
  }

  private static let tone: [Adjustment] = [
    Adjustment(name: "曝光", key: \.exposure, range: -2.0...2.0, step: 0.05, unit: " EV"),
    Adjustment(name: "对比度", key: \.contrast),
    Adjustment(name: "高光", key: \.highlights),
    Adjustment(name: "阴影", key: \.shadows),
  ]

  private static let color: [Adjustment] = [
    Adjustment(name: "色相", key: \.hue, range: -180.0...180.0, unit: "°"),
    Adjustment(name: "饱和度", key: \.saturation),
  ]

  private static let renderer = PhotoStudioRenderer()
  @State private var source: PhotoStudioSource?
  @State private var preview: RenderedPreview?
  @State private var edits = PhotoStudioEdits()
  @State private var preset = PhotoCropPreset.free
  @State private var panel = Panel.adjust
  @State private var compare = false
  @State private var format = LibraryImageFormat.png
  @State private var loadError: String?
  @State private var issue: String?
  @State private var saveTask: Task<Void, Never>?

  private var isSaving: Bool { saveTask != nil }
  private var hasEdits: Bool { edits != PhotoStudioEdits() }

  var body: some View {
    let request = PreviewRequest(source: source?.version, edits: panel == .crop ? edits.colorOnly : edits)
    VStack(spacing: 0) {
      header
      LibraryStyle.divider
      HStack(spacing: 0) {
        canvas
        LibraryStyle.divider
        sidebar
      }
      if let issue {
        Text(issue).font(.callout).foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.vertical, 8)
      }
      LibraryStyle.divider
      footer
    }
    .frame(width: 784, height: 542)
    .background(LibraryStyle.chrome)
    .tint(LibraryStyle.accent)
    .task {
      do {
        let image = try await Self.renderer.load(file)
        if !Task.isCancelled { source = image }
      } catch {
        if !Task.isCancelled { loadError = error.localizedDescription }
      }
    }
    .task(id: request) {
      guard let source else { return }
      do {
        let rendered = request.edits == PhotoStudioEdits() ? source.thumbnail
          : try await Self.renderer.preview(source.thumbnail, edits: request.edits)
        if !Task.isCancelled { preview = RenderedPreview(image: rendered, crop: request.edits.crop) }
      } catch {
        if !Task.isCancelled { issue = error.localizedDescription }
      }
    }
    .onDisappear { saveTask?.cancel() }
  }

  private var header: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text("图片工作室").font(.headline).accessibilityAddTraits(.isHeader)
        Text(item.title)
          .font(.caption).foregroundStyle(LibraryStyle.muted).lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: 5)
      if let source, source.frameCount > 1 {
        Text("首帧").font(.caption).foregroundStyle(LibraryStyle.muted)
          .help("编辑和保存第一帧")
      }
      Button(compare ? "返回效果" : "查看原图", systemImage: "rectangle.on.rectangle") { compare.toggle() }
        .buttonStyle(LibraryButtonStyle(emphasis: compare ? .selected : .control))
        .disabled(source == nil)
    }
    .padding(.horizontal, 16).frame(height: 54)
  }

  private var canvas: some View {
    GeometryReader { geometry in
      ZStack {
        if let source {
          let effect = panel == .crop && preview?.crop != PhotoCrop.full ? nil : preview?.image
          let image = compare ? source.thumbnail : (effect ?? source.thumbnail)
          let size = fittedSize(image, in: geometry.size)
          Image(decorative: image, scale: 1)
            .resizable().frame(width: size.width, height: size.height)
            .background { PhotoTransparencyGrid() }
            .overlay {
              if panel == .crop && !compare {
                PhotoCropOverlay(crop: $edits.crop, size: size, ratio: preset.normalizedRatio(for: source.size))
              }
            }
            .accessibilityLabel(compare ? "原图预览" : "图片编辑预览")
        } else if let loadError {
          LibraryEmptyState(title: "无法打开图片", symbol: "photo.badge.exclamationmark", detail: loadError)
        } else {
          ProgressView().accessibilityLabel("正在读取图片")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(LibraryStyle.canvas)
    .disabled(isSaving)
  }

  private func fittedSize(_ image: CGImage, in bounds: CGSize) -> CGSize {
    let width = CGFloat(image.width)
    let height = CGFloat(image.height)
    let scale = min(max(1, bounds.width - 36) / width, max(1, bounds.height - 36) / height)
    return CGSize(width: width * scale, height: height * scale)
  }

  private var sidebar: some View {
    VStack(spacing: 12) {
      Picker("编辑工具", selection: $panel) {
        ForEach(Panel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented).labelsHidden().accessibilityLabel("编辑工具")
      .onChange(of: panel) { _, _ in compare = false }
      ScrollView {
        VStack(alignment: .leading, spacing: 13) {
          if panel == .adjust {
            adjustments("色调", controls: Self.tone)
            LibraryStyle.divider
            adjustments("颜色", controls: Self.color)
          } else if let source {
            cropTools(source)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(13)
    .frame(width: 228)
    .background(LibraryStyle.panel)
    .disabled(source == nil || isSaving)
  }

  private func adjustments(_ title: String, controls: [Adjustment]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(LibraryStyle.muted)
        .accessibilityAddTraits(.isHeader)
      ForEach(controls) { control in
        let value = edits[keyPath: control.key]
        VStack(spacing: 2) {
          HStack {
            Text(control.name).font(.callout)
            Spacer()
            Text(control.label(value)).monospacedDigit().font(.caption)
              .foregroundStyle(value == 0 ? LibraryStyle.muted : LibraryStyle.accent)
          }
          .accessibilityHidden(true)
          Slider(value: Binding(get: { edits[keyPath: control.key] }, set: {
            edits[keyPath: control.key] = ($0 / control.step).rounded() * control.step
          }), in: control.range)
          .controlSize(.small)
          .accessibilityLabel(control.name).accessibilityValue(control.label(value))
        }
      }
    }
  }

  private func cropTools(_ source: PhotoStudioSource) -> some View {
    VStack(alignment: .leading, spacing: 15) {
      Picker("比例", selection: $preset) {
        ForEach(PhotoCropPreset.allCases) { Text($0.rawValue).tag($0) }
      }
      .onChange(of: preset) { _, value in
        if let ratio = value.normalizedRatio(for: source.size) {
          let center = CGPoint(x: edits.crop.midX, y: edits.crop.midY)
          edits.crop = PhotoCrop.centered(ratio: ratio, about: center)
        }
      }
      cropPosition("水平位置", isHorizontal: true)
      cropPosition("垂直位置", isHorizontal: false)
      Button("恢复裁切", systemImage: "arrow.counterclockwise") {
        preset = .free
        edits.crop = PhotoCrop.full
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
      .disabled(edits.crop == PhotoCrop.full && preset == .free)
      Button("完成裁切") { panel = .adjust }
        .buttonStyle(LibraryButtonStyle(emphasis: .selected))
    }
  }

  @ViewBuilder private func cropPosition(_ title: String, isHorizontal: Bool) -> some View {
    let span = isHorizontal ? edits.crop.width : edits.crop.height
    if span < 0.9999 {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption).foregroundStyle(LibraryStyle.muted).accessibilityHidden(true)
        Slider(value: Binding(get: { isHorizontal ? edits.crop.minX : edits.crop.minY }, set: { position in
          if isHorizontal { edits.crop.origin.x = position }
          else { edits.crop.origin.y = position }
        }), in: 0...(1 - span))
        .controlSize(.small)
        .accessibilityLabel(title)
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if let source {
        let size = PhotoCrop.pixelRect(compare ? PhotoCrop.full : edits.crop, size: source.size).size
        Text("\(Int(size.width)) × \(Int(size.height)) px")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      }
      Spacer()
      if isSaving {
        ProgressView().controlSize(.small).accessibilityLabel("正在生成副本")
        Button("取消保存") { saveTask?.cancel() }.keyboardShortcut(.cancelAction)
      } else {
        Button("重置") {
          edits = PhotoStudioEdits()
          preset = .free
          compare = false
          issue = nil
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet)).disabled(!hasEdits)
        Button("关闭", action: dismiss).keyboardShortcut(.cancelAction)
        Picker("副本格式", selection: $format) {
          ForEach([LibraryImageFormat.png, .jpeg]) { option in Text(option.rawValue).tag(option) }
        }
        .labelsHidden().fixedSize().accessibilityLabel("副本格式")
        Button("另存副本", action: save)
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .disabled(!hasEdits || source == nil || !model.mayWrite)
      }
    }
    .padding(.horizontal, 16).frame(height: 50)
  }

  private func save() {
    guard let source, !isSaving, hasEdits, model.mayWrite else { return }
    let changes = edits
    let outputFormat = format
    issue = nil
    saveTask = Task { @MainActor in
      defer { saveTask = nil }
      do {
        let workspace = FileManager.default.temporaryDirectory
          .appendingPathComponent("designer-notch-photo-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workspace) }
        let output = workspace.appendingPathComponent("Edited." + outputFormat.suffix)
        try await Self.renderer.save(file, version: source.version, edits: changes, format: outputFormat, to: output)
        try Task.checkCancellation()
        guard model.items.contains(where: { $0.id == item.id }), model.url(for: item) == file,
          ThumbnailFileVersion.read(file) == source.version
        else { throw PhotoStudioError.sourceChanged }
        let name = String((item.title as NSString).deletingPathExtension.prefix(144))
          + " - 编辑." + outputFormat.suffix
        if let copy = model.saveImportedFile(output, title: name, revealShelf: false,
          origin: item.imageOrigin ?? .file, sourceURL: item.sourceURL, editedCopy: true)
        {
          didSave(copy.item)
        } else {
          issue = model.error ?? PhotoStudioError.renderFailed.localizedDescription
          model.error = nil
        }
      } catch {
        if !Task.isCancelled { issue = error.localizedDescription }
      }
    }
  }
}
