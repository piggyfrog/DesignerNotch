# 设计岛 v0.14.40 · 过程版

设计岛会继续更新和维护。本版为 build 124，面向配备刘海屏的各代 Apple 芯片 MacBook Air 和 MacBook Pro，要求 macOS 14 或更新版本。

## 自 v0.14.16 以来

- 灵感库增加视频导入、预览和裁剪。可以拷贝或保存当前帧，暂停时用左右方向键逐帧定位。进度条悬停显示缩略图，拖动时持续更新主画面，松手后暂停在目标帧。
- 图片可从灵感库右键复制。图片工作室增加裁切、调色、色相与饱和度等基础调整。图片还可移除背景，图片和视频可转换格式，转换时可替换原素材或另存副本。
- 安装本地模型后，图片和视频可以根据内容生成名称、标签和描述，也可以在详情中重新生成。
- 优化灵感库按钮与布局、顶部灵感条及刘海收起动画。外接显示器上可通过常驻黑色入口展开设计岛。
- Chrome 扩展源码更新至 0.3.6。支持将网页素材拖到刘海、右键保存和点选收藏。普通网页和 Pinterest 的批量收藏先展示候选素材，确认所选项后再入库。Chrome Web Store 的发布通过商店单独管理。

## 安装和校验

下载 `DesignerNotch-0.14.40-arm64.dmg` 和 `DesignerNotch-0.14.40-arm64.dmg.sha256`。校验后，退出旧版并把 DMG 中的「设计岛」拖入「应用程序」。应用与接收端使用临时签名，尚未进行 Apple Developer ID 签名和公证，Gatekeeper 可能限制首次启动。见[安装说明](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.40/README.md)。

DMG 自带推理助手。模型权重约 1.75 GB，在素材详情中按需下载。基础收藏和浏览可以直接使用。

## 启用 Chrome 网页收藏

1. 将「设计岛」安装到「应用程序」。
2. 在终端运行下面的命令，为当前 macOS 用户注册 Chrome 接收端。

   ```sh
   /bin/zsh '/Applications/设计岛.app/Contents/Resources/register-designer-chrome-store-host.sh'
   ```

3. 使用 ID 为 `dgpabhjfibiflookbppmkecahclbdhbd` 的「设计岛 · 网页收藏」扩展。确认 Chrome 已允许所需的站点访问，再把网页图片拖到刘海，或右键选择「保存到设计岛灵感库」。

更多操作和权限说明见 [Chrome 扩展说明](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.40/ChromeExtension/README.md)和[隐私政策](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.40/ChromeExtension/PRIVACY.md)。
