# 设计岛 v0.14.42 · 过程版

这一版修复了紧凑歌词栏的悬停范围。播放音乐时，图钉栏收起后，窗口随歌词栏缩到实际可见高度。鼠标经过歌词下方的空白区域时，后面的窗口可正常操作。

本版为 build 126，面向配备刘海屏的 Apple 芯片 MacBook Air 和 MacBook Pro，要求 macOS 14 或更新版本。设计岛会继续更新和维护。

## 安装和校验

下载 `DesignerNotch-0.14.42-arm64.dmg` 和同名的 `.sha256` 文件。校验后先退出旧版，再打开 DMG，把「设计岛」拖入「应用程序」替换。安装包采用临时签名，尚未经过 Apple 公证，首次打开时 Gatekeeper 可能提示确认。 [安装及校验步骤](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.42/README.md)

模型权重约 1.75 GB，可在素材详情中按需下载。Chrome 网页收藏的接收端仍随 Mac 安装包提供。 [Chrome 扩展说明](https://github.com/piggyfrog/DesignerNotch/blob/v0.14.42/ChromeExtension/README.md)
