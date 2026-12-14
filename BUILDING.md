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
