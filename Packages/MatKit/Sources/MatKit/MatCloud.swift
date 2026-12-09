import Foundation

/// Moments as the Mat servers write them: ISO 8601 with an offset, fractions of a second of any length (.NET writes seven digits, which
/// `ISO8601DateFormatter` does not read).
public enum ISODate {
    /// Reads `2026-12-09T14:32:00+01:00`, `…00.1234567Z`, `…00Z`; nil for anything else.
    public static func parse(_ text: String) -> Date? {
        var value = text.trimmingCharacters(in: .whitespaces)
        guard value.count >= 19 else {
            return nil
        }

        // the fraction apart: up to milliseconds kept, the rest dropped
        var fraction = 0.0
        if let dot = value.firstIndex(of: "."), value.distance(from: value.startIndex, to: dot) == 19 {
            var end = value.index(after: dot)
            while end < value.endIndex, value[end].isNumber {
                end = value.index(after: end)
            }

            let digits = value[value.index(after: dot)..<end]
            fraction = Double("0." + digits) ?? 0
            value.removeSubrange(dot..<end)
        }

        if !value.hasSuffix("Z"), value.count == 19 {
            value += "Z"
        }

        guard let date = plain.date(from: value) else {
            return nil
        }

        return date.addingTimeInterval((fraction * 1000).rounded() / 1000)
    }

    /// `2026-12-09T13:32:00.123Z` (UTC, milliseconds).
    public static func format(_ date: Date) -> String {
        fractional.string(from: date)
    }

    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

// MARK: - the protocol (MatCloud `src/MatCloud.Contract`, docs/CONTRACT.md)

/// The started sign-in in the browser (`POST /api/v1/devices/link`): the code to show, the page to open, the secret to poll with.
public struct CloudLinkStart: Codable, Equatable, Sendable {
    public let code: String
    public let verificationUrl: String
    public let pollToken: String
    public let expiresInSeconds: Int
    public let intervalSeconds: Int

    public init(code: String, verificationUrl: String, pollToken: String, expiresInSeconds: Int, intervalSeconds: Int) {
        self.code = code
        self.verificationUrl = verificationUrl
        self.pollToken = pollToken
        self.expiresInSeconds = expiresInSeconds
        self.intervalSeconds = intervalSeconds
    }
}

/// The account and the device as the cloud knows them (`GET /api/v1/account`).
public struct CloudAccount: Codable, Equatable, Sendable {
    public let userName: String
    public let displayName: String
    public let deviceName: String
    public let app: String
    public let serverVersion: String

    public init(userName: String, displayName: String, deviceName: String, app: String, serverVersion: String) {
        self.userName = userName
        self.displayName = displayName
        self.deviceName = deviceName
        self.app = app
        self.serverVersion = serverVersion
    }
}

/// A confirmed sign-in: the token (shown once), the device and the account.
public struct CloudLogin: Codable, Equatable, Sendable {
    public let token: String
    public let deviceId: Int64
    public let account: CloudAccount

    public init(token: String, deviceId: Int64, account: CloudAccount) {
        self.token = token
        self.deviceId = deviceId
        self.account = account
    }
}

/// Where a sign-in in the browser stands (`DeviceLinkState`, enums as their names).
public enum CloudLinkState: String, Codable, Sendable {
    case pending = "Pending"
    case approved = "Approved"
    case denied = "Denied"
    case expired = "Expired"

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = CloudLinkState.allCases.first { $0.rawValue.caseInsensitiveCompare(text) == .orderedSame } ?? .pending
    }
}

extension CloudLinkState: CaseIterable {}

public struct CloudLinkPoll: Codable, Equatable, Sendable {
    public let state: CloudLinkState
    public let login: CloudLogin?

    public init(state: CloudLinkState, login: CloudLogin? = nil) {
        self.state = state
        self.login = login
    }
}

/// The sign-in in the browser ended without a token (the app says it in its language).
public enum CloudSignInError: Error, Equatable {
    case denied
    case expired
}

/// One item of the general sync: a collection ("tasks"), a key (one thing, a GUID), its data (text the app defines; nil for a tombstone), when it
/// was changed on a device (the last writer wins), and what the cloud sets: the device that wrote it and the revision.
public struct SyncItem: Codable, Equatable, Sendable {
    public var collection: String
    public var key: String
    public var data: String?
    public var contentHash: String?
    public var updatedAt: Date
    public var isDeleted: Bool
    public var source: String?
    public var revision: Int64

    public init(collection: String, key: String, data: String?, contentHash: String? = nil, updatedAt: Date, isDeleted: Bool = false,
                source: String? = nil, revision: Int64 = 0) {
        self.collection = collection
        self.key = key
        self.data = data
        self.contentHash = contentHash
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
        self.source = source
        self.revision = revision
    }

    enum CodingKeys: String, CodingKey {
        case collection, key, data, contentHash, updatedAt, isDeleted, source, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collection = try c.decode(String.self, forKey: .collection)
        key = try c.decode(String.self, forKey: .key)
        data = try c.decodeIfPresent(String.self, forKey: .data)
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash)
        let text = try c.decode(String.self, forKey: .updatedAt)
        guard let date = ISODate.parse(text) else {
            throw DecodingError.dataCorruptedError(forKey: .updatedAt, in: c, debugDescription: "not a moment: \(text)")
        }

        updatedAt = date
        isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        source = try c.decodeIfPresent(String.self, forKey: .source)
        revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
    }

    /// As the cloud's JSON: nulls left out.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(collection, forKey: .collection)
        try c.encode(key, forKey: .key)
        try c.encodeIfPresent(data, forKey: .data)
        try c.encodeIfPresent(contentHash, forKey: .contentHash)
        try c.encode(ISODate.format(updatedAt), forKey: .updatedAt)
        try c.encode(isDeleted, forKey: .isDeleted)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encode(revision, forKey: .revision)
    }
}

/// `GET /api/v1/sync/changes`: the changes above a revision, oldest first; ask again while `hasMore`.
public struct SyncChangeSet: Codable, Equatable, Sendable {
    public let items: [SyncItem]
    public let latest: Int64
    public let hasMore: Bool

    public init(items: [SyncItem], latest: Int64, hasMore: Bool) {
        self.items = items
        self.latest = latest
        self.hasMore = hasMore
    }
}

/// What the cloud did with one pushed item: applied (its revision), or a newer change was there and `current` is that item.
public struct SyncPushResult: Codable, Equatable, Sendable {
    public let collection: String
    public let key: String
    public let revision: Int64
    public let applied: Bool
    public let current: SyncItem?

    public init(collection: String, key: String, revision: Int64, applied: Bool, current: SyncItem? = nil) {
        self.collection = collection
        self.key = key
        self.revision = revision
        self.applied = applied
        self.current = current
    }
}

public struct SyncPushResponse: Codable, Equatable, Sendable {
    public let results: [SyncPushResult]
    public let latest: Int64

    public init(results: [SyncPushResult], latest: Int64) {
        self.results = results
        self.latest = latest
    }
}

public struct SyncWaitResult: Codable, Equatable, Sendable {
    public let latest: Int64

    public init(latest: Int64) {
        self.latest = latest
    }
}

/// The HTTP calls of MatCloud's protocol for an app without a module of its own: the sign-in in the browser (the device belongs to ONE app), the
/// account, and the general sync (changes, the long poll, push in batches). Every request carries `X-MatCloud-Protocol` and the user agent
/// (`ThixDo/0.1.0 (ios)`: the cloud shows the version with the device). Errors are `MatAPIError` (`{ message, field }`, German from the cloud);
/// 401 = the device was removed (the app signs out), 403 = the app is switched off.
public final class MatCloudClient: @unchecked Sendable {
    public static let protocolVersion = 1
    public static let protocolHeader = "X-MatCloud-Protocol"
    /// The most items one push or one change set carries (`SyncContract.MaxBatchSize`).
    public static let maxBatch = 200
    /// The longest data of one item (`SyncContract.MaxDataLength`, characters).
    public static let maxDataLength = 2_000_000
    /// A push is cut before its body reaches this (the cloud takes 32 MB).
    public static let maxPushBytes = 24 * 1024 * 1024
    /// The longest wait of a long poll (`CloudContract.MaxWaitSeconds`).
    public static let maxWaitSeconds = 30

    public let server: URL
    public let token: String?
    public let userAgent: String
    public let session: URLSession

    /// - Parameters:
    ///   - server: the address of the cloud (`https://cloud.thixapps.de`), without `/api`.
    ///   - userAgent: the app and its version (`ThixDo/0.1.0 (ios)`).
    public init(server: URL, token: String?, userAgent: String, session: URLSession = .shared) {
        self.server = server
        self.token = token
        self.userAgent = userAgent
        self.session = session
    }

    // MARK: sign-in

    struct LinkBody: Encodable {
        let deviceName: String
        let platform: String
        let appVersion: String
        let app: String
    }

    struct PollBody: Encodable {
        let pollToken: String
    }

    /// Starts the sign-in in the browser for `app` (an id MatCloud knows, e.g. `do`): show `code`, open `verificationUrl`, then `waitForLink`.
    public func startLink(app: String, deviceName: String, platform: String = "ios", appVersion: String) async throws -> CloudLinkStart {
        let name = String(deviceName.prefix(100))
        return try await send("api/v1/devices/link", method: "POST", body: LinkBody(deviceName: name, platform: platform, appVersion: appVersion, app: app))
    }

    public func pollLink(_ pollToken: String) async throws -> CloudLinkPoll {
        try await send("api/v1/devices/link/poll", method: "POST", body: PollBody(pollToken: pollToken))
    }

    /// Polls in the interval of the cloud until the person confirmed the code (the sign-in), refused it or it expired (`CloudSignInError`). A moment
    /// without a network is tried again; cancelling the task stops it.
    public func waitForLink(_ start: CloudLinkStart, sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) async throws -> CloudLogin {
        let deadline = Date().addingTimeInterval(TimeInterval(max(start.expiresInSeconds, 30)))
        let interval = UInt64(min(max(start.intervalSeconds, 1), 30)) * 1_000_000_000
        while Date() < deadline {
            try await sleep(interval)
            try Task.checkCancellation()
            let answer: CloudLinkPoll
            do {
                answer = try await pollLink(start.pollToken)
            } catch let error as URLError where error.code != .cancelled {
                continue
            }

            switch answer.state {
            case .approved:
                if let login = answer.login {
                    return login
                }
            case .denied:
                throw CloudSignInError.denied
            case .expired:
                throw CloudSignInError.expired
            case .pending:
                break
            }
        }

        throw CloudSignInError.expired
    }

    /// Ends the token of this device (204).
    public func logout() async throws {
        _ = try await raw("api/v1/devices/logout", method: "POST", json: nil, timeout: 30)
    }

    public func account() async throws -> CloudAccount {
        try await send("api/v1/account", method: "GET", body: Optional<String>.none)
    }

    // MARK: the general sync

    /// One change set above `since` (at most `limit`, ≤ 200).
    public func changes(since: Int64, limit: Int = maxBatch) async throws -> SyncChangeSet {
        try await send("api/v1/sync/changes", method: "GET", query: [URLQueryItem(name: "since", value: String(since)),
                                                                      URLQueryItem(name: "limit", value: String(min(limit, Self.maxBatch)))],
                       body: Optional<String>.none)
    }

    /// Every change above `since`, set after set while the cloud has more; answers the items and the latest revision.
    public func allChanges(since: Int64) async throws -> (items: [SyncItem], latest: Int64) {
        var items: [SyncItem] = []
        var cursor = since
        while true {
            let set = try await changes(since: cursor)
            items.append(contentsOf: set.items)
            // `latest` is the revision of the last item of the set (or `since` when it is empty)
            let next = max(cursor, set.items.last?.revision ?? set.latest, set.hasMore ? 0 : set.latest)
            guard set.hasMore, next > cursor else {
                return (items, next)
            }

            cursor = next
        }
    }

    /// The long poll: answers as soon as the app's data has a revision above `since` (or after `timeout` seconds, ≤ 30).
    public func wait(since: Int64, timeout: Int = 25) async throws -> Int64 {
        let seconds = min(max(timeout, 1), Self.maxWaitSeconds)
        let result: SyncWaitResult = try await send("api/v1/sync/wait", method: "GET",
                                                    query: [URLQueryItem(name: "since", value: String(since)), URLQueryItem(name: "timeout", value: String(seconds))],
                                                    body: Optional<String>.none, timeout: TimeInterval(seconds + 20))
        return result.latest
    }

    struct PushBody: Encodable {
        let items: [SyncItem]
    }

    /// Pushes items in batches the cloud takes (≤ 200 items, the body well under 32 MB); answers every result and the latest revision.
    /// An item whose data is longer than the cloud takes is not sent (its key is in `tooLong`).
    public func push(_ items: [SyncItem]) async throws -> (results: [SyncPushResult], latest: Int64, tooLong: [String]) {
        var results: [SyncPushResult] = []
        var latest: Int64 = 0
        var tooLong: [String] = []
        for batch in Self.batches(items, tooLong: &tooLong) {
            let response: SyncPushResponse = try await send("api/v1/sync/push", method: "POST", body: PushBody(items: batch), timeout: 300)
            results.append(contentsOf: response.results)
            latest = max(latest, response.latest)
        }

        return (results, latest, tooLong)
    }

    /// The batches of a push: at most `maxBatch` items and about `maxPushBytes`; items over `maxDataLength` are left out.
    public static func batches(_ items: [SyncItem], tooLong: inout [String]) -> [[SyncItem]] {
        var batches: [[SyncItem]] = []
        var current: [SyncItem] = []
        var bytes = 0
        for item in items {
            let length = item.data?.count ?? 0
            if length > maxDataLength {
                tooLong.append(item.key)
                continue
            }

            let size = (item.data?.utf8.count ?? 0) + item.key.utf8.count + 200
            if !current.isEmpty && (current.count >= maxBatch || bytes + size > maxPushBytes) {
                batches.append(current)
                current = []
                bytes = 0
            }

            current.append(item)
            bytes += size
        }

        if !current.isEmpty {
            batches.append(current)
        }

        return batches
    }

    // MARK: building blocks

    /// A request with the token, the protocol header and the user agent.
    public func request(_ path: String, method: String, query: [URLQueryItem] = [], json: Data?, timeout: TimeInterval = 30) -> URLRequest {
        var url = server
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }

        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query
            url = components.url ?? url
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(String(Self.protocolVersion), forHTTPHeaderField: Self.protocolHeader)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        if let json {
            request.httpBody = json
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        return request
    }

    func raw(_ path: String, method: String, query: [URLQueryItem] = [], json: Data?, timeout: TimeInterval) async throws -> Data {
        let (data, response) = try await session.data(for: request(path, method: method, query: query, json: json, timeout: timeout))
        guard let http = response as? HTTPURLResponse else {
            throw MatAPIError(status: 0, message: "No HTTP answer.")
        }

        guard (200..<300).contains(http.statusCode) else {
            throw MatAPIError.from(status: http.statusCode, data: data)
        }

        return data
    }

    func send<Body: Encodable, T: Decodable>(_ path: String, method: String, query: [URLQueryItem] = [], body: Body?, timeout: TimeInterval = 30) async throws -> T {
        let json = try body.map { try JSONEncoder().encode($0) }
        let data = try await raw(path, method: method, query: query, json: json, timeout: timeout)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
