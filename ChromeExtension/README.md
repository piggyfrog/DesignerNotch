# 设计岛 · 网页收藏

这是设计岛的 Chrome 扩展，需要安装带 Chrome 接收端的设计岛 Mac App。

## 本机加载

1. 安装设计岛 0.14.16 或更新版本，将 App 放在「应用程序」。
2. 从工程根目录执行 `./scripts/register-designer-chrome-host.sh`。它为当前 macOS 用户注册本机接收端，开发版扩展 ID 从清单中的公钥计算。
3. 在 Chrome 打开 `chrome://extensions`，开启开发者模式，点击「加载已解压的扩展程序」，选择 `ChromeExtension`。
4. 右键网页图片或视频，选「保存到设计岛」。也可以点击工具栏的设计岛图标，在当前网页开启拖拽收藏，再把素材拖到网页底部的投放区。

收藏以灵感库确认写入为准。图片和完整视频文件的单文件上限为 100 MB。浏览器可读取的图片及完整视频 Blob 会传给本机接收端。分段流媒体和受保护内容请使用网站提供的下载方式。

## Chrome Web Store

从工程根目录执行 `./scripts/package-designer-chrome-extension.sh` 生成 ZIP。上架包移除本地开发用的公开标识公钥，Chrome Web Store 会分配线上扩展 ID 并签名。用 `./scripts/register-designer-chrome-host.sh '/Applications/设计岛.app' dgpabhjfibiflookbppmkecahclbdhbd` 把接收端注册给线上版本。若要在同一台 Mac 上同时测试开发版和线上版，在同一次注册命令中依次传入两个 ID。提交审核时，在测试说明里提供可安装的 Mac App 和接收端注册步骤。

上架需要一次性注册 Chrome Web Store 开发者账号、启用两步验证、填写商店信息和隐私声明并提交审核。在 Mac App Store 外分发设计岛及本机接收端时，可以用 Apple Developer ID 签名并公证。

## 权限与数据

- `activeTab` 和 `scripting` 在用户通过工具栏或右键主动使用时访问当前页。拖拽收藏只为当前网页开启。
- `contextMenus` 提供图片和视频的保存入口。
- `nativeMessaging` 把用户选中的媒体数据、文件名和来源网址交给本机设计岛。当前实现把数据保存在用户本机的灵感库中。接收端根据需要访问用户选中素材的 HTTP 或 HTTPS 地址以完成下载。
- 扩展不转发浏览器 Cookie，也不将网页收藏数据发送给设计岛的远程服务。
