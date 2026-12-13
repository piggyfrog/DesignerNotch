# Designer Notch / 设计岛

<p><img src="Assets/DesignerNotchIcon.png" width="104" alt="设计岛图标"></p>

设计岛是基于 [Boring Notch](https://github.com/TheBoredTeam/boring.notch) 的原生 macOS 刘海工作台，面向日常设计素材收集、截图、取色和桌面参考图。

**v0.14.16 是过程版，项目后续会继续更新和维护。** 当前版本适合试用和反馈。

## 适配范围

- 面向配备刘海屏的各代 MacBook Air 和 MacBook Pro。
- 本版安装包为 Apple 芯片 `arm64`，要求 macOS 14 或更新版本。
- 本机真实验收在一台配备刘海屏的 Apple 芯片 MacBook Pro、macOS 27.2.1 上进行。各机型和 macOS 小版本的覆盖仍在累积。

## 安装与打开

1. 从 [GitHub Releases](https://github.com/piggyfrog/DesignerNotch/releases) 下载 `DesignerNotch-0.14.16-arm64.dmg`，打开后将「设计岛」拖入「应用程序」。
2. 从「应用程序」启动。在菜单栏可打开灵感库窗口、启动区域截屏、取色或打开岛内终端。设计岛激活时，按 **⌘L** 打开灵感库窗口。
3. 安装包采用临时签名，尚未进行 Apple 公证。macOS 可能提示验证失败。请先核对发布来源和 SHA-256，再参考 [Apple 的应用打开说明](https://support.apple.com/zh-cn/102445)。也可以从源码构建。

## 主要功能

- **灵感库**支持图片拖入、本地文件与网页图片导入。独立窗口提供瀑布流、搜索、详情和自定义文件夹。按文件夹描述走查候选后可以勾选并移入。
- **本地识图**使用可选的 Qwen3.5 2B 4-bit 生成名称、标签和中英描述。用名称、标签或描述搜索图片。模型可在图片详情的描述界面下载。
- **图钉与悬浮参考**可将图片固定在刘海图钉栏，拖出后作为桌面参考图等比缩放。拖到图钉栏的浮动移除区会解除固定。
- **截屏、取色和剪贴板**支持区域截图入库、点击复制 HEX，以及显式粘贴后保存独立剪贴板副本。终端在岛内展开。
- **Apple Music** 保留播放卡、播放控制和歌词界面。网易云本地队列用于队列信息，实时播放状态、同步歌词与定向控制尚待验证。

## 数据和权限

- 公共安装包的默认数据目录是 `~/Library/Application Support/DesignerIsland`。图像、标签、描述、文件夹和剪贴板副本保存在本机。
- 发布包不包含模型权重。初次下载模型和从网页导入图片会联网，已安装模型的图片推理在本机运行。
- 系统会对截屏、Apple Music 自动化等操作单独确认。浏览器站点的拖图行为可能有差异，录屏与同步歌词的实机覆盖仍在补充。

## 开发与反馈

见 [构建与安装包说明](BUILDING.md) 和 [v0.14.16 过程版说明](RELEASE_NOTES.md)。反馈请带上版本、macOS 版本、机型和可复现步骤，通过 [Issues](https://github.com/piggyfrog/DesignerNotch/issues) 提交。分享截图或日志前请移除私密信息。

## 许可与上游

设计岛基于 [TheBoredTeam/boring.notch](https://github.com/TheBoredTeam/boring.notch)，以 [GPL-3.0](LICENSE) 提供源代码。原版说明见 [UPSTREAM_README.md](UPSTREAM_README.md)，组件许可见 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) 和 [推理助手组件清单](PromptInferenceWorker/THIRD_PARTY_NOTICES.txt)。

## Chrome 网页收藏

Chrome 扩展需要当前版本的设计岛 Mac App。安装及接收端注册步骤见[本版发布说明](RELEASE_NOTES.md)，数据处理方式见[扩展隐私政策](ChromeExtension/PRIVACY.md)。
