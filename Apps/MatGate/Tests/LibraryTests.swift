import MatKit
import XCTest
@testable import MatGate

/// The library in ThixGate's shape. The fixture is a library.json written by ThixGate's own records and serializer options (the models of
/// ThixGate `src/ThixGate.Core/Models/Library.cs`, `JsonSerializerOptions { WriteIndented, JsonStringEnumConverter }`, .NET 10) – PascalCase keys,
/// string enums, lowercase GUIDs, seven digits of a second, `null` written, \u escapes of System.Text.Json.
final class LibraryTests: XCTestCase {
    static let thixGateLibrary = #"""
    {
      "Folders": [
        {
          "Id": "3b1f5e0a-6c2d-4f7e-9a10-2b3c4d5e6f70",
          "Name": "B\u00FCro",
          "ParentId": null,
          "CreateDate": "2026-11-02T09:15:30.1234567+01:00",
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00"
        },
        {
          "Id": "7c8d9e0f-1a2b-4c3d-8e4f-5a6b7c8d9e0f",
          "Name": "Labor",
          "ParentId": "3b1f5e0a-6c2d-4f7e-9a10-2b3c4d5e6f70",
          "CreateDate": "2026-11-02T09:15:30.1234567+01:00",
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00"
        }
      ],
      "Connections": [
        {
          "Id": "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d",
          "Name": "Arbeitsplatz Anna",
          "Protocol": "Rdp",
          "Host": "192.168.10.21",
          "Port": 0,
          "FolderId": "3b1f5e0a-6c2d-4f7e-9a10-2b3c4d5e6f70",
          "CredentialId": null,
          "UserName": "anna",
          "Domain": "BUERO",
          "Notes": "Der Rechner am Fenster",
          "Tags": "b\u00FCro, windows",
          "IsFavorite": true,
          "Quality": "Medium",
          "Resolution": "1920x1080",
          "IgnoreCertificate": false,
          "KeyboardLayout": 1031,
          "Monitors": "all",
          "Drives": "",
          "PlaySound": false,
          "KeyFile": "",
          "Url": "",
          "RootPath": "",
          "Database": "",
          "Via": "Direct",
          "MatgateAccountId": null,
          "MatgateConnectionId": null,
          "SessionOnMatgate": false,
          "LastUsed": "2026-12-10T18:04:12.7654321+01:00",
          "CreateDate": "2026-11-02T09:15:30.1234567+01:00",
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00"
        },
        {
          "Id": "b2c3d4e5-f6a7-4b8c-9d0e-1f2a3b4c5d6e",
          "Name": "Raspberry Pi",
          "Protocol": "Vnc",
          "Host": "raspberrypi.local",
          "Port": 5901,
          "FolderId": "7c8d9e0f-1a2b-4c3d-8e4f-5a6b7c8d9e0f",
          "CredentialId": null,
          "UserName": "",
          "Domain": "",
          "Notes": "",
          "Tags": "",
          "IsFavorite": false,
          "Quality": "Auto",
          "Resolution": "auto",
          "IgnoreCertificate": true,
          "KeyboardLayout": 1031,
          "Monitors": "",
          "Drives": "",
          "PlaySound": true,
          "KeyFile": "",
          "Url": "",
          "RootPath": "",
          "Database": "",
          "Via": "Direct",
          "MatgateAccountId": null,
          "MatgateConnectionId": null,
          "SessionOnMatgate": false,
          "LastUsed": null,
          "CreateDate": "2026-11-02T09:15:30.1234567+01:00",
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00"
        },
        {
          "Id": "c3d4e5f6-a7b8-4c9d-8e1f-2a3b4c5d6e7f",
          "Name": "Server \u00FCber Matgate",
          "Protocol": "Rdp",
          "Host": "srv01.intern",
          "Port": 0,
          "FolderId": null,
          "CredentialId": "e5f6a7b8-c9d0-4e1f-8a3b-4c5d6e7f8091",
          "UserName": "",
          "Domain": "",
          "Notes": "",
          "Tags": "",
          "IsFavorite": false,
          "Quality": "Auto",
          "Resolution": "auto",
          "IgnoreCertificate": true,
          "KeyboardLayout": 1031,
          "Monitors": "",
          "Drives": "",
          "PlaySound": true,
          "KeyFile": "",
          "Url": "",
          "RootPath": "",
          "Database": "",
          "Via": "Matgate",
          "MatgateAccountId": "0f8fad5b-d9cb-469f-a165-70867728950e",
          "MatgateConnectionId": "d4e5f6a7-b8c9-4d0e-9f2a-3b4c5d6e7f80",
          "SessionOnMatgate": true,
          "LastUsed": null,
          "CreateDate": "2026-11-02T09:15:30.1234567+01:00",
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00"
        },
        {
          "Id": "f6a7b8c9-d0e1-4f2a-9b4c-5d6e7f8091a2",
          "Name": "NAS-Konsole",
          "Protocol": "Ssh",
          "Host": "nas.local",
          "Port": 0,
          "FolderId": null,
          "CredentialId": null,
          "UserName": "admin",
          "Domain": "",
          "Notes": "",
          "Tags": "",
          "IsFavorite": false,
          "Quality": "Auto",
          "Resolution": "auto",
          "IgnoreCertificate": true,
          "KeyboardLayout": 1031,
          "Monitors": "",
          "Drives": "",
          "PlaySound": true,
          "KeyFile": "C:\\Users\\anna\\.ssh\\id_ed25519",
          "Url": "",
          "RootPath": "",
          "Database": "",
          "Via": "Direct",
          "MatgateAccountId": null,
          "MatgateConnectionId": null,
          "SessionOnMatgate": false,
          "LastUsed": null,
          "CreateDate": "2026-11-02T09:15:30.1234567+01:00",
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00"
        }
      ],
      "Credentials": [
        {
          "Id": "e5f6a7b8-c9d0-4e1f-8a3b-4c5d6e7f8091",
          "Name": "Dom\u00E4nen-Admin",
          "UserName": "admin",
          "Domain": "BUERO",
          "HasPassword": true,
          "Notes": "",
          "CreateDate": "2026-11-02T09:15:30.1234567+01:00",
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00"
        }
      ],
      "Tombstones": [
        {
          "Collection": "connections",
          "Id": "01234567-89ab-4cde-8f01-23456789abcd",
          "DeletedAt": "2026-12-10T18:04:12.7654321+01:00"
        }
      ],
      "Sync": {
        "folders/3b1f5e0a-6c2d-4f7e-9a10-2b3c4d5e6f70": {
          "UpdateDate": "2026-12-10T18:04:12.7654321+01:00",
          "State": "Synced"
        }
      }
    }
    """#

    private func decode(_ text: String) throws -> LibraryData {
        try JSONDecoder().decode(LibraryData.self, from: Data(text.utf8))
    }

    private func temporaryFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: - ThixGate's file

    func testThixGatesLibraryIsReadWithEveryField() throws {
        let data = try decode(Self.thixGateLibrary)
        XCTAssertEqual(data.folders.count, 2)
        XCTAssertEqual(data.folders[0].name, "Büro")
        XCTAssertNil(data.folders[0].parentId)
        XCTAssertEqual(data.folders[1].parentId, data.folders[0].id)

        XCTAssertEqual(data.connections.count, 4)
        let anna = data.connections[0]
        XCTAssertEqual(anna.id, UUID(uuidString: "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"))
        XCTAssertEqual(anna.protocolKind, .rdp)
        XCTAssertEqual(anna.host, "192.168.10.21")
        XCTAssertEqual(anna.port, 0)
        XCTAssertEqual(anna.effectivePort, 3389)
        XCTAssertEqual(anna.folderId, data.folders[0].id)
        XCTAssertEqual(anna.userName, "anna")
        XCTAssertEqual(anna.domain, "BUERO")
        XCTAssertEqual(anna.tags, "büro, windows")
        XCTAssertTrue(anna.isFavorite)
        XCTAssertEqual(anna.quality, .medium)
        XCTAssertEqual(anna.resolution, "1920x1080")
        XCTAssertFalse(anna.ignoreCertificate)
        XCTAssertEqual(anna.keyboardLayout, 0x407)
        XCTAssertEqual(anna.monitors, "all")
        XCTAssertFalse(anna.playSound)
        XCTAssertNotNil(anna.lastUsed)
        // .NET's seven digits of a second
        XCTAssertEqual(anna.createDate.text, "2026-11-02T09:15:30.1234567+01:00")
        XCTAssertEqual(anna.createDate.date.timeIntervalSince1970, ISODate.parse("2026-11-02T08:15:30.123Z")!.timeIntervalSince1970, accuracy: 0.001)

        let pi = data.connections[1]
        XCTAssertEqual(pi.protocolKind, .vnc)
        XCTAssertEqual(pi.port, 5901)
        XCTAssertEqual(pi.address, "raspberrypi.local:5901")
        XCTAssertTrue(pi.ignoreCertificate, "ThixGate's default")

        let gateway = data.connections[2]
        XCTAssertEqual(gateway.via, .matgate)
        XCTAssertEqual(gateway.matgateAccountId, UUID(uuidString: "0f8fad5b-d9cb-469f-a165-70867728950e"))
        XCTAssertEqual(gateway.matgateConnectionId, UUID(uuidString: "d4e5f6a7-b8c9-4d0e-9f2a-3b4c5d6e7f80"))
        XCTAssertTrue(gateway.sessionOnMatgate)
        XCTAssertEqual(gateway.credentialId, UUID(uuidString: "e5f6a7b8-c9d0-4e1f-8a3b-4c5d6e7f8091"))

        let ssh = data.connections[3]
        XCTAssertEqual(ssh.protocolKind, .ssh)
        XCTAssertTrue(ssh.protocolKind.isSupported, "a terminal since 11.12.2026")
        XCTAssertEqual(ssh.effectivePort, 22)
        XCTAssertEqual(ssh.keyFile, #"C:\Users\anna\.ssh\id_ed25519"#)

        XCTAssertEqual(data.credentials.count, 1)
        XCTAssertEqual(data.tombstones.count, 1)
        XCTAssertEqual(data.sync.count, 1)
    }

    /// Read and written again, the file is the same JSON as ThixGate wrote: the keys in its case, the ids in lowercase, the moments as they came,
    /// `null` written, the credentials, tombstones and sync marks as they were.
    func testThixGatesLibraryRoundTripsUnchanged() throws {
        let data = try decode(Self.thixGateLibrary)
        let written = try LibraryStore.encoder.encode(data)
        XCTAssertEqual(try JSONValue.parse(written), try JSONValue.parse(Self.thixGateLibrary))
        XCTAssertEqual(try decode(String(decoding: written, as: UTF8.self)), data)
    }

    /// What a newer ThixGate writes and MatGate does not know survives a save; a key in another case is read.
    func testUnknownFieldsAndOtherCasesSurvive() throws {
        var json = try JSONValue.parse(Self.thixGateLibrary).object!
        json["FutureList"] = .array([.string("kept")])
        var connections = json["Connections"]!.array!
        var first = connections[0].object!
        first["Wallpaper"] = .bool(false)
        first["Name"] = nil
        first["name"] = .string("lower case")
        connections[0] = .object(first)
        var folder = json["Folders"]!.array![0].object!
        folder["Colour"] = .string("#176b5b")
        json["Connections"] = .array(connections)
        json["Folders"] = .array([.object(folder)] + json["Folders"]!.array!.dropFirst())

        let data = try decode(JSONValue.object(json).jsonText)
        XCTAssertEqual(data.connections[0].name, "lower case")
        XCTAssertEqual(data.connections[0].others["Wallpaper"], .bool(false))
        XCTAssertEqual(data.folders[0].others["Colour"], .string("#176b5b"))
        XCTAssertEqual(data.others["FutureList"], .array([.string("kept")]))

        let again = try JSONValue.parse(LibraryStore.encoder.encode(data)).object!
        XCTAssertEqual(again["FutureList"], .array([.string("kept")]))
        XCTAssertEqual(again["Connections"]?.array?[0]["Wallpaper"], .bool(false))
        XCTAssertEqual(again["Connections"]?.array?[0]["Name"], .string("lower case"), "written in ThixGate's case")
        XCTAssertEqual(again["Folders"]?.array?[0]["Colour"], .string("#176b5b"))
    }

    /// System.Text.Json's string enums also read numbers; an unknown protocol is kept by its name.
    func testEnumsAsNumbersAndUnknownProtocols() throws {
        let text = #"{"Connections":[{"Id":"a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d","Name":"n","Protocol":1,"Host":"h","Quality":3,"Via":"matgate"},"#
            + #"{"Id":"b2c3d4e5-f6a7-4b8c-9d0e-1f2a3b4c5d6e","Name":"m","Protocol":"Telnet","Host":"h"},"#
            + #"{"Id":"c3d4e5f6-a7b8-4c9d-8e1f-2a3b4c5d6e7f","Name":"w","Protocol":7,"Host":"h"}]}"#
        let data = try decode(text)
        XCTAssertEqual(data.connections[0].protocolKind, .vnc)
        XCTAssertEqual(data.connections[0].quality, .fast)
        XCTAssertEqual(data.connections[0].via, .matgate)
        XCTAssertEqual(data.connections[1].protocolKind, .other("Telnet"))
        XCTAssertEqual(data.connections[2].protocolKind, .other("Web"))
        XCTAssertEqual(data.connections[2].protocolKind.label, "Website")
        let again = try JSONValue.parse(LibraryStore.encoder.encode(data))
        XCTAssertEqual(again["Connections"]?.array?[1]["Protocol"], .string("Telnet"))
        XCTAssertEqual(again["Connections"]?.array?[0]["Protocol"], .string("Vnc"))
        XCTAssertEqual(again["Connections"]?.array?[0]["Quality"], .string("Fast"))
    }

    func testMatGatesOwnFieldsAreWrittenOnlyWhenSet() throws {
        var connection = RemoteConnection()
        connection.name = "x"
        connection.host = "h"
        var json = try JSONValue.parse(LibraryStore.encoder.encode(connection)).object!
        XCTAssertNil(json["PointerMode"])
        XCTAssertEqual(json["FolderId"], .null, "null is written as .NET does")
        connection.pointerMode = "direct"
        connection.cmdKey = "win"
        json = try JSONValue.parse(LibraryStore.encoder.encode(connection)).object!
        XCTAssertEqual(json["PointerMode"], .string("direct"))
        XCTAssertEqual(json["CmdKey"], .string("win"))
        XCTAssertEqual(json["Id"], .string(connection.id.uuidString.lowercased()))
    }

    // MARK: - the rules (ThixGate's Normalize and Validate)

    func testTheRulesOfAConnection() throws {
        let data = LibraryData()
        var c = RemoteConnection()
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Name")
        c.name = String(repeating: "a", count: 121)
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Name")
        c.name = "Rechner"
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Host")
        c.host = "with space"
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Host")
        c.host = "pc:3389"
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Host", "no port in the address")
        c.host = "fe80::1"
        XCTAssertNil(LibraryRules.problem(c, in: data), "IPv6 without brackets")
        c.host = "pc.local"
        c.port = 70000
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Port")
        c.port = 3390
        c.resolution = "huge"
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Resolution")
        c.resolution = "1920x1080"
        c.folderId = UUID()
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "FolderId")
        c.folderId = nil
        c.notes = String(repeating: "n", count: 4001)
        XCTAssertEqual(LibraryRules.problem(c, in: data)?.field, "Notes")
        c.notes = ""
        XCTAssertNil(LibraryRules.problem(c, in: data))
        XCTAssertTrue(LibraryRules.isHost("fe80::1%4"))
        XCTAssertTrue(LibraryRules.isHost("192.168.1.5"))
        XCTAssertFalse(LibraryRules.isHost("-bad"))
    }

    func testNormalizeTrimsAndClearsWhatDoesNotApply() {
        var c = RemoteConnection()
        c.name = "  Pi  "
        c.host = " pi.local "
        c.protocolKind = .vnc
        c.domain = "DOM"
        c.monitors = "all"
        c.tags = "a, b,, A ,c"
        c.resolution = " "
        c.sessionOnMatgate = true
        c.matgateAccountId = UUID()
        let n = LibraryRules.normalize(c)
        XCTAssertEqual(n.name, "Pi")
        XCTAssertEqual(n.host, "pi.local")
        XCTAssertEqual(n.domain, "", "VNC has no domain")
        XCTAssertEqual(n.monitors, "")
        XCTAssertEqual(n.tags, "a, b, c")
        XCTAssertEqual(n.resolution, "auto")
        XCTAssertFalse(n.sessionOnMatgate, "direct: no session on Matgate")
        XCTAssertNil(n.matgateAccountId)
    }

    // MARK: - the store

    func testTheStoreSavesAtomicallyAndKeepsWhatItDoesNotKnow() async throws {
        let folder = temporaryFolder()
        try Data(Self.thixGateLibrary.utf8).write(to: folder.appendingPathComponent("library.json"))
        let store = LibraryStore(folder: folder)
        var pi = await store.read().connections[1]
        let before = pi.updateDate
        pi.name = "Raspberry Pi 5"
        let saved = try await store.save(pi)
        XCTAssertGreaterThan(saved.updateDate, before)
        XCTAssertEqual(saved.createDate.text, "2026-11-02T09:15:30.1234567+01:00", "the moment it was made stays as it came")

        let reread = try JSONDecoder().decode(LibraryData.self, from: Data(contentsOf: folder.appendingPathComponent("library.json")))
        XCTAssertEqual(reread.connections.first { $0.id == pi.id }?.name, "Raspberry Pi 5")
        XCTAssertEqual(reread.credentials.count, 1)
        XCTAssertEqual(reread.sync.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("library.json.tmp").path))
    }

    func testDeletingAFolderMovesItsContentUp() async throws {
        let folder = temporaryFolder()
        try Data(Self.thixGateLibrary.utf8).write(to: folder.appendingPathComponent("library.json"))
        let store = LibraryStore(folder: folder)
        let office = UUID(uuidString: "3b1f5e0a-6c2d-4f7e-9a10-2b3c4d5e6f70")!
        let lab = UUID(uuidString: "7c8d9e0f-1a2b-4c3d-8e4f-5a6b7c8d9e0f")!
        try await store.delete(folder: office)
        let data = await store.read()
        XCTAssertNil(data.folder(office))
        XCTAssertNil(data.folder(lab)?.parentId, "the sub folder moves to the top")
        XCTAssertNil(data.connections[0].folderId, "the connection moves to the top")
        XCTAssertEqual(data.tombstones.count, 2)
        XCTAssertEqual(data.tombstones.last?["Collection"], .string("folders"))
    }

    func testFolderRules() async throws {
        let store = LibraryStore(folder: temporaryFolder())
        let top = try await store.save(folder: RemoteFolder(name: " Büro "))
        XCTAssertEqual(top.name, "Büro")
        do {
            try await store.save(folder: RemoteFolder(name: "büro"))
            XCTFail("the same name twice on one level")
        } catch let error as LibraryError {
            XCTAssertEqual(error.field, "Name")
        }
        let child = try await store.save(folder: RemoteFolder(name: "Labor", parentId: top.id))
        var moved = top
        moved.parentId = child.id
        do {
            try await store.save(folder: moved)
            XCTFail("a folder in itself")
        } catch let error as LibraryError {
            XCTAssertEqual(error.field, "ParentId")
        }
    }

    func testDeletingAConnectionLeavesATombstone() async throws {
        let store = LibraryStore(folder: temporaryFolder())
        var c = RemoteConnection()
        c.name = "PC"
        c.host = "pc.local"
        let saved = try await store.save(c)
        try await store.setFavorite(saved.id, true)
        let favorite = await store.read().connection(saved.id)?.isFavorite
        XCTAssertEqual(favorite, true)
        try await store.delete(connection: saved.id)
        let data = await store.read()
        XCTAssertTrue(data.connections.isEmpty)
        XCTAssertEqual(data.tombstones.first?["Id"], .string(saved.id.uuidString.lowercased()))
    }

    func testABrokenFileIsKeptAside() async throws {
        let folder = temporaryFolder()
        try Data("{ not json".utf8).write(to: folder.appendingPathComponent("library.json"))
        let store = LibraryStore(folder: folder)
        let data = await store.read()
        XCTAssertTrue(data.connections.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("library.json.broken-") })
    }

    /// The host check is ThixGate's `HostRegex` – the same strings pass – without its nested repetition: a long computer name typed with its port
    /// made ICU backtrack exponentially (minutes for 40 letters; the app froze in the form).
    func testTheHostPatternIsThixGatesWithoutBacktracking() {
        let thixGate = try! NSRegularExpression(pattern: #"^([A-Za-z0-9_]([A-Za-z0-9_\-]*[A-Za-z0-9_])?\.?)+$|^[0-9A-Fa-f:.%]+$"#)
        func original(_ text: String) -> Bool {
            thixGate.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }

        let alphabet = ["a", "1", "_", "-", ".", ":", "%", "!"]
        var level = [""]
        for _ in 1...5 {
            level = level.flatMap { prefix in alphabet.map { prefix + $0 } }
            for text in level {
                XCTAssertEqual(LibraryRules.isHost(text), original(text), "“\(text)”")
            }
        }
        for text in ["pc.local", "pc.local.", "a--b.c_d", "fe80::1%4", "192.168.1.5", "-a", "a-", "a.-b", "a..b", ".a", "a b", "[fe80::1]"] {
            XCTAssertEqual(LibraryRules.isHost(text), original(text), "“\(text)”")
        }

        let started = Date()
        XCTAssertFalse(LibraryRules.isHost(String(repeating: "verylongcomputername", count: 12) + ":3389"))
        var c = RemoteConnection()
        c.name = "Rechner"
        c.host = String(repeating: "x", count: 200) + ":3389"  // "a" would be hex: an IPv6 address to the second pattern
        XCTAssertEqual(LibraryRules.problem(c, in: LibraryData())?.field, "Host")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "no backtracking")
    }

    /// The limits count as C#'s `string.Length`: UTF-16 units.
    func testTheLimitsCountUTF16UnitsAsThixGate() {
        var c = RemoteConnection()
        c.host = "pc.local"
        c.name = String(repeating: "🖥", count: 60)
        XCTAssertNil(LibraryRules.problem(c, in: LibraryData()), "120 units")
        c.name = String(repeating: "🖥", count: 61)
        XCTAssertEqual(LibraryRules.problem(c, in: LibraryData())?.field, "Name", "122 units: ThixGate refuses it")
    }
}
