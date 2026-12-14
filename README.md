# Designer Notch / 设计岛

<p><img src="Assets/DesignerNotchIcon.png" width="104" alt="设计岛图标"></p>

设计岛是基于 [Boring Notch](https://github.com/TheBoredTeam/boring.notch) 的原生 macOS 刘海工作台，用于收集设计素材、截图、取色和摆放桌面参考图。

**v0.14.43 是公开过程版，项目会继续更新和维护。**

## 适配范围

- 面向配备刘海屏的各代 MacBook Air 和 MacBook Pro。使用外接显示器时，黑色常驻入口也可以定位设计岛。
- 安装包适用于 Apple 芯片（arm64），要求 macOS 14 或更新版本。实机验收在配备刘海屏的 Apple 芯片 MacBook Pro 上进行。

## 安装与更新

1. 下载 `DesignerNotch-0.14.43-arm64.dmg` 和同名的 `.sha256` 校验文件。把两个文件放在同一目录，在该目录运行 `shasum -a 256 -c DesignerNotch-0.14.43-arm64.dmg.sha256`。见 [v0.14.43 发布页](https://github.com/piggyfrog/DesignerNotch/releases/tag/v0.14.43)。
2. 更新时先退出旧版。打开 DMG，将「设计岛」拖入「应用程序」。有旧版时选择替换。
3. 打开设计岛，从菜单栏进入灵感库、区域截屏、取色或岛内终端。设计岛激活时可按 **⌘L** 打开灵感库。
4. 安装包采用临时签名，尚未进行 Apple 公证。macOS 可能阻止直接打开。核对发行来源和校验和后，可参考 [Apple 的应用打开说明](https://support.apple.com/zh-cn/102445)。

## 主要功能

- **灵感库**支持图片、视频和本地素材导入，提供瀑布流、搜索、素材详情和自定义文件夹。可以按文件夹描述筛选候选图片，确认后移入。
- **媒体工作台**支持复制图片、裁切与调色、移除图片背景和转换媒体格式。视频预览支持拖动进度条、悬停缩略图、逐帧定位、拷贝或保存当前帧，以及裁剪片段。
- **本地模型**可为图片和视频生成名称、标签和中英描述，并支持按描述搜索。安装包自带推理助手。首次导入图片后，可直接在灵感库点击「安装 Qwen」。应用会下载、校验并安装约 **1.75 GB** 的模型，安装后会继续处理待生成信息的素材。
- **刘海工作台**提供图钉、悬浮参考图、区域截图、取色、剪贴板与岛内终端，并保留 Apple Music 播放卡和歌词。

## Chrome 网页收藏

Chrome 扩展可通过拖到刘海、右键或扩展菜单收藏网页图片及支持的视频。Pinterest 批量导入会先展示已加载的候选图片，选择后再存入灵感库。接收端随 Mac 安装包提供，启用步骤见[发布说明](RELEASE_NOTES.md)，数据处理见[扩展隐私政策](ChromeExtension/PRIVACY.md)。

## 数据与权限

公共版将灵感库、标签、文件夹和剪贴板副本保存在 `~/Library/Application Support/DesignerIsland`。通过网址导入网页素材和首次下载模型时会联网，安装后的素材分析在本机运行。区域截屏、Apple Music 自动化等操作使用 macOS 对应权限。

## 开发与反馈

参见[构建与打包](BUILDING.md)和[发布说明](RELEASE_NOTES.md)。如遇问题，可在反馈中附上设计岛版本、macOS 版本、机型和复现步骤。发布日志或截图前请移除私密信息。 [GitHub Issues](https://github.com/piggyfrog/DesignerNotch/issues)

## 许可

设计岛基于 Boring Notch，以 [GPL-3.0](LICENSE) 提供源码。见[上游说明](UPSTREAM_README.md)、[第三方许可](THIRD_PARTY_LICENSES)和[推理助手组件清单](PromptInferenceWorker/THIRD_PARTY_NOTICES.txt)。
