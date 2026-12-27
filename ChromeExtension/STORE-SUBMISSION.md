# 设计岛 · 网页收藏

**[从 Chrome 网上应用店安装正式版](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)**　·　[下载 Mac 应用](../README.md#安装与更新)　·　[首次连接与常见问题](README.md#连接设计岛)

「设计岛 · 网页收藏」已公开发布。使用 Chrome 120 或更高版本，在 Mac 上安装设计岛并按[连接说明](README.md#连接设计岛)注册一次接收端，即可把网页图片和视频收藏到这台 Mac 的灵感库。

## 网页收藏

- **拖拽**　在普通网页上把图片拖到 Mac 屏幕顶部正中的黑色入口，松手收藏。
- **右键**　在图片或视频上点右键，选择「保存到设计岛灵感库」。
- **点选和截图**　在扩展菜单选择「点选图片或视频」或「截取可见图片」。
- **批量收藏**　打开素材列表，勾选需要的项目，点击「添加选中素材」。在 Pinterest 上可以先向下浏览，加载更多图片再选择。

[查看菜单](../Assets/Screenshots/menu.png)　·　[查看批量选择界面](../Assets/Screenshots/batch.png)　·　[查看支持范围](README.md#收藏网页素材)

## 商店信息与权限

- **扩展 ID**　`dgpabhjfibiflookbppmkecahclbdhbd`
- **版本与权限清单**　[manifest.json](manifest.json)
- **单一用途**　将用户选择的网页素材保存到同一台 Mac 的设计岛灵感库。

| 权限或网页范围 | 用途 |
| --- | --- |
| `http://*/*`、`https://*/*` | 在普通网页中监听素材拖拽，让用户可以直接拖到屏幕顶部。确认放入设计岛后，才读取并保存对应媒体文件。 |
| `activeTab` | 用户发起收藏或截取操作时，访问当前标签页的内容或可见画面。 |
| `scripting` | 在当前页面运行扩展自带的脚本，识别、选取或截取素材。 |
| `contextMenus` | 在图片和视频的右键菜单中显示「保存到设计岛灵感库」。 |
| `nativeMessaging` | 把选中的素材、名称和可用的来源网址交给本机接收端，并获取保存结果。 |
| `https://i.pinimg.com/*` | 导入选中的 Pinterest 图片，下载请求不携带 Cookie。 |

保存的素材和可用的来源网址由本机灵感库管理。有关数据处理、保存和移除方式，详见[扩展隐私政策](PRIVACY.md)。
