import MatKit
import XCTest
@testable import MatDo

/// The view of a page ("Ansicht"): kept as a short text, the order it gives, the check-offs of a day.
final class ViewOptionsTests: XCTestCase {
    func testTheViewIsKeptAsAShortText() {
        let view = ViewOptions(sort: .priority, descending: true, showCompleted: true)
        XCTAssertEqual(view.rawValue, "priority|1|1")
        XCTAssertEqual(ViewOptions(rawValue: view.rawValue), view)
        XCTAssertNil(ViewOptions(rawValue: "unknown|0|0"), "an order of a newer app falls back to the page's default")
        XCTAssertTrue(view.differs(from: ViewOptions(sort: .due)))
        XCTAssertFalse(ViewOptions(sort: .due).differs(from: ViewOptions(sort: .due)))
    }

    func testTheOrderChosen() {
        var low = DoTask.new(content: "B", projectId: "inbox", by: "t")
        low.priority = 4
        var high = DoTask.new(content: "A", projectId: "inbox", by: "t")
        high.priority = 1
        XCTAssertEqual(ViewOptions(sort: .priority).sorted([low, high]).map(\.content), ["A", "B"])
        XCTAssertEqual(ViewOptions(sort: .priority, descending: true).sorted([low, high]).map(\.content), ["B", "A"])
        XCTAssertEqual(ViewOptions(sort: .name).sorted([low, high]).map(\.content), ["A", "B"])
    }

    func testACheckOffBelongsToTheDayItWasMade() {
        let at = Date()
        let completion = DoCompletion(fields: ["id": "c1", "at": .string(ISODate.format(at))])
        XCTAssertTrue(completion.isOn(LocalDate(at)))
        XCTAssertFalse(completion.isOn(LocalDate(at).adding(days: -1)))
        XCTAssertFalse(DoCompletion(fields: ["id": "c2"]).isOn(LocalDate(at)))
    }
}
