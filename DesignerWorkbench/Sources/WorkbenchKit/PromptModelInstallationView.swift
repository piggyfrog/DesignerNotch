import SwiftUI

@MainActor struct PromptModelInstallationView: View {
  @ObservedObject var coordinator: ImagePromptCoordinator

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          status
          Spacer(minLength: 4)
          controls
        }
        VStack(alignment: .leading, spacing: 6) {
          status
          controls
        }
      }
      if case .failed(let message) = coordinator.modelInstallation {
        Text(message).fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(.caption)
    .foregroundStyle(LibraryStyle.muted)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var status: some View {
    switch coordinator.modelInstallation {
    case .idle:
      if !coordinator.available {
        Text("本地推理组件不可用，请重新安装设计岛。")
      } else if !coordinator.canWriteModel {
        Text("当前资料库为只读。")
      } else {
        Text("用本地模型自动生成名称、标签和描述")
      }
    case .downloading(let progress):
      let percent = progress.formatted(.percent.precision(.fractionLength(0)))
      ProgressView(value: progress) {
        Text("正在下载 Qwen")
      } currentValueLabel: {
        Text(percent).monospacedDigit()
      }
      .progressViewStyle(.linear)
      .accessibilityLabel("正在下载 Qwen")
      .accessibilityValue(percent)
    case .verifying:
      activity("正在校验模型")
    case .installing:
      activity("正在安装模型")
    case .failed:
      Label("Qwen 安装失败", systemImage: "exclamationmark.circle")
    case .cancelled:
      Text("已取消模型下载。")
    case .completed:
      Label("Qwen 已安装", systemImage: "checkmark.circle")
    }
  }

  @ViewBuilder private var controls: some View {
    switch coordinator.modelInstallation {
    case .idle:
      if coordinator.available && coordinator.canWriteModel {
        downloadControls("安装 Qwen · \(coordinator.modelDownloadSize)")
      }
    case .failed, .cancelled:
      downloadControls("重新下载安装")
    case .downloading, .verifying:
      Button("取消安装") { coordinator.cancel() }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26))
    case .installing:
      EmptyView()
    case .completed:
      Button("关闭安装提示", systemImage: "xmark") {
        coordinator.dismissModelInstallationNotice()
      }
      .labelStyle(.iconOnly)
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
      .help("关闭安装提示")
    }
  }

  private func activity(_ title: String) -> some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.small).accessibilityHidden(true)
      Text(title)
    }
  }

  private func downloadControls(_ title: String) -> some View {
    HStack(spacing: 2) {
      Button(title, systemImage: "arrow.down.circle") { coordinator.download() }
        .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 26))
        .help("下载并安装本地 Qwen 模型")
        .disabled(!coordinator.canInstallModel)
      Link(destination: coordinator.modelSourceURL) {
        Label("查看模型来源", systemImage: "arrow.up.right").labelStyle(.iconOnly)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
      .help("查看模型来源")
    }
    .fixedSize()
  }
}
