import AppKit
import IslandCore
import SwiftUI

struct PhotoStudioDisplay {
  enum Panel: String, CaseIterable {
    case adjust = "调整", crop = "裁切"
  }

  enum Comparison: String, CaseIterable {
    case edited = "效果", original = "原图", split = "并排"
  }

  enum Zoom: String, CaseIterable {
    case fit = "适合窗口", double = "放大 2 倍", quadruple = "放大 4 倍"

    var factor: CGFloat {
      switch self {
      case .fit: 1
      case .double: 2
      case .quadruple: 4
      }
    }
  }

  var panel = Panel.adjust {
    didSet { if panel != oldValue { comparison = .edited } }
  }
  var comparison = Comparison.edited
  private var preferredZoom = Zoom.fit
  var zoom: Zoom {
    get { panel == .crop ? .fit : preferredZoom }
    set { if panel != .crop { preferredZoom = newValue } }
  }

  mutating func showChanges() {
    if comparison == .original { comparison = .edited }
  }

  func showsEffect(_ rendered: PhotoStudioEdits) -> Bool {
    comparison != .original && (panel != .crop || rendered.crop == PhotoCrop.full)
  }
}

@MainActor struct PhotoStudioView: View {
  let item: ShelfItem
  let file: URL
  @ObservedObject var model: WorkbenchModel
  let dismiss: () -> Void
  let didSave: (ShelfItem) -> Void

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
  @State private var display = PhotoStudioDisplay()
  @State private var undoStack: [Snapshot] = []
  @State private var redoStack: [Snapshot] = []
  @State private var editingStart: Snapshot?
  @State private var format = LibraryImageFormat.png
  @State private var loadError: String?
  @State private var previewError: String?
  @State private var issue: String?
  @State private var saveTask: Task<Void, Never>?
  @State private var copying = false

  private var isSaving: Bool { saveTask != nil }
  private var hasEdits: Bool { edits != PhotoStudioEdits() }
  private var activePreview: RenderedPreview? {
    guard let preview, display.showsEffect(preview.edits) else { return nil }
    return preview
  }
  private var visibleHistogram: PhotoStudioHistogram? {
    guard let activePreview else { return originalHistogram }
    return activePreview.histogram
  }
  private var saveIssue: String? {
    if let loadError { return loadError }
    guard source != nil else { return "正在读取图片" }
    guard model.mayWrite else { return model.libraryOperationActive ? "资料库操作进行中" : "资料库不可写" }
    return hasEdits ? nil : "调整图片后即可另存副本"
  }
  private var snapshot: Snapshot { Snapshot(edits: edits, preset: preset) }
  private var editBinding: Binding<PhotoStudioEdits> {
    Binding(get: { edits }, set: { value in updateEdit { edits = value } })
  }

  var body: some View {
    let request = PreviewRequest(source: source?.version, edits: display.panel == .crop ? edits.withoutCrop : edits)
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
    .preferredColorScheme(.dark)
    .onChange(of: edits) { _, _ in
      display.showChanges()
      issue = nil
    }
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
        WorkbenchFittingText(item.title)
          .font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      Spacer(minLength: 5)
      if let source, source.frameCount > 1 {
        Text("首帧").font(.caption).foregroundStyle(LibraryStyle.muted)
          .help("编辑和保存第一帧")
      }
      HStack(spacing: 3) {
        Button("撤销", systemImage: "arrow.uturn.backward") { undo() }
          .keyboardShortcut("z", modifiers: [.command])
          .help(undoStack.isEmpty ? "没有可撤销的更改" : "撤销 ⌘Z").disabled(undoStack.isEmpty)
        Button("重做", systemImage: "arrow.uturn.forward") { redo() }
          .keyboardShortcut("z", modifiers: [.command, .shift])
          .help(redoStack.isEmpty ? "没有可重做的更改" : "重做 ⇧⌘Z").disabled(redoStack.isEmpty)
      }
      .labelStyle(.iconOnly)
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 30, padding: 0))
      .disabled(isSaving)
      Picker("前后对比", selection: $display.comparison) {
        ForEach(PhotoStudioDisplay.Comparison.allCases, id: \.self) { value in
          if display.panel != .crop || value != .split { Text(value.rawValue).tag(value) }
        }
      }
      .pickerStyle(.segmented).labelsHidden().frame(width: 155, alignment: .trailing)
      .accessibilityLabel("前后对比").disabled(source == nil || isSaving)
    }
    .padding(.horizontal, 16).frame(height: 54)
  }

  private var canvas: some View {
    Group {
      if let source {
        let effect = activePreview
        switch display.comparison {
        case .original:
          previewPane(source.thumbnail, label: "原图预览", original: true)
        case .edited:
          let cropReady = effect.map { $0.edits.quarterTurns == edits.quarterTurns } ?? (edits.quarterTurns == 0)
          previewPane(effect?.image ?? source.thumbnail, label: "图片编辑预览",
            showsCrop: display.panel == .crop && cropReady)
        case .split:
          HStack(spacing: 0) {
            previewPane(source.thumbnail, label: "原图", original: true)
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

  private func previewPane(_ image: CGImage, label: String, original: Bool = false, showsCrop: Bool = false) -> some View {
    GeometryReader { geometry in
      let fit = fittedSize(image, in: geometry.size)
      let factor = display.zoom.factor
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
        .contentShape(Rectangle())
        .imageCopyMenu {
          if original || !hasEdits {
            guard let source, model.url(for: item) == file, ThumbnailFileVersion.read(file) == source.version
            else { issue = PhotoStudioError.sourceChanged.localizedDescription; return }
            model.copyImage(item)
          } else {
            render(copyOnly: true)
          }
        }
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
      PhotoStudioHistogramView(histogram: visibleHistogram)
      HStack(spacing: 0) {
        Picker("编辑工具", selection: $display.panel) {
          ForEach(PhotoStudioDisplay.Panel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().accessibilityLabel("编辑工具")
        .onChange(of: display.panel) { _, _ in editingChanged(false) }
        Spacer(minLength: 6)
        if display.panel == .adjust {
          Menu {
            ForEach(Look.allCases, id: \.self) { look in
              Button(look.rawValue) { applyLook(look) }
            }
          } label: {
            Label("预设", systemImage: "sparkles")
          }
          .menuStyle(.borderlessButton)
          .help("替换当前调色和效果，保留裁切、旋转和翻转")
          .fixedSize()
        } else if source != nil {
          orientationTools
        }
      }
      .frame(height: 32)
      WorkbenchScrollView(surface: LibraryStyle.panel, inset: 0, reach: 9) {
        VStack(alignment: .leading, spacing: 10) {
          if display.panel == .adjust {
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
    }
  }

  private var orientationTools: some View {
    HStack(spacing: 5) {
      Button("逆时针旋转 90°", systemImage: "rotate.left") { rotate(clockwise: false) }
        .help("逆时针旋转 90°")
      Button("顺时针旋转 90°", systemImage: "rotate.right") { rotate(clockwise: true) }
        .help("顺时针旋转 90°")
      Button("水平翻转", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
        flip(horizontal: true)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: edits.flipHorizontal ? .selected : .control,
        height: 32, padding: 4))
      .help(edits.flipHorizontal ? "取消水平翻转" : "水平翻转")
      .accessibilityAddTraits(edits.flipHorizontal ? .isSelected : [])
      Button("垂直翻转", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
        flip(horizontal: false)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: edits.flipVertical ? .selected : .control,
        height: 32, padding: 4))
      .help(edits.flipVertical ? "取消垂直翻转" : "垂直翻转")
      .accessibilityAddTraits(edits.flipVertical ? .isSelected : [])
    }
    .labelStyle(.iconOnly)
    .buttonStyle(LibraryButtonStyle(height: 32, padding: 4))
  }

  private func cropTools(_ source: PhotoStudioSource) -> some View {
    VStack(alignment: .leading, spacing: 15) {
      VStack(alignment: .leading, spacing: 4) {
        let angleLabel = PhotoAdjustmentValue.label(edits.straighten, precision: 1, unit: "°")
        HStack {
          Text("拉直")
          Spacer()
          PhotoAdjustmentReadout(title: "拉直角度", display: angleLabel, changed: edits.straighten != 0) {
            updateEdit { edits.straighten = 0 }
          }
        }
        .font(.caption).accessibilityHidden(true)
        Slider(value: Binding(get: { edits.straighten }, set: { angle in
          updateEdit { edits.straighten = PhotoAdjustmentValue.snapped(angle, step: 0.1, range: -15...15) }
        }), in: -15...15, onEditingChanged: editingChanged)
        .controlSize(.small).accessibilityLabel("拉直")
        .accessibilityValue(angleLabel)
        .accessibilityAction(named: "重置拉直角度") { updateEdit { edits.straighten = 0 } }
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
        Button("完成裁切") { display.panel = .adjust }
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
        let size = display.comparison == .original ? source.size
          : PhotoCrop.pixelRect(edits.crop, size: edits.orientedSize(source.size)).size
        Text("\(Int(size.width)) × \(Int(size.height)) px")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
        Picker("预览缩放", selection: $display.zoom) {
          ForEach(PhotoStudioDisplay.Zoom.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden().fixedSize().accessibilityLabel("预览缩放")
        .disabled(display.panel == .crop || isSaving)
        .help(display.panel == .crop ? "裁切时适合窗口，完成后恢复原缩放" : "调整预览缩放，导出尺寸不变")
      }
      Spacer()
      if isSaving {
        ProgressView().controlSize(.small).accessibilityLabel(copying ? "正在复制图片" : "正在生成副本")
        Button(copying ? "取消复制" : "取消保存") { saveTask?.cancel() }.keyboardShortcut(.cancelAction)
          .buttonStyle(LibraryButtonStyle())
      } else {
        Button("重置") {
          updateEdit {
            edits = PhotoStudioEdits()
            preset = .free
          }
          issue = nil
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet)).disabled(!hasEdits && preset == .free)
        .help(hasEdits || preset != .free ? "重置所有调整和裁切" : "没有可重置的更改")
        Button("关闭", action: dismiss).buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
        Picker("副本格式", selection: $format) {
          ForEach(LibraryImageFormat.allCases) { option in Text(option.rawValue).tag(option) }
        }
        .labelsHidden().fixedSize().accessibilityLabel("副本格式")
        .help(format == .jpeg ? "JPEG 会将透明区域填充为白色" : "选择图片副本的格式")
        Button("另存副本", action: save)
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .disabled(saveIssue != nil)
          .help(saveIssue ?? "保存调整后的 \(format.rawValue) 副本，保留原图")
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

  private func save() { render(copyOnly: false) }

  private func render(copyOnly: Bool) {
    guard let source, !isSaving, copyOnly || saveIssue == nil else { return }
    let changes = edits
    let outputFormat = copyOnly ? LibraryImageFormat.png : format
    let pasteboardRevision = copyOnly ? NSPasteboard.general.changeCount : nil
    copying = copyOnly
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
        if let pasteboardRevision {
          let data = try Data(contentsOf: output)
          guard NSPasteboard.general.changeCount == pasteboardRevision else {
            issue = "剪贴板已更新，未覆盖新内容。"
            return
          }
          guard ClipboardWriter.write(data, for: .png) else { throw CocoaError(.fileWriteUnknown) }
          return
        }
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
