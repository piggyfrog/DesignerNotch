import XCTest

@testable import WorkbenchKit

final class LibraryAnnotationExampleTests: XCTestCase {
  func testUnannotatedSamplesStartAsSearchableCameraNamesWithoutVisualMatches() {
    let samples = LibraryPracticeImage.allCases
    let initial = samples.map { $0.example(annotated: false) }
    XCTAssertEqual(Set(initial.map(\.item.title)).count, samples.count)
    for image in samples {
      let example = image.example(annotated: false)
      XCTAssertEqual(example.item.title, image.originalName)
      XCTAssertTrue(example.tags.isEmpty)
      XCTAssertTrue(example.description.isEmpty)
      XCTAssertNil(example.matchingField(for: image.searchTerm))
      XCTAssertTrue(LibrarySearchPractice.results(image.searchTerm, examples: initial).titles.isEmpty)
      XCTAssertEqual(LibrarySearchPractice.results(image.originalName, examples: initial).titles, [image.originalName])
    }
  }

  func testEachPresetWordHasExactlyOneReasonAndMatchesTheSamePosterInPractice() {
    let samples = LibraryPracticeImage.allCases.map { $0.example(annotated: true) }
    for (image, field) in [(LibraryPracticeImage.sun, "名称"), (.stairs, "描述"), (.wave, "标签")] {
      let term = image.searchTerm
      let example = image.example(annotated: true)
      XCTAssertEqual(example.item.title, image.rawValue + ".png")
      XCTAssertEqual(example.tags, image.tags)
      XCTAssertEqual(example.description, image.details)
      let hits = [example.item.title, example.description] + example.tags
      XCTAssertEqual(hits.filter { $0.contains(term) }.count, 1, term)
      XCTAssertEqual(example.matchingField(for: term), field)
      XCTAssertEqual(LibrarySearchPractice.results(term, examples: samples).titles, [example.item.title])
      XCTAssertEqual(LibraryPracticeImage.results(for: term).titles, [image.rawValue])
    }
  }

  func testSwitchingExamplesDoesNotChangeStoredPracticeOrInventHits() {
    let search = LibraryPracticeImage.results(for: "橙色，不要阶梯")
    for image in LibraryPracticeImage.allCases {
      let annotated = image.example(annotated: true)
      XCTAssertNil(annotated.matchingField(for: ""))
      XCTAssertNil(annotated.matchingField(for: "无此词"))
      XCTAssertTrue(image.example(annotated: false).tags.isEmpty)
      XCTAssertEqual(annotated.tags, image.tags)
    }
    XCTAssertEqual(search.titles, [LibraryPracticeImage.sun.rawValue])
    XCTAssertEqual(LibraryPracticeImage.results(for: "橙色，不要阶梯").titles, search.titles)
  }
}
