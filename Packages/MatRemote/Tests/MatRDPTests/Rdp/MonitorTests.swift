import XCTest
@testable import MatRDP

// Matgate tests/unit/Rdp.Tests/MonitorTests.cs.
//
// A desktop over several monitors (MS-RDPBCGR 2.2.1.3.6): the core block asks for the rectangle around them, the monitor block lists each with
// its edges, relative to the primary one at 0,0.
final class MonitorTests: XCTestCase {
    func testTwoMonitorsSideBySideWithThePrimaryOnTheRight() {
        var options = RdpOptions(host: "server")
        options.width = 1280
        options.height = 800
        options.monitors = [RdpMonitor(left: 0, top: 0, width: 1920, height: 1080, primary: false),
                            RdpMonitor(left: 1920, top: 0, width: 2560, height: 1440, primary: true)]
        let data = RdpClient(options: options, handler: nil).clientData()

        // Core block: 1920 + 2560 wide, 1440 high.
        XCTAssertEqual(ColourDepthTests.u16(data, 0), 0xC001)
        XCTAssertEqual(ColourDepthTests.u16(data, 8), 4480)
        XCTAssertEqual(ColourDepthTests.u16(data, 10), 1440)

        let at = Self.block(data, 0xC005)
        XCTAssertEqual(Int(ColourDepthTests.u16(data, at + 2)), 12 + 2 * 20)
        XCTAssertEqual(ColourDepthTests.u32(data, at + 8), 2)
        func monitor(_ index: Int) -> [Int] {
            (0..<5).map { Int(Int32(bitPattern: ColourDepthTests.u32(data, at + 12 + index * 20 + $0 * 4))) }
        }
        XCTAssertEqual(monitor(0), [-1920, 0, -1, 1079, 0])
        XCTAssertEqual(monitor(1), [0, 0, 2559, 1439, 1])
    }

    func testOneMonitorIsNoMonitorBlock() {
        var options = RdpOptions(host: "server")
        options.width = 1280
        options.height = 800
        options.monitors = [RdpMonitor(left: 0, top: 0, width: 1920, height: 1080, primary: true)]
        let data = RdpClient(options: options, handler: nil).clientData()
        XCTAssertEqual(ColourDepthTests.u16(data, 8), 1280)
        XCTAssertEqual(Self.block(data, 0xC005), -1)
    }

    static func block(_ data: [UInt8], _ type: UInt16) -> Int {
        var at = 0
        while at + 4 <= data.count {
            if ColourDepthTests.u16(data, at) == type {
                return at
            }

            at += Int(ColourDepthTests.u16(data, at + 2))
        }

        return -1
    }
}
