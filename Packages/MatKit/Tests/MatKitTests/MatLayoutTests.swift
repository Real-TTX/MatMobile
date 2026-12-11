import XCTest
@testable import MatKit

final class MatLayoutTests: XCTestCase {
    func testAFormKeepsTheWidthOfAPageOnAWideScreenOnly() {
        // an iPhone, a third of the iPad: the system's margins
        XCTAssertNil(MatLayout.margin(for: 440))
        XCTAssertNil(MatLayout.margin(for: 700))
        // the detail of an iPad held upright and across
        XCTAssertEqual(MatLayout.margin(for: 834), 77)
        XCTAssertEqual(MatLayout.margin(for: 1194), 257)
        XCTAssertEqual(MatLayout.margin(for: 1000, readable: 500), 250)
    }

    func testAGridGetsMoreColumnsNotLargerTiles() {
        XCTAssertEqual(MatLayout.columns(4, width: 393), 4)
        XCTAssertEqual(MatLayout.columns(4, width: 440), 4)
        XCTAssertEqual(MatLayout.columns(4, width: 834), 8)
        XCTAssertEqual(MatLayout.columns(4, width: 1194), 11)
        XCTAssertEqual(MatLayout.columns(3, width: 1194), 8)
        XCTAssertEqual(MatLayout.columns(6, width: 1194), 16)
    }
}
