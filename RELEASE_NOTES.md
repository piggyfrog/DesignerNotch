# 设计岛 v0.14.46 · 过程版

这次更新集中改进灵感库的整理、迁移和日常浏览体验。设计岛会继续更新和维护。

## 资料库管理

- 支持创建备份、打包导出 `.designerpack` 和切换资料库。恢复备份时会校验文件，另建独立资料库，确认后再打开。
- 支持导入 Eagle 的 `.eaglepack`。先预览图片和视频，再添加选中项。导入结果区分新增、复用和未完成项目，可以停止或重试。
- 「最近删除」可预览并恢复素材。导出时区分「导出副本」和「导出并移出灵感库」，后者会将库内素材移到「最近删除」。

**分享前请注意**，完整备份和文件包可能包含剪贴板副本、最近删除的文件和来源网址。只分享单项素材时，使用「导出副本」。

## 交互与视觉

- 优化普通窗口和岛内小窗的筛选、排序及缩略图布局。图片和视频卡片在悬停时显示名称，长标题被截断时可查看全文，缺失文件会显示警示。
- 改进取色历史、截图保存、剪贴板撤销、图钉拖放和悬浮参考图的反馈。调整歌词滚动与播放控制的响应范围。
- 改进视频进度条悬停预览、拖动、逐帧定位和重播。图片编辑、去背景和格式转换会更清楚地显示预览和操作结果。

## 下载与更新

- 本版为 **0.14.46（131）**，面向配备刘海屏的各代 MacBook Air 和 MacBook Pro，要求 Apple 芯片和 macOS 14 或更新版本。
- 下载 [DMG 安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v0.14.46/DesignerNotch-0.14.46-arm64.dmg) 和 [校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v0.14.46/DesignerNotch-0.14.46-arm64.dmg.sha256)，放在同一目录运行 `shasum -a 256 -c DesignerNotch-0.14.46-arm64.dmg.sha256`。确认结果为 `OK` 后退出旧版，将「设计岛」拖入「应用程序」替换。
- 应用采用临时签名，尚未通过 Apple 公证，系统可能限制首次打开。安装包内含推理助手，Qwen 模型可在应用中按需安装。参见[安装说明](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.46/README.md)和 [Chrome 接收端设置](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.46/ChromeExtension/README.md#注册-mac-接收端)。

## 验证范围

已完成编译、自动化测试和离屏界面检查。缺少外部 Eagle 社区样本，对应的可选测试已跳过。新版尚未完成安装后的实机验收。
