# Designer Workbench

设计岛的 SwiftUI 和 AppKit 模块。

- `IslandCore` 管理素材、剪贴板、参考图和模型文件等本地数据。
- `WorkbenchKit` 提供灵感库、图片编辑、视频预览、Chrome 网页收藏接收、截图、取色和刘海工具。
- `DesignerIsland` 是用于模块调试的独立入口。日常使用的完整应用对应仓库根目录的 `DesignerNotch` 目标。

在仓库根目录运行模块测试。

```sh
swift test --package-path DesignerWorkbench
```

应用构建和公开版打包见[构建与打包](../BUILDING.md)。分发时保留仓库许可和第三方声明。
