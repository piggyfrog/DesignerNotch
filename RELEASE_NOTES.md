# 设计岛 1.15.10（143）· Mac 公开过程版

**[下载 Mac 安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.10/DesignerNotch-1.15.10-arm64.dmg)** · [SHA-256 校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.10/DesignerNotch-1.15.10-arm64.dmg.sha256) · **[安装 Chrome 正式版](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)** · [安装与更新](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#安装与更新)

## WebP 标注和失败清单

- 修复部分 WebP 图片已经生成名称和描述，却一直缺少标签的问题。现在能识别 Qwen 用空格分开的中文短标签。图片有描述却没得到有效标签时，会再单独提取一次标签。
- 标注进度只统计信息完整的素材。单张失败时，灵感库左下角会显示文件名。点击提示可查看缩略图和缺失项，点选素材即可定位。
- 点 × 可以关闭提示。需要继续时，在灵感库齿轮菜单的「本地模型…」里重试。补全标注会保留已有的手动标签。

## 刘海预览和灵感库

- 单击图钉时，预览窗口按图片比例缩放，最大为 480 × 400 点。左上角取消固定，右上角关闭。单击图片或按 Esc 也能关闭。复制、导出副本和编辑标签等操作放在右键菜单中。
- 优化大型图库快速滚动时的缩略图加载和瀑布流布局，减少空白列。调整悬停说明和按钮的磨砂玻璃效果。
- 导入失败时，悬停可查看主要原因，点击可查看清单并复制详情。

## 安装与更新

需要 Apple 芯片和 macOS 14 或更新版本。适配配备刘海屏的各代 MacBook Air 和 MacBook Pro，外接屏和无刘海 Mac 也可从顶部菜单栏打开。Mac 应用仍为公开过程版，后续会继续更新维护。安装包使用临时签名，尚未通过 Apple 公证。

[校验下载文件](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#安装与更新)后，退出旧版，把「设计岛」拖到「应用程序」中替换，再从访达打开。已有图库和模型可继续使用。首次启用自动标注时，可在应用内按需安装 Qwen。

## Chrome 网页收藏

[「设计岛 · 网页收藏」0.3.6 已在 Chrome 网上应用店公开发布](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)。在 Mac 上安装并打开设计岛，点商店页面的「添加至 Chrome」。首次使用时打开 Mac「终端」，运行下面这行命令，连接设计岛自带的接收端。

```sh
/bin/zsh '/Applications/设计岛.app/Contents/Resources/register-designer-chrome-store-host.sh'
```

刷新普通网页，右键图片选「保存到设计岛灵感库」。也可以拖到屏幕顶部，或在扩展里勾选网页和 Pinterest 上的素材后批量添加。[查看连接说明和常见问题](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md#连接设计岛)
