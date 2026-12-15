import AppKit
import IslandCore

@MainActor protocol ColorSampling: AnyObject {
  var isActive: Bool { get }
  func sample(completion: @escaping @MainActor (ColorSampleOutcome) -> Void)
  /// Invalidates pending results. AppKit has no public API to dismiss an active sampler.
  func cancel()
}
extension ColorSampling { var isActive: Bool { false } }
enum ColorSampleOutcome: Sendable {
  case selected(PickedColor)
  case cancelled, unavailable, failed
}

@MainActor final class SystemColorSampler: ColorSampling {
  private var startTask: Task<Void, Never>?
  private var nativeSessionActive = false
  var isActive: Bool { startTask != nil || nativeSessionActive }
  private var generation = UUID()
  private var completion: (@MainActor (ColorSampleOutcome) -> Void)?
  static func converted(_ color: NSColor) -> PickedColor? {
    guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
    return PickedColor(
      red: Double(rgb.redComponent), green: Double(rgb.greenComponent),
      blue: Double(rgb.blueComponent))
  }
  func sample(completion: @escaping @MainActor (ColorSampleOutcome) -> Void) {
    guard startTask == nil, !nativeSessionActive else {
      completion(.unavailable)
      return
    }
    self.completion = completion
    let token = UUID()
    generation = token
    startTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(220))
      guard !Task.isCancelled, let self, self.generation == token else { return }
      self.startTask = nil
      self.nativeSessionActive = true
      // Explicit user action only; no screen recording request, screenshot, or global mouse tracking.
      let color = await NSColorSampler().sample()
      self.nativeSessionActive = false
      guard self.generation == token else { return }
      if let color {
        self.finish(Self.converted(color).map(ColorSampleOutcome.selected) ?? .failed)
      } else {
        self.finish(.cancelled)
      }
    }
  }
  func cancel() {
    generation = UUID()
    startTask?.cancel()
    startTask = nil
    // Native UI may remain until Escape; never inject keys or use private cancellation APIs.
    finish(.cancelled)
  }
  private func finish(_ result: ColorSampleOutcome) {
    let done = completion
    completion = nil
    done?(result)
  }
}

extension WorkbenchModel {
  /// The toolbar can redraw every animation frame. Check the live write lease
  /// on activation and before recording, not on each draw.
  var colorSamplingUnavailableReason: String? {
    if capturing { return "正在截图" }
    if sampling { return "正在取色" }
    if presentingDialog || confirmingClear || error != nil || previewingImage != nil {
      return "请先关闭当前对话框"
    }
    if libraryOperationActive || pendingImports > 0 { return "资料库正在处理素材" }
    if activePinDrag != nil { return "正在拖动图钉" }
    if colorStore == nil { return "无法读取取色历史" }
    if !storageWritable { return "取色历史不可写" }
    return nil
  }

  func pickColor() {
    if let reason = colorSamplingUnavailableReason {
      if colorStore == nil || !storageWritable { colorNotice = reason + "。" }
      return
    }
    guard mayWrite, colorStore != nil else {
      colorNotice = "取色历史不可写。"
      return
    }
    cancelPinDrag()
    colorNotice = nil
    sampling = true
    let token = UUID()
    colorSampleGeneration = token
    colorSampler.sample { [weak self] result in
      guard let self, self.colorSampleGeneration == token else { return }
      self.colorSampleGeneration = UUID()
      self.sampling = false
      switch result {
      case .selected(let color):
        do {
          guard self.mayWrite, let store = self.colorStore else {
            throw CocoaError(.fileWriteNoPermission)
          }
          try store.record(color)
          self.recentColors = store.items
          self.colorNotice = "已保存 \(color.hex)"
        } catch { self.colorNotice = "无法保存颜色。" }
      case .cancelled: self.colorNotice = "取色已取消。"
      case .unavailable: self.colorNotice = "请按 Esc 结束取色，然后重试。"
      case .failed: self.colorNotice = "无法读取颜色。"
      }
    }
  }
  func cancelColorSample() {
    colorSampleGeneration = UUID()
    if sampling { colorNotice = "取色已取消。" }
    sampling = false
    colorSampler.cancel()
  }
  @discardableResult func copyColor(
    _ color: PickedColor, to pasteboard: NSPasteboard = .general, showNotice: Bool = true
  ) -> Bool {
    guard recentColors.contains(color) else { return false }
    // Writes only after explicit click; never reads clipboard contents.
    let copied = ClipboardWriter.write(color.hex, to: pasteboard)
    if showNotice { colorNotice = copied ? "已复制 \(color.hex)" : "复制失败。请重试。" }
    return copied
  }
  var latestCaptureItem: ShelfItem? {
    latestCaptureID.flatMap { store?.item(withID: $0) }
  }
  func pinLatestCapture() { if let item = latestCaptureItem, !isPinned(item.id) { _ = pin(item) } }
}
