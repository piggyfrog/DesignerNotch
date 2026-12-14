# 设计岛 · 网页收藏

把 Chrome 上选中的网页图片和支持的视频收藏到 Mac 上的设计岛灵感库。本仓库包含 0.3.6 扩展源码。使用 Chrome 120 或更新版本，搭配设计岛 0.14.40。Chrome Web Store 上提供的版本以商店页面为准。

## 使用

- **拖到刘海。** 浏览器普通 HTTP 和 HTTPS 网页默认启用拖拽。把图片从网页拖到屏幕顶部的设计岛刘海，松手即收藏。Chrome 安装或升级扩展时可能提示授予站点访问。
- **右键保存。** 右键网页图片或视频，选择「保存到设计岛灵感库」。
- **点选或截图。** 从扩展菜单选择「点选图片或视频」或「截取可见图片」。
- **批量收藏。** 「批量收藏本页素材」会列出当前网页的候选项。勾选素材，再点击「添加选中素材」。
- **Pinterest。** 在 Pinterest 页面选择「导入本页 Pinterest 图片到灵感库」，勾选已加载的 Pin 图片后确认。可先滚动页面加载更多 Pin，再打开收藏菜单。这项操作使用 `i.pinimg.com` 的图片访问权限。
- **视频。** 点选和批量收藏支持未加密的 HLS 点播以及单时段的 MP4 DASH 点播。单项素材上限为 100 MB。使用「本地导入 AES-128 视频」时，手动提供已有访问授权的本地 HLS 文件夹和对应的 16 字节密钥文件。对于 DRM 或样本级加密的内容，请使用内容方提供的导出渠道。

## 注册 Mac 接收端

将 Mac App 安装到「应用程序」，为当前 macOS 用户注册接收端。

```sh
/bin/zsh '/Applications/设计岛.app/Contents/Resources/register-designer-chrome-store-host.sh'
```

该配置只允许 Chrome 扩展 ID `dgpabhjfibiflookbppmkecahclbdhbd` 连接。加载开发版时，按 [开发接收端脚本](../scripts/register-designer-chrome-host.sh) 指示，使用当前扩展 ID 注册。

## 打包与隐私

从仓库根目录运行 `./scripts/package-designer-chrome-extension.sh` 可生成扩展 ZIP。商店提审和 Mac 应用发版各自管理。了解站点访问和本机传输的用途，见[扩展隐私政策](PRIVACY.md)。
