import Foundation

/// An error of a Mat API: the status and the message for people (`{ "message", "field" }`), or what went wrong on the way.
public struct MatAPIError: Error, LocalizedError, Equatable, Sendable {
    public let status: Int
    public let message: String
    public let field: String?

    public init(status: Int, message: String, field: String? = nil) {
        self.status = status
        self.message = message
        self.field = field
    }

    public var errorDescription: String? { message }

    /// The token is not valid (any more): the person has to connect the app again.
    public var needsSignIn: Bool { status == 401 }

    /// Reads the error a Mat API answers with; the text of the status when the body is no such JSON.
    public static func from(status: Int, data: Data) -> MatAPIError {
        struct Body: Decodable {
            let message: String?
            let field: String?
        }

        if let body = try? JSONDecoder().decode(Body.self, from: data), let message = body.message, !message.isEmpty {
            return MatAPIError(status: status, message: message, field: body.field)
        }

        // the form of the platform (MatPaper): `{"errors": {"<field>": "<message>"}}` – the field `""` is the request as a whole; the first one counts
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let errors = object["errors"] as? [String: Any] {
            let entries = errors.compactMap { key, value -> (String, String)? in
                let text = (value as? String) ?? (value as? [String])?.first
                return text.map { (key, $0) }
            }
            .filter { !$0.1.isEmpty }
            .sorted { $0.0 < $1.0 }
            if let (field, message) = entries.first {
                return MatAPIError(status: status, message: message, field: field.isEmpty ? nil : field)
            }
        }

        return MatAPIError(status: status, message: HTTPURLResponse.localizedString(forStatusCode: status).capitalized)
    }
}

/// The HTTP client of a Mat API: a base address (e.g. `https://photo.example.com/api/apps/v1`) and the bearer token of the device.
public final class MatClient: @unchecked Sendable {
    public let baseURL: URL
    public let token: String?
    public let session: URLSession

    public static let decoder = JSONDecoder()
    public static let encoder = JSONEncoder()

    public init(baseURL: URL, token: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    /// The address of a path below the base (`libraries/7/media`), with its query.
    public func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var url = baseURL
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }

        guard !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }

        components.queryItems = query
        return components.url ?? url
    }

    /// A request with the token (and JSON when there is a body).
    public func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
        authorize(&request)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let json {
            request.httpBody = json
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        return request
    }

    /// Puts the token into a request made elsewhere (pictures, videos, uploads).
    public func authorize(_ request: inout URLRequest) {
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    /// The headers a player needs for an address of the API.
    public var authorizationHeaders: [String: String] {
        token.map { ["Authorization": "Bearer \($0)"] } ?? [:]
    }

    /// Sends a request; a status other than 2xx throws the error of the API.
    @discardableResult
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MatAPIError(status: 0, message: "No HTTP answer.")
        }

        guard (200..<300).contains(http.statusCode) else {
            throw MatAPIError.from(status: http.statusCode, data: data)
        }

        return (data, http)
    }

    public func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type = T.self) async throws -> T {
        let (data, _) = try await send(request(path, query: query))
        return try Self.decoder.decode(T.self, from: data)
    }

    public func post<Body: Encodable, T: Decodable>(_ path: String, body: Body, as type: T.Type = T.self) async throws -> T {
        let (data, _) = try await send(request(path, method: "POST", json: try Self.encoder.encode(body)))
        return try Self.decoder.decode(T.self, from: data)
    }

    public func put<Body: Encodable, T: Decodable>(_ path: String, body: Body, as type: T.Type = T.self) async throws -> T {
        let (data, _) = try await send(request(path, method: "PUT", json: try Self.encoder.encode(body)))
        return try Self.decoder.decode(T.self, from: data)
    }

    /// A request whose answer only counts by its status (`POST …/trash`, `DELETE …`): what it says is not read.
    public func call<Body: Encodable>(_ path: String, method: String, body: Body) async throws {
        try await send(request(path, method: method, json: try Self.encoder.encode(body)))
    }

    public func delete(_ path: String) async throws {
        try await send(request(path, method: "DELETE"))
    }
}
