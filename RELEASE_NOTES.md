# 设计岛 1.15.9（139）· Mac 公开过程版

**[下载 Mac 安装包](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.9/DesignerNotch-1.15.9-arm64.dmg)** · [SHA-256 校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.9/DesignerNotch-1.15.9-arm64.dmg.sha256) · **[安装 Chrome 正式版](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)** · [安装与更新](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#安装与更新)

## 设计岛回到菜单栏

使用扩展屏或无刘海 Mac 时，黑色入口现在位于这块屏幕的系统菜单栏正中。取色、截图和音乐按钮随菜单栏高度调整，图钉栏与歌词紧贴下沿。菜单栏自动隐藏时，入口仍贴住屏幕顶部。内建实体刘海保留原来的位置和尺寸。

## Chrome 网页收藏正式发布

[「设计岛 · 网页收藏」0.3.6 已在 Chrome 网上应用店公开发布](https://chromewebstore.google.com/detail/dgpabhjfibiflookbppmkecahclbdhbd?utm_source=item-share-cb)。在 Mac 上安装并打开设计岛，点商店页面的「添加至 Chrome」。首次使用时打开 Mac「终端」，运行下面这行命令，连接设计岛自带的接收端。

```sh
/bin/zsh '/Applications/设计岛.app/Contents/Resources/register-designer-chrome-store-host.sh'
```

刷新普通网页，右键图片选「保存到设计岛灵感库」。也可以拖到屏幕顶部，或在扩展里勾选网页和 Pinterest 上的素材后批量添加。[查看连接说明和常见问题](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md#连接设计岛)

## 从 1.15.7 升级还会看到

- **首次使用指南**　新用户第一次主动打开应用时，可用示例图片练习收藏、摆放参考图和搜索。升级后可从菜单栏选择「使用指南…」，或在灵感库按 ⌘/ 打开。练习不会写入个人图库。
- **灵感库**　可以在当前文件夹按标签筛选，输入「海报，不要人像」排除不需要的内容。悬停查看匹配原因，用方向键选图、空格预览。主动选图后更改排序会保留选中项。
- **素材信息**　可以手动修改图片和视频的名称、标签及描述。使用 Qwen 重新生成后可对比前后变化、撤销本次生成。自动标注可按资料库关闭。
- **导入与换机**　重复导入本地图片和视频时可查看库内已有素材。导入 Eagle 文件包前可筛选和勾选。打包导出默认包含在线原图，取消勾选后会保留网址、缩略图和标注，查看原图仍依赖原网站。
- **视频取帧**　可从新保存的帧回到原视频的对应位置，方便继续挑选相邻画面。

## 安装与验证

需要 Apple 芯片和 macOS 14 或更新版本。适配配备刘海屏的各代 MacBook Air 和 MacBook Pro，也提供无刘海屏幕的顶部入口。Mac 应用为持续维护的公开过程版，使用临时签名，尚未通过 Apple 公证。

下载并[校验 DMG](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#安装与更新)，退出旧版，将「设计岛」拖入「应用程序」，从访达打开。安装包内含推理助手，Qwen 模型按需安装。只使用 Mac 应用时可以跳过 Chrome 和模型安装。

公开工程 865 项自动化测试通过。已核对安装包版本、图标、签名完整性、推理助手自检和隔离环境中的 Chrome 接收端连接。多屏定位使用不同屏幕坐标和菜单栏高度验证，尚未在实体外接屏或无刘海 Mac 上验收。
