# 设计岛 v1.15.5 · 过程版

本版集中调整刘海工具栏、灵感库和编辑界面的视觉细节。项目将继续更新和维护。使用 0.14.47 或更新版本的用户可从菜单栏选择「检查更新…」前往下载。

## 本版变化

- **收起箭头**显示时始终位于顶部工具栏最右侧。展开工作台后，截图、剪贴板和终端依次排在箭头左边。没有播放音乐时，悬停展开图钉栏仍会隐藏箭头。紧凑歌词模式保留播放和暂停按钮。
- **桌面参考图**平时只显示图片和边框。鼠标移入后显示关闭按钮和最多三个标签，移出、拖动或缩放时收起，减少对画面的遮挡。
- **透明图片**在图钉栏、图钉预览和灵感库缩略图中使用棋盘格衬底，深色和浅色图形都更容易辨认。原始文件保持不变。
- **刘海区域**调整了工具图标的位置、歌词两端的渐隐和图钉栏的滚动边缘，统一了音乐卡片与取色记录的间距。
- **灵感库**调整了工具栏、侧栏、详情和素材卡片的布局。滚动区域的渐隐会随滚动位置变化。
- **图片与视频编辑**改善了裁切、调节控件、直方图和视频时间轴预览的显示。

## 下载与更新

- 本版为 **1.15.5（135）**，面向配备刘海屏的各代 MacBook Air 和 MacBook Pro，要求 Apple 芯片和 macOS 14 或更新版本。
- 下载 [DMG 安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.5/DesignerNotch-1.15.5-arm64.dmg) 和 [校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.5/DesignerNotch-1.15.5-arm64.dmg.sha256)，放在同一目录运行 `shasum -a 256 -c DesignerNotch-1.15.5-arm64.dmg.sha256`。确认结果为 `OK` 后退出旧版，将「设计岛」拖入「应用程序」替换。
- 应用采用临时签名，尚未通过 Apple 公证，系统可能限制首次打开。安装包内含推理助手，Qwen 模型可在应用中按需安装。参见[安装说明](https://github.com/piggyfrog/DesignerNotch/blob/v1.15.5/README.md)和 [Chrome 本地测试教程](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)。

## 在本地体验 Chrome 扩展 0.3.6

> **Chrome 商店版扩展「设计岛 · 网页收藏」正在审核中**（2026 年 12 月 15 日更新）。审核期间可按下方步骤在本地体验 0.3.6 测试版。

1. 将设计岛安装到「应用程序」并打开。[下载本版源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v1.15.5.zip)，解压后保留文件夹。
2. 在 Google Chrome 120 或更高版本中打开 `chrome://extensions/`，开启「开发者模式」，选择「加载已解压的扩展程序」，指定 **`DesignerNotch-1.15.5/ChromeExtension`**。
3. 在 Mac「终端」注册接收端。以下命令需要 Python 3，适用于解压到「下载」文件夹的情况。它会将接收端切换为**仅允许测试版连接**。商店版上线后，如需保留两种连接，请改用[双版本注册命令](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md#同时保留两个-id)。

   ```sh
   cd "$HOME/Downloads/DesignerNotch-1.15.5" && /bin/zsh scripts/register-designer-chrome-host.sh
   ```

4. 注册成功后刷新网页，右键图片选择「保存到设计岛灵感库」，切回设计岛按 **⌘L** 核对。也可以拖到刘海，或从扩展菜单勾选本页素材后再确认导入。

[查看详细教程、常见问题与切回商店版的方法](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)

## 验证范围

已完成编译、自动化测试和部分界面的离屏检查。尚未完成各机型的实机验收。
