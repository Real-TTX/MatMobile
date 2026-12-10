import MatKit
import XCTest
@testable import MatDo

/// The same calls against a real test MatDo (`MATDO_SERVER` + `MATDO_TOKEN`, a token of the device sign-in of the test account; build.sh
/// hands both to the tests). Skipped without them. Writes a task and removes it again.
@MainActor
final class LiveMatDoTests: XCTestCase {
    func testAQuickAddCheckedOffTakenBackCommentedAndDeleted() async throws {
        let environment = ProcessInfo.processInfo.environment
        // XCTUnwrap would make the skip a failure: skip first
        guard let server = environment["MATDO_SERVER"].flatMap({ $0.isEmpty ? nil : MatServer.normalize($0) }) else {
            throw XCTSkip("no test MatDo")
        }

        let token = environment["MATDO_TOKEN"] ?? ""
        try XCTSkipIf(token.isEmpty, "no token of the test MatDo")

        let connection = Connection(id: "live-matdo", kind: .matdo, name: "Test", server: server.absoluteString, accountName: nil)
        let store = ListStore(connection: connection, session: .shared, folder: nil, token: { token })
        await store.sync()
        XCTAssertEqual(store.state, .ok)
        XCTAssertNotNil(store.data.inbox)
        XCTAssertNotNil(store.me)

        let marker = "MatDo-Test \(Int(Date().timeIntervalSince1970))"
        store.quickAdd("\(marker) morgen um 9 Uhr p2")
        await store.sync()
        let task = try XCTUnwrap(store.data.tasks.values.first { $0.content == marker })
        XCTAssertFalse(PendingOp.isLocal(task.id))
        XCTAssertEqual(task.priority, 2)
        XCTAssertEqual(task.dueTime, LocalTime(9, 0))
        XCTAssertEqual(task.fields["source"], "Mobile")

        store.update(task.id, ["description": "aus dem Test", "priority": 1])
        store.addComment(task.id, text: "Ein Kommentar")
        store.complete(task.id)
        await store.sync()
        XCTAssertEqual(store.pending, 0)
        XCTAssertNil(store.message)
        let done = try XCTUnwrap(store.data.tasks[task.id])
        XCTAssertTrue(done.isCompleted)
        XCTAssertEqual(done.priority, 1)
        XCTAssertEqual(done.comments.map(\.text), ["Ein Kommentar"])

        store.reopen(task.id)
        await store.sync()
        XCTAssertFalse(store.data.tasks[task.id]?.isCompleted ?? true)

        store.delete(task.id)
        await store.sync()
        XCTAssertNil(store.data.tasks[task.id])
        XCTAssertEqual(store.state, .ok)
        XCTAssertEqual(store.pending, 0)
    }
}
