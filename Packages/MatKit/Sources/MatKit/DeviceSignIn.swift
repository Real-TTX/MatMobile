import Foundation

/// What a device gets when it starts its sign-in: the secret code it polls with, the code the person sees and the page where they allow it.
public struct DeviceStart: Decodable, Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationUrl: String
    public let interval: Int
    public let expiresIn: Int

    public init(deviceCode: String, userCode: String, verificationUrl: String, interval: Int, expiresIn: Int) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationUrl = verificationUrl
        self.interval = interval
        self.expiresIn = expiresIn
    }
}

/// The token a device gets once the person allowed it.
public struct DeviceToken: Decodable, Equatable, Sendable {
    public let token: String
    public let accountName: String?
}

/// The sign-in of a device of the Mat apps (RFC 8628 in short, MatPhoto's `device/start` and `device/poll`): no password in the app – the person opens the
/// page, signs in there as always (also through MatIdentity) and allows the device; the device polls until it gets its token.
public enum DeviceSignIn {
    struct StartBody: Encodable {
        let client: String
        let deviceName: String
    }

    struct PollBody: Encodable {
        let deviceCode: String
    }

    public static func start(_ client: MatClient, app: String, deviceName: String) async throws -> DeviceStart {
        try await client.post("device/start", body: StartBody(client: app, deviceName: deviceName))
    }

    /// The token once the person allowed it, nil while they have not (428 or 202). Denied or expired: the error of the API (400).
    public static func poll(_ client: MatClient, deviceCode: String) async throws -> DeviceToken? {
        let request = client.request("device/poll", method: "POST", json: try MatClient.encoder.encode(PollBody(deviceCode: deviceCode)))
        let (data, response) = try await client.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MatAPIError(status: 0, message: "No HTTP answer.")
        }

        switch http.statusCode {
        case 200:
            return try MatClient.decoder.decode(DeviceToken.self, from: data)
        case 202, 428:
            return nil
        default:
            throw MatAPIError.from(status: http.statusCode, data: data)
        }
    }

    /// Polls in the interval of the server until the person allowed the device (the token), denied it or the code expired (an error). Cancelling the task stops it.
    public static func waitForToken(_ client: MatClient, start: DeviceStart, sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) async throws -> DeviceToken {
        let deadline = Date().addingTimeInterval(TimeInterval(max(start.expiresIn, 30)))
        let interval = UInt64(max(start.interval, 1)) * 1_000_000_000
        while Date() < deadline {
            try await sleep(interval)
            try Task.checkCancellation()
            do {
                if let token = try await poll(client, deviceCode: start.deviceCode) {
                    return token
                }
            } catch let error as URLError where error.code != .cancelled {
                // a moment without network (the person switched to Safari): try again in the next interval
                continue
            }
        }

        throw DeviceSignInError.expired
    }
}

/// The code ran out before the person allowed the device (the app says it in its language).
public enum DeviceSignInError: Error, Equatable {
    case expired
}
