# Designer Notch / 设计岛

<p><img src="Assets/DesignerNotchIcon.png" width="104" alt="设计岛图标"></p>

设计岛是基于 [Boring Notch](https://github.com/TheBoredTeam/boring.notch) 的原生 macOS 刘海工作台，用于收集设计素材、截图、取色和摆放桌面参考图。

**[v1.15.5 公开过程版](https://github.com/piggyfrog/DesignerNotch/releases/tag/v1.15.5)** · 项目将继续更新和维护。

本版将收起箭头固定在刘海工具栏最右侧，调整了灵感库和编辑界面的布局。悬浮参考图平时只显示图片，移入后再显示标签和关闭按钮。详见[本版变化](RELEASE_NOTES.md)。

## 适配范围

- 面向配备刘海屏的各代 MacBook Air 和 MacBook Pro。使用外接显示器时，黑色常驻入口也可以定位设计岛。
- 安装包适用于 Apple 芯片（arm64），要求 macOS 14 或更新版本。本版已完成编译和自动化测试，尚未完成各机型的实机验收。

## 安装与更新

1. 下载 [安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.5/DesignerNotch-1.15.5-arm64.dmg) 和 [SHA-256 校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.5/DesignerNotch-1.15.5-arm64.dmg.sha256)。将两个文件放在同一目录，在该目录运行 `shasum -a 256 -c DesignerNotch-1.15.5-arm64.dmg.sha256`，确认结果为 `OK`。
2. 更新时先退出旧版。打开 DMG，将「设计岛」拖入「应用程序」。有旧版时选择替换。
3. 打开设计岛，从菜单栏进入灵感库、区域截屏、取色或岛内终端。设计岛激活时可按 **⌘L** 打开灵感库。
4. 安装包采用临时签名，尚未进行 Apple 公证。macOS 可能阻止直接打开。核对发行来源和校验和后，可参考 [Apple 的应用打开说明](https://support.apple.com/zh-cn/102445)。

### 应用内更新提醒

从 **0.14.47** 起，设计岛默认每天检查一次 GitHub 上的公开版本和 Chrome 扩展上架状态，包括标为过程版的发行。0.14.47 用户可从菜单栏选择「检查更新…」。较早版本需要手动下载安装。

- 有新版本时，打开灵感库或工作台可看到「查看更新」「稍后提醒」和「跳过此版」。稍后提醒会延后 24 小时。查看更新会在浏览器打开对应的 GitHub 发布页，下载安装由你决定。
- Chrome 商店版公开可安装后，项目会更新[上架公告](Updates/chrome.json)。设计岛读到公告后会提示一次，并提供商店入口和[从测试版迁移的说明](ChromeExtension/README.md#退出测试或切回商店版)。
- 点击菜单栏的设计岛图标，选择「检查更新…」可随时查看两项状态。取消勾选「自动检查更新」后仍可手动检查。

## 主要功能

- **灵感库**支持图片、视频和本地素材导入，提供瀑布流、搜索、素材详情和自定义文件夹。可以按文件夹描述筛选候选图片，确认后移入。
- **媒体工作台**支持复制图片、裁切与调色、移除图片背景和转换媒体格式。视频预览支持拖动进度条、悬停缩略图、逐帧定位、拷贝或保存当前帧，以及裁剪片段。
- **本地模型**可为图片和视频生成名称、标签和中英描述，并支持按描述搜索。安装包自带推理助手。首次导入图片后，可直接在灵感库点击「安装 Qwen」。应用会下载、校验并安装约 **1.75 GB** 的模型，安装后会继续处理待生成信息的素材。
- **刘海工作台**提供图钉、悬浮参考图、区域截图、取色、剪贴板与岛内终端，并保留 Apple Music 播放卡和歌词。

## 备份、恢复和导入 Eagle

在设计岛菜单栏或灵感库工具栏打开「资料库管理」。

- **备份或迁移**可选择「创建备份」生成 `.designerlibrary` 文件夹，或用「打包导出」生成单个 `.designerpack` 文件。恢复时会先校验，再创建独立资料库，确认后才切换。
- **导入 Eagle** 可选择 `.eaglepack` 文件，预览并勾选图片和视频后导入。相同图片会复用已有素材。中途停止会保留已完成的项目，未完成的项目可以重试。
- **分享前请检查内容。** 备份和文件包面向整个资料库，可能包含已保存的剪贴板副本、最近删除的文件和素材来源网址。单独分享一张图片或视频时，请用素材右键菜单中的「导出副本」。模型权重需要单独下载。

## Chrome 网页收藏

> **Chrome 商店版扩展「设计岛 · 网页收藏」正在审核中**（2026 年 12 月 15 日更新）。审核期间可[在本地体验 0.3.6 测试版](ChromeExtension/README.md)。

### 本地体验测试版

本版配套的 **Chrome 扩展 0.3.6** 支持 Google Chrome 120 及以上版本。无需编译，注册时需要 Python 3。

1. 按上方步骤安装并打开设计岛。[下载 v1.15.5 源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v1.15.5.zip)，解压后保留整个文件夹。
2. 打开 `chrome://extensions/`，开启「开发者模式」，点击「加载已解压的扩展程序」，选择 **`DesignerNotch-1.15.5/ChromeExtension`**。确认「设计岛 · 网页收藏」显示 0.3.6。
3. 如果解压文件夹在「下载」中，打开 Mac「终端」，运行下面的命令。它会将接收端切换为**仅允许测试版连接**。商店版上线后，如需保留两种连接，请改用[双版本注册命令](ChromeExtension/README.md#同时保留两个-id)。

   ```sh
   cd "$HOME/Downloads/DesignerNotch-1.15.5" && /bin/zsh scripts/register-designer-chrome-host.sh
   ```

4. 看到「已注册设计岛 Chrome 接收端」后，刷新普通网页。右键一张图片，选择「保存到设计岛灵感库」。切回设计岛按 **⌘L**，确认图片可以预览。

也可以把图片拖到刘海，或在扩展菜单中批量收藏。Pinterest 会先列出当前已加载的图片，勾选后点击「添加选中素材」。[自定义路径、常见问题与切回商店版](ChromeExtension/README.md) · [扩展隐私政策](ChromeExtension/PRIVACY.md)

## 数据与权限

公共版默认将灵感库、标签、文件夹和剪贴板副本保存在 `~/Library/Application Support/DesignerIsland`。通过网址导入网页素材、首次下载模型和检查更新时会联网。安装后的素材分析在本机运行。更新检查只读取 GitHub 的公开版本列表和扩展公告，无需登录或授予系统通知权限，不上传素材、剪贴板内容或浏览记录。区域截屏、Apple Music 自动化等操作使用 macOS 对应权限。

## 开发与反馈

参见[构建与打包](BUILDING.md)和[发布说明](RELEASE_NOTES.md)。如遇问题，可在反馈中附上设计岛版本、macOS 版本、机型和复现步骤。发布日志或截图前请移除私密信息。 [GitHub Issues](https://github.com/piggyfrog/DesignerNotch/issues)

## 许可

设计岛基于 Boring Notch，以 [GPL-3.0](LICENSE) 提供源码。见[上游说明](UPSTREAM_README.md)、[第三方许可](THIRD_PARTY_LICENSES)和[推理助手组件清单](PromptInferenceWorker/THIRD_PARTY_NOTICES.txt)。
