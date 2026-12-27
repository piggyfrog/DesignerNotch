import SwiftUI

/// Text-only help belongs to the application. No library access, downloads or
/// model session are needed to search these instructions.
struct GuideTopic: Identifiable, Equatable {
  enum ID: String {
    case keys = "常用快捷键", entry = "刘海入口", collect = "导入素材", pin = "图钉与参考图"
    case find = "搜索图片", model = "Qwen 标注", folder = "文件夹", edit = "图片编辑"
    case convert = "格式转换", video = "视频取帧", chrome = "网页收藏", capture = "截图与取色"
    case paste = "剪贴板", workbench = "音乐与终端", online = "节省空间", backup = "备份与换机"
    case eagle = "导入 Eagle", recover = "找回素材", failures = "导入失败"
    case library = "资料库管理"
    case modelFiles = "检查模型"
    case offlineModel = "离线安装"
    case manualMode = "手动标注"
    case rename = "重命名"
    case tags = "标签筛选"
    case descriptions = "修改描述"
    case chromeSetup = "连接扩展", chromeIssues = "网页排查"
  }

  let id: ID
  let symbol: String
  let heading: String
  let instructions: [String]
  let keys: [String]
  private let index: String
  private let aliases: String
  private let phrases: Set<String>

  var related: [ID] {
    switch id {
    case .entry: [.collect, .workbench]
    case .collect: [.pin, .chrome, .failures]
    case .pin: [.collect, .entry]
    case .find: [.tags, .folder, .recover]
    case .model: [.manualMode, .offlineModel, .modelFiles]
    case .modelFiles: [.model, .offlineModel]
    case .manualMode: [.model, .online, .rename]
    case .rename: [.tags, .manualMode, .convert]
    case .tags: [.find, .descriptions, .model]
    case .descriptions: [.rename, .tags, .model]
    case .edit: [.convert, .rename]
    case .convert: [.edit, .rename]
    case .offlineModel: [.modelFiles, .backup]
    case .online: [.manualMode, .backup]
    case .library: [.backup, .offlineModel, .recover]
    case .backup: [.library, .offlineModel]
    case .failures: [.library, .recover]
    case .recover: [.find, .library]
    case .chrome: [.chromeSetup, .chromeIssues]
    case .chromeSetup: [.chrome, .chromeIssues]
    case .chromeIssues: [.chrome, .chromeSetup]
    default: []
    }
  }

  var exercise: GuideStep? {
    switch id {
    case .entry, .capture: .entry
    case .collect: .collect
    case .pin: .reference
    case .find, .tags: .search
    default: nil
    }
  }

  var exerciseLabel: String? {
    id == .capture ? "试用工具" : exercise?.exerciseTitle
  }

  var offersChromeGuide: Bool { id == .chromeSetup || id == .chromeIssues }

  private init(_ id: ID, _ symbol: String, _ heading: String, _ terms: String,
    _ instructions: [String], keys: [String] = []) {
    self.id = id
    self.symbol = symbol
    self.heading = heading
    self.instructions = instructions
    self.keys = keys
    aliases = terms.lowercased()
    phrases = Set(aliases.split(separator: " ").map(String.init))
    index = ([id.rawValue, heading, terms] + instructions + keys).joined(separator: " ").lowercased()
  }

  static let topics: [Self] = [
    .init(.keys, "command", "灵感库常用操作", "键盘 命令 command cmd 快捷键 热键 复制图片 右键复制 右键复制图片 拷贝图片 新手教程 重新打开教学 重看引导 重新打开指南 使用说明 升级后没弹出指南 教学指南 使用指南在哪里 新手引导 练习指南 找不到指南 跳过引导 重看教程 重新打开练习 重新练习",
      ["打开灵感库窗口", "从本机导入素材", "粘贴图片到灵感库", "搜索素材", "预览选中图片或视频",
       "复制选中图片（也可右键）", "重看使用指南（齿轮菜单）"],
      keys: ["⌘L", "⌘O", "⇧⌘V", "⌘F", "空格", "⌘C", "⌘/"]),
    .init(.entry, "menubar.rectangle", "找不到设计岛入口", "打开灵感库 打不开 安装 启动 没反应 双击没反应 点击没反应 点了没反应 应用程序 安装好 装完 安装好了 安装完成 安装好在哪里 第一次打开 打开后怎么办 找不到图标 没有图标 没有窗口 没有黑块 黑色入口 屏幕顶部 屏幕顶上 菜单栏 隐藏 收起 Dock 程序坞 外接显示器",
      ["把指针移到屏幕顶部正中。外接屏幕也有一块黑色入口。",
       "看不到入口时，点菜单栏右侧形似刘海、下方有小圆点的图标，选择「打开工作台」。",
       "要在独立窗口浏览素材，选「打开灵感库窗口」。也可以从访达再次打开设计岛。"]),
    .init(.collect, "plus.square", "收藏第一张图片或视频", "本地 文件 拖拽 保存图片 导入视频 粘贴 上传 批量 重复项 重复图片 重复视频 视频去重 图片去重 重复导入 之前导入 已在库中",
      ["点灵感库左上角的「导入素材…」，或把文件从访达拖进图库，一次最多拖 24 项。",
       "要同时固定图片，把它拖到屏幕顶部的黑色刘海里再松手。",
       "重复的本地图片和视频会复用库中素材。点底栏「查看」或「已在库中」，也可从导入菜单选「上次导入的重复项…」。"]),
    .init(.pin, "pin.fill", "把参考图放在桌面上", "缩放 黑框 取消固定 关闭 移除 参考窗 悬浮 预览图钉 图钉预览 点图钉 悬浮参考 置顶 图片置顶 桌面置顶 对照 参考图片",
      ["从灵感库拖一张图片到刘海。点图钉预览，再点「悬浮参考」，也可直接把图钉拖到桌面。",
       "拖图片可移动，拉黑框可等比缩放。点「取消固定」或把图钉拖到右侧垃圾桶，原图和已打开的参考图都会保留。",
       "从菜单栏选「恢复上次参考窗」找回参考图。按住 ⌥ 拖图钉可把副本交给其他应用。"]),
    .init(.find, "magnifyingglass", "按画面细节找回素材", "忘了文件名 忘记文件名 关键词 搜图 自然语言 过滤 筛选 查找 搜不到 更换搜索词 替换关键词 为什么会搜到 为什么搜到这张图 怎么搜到的 匹配原因 悬停看匹配 搜索命中 匹配描述 匹配来源链接 命中原名 搜索高亮",
      ["在「全部素材」里按 ⌘F，组合搜索原名、现名、标签和描述里的词。再按 ⌘F 可选中搜索词，直接输入新词。",
       "试试「橙色，不要阶梯」或「海报，不要阶梯和海浪」。仅按已有文字筛选。点「撤销排除」可保留关键词。",
       "悬停可看匹配的标签、原名或描述。回车进入结果，方向键选图，空格预览。在输入框里按 Esc 清空。"]),
    .init(.model, "tag.fill", "自动命名并生成标签和描述", "自动生成名称 重新生成名称 自动生成描述 重新生成描述 自动生成视频描述 重新生成图片描述 生成描述和标签 千问 AI 安装 下载 下载失败 下载模型 模型要下载 生成图片名字 自动取名 自动起名 安装模型 模型下载 模型安装 安装失败 重新下载 语言模型 本地模型 自动标签 描述词 取名 命名 反推 中断 重试 断网 断点续传 重连 下载中断 继续下载 视频 重新生成 停止生成 取消重新生成 撤销生成 撤销标注 恢复生成前 对比生成前后 标注变化 标签变化 查看新旧标签 对比名称 对比标签 对比描述 生成对比 生成前后对比 必须安装 不装模型 跳过安装 可选安装 以后再装 标注示例 标注前后 标注前 标注后 示例图 看标注示例 标注效果 看看效果 模型有什么用 Qwen 有什么用 为什么要下载 Qwen 安装前看看 名称标签和描述 图片标注效果 标签示例 自动标注示例",
      ["Qwen 可选。不装也能导入、浏览和编辑。在灵感库齿轮菜单选「本地模型…」，点「安装 Qwen」或「从本机安装…」。",
       "断网会重试，支持时从断点继续。失败点「重新下载安装」。暂停点「继续标注」，中断点「重试标注」。视频只分析抽帧。",
       "右栏可重新生成名称、标签和描述，中途可停止。点底栏「对比」查看变化。按 Esc 保留结果，点「撤销生成」还原。"]),
    .init(.folder, "folder.fill", "按项目要求整理图片", "新建 创建 归类 分类 文件夹 走查 移动 撤销",
      ["点左栏「文件夹」旁的加号，填写名称和描述。单个素材可直接拖入文件夹。",
       "选中文件夹，点「走查图库…」。核对候选和归属，默认勾选未分类的匹配图片。",
       "点「移入文件夹」。勾选已经归类的图片会改变它们的归属。"]),
    .init(.edit, "slider.horizontal.3", "裁切、调色和去除背景", "图片工作室 修图 调色 裁剪 色相 饱和度 曲线 抠图 去背",
      ["右键图片选「编辑图片…」。用「裁切」调整比例，在「调整」里修改曝光、白平衡和颜色。",
       "切到「并排」对照原图。按 ⌘Z 撤销，满意后点「另存副本」。",
       "需要抠图时，右键图片选「去除背景…」，检查边缘后复制或另存为透明 PNG。"]),
    .init(.convert, "arrow.triangle.2.circlepath", "更换图片或视频格式", "转格式 换格式 转换 图片 视频 PNG JPEG JPG HEIC TIFF MP4 MOV M4V",
      ["右键素材选「转换格式…」，选择可用的目标格式。",
       "默认会替换原素材。想保留原件，请先选「另存为副本」，再确认转换。",
       "多帧图片转换只保留第一帧。转成 JPEG 会把透明区域填成白色。"]),
    .init(.video, "film", "取出视频中的一帧", "播放视频 空格播放 暂停视频 时间轴 拖动 进度条 上一帧 下一帧 逐帧 抓帧 静帧 提取视频图片 视频里的画面 视频截图 回到原片 原视频 取帧来源 裁剪 剪辑",
      ["在进度条上移动看缩略图，点击或拖动定位。预览时按空格播放或暂停，暂停后按 ← 或 → 逐帧微调。",
       "点「拷贝当前帧」贴进设计稿，或点「保存当前帧」存入灵感库。选中保存的图片，点右栏「原视频」回到这一帧。",
       "保存按钮旁可另存 PNG。截取片段时点「裁剪…」，调好起止点再点「另存片段」。"]),
    .init(.chrome, "globe", "用 Chrome 保存网页图片和视频", "浏览器 保存网页图片 网页视频 批量收藏 插件 扩展 Pinterest 右键 批量选择 勾选素材 练习勾选 取消全选",
      ["连接设计岛扩展后，可以把图片拖到刘海，或在图片上右键选「保存到设计岛灵感库」。",
       "多张图片可选「批量收藏本页素材」。在 Pinterest 先滚动加载图片，再选「导入本页 Pinterest 图片到灵感库」。",
       "勾选想要的素材，核对数量，再点「添加选中素材」。部分页面和受保护媒体无法直接收藏。"]),
    .init(.capture, "scissors", "截取画面或复制色值", "截屏 权限 录屏 取色器 色块 HEX 剪刀 屏幕 吸管 彩色吸管 取颜色 最近颜色 截图练习 取色练习 练习截图 练习取色 模拟截图 模拟取色 截图存到哪里 复制 HEX 怎么复制色值 取色历史 截图权限 选择截图区域",
      ["把指针移到刘海，点剪刀并拖出选区。截图会进入灵感库。",
       "若无法截图，点菜单栏的设计岛图标，选「截屏权限…」查看状态。",
       "点吸管取色。悬停查看近期颜色，点击色块复制 HEX。"]),
    .init(.paste, "doc.on.clipboard", "选择要保留的剪贴板内容", "剪贴板库 粘贴 粘贴图片 粘贴后没有保存 没有记录 归档 6秒 倒计时 撤回",
      ["在岛内打开「剪贴板」，点「粘贴并保存」。只有主动保存的内容才会进入独立剪贴板库。",
       "图钉栏有空位时，图片先固定。约 6 秒内取消固定也会取消本次入库，但会保留剪贴板副本。",
       "只想把图片直接放进灵感库，在灵感库里按 ⇧⌘V。"]),
    .init(.workbench, "music.note", "展开岛内工作台", "听音乐 播放卡 Apple Music 歌词 LRC 终端 命令行",
      ["双击刘海展开工作台，再次双击可以收起。",
       "用 Apple Music 播放歌曲时，可在播放卡暂停或继续。从菜单栏为当前歌曲导入带时间轴的 LRC 歌词。",
       "从菜单栏选「打开内嵌终端」。收起设计岛后终端会话仍会继续。"]),
    .init(.online, "externaldrive", "减少网页图片占用的空间", "硬盘 磁盘 空间不足 容量 存储 预览缓存 在线收藏 原图 下载原图 网址 离线 本地保存 取回原图 iCloud",
      ["打开「资料库管理…」，在「新增网页图片」选择「智能收藏」或「优先在线」。只影响之后的收藏。",
       "符合条件的图片完成标注和原图校验后，会保留缩略图和搜索信息，高清预览时再联网。",
       "在左栏「在线收藏」里选图，点「保存原图到本地」。原站换图或撤图后可能无法取回。"]),
    .init(.backup, "archivebox", "备份资料库或换电脑", "恢复 迁移 搬家 导出 打包 批量导出 换机带走素材 导出素材 挪到硬盘 移到硬盘 更改存储位置 换硬盘 文件包 导出失败 打包失败 无法导出 查看文件包 包含在线原图 不含原图 保留链接 断网导出 离线打包 designerpack designerlibrary 分享",
      ["在「资料库管理…」选「创建备份…」保留现状。换机选「打包导出…」，默认取回在线原图。",
       "取回失败可点「查看素材」。再次导出时，取消勾选「包含在线原图」可保留缩略图、网址和标注，查看原图仍依赖原网站。",
       "点「查看文件包」，导入后先核对数量再切换。整库可能含隐藏链接、剪贴板和最近删除的内容。已删除的在线图片如需原图，请先恢复。"]),
    .init(.eagle, "square.and.arrow.down", "从 Eagle 文件包挑选素材", "导入 eaglepack 筛选 迁移 勾选 跳过 文件夹 查看跳过项 未完成项 信息待补全 复制跳过清单 资料库已满",
      ["在「资料库管理…」选「导入 Eagle 文件包…」。预览默认全选，超过 4 项时可按 ⌘F 筛选。",
       "对照剩余名额，点「只选结果」保留当前匹配。若有已选项没显示，点「核对所选」。",
       "核对数量后点「添加所选」。中途停止可在同一次预览中继续。点「查看未完成项…」核对未添加或信息待补全的素材。"]),
    .init(.recover, "arrow.uturn.backward", "恢复误删或找不到的素材", "丢失 消失 没有了 图片不见了 意外误删 找不到文件 最近删除 搜索已删除 删除的图片 恢复视频 已删除的图片 回收站 还原 找回 恢复 外接磁盘 外接硬盘 硬盘断开 移动硬盘 资料库未连接 默认资料库 图库空了 资料库不见了 重新连接",
      ["清空搜索并选「全部素材」。取消固定或关闭参考图后，原图仍保存在灵感库。",
       "点「最近删除」，按 ⌘F 搜名称、标签或描述。点「恢复」后再点「查看」。图库为空时，窗口中央也有恢复入口。",
       "启动时硬盘未连接？接回后在「资料库管理…」点「重新连接上次的资料库…」。核对位置和数量，再点「打开资料库」。"]),
    .init(.failures, "exclamationmark.triangle", "有些文件没能导入", "导入失败 保存失败 无法保存 保存不了 图片错误 入库失败 失败清单 存储空间不足 磁盘空间不足 同名 找不到源文件 重试 文件太大 图片太大 视频太大 单个文件多大 存满了 上限 一万张 10000 2GB 最多能放几张图",
      ["点「查看失败项…」或底栏的失败数量。下一批本地导入前，还能从导入菜单选「上次导入的失败项…」。",
       "点「复制失败清单」保留文件名和原因。长清单可按 ⌘F 搜索文件名或原因，筛选后只复制匹配项。",
       "单个本地文件最多 2 GB。每库最多 10,000 项，隐藏链接也计入上限。满额后可在「资料库管理…」新建或打开其他资料库。"]),
    .init(.library, "folder.badge.plus", "资料库已满或想按项目分库", "新建资料库 新建空白库 创建资料库 返回上一个资料库 切换资料库 资料库位置 打开其他资料库 换库 分库 新建图库 多个资料库 隐藏链接 旧链接 剩余名额 数量对不上 空库已满 没有图片也满了",
      ["隐藏链接也占名额。在「资料库管理…」核对数量，点「新建资料库…」。选在原库外，输入新名称。",
       "核对位置，点「打开资料库」。素材和模型留在原库。点「取消切换」也会保留新建的空库。",
       "本次使用中可点「返回上一个资料库…」切回有记录的原库。重新启动后，点「打开其他资料库…」选原库文件夹。"]),
    .init(.modelFiles, "checkmark.shield", "检查或移除 Qwen 模型", "检查模型 校验模型 模型校验失败 文件不完整 模型损坏 模型出错 推理组件不可用 占用空间 移除模型 删除模型 卸载模型 重新安装模型 模型文件 模型位置 模型管理 清理模型",
      ["点灵感库齿轮，选「本地模型…」。确认资料库名称和文件大小。指向资料库名称可查看模型路径。",
       "点「检查模型」只校验本地文件。可随时取消。文件检查通过仍提示推理组件不可用时，请重新安装设计岛。",
       "要腾出空间，点「移除模型…」再确认。素材和已保存的标注会保留。需要自动标注时再安装 Qwen。"]),
    .init(.offlineModel, "externaldrive.badge.checkmark", "复用已有的模型文件", "本机安装 从本机安装 模型文件夹 复用模型 迁移模型 复制模型 换机带走模型 不用下载 不想重新下载 没有网络 离线安装模型 从其他资料库安装 拷贝 本地安装",
      ["换机时，在原 Mac 的灵感库点齿轮，选「本地模型…」。点文件夹图标，在访达中复制选中的模型文件夹到新 Mac。",
       "在新资料库的「本地模型…」点「从本机安装…」，选复制过来的文件夹。同一台 Mac 上可直接选原资料库。",
       "核对来源后点「确认安装」。只复制和校验本版 Qwen 所需的文件，原库的素材不会带过来。失败时不会自动联网。"]),
    .init(.manualMode, "switch.2", "关闭和恢复自动标注", "关闭自动标注 取消自动标注 不再提醒 关掉安装提示 不想每次提醒 关掉自动命名 不想自动生成 不要自动生成 关闭自动命名 改成手动标注 手动生成 恢复自动标注 自动标注开关",
      ["在灵感库点齿轮，选「本地模型…」，关掉「自动标注」。当前库会停止自动处理，保留已完成的信息，也不再主动提醒安装 Qwen。",
       "装过模型后，可在素材右栏手动重新生成信息。未标注的网页图片会保留本地原图。",
       "重新开启时，如有待补全的素材，核对数量再点「确认开启」。本次单独暂停或中断的任务仍要点「继续标注」或「重试标注」。"]),
    .init(.rename, "pencil", "修改图片和视频名称", "改名 改名字 手动改名 修改名字 修改名称 更改名称 改标题 重命名图片 怎么改图片名称 修改图片名称 修改视频名称 更改视频名称 手动命名 文件名 改文件名 修改文件名 还原名字 恢复原名 填入原名 原名搜索 名字不对 撤销改名 改后缀 改扩展名",
      ["右键素材选「重命名…」，或点右栏名称旁的铅笔。输入新名称，按回车保存。源文件名和格式不变。",
       "底栏可撤销本次改名。想换回导入时的名称，再次打开「重命名…」，点「填入原名」后保存。仍可按原名搜索。",
       "自动标注会保留手改名。主动点「重新生成」会同时更新名称、标签和描述，可用「撤销生成」恢复。"]),
    .init(.tags, "tag", "编辑标签并在原范围内筛选", "编辑标签 手动加标签 手动添加标签 添加标签 图片加标签 视频加标签 给视频加标签 标签管理 按标签筛选 筛选标签 标签查找 取消标签 右键标签 精确筛选 标签和搜索 删除标签 移除标签 排序标签 清除标签筛选 标签排除 查看标签 标签列表 搜索标签 浏览标签 标签数量 按标签查找 有哪些标签 常用标签 标签计数 标签搜索 哪里找标签 不用选图找标签 修改标签 改标签 标签改名 重命名标签 纠正标签 标签错了 改视频标签 撤销标签修改 恢复之前的标签 编辑图片标签 Qwen 标签错了 修改一个标签",
      ["点搜索框右侧的标签图标，可以搜索标签。数字是选中后能看到的素材数。也可以直接点右栏标签。",
       "筛选会保留文件夹和搜索词。可选「红色」再搜「不要人像」。再点标签可取消。右键标签可跨文件夹搜索。",
       "点右栏「标签」旁的铅笔，可添加、排序、移除或点文字改标签。回车确认，⌘S 保存，底栏可撤销。"]),
    .init(.chromeSetup, "puzzlepiece.extension", "连接 Chrome 网页收藏扩展", "浏览器扩展 下载安装 下载扩展 下载插件 安装插件 安装扩展 连接浏览器 正式版 网上应用店 Chrome商店 前往商店 添加至Chrome chrome://extensions/ 测试版 插件安装 扩展安装 使用插件 连接插件 注册接收端 开发者模式 加载已解压 扩展程序 插件教程 商店版",
      ["打开「应用程序」里的设计岛。点下方「前往商店」，将「设计岛 · 网页收藏」添加到 Chrome。",
       "首次使用时，点「连接说明」，在 Mac「终端」运行说明里的命令，注册设计岛接收端。",
       "刷新普通网页，右键图片选「保存到设计岛灵感库」，再打开灵感库核对。"]),
    .init(.chromeIssues, "wrench.and.screwdriver", "Chrome 网页收藏问题排查", "无法连接 连接失败 找不到接收端 连接不上 浏览器拖不动 浏览器里拖不动 网页收藏没反应 网页拖不动 网页拖拽失败 右键没反应 没有右键菜单 扩展没反应 插件没反应 扩展失效 右键保存失败 网页保存失败 网页保存不进来 没收到图片 插件失效",
      ["打开普通网页，确认只启用一个设计岛扩展，且它能访问当前网站。更新或加载后先刷新网页。",
       "右键不可用时，在扩展菜单点「点选图片或视频」。只需保存可见画面可用「截取可见图片」。",
       "若提示无法连接，确认「设计岛」在「应用程序」里，按下方「连接说明」重新注册接收端。"]),
    .init(.descriptions, "square.and.pencil", "手动修改图片或视频描述", "改描述 编辑描述 手动改描述 修改视频描述 修改图片描述 手写描述 撤销保存描述 视频描述 编辑视频描述 图片描述 填写描述 怎么修改图片描述 改视频描述 更改描述 更正描述 描述不对 撤销描述 写说明 保存描述 描述错了",
      ["点右栏「图片描述」或「视频描述」旁的铅笔，也可以右键素材打开。无需安装 Qwen。",
       "写下画面特点或拍摄手法，按 ⌘S 保存。可用描述里的词搜索，在线图片也能直接改。",
       "点「复制描述」旁的弯箭头可撤销保存。关闭窗口后，也能在灵感库底栏点「撤销」。"]),
  ]

  // One typed phrase can join an English product name and Chinese words.
  // Score only this small help index. Searching never opens the user's library.
  private static let tokenPattern = try? NSRegularExpression(
    pattern: #"[⇧⌘]+[a-z0-9/]|[a-z0-9]+|[\u3400-\u9fff]+|[⌘⇧]"#)
  private struct Term {
    let text: String
    let pairs: [String]

    init(_ text: String) {
      self.text = text
      let characters = Array(text)
      if characters.count >= 3, text.unicodeScalars.allSatisfy({ (0x3400...0x9fff).contains($0.value) }) {
        pairs = zip(characters, characters.dropFirst()).map { String([$0, $1]) }
      } else {
        pairs = []
      }
    }
  }

  private func score(_ term: Term) -> Int? {
    let name = id.rawValue.lowercased()
    let title = heading.lowercased()
    if index.contains(term.text) {
      if name == term.text { return 100 }
      if name.contains(term.text) { return 62 }
      if title.contains(term.text) { return 50 }
      if term.text.count > 1 && phrases.contains(term.text) { return 49 }
      return aliases.contains(term.text) ? 44 : 36
    }
    guard !term.pairs.isEmpty else { return nil }
    // Adjacent matches overlap by one character. Require 60% of the
    // characters in each phrase, and always rank a full phrase higher.
    var coverage = 0, points = 0, next = -1
    for (i, pair) in term.pairs.enumerated() where index.contains(pair) {
      coverage += i == next ? 1 : 2
      next = i + 1
      points += name.contains(pair) ? 10 : title.contains(pair) ? 7 : aliases.contains(pair) ? 6 : 3
    }
    guard coverage * 5 >= (term.pairs.count + 1) * 3 else { return nil }
    return min(points, 32)
  }

  static func results(for input: String) -> [Self] {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return topics }
    guard trimmed.utf8.count <= 384, trimmed.count <= 96, let tokenPattern else { return [] }
    let literal = trimmed.folding(options: .widthInsensitive, locale: nil).lowercased()
    let text = literal
      .replacingOccurrences(of: #"(?:command|cmd|命令键)\s*\+?\s*"#, with: "⌘", options: .regularExpression)
      .replacingOccurrences(of: #"shift\s*\+?\s*"#, with: "⇧", options: .regularExpression)
      .replacingOccurrences(of: "⌘⇧", with: "⇧⌘")
      .replacingOccurrences(
        of: #"能不能|想知道|可不可以|可以|是否|请问|我想|我要|帮我|怎么才能|怎么样|怎么|如何|为什么|我的|一下|在哪儿?|哪里|查看|[吗呢](?=[，,。.!！?？\s]|$)|^(?:把|给|将|想)"#,
        with: " ", options: .regularExpression)
    let matches = tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    let terms = Set(matches.compactMap { Range($0.range, in: text).map { String(text[$0]) } }).map(Term.init)
    guard !terms.isEmpty else { return [] }
    var results: [(topic: Self, score: Int)] = []
    for topic in topics {
      let scores = terms.compactMap(topic.score)
      guard scores.count == terms.count else { continue }
      // A verb such as 查看 can be part of an actual button title. Keep an
      // exact label ahead of generic matches after removing question words.
      let exactLabel = literal != text && topic.index.contains("「" + literal + "」")
      results.append((topic, scores.reduce(0, +) + (exactLabel ? 30 : 0)))
    }
    return results.sorted { $0.score > $1.score }.map(\.topic)
  }
}

@MainActor final class GuideLookup: ObservableObject {
  let initial: GuideTopic.ID
  let startsPractice: Bool
  @Published var query = "" {
    didSet {
      matches = GuideTopic.results(for: query)
      selection = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? initial : matches.first?.id
    }
  }
  @Published private(set) var matches = GuideTopic.topics
  private struct Bookmark {
    let query: String
    let topic: GuideTopic.ID
  }
  @Published private var history: [Bookmark] = []
  @Published var batch: GuideBatch?
  @Published private(set) var showingModelExample = false
  @Published var selection: GuideTopic.ID? {
    didSet {
      if batch != nil { batch = nil }
      if showingModelExample { showingModelExample = false }
      if !history.isEmpty { history = [] }
    }
  }
  var current: GuideTopic? { matches.first { $0.id == selection } }
  var returnTopic: GuideTopic.ID? {
    if showingModelExample { return .model }
    return batch != nil ? .chrome : history.last?.topic
  }

  /// Follow only the links on the current article. Search and normal sidebar
  /// navigation always start a fresh route through the guide.
  func follow(_ id: GuideTopic.ID) {
    guard let current, batch == nil, !showingModelExample, current.related.contains(id) else { return }
    if history.last?.topic == id { goBack(); return }
    var earlier = Array(history.suffix(5))
    earlier.append(Bookmark(query: query, topic: current.id))
    if !matches.contains(where: { $0.id == id }) { query = "" }
    selection = id
    history = earlier
  }

  func practiceBatch() {
    guard selection == .chrome, batch == nil else { return }
    batch = GuideBatch()
  }

  func showModelExample() {
    guard selection == .model else { return }
    showingModelExample = true
  }

  @discardableResult func goBack() -> Bool {
    if showingModelExample {
      showingModelExample = false
      return true
    }
    if batch != nil {
      batch = nil
      return true
    }
    guard let last = history.last else { return false }
    let earlier = Array(history.dropLast())
    if last.query != query { query = last.query }
    selection = last.topic
    history = earlier
    return true
  }

  init(_ step: GuideStep, startsPractice: Bool = false) {
    self.startsPractice = startsPractice
    initial = switch step {
    case .entry: .keys
    case .collect: .collect
    case .reference: .pin
    case .search: .find
    }
    selection = initial
  }

  func move(by delta: Int) {
    guard let index = matches.firstIndex(where: { $0.id == selection }) else { return }
    let next = index + delta
    if matches.indices.contains(next) { selection = matches[next].id }
  }
}
