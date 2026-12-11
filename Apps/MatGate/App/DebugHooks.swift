#if DEBUG
import Foundation
import MatKit

/// The DEBUG hooks of the tests and screenshots (never in a Release build: `scripts/testflight.sh` looks for them in the binary):
///   MATGATE_RESET=1      a first start: nothing known, everything added kept in a folder thrown away and in memory
///   MATGATE_DEMO=1       an invented library (folders, RDP, VNC and SSH connections – the SSH one opens the invented shell) and an invented Matgate
///                        "Matgate Büro" with its library – seeded anew every start, nothing kept
///   MATGATE_SERVER + MATGATE_TOKEN   the test Matgate (a token of a device sign-in of a TEST Matgate with admin@example.com) as the account
///                        `DebugHooks.testAccountID`; with MATGATE_KEEP=1 (`build.sh run`) the token goes into the keychain and the account is kept
///   MATGATE_APPEARANCE=dark|light, MATGATE_NARROW=1 (a narrow window on the iPad), MATGATE_NO_BROWSER=1 (the sign-in opens no page)
enum DebugHooks {
    static let testAccountID = UUID(uuidString: "6d617467-6174-4500-8000-000000000001")!
    static let demoAccountID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000de")!

    static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static func flag(_ name: String) -> Bool {
        environment["MATGATE_" + name] == "1"
    }

    /// A model for the tests, nil without any hook (the app as it runs).
    @MainActor
    static func model() -> AppModel? {
        let server = environment["MATGATE_SERVER"].flatMap { $0.isEmpty ? nil : MatServer.normalize($0) }
        let token = environment["MATGATE_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        if flag("RESET") {
            return AppModel(folder: throwaway(), accountSecrets: MemorySecrets(), vaultSecrets: MemorySecrets(), temporary: true, started: false)
        }

        if flag("DEMO") {
            // the terminal's text size of an earlier run is not the demo's
            UserDefaults.standard.removeObject(forKey: TerminalModel.fontSizeKey)
            let folder = throwaway()
            let secrets = MemorySecrets()
            let model = AppModel(folder: folder, accountSecrets: secrets, vaultSecrets: MemorySecrets(), temporary: true, started: true)
            let seeded = DispatchSemaphore(value: 0)
            let library = model.library, accounts = model.accountStore
            var data = DemoLibrary.library()
            for (connection, password) in liveConnections() {
                data.connections.append(connection)
                if !password.isEmpty { model.vault.setPassword(password, for: connection.id) }
            }
            let seededData = data
            Task.detached {
                try? await library.replace(seededData)
                try? await accounts.seed(DemoLibrary.account(), library: DemoLibrary.matgateLibrary())
                if let server, let token {
                    _ = try? await accounts.signedIn(server: server, token: token, me: testMe(), version: "", name: "Matgate", id: testAccountID)
                }
                seeded.signal()
            }
            seeded.wait()
            return model
        }

        guard let server, let token else {
            return nil
        }

        // the test Matgate beside what the app has; kept only with MATGATE_KEEP=1
        let keep = flag("KEEP")
        let model = keep
            ? AppModel(folder: AppGroup.folder, accountSecrets: AppGroup.matgateKeychain, vaultSecrets: AppGroup.vaultKeychain, temporary: false)
            : AppModel(folder: throwaway(), accountSecrets: MemorySecrets(), vaultSecrets: MemorySecrets(), temporary: true, started: true)
        let seeded = DispatchSemaphore(value: 0)
        let accounts = model.accountStore
        Task.detached {
            _ = try? await accounts.signedIn(server: server, token: token, me: testMe(), version: "", name: environment["MATGATE_NAME"] ?? "Matgate",
                                                   id: testAccountID)
            seeded.signal()
        }
        seeded.wait()
        return model
    }

    static let liveVncID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f1")!
    static let liveRdpID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f2")!
    static let liveSshID = UUID(uuidString: "6d617467-6174-4500-8000-0000000000f3")!

    /// The throwaway targets of the live UI tests as own connections (beside the invented library of `MATGATE_DEMO`), their passwords in the vault
    /// of this run: `MATGATE_LIVE_VNC=host:port` (+ `MATGATE_LIVE_VNC_PASSWORD`, default demo-pw1) = "Live VNC", `MATGATE_LIVE_RDP_TLS=host:port` (+
    /// `MATGATE_LIVE_RDP_USER`, `MATGATE_LIVE_RDP_PASSWORD`) = "Live RDP". The VNC one keeps the desktop's own size ("native"): the test desktop is
    /// shared with the tests of the engines. `MATGATE_LIVE_SSH=host:port` (+ `MATGATE_LIVE_SSH_USER`, default demo, `MATGATE_LIVE_SSH_PASSWORD`) = "Live SSH".
    static func liveConnections() -> [(RemoteConnection, String)] {
        func split(_ address: String) -> (String, Int)? {
            guard let colon = address.lastIndex(of: ":"), let port = Int(address[address.index(after: colon)...]) else { return nil }
            return (String(address[..<colon]), port)
        }
        var result: [(RemoteConnection, String)] = []
        if let address = environment["MATGATE_LIVE_VNC"], let (host, port) = split(address) {
            var c = RemoteConnection()
            c.id = liveVncID
            c.name = "Live VNC"
            c.protocolKind = .vnc
            c.host = host
            c.port = port
            c.resolution = "native"
            c.ignoreCertificate = false
            result.append((c, environment["MATGATE_LIVE_VNC_PASSWORD"] ?? "demo-pw1"))
        }
        if let address = environment["MATGATE_LIVE_RDP_TLS"], let (host, port) = split(address) {
            var c = RemoteConnection()
            c.id = liveRdpID
            c.name = "Live RDP"
            c.protocolKind = .rdp
            c.host = host
            c.port = port
            c.userName = environment["MATGATE_LIVE_RDP_USER"] ?? "demo"
            c.ignoreCertificate = false
            result.append((c, environment["MATGATE_LIVE_RDP_PASSWORD"] ?? ""))
        }
        if let address = environment["MATGATE_LIVE_SSH"], let (host, port) = split(address) {
            var c = RemoteConnection()
            c.id = liveSshID
            c.name = "Live SSH"
            c.protocolKind = .ssh
            c.host = host
            c.port = port
            c.userName = environment["MATGATE_LIVE_SSH_USER"] ?? "demo"
            result.append((c, environment["MATGATE_LIVE_SSH_PASSWORD"] ?? ""))
        }
        return result
    }

    /// Whether a session opens the invented desktop (`MATGATE_DEMO`): every connection of the invented library and the invented Matgate – not
    /// the live targets and not the test Matgate.
    @MainActor
    static func opensDemo(_ target: SessionTarget) -> Bool {
        guard flag("DEMO") else { return false }
        if let id = target.connectionID, id == liveVncID || id == liveRdpID || id == liveSshID { return false }
        if target.matgateAccountID == testAccountID { return false }
        return true
    }

    private static func testMe() -> MatgateMe {
        let user = environment["MATGATE_ACCOUNT"] ?? "admin@example.com"
        return MatgateMe(user: MatgateMe.User(id: "", userName: user, displayName: user), deviceId: "test", deviceName: nil, version: nil)
    }

    /// A folder of this run only.
    private static func throwaway() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGate-test-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// The invented library of the screenshots (`MATGATE_DEMO=1`): no real host, no real person.
enum DemoLibrary {
    static func library() -> LibraryData {
        let now = Date()
        let office = RemoteFolder(id: UUID(uuidString: "11111111-0000-4000-8000-000000000001")!, name: "Büro")
        let home = RemoteFolder(id: UUID(uuidString: "11111111-0000-4000-8000-000000000002")!, name: "Zuhause")
        let lab = RemoteFolder(id: UUID(uuidString: "11111111-0000-4000-8000-000000000003")!, name: "Werkstatt", parentId: home.id)

        func connection(_ name: String, _ kind: RemoteProtocol, _ host: String, folder: RemoteFolder?, user: String = "", favorite: Bool = false,
                        port: Int = 0, notes: String = "", used: TimeInterval? = nil) -> RemoteConnection {
            var c = RemoteConnection()
            c.name = name
            c.protocolKind = kind
            c.host = host
            c.port = port
            c.folderId = folder?.id
            c.userName = user
            c.isFavorite = favorite
            c.notes = notes
            c.ignoreCertificate = false
            c.lastUsed = used.map { NetDate(now.addingTimeInterval(-$0)) }
            return c
        }

        var data = LibraryData(folders: [office, home, lab])
        data.connections = [
            connection("Arbeitsplatz Anna", .rdp, "192.168.10.21", folder: office, user: "anna", favorite: true, notes: "Der Rechner am Fenster", used: 3600),
            connection("Buchhaltung", .rdp, "buchhaltung.local", folder: office, user: "anna"),
            connection("Terminalserver", .rdp, "ts01.buero.local", folder: office, user: "anna", port: 3390),
            connection("Mediacenter", .vnc, "192.168.1.40", folder: home, favorite: true, used: 86_400),
            connection("Raspberry Pi", .vnc, "raspberrypi.local", folder: lab, port: 5901),
            connection("3D-Drucker", .vnc, "192.168.1.77", folder: lab),
            connection("Laptop Ben", .rdp, "laptop-ben.local", folder: nil, user: "ben"),
            connection("NAS-Konsole", .ssh, "nas.local", folder: nil, user: "admin"),
        ]
        return data
    }

    static func account() -> MatgateAccount {
        var account = MatgateAccount(id: DebugHooks.demoAccountID, name: "Matgate Büro", serverUrl: "https://gate.example.invalid")
        account.userName = "anna"
        account.displayName = "Anna Beispiel"
        account.deviceId = "demo"
        account.lastVersion = "0.74.0"
        account.libraryRevision = "demo-1"
        account.libraryFetched = Date()
        return account
    }

    static func matgateLibrary() -> MatgateLibrary {
        var user = MatgateLibraryUser()
        user.userName = "anna"
        user.displayName = "Anna Beispiel"
        return MatgateLibrary(
            revision: "demo-1",
            user: user,
            folders: [MatgateFolderItem(path: "Server"), MatgateFolderItem(path: "Server/Linux", parent: "Server"), MatgateFolderItem(path: "Kunden")],
            connections: [
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000001")!, name: "Dateiserver", protocolName: "rdp", host: "fs01.intern",
                                      folder: "Server", hasStoredLogin: true),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000002")!, name: "Build-Server", protocolName: "vnc", host: "build.intern",
                                      folder: "Server/Linux", hasStoredLogin: true),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000003")!, name: "Empfang", protocolName: "rdp", host: "empfang.intern",
                                      level: "ReadOnly", hasStoredLogin: true),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000004")!, name: "Kunde Müller", protocolName: "rdp", host: "10.8.0.12",
                                      folder: "Kunden"),
                MatgateConnectionItem(id: UUID(uuidString: "22222222-0000-4000-8000-000000000005")!, name: "Router", protocolName: "ssh", host: "router.intern",
                                      folder: "Server/Linux"),
            ])
    }
}
#endif
