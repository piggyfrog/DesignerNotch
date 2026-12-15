# 构建与打包

需要 Apple 芯片的 Mac、支持 Swift 6.2 或更新版本的 Xcode、Xcode Metal Toolchain 和 Python 3。推理助手依赖由 [Package.resolved](PromptInferenceWorker/Package.resolved) 锁定，模型权重在应用内按需下载。

## 编译与测试

```sh
swift build -c release
swift test
swift test --package-path DesignerWorkbench
DESIGNER_NOTCH_PUBLIC_BUILD=1 scripts/build-designer-app.sh release
```

最后一条命令生成 `build/Designer Notch.app`。公开配置使用标准用户数据目录。省略 `DESIGNER_NOTCH_PUBLIC_BUILD` 可构建开发版，数据保存在工程的 `.local-data` 目录。上游 Xcode 工程对应 Boring Notch 目标。

## 制作公开版 DMG

在发行标签对应的干净检出中构建，再运行以下命令。

```sh
DESIGNER_NOTCH_SOURCE_REVISION="$(git rev-parse HEAD)" \
  /bin/zsh scripts/package-public-release.sh 'build/Designer Notch.app' build/release
```

脚本生成 arm64 DMG 和 SHA-256 校验文件。打包时移除调试符号和开发数据路径，打包 Swift 兼容库并保留 Metal 资源和许可证，将临时签名、推理助手自检结果和 DMG 校验纳入检查。发布时把 DMG、校验文件和对应版本的 Git 标签放在同一个发布页。

安装与 macOS 打开说明见 [README](README.md)。

## 维护应用内提醒

应用通过 GitHub 公开接口读取最近 20 条发行记录，选择版本号最高的完整发行，包含公开过程版。标签格式为 `v主版本.次版本.修订号`。例如 `v0.14.48` 需要同时上传 `DesignerNotch-0.14.48-arm64.dmg` 和同名的 `.dmg.sha256` 校验文件。草稿和未传完的版本不会触发提醒。

Chrome 扩展的公告单独读取 `main` 分支的 [Updates/chrome.json](Updates/chrome.json)。待确认商店版在普通用户的 Chrome 中公开可安装后，将 `status` 从 `reviewing` 改为 `available`，同时更新 README 和扩展教程的审核说明，提交到 `main` 即可，无需重发 Mac 应用。审核已通过但尚未发布时，继续保留 `reviewing`。如果暂时下架，将状态改为 `unavailable`，更新检查将停止提供商店入口。

保持 `schema` 和 `extensionID` 不变。商店地址和更新链接由应用固定生成。不要在公告或客户端加入开发者凭证。
