import Foundation
import XCTest
@testable import MatKit

final class JSONValueTests: XCTestCase {
    func testUnknownFieldsAndBigNumbersSurvive() throws {
        let text = #"{"id":"7","revision":638712345678901234,"x":{"y":[1,2.5,null,true]},"name":"Grüße"}"#
        let value = try JSONValue.parse(text)
        XCTAssertEqual(value["revision"]?.int, 638712345678901234)
        XCTAssertEqual(value["x"]?["y"]?.array?.count, 4)
        XCTAssertEqual(value["x"]?["y"]?.array?[1].double, 2.5)
        XCTAssertEqual(value["id"]?.int, 7)
        let again = try JSONValue.parse(value.jsonText)
        XCTAssertEqual(again, value)
        XCTAssertTrue(value.jsonText.contains("638712345678901234"))
    }

    func testNullIsWritten() {
        let body: JSONValue = ["dueDate": nil, "priority": 2]
        XCTAssertEqual(body.jsonText, #"{"dueDate":null,"priority":2}"#)
    }
}

final class ISODateTests: XCTestCase {
    func testMomentsOfDotNetAreRead() throws {
        let a = try XCTUnwrap(ISODate.parse("2026-12-09T14:32:00+01:00"))
        let b = try XCTUnwrap(ISODate.parse("2026-12-09T13:32:00.1234567Z"))
        XCTAssertEqual(b.timeIntervalSince(a), 0.123, accuracy: 0.0005)
        XCTAssertNotNil(ISODate.parse("2026-12-09T13:32:00"))
        XCTAssertNil(ISODate.parse("gestern"))
        XCTAssertEqual(ISODate.parse(ISODate.format(b)), b)
    }
}

final class MatCloudClientTests: XCTestCase {
    override func setUp() {
        StubProtocol.answers = [:]
        StubProtocol.requests = []
    }

    private func client(token: String? = "tok") -> MatCloudClient {
        MatCloudClient(server: URL(string: "https://cloud.test")!, token: token, userAgent: "ThixDo/0.1.0 (ios)", session: StubProtocol.session())
    }

    func testTheSignInInTheBrowserForOneApp() async throws {
        StubProtocol.answers["/api/v1/devices/link"] = [.init(status: 200, body: """
            {"code":"ABCD-EFGH","verificationUrl":"https://cloud.test/Connect?code=ABCD-EFGH","pollToken":"p","expiresInSeconds":600,"intervalSeconds":2}
            """)]
        StubProtocol.answers["/api/v1/devices/link/poll"] = [
            .init(status: 200, body: #"{"state":"Pending"}"#),
            .init(status: 200, body: """
                {"state":"Approved","login":{"token":"t0k","deviceId":12,"account":{"userName":"anna","displayName":"Anna","deviceName":"iPhone","app":"do","serverVersion":"1.26.0"}}}
                """),
        ]
        let cloud = client(token: nil)
        let start = try await cloud.startLink(app: "do", deviceName: "iPhone", appVersion: "0.1.0")
        XCTAssertEqual(start.code, "ABCD-EFGH")
        let login = try await cloud.waitForLink(start) { _ in }
        XCTAssertEqual(login.token, "t0k")
        XCTAssertEqual(login.account.displayName, "Anna")

        let first = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(first.value(forHTTPHeaderField: "X-MatCloud-Protocol"), "1")
        XCTAssertEqual(first.value(forHTTPHeaderField: "User-Agent"), "ThixDo/0.1.0 (ios)")
        XCTAssertNil(first.value(forHTTPHeaderField: "Authorization"))
        let sent = try JSONSerialization.jsonObject(with: XCTUnwrap(first.httpBody)) as? [String: String]
        XCTAssertEqual(sent?["app"], "do")
        XCTAssertEqual(sent?["platform"], "ios")
    }

    func testARefusedSignIn() async throws {
        StubProtocol.answers["/api/v1/devices/link/poll"] = [.init(status: 200, body: #"{"state":"Denied"}"#)]
        let start = CloudLinkStart(code: "A", verificationUrl: "https://cloud.test/Connect", pollToken: "p", expiresInSeconds: 600, intervalSeconds: 2)
        do {
            _ = try await client(token: nil).waitForLink(start) { _ in }
            XCTFail("denied must throw")
        } catch let error as CloudSignInError {
            XCTAssertEqual(error, .denied)
        }
    }

    func testChangesAreReadWhileThereAreMore() async throws {
        StubProtocol.answers["/api/v1/sync/changes"] = [
            .init(status: 200, body: """
                {"items":[{"collection":"tasks","key":"a","data":"{}","updatedAt":"2026-12-09T10:00:00.1234567+00:00","isDeleted":false,"source":"PC","revision":5}],"latest":5,"hasMore":true}
                """),
            .init(status: 200, body: """
                {"items":[{"collection":"tasks","key":"b","updatedAt":"2026-12-09T10:00:01+00:00","isDeleted":true,"revision":9}],"latest":9,"hasMore":false}
                """),
        ]
        let (items, latest) = try await client().allChanges(since: 0)
        XCTAssertEqual(items.map(\.key), ["a", "b"])
        XCTAssertTrue(items[1].isDeleted)
        XCTAssertNil(items[1].data)
        XCTAssertEqual(latest, 9)
        XCTAssertEqual(StubProtocol.requests.last?.url?.query, "since=5&limit=200")
        XCTAssertEqual(StubProtocol.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    func testPushesGoInBatches() {
        let items = (0..<450).map { SyncItem(collection: "tasks", key: "k\($0)", data: "{}", updatedAt: Date()) }
            + [SyncItem(collection: "tasks", key: "huge", data: String(repeating: "x", count: MatCloudClient.maxDataLength + 1), updatedAt: Date())]
        var tooLong: [String] = []
        let batches = MatCloudClient.batches(items, tooLong: &tooLong)
        XCTAssertEqual(batches.map(\.count), [200, 200, 50])
        XCTAssertEqual(tooLong, ["huge"])
    }

    func testAPushThatLostCarriesTheWinner() async throws {
        StubProtocol.answers["/api/v1/sync/push"] = [.init(status: 200, body: """
            {"results":[{"collection":"tasks","key":"a","revision":7,"applied":false,"current":{"collection":"tasks","key":"a","data":"{\\"content\\":\\"neu\\"}","updatedAt":"2026-12-09T10:00:00Z","isDeleted":false,"revision":7}}],"latest":7}
            """)]
        let item = SyncItem(collection: "tasks", key: "a", data: "{\"content\":\"alt\"}", updatedAt: Date(timeIntervalSince1970: 0))
        let pushed = try await client().push([item])
        XCTAssertFalse(pushed.results[0].applied)
        XCTAssertEqual(pushed.results[0].current?.data, "{\"content\":\"neu\"}")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(StubProtocol.requests.last?.httpBody)) as? [String: Any]
        let sent = (body?["items"] as? [[String: Any]])?.first
        XCTAssertEqual(sent?["updatedAt"] as? String, "1970-01-01T00:00:00.000Z")
    }

    func testARemovedDeviceIs401() async {
        StubProtocol.answers["/api/v1/sync/wait"] = [.init(status: 401, body: #"{"message":"Anmeldung abgelehnt."}"#)]
        do {
            _ = try await client().wait(since: 3)
            XCTFail("401 must throw")
        } catch let error as MatAPIError {
            XCTAssertTrue(error.needsSignIn)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}
