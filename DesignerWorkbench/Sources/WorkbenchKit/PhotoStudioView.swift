import AppKit
import IslandCore
import SwiftUI

@MainActor struct PhotoStudioView: View {
  let item: ShelfItem
  let file: URL
  @ObservedObject var model: WorkbenchModel
  let dismiss: () -> Void
  let didSave: (ShelfItem) -> Void

  private enum Panel: String, CaseIterable {
    case adjust = "调整", crop = "裁切"
  }

  private enum Comparison: String, CaseIterable {
    case edited = "效果", original = "原图", split = "并排"
  }

  private enum Zoom: String, CaseIterable {
    case fit = "适合窗口", double = "放大 2 倍", quadruple = "放大 4 倍"

    var factor: CGFloat {
      switch self {
      case .fit: 1
      case .double: 2
      case .quadruple: 4
      }
    }
  }

  private enum Look: String, CaseIterable {
    case neutral = "中性", warm = "暖调", soft = "柔和", blackAndWhite = "黑白"
  }

  private struct PreviewRequest: Equatable {
    let source: ThumbnailFileVersion?
    let edits: PhotoStudioEdits
  }

  private struct RenderedPreview {
    let image: CGImage
    let edits: PhotoStudioEdits
    let histogram: PhotoStudioHistogram?
  }

  private struct Snapshot: Equatable {
    let edits: PhotoStudioEdits
    let preset: PhotoCropPreset
  }

  private static let renderer = PhotoStudioRenderer()
  @State private var source: PhotoStudioSource?
  @State private var originalHistogram: PhotoStudioHistogram?
  @State private var preview: RenderedPreview?
  @State private var edits = PhotoStudioEdits()
  @State private var preset = PhotoCropPreset.free
  @State private var panel = Panel.adjust
  @State private var comparison = Comparison.edited
  @State private var zoom = Zoom.fit
  @State private var undoStack: [Snapshot] = []
  @State private var redoStack: [Snapshot] = []
  @State private var editingStart: Snapshot?
  @State private var format = LibraryImageFormat.png
  @State private var loadError: String?
  @State private var previewError: String?
  @State private var issue: String?
  @State private var saveTask: Task<Void, Never>?

  private var isSaving: Bool { saveTask != nil }
  private var hasEdits: Bool { edits != PhotoStudioEdits() }
  private var snapshot: Snapshot { Snapshot(edits: edits, preset: preset) }
  private var editBinding: Binding<PhotoStudioEdits> {
    Binding(get: { edits }, set: { value in updateEdit { edits = value } })
  }

  var body: some View {
    let request = PreviewRequest(source: source?.version, edits: panel == .crop ? edits.withoutCrop : edits)
    let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1100, height: 760)
    VStack(spacing: 0) {
      header
      LibraryStyle.divider
      HStack(spacing: 0) {
        canvas
        LibraryStyle.divider
        sidebar
      }
      if let error = issue ?? previewError {
        Text(error).font(.callout).foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.vertical, 8)
      }
      LibraryStyle.divider
      footer
    }
    .frame(width: min(986, screen.width - 48), height: min(670, screen.height - 70))
    .background(LibraryStyle.chrome)
    .tint(LibraryStyle.accent)
    .task {
      do {
        let image = try await Self.renderer.load(file)
        let histogram = await histogram(for: image.thumbnail)
        if !Task.isCancelled {
          originalHistogram = histogram
          source = image
        }
      } catch {
        if !Task.isCancelled { loadError = error.localizedDescription }
      }
    }
    .task(id: request) {
      guard let source else { return }
      do {
        if request.edits == PhotoStudioEdits() {
          preview = RenderedPreview(image: source.thumbnail, edits: request.edits, histogram: originalHistogram)
          previewError = nil
          return
        }
        try await Task.sleep(for: .milliseconds(35))
        let rendered = try await Self.renderer.preview(
          source.thumbnail, edits: request.edits, referenceSize: source.size)
        let histogram = await histogram(for: rendered)
        if !Task.isCancelled {
          preview = RenderedPreview(image: rendered, edits: request.edits, histogram: histogram)
          previewError = nil
        }
      } catch {
        if !Task.isCancelled { previewError = error.localizedDescription }
      }
    }
    .onDisappear { saveTask?.cancel() }
  }

  private func histogram(for image: CGImage) async -> PhotoStudioHistogram? {
    await Task.detached(priority: .utility) { PhotoStudioHistogram.measure(image) }.value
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
      HStack(spacing: 3) {
        Button("撤销", systemImage: "arrow.uturn.backward") { undo() }
          .keyboardShortcut("z", modifiers: [.command])
          .help("撤销").disabled(undoStack.isEmpty)
        Button("重做", systemImage: "arrow.uturn.forward") { redo() }
          .keyboardShortcut("z", modifiers: [.command, .shift])
          .help("重做").disabled(redoStack.isEmpty)
      }
      .labelStyle(.iconOnly)
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 30, padding: 0))
      .disabled(isSaving)
      Picker("前后对比", selection: $comparison) {
        ForEach(Comparison.allCases, id: \.self) { value in
          if panel != .crop || value != .split { Text(value.rawValue).tag(value) }
        }
      }
      .pickerStyle(.segmented).labelsHidden().frame(width: 155)
      .accessibilityLabel("前后对比").disabled(source == nil || isSaving)
    }
    .padding(.horizontal, 16).frame(height: 54)
  }

  private var canvas: some View {
    Group {
      if let source {
        let effect = panel == .crop && preview?.edits.crop != PhotoCrop.full ? nil : preview
        switch comparison {
        case .original:
          previewPane(source.thumbnail, label: "原图预览")
        case .edited:
          let cropReady = effect.map { $0.edits.quarterTurns == edits.quarterTurns } ?? (edits.quarterTurns == 0)
          previewPane(effect?.image ?? source.thumbnail, label: "图片编辑预览",
            showsCrop: panel == .crop && cropReady)
        case .split:
          HStack(spacing: 0) {
            previewPane(source.thumbnail, label: "原图")
              .overlay(alignment: .topLeading) { comparisonLabel("原图") }
            LibraryStyle.divider
            previewPane(effect?.image ?? source.thumbnail, label: "调整后")
              .overlay(alignment: .topLeading) { comparisonLabel("调整后") }
          }
        }
      } else if let loadError {
        LibraryEmptyState(title: "无法打开图片", symbol: "photo.badge.exclamationmark", detail: loadError)
      } else {
        ProgressView().accessibilityLabel("正在读取图片")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LibraryStyle.canvas)
    .disabled(isSaving)
  }

  private func previewPane(_ image: CGImage, label: String, showsCrop: Bool = false) -> some View {
    GeometryReader { geometry in
      let fit = fittedSize(image, in: geometry.size)
      let factor = panel == .crop ? 1 : zoom.factor
      let size = CGSize(width: fit.width * factor, height: fit.height * factor)
      let photo = Image(decorative: image, scale: 1)
        .resizable().frame(width: size.width, height: size.height)
        .background { PhotoTransparencyGrid() }
        .overlay {
          if showsCrop, let source {
            PhotoCropOverlay(crop: Binding(get: { edits.crop }, set: { crop in
              updateEdit { edits.crop = crop }
            }), size: size, ratio: preset.normalizedRatio(for: edits.orientedSize(source.size)),
              onEditingChanged: editingChanged)
          }
        }
        .accessibilityLabel(label)
      if factor == 1 {
        photo.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView([.horizontal, .vertical]) {
          photo.padding(18).frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
        }
        .defaultScrollAnchor(.center)
      }
    }
  }

  private func comparisonLabel(_ title: String) -> some View {
    Text(title).font(.caption.weight(.semibold))
      .padding(.horizontal, 8).padding(.vertical, 4)
      .background(LibraryStyle.chrome, in: RoundedRectangle(cornerRadius: 5))
      .padding(9).accessibilityHidden(true)
  }

  private func fittedSize(_ image: CGImage, in bounds: CGSize) -> CGSize {
    let width = CGFloat(image.width)
    let height = CGFloat(image.height)
    let scale = min(max(1, bounds.width - 36) / width, max(1, bounds.height - 36) / height)
    return CGSize(width: width * scale, height: height * scale)
  }

  private var sidebar: some View {
    VStack(spacing: 10) {
      PhotoStudioHistogramView(histogram: comparison == .original ? originalHistogram : preview?.histogram)
      Picker("编辑工具", selection: $panel) {
        ForEach(Panel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented).labelsHidden().accessibilityLabel("编辑工具")
      .onChange(of: panel) { _, _ in
        editingChanged(false)
        comparison = .edited
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if panel == .adjust {
            Menu {
              ForEach(Look.allCases, id: \.self) { look in
                Button(look.rawValue) { applyLook(look) }
              }
            } label: {
              Label("预设", systemImage: "sparkles")
            }
            .menuStyle(.borderlessButton)
            .help("应用一组调色参数")
            PhotoStudioControls(edits: editBinding, onEditingChanged: editingChanged)
          } else if let source {
            cropTools(source)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(14)
    .frame(width: 294)
    .background(LibraryStyle.panel)
    .disabled(source == nil || isSaving)
  }

  private func applyLook(_ look: Look) {
    updateEdit {
      var tuned = PhotoStudioEdits()
      tuned.crop = edits.crop
      tuned.quarterTurns = edits.quarterTurns
      tuned.flipHorizontal = edits.flipHorizontal
      tuned.flipVertical = edits.flipVertical
      tuned.straighten = edits.straighten
      switch look {
      case .neutral: break
      case .warm:
        tuned.temperature = 22
        tuned.highlights = -10
        tuned.vibrance = 12
      case .soft:
        tuned.contrast = -14
        tuned.shadows = 14
        tuned.clarity = -12
      case .blackAndWhite:
        tuned.monochrome = true
        tuned.contrast = 14
        tuned.highlights = -8
      }
      edits = tuned
      comparison = .edited
    }
  }

  private func cropTools(_ source: PhotoStudioSource) -> some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(spacing: 5) {
        Button("逆时针旋转 90°", systemImage: "rotate.left") { rotate(clockwise: false) }
          .help("逆时针旋转 90°")
        Button("顺时针旋转 90°", systemImage: "rotate.right") { rotate(clockwise: true) }
          .help("顺时针旋转 90°")
        Button("水平翻转", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
          flip(horizontal: true)
        }
        .help("水平翻转").accessibilityAddTraits(edits.flipHorizontal ? .isSelected : [])
        Button("垂直翻转", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
          flip(horizontal: false)
        }
        .help("垂直翻转").accessibilityAddTraits(edits.flipVertical ? .isSelected : [])
      }
      .labelStyle(.iconOnly)
      .buttonStyle(LibraryButtonStyle(height: 32, padding: 4))

      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("拉直")
          Spacer()
          Text(edits.straighten.formatted(.number.precision(.fractionLength(1))) + "°")
            .monospacedDigit().foregroundStyle(LibraryStyle.muted)
        }
        .font(.caption).accessibilityHidden(true)
        Slider(value: Binding(get: { edits.straighten }, set: { angle in
          updateEdit { edits.straighten = (angle * 10).rounded() / 10 }
        }), in: -15...15, onEditingChanged: editingChanged)
        .controlSize(.small).accessibilityLabel("拉直")
        .accessibilityValue(edits.straighten.formatted(.number.precision(.fractionLength(1))) + "°")
      }
      Picker("比例", selection: Binding(get: { preset }, set: { value in
        updateEdit {
          preset = value
          if let ratio = value.normalizedRatio(for: edits.orientedSize(source.size)) {
            let center = CGPoint(x: edits.crop.midX, y: edits.crop.midY)
            edits.crop = PhotoCrop.centered(ratio: ratio, about: center)
          }
        }
      })) {
        ForEach(PhotoCropPreset.allCases) { Text($0.rawValue).tag($0) }
      }
      cropPosition("水平位置", isHorizontal: true)
      cropPosition("垂直位置", isHorizontal: false)
      HStack {
        Button("重置裁切与旋转", systemImage: "arrow.counterclockwise") {
          updateEdit {
            preset = .free
            edits.crop = PhotoCrop.full
            edits.quarterTurns = 0
            edits.flipHorizontal = false
            edits.flipVertical = false
            edits.straighten = 0
          }
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
        .disabled(edits.crop == PhotoCrop.full && preset == .free && edits.quarterTurns == 0
          && !edits.flipHorizontal && !edits.flipVertical && edits.straighten == 0)
        Spacer(minLength: 2)
        Button("完成裁切") { panel = .adjust }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected))
      }
    }
  }

  private func rotate(clockwise: Bool) {
    updateEdit {
      edits.crop = PhotoCrop.rotated(edits.crop, clockwise: clockwise)
      preset = preset.rotated
      edits.quarterTurns = (edits.quarterTurns + (clockwise ? 1 : 3)) % 4
      let wasFlippedHorizontally = edits.flipHorizontal
      edits.flipHorizontal = edits.flipVertical
      edits.flipVertical = wasFlippedHorizontally
    }
  }

  private func flip(horizontal: Bool) {
    updateEdit {
      edits.crop = PhotoCrop.flipped(edits.crop, horizontal: horizontal)
      if horizontal { edits.flipHorizontal.toggle() }
      else { edits.flipVertical.toggle() }
      edits.straighten = -edits.straighten
    }
  }

  @ViewBuilder private func cropPosition(_ title: String, isHorizontal: Bool) -> some View {
    let span = isHorizontal ? edits.crop.width : edits.crop.height
    if span < 0.9999 {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption).foregroundStyle(LibraryStyle.muted).accessibilityHidden(true)
        Slider(value: Binding(get: { isHorizontal ? edits.crop.minX : edits.crop.minY }, set: { position in
          updateEdit {
            if isHorizontal { edits.crop.origin.x = position }
            else { edits.crop.origin.y = position }
          }
        }), in: 0...(1 - span), onEditingChanged: editingChanged)
        .controlSize(.small)
        .accessibilityLabel(title)
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if let source {
        let size = comparison == .original ? source.size
          : PhotoCrop.pixelRect(edits.crop, size: edits.orientedSize(source.size)).size
        Text("\(Int(size.width)) × \(Int(size.height)) px")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
        Picker("预览缩放", selection: $zoom) {
          ForEach(Zoom.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden().fixedSize().accessibilityLabel("预览缩放")
        .disabled(panel == .crop || isSaving)
      }
      Spacer()
      if isSaving {
        ProgressView().controlSize(.small).accessibilityLabel("正在生成副本")
        Button("取消保存") { saveTask?.cancel() }.keyboardShortcut(.cancelAction)
      } else {
        Button("重置") {
          updateEdit {
            edits = PhotoStudioEdits()
            preset = .free
          }
          comparison = .edited
          issue = nil
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet)).disabled(!hasEdits && preset == .free)
        Button("关闭", action: dismiss).keyboardShortcut(.cancelAction)
        Picker("副本格式", selection: $format) {
          ForEach(LibraryImageFormat.allCases) { option in Text(option.rawValue).tag(option) }
        }
        .labelsHidden().fixedSize().accessibilityLabel("副本格式")
        Button("另存副本", action: save)
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .disabled(!hasEdits || source == nil || !model.mayWrite)
      }
    }
    .padding(.horizontal, 16).frame(height: 50)
  }

  private func updateEdit(_ change: () -> Void) {
    let before = snapshot
    change()
    if editingStart == nil { record(before) }
  }

  private func editingChanged(_ editing: Bool) {
    if editing {
      if editingStart == nil { editingStart = snapshot }
    } else if let before = editingStart {
      editingStart = nil
      record(before)
    }
  }

  private func record(_ before: Snapshot) {
    guard before != snapshot else { return }
    undoStack.append(before)
    if undoStack.count > 40 { undoStack.removeFirst() }
    redoStack.removeAll()
  }

  private func undo() {
    editingChanged(false)
    guard let previous = undoStack.popLast() else { return }
    redoStack.append(snapshot)
    edits = previous.edits
    preset = previous.preset
  }

  private func redo() {
    editingChanged(false)
    guard let next = redoStack.popLast() else { return }
    undoStack.append(snapshot)
    edits = next.edits
    preset = next.preset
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
