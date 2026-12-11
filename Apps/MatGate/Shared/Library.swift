import Foundation
import MatKit

// The library of MatGate in the shape of ThixGate's library.json (ThixGate `src/ThixGate.Core/Models/Library.cs`, written by its `LibraryStore` with
// System.Text.Json's defaults and string enums): the keys as .NET writes them (PascalCase – read in any case), ids as lowercase GUIDs, moments as
// .NET writes them (kept as they came while unchanged), `null` written. What MatGate does not know – a newer ThixGate's fields, the credentials, the
// tombstones and the marks of the sync – survives a save.

// MARK: - the pieces

/// A moment as .NET writes it (`2026-12-10T18:04:12.7654321+01:00`): read with any fraction and offset, written again exactly as it came while it was
/// not changed; a new one is written in UTC with milliseconds (which .NET reads).
struct NetDate: Codable, Hashable, Comparable, Sendable {
    let date: Date
    let text: String

    init(_ date: Date) {
        self.date = date
        text = ISODate.format(date)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let date = ISODate.parse(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a moment: \(text)")
        }

        self.date = date
        self.text = text
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    static func == (lhs: NetDate, rhs: NetDate) -> Bool { lhs.date == rhs.date }
    static func < (lhs: NetDate, rhs: NetDate) -> Bool { lhs.date < rhs.date }
    func hash(into hasher: inout Hasher) { hasher.combine(date) }

    /// ThixGate's `NextStamp`: now, or a moment after the previous one when the clock is behind it (a change is always newer).
    static func next(after previous: NetDate?, now: Date) -> NetDate {
        if let previous, previous.date >= now {
            return NetDate(previous.date.addingTimeInterval(0.001))
        }

        return NetDate(now)
    }
}

/// The protocol of a connection, stored by its name as ThixGate's `ConnectionProtocol` ("Rdp", "Vnc", "Ssh", …). MatGate opens RDP, VNC and SSH; the others
/// (files, websites, databases of ThixGate) are kept as they are and shown as not supported.
enum RemoteProtocol: Hashable, Sendable, Codable {
    case rdp
    case vnc
    case ssh
    case other(String)

    /// ThixGate's names in the order of its enum (its numbers, for a file written with numbers).
    static let thixGateNames = ["Rdp", "Vnc", "Ssh", "Sftp", "Ftp", "Smb", "WebDav", "Web", "MsSql", "MySql", "Postgres"]

    init(name: String) {
        switch name.lowercased() {
        case "rdp": self = .rdp
        case "vnc": self = .vnc
        case "ssh": self = .ssh
        default: self = .other(Self.thixGateNames.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name)
        }
    }

    /// Matgate's name of a protocol in its app API ("rdp", "vnc", "ssh", "website", …).
    init(matgateName: String) {
        self = matgateName.lowercased() == "website" ? .other("Web") : RemoteProtocol(name: matgateName)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) {
            self = Self.thixGateNames.indices.contains(number) ? RemoteProtocol(name: Self.thixGateNames[number]) : .other(String(number))
        } else {
            self = RemoteProtocol(name: try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }

    var name: String {
        switch self {
        case .rdp: return "Rdp"
        case .vnc: return "Vnc"
        case .ssh: return "Ssh"
        case .other(let name): return name
        }
    }

    /// What MatGate opens: RDP, VNC and SSH (a terminal).
    var isSupported: Bool { self == .rdp || self == .vnc || self == .ssh }

    /// A terminal, not a desktop.
    var isTerminal: Bool { self == .ssh }

    /// RDP and SMB have a domain.
    var hasDomain: Bool { self == .rdp || self == .other("Smb") }

    /// Shown in the lists ("RDP", "VNC", "SSH", "Website" …).
    var label: String {
        switch name {
        case "Web": return "Website"
        case "WebDav": return "WebDAV"
        case "MsSql": return "SQL Server"
        case "MySql": return "MySQL"
        case "Postgres": return "PostgreSQL"
        default: return name.uppercased()
        }
    }

    /// ThixGate's `RemoteConnection.DefaultPort`.
    var defaultPort: Int {
        switch name {
        case "Vnc": return 5900
        case "Ssh", "Sftp": return 22
        case "Ftp": return 21
        case "Smb": return 445
        case "WebDav", "Web": return 443
        case "MsSql": return 1433
        case "MySql": return 3306
        case "Postgres": return 5432
        default: return 3389
        }
    }

    /// The symbol of the protocol.
    var symbol: String {
        switch self {
        case .rdp: return "desktopcomputer"
        // Matgate's icons: a remote desktop a screen, VNC a television
        case .vnc: return "tv"
        case .ssh: return "terminal"
        case .other(let name):
            switch name {
            case "Ssh": return "terminal"
            case "Sftp", "Ftp", "Smb", "WebDav": return "folder"
            case "Web": return "globe"
            default: return "cylinder.split.1x2"
            }
        }
    }
}

/// The picture quality of a session (ThixGate's `SessionQuality`, the levels of Matgate's engine).
enum SessionQuality: String, CaseIterable, Hashable, Sendable, Codable {
    case auto = "Auto"
    case medium = "Medium"
    case low = "Low"
    case fast = "Fast"

    init(from decoder: Decoder) throws {
        self = try LooseEnum.decode(decoder, default: .auto)
    }
}

/// How the host of a connection is reached (ThixGate's `ConnectVia`).
enum ConnectVia: String, CaseIterable, Hashable, Sendable, Codable {
    case direct = "Direct"
    case matgate = "Matgate"

    init(from decoder: Decoder) throws {
        self = try LooseEnum.decode(decoder, default: .direct)
    }
}

/// An enum of .NET written by name (System.Text.Json's `JsonStringEnumConverter`, which also reads numbers): any case, a number = its place.
enum LooseEnum {
    static func decode<T: RawRepresentable & CaseIterable>(_ decoder: Decoder, default fallback: T) throws -> T where T.RawValue == String {
        let container = try decoder.singleValueContainer()
        let all = Array(T.allCases)
        if let number = try? container.decode(Int.self) {
            return all.indices.contains(number) ? all[number] : fallback
        }

        let text = try container.decode(String.self)
        return all.first { $0.rawValue.caseInsensitiveCompare(text) == .orderedSame } ?? fallback
    }
}

/// A key of any name: the records read every key and keep the ones they do not know.
struct AnyKey: CodingKey, Hashable {
    let stringValue: String
    var intValue: Int? { nil }

    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// The fields of a JSON object read loosely: a key in any case (ThixGate writes PascalCase, a hand-made file may not), `null` = missing; what no
/// record reads is kept.
struct LooseFields {
    private let container: KeyedDecodingContainer<AnyKey>
    private let keys: [String: AnyKey]

    init(_ decoder: Decoder) throws {
        container = try decoder.container(keyedBy: AnyKey.self)
        var keys: [String: AnyKey] = [:]
        for key in container.allKeys where keys[key.stringValue.lowercased()] == nil {
            keys[key.stringValue.lowercased()] = key
        }
        self.keys = keys
    }

    func value<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T? {
        guard let key = keys[name.lowercased()], try !container.decodeNil(forKey: key) else {
            return nil
        }

        return try container.decode(T.self, forKey: key)
    }

    /// A GUID, nil when missing, `null` or empty.
    func uuid(_ name: String) throws -> UUID? {
        guard let text = try value(name, as: String.self), !text.isEmpty else {
            return nil
        }

        return UUID(uuidString: text)
    }

    /// The fields whose names are not among `known` (compared in any case), as they came.
    func others(known: [String]) throws -> [String: JSONValue] {
        let names = Set(known.map { $0.lowercased() })
        var others: [String: JSONValue] = [:]
        for key in container.allKeys where !names.contains(key.stringValue.lowercased()) {
            others[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }

        return others
    }
}

extension KeyedEncodingContainer where K == AnyKey {
    mutating func put<T: Encodable>(_ value: T, _ name: String) throws {
        try encode(value, forKey: AnyKey(name))
    }

    /// A GUID as .NET writes it (lowercase, with dashes), `null` when there is none.
    mutating func putID(_ value: UUID?, _ name: String) throws {
        if let value {
            try encode(value.uuidString.lowercased(), forKey: AnyKey(name))
        } else {
            try encodeNil(forKey: AnyKey(name))
        }
    }

    mutating func putDate(_ value: NetDate?, _ name: String) throws {
        if let value {
            try encode(value, forKey: AnyKey(name))
        } else {
            try encodeNil(forKey: AnyKey(name))
        }
    }

    mutating func putOthers(_ others: [String: JSONValue]) throws {
        for (name, value) in others.sorted(by: { $0.key < $1.key }) {
            try encode(value, forKey: AnyKey(name))
        }
    }
}

// MARK: - the records

/// A folder of the library (ThixGate's `RemoteFolder`); folders nest.
struct RemoteFolder: Identifiable, Hashable, Sendable, Codable {
    var id: UUID
    var name: String
    var parentId: UUID?
    var createDate: NetDate
    var updateDate: NetDate
    /// Fields of a newer ThixGate, kept.
    var others: [String: JSONValue] = [:]

    init(id: UUID = UUID(), name: String, parentId: UUID? = nil, createDate: NetDate = NetDate(Date()), updateDate: NetDate = NetDate(Date())) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.createDate = createDate
        self.updateDate = updateDate
    }

    static let keys = ["Id", "Name", "ParentId", "CreateDate", "UpdateDate"]

    init(from decoder: Decoder) throws {
        let fields = try LooseFields(decoder)
        id = try fields.uuid("Id") ?? UUID()
        name = try fields.value("Name") ?? ""
        parentId = try fields.uuid("ParentId")
        createDate = try fields.value("CreateDate") ?? NetDate(Date(timeIntervalSince1970: 0))
        updateDate = try fields.value("UpdateDate") ?? createDate
        others = try fields.others(known: Self.keys)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.putID(id, "Id")
        try c.put(name, "Name")
        try c.putID(parentId, "ParentId")
        try c.putDate(createDate, "CreateDate")
        try c.putDate(updateDate, "UpdateDate")
        try c.putOthers(others)
    }
}

/// A connection of the library (ThixGate's `RemoteConnection`): what it IS – never its password (that is in the keychain, `Vault`).
struct RemoteConnection: Identifiable, Hashable, Sendable, Codable {
    var id = UUID()
    var name = ""
    var protocolKind: RemoteProtocol = .rdp
    var host = ""
    /// 0: the protocol's default port.
    var port = 0
    var folderId: UUID?
    /// ThixGate's saved credentials (their passwords never come to this device); kept.
    var credentialId: UUID?
    var userName = ""
    /// RDP only.
    var domain = ""
    var notes = ""
    /// Comma separated.
    var tags = ""
    var isFavorite = false

    // RDP / VNC
    var quality: SessionQuality = .auto
    /// "auto" (follow the screen), "native" or "WxH".
    var resolution = "auto"
    /// RDP: accept the certificate without asking. ThixGate's default is true; a connection made in MatGate starts with false (`ConnectionDraft`).
    var ignoreCertificate = true
    /// RDP: the Windows keyboard layout (0x407 German, 0x409 US).
    var keyboardLayout: UInt32 = 0x407
    /// RDP: ThixGate's monitors and drives (not on iOS; kept).
    var monitors = ""
    var drives = ""
    var playSound = true

    // what ThixGate's other protocols have (kept)
    var keyFile = ""
    var url = ""
    var rootPath = ""
    var database = ""

    // Gateway
    var via: ConnectVia = .direct
    var matgateAccountId: UUID?
    var matgateConnectionId: UUID?
    /// RDP, VNC über Matgate: the session runs on Matgate (its login stays there).
    var sessionOnMatgate = false

    var lastUsed: NetDate?
    var createDate = NetDate(Date())
    var updateDate = NetDate(Date())

    // MatGate's own (ThixGate leaves them alone)
    /// "touchpad" or "direct"; nil: by the size of the screen.
    var pointerMode: String?
    /// The command key of a hardware keyboard: "ctrl" or "win"; nil: the setting of the app.
    var cmdKey: String?
    /// Video of the remote desktop (RDPGFX) once the engine has it; nil: off.
    var gfxVideo: Bool?

    /// Fields of a newer ThixGate, kept.
    var others: [String: JSONValue] = [:]

    init() {}

    /// The port that is connected to.
    var effectivePort: Int { port > 0 ? port : protocolKind.defaultPort }

    /// `host:port` as shown, the port only when it is not the protocol's.
    var address: String {
        let shownHost = host.contains(":") ? "[\(host)]" : host
        return port > 0 && port != protocolKind.defaultPort ? "\(shownHost):\(port)" : shownHost
    }

    static let keys = ["Id", "Name", "Protocol", "Host", "Port", "FolderId", "CredentialId", "UserName", "Domain", "Notes", "Tags", "IsFavorite",
                       "Quality", "Resolution", "IgnoreCertificate", "KeyboardLayout", "Monitors", "Drives", "PlaySound", "KeyFile", "Url", "RootPath",
                       "Database", "Via", "MatgateAccountId", "MatgateConnectionId", "SessionOnMatgate", "LastUsed", "CreateDate", "UpdateDate",
                       "PointerMode", "CmdKey", "GfxVideo"]

    init(from decoder: Decoder) throws {
        let f = try LooseFields(decoder)
        id = try f.uuid("Id") ?? UUID()
        name = try f.value("Name") ?? ""
        protocolKind = try f.value("Protocol") ?? .rdp
        host = try f.value("Host") ?? ""
        port = try f.value("Port") ?? 0
        folderId = try f.uuid("FolderId")
        credentialId = try f.uuid("CredentialId")
        userName = try f.value("UserName") ?? ""
        domain = try f.value("Domain") ?? ""
        notes = try f.value("Notes") ?? ""
        tags = try f.value("Tags") ?? ""
        isFavorite = try f.value("IsFavorite") ?? false
        quality = try f.value("Quality") ?? .auto
        resolution = try f.value("Resolution") ?? "auto"
        ignoreCertificate = try f.value("IgnoreCertificate") ?? true
        keyboardLayout = try f.value("KeyboardLayout") ?? 0x407
        monitors = try f.value("Monitors") ?? ""
        drives = try f.value("Drives") ?? ""
        playSound = try f.value("PlaySound") ?? true
        keyFile = try f.value("KeyFile") ?? ""
        url = try f.value("Url") ?? ""
        rootPath = try f.value("RootPath") ?? ""
        database = try f.value("Database") ?? ""
        via = try f.value("Via") ?? .direct
        matgateAccountId = try f.uuid("MatgateAccountId")
        matgateConnectionId = try f.uuid("MatgateConnectionId")
        sessionOnMatgate = try f.value("SessionOnMatgate") ?? false
        lastUsed = try f.value("LastUsed")
        createDate = try f.value("CreateDate") ?? NetDate(Date(timeIntervalSince1970: 0))
        updateDate = try f.value("UpdateDate") ?? createDate
        pointerMode = try f.value("PointerMode")
        cmdKey = try f.value("CmdKey")
        gfxVideo = try f.value("GfxVideo")
        others = try f.others(known: Self.keys)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.putID(id, "Id")
        try c.put(name, "Name")
        try c.put(protocolKind, "Protocol")
        try c.put(host, "Host")
        try c.put(port, "Port")
        try c.putID(folderId, "FolderId")
        try c.putID(credentialId, "CredentialId")
        try c.put(userName, "UserName")
        try c.put(domain, "Domain")
        try c.put(notes, "Notes")
        try c.put(tags, "Tags")
        try c.put(isFavorite, "IsFavorite")
        try c.put(quality, "Quality")
        try c.put(resolution, "Resolution")
        try c.put(ignoreCertificate, "IgnoreCertificate")
        try c.put(keyboardLayout, "KeyboardLayout")
        try c.put(monitors, "Monitors")
        try c.put(drives, "Drives")
        try c.put(playSound, "PlaySound")
        try c.put(keyFile, "KeyFile")
        try c.put(url, "Url")
        try c.put(rootPath, "RootPath")
        try c.put(database, "Database")
        try c.put(via, "Via")
        try c.putID(matgateAccountId, "MatgateAccountId")
        try c.putID(matgateConnectionId, "MatgateConnectionId")
        try c.put(sessionOnMatgate, "SessionOnMatgate")
        try c.putDate(lastUsed, "LastUsed")
        try c.putDate(createDate, "CreateDate")
        try c.putDate(updateDate, "UpdateDate")
        // MatGate's own only when set: a file of ThixGate stays as it was
        if let pointerMode { try c.put(pointerMode, "PointerMode") }
        if let cmdKey { try c.put(cmdKey, "CmdKey") }
        if let gfxVideo { try c.put(gfxVideo, "GfxVideo") }
        try c.putOthers(others)
    }
}

/// The library file (ThixGate's `LibraryData`): folders and connections; ThixGate's credentials (name, user, domain – never a password), tombstones
/// and the marks of its sync are kept as they came, so a file moved between the two loses nothing.
struct LibraryData: Hashable, Sendable, Codable {
    var folders: [RemoteFolder] = []
    var connections: [RemoteConnection] = []
    var credentials: [JSONValue] = []
    var tombstones: [JSONValue] = []
    var sync: [String: JSONValue] = [:]
    var others: [String: JSONValue] = [:]

    init(folders: [RemoteFolder] = [], connections: [RemoteConnection] = []) {
        self.folders = folders
        self.connections = connections
    }

    static let keys = ["Folders", "Connections", "Credentials", "Tombstones", "Sync"]

    init(from decoder: Decoder) throws {
        let f = try LooseFields(decoder)
        folders = try f.value("Folders") ?? []
        connections = try f.value("Connections") ?? []
        credentials = try f.value("Credentials") ?? []
        tombstones = try f.value("Tombstones") ?? []
        sync = try f.value("Sync") ?? [:]
        others = try f.others(known: Self.keys)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(folders, "Folders")
        try c.put(connections, "Connections")
        try c.put(credentials, "Credentials")
        try c.put(tombstones, "Tombstones")
        try c.put(sync, "Sync")
        try c.putOthers(others)
    }

    func folder(_ id: UUID?) -> RemoteFolder? {
        id.flatMap { id in folders.first { $0.id == id } }
    }

    func connection(_ id: UUID) -> RemoteConnection? {
        connections.first { $0.id == id }
    }

    /// The folder and every folder below it.
    func folderAndChildren(_ id: UUID) -> Set<UUID> {
        var result: Set<UUID> = [id]
        var added = true
        while added {
            added = false
            for folder in folders where folder.parentId.map(result.contains) == true && !result.contains(folder.id) {
                result.insert(folder.id)
                added = true
            }
        }

        return result
    }

    /// The path of a folder ("Büro / Labor"), the outermost first.
    func path(of id: UUID?) -> [RemoteFolder] {
        var chain: [RemoteFolder] = []
        var current = id
        while let next = folder(current), !chain.contains(where: { $0.id == next.id }) {
            chain.insert(next, at: 0)
            current = next.parentId
        }

        return chain
    }
}
