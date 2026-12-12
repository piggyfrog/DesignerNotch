# 构建与打包

## 本地编译

需要 Apple 芯片的 Mac、支持 Swift 6.2 或更新版本的 Xcode，以及 Xcode 的 Metal Toolchain。推理助手的依赖版本记录在 [Package.resolved](PromptInferenceWorker/Package.resolved)，模型权重独立下载。

```sh
swift build -c release
swift test
swift test --package-path DesignerWorkbench
DESIGNER_NOTCH_PUBLIC_BUILD=1 scripts/build-designer-app.sh release
```

最后一条命令生成 `build/Designer Notch.app`。普通本地开发构建可省略 `DESIGNER_NOTCH_PUBLIC_BUILD`，数据保存在工程里的 `.local-data`。旧的 `boringNotch.xcodeproj` 用于上游应用。

## 构建发布镜像

```sh
/bin/zsh scripts/package-public-release.sh 'build/Designer Notch.app' build/release
```

产物包括可读的 DMG 和 SHA-256 校验文件。脚本复制应用包，使用公共应用标识和默认数据目录，移除调试符号并重新做临时签名。它保留可执行文件所需的 Metal 和许可证资源。首个发布包使用同一依赖锁定版本下已验证的推理助手，并对它的 C++ 诊断路径做了去标识处理。

公开分发时请把安装包及相同版本源码放在同一个发布页。安装包首次启动路径和系统权限随 macOS 与机器型号而异，工具链与安装说明见 [README](README.md)。
