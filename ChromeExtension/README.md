# 设计岛 · 网页收藏

## 本地体验 Chrome 测试版

> **Chrome 商店版扩展「设计岛 · 网页收藏」正在审核中**（2026 年 12 月 15 日更新）。审核期间可按下方步骤在本地体验 0.3.6 测试版。

使用 **Google Chrome 120 或更高版本** 和 [设计岛 1.15.7](https://github.com/piggyfrog/DesignerNotch/releases/tag/v1.15.7)。这里加载的是随项目源码提供的 **0.3.6** 扩展，无需编译或注册 Chrome 开发者账号。注册 Mac 接收端时需要 Python 3。

### 1. 准备应用和扩展

1. 按[安装说明](../README.md#安装与更新)把「设计岛」拖入「应用程序」，从那里双击启动。点击屏幕顶部菜单栏的设计岛图标，选「打开灵感库窗口」。如果没有入口，请先[排查 Mac 应用启动问题](../README.md#打开后没反应怎么办)。只保留一个运行中的设计岛。
2. [下载 v1.15.7 源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v1.15.7.zip)，解压得到 `DesignerNotch-1.15.7`。其中 `ChromeExtension` 是扩展，`scripts` 包含注册脚本。先把解压目录放到准备长期使用的位置，加载后请勿移动或删除。
3. 如果已启用其他版本的「设计岛 · 网页收藏」，先将其停用，避免网页出现两套收藏菜单。测试前可阅读[扩展隐私政策](PRIVACY.md)。

### 2. 在 Chrome 加载

1. 在地址栏输入 `chrome://extensions/`，回车。开启右上角「开发者模式」。
2. 点击「加载已解压的扩展程序」（Load unpacked），选择解压目录里的 **`ChromeExtension` 文件夹**。打开这个文件夹应该能直接看到 `manifest.json`。
3. 找到「设计岛 · 网页收藏」卡片，确认版本为 **0.3.6**，ID 为 `mobddancopblmadalkbmpgkodiokdllg`。可在 Chrome 工具栏的扩展程序菜单中固定它，方便查看保存结果。

扩展会在普通 HTTP 和 HTTPS 网页监听素材拖拽。请按需要允许它访问要测试的网站。Chrome 内部页面不能用于测试。加载步骤可对照 [Chrome 官方指南](https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world?hl=zh-cn)。

### 3. 连接设计岛

接收端负责把网页素材交给这台 Mac 上的设计岛。以下命令会更新当前 macOS 用户的设计岛 Chrome 接收端配置，无需 `sudo`。默认只允许源码测试版连接。商店版上线后，如需保留两种连接，请使用下方[「同时保留两个 ID」](#同时保留两个-id)的命令。

如果解压文件夹仍在「下载」中，打开「终端」，复制整行并回车。

```sh
cd "$HOME/Downloads/DesignerNotch-1.15.7" && /bin/zsh scripts/register-designer-chrome-host.sh
```

如果文件夹放在了其他位置，在终端输入 `cd` 并按一下空格，将包含 `ChromeExtension` 和 `scripts` 的上级文件夹拖入终端，回车。然后运行下面这条命令。

```sh
/bin/zsh scripts/register-designer-chrome-host.sh
```

看到「已注册设计岛 Chrome 接收端」和上一步的测试版 ID 后，刷新已打开的网页。

### 4. 验证素材入库

- 在普通网页上**右键一张图片**（如可公开下载的 JPG 或 PNG），选择「保存到设计岛灵感库」。扩展图标显示 `✓` 时，在 Mac 菜单栏点击设计岛图标，选择「打开灵感库窗口」，确认能看到并预览这张图片。
- 把另一张网页图片**拖到刘海**的黑色设计岛区域，松手后到灵感库核对。
- 在扩展菜单选择**「批量收藏本页素材」**，勾选两项，再点击「添加选中素材」。在 Pinterest 可先滚动页面，再选择「导入本页 Pinterest 图片到灵感库」。Pinterest 候选列表只包含当前已加载的图片。

下图是 0.3.6 扩展的菜单与勾选界面。演示网页使用 AI 生成的样图，选好后可以先核对顶部的「已选 2 / 3」。

<p align="center">
  <a href="../Assets/Screenshots/menu.png"><img src="../Assets/Screenshots/menu.png" width="256" alt="Chrome 网页收藏菜单中的批量收藏本页素材"></a>
  <a href="../Assets/Screenshots/batch.png"><img src="../Assets/Screenshots/batch.png" width="344" alt="三张图片中勾选了时尚人像和书籍装帧两张，等待确认添加"></a>
</p>

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| 无法加载清单 | 解压 ZIP，在 Chrome 里选含 `manifest.json` 的 `ChromeExtension` 目录。 |
| 终端提示找不到脚本 | 运行 `ls ChromeExtension/manifest.json scripts/register-designer-chrome-host.sh`，两个路径都应存在。若文件夹改过名，按第 3 步拖入实际文件夹。 |
| 找不到 `python3` | 安装 [Python 3 的 macOS 版本](https://www.python.org/downloads/macos/)，重新打开终端，运行 `python3 --version` 确认后再注册。 |
| 图标出现 `!` 或提示接收端未连接 | 将鼠标悬停在扩展图标上查看提示。确认 Mac 应用在 `/Applications/设计岛.app`，核对 Chrome 卡片和终端输出的 ID，两者一致后再试。应用位置有变时，请先放回「应用程序」再注册。 |
| 拖拽或菜单没有反应 | 刷新普通网页，检查扩展是否启用、是否可访问该网站。更新同一目录里的扩展文件后，先在 `chrome://extensions/` 点击扩展卡片上的重新加载按钮，再刷新网页。 |

## 注册 Mac 接收端

首次使用测试版请按上面的[第 3 步](#3-连接设计岛)操作。商店版上线后，可按需选择以下配置。

### 同时保留两个 ID

源码测试版和 Chrome 商店版使用不同的 [扩展 ID](https://developer.chrome.com/docs/extensions/reference/manifest/key?hl=zh-cn)。注册脚本会替换这款扩展的[本机接收配置](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging?hl=zh-cn)。如需让两个版本都能连接，在第 3 步的源码根目录运行以下命令，日常使用时只启用其中一个扩展。

```sh
/bin/zsh scripts/register-designer-chrome-host.sh '/Applications/设计岛.app' \
  mobddancopblmadalkbmpgkodiokdllg \
  dgpabhjfibiflookbppmkecahclbdhbd
```

### 退出测试或切回商店版

设计岛 0.14.47 起，可在菜单栏选择「检查更新…」确认商店版状态。商店版实际上架且项目更新公告后，提醒中会提供「前往商店」入口。仍在审核时可继续使用测试版。

在 `chrome://extensions/` 停用或移除测试版。已收藏的素材会保留在灵感库中。商店版上线后，安装并启用商店版，运行随 Mac 应用提供的命令，恢复仅允许商店 ID `dgpabhjfibiflookbppmkecahclbdhbd` 连接的配置。

```sh
/bin/zsh '/Applications/设计岛.app/Contents/Resources/register-designer-chrome-store-host.sh'
```

## 其他收藏方式

- 在扩展菜单选择**「点选图片或视频」**或**「截取可见图片」**。
- 点选和批量收藏**视频**时，支持未加密的 HLS 点播以及单时段的 MP4 DASH 点播。单项素材上限为 100 MB。使用「本地导入 AES-128 视频」时，手动提供已有访问授权的本地 HLS 文件夹和对应的 16 字节密钥文件。对于 DRM 或样本级加密的内容，请使用内容方提供的导出渠道。

## 打包与隐私

从仓库根目录运行 `./scripts/package-designer-chrome-extension.sh` 会生成用于商店提审的 ZIP，其中已移除用于固定测试版 ID 的 `key`。本地体验请使用上方源码 ZIP 中的 `ChromeExtension` 目录。商店提审和 Mac 应用发版各自管理。了解站点访问和本机传输的用途，见[扩展隐私政策](PRIVACY.md)。
