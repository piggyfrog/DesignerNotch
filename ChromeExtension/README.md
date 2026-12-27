# 设计岛 · 网页收藏

**[从 Chrome 网上应用店安装正式版](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)**　·　[安装 Mac 应用](../README.md#安装与更新)　·　[扩展隐私政策](PRIVACY.md)

「设计岛 · 网页收藏」已公开发布，当前版本为 **0.3.6**。使用 Google Chrome 120 或更新版本，在网页上选好图片或视频后，可以直接存入这台 Mac 的设计岛灵感库。

## 安装扩展

1. 把 [设计岛](../README.md#安装与更新) 放入 Mac 的「应用程序」文件夹，打开应用。在顶部菜单栏点设计岛图标，确认可以打开「灵感库窗口」。
2. 在 Chrome 打开[「设计岛 · 网页收藏」商店页面](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)，点「添加至 Chrome」，按提示确认。
3. 在 Chrome 工具栏点拼图图标，找到「设计岛 · 网页收藏」。可以将它固定到工具栏，方便点选或批量收藏。

<a id="退出测试或切回商店版"></a>

## 连接设计岛

首次使用时，打开 Mac 自带的「终端」，复制下面这行命令并回车。它会为当前 Mac 用户注册设计岛自带的接收端，让商店扩展能把所选素材交给设计岛。无需管理员权限或 Python。

```sh
/bin/zsh '/Applications/设计岛.app/Contents/Resources/register-designer-chrome-store-host.sh'
```

看到「设计岛的 Chrome Web Store 接收端已注册。」后，刷新已打开的网页。若以前安装过其他来源的同名扩展，请只启用商店正式版，重新运行上面的命令。已收藏的素材会保留。

## 验证第一张图片

在普通网页上右键一张图片，选「保存到设计岛灵感库」。扩展图标显示 `✓` 后，在 Mac 菜单栏点设计岛图标，选择「打开灵感库窗口」。确认新图片能打开预览。

## 收藏网页素材

| 操作 | 方法 |
| --- | --- |
| 拖入图片 | 从网页把图片拖到屏幕顶部正中的黑色入口，松手收藏。外接屏和无刘海 Mac 的入口在菜单栏内。 |
| 点选或截取 | 点工具栏的扩展图标，选「点选图片或视频」或「截取可见图片」。 |
| 批量收藏 | 选「批量收藏本页素材」，先看缩略图和已选数量，再点「添加选中素材」。 |
| Pinterest | 先向下浏览以加载更多图片，再选「导入本页 Pinterest 图片到灵感库」，勾选后确认。 |
| 网页视频 | 可收藏部分网站提供的完整视频、未加密 HLS 点播和单时段 MP4 DASH 点播。每项上限 100 MB。直播、DRM 保护或网站限制的内容可能无法保存。 |

<p align="center">
  <a href="../Assets/Screenshots/menu.png"><img src="../Assets/Screenshots/menu.png" width="256" alt="Chrome 网页收藏菜单"></a>
  <a href="../Assets/Screenshots/batch.png"><img src="../Assets/Screenshots/batch.png" width="344" alt="先勾选两张图片，再点击添加选中素材"></a>
</p>

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| 终端提示找不到文件 | 在访达确认应用位于 `/Applications/设计岛.app`，且已从安装磁盘拖入「应用程序」。再运行[连接命令](#连接设计岛)。 |
| 提示接收端未连接，或图标出现 `!` | 确认使用的是[商店正式版](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)。打开 Mac 应用，重新注册接收端，刷新网页后再试。 |
| 右键或拖拽没有反应 | 打开普通 HTTP 或 HTTPS 网页，检查扩展能否访问当前网站。Chrome 内部页面不适合验证。也可尝试菜单里的点选或截取。 |
| 批量列表里少了图片 | 先滚动到对应位置，等待素材加载后再打开列表。部分网站只保留屏幕附近的内容。 |
| 提示保存成功却找不到 | 在设计岛里选择「全部素材」，清空搜索和标签筛选，按「最近添加」排序。检查是否已在当前资料库中。 |

接收端对应的正式扩展 ID 为 `dgpabhjfibiflookbppmkecahclbdhbd`。网站访问与本机传输的用途见[扩展隐私政策](PRIVACY.md)。请仅收藏有权使用的素材。
