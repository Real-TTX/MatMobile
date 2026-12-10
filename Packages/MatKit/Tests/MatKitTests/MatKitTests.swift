import Foundation
import XCTest
@testable import MatKit

/// Answers the requests of a URLSession from a table (path → status, body); records what was asked.
final class StubProtocol: URLProtocol {
    struct Answer {
        let status: Int
        let body: String
    }

    nonisolated(unsafe) static var answers: [String: [Answer]] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            recorded.httpBody = data
        }

        Self.requests.append(recorded)
        let path = request.url?.path ?? ""
        // the answers of a path one after the other; the last one is given again and again
        var answer = Answer(status: 404, body: "{\"message\":\"Nicht gefunden.\"}")
        if var queue = Self.answers[path], !queue.isEmpty {
            answer = queue[0]
            if queue.count > 1 {
                queue.removeFirst()
                Self.answers[path] = queue
            }
        }

        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class MatServerTests: XCTestCase {
    func testAddressesAreNormalized() {
        XCTAssertEqual(MatServer.normalize("photo.example.com")?.absoluteString, "https://photo.example.com")
        XCTAssertEqual(MatServer.normalize("  http://10.0.0.5:4830/ ")?.absoluteString, "http://10.0.0.5:4830")
        XCTAssertEqual(MatServer.normalize("https://example.com/photos//")?.absoluteString, "https://example.com/photos")
        XCTAssertNil(MatServer.normalize(""))
        XCTAssertNil(MatServer.normalize("ftp://example.com"))
        XCTAssertNil(MatServer.normalize("photo example"))
        XCTAssertNil(MatServer.normalize("https://example.com/?a=1"))
        XCTAssertEqual(MatServer.display(URL(string: "https://photo.example.com")!), "photo.example.com")
    }

    func testPathsAndQueriesGoBelowTheBase() {
        let client = MatClient(baseURL: URL(string: "https://photo.example.com/api/apps/v1")!, token: "mpa_x")
        XCTAssertEqual(client.url("libraries/7/media", query: [URLQueryItem(name: "limit", value: "1000")]).absoluteString,
                       "https://photo.example.com/api/apps/v1/libraries/7/media?limit=1000")
        XCTAssertEqual(client.request("libraries").value(forHTTPHeaderField: "Authorization"), "Bearer mpa_x")
    }
}

final class MatClientTests: XCTestCase {
    override func setUp() {
        StubProtocol.answers = [:]
        StubProtocol.requests = []
    }

    func testErrorsCarryTheMessageOfTheApi() async {
        StubProtocol.answers["/api/apps/v1/libraries"] = [.init(status: 401, body: "{\"message\":\"Bitte melde dich an.\",\"field\":null}")]
        let client = MatClient(baseURL: URL(string: "https://x.test/api/apps/v1")!, token: "mpa_bad", session: StubProtocol.session())
        do {
            let _: [String] = try await client.get("libraries")
            XCTFail("401 must throw")
        } catch let error as MatAPIError {
            XCTAssertEqual(error.status, 401)
            XCTAssertEqual(error.message, "Bitte melde dich an.")
            XCTAssertTrue(error.needsSignIn)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testTheErrorsOfThePlatformGiveTheMessageAndTheField() {
        let whole = MatAPIError.from(status: 409, data: Data(#"{"errors": {"": "Es ist kein Speicherort eingerichtet."}}"#.utf8))
        XCTAssertEqual(whole.status, 409)
        XCTAssertEqual(whole.message, "Es ist kein Speicherort eingerichtet.")
        XCTAssertNil(whole.field)

        let field = MatAPIError.from(status: 400, data: Data(#"{"errors": {"tag": "There is no tag \"Steuer\"."}}"#.utf8))
        XCTAssertEqual(field.message, "There is no tag \"Steuer\".")
        XCTAssertEqual(field.field, "tag")

        // ASP.NET's problem details: a list of messages per field
        let list = MatAPIError.from(status: 400, data: Data(#"{"title": "x", "errors": {"Title": ["The title is required."]}}"#.utf8))
        XCTAssertEqual(list.message, "The title is required.")
        XCTAssertEqual(list.field, "Title")
    }

    func testAnErrorWithoutJsonTakesTheTextOfTheStatus() {
        let error = MatAPIError.from(status: 502, data: Data("<html>Bad gateway</html>".utf8))
        XCTAssertEqual(error.status, 502)
        XCTAssertFalse(error.message.isEmpty)
    }

    func testTheDeviceGetsItsTokenAfterWaiting() async throws {
        StubProtocol.answers["/api/apps/v1/device/start"] = [.init(status: 200, body: """
            {"deviceCode":"secret","userCode":"WXYZ-1234","verificationUrl":"https://x.test/Account/Apps/Link?code=WXYZ-1234","interval":5,"expiresIn":600}
            """)]
        StubProtocol.answers["/api/apps/v1/device/poll"] = [
            .init(status: 428, body: "{\"message\":\"Noch nicht bestätigt.\"}"),
            .init(status: 200, body: "{\"token\":\"mpa_abc\",\"accountName\":\"admin@example.com\"}"),
        ]
        let client = MatClient(baseURL: URL(string: "https://x.test/api/apps/v1")!, token: nil, session: StubProtocol.session())
        let start = try await DeviceSignIn.start(client, app: "matphoto-ios", deviceName: "iPhone von Anna")
        XCTAssertEqual(start.userCode, "WXYZ-1234")

        var slept = 0
        let token = try await DeviceSignIn.waitForToken(client, start: start) { _ in slept += 1 }
        XCTAssertEqual(token, DeviceToken(token: "mpa_abc", accountName: "admin@example.com"))
        XCTAssertEqual(slept, 2)

        let body = try XCTUnwrap(StubProtocol.requests.first?.httpBody)
        let sent = try JSONSerialization.jsonObject(with: body) as? [String: String]
        XCTAssertEqual(sent?["client"], "matphoto-ios")
        XCTAssertEqual(sent?["deviceName"], "iPhone von Anna")
        XCTAssertNil(StubProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"))
    }

    func testADeniedDeviceGetsTheError() async {
        StubProtocol.answers["/api/apps/v1/device/poll"] = [.init(status: 400, body: "{\"message\":\"Abgelehnt oder abgelaufen.\",\"field\":\"deviceCode\"}")]
        let client = MatClient(baseURL: URL(string: "https://x.test/api/apps/v1")!, token: nil, session: StubProtocol.session())
        do {
            _ = try await DeviceSignIn.poll(client, deviceCode: "secret")
            XCTFail("400 must throw")
        } catch let error as MatAPIError {
            XCTAssertEqual(error.field, "deviceCode")
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}

final class MultipartBodyTests: XCTestCase {
    func testFieldsComeFirstAndTheFileIsCopiedWhole() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let file = folder.appendingPathComponent("photo.bin")
        var bytes = Data(count: 3 << 20)
        bytes[0] = 0xFF
        bytes[bytes.count - 1] = 0xD9
        try bytes.write(to: file)

        let body = MultipartBody(boundary: "B0UNDARY")
        let output = folder.appendingPathComponent("body")
        let length = try body.write(fields: [("albumPath", "Kamerarolle/2026.12"), ("modified", "2026-12-07T10:00:00Z")], fileField: "file",
                                    fileName: "Grüße \"1\".HEIC", mimeType: "image/heic", file: file, to: output)

        let written = try Data(contentsOf: output)
        XCTAssertEqual(Int64(written.count), length)
        let text = String(decoding: written.prefix(400), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("--B0UNDARY\r\nContent-Disposition: form-data; name=\"albumPath\"\r\n\r\nKamerarolle/2026.12\r\n"))
        XCTAssertTrue(text.contains("filename=\"Gr__e _1_.HEIC\"; filename*=UTF-8''Gr%C3%BC%C3%9Fe%20%221%22.HEIC"))
        XCTAssertTrue(text.contains("Content-Type: image/heic\r\n\r\n"))
        XCTAssertTrue(String(decoding: written.suffix(16), as: UTF8.self).hasSuffix("\r\n--B0UNDARY--\r\n"))
        XCTAssertEqual(body.contentType, "multipart/form-data; boundary=B0UNDARY")

        let start = try XCTUnwrap(written.range(of: Data("image/heic\r\n\r\n".utf8))).upperBound
        XCTAssertEqual(written[start], 0xFF)
        XCTAssertEqual(written[start + bytes.count - 1], 0xD9)
    }
}
