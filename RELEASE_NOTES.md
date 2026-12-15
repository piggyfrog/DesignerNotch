# 设计岛 v0.14.48 · 过程版

本版改善了灵感库、悬浮参考图和音乐卡片的交互。项目将继续更新和维护。0.14.47 用户可在菜单栏选择「检查更新…」，前往发布页下载新版。

## 本版变化

- **灵感库**调整了矮卡片的播放图标、视频时长和悬停标题，避免互相遮挡。图片或视频在原路径被替换后，缩略图会跟随刷新。查看来源时可读到中文文件名，分享链接的常见私密参数会收起。
- **悬浮参考图**在窄窗口中用图标提示图片失效，悬停可查看重新载入的方法。关闭和缩放区域保持可用。
- **Apple Music** 松开进度条后，滑块和时间一起停在目标位置，等待播放器确认。导入无效歌词会短暂提示，随后恢复原有同步歌词。
- **取色和文件选择**在操作暂不可用时提示原因，避免重复打开面板。导出灵感库前可查看备份范围。
- **更新提醒**分别处理应用和 Chrome 商店公告。两项检查中有一项失败时，可保留成功的结果并只重试失败的一项。

## 下载与更新

- 本版为 **0.14.48（133）**，面向配备刘海屏的各代 MacBook Air 和 MacBook Pro，要求 Apple 芯片和 macOS 14 或更新版本。
- 下载 [DMG 安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v0.14.48/DesignerNotch-0.14.48-arm64.dmg) 和 [校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v0.14.48/DesignerNotch-0.14.48-arm64.dmg.sha256)，放在同一目录运行 `shasum -a 256 -c DesignerNotch-0.14.48-arm64.dmg.sha256`。确认结果为 `OK` 后退出旧版，将「设计岛」拖入「应用程序」替换。
- 应用采用临时签名，尚未通过 Apple 公证，系统可能限制首次打开。安装包内含推理助手，Qwen 模型可在应用中按需安装。参见[安装说明](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.48/README.md)和 [Chrome 本地测试教程](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)。

## 在本地体验 Chrome 扩展 0.3.6

> **Chrome 商店版扩展「设计岛 · 网页收藏」正在审核中**（2026 年 12 月 15 日更新）。审核期间可按下方步骤在本地体验 0.3.6 测试版。

1. 将设计岛安装到「应用程序」并打开。[下载本版源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v0.14.48.zip)，解压后保留文件夹。
2. 在 Google Chrome 120 或更高版本中打开 `chrome://extensions/`，开启「开发者模式」，选择「加载已解压的扩展程序」，指定 **`DesignerNotch-0.14.48/ChromeExtension`**。
3. 在 Mac「终端」注册接收端。以下命令需要 Python 3，适用于解压到「下载」文件夹的情况。它会将接收端切换为**仅允许测试版连接**。商店版上线后，如需保留两种连接，请改用[双版本注册命令](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md#同时保留两个-id)。

   ```sh
   cd "$HOME/Downloads/DesignerNotch-0.14.48" && /bin/zsh scripts/register-designer-chrome-host.sh
   ```

4. 注册成功后刷新网页，右键图片选择「保存到设计岛灵感库」，切回设计岛按 **⌘L** 核对。也可以拖到刘海，或从扩展菜单勾选本页素材后再确认导入。

[查看详细教程、常见问题与切回商店版的方法](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)

## 验证范围

已完成编译、自动化测试和部分界面的离屏检查。Chrome 商店上架通知使用模拟状态验证。新版尚未完成安装后的实机验收。
