# 设计岛 · 网页收藏 0.1.0 上架资料

## 创建商店条目

在 [Chrome Web Store 开发者控制台](https://chrome.google.com/webstore/devconsole) 选择「新增商品」，上传工程根目录下的 `build/DesignerNotch-Chrome-0.1.0.zip`。商店已分配正式扩展 ID `dgpabhjfibiflookbppmkecahclbdhbd`，供设计岛 Mac 接收端使用。[上传及送审流程](https://developer.chrome.com/docs/webstore/publish)

## 商店简介

**名称**　设计岛 · 网页收藏

**语言**　简体中文

**详细描述**

把 Chrome 网页里的图片和完整视频文件收藏到 Mac 上的设计岛灵感库。请先安装带 Chrome 接收端的设计岛 Mac App。

- 在网页图片或视频上点右键，选择「保存到设计岛」。
- 点击工具栏的设计岛图标，为当前网页开启拖拽收藏。把可拖动的图片拖到网页底部的投放区。
- 收藏后的文件和可用的来源网址保存在本机灵感库，方便回看。

单个文件上限为 100 MB。支持浏览器可读取的完整 Blob 图片及视频文件。分段流媒体和受保护内容请使用网站提供的下载方式。

此版为持续维护的过程版。Mac 配套版本面向配备刘海屏的 Apple 芯片 MacBook，要求 macOS 14 或更新版本。

**图标**　[128 × 128 PNG](icons/128.png)

**截图**　商店要求至少一张 1280 × 800 或 640 × 400 的截图。待 Chrome 端实测完成后，用测试素材截取右键收藏或拖拽投放的真实画面。[商店图片规格](https://developer.chrome.com/docs/webstore/images)

## 隐私申报

**单一用途**　把用户主动选择的网页图片和完整视频文件保存到同一台 Mac 的设计岛灵感库。

| 权限 | 用途 |
| --- | --- |
| `activeTab` | 用户点击扩展图标或右键收藏时，临时访问当前标签页中的素材。 |
| `scripting` | 执行随包提供的网页脚本，用于在当前页读取用户选中的素材、显示拖拽投放区和保存结果。 |
| `contextMenus` | 在 Chrome 的图片和视频右键菜单中提供「保存到设计岛」。 |
| `nativeMessaging` | 把选中的媒体、文件名或标题和来源网址发送给同一台 Mac 上的设计岛接收端，并返回保存结果。 |

**远程代码**　选择「未使用」。扩展运行的 JavaScript 随 ZIP 提供。请求图片或视频时仅把响应作为待收藏文件读取。

**数据使用**　申报网站内容，包括用户主动收藏的图片和视频。说明同时保留本次收藏对应的来源网址，必要时使用素材网址向原网站请求文件。扩展按需使用当前页的资料，不读取 Chrome 历史记录、浏览器 Cookie 或账号身份，也没有遥测和广告追踪。浏览器读取同源素材时，网站可能按现有会话返回内容。

**隐私政策网址**　审核前将 [隐私政策](PRIVACY.md) 放到公开可访问的 HTTPS 页面，将该网页地址填入后台。[隐私字段说明](https://developer.chrome.com/docs/webstore/cws-dashboard-privacy)

## 审核测试说明

用可访问的配套 Mac 下载和安装说明替换下文方括号中的字段。测试者需要在 Apple 芯片 Mac 上能直接获得带接收端的版本和注册方法。当前仓库的 v0.14.10 发布说明对应接收端加入前的版本。

> Designer Notch Web Capture requires the companion Designer Notch app for Mac (Apple silicon, macOS 14 or later). No account is needed for the companion app.
>
> 1. Install Designer Notch from [companion macOS build and setup URL]. Follow the setup instructions to enable its Chrome Native Messaging receiver for extension ID `dgpabhjfibiflookbppmkecahclbdhbd`.
> 2. Open a publicly accessible webpage with an ordinary PNG or JPEG image. Right-click the image and choose “保存到设计岛” (Save to Designer Notch). The extension reports success after the item is written to the library.
> 3. Open the Designer Notch Inspiration Library (“灵感库”). Verify the asset is present and shows its source webpage when available.
> 4. Click the extension toolbar icon to enable drag collection on the current page. Drag a webpage image to the drop area at the bottom of the page. Verify that the saved item is available in the Inspiration Library.

[审核测试说明栏目](https://developer.chrome.com/docs/webstore/cws-dashboard-test-instructions)
