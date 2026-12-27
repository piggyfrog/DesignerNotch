import AppKit
import SwiftUI
import XCTest
@testable import DesignerNotch

@MainActor final class GuideLookupTests: XCTestCase {
  func testEachPracticePageOpensOnRelevantHelpAndReturnsToSameStep() throws {
    for (step, topic) in [(GuideStep.entry, GuideTopic.ID.keys), (.collect, .collect), (.reference, .pin), (.search, .find)] {
      let navigation = GuideNavigation()
      navigation.step = step
      let lookup = GuideLookup(step)
      navigation.lookup = lookup
      XCTAssertEqual(lookup.current?.id, topic)
      lookup.query = "Qwen 下载"
      XCTAssertEqual(lookup.current?.id, .model)
      navigation.move(forward: true)
      navigation.cancelLookup()
      XCTAssertEqual(lookup.query, "")
      XCTAssertEqual(lookup.current?.id, topic)
      XCTAssertNotNil(navigation.lookup)
      navigation.cancelLookup()
      XCTAssertNil(navigation.lookup)
      XCTAssertEqual(navigation.step, step)
    }
  }

  func testQueriesMatchNamesInstructionsAndShortcutsWithoutAUserLibrary() {
    let examples: [(String, GuideTopic.ID)] = [
      ("⌘O", .keys), ("⇧⌘V", .keys), ("外接", .entry), ("取消固定", .pin), ("不要阶梯", .find),
      ("替换关键词", .find), ("更换搜索词", .find),
      ("不要阶梯和海浪", .find), ("撤销排除", .find),
      ("必须安装 Qwen 吗", .model), ("不装模型", .model), ("可以跳过安装吗", .model), ("以后再装", .model),
      ("qwen 下载", .model), ("走查", .folder), ("去背", .edit), ("转换 格式", .convert),
      ("视频 取帧", .video), ("Pinterest", .chrome), ("HEX", .capture), ("倒计时", .paste),
      ("LRC", .workbench), ("在线 原图", .online), ("换机", .backup), ("eagle", .eagle),
      ("最近删除 找回", .recover), ("失败清单", .failures),
      ("查看未完成项", .eagle), ("Eagle 跳过项", .eagle), ("Eagle 资料库已满", .eagle),
      ("信息待补全", .eagle), ("复制失败清单", .failures), ("搜索文件名或原因", .failures),
      ("上次导入的失败项", .failures), ("文件太大", .failures), ("存满了", .failures),
      ("磁盘空间不足", .failures), ("10,000 项上限", .failures), ("视频太大", .failures),
      ("最多能放几张图", .failures), ("2GB", .failures), ("一万张", .failures),
    ]
    for (query, topic) in examples {
      XCTAssertEqual(GuideTopic.results(for: query).first?.id, topic, query)
    }
    XCTAssertEqual(GuideTopic.results(for: " \n  "), GuideTopic.topics)
    XCTAssertEqual(GuideTopic.results(for: "Qwen 电池续航"), [])
  }

  func testQuestionsUseLocalTermsAndDoNotReturnUnrelatedInstructions() {
    let questions: [(String, GuideTopic.ID)] = [
      ("撤销生成", .model), ("恢复原名", .rename), ("怎么撤销标注", .model),
      ("停止生成", .model), ("取消重新生成", .model),
      ("安装模型", .model), ("模型下载", .model), ("模型安装", .model), ("安装失败", .model), ("重新下载", .model),
      ("检查模型", .modelFiles), ("怎么检查 Qwen", .modelFiles), ("模型校验失败", .modelFiles),
      ("模型文件不完整", .modelFiles), ("卸载模型", .modelFiles), ("怎么移除模型", .modelFiles),
      ("删除模型", .modelFiles), ("Qwen 模型位置", .modelFiles), ("检查本地模型", .modelFiles),
      ("推理组件不可用", .modelFiles), ("怎么卸载 Qwen", .modelFiles), ("模型损坏", .modelFiles),
      ("怎么安装 Qwen", .model), ("离线安装", .offlineModel), ("从本机安装", .offlineModel),
      ("复用模型", .offlineModel), ("没有网络怎么安装 Qwen", .offlineModel),
      ("换机带走模型", .offlineModel), ("模型文件夹", .offlineModel),
      ("拷贝 Qwen", .offlineModel), ("从其他资料库安装", .offlineModel),
      ("关闭自动标注", .manualMode), ("不再提醒", .manualMode), ("手动生成", .manualMode),
      ("关掉安装提示", .manualMode), ("怎么关闭 Qwen 自动标注", .manualMode),
      ("确认开启", .manualMode), ("怎么恢复自动标注", .manualMode), ("改成手动标注", .manualMode),
      ("空格播放", .video), ("如何暂停视频", .video), ("视频时间轴", .video),
      ("回到原片", .video), ("取帧来源", .video),
      ("回收站", .recover), ("搜索已删除的图片", .recover), ("怎么恢复视频", .recover),
      ("重新连接上次的资料库", .recover), ("硬盘断开", .recover), ("外接硬盘", .recover),
      ("资料库未连接", .recover), ("图库空了", .recover), ("默认资料库", .recover),
      ("怎么新建资料库", .library), ("创建资料库", .library), ("返回上一个资料库", .library),
      ("如何切换资料库", .library), ("资料库已满", .library), ("打开其他资料库", .library),
      ("新建图库", .library), ("按项目分库", .library), ("Eagle 资料库已满", .eagle),
      ("隐藏链接", .library), ("名额", .library), ("空库已满", .library), ("数量对不上", .library),
      ("没有图片也满了", .library), ("旧链接", .library), ("剩余名额", .library), ("Eagle 剩余名额", .eagle),
      ("重复导入", .collect), ("上次导入的重复项", .collect), ("已在库中", .collect),
      ("视频去重", .collect), ("重复视频", .collect), ("重复导入视频", .collect),
      ("在线收藏", .online), ("保存原图到本地", .online), ("预览缓存", .online),
      ("导出失败", .backup), ("查看文件包", .backup), ("打包失败", .backup),
      ("包含在线原图", .backup), ("保留链接", .backup), ("断网导出", .backup), ("离线打包", .backup),
      ("Qwen下载", .model), ("ＱＷＥＮ 下载", .model), ("如何给视频加标签", .tags),
      ("下载中断", .model), ("断点续传", .model), ("Qwen 重连", .model), ("断网后继续下载", .model),
      ("怎么把图片放在桌面", .pin), ("取消图钉", .pin), ("找不到入口", .entry),
      ("预览图钉", .pin), ("图钉预览", .pin), ("悬浮参考", .pin), ("点图钉", .pin),
      ("怎么下载模型", .model), ("给图片换个格式", .convert), ("取色在哪", .capture),
      ("帮我找回不小心删除的图片", .recover), ("保存视频当前帧", .video), ("导入 Eagle 文件包", .eagle),
      ("cmd+c", .keys), ("command + shift + v", .keys), ("网页图片怎么保存", .chrome),
    ]
    for (question, topic) in questions {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, topic, question)
    }
    for input in ["Qwen 电池续航", "怎么", "音乐 天气预报", "？", String(repeating: "图片", count: 100)] {
      XCTAssertTrue(GuideTopic.results(for: input).isEmpty, input)
    }
  }

  func testNamingAnswersDistinguishThePencilFromRequestingAutomaticInformation() {
    for question in [
      "重命名图片", "改名", "怎么改名字", "手动改名", "文件名", "名称",
      "怎么修改图片名称", "视频改名", "更改视频名称", "还原名字", "填入原名",
      "原名搜索", "名字不对", "撤销改名", "修改文件名", "改标题", "改后缀", "怎么给图片重命名",
    ] {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, .rename, question)
    }
    for question in ["自动命名", "生成图片名字", "重新生成名称"] {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, .model, question)
    }
  }

  func testTagHelpDistinguishesDirectEditingFromAutomaticAndManualModes() {
    for question in [
      "标签", "编辑标签", "手动加标签", "怎么加标签", "给视频加标签", "图片加标签",
      "标签管理", "按标签筛选", "标签查找", "取消标签", "右键标签", "精确筛选", "标签和搜索",
      "筛选标签", "删除标签", "排序标签", "清除标签筛选", "标签排除", "添加标签",
      "查看标签", "标签列表", "搜索标签", "浏览标签", "标签数量", "按标签查找",
      "有哪些标签", "常用标签", "标签计数", "标签搜索", "哪里找标签", "不用选图找标签",
      "修改标签", "改标签", "标签改名", "重命名标签", "纠正标签", "标签错了",
      "改视频标签", "撤销标签修改", "恢复之前的标签", "编辑图片标签", "Qwen 标签错了", "修改一个标签",
    ] {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, .tags, question)
    }
    XCTAssertEqual(GuideTopic.results(for: "手动标注").first?.id, .manualMode)
    XCTAssertEqual(GuideTopic.results(for: "自动标签").first?.id, .model)
  }

  func testDescriptionEditingAndGenerationHaveSeparateAnswers() {
    for question in [
      "修改描述", "改描述", "编辑描述", "手动改描述", "修改视频描述", "修改图片描述",
      "手写描述", "撤销保存描述", "视频描述", "编辑视频描述", "图片描述", "填写描述",
      "怎么修改图片描述", "改视频描述", "更改描述", "更正描述", "描述不对", "撤销描述", "写说明", "保存描述", "描述错了",
    ] {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, .descriptions, question)
    }
    for question in ["自动生成描述", "重新生成描述", "自动生成视频描述", "重新生成图片描述", "生成描述和标签"] {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, .model, question)
    }
  }

  func testShortQuestionsPreferTheActionOverPartialMentionsElsewhere() {
    let cases: [(String, GuideTopic.ID)] = [
      ("为什么会搜到", .find),
      ("为什么搜到这张图", .find),
      ("怎么搜到的", .find),
      ("匹配原因", .find),
      ("悬停看匹配", .find),
      ("搜索命中", .find),
      ("匹配描述", .find),
      ("匹配来源链接", .find),
      ("命中原名", .find),
      ("搜索高亮", .find),
      ("没反应", .entry), ("双击没反应", .entry), ("在应用程序里点了没反应", .entry),
      ("屏幕顶上没有黑块", .entry), ("没找到接收端", .chromeIssues), ("浏览器里拖不动", .chromeIssues),
      ("怎么下载 Chrome 扩展", .chromeSetup), ("本地模型怎么安装", .model), ("模型要下载吗", .model),
      ("复制图片", .keys), ("右键复制图片", .keys), ("重新打开教学", .keys), ("置顶", .pin),
      ("怎么把素材挪到硬盘", .backup), ("改存储位置", .backup), ("批量导出", .backup),
    ]
    for (question, topic) in cases {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, topic, question)
    }
    let lookup = GuideLookup(.search)
    lookup.query = "Qwen 下载"
    lookup.follow(.manualMode)
    XCTAssertEqual(lookup.selection, .manualMode)
    lookup.follow(.online)
    XCTAssertEqual(lookup.selection, .online)
    XCTAssertTrue(lookup.goBack())
    XCTAssertTrue(lookup.goBack())
    XCTAssertEqual(lookup.query, "Qwen 下载")
    XCTAssertEqual(lookup.current?.id, .model)
    XCTAssertFalse(lookup.goBack())
  }

  func testNavigationIsBoundedAndEmptySearchDoesNotShowAnotherTopic() {
    let lookup = GuideLookup(.entry)
    lookup.move(by: -1)
    XCTAssertEqual(lookup.current?.id, .keys)
    lookup.query = "图片"
    XCTAssertGreaterThan(lookup.matches.count, 1)
    lookup.move(by: 1)
    XCTAssertEqual(lookup.current?.id, lookup.matches[1].id)
    for _ in lookup.matches { lookup.move(by: 1) }
    XCTAssertEqual(lookup.current, lookup.matches.last)
    lookup.query = "无对应主题"
    lookup.move(by: -1)
    XCTAssertNil(lookup.current)
    lookup.query = "Eagle"
    XCTAssertEqual(lookup.current?.id, .eagle)
  }

  func testChromeSetupAndCollectionQuestionsLeadToTheRightArticle() {
    let cases: [(String, GuideTopic.ID)] = [
      ("如何连接 Chrome", .chromeSetup),
      ("安装插件", .chromeSetup),
      ("安装 Chrome 扩展", .chromeSetup),
      ("Chrome 正式版", .chromeSetup),
      ("Chrome 网上应用店", .chromeSetup),
      ("前往商店", .chromeSetup),
      ("Chrome 测试版", .chromeSetup),
      ("chrome://extensions/", .chromeSetup),
      ("注册接收端", .chromeSetup),
      ("插件安装", .chromeSetup),
      ("开发者模式", .chromeSetup),
      ("怎么加载已解压的扩展程序", .chromeSetup),
      ("插件教程", .chromeSetup),
      ("商店版", .chromeSetup),
      ("网页收藏没反应", .chromeIssues),
      ("Chrome 连接失败", .chromeIssues),
      ("网页拖不动", .chromeIssues),
      ("扩展没反应", .chromeIssues),
      ("找不到接收端", .chromeIssues),
      ("右键没反应", .chromeIssues),
      ("网页拖拽失败", .chromeIssues),
      ("插件失效", .chromeIssues),
      ("右键保存失败", .chromeIssues),
      ("没收到图片", .chromeIssues),
      ("练习勾选", .chrome),
      ("勾选素材", .chrome),
      ("取消全选", .chrome),
      ("批量收藏本页素材", .chrome),
      ("导入本页 Pinterest 图片到灵感库", .chrome),
    ]
    for (term, target) in cases { XCTAssertEqual(GuideTopic.results(for: term).first?.id, target, term) }
  }

  func testTopicExerciseJumpsKeepTheOriginalBoardAndSearch() throws {
    let nav = GuideNavigation()
    func jump(_ id: GuideTopic.ID, to step: GuideStep) {
      let lookup = GuideLookup(nav.step)
      nav.lookup = lookup
      lookup.selection = id
      XCTAssertEqual(lookup.current?.exercise, step)
      nav.openExercise()
      XCTAssertNil(nav.lookup)
      XCTAssertEqual(nav.step, step)
    }
    jump(.pin, to: .reference)
    nav.progress.board.place(.wave, at: CGPoint(x: 290, y: 150))
    let frame = try XCTUnwrap(nav.progress.board.single?.rect)
    nav.progress.board.unpin(.wave)
    jump(.find, to: .search)
    nav.progress.tag = "几何"
    nav.progress.query = "海报，不要阶梯"
    jump(.collect, to: .collect)
    nav.progress.completed = true
    jump(.entry, to: .entry)
    jump(.tags, to: .search)
    XCTAssertEqual(nav.progress.tag, "几何")
    XCTAssertEqual(nav.progress.query, "海报，不要阶梯")
    jump(.pin, to: .reference)
    XCTAssertEqual(nav.progress.board.single?.rect, frame)
    XCTAssertFalse(nav.progress.board.pins.contains(.wave))
    jump(.collect, to: .collect)
    XCTAssertTrue(nav.progress.completed)
  }

  func testCaptureHelpRevealsToolsWithoutStartingScreenCapture() {
    let nav = GuideNavigation()
    nav.step = .search
    nav.lookup = GuideLookup(nav.step)
    for question in [
      "截图练习", "取色练习", "练习截图", "练习取色", "模拟截图", "模拟取色",
      "截图存到哪里", "复制 HEX", "怎么复制色值", "取色历史", "截图权限", "选择截图区域",
    ] {
      nav.lookup?.query = question
      XCTAssertEqual(nav.lookup?.current?.id, .capture, question)
      XCTAssertEqual(nav.lookup?.current?.exerciseLabel, "试用工具")
    }
    nav.openExercise()
    XCTAssertNil(nav.lookup)
    XCTAssertEqual(nav.step, .entry)
    XCTAssertTrue(nav.progress.completed)
    XCTAssertFalse(nav.progress.showingStatus)
    XCTAssertNil(nav.progress.tools.active)
  }

  func testPracticeEntryIsOnlyAvailableForTheCurrentTopic() {
    let nav = GuideNavigation()
    nav.step = .reference
    let lookup = GuideLookup(.reference)
    nav.lookup = lookup
    lookup.query = "无对应主题"
    nav.openExercise()
    XCTAssertTrue(nav.lookup === lookup)
    lookup.query = "Pinterest"
    lookup.practiceBatch()
    nav.openExercise()
    XCTAssertNotNil(lookup.batch)
    XCTAssertTrue(nav.lookup === lookup)
    lookup.query = "Qwen"
    lookup.showModelExample()
    nav.openExercise()
    XCTAssertTrue(lookup.showingModelExample)
    XCTAssertTrue(nav.lookup === lookup)
    XCTAssertEqual(nav.step, .reference)
    lookup.query = "导入素材"
    lookup.follow(.pin)
    nav.openExercise()
    XCTAssertEqual(nav.step, .reference)
    XCTAssertNil(nav.lookup)
  }

  func testRelatedActionsReturnToTheOriginalSearchAndLeavePracticeAlone() throws {
    let nav = GuideNavigation()
    nav.step = .search
    nav.progress.query = "海浪"
    let lookup = GuideLookup(.search)
    nav.lookup = lookup
    lookup.query = "Pinterest"
    XCTAssertEqual(lookup.selection, .chrome)
    lookup.follow(.eagle)
    XCTAssertNil(lookup.returnTopic)
    lookup.follow(.chromeSetup)
    XCTAssertEqual(lookup.selection, .chromeSetup)
    XCTAssertTrue(lookup.query.isEmpty)
    XCTAssertEqual(lookup.returnTopic, .chrome)
    lookup.follow(.chromeIssues)
    XCTAssertEqual(lookup.selection, .chromeIssues)
    lookup.practiceBatch()
    XCTAssertNil(lookup.batch)
    nav.cancelLookup()
    XCTAssertEqual(lookup.selection, .chromeSetup)
    nav.cancelLookup()
    XCTAssertEqual(lookup.query, "Pinterest")
    XCTAssertEqual(lookup.selection, .chrome)
    lookup.practiceBatch()
    lookup.batch?.toggle(.sun)
    nav.cancelLookup()
    XCTAssertNil(lookup.batch)
    XCTAssertEqual(lookup.query, "Pinterest")
    lookup.practiceBatch()
    XCTAssertTrue(try XCTUnwrap(lookup.batch).selected.isEmpty)
    lookup.query = "Qwen"
    XCTAssertNil(lookup.batch)
    XCTAssertNil(lookup.returnTopic)
    nav.cancelLookup()
    nav.cancelLookup()
    XCTAssertNil(nav.lookup)
    XCTAssertEqual(nav.step, .search)
    XCTAssertEqual(nav.progress.query, "海浪")
  }

  func testFindAnnotationExamplesAndKeepTheReturnPathAndSearchPractice() {
    for phrase in [
      "标注示例", "标注前后", "标注前", "标注后", "示例图",
      "看标注示例", "标注效果", "看看效果", "模型有什么用", "Qwen 有什么用",
      "为什么要下载 Qwen", "安装前看看", "名称标签和描述", "图片标注效果",
      "标签示例", "自动标注示例",
    ] {
      XCTAssertEqual(GuideTopic.results(for: phrase).first?.id, .model, phrase)
    }
    let nav = GuideNavigation()
    nav.step = .search
    nav.progress.query = "橙色"
    nav.progress.tag = "几何"
    let lookup = GuideLookup(.search)
    nav.lookup = lookup
    lookup.showModelExample()
    XCTAssertFalse(lookup.showingModelExample)
    lookup.query = "手动标注"
    lookup.follow(.model)
    lookup.showModelExample()
    XCTAssertTrue(lookup.showingModelExample)
    XCTAssertEqual(lookup.returnTopic, .model)
    lookup.practiceBatch()
    lookup.follow(.manualMode)
    XCTAssertNil(lookup.batch)
    XCTAssertTrue(lookup.showingModelExample)
    nav.cancelLookup()
    XCTAssertFalse(lookup.showingModelExample)
    XCTAssertEqual(lookup.selection, .model)
    XCTAssertEqual(lookup.returnTopic, .manualMode)
    nav.cancelLookup()
    XCTAssertEqual(lookup.selection, .manualMode)
    XCTAssertEqual(lookup.query, "手动标注")
    nav.cancelLookup()
    nav.cancelLookup()
    XCTAssertNil(nav.lookup)
    XCTAssertEqual(nav.step, .search)
    XCTAssertEqual(nav.progress.query, "橙色")
    XCTAssertEqual(nav.progress.tag, "几何")
  }

  func testNewHelpSearchOrSelectionLeavesModelExampleAndDoesNotReopenIt() {
    let lookup = GuideLookup(.entry)
    lookup.query = "标注示例"
    lookup.showModelExample()
    XCTAssertTrue(lookup.showingModelExample)
    lookup.query = "无匹配内容xyz"
    XCTAssertFalse(lookup.showingModelExample)
    XCTAssertNil(lookup.current)
    XCTAssertFalse(lookup.goBack())
    lookup.query = "Qwen 下载"
    lookup.showModelExample()
    XCTAssertTrue(lookup.showingModelExample)
    lookup.selection = .model
    XCTAssertFalse(lookup.showingModelExample)
    XCTAssertFalse(lookup.goBack())
  }

  func testBatchExerciseStartsEmptyAndConfirmsOnlyTheSelectedExamplesInListOrder() {
    var batch = GuideBatch()
    batch.confirm()
    XCTAssertFalse(batch.submitted)
    batch.toggleAll()
    XCTAssertTrue(batch.all)
    batch.toggleAll()
    XCTAssertTrue(batch.items.isEmpty)
    batch.toggle(.wave)
    batch.toggle(.sun)
    XCTAssertEqual(batch.items, [.sun, .wave])
    batch.toggleAll()
    XCTAssertEqual(batch.items, GuidePractice.Print.allCases)
    batch.toggle(.stairs)
    batch.confirm()
    XCTAssertTrue(batch.submitted)
    batch.toggle(.sun)
    batch.toggleAll()
    batch.confirm()
    XCTAssertEqual(batch.items, [.sun, .wave])
  }

  func testPreviousUsersFindReplayAndCompareThroughTheVisibleMenuTitles() {
    for question in ["重看教程", "新手引导", "怎么重新打开练习", "升级后没弹出指南", "使用指南在哪里"] {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, .keys, question)
    }
    for question in ["对比生成前后", "撤销生成", "生成前后对比", "标签变化", "对比描述"] {
      XCTAssertEqual(GuideTopic.results(for: question).first?.id, .model, question)
    }
    XCTAssertTrue(GuideTopic.results(for: "重新打开练习").first?.instructions.contains {
      $0.contains("使用指南") && $0.contains("齿轮")
    } == true)
  }

  func testAllTopicsFitAndUseAvailableMacSymbols() {
    let topics = GuideTopic.topics
    XCTAssertEqual(Set(topics.map(\.id)).count, topics.count)
    for topic in topics {
      XCTAssertFalse(topic.related.contains(topic.id))
      XCTAssertEqual(Set(topic.related).count, topic.related.count)
      XCTAssertTrue(Set(topic.related).isSubset(of: Set(topics.map(\.id))))
      XCTAssertNotNil(NSImage(systemSymbolName: topic.symbol, accessibilityDescription: nil), topic.id.rawValue)
      XCTAssertTrue(topic.keys.isEmpty || topic.keys.count == topic.instructions.count)
      let text = GuideInstructions(topic: topic).frame(width: 295, alignment: .leading)
      let size = NSHostingView(rootView: text).fittingSize
      XCTAssertLessThanOrEqual(size.width, 295, topic.id.rawValue)
      XCTAssertLessThanOrEqual(size.height, 295, topic.id.rawValue)
      XCTAssertGreaterThan(size.height, 65, topic.id.rawValue)
    }
  }
}
