# 设计岛 1.15.7（137）· 公开过程版

**[下载 Mac 安装包（DMG，18.5 MB）](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.7/DesignerNotch-1.15.7-arm64.dmg)** · [SHA-256 校验文件](https://github.com/piggyfrog/DesignerNotch/releases/download/v1.15.7/DesignerNotch-1.15.7-arm64.dmg.sha256) · [完整安装与排查指南](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#安装与更新)

适用于配备刘海屏的 MacBook Air 和 MacBook Pro，要求 Apple 芯片（M 系列）和 macOS 14 或更高版本。项目持续更新维护中。

## 首次安装或升级

1. 下载上方的 **.dmg** 文件。只安装 Mac 应用无需下载 Source code、Chrome 扩展或模型。建议按[校验步骤](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#安装与更新)核对下载文件。
2. 如果正在升级，先从菜单栏选择「退出设计岛」。打开 DMG，把「设计岛」拖到「Applications（应用程序）」，升级时选择「替换」。
3. 复制完成后推出安装磁盘。在访达「应用程序」里双击「设计岛」。
4. **启动后默认不弹出窗口，Dock 里通常也没有图标。** 点击顶部菜单栏里形似刘海、下方有小圆点的图标，选择「打开灵感库窗口」。也可双击屏幕顶部正中的刘海打开工作台。

本版使用临时签名，尚未通过 Apple 公证。若提示无法验证开发者，请先核对来源和校验值，再阅读 [Apple 的说明](https://support.apple.com/zh-cn/102445)。如提示应用已损坏或会损坏电脑，请停止打开。[点击没反应时如何排查](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#打开后没反应怎么办)

## 本版新增

- **网页图片存储**　打开「资料库管理…」→「新增网页图片」，选择「本地保存」「智能收藏」或「优先在线」。默认本地保存，已有素材保持原样。智能收藏只在能节省至少 256 KB 且至少减少一半文件大小时转换。
- **在线原图**　完成标注并校验直链和原图内容后，符合条件的图片才会释放本地原图。原网站若下架或替换图片，可能无法取回原图。重要图片请提前选择「保存原图到本地」。普通备份保留网址、缩略图和搜索信息，需要原图时请联网「打包导出」。
- **右键复制图片**　覆盖图钉栏、桌面参考图、灵感库详情、图片预览、剪贴板库、最近删除、编辑窗口和音乐封面等位置。可分别复制原图和调色效果，去背景结果保留透明通道。从最近删除复制不会恢复素材。
- **在线图片复制**　复制时获取并校验原图。若等待期间复制了其他内容，设计岛会保留剪贴板里的新内容。

## 安装后可以做什么

| 场景 | 功能 |
| --- | --- |
| 收集与整理 | 图片和视频导入、区域截图、取色、剪贴板、瀑布流、描述搜索、自定义文件夹和图库走查 |
| 设计参考 | 刘海图钉、桌面悬浮参考图、等比缩放、复制与拖出副本 |
| 处理素材 | 裁切调色、去背景、图片和视频格式转换、视频逐帧预览、截帧与裁剪片段 |
| 管理资料库 | 智能收藏、最近删除、备份恢复、整库打包与 Eagle 文件包导入 |
| 日常工具 | 岛内终端、Apple Music 播放控制、同步歌词与 LRC 导入、应用内更新提醒 |

[查看全部功能与快捷键](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#主要功能)

## 可选组件

- **本地 AI**　导入图片后点「安装 Qwen」，按需下载约 1.75 GB 的模型，为图片和视频生成名称、标签和描述。[安装和使用方法](https://github.com/piggyfrog/DesignerNotch/blob/main/README.md#安装本地模型)
- **Chrome 网页收藏**　项目上架公告仍标记商店版为审核中。测试版 0.3.6 支持拖到刘海、右键保存、点选、区域截取、批量勾选和 Pinterest 导入。[下载扩展所在的源码 ZIP](https://github.com/piggyfrog/DesignerNotch/archive/refs/tags/v1.15.7.zip) · [加载扩展并连接 Mac 的完整教程](https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md)

## 验证范围

公开版编译通过。592 项自动化测试通过，1 项因缺少外部 Eagle 社区样本跳过。已只读挂载安装包，核对版本、图标、签名完整性和 Swift 兼容库。沿用上一版的推理助手和 Metal 资源，相关源码与依赖未变。推理助手自检和 Chrome 接收端连接测试通过。

日用版已确认能启动并读取原资料库，尚未逐个界面实机点击验收。分发包未通过本机 Gatekeeper 评估。

[源码提交 70fde62](https://github.com/piggyfrog/DesignerNotch/commit/70fde62dfa912432373734fbf70786bcdadbd769) · 安装包 SHA-256

    be39692137b4bdc49c0515667de5fd4a422afafffa0e8dd0f63a6ec3b8ad7727
