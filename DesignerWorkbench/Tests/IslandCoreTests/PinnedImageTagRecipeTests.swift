import PromptInferenceProtocol
import XCTest

final class PinnedImageTagRecipeTests: XCTestCase {
  func testCanonicalizesChineseAndEnglishTermsInShortLabelOrder() {
    XCTAssertEqual(
      PinnedImageTagRecipe.normalize("标签：酸性设计、插图、平面几何、酸性"), "插画 · 酸性 · 平面几何")
    XCTAssertEqual(
      PinnedImageTagRecipe.normalize("Tags: Photography, high contrast, low-poly"),
      "摄影 · 高对比 · 低多边形")
    XCTAssertEqual(PinnedImageTagRecipe.tags(from: "插画 · 平面几何"), ["插画", "平面几何"])
    XCTAssertEqual(PinnedImageTagRecipe.tags(from: "插画, Illustration"), ["插画"])
  }

  func testRejectsProseUncertainOrEchoedChoices() {
    XCTAssertNil(PinnedImageTagRecipe.normalize("这是一张插画，画面中可能有摄影师。"))
    XCTAssertNil(PinnedImageTagRecipe.normalize("平面几何、无"))
    XCTAssertNil(PinnedImageTagRecipe.normalize("插画、摄影、平面设计、3D渲染、海报"))
    XCTAssertNil(PinnedImageTagRecipe.normalize("Illustration by an unknown artist"))
    XCTAssertNil(PinnedImageTagRecipe.normalize("知名品牌，酸性设计"))
    XCTAssertNil(PinnedImageTagRecipe.normalize("摄影、插画、平面几何"))
    XCTAssertNil(PinnedImageTagRecipe.normalize("插画、低多边形、平面几何、极简"))
    XCTAssertNil(PinnedImageTagRecipe.normalize("摄影，我觉得画面像一段小说"))
    XCTAssertEqual(PinnedImageTagRecipe.tags(from: "摄影、写实"), ["摄影", "写实"])
  }

  func testOpenTagRequestAndBilingualPromptRemainIndependent() {
    let tagging = PromptWorkerRequest(
      model: .qwen352b4bit, modelDirectory: "/model", images: [], repeats: 1,
      purpose: .pinnedDescription)
    let prompt = PromptWorkerRequest(model: .qwen352b4bit, modelDirectory: "/model", images: [])
    XCTAssertEqual(tagging.instruction, OpenImageTagRecipe.instruction)
    XCTAssertEqual(tagging.maxTokens, 64)
    XCTAssertTrue(prompt.instruction.contains("中文："))
    XCTAssertTrue(prompt.instruction.contains("English prompt:"))
    XCTAssertEqual(prompt.maxTokens, PromptRecipe.maxTokens)
    XCTAssertEqual(PromptModelID.allCases, [.qwen352b4bit])
  }

  func testOpenKeywordsPreserveNewTermsInOrderAndRejectNoise() {
    XCTAssertEqual(OpenImageTagRecipe.tags(from: "陶瓷花瓶  米白色　柔和光线 绿色植物 木桌 近景 静物"),
      ["陶瓷花瓶", "米白色", "柔和光线", "绿色植物", "木桌", "近景"])
    XCTAssertEqual(OpenImageTagRecipe.tags(from: "这是一张 海报 里面有很多的文字和照片"), [])
    XCTAssertEqual(OpenImageTagRecipe.tags(from: "蓝色海报 design art poster"), [])
    XCTAssertEqual(OpenImageTagRecipe.tags(
      from: "柔焦渐变、绿色蜡封、3D渲染、３Ｄ渲染、可能是摄影、渐变蓝白渐变、矢量图形、材质质感"
    ), ["柔焦渐变", "绿色蜡封", "3D渲染"])
    XCTAssertEqual(OpenImageTagRecipe.tags(from: "蜡封、糖果色、柔焦、极简、圆角、高反差、渐变"),
      ["蜡封", "糖果色", "柔焦", "极简", "圆角", "高反差"])
    XCTAssertEqual(OpenImageTagRecipe.tags(from: "无"), [])
    XCTAssertEqual(OpenImageTagRecipe.tags(from: "图中有个心、很长的句子需要直接丢弃"), [])
  }
}
