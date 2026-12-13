import IslandCore
import SwiftUI

@MainActor struct MediaFormatConversionSheet: View {
  let item: ShelfItem
  let file: URL
  @ObservedObject var model: WorkbenchModel
  let dismiss: () -> Void
  let didConvert: (ShelfItem, MediaConversionDestination) -> Void

  @State private var plan: MediaConversionPlan?
  @State private var format: MediaConversionFormat?
  @State private var destination = MediaConversionDestination.replace
  @State private var task: Task<Void, Never>?
  @State private var error: String?
  @State private var converted: ShelfItem?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 5) {
        Text("转换格式").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Text(item.title).font(.callout).foregroundStyle(LibraryStyle.muted)
          .lineLimit(2).truncationMode(.middle)
      }
      if let plan {
        choices(plan).disabled(task != nil || converted != nil)
      } else if error == nil {
        ProgressView().controlSize(.small).accessibilityLabel("正在读取素材")
          .frame(maxWidth: .infinity, minHeight: 72)
      }
      if let error {
        Text(error).font(.callout).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
      LibraryStyle.divider
      HStack(spacing: 8) {
        if task != nil {
          ProgressView().controlSize(.small)
          Text("正在转换").font(.caption).foregroundStyle(LibraryStyle.muted)
        }
        Spacer()
        if let converted {
          Button("完成") { didConvert(converted, destination) }.keyboardShortcut(.defaultAction)
        } else if let task {
          Button("取消转换") { task.cancel() }.keyboardShortcut(.cancelAction)
        } else {
          Button("取消", action: dismiss).keyboardShortcut(.cancelAction)
          Button("转换", action: convert).keyboardShortcut(.defaultAction)
            .disabled(format == nil || !model.mayWrite)
        }
      }
    }
    .padding(20).frame(width: 400)
    .background(LibraryStyle.chrome)
    .task { await loadFormats() }
    .onDisappear { task?.cancel() }
  }

  private func choices(_ plan: MediaConversionPlan) -> some View {
    VStack(alignment: .leading, spacing: 13) {
      Picker("目标格式", selection: $format) {
        ForEach(plan.formats) { option in Text(option.label).tag(Optional(option)) }
      }
      .accessibilityLabel("目标格式")
      Picker("保存方式", selection: $destination) {
        ForEach(MediaConversionDestination.allCases) { option in Text(option.rawValue).tag(option) }
      }
      .pickerStyle(.radioGroup).labelsHidden().accessibilityLabel("保存方式")
      if plan.frameCount > 1 {
        Text(destination == .replace ? "只转换首帧。替换将移除原素材中的其余帧。" : "副本将保存首帧。")
          .font(.caption).foregroundStyle(destination == .replace ? Color.orange : LibraryStyle.muted)
      }
      if plan.hasAlpha && format == .image(.jpeg) {
        Text("JPEG 将以白色填充透明区域。")
          .font(.caption).foregroundStyle(LibraryStyle.muted)
      }
    }
  }

  private func loadFormats() async {
    do {
      let result = try await MediaFormatConverter.prepare(file: file, kind: ShelfGalleryCategory.kind(of: item))
      try Task.checkCancellation()
      plan = result
      format = result.formats.first
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }

  private func convert() {
    guard let plan, let format, task == nil, model.mayWrite else { return }
    let destination = destination
    error = nil
    task = Task { @MainActor in
      defer { task = nil }
      do {
        let folder = FileManager.default.temporaryDirectory
          .appendingPathComponent("designer-notch-conversion-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("Converted." + format.suffix)
        try await MediaFormatConverter.convert(file: file, version: plan.version, to: format, output: output)
        try Task.checkCancellation()
        let result = try model.commitFormatConversion(output, item: item, version: plan.version,
          destination: destination)
        if result.cleanupIncomplete {
          converted = result.item
          error = "已转换，旧文件未能清理。"
        } else {
          didConvert(result.item, destination)
        }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
