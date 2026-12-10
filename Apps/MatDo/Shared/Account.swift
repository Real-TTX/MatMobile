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

/// A list of tasks: **on this iPhone** (`local`: the records of FORMAT.md on the device – no account needed) and, if the person switches it on, synced
/// with **ThixCloud** (MatCloud's general sync, app id `do`: the account's one cloud list, the same as ThixDo's on the desktop – like a folder there that
/// MatCloud mirrors) – or a **MatDo** server (`matdo`: the server is the truth, the app keeps a copy and a queue).
/// The token of a sign-in is in the keychain, never in this record (nor in anything that syncs).
struct Connection: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// On this iPhone, optionally synced with ThixCloud (`server` = the cloud, empty = not synced).
        case local
        /// A MatDo server.
        case matdo
    }

    let id: String
    var kind: Kind
    /// What the person calls it ("Mein iPhone", "Firma").
    var name: String
    /// The MatDo (`https://do.example.com`) – or the cloud a list on this iPhone syncs with (`https://cloud.thixapps.de`); empty: not synced.
    var server: String
    /// Who allowed the device (the account's name as the server said it).
    var accountName: String?
    /// Read from a connection of kind `matcloud` (before ThixCloud became the sync of a list on this iPhone): its snapshot moves (`Connections`).
    private(set) var wasCloudList = false

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, server, accountName
    }

    init(id: String, kind: Kind, name: String, server: String, accountName: String?) {
        self.id = id
        self.kind = kind
        self.name = name
        self.server = server
        self.accountName = accountName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        accountName = try c.decodeIfPresent(String.self, forKey: .accountName)
        let raw = try c.decode(String.self, forKey: .kind)
        if raw == "matcloud" {
            // a ThixCloud list of 0.1: a list on this iPhone with the sync on (its token stays `token.<id>`)
            kind = .local
            wasCloudList = true
        } else {
            kind = Kind(rawValue: raw) ?? .local
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encode(server, forKey: .server)
        try c.encodeIfPresent(accountName, forKey: .accountName)
    }

    static func == (a: Connection, b: Connection) -> Bool {
        a.id == b.id && a.kind == b.kind && a.name == b.name && a.server == b.server && a.accountName == b.accountName
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var serverURL: URL? { server.isEmpty ? nil : URL(string: server) }

    var isLocal: Bool { kind == .local }
    /// A list on this iPhone that syncs with ThixCloud.
    var syncsWithCloud: Bool { kind == .local && !server.isEmpty }

    /// The symbol of the list (the list switcher, the settings).
    var symbol: String {
        kind == .matdo ? "server.rack" : syncsWithCloud ? "icloud" : "iphone"
    }

    /// Where it is: "On this iPhone", "ThixCloud · Anna", the address of the MatDo.
    var detail: String {
        if kind == .local {
            guard syncsWithCloud else { return String(localized: "On this iPhone") }
            let cloud = server == Connection.defaultCloud ? "ThixCloud" : "ThixCloud (\(serverURL.map(MatServer.display) ?? server))"
            return accountName.map { "\(cloud) · \($0)" } ?? cloud
        }

        return serverURL.map(MatServer.display) ?? server
    }

    /// A new list on this iPhone (not synced).
    static func local(name: String) -> Connection {
        Connection(id: Format.newID(), kind: .local, name: name, server: "", accountName: nil)
    }

    /// The same account of the same cloud (one cloud list per account: FORMAT.md).
    func isSameCloudAccount(server: URL, accountName: String) -> Bool {
        syncsWithCloud && serverURL == server && (self.accountName ?? "") == accountName
    }

    /// MatCloud's app id of the task family (MatDo, ThixDo on the desktop): the cloud data of the lists.
    static let cloudApp = "do"
    /// The client MatDo shows under *Verbundene Apps*.
    static let matdoClient = "matdo-ios"
    /// The cloud a list syncs with unless the person types another one.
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

        if list.contains(where: \.wasCloudList) {
            // 0.1 had ThixCloud lists of their own: now lists on this iPhone with the sync on – their snapshot (records, revision, bases, changes
            // waiting) moves into the folder of the lists on this iPhone, so nothing is read twice
            for connection in list where connection.wasCloudList {
                ListStore.moveSnapshot(of: connection.id, from: ListStore.defaultFolder, to: ListStore.localFolder)
            }

            save(list)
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
    static func suggestedName(cloud: Bool, server: URL) -> String {
        if cloud && server.absoluteString == Connection.defaultCloud {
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
    nonisolated(unsafe) private static var demoFresh = false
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
            if !demoFresh {
                // the demo cloud is seeded anew (new ids) every start: the copy on this iPhone of an earlier start goes, else the tasks double and
                // what a test deleted or moved stays so for the next one
                demoFresh = true
                try? FileManager.default.removeItem(at: ListStore.localFolder.appendingPathComponent(ListStore.fileName(demoID)))
            }

            add(Connection(id: demoID, kind: .local, name: environment["MATDO_DEMO_NAME"] ?? "Privat", server: DemoCloud.server.absoluteString,
                           accountName: "Anna"), token: "demo")
        }

        if let text = environment["MATDO_SERVER"], let server = MatServer.normalize(text), let token = environment["MATDO_TOKEN"], !token.isEmpty {
            add(Connection(id: testMatDoID, kind: .matdo, name: environment["MATDO_NAME"] ?? "Firma", server: server.absoluteString,
                           accountName: "admin@example.com"), token: token)
        }

        if let text = environment["MATDO_CLOUD_SERVER"], let server = MatServer.normalize(text), let token = environment["MATDO_CLOUD_TOKEN"], !token.isEmpty {
            add(Connection(id: testCloudID, kind: .local, name: "ThixCloud", server: server.absoluteString, accountName: nil), token: token)
        }

        if let shown = environment["MATDO_SHOW"], list.contains(where: { $0.id == shown }) {
            currentID = shown
        }

        return list
    }
    #endif
}
