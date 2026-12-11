import Foundation
import MatKit

/// What a Matgate answers at `/health`.
struct MatgateHealth: Decodable, Equatable, Sendable {
    var status: String?
    var app: String?
    var version: String?
}

/// `GET /app/api/me`: the person and this device.
struct MatgateMe: Decodable, Equatable, Sendable {
    struct User: Decodable, Equatable, Sendable {
        var id: String
        var userName: String
        var displayName: String

        init(id: String, userName: String, displayName: String) {
            self.id = id
            self.userName = userName
            self.displayName = displayName
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
            userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? ""
            displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        }

        enum CodingKeys: String, CodingKey { case id, userName, displayName }
    }

    var user: User
    var deviceId: String?
    var deviceName: String?
    var version: String?
}

/// Why a Matgate could not be used; the texts in the app's language.
enum MatgateError: LocalizedError, Equatable {
    /// No Matgate answers at this address (`/health` is not Matgate's).
    case notMatgate
    /// The token is not valid any more (401): the account is signed out here.
    case signedOut
    /// Not reachable (no network, the address is wrong, a timeout).
    case unreachable
    /// Another answer of Matgate.
    case server(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .notMatgate: return String(localized: "There is no Matgate at this address.")
        case .signedOut: return String(localized: "This device is no longer signed in at this Matgate – please sign in again.")
        case .unreachable: return String(localized: "The Matgate cannot be reached.")
        case .server(_, let message): return message
        }
    }
}

/// What `GET library` brought: nothing new (304 – the copy stays), or the library with the bytes as they came (kept as the copy).
enum MatgateLibraryAnswer: Equatable, Sendable {
    case notModified
    case changed(MatgateLibrary, Data)
}

/// Matgate's app API (Matgate `Web/EndpointMapping.App.cs`, `.AppDevice.cs`) through MatKit's `MatClient` on `<server>/app/api`: the check of the
/// address (`/health`), the device sign-in (client `matgate-ios`, the code allowed on Matgate's page `/app/device`), `me`, the library with its
/// revision as the ETag (`If-None-Match` → 304), `logout`. Every 401 is `MatgateError.signedOut`. The session itself (`screen/{id}`) is MatgateScreen's.
struct MatgateAPI: Sendable {
    /// The name Matgate knows the app by (`AppClients.Allowed["matgate-ios"] = "MatGate"`).
    static let clientName = "matgate-ios"

    let server: URL
    let token: String?
    let session: URLSession

    init(server: URL, token: String?, session: URLSession = MatgateAPI.session) {
        self.server = server
        self.token = token
        self.session = session
    }

    /// Without a cache of its own: the ETag of the library is the app's (a cache would turn Matgate's 304 into a 200 with old bytes).
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    /// `https://gate.example.com` → `https://gate.example.com/app/api`
    static func apiBase(_ server: URL) -> URL {
        server.appendingPathComponent("app").appendingPathComponent("api")
    }

    var client: MatClient { MatClient(baseURL: Self.apiBase(server), token: token, session: session) }

    /// `GET <server>/health`: a Matgate answers `app: "matgate"` (and its version).
    func health() async throws -> MatgateHealth {
        var request = URLRequest(url: server.appendingPathComponent("health"))
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw MatgateError.unreachable
        }

        guard let http = response as? HTTPURLResponse else {
            throw MatgateError.unreachable
        }

        // a 5xx is the address's server or its proxy in trouble (a Matgate restarting behind a proxy answers 502/503) – not reachable now, as
        // ThixGate's CheckAsync says for any failed answer; only an answer that is not Matgate's says "no Matgate here"
        if http.statusCode >= 500 {
            throw MatgateError.unreachable
        }

        guard (200..<300).contains(http.statusCode),
              let health = try? JSONDecoder().decode(MatgateHealth.self, from: data), health.app == "matgate" else {
            throw MatgateError.notMatgate
        }

        return health
    }

    /// The start of the device sign-in: the code the person sees and the page where they allow it.
    func startSignIn(deviceName: String) async throws -> DeviceStart {
        try await mapped { try await DeviceSignIn.start(client, app: Self.clientName, deviceName: deviceName) }
    }

    /// Polls until the person allowed (the token), denied or the code ran out.
    func waitForToken(_ start: DeviceStart) async throws -> DeviceToken {
        try await DeviceSignIn.waitForToken(client, start: start)
    }

    func me() async throws -> MatgateMe {
        try await mapped { try await client.get("me") }
    }

    /// The library; with the revision of the copy the answer is 304 while nothing changed.
    func library(revision: String?) async throws -> MatgateLibraryAnswer {
        var request = client.request("library")
        if let revision, !revision.isEmpty {
            request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-None-Match")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw MatgateError.unreachable
        }

        guard let http = response as? HTTPURLResponse else {
            throw MatgateError.unreachable
        }

        switch http.statusCode {
        case 304:
            return .notModified
        case 401:
            throw MatgateError.signedOut
        case 200..<300:
            do {
                return .changed(try JSONDecoder().decode(MatgateLibrary.self, from: data), data)
            } catch {
                throw MatgateError.server(status: http.statusCode, message: String(localized: "Matgate sent a library the app cannot read."))
            }
        default:
            let error = MatAPIError.from(status: http.statusCode, data: data)
            throw MatgateError.server(status: error.status, message: error.message)
        }
    }

    /// Signs this device out at Matgate (its device goes there too).
    func logout() async throws {
        _ = try await mapped { try await client.send(client.request("logout", method: "POST")) }
    }

    private func mapped<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as MatAPIError where error.status == 401 {
            throw MatgateError.signedOut
        } catch let error as MatAPIError {
            throw MatgateError.server(status: error.status, message: error.message)
        } catch let error as URLError where error.code != .cancelled {
            throw MatgateError.unreachable
        }
    }
}
