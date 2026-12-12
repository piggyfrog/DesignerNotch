import SwiftUI
import WorkbenchKit

struct CaptureFeedbackView: View {
  let kind: ScreenshotFeedback.Kind
  let message: String
  let requestPermission: () -> Bool
  let openSettings: () -> Void
  let revealApplication: () -> Void
  let saveRecovery: () -> Void
  let dismiss: () -> Void
  @State private var permissionResult: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(permissionResult ?? message)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      if kind == .permission {
        Button("在访达中显示当前应用", action: revealApplication)
          .buttonStyle(.link)
      }
      HStack {
        Spacer()
        Button("关闭", action: dismiss).keyboardShortcut(.cancelAction)
        switch kind {
        case .permission:
          Button("打开系统设置", action: openSettings)
          Button("申请录屏权限") {
            permissionResult = requestPermission()
              ? "已授予录屏权限。"
              : ScreenshotFeedback.permissionGuidance
          }
          .keyboardShortcut(.defaultAction)
        case .recovery:
          Button("另存截图…", action: saveRecovery).keyboardShortcut(.defaultAction)
        case .failure:
          EmptyView()
        }
      }
    }
    .padding(20)
    .frame(width: 430)
    .preferredColorScheme(.dark)
  }
}
