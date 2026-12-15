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
- 应用采用临时签名，尚未通过 Apple 公证，系统可能限制首次打开。安装包内含推理助手，Qwen 模型可在应用中按需安装。参见[安装说明](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.46/README.md)和 [Chrome 本地测试教程](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)。

## 在本地体验 Chrome 扩展 0.3.6

> **Chrome 商店版扩展「设计岛 · 网页收藏」正在审核中**（2026 年 12 月 15 日更新）。审核期间可按下方步骤在本地体验 0.3.6 测试版。

1. 将设计岛安装到「应用程序」并打开。[下载本版源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v0.14.46.zip)，解压后保留文件夹。
2. 在 Google Chrome 120 或更高版本中打开 `chrome://extensions/`，开启「开发者模式」，选择「加载已解压的扩展程序」，指定 **`DesignerNotch-0.14.46/ChromeExtension`**。
3. 在 Mac「终端」注册接收端。以下命令需要 Python 3，适用于解压到「下载」文件夹的情况。它会将接收端切换为**仅允许测试版连接**。商店版上线后，如需保留两种连接，请改用[双版本注册命令](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md#同时保留两个-id)。

   ```sh
   cd "$HOME/Downloads/DesignerNotch-0.14.46" && /bin/zsh scripts/register-designer-chrome-host.sh
   ```

4. 注册成功后刷新网页，右键图片选择「保存到设计岛灵感库」，切回设计岛按 **⌘L** 核对。也可以拖到刘海，或从扩展菜单勾选本页素材后再确认导入。

[查看详细教程、常见问题与切回商店版的方法](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)

## 验证范围

已完成编译、自动化测试和离屏界面检查。缺少外部 Eagle 社区样本，对应的可选测试已跳过。新版尚未完成安装后的实机验收。
