# 设计岛 v0.14.47 · 过程版

这次更新加入应用内提醒，并启用新版设计岛图标。项目会继续更新和维护。**旧版用户需先手动安装本版，才能收到后续提醒。**

## 本版变化

- 设计岛默认每天检查一次 **GitHub 公开版本**，包含过程版。发现完整的新安装包后，在打开灵感库或工作台时提示。可前往发布页、延后 24 小时或跳过此版，应用不会自动替换安装。
- **Chrome 扩展**商店版已提交审核，当前可以使用本地测试版。商店版公开可安装且项目更新上架公告后，应用会提示一次，提供商店入口和测试版迁移说明。
- 在菜单栏点击设计岛图标，选择**「检查更新…」**查看两项状态，也可以取消勾选「自动检查更新」。检查只读取 GitHub 上的公开信息，不上传素材，无需系统通知权限。
- Mac 应用和提示窗口采用**新版深色图标**，菜单栏使用相同轮廓的单色图标。

## 下载与更新

- 本版为 **0.14.47（132）**，面向配备刘海屏的各代 MacBook Air 和 MacBook Pro，要求 Apple 芯片和 macOS 14 或更新版本。
- 下载 [DMG 安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v0.14.47/DesignerNotch-0.14.47-arm64.dmg) 和 [校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v0.14.47/DesignerNotch-0.14.47-arm64.dmg.sha256)，放在同一目录运行 `shasum -a 256 -c DesignerNotch-0.14.47-arm64.dmg.sha256`。确认结果为 `OK` 后退出旧版，将「设计岛」拖入「应用程序」替换。
- 应用采用临时签名，尚未通过 Apple 公证，系统可能限制首次打开。安装包内含推理助手，Qwen 模型可在应用中按需安装。参见[安装说明](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.47/README.md)和 [Chrome 本地测试教程](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)。

## 在本地体验 Chrome 扩展 0.3.6

> **Chrome 商店版扩展「设计岛 · 网页收藏」正在审核中**（2026 年 12 月 15 日更新）。审核期间可按下方步骤在本地体验 0.3.6 测试版。

1. 将设计岛安装到「应用程序」并打开。[下载本版源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v0.14.47.zip)，解压后保留文件夹。
2. 在 Google Chrome 120 或更高版本中打开 `chrome://extensions/`，开启「开发者模式」，选择「加载已解压的扩展程序」，指定 **`DesignerNotch-0.14.47/ChromeExtension`**。
3. 在 Mac「终端」注册接收端。以下命令需要 Python 3，适用于解压到「下载」文件夹的情况。它会将接收端切换为**仅允许测试版连接**。商店版上线后，如需保留两种连接，请改用[双版本注册命令](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md#同时保留两个-id)。

   ```sh
   cd "$HOME/Downloads/DesignerNotch-0.14.47" && /bin/zsh scripts/register-designer-chrome-host.sh
   ```

4. 注册成功后刷新网页，右键图片选择「保存到设计岛灵感库」，切回设计岛按 **⌘L** 核对。也可以拖到刘海，或从扩展菜单勾选本页素材后再确认导入。

[查看详细教程、常见问题与切回商店版的方法](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)

## 验证范围

已完成编译和离屏界面检查。自动化测试通过 544 项，失败 0 项，另有 1 项因缺少外部 Eagle 社区样本而跳过。商店上架提醒使用模拟状态验证。新版尚未完成安装后的实机验收。
