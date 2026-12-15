# 设计岛 v1.15.7 · 过程版

本版为灵感库增加网页图片存储选项，并在更多图片上提供右键复制。项目将继续更新和维护。使用 0.14.47 或更新版本的用户可从菜单栏选择「检查更新…」前往下载。

## 网页图片可以按需保留原图

打开「资料库管理」中的「新增网页图片」，可选「本地保存」「智能收藏」或「优先在线」。**默认本地保存，已有素材不会自动转换。**

智能收藏只在能节省至少 256 KB 且至少减少一半文件大小时转换。优先在线会尽可能节省空间。两种模式都会先下载图片，完成标注、验证直链和原图内容，符合条件后才释放本地原图，保留缩略图、网址和搜索信息。

**链接失效或内容发生变化时，可能无法取回原图。** 重要图片请提前选择「保存原图到本地」。普通备份保留在线收藏信息，需要包含原图时请联网使用「打包导出」。

## 右键复制图片

- 在图钉栏、桌面参考图、灵感库详情、图片预览、剪贴板库和最近删除等位置，右键图片即可选择「复制图片」。从最近删除复制时不会恢复素材。
- 图片工作室支持分别复制原图和调整后的效果。去背景结果复制为透明 PNG。
- 在线收藏会获取并校验原图。若等待期间复制了其他内容，设计岛会保留剪贴板里的新内容。

## 下载与更新

- 本版为 **1.15.7（137）**，面向配备刘海屏的各代 MacBook Air 和 MacBook Pro，要求 Apple 芯片和 macOS 14 或更新版本。
- 下载 [DMG 安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.7/DesignerNotch-1.15.7-arm64.dmg) 和 [校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.7/DesignerNotch-1.15.7-arm64.dmg.sha256)，放在同一目录运行 `shasum -a 256 -c DesignerNotch-1.15.7-arm64.dmg.sha256`。确认结果为 `OK` 后退出旧版，将「设计岛」拖入「应用程序」替换。
- 应用采用临时签名，尚未通过 Apple 公证，系统可能限制首次打开。安装包内含推理助手，Qwen 模型可在应用中按需安装。参见[安装说明](https://github.com/piggyfrog/DesignerNotch/blob/v1.15.7/README.md)和 [Chrome 本地测试教程](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)。

## 在本地体验 Chrome 扩展 0.3.6

> **Chrome 商店版扩展「设计岛 · 网页收藏」正在审核中**（2026 年 12 月 15 日更新）。审核期间可按下方步骤在本地体验 0.3.6 测试版。

1. 将设计岛安装到「应用程序」并打开。[下载本版源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v1.15.7.zip)，解压后保留文件夹。
2. 在 Google Chrome 120 或更高版本中打开 `chrome://extensions/`，开启「开发者模式」，选择「加载已解压的扩展程序」，指定 **`DesignerNotch-1.15.7/ChromeExtension`**。
3. 在 Mac「终端」注册接收端。以下命令需要 Python 3，适用于解压到「下载」文件夹的情况。它会将接收端切换为**仅允许测试版连接**。商店版上线后，如需保留两种连接，请改用[双版本注册命令](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md#同时保留两个-id)。

   ```sh
   cd "$HOME/Downloads/DesignerNotch-1.15.7" && /bin/zsh scripts/register-designer-chrome-host.sh
   ```

4. 注册成功后刷新网页，右键图片选择「保存到设计岛灵感库」，切回设计岛按 **⌘L** 核对。也可以拖到刘海，或从扩展菜单勾选本页素材后再确认导入。

[查看详细教程、常见问题与切回商店版的方法](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)

## 验证范围

本地日用版已确认能启动并读取原资料库。尚未逐个界面实机点击验收，也未覆盖所有适配机型。
