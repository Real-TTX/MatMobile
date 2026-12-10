import Foundation
import MatKit

/// What the app keeps in its app group (settings, the connections) and its keychain group (tokens).
enum AppGroup {
    static let identifier = "group.info.schmoldt.matdo"
    static let keychainService = "info.schmoldt.matdo"

    static var defaults: UserDefaults { UserDefaults(suiteName: identifier) ?? .standard }

    static var keychain: KeychainStore { KeychainStore(service: keychainService, accessGroup: identifier) }

    /// The app group's folder (shared with the widgets); nil when the build has no app group, then the app's own folders stand in.
    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// Application Support in the app group (`Library/Application Support`), else the app's own.
    static var applicationSupport: URL {
        container.map { $0.appendingPathComponent("Library/Application Support", isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
}

/// A place a list of tasks lives: **ThixCloud** (MatCloud's general sync, app id `do`, one list per cloud account), a **MatDo** server (its app API) or
/// **this iPhone** (`local`: the records of FORMAT.md kept only on the device – no account, no token, no network).
/// The token of the device sign-in is in the keychain, never in this record (nor in anything that syncs).
struct Connection: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case matcloud
        case matdo
        /// Only on this iPhone: the same records as a ThixCloud list, never synced.
        case local

        /// The symbol of the kind (the list switcher, the settings).
        var symbol: String {
            switch self {
            case .matcloud: return "icloud"
            case .matdo: return "server.rack"
            case .local: return "iphone"
            }
        }
    }

    let id: String
    var kind: Kind
    /// What the person calls it ("Privat", "Firma").
    var name: String
    /// The address of the cloud or the MatDo (`https://cloud.thixapps.de`, `https://do.example.com`).
    var server: String
    /// Who allowed the device (the account's name as the server said it).
    var accountName: String?

    var serverURL: URL? { URL(string: server) }

    var detail: String {
        if kind == .local {
            return String(localized: "On this iPhone")
        }

        return serverURL.map(MatServer.display) ?? server
    }

    var isLocal: Bool { kind == .local }

    /// A new list on this iPhone.
    static func local(name: String) -> Connection {
        Connection(id: Format.newID(), kind: .local, name: name, server: "", accountName: nil)
    }

    /// MatCloud's app id of the task family (MatDo, ThixDo on the desktop): the cloud data of the lists.
    static let cloudApp = "do"
    /// The client MatDo shows under *Verbundene Apps*.
    static let matdoClient = "matdo-ios"
    /// The cloud a new ThixCloud list is in unless the person types another one.
    static let defaultCloud = "https://cloud.thixapps.de"
}

/// The connections, in the app group's defaults; the tokens in the keychain (`token.<id>`).
enum Connections {
    private static let key = "connections"
    private static let currentKey = "connections.current"

    static func all() -> [Connection] {
        #if DEBUG
        if let memory {
            return memory
        }

        return withTestConnections(stored())
        #else
        return stored()
        #endif
    }

    private static func stored() -> [Connection] {
        #if DEBUG
        if let memory { return memory }
        #endif
        guard let data = AppGroup.defaults.data(forKey: key), let list = try? JSONDecoder().decode([Connection].self, from: data) else {
            return []
        }

        return list
    }

    static func save(_ list: [Connection]) {
        #if DEBUG
        if memory != nil {
            memory = list
            return
        }
        #endif
        if let data = try? JSONEncoder().encode(list) {
            AppGroup.defaults.set(data, forKey: key)
        }
    }

    static func put(_ connection: Connection) {
        var list = stored()
        if let index = list.firstIndex(where: { $0.id == connection.id }) {
            list[index] = connection
        } else {
            list.append(connection)
        }

        save(list)
    }

    static func remove(_ id: String) {
        save(stored().filter { $0.id != id })
        AppGroup.keychain.delete(tokenKey(id))
        if currentID == id {
            currentID = nil
        }
    }

    /// The list shown.
    static var currentID: String? {
        get { AppGroup.defaults.string(forKey: currentKey) }
        set { AppGroup.defaults.set(newValue, forKey: currentKey) }
    }

    private static func tokenKey(_ id: String) -> String { "token.\(id)" }

    static func setToken(_ token: String, for id: String) {
        AppGroup.keychain.write(token, account: tokenKey(id))
    }

    static func token(for id: String) -> String? {
        #if DEBUG
        if let test = testTokens[id] { return test }
        #endif
        return AppGroup.keychain.read(tokenKey(id))
    }

    /// The token is gone (the server said 401): the connection stays, signed out, until the person signs in again.
    static func signOut(_ id: String) {
        AppGroup.keychain.delete(tokenKey(id))
        #if DEBUG
        testTokens.removeValue(forKey: id)
        #endif
    }

    /// A name for a new connection: the host of the server (`do.example.com`), "ThixCloud" for the cloud.
    static func suggestedName(kind: Connection.Kind, server: URL) -> String {
        if kind == .matcloud && server.absoluteString == Connection.defaultCloud {
            return "ThixCloud"
        }

        return server.host() ?? MatServer.display(server)
    }

    /// The session of a connection: the network – or, in DEBUG builds, the demo cloud in memory.
    static func session(for connection: Connection) -> URLSession {
        #if DEBUG
        if connection.id == demoID {
            return DemoCloud.shared.session
        }
        #endif
        return URLSession.shared
    }

    /// This device as the lists name it (`updatedBy`, the cloud's device name).
    static var deviceName: String {
        AppGroup.defaults.string(forKey: "device.name") ?? "iPhone"
    }

    static func setDeviceName(_ name: String) {
        AppGroup.defaults.set(name, forKey: "device.name")
    }

    // MARK: - tests

    #if DEBUG
    static let testMatDoID = "test-matdo"
    static let testCloudID = "test-cloud"
    static let demoID = "demo-cloud"

    nonisolated(unsafe) private static var testTokens: [String: String] = [:]
    /// `MATDO_RESET=1`: the app starts as if nothing were connected and keeps what is added only in memory (the first start of the tour, every run).
    nonisolated(unsafe) private static var memory: [Connection]? = ProcessInfo.processInfo.environment["MATDO_RESET"] == "1" ? [] : nil

    /// Tests and screenshots start connected: `MATDO_SERVER` + `MATDO_TOKEN` (a test MatDo), `MATDO_CLOUD_SERVER` + `MATDO_CLOUD_TOKEN`
    /// (a test MatCloud), `MATDO_DEMO=1` a ThixCloud list in memory with sample tasks (the cloud is the app's own `DemoCloud`). With `MATDO_KEEP=1`
    /// they are saved, so the app stays connected when started from the home screen. Tokens are never printed.
    private static func withTestConnections(_ stored: [Connection]) -> [Connection] {
        let environment = ProcessInfo.processInfo.environment
        let keep = environment["MATDO_KEEP"] == "1"
        var list = stored
        func add(_ connection: Connection, token: String) {
            list.removeAll { $0.id == connection.id }
            list.append(connection)
            testTokens[connection.id] = token
            if keep {
                setToken(token, for: connection.id)
                save(list)
            }
        }

        if environment["MATDO_DEMO"] == "1" {
            add(Connection(id: demoID, kind: .matcloud, name: environment["MATDO_DEMO_NAME"] ?? "Privat", server: DemoCloud.server.absoluteString,
                           accountName: "Anna"), token: "demo")
        }

        if let text = environment["MATDO_SERVER"], let server = MatServer.normalize(text), let token = environment["MATDO_TOKEN"], !token.isEmpty {
            add(Connection(id: testMatDoID, kind: .matdo, name: environment["MATDO_NAME"] ?? "Firma", server: server.absoluteString,
                           accountName: "admin@example.com"), token: token)
        }

        if let text = environment["MATDO_CLOUD_SERVER"], let server = MatServer.normalize(text), let token = environment["MATDO_CLOUD_TOKEN"], !token.isEmpty {
            add(Connection(id: testCloudID, kind: .matcloud, name: "ThixCloud", server: server.absoluteString, accountName: nil), token: token)
        }

        if let shown = environment["MATDO_SHOW"], list.contains(where: { $0.id == shown }) {
            currentID = shown
        }

        return list
    }
    #endif
}
