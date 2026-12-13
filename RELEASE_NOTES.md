# 设计岛 v0.14.16 · Chrome 网页收藏过程版

面向配备刘海屏的各代 Apple 芯片 MacBook Air 和 MacBook Pro，要求 macOS 14 或更新版本。本版会持续更新维护。

## 安装和启用

1. 下载 `DesignerNotch-0.14.16-arm64.dmg`，打开后把「设计岛」拖入「应用程序」，再打开设计岛。
2. 在终端执行下面的命令，为当前 macOS 用户注册 Chrome 网页收藏接收端。

   ```sh
   /bin/zsh '/Applications/设计岛.app/Contents/Resources/register-designer-chrome-store-host.sh'
   ```

3. 在 Chrome 安装「设计岛 · 网页收藏」。审核人员可使用当前送审的扩展包。右键普通网页图片或视频，选择「保存到设计岛」，在灵感库查看已保存的素材。也可点击扩展图标，在当前页开启拖拽收藏。

Chrome 接收端仅允许正式扩展 ID `dgpabhjfibiflookbppmkecahclbdhbd`。网页收藏及原图、原视频保存到本机，图片描述和标签模型依旧按需下载。使用网页收藏无需先下载模型。

## 签名与校验

DMG 内的应用和接收端采用临时签名，尚未进行 Apple Developer ID 签名和公证。Gatekeeper 可能限制从网页下载的版本运行。SHA-256 校验文件随 DMG 提供，发行标签包含对应源码。

[Chrome 扩展隐私政策](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/PRIVACY.md)
