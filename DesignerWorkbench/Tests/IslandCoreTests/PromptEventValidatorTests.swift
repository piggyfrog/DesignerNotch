import Foundation
import PromptInferenceProtocol
import XCTest

final class PromptEventValidatorTests: XCTestCase {
  private func validator() -> PromptEventValidator {
    .init(
      request: .init(
        model: .qwen352b4bit, modelDirectory: "/TEST",
        images: [.init(id: "TEST-image", path: "/TEST.png", width: 20, height: 20)], repeats: 1))
  }
  private func start(_ value: inout PromptEventValidator) throws {
    try value.accept(
      .init(
        kind: .ready,
        machine: .init(
          os: "TEST", chip: "TEST",
          physicalMemory: 1024, processors: 1, loadAverage: [1])))
    try value.accept(.init(kind: .loaded, loadMs: 12))
    try value.accept(.init(kind: .roundStarted, round: 1, imageID: "TEST-image"))
    try value.accept(.init(kind: .chunk, round: 1, message: "中文：测试", imageID: "TEST-image"))
  }
  private func result(
    image: String = "TEST-image", text: String = "中文：测试",
    ms: Double = 20, tokens: Int = 10
  ) -> PromptWorkerEvent {
    .init(
      kind: .result,
      result: .init(
        imageID: image, round: 1, text: text,
        outputTokens: tokens, promptTokens: 20, generationMs: 15, stopReason: "stop",
        processingMs: ms, firstOutputMs: 10, residentBytes: 100, processPeakResidentBytes: 120,
        mlxPeakBytes: 100, loadAverage: [1]))
  }
  func testCompleteStreamRequiresEveryRoundAndMatchingOutput() throws {
    var value = validator()
    try start(&value)
    try value.accept(result())
    XCTAssertFalse(value.isComplete)
    try value.accept(.init(kind: .finished))
    XCTAssertTrue(value.isComplete)
    XCTAssertThrowsError(try value.accept(.init(kind: .finished)))
  }
  func testMissingRoundsDuplicateResultsAndWrongImagesAreRejected() throws {
    var missing = validator()
    try start(&missing)
    XCTAssertThrowsError(try missing.accept(.init(kind: .finished)))
    var wrong = validator()
    try start(&wrong)
    XCTAssertThrowsError(try wrong.accept(result(image: "different")))
    try wrong.accept(result())
    XCTAssertThrowsError(try wrong.accept(result()))
  }
  func testCorruptOrInventedMeasurementCannotCountAsSuccess() throws {
    for event in [result(text: "invented"), result(ms: -1), result(tokens: 513), result(ms: 2)] {
      var value = validator()
      try start(&value)
      XCTAssertThrowsError(try value.accept(event))
      XCTAssertFalse(value.isComplete)
    }
  }
}
