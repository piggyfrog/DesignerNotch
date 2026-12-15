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
  @State private var readAttempt = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header
      LibraryStyle.divider
      Group {
        if let plan {
          choices(plan).disabled(task != nil || converted != nil)
        } else if let error {
          Label(error, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          ProgressView().controlSize(.small).accessibilityLabel("正在读取素材")
            .frame(maxWidth: .infinity)
        }
      }
      .frame(minHeight: 64)
      if plan != nil, let error {
        Text(error).font(.callout).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
      LibraryStyle.divider
      footer
    }
    .padding(20).frame(width: 400)
    .background(LibraryStyle.chrome)
    .tint(LibraryStyle.accent)
    .preferredColorScheme(.dark)
    .task(id: readAttempt) { await loadFormats() }
    .onDisappear { task?.cancel() }
  }

  private var header: some View {
    HStack(spacing: 12) {
      Group {
        if ShelfGalleryCategory.kind(of: item) == .videos {
          LibraryVideoPoster(file: file, revision: model.assetRevision)
        } else {
          GalleryThumbnail(file: file, revision: model.assetRevision)
        }
      }
      .id(readAttempt)
      .frame(width: 46, height: 46)
      .imageCopyMenu(item: item, model: model)
      .background(LibraryStyle.well)
      .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.corner))
      VStack(alignment: .leading, spacing: 4) {
        Text("转换格式").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        WorkbenchFittingText(item.title).font(.callout).foregroundStyle(LibraryStyle.muted)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func choices(_ plan: MediaConversionPlan) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
      GridRow {
        Text("目标格式").accessibilityHidden(true)
        Picker("目标格式", selection: $format) {
          ForEach(plan.formats) { option in Text(option.label).tag(Optional(option)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("目标格式")
      }
      GridRow {
        Text("保存方式").accessibilityHidden(true)
        Picker("保存方式", selection: $destination) {
          ForEach(MediaConversionDestination.allCases) { option in Text(option.rawValue).tag(option) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("保存方式")
      }
    }
    .font(.callout)
    .foregroundStyle(LibraryStyle.muted)
    .labelsHidden()
    .pickerStyle(.segmented)
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if let task {
        ProgressView().controlSize(.small).accessibilityHidden(true)
        Text("正在转换").font(.caption).foregroundStyle(LibraryStyle.muted)
        Spacer(minLength: 0)
        Button("取消转换") { task.cancel() }
          .keyboardShortcut(.cancelAction)
          .help("停止转换，保留原素材")
      } else if let converted {
        Spacer()
        Button("完成") { didConvert(converted, destination) }
          .buttonStyle(LibraryButtonStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
      } else {
        if let plan, let format {
          let warnings = plan.warnings(for: format, destination: destination)
          if !warnings.isEmpty {
            Text(warnings.joined(separator: "\n")).font(.caption)
              .foregroundStyle(destination == .replace ? Color.orange : LibraryStyle.muted)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 0)
        Button("取消", action: dismiss).keyboardShortcut(.cancelAction)
        if format == nil && error != nil {
          Button { error = nil; readAttempt += 1 } label: {
            Text("重新读取").frame(minWidth: 88)
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
        } else {
          Button(action: convert) {
            Text(format.map(destination.actionTitle) ?? "转换").frame(minWidth: 88)
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .keyboardShortcut(.defaultAction)
          .disabled(format == nil || !model.mayWrite)
          .help(conversionHint)
        }
      }
    }
    .buttonStyle(LibraryButtonStyle())
    .frame(minHeight: 32)
  }

  private var conversionHint: String {
    guard format != nil else { return "正在读取素材" }
    guard model.mayWrite else { return model.libraryOperationActive ? "资料库操作进行中" : "资料库不可写" }
    return destination.actionHelp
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
