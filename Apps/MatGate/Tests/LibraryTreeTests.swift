import XCTest
@testable import MatGate

/// The tree of ThixGate's `LibraryService.Tree`: the own folders and connections by name, then one section per signed-in Matgate with the folders of
/// its library and of its connections' paths.
final class LibraryTreeTests: XCTestCase {
    private let account = UUID(uuidString: "0f8fad5b-d9cb-469f-a165-70867728950e")!

    /// The vectors were computed by .NET (ThixGate's `LibraryTreeRow.MatgateFolderId`: `new Guid(SHA256(...)[0..16])`).
    func testMatgateFolderIdsAreThixGates() {
        XCTAssertEqual(LibraryTree.matgateFolderID(account: account, path: "Labor/Linux"), UUID(uuidString: "45919a1e-483e-3f56-0e78-a07218e3864a"))
        XCTAssertEqual(LibraryTree.matgateFolderID(account: account, path: "Büro"), UUID(uuidString: "100a87c8-70af-5946-0079-a56b3d637ab5"))
        XCTAssertEqual(LibraryTree.matgateFolderID(account: account, path: "Server"), UUID(uuidString: "e8e1bcc6-cf31-e38d-2f5f-c5683442cf42"))
        XCTAssertEqual(LibraryTree.matgateFolderID(account: account, path: "SERVER"), LibraryTree.matgateFolderID(account: account, path: "Server"),
                       "the path in lowercase")
    }

    private func library() -> LibraryData {
        let office = RemoteFolder(name: "Büro")
        let lab = RemoteFolder(name: "Labor", parentId: office.id)
        let archive = RemoteFolder(name: "Archiv")
        func connection(_ name: String, _ folder: RemoteFolder?, _ kind: RemoteProtocol = .rdp, favorite: Bool = false) -> RemoteConnection {
            var c = RemoteConnection()
            c.name = name
            c.host = name.lowercased().replacingOccurrences(of: " ", with: "-") + ".local"
            c.folderId = folder?.id
            c.protocolKind = kind
            c.isFavorite = favorite
            return c
        }
        var data = LibraryData(folders: [office, lab, archive])
        data.connections = [
            connection("Zeta", office), connection("alpha", office, favorite: true), connection("Pi", lab, .vnc),
            connection("Laptop", nil), connection("Konsole", nil, .ssh),
        ]
        return data
    }

    private func matgateAccount(_ name: String = "Matgate Büro", signedIn: Bool = true) -> MatgateAccount {
        var account = MatgateAccount(id: account, name: name, serverUrl: "https://gate.example.invalid")
        account.deviceId = signedIn ? "d" : nil
        return account
    }

    private func matgateLibrary() -> MatgateLibrary {
        MatgateLibrary(revision: "r1", folders: [MatgateFolderItem(path: "Server"), MatgateFolderItem(path: "Leer")], connections: [
            MatgateConnectionItem(name: "Dateiserver", protocolName: "rdp", host: "fs01", folder: "Server"),
            MatgateConnectionItem(name: "Build", protocolName: "vnc", host: "build", folder: " Labor / Linux "),
            MatgateConnectionItem(name: "Empfang", protocolName: "rdp", host: "empfang", level: "ReadOnly"),
            MatgateConnectionItem(name: "Router", protocolName: "ssh", host: "router", folder: "server"),
            MatgateConnectionItem(name: "Fremd", protocolName: "telnet", host: "x"),
        ])
    }

    func testTheOwnLibraryFoldersFirstThenConnectionsByName() {
        let tree = LibraryTree(library: library(), accounts: [], matgate: [:])
        XCTAssertEqual(tree.sections.count, 1)
        let own = tree.own
        XCTAssertEqual(own.folders.map(\.name), ["Archiv", "Büro"])
        XCTAssertEqual(own.connections.map(\.name), ["Konsole", "Laptop"])
        XCTAssertEqual(own.count, 5)
        let office = own.folders[1]
        XCTAssertEqual(office.count, 3, "with the folder below it")
        XCTAssertEqual(office.connections.map(\.name), ["alpha", "Zeta"], "by name, in any case")
        XCTAssertEqual(office.folders.map(\.name), ["Labor"])
        XCTAssertNil(own.folders[0].children, "an empty folder has no chevron")
        XCTAssertEqual(tree.contents(.own(folder: office.folders[0].id)).connections.map(\.name), ["Pi"])
        XCTAssertEqual(tree.favorites.map(\.name), ["alpha"])
        XCTAssertTrue(own.connections[0].isSupported, "an own SSH connection opens a terminal")
    }

    func testAMatgateSectionWithTheFoldersOfItsLibraryAndOfItsConnections() throws {
        let tree = LibraryTree(library: library(), accounts: [matgateAccount()], matgate: [account: matgateLibrary()])
        XCTAssertEqual(tree.sections.count, 2)
        let section = tree.sections[1]
        XCTAssertEqual(section.title, "Matgate Büro")
        XCTAssertEqual(section.count, 4, "a protocol ThixGate does not know is left out")
        XCTAssertEqual(section.folders.map(\.name), ["Labor", "Leer", "Server"], "the folders of the library and the paths of its connections")
        XCTAssertEqual(section.connections.map(\.name), ["Empfang"])
        XCTAssertTrue(section.connections[0].isWatchOnly)

        let server = try XCTUnwrap(section.folders.first { $0.name == "Server" })
        XCTAssertEqual(server.id, LibraryTree.matgateFolderID(account: account, path: "Server"))
        XCTAssertEqual(server.connections.map(\.name), ["Dateiserver", "Router"], "paths compared in any case")
        let linux = try XCTUnwrap(section.folders.first { $0.name == "Labor" }?.folders.first)
        XCTAssertEqual(linux.name, "Linux")
        XCTAssertEqual(linux.scope, .matgate(account: account, path: "Labor/Linux"))
        XCTAssertEqual(tree.contents(linux.scope).connections.map(\.name), ["Build"])
        XCTAssertEqual(tree.contents(section.scope).folders.count, 3)

        let entry = linux.connections[0]
        guard case .matgate(let owner, let item) = entry else { return XCTFail("a connection of the Matgate") }
        XCTAssertEqual(owner, account)
        XCTAssertEqual(entry.id, "matgate:\(account.uuidString.lowercased()):\(item.id.uuidString.lowercased())")
        XCTAssertEqual(SessionTarget(entry)?.kind, .matgate)
        XCTAssertNil(SessionTarget(section.folders.first { $0.name == "Server" }!.connections[1]), "SSH opens no session")
    }

    func testASignedOutMatgateIsNotShown() {
        let tree = LibraryTree(library: LibraryData(), accounts: [matgateAccount(signedIn: false)], matgate: [account: matgateLibrary()])
        XCTAssertEqual(tree.sections.count, 1)
    }

    func testASearchKeepsTheMatchesAndTheFoldersAboveThem() {
        let tree = LibraryTree(library: library(), accounts: [matgateAccount()], matgate: [account: matgateLibrary()], search: "pi")
        XCTAssertEqual(tree.own.folders.map(\.name), ["Büro"], "Archiv has no match")
        XCTAssertEqual(tree.own.folders[0].connections.count, 0)
        XCTAssertEqual(tree.own.folders[0].folders[0].connections.map(\.name), ["Pi"])
        XCTAssertEqual(tree.allConnections.map(\.entry.name), ["Pi"])
        XCTAssertEqual(tree.allConnections.first?.path, "Büro / Labor")
        XCTAssertEqual(tree.sections.count, 1, "a Matgate without a match is left out")

        let byHost = LibraryTree(library: library(), accounts: [matgateAccount()], matgate: [account: matgateLibrary()], search: "fs01")
        XCTAssertEqual(byHost.allConnections.map(\.entry.name), ["Dateiserver"])
        XCTAssertEqual(byHost.sections[1].folders.map(\.name), ["Server"], "only the folders on the way to a match")
    }

    func testALoopOfParentsCountsOnce() {
        var a = RemoteFolder(name: "A")
        let b = RemoteFolder(name: "B", parentId: a.id)
        a.parentId = b.id
        let tree = LibraryTree(library: LibraryData(folders: [a, b]), accounts: [], matgate: [:])
        XCTAssertTrue(tree.own.folders.isEmpty, "neither is at the top")
    }
}
