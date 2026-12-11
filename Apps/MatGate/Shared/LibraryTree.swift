import CryptoKit
import Foundation

/// Where a list of the library looks: the own library ("Auf diesem Gerät") or one of its folders, a Matgate or one of its folders (by path).
enum LibraryScope: Hashable, Sendable {
    case own(folder: UUID?)
    case matgate(account: UUID, path: String)

    /// The id of the folder in the tree (a Matgate folder: ThixGate's fixed id), nil for the top of a section.
    var folderID: UUID? {
        switch self {
        case .own(let folder): return folder
        case .matgate(let account, let path): return path.isEmpty ? nil : LibraryTree.matgateFolderID(account: account, path: path)
        }
    }
}

/// A connection in a list: one of the own library, or one of a Matgate (opened as a session on Matgate).
enum ConnectionEntry: Identifiable, Hashable, Sendable {
    case local(RemoteConnection)
    case matgate(account: UUID, item: MatgateConnectionItem)

    /// `local:<uuid>` or `matgate:<account>:<connection>` – also the id of its session.
    var id: String {
        switch self {
        case .local(let connection): return "local:" + connection.id.uuidString.lowercased()
        case .matgate(let account, let item): return "matgate:" + account.uuidString.lowercased() + ":" + item.id.uuidString.lowercased()
        }
    }

    var name: String {
        switch self {
        case .local(let connection): return connection.name
        case .matgate(_, let item): return item.name
        }
    }

    var protocolKind: RemoteProtocol {
        switch self {
        case .local(let connection): return connection.protocolKind
        case .matgate(_, let item): return item.protocolKind ?? .other(item.protocolName)
        }
    }

    /// RDP, VNC and SSH open; the others are shown, not opened ("in MatGate noch nicht"). An SSH connection of a Matgate opens as a terminal on
    /// Matgate from Matgate 0.75.0 on (`MatgateAccount.hasTerminals`; docs/MATGATE.md › 16) – an older one has none for a device token.
    var isSupported: Bool {
        if case .matgate(_, let item) = self, protocolKind.isTerminal { return item.opensTerminal }
        return protocolKind.isSupported
    }

    /// What a row says under the name: the address (a Matgate's connection: the host Matgate goes to).
    var address: String {
        switch self {
        case .local(let connection): return connection.address
        case .matgate(_, let item):
            let host = item.host.contains(":") ? "[\(item.host)]" : item.host
            let kind = item.protocolKind ?? .other(item.protocolName)
            return item.port > 0 && item.port != kind.defaultPort ? "\(host):\(item.port)" : host
        }
    }

    var isFavorite: Bool {
        if case .local(let connection) = self { return connection.isFavorite }
        return false
    }

    var local: RemoteConnection? {
        if case .local(let connection) = self { return connection }
        return nil
    }

    var isWatchOnly: Bool {
        if case .matgate(_, let item) = self { return item.isWatchOnly }
        return false
    }

    /// Searched: the name, the address, the user, the notes (and the tags of an own connection) – ThixGate's `Matches`.
    func matches(_ term: String) -> Bool {
        switch self {
        case .local(let c):
            return [c.name, c.host, c.userName, c.notes, c.tags].contains { $0.localizedCaseInsensitiveContains(term) }
        case .matgate(_, let item):
            return [item.name, item.host, item.userName, item.notes].contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }
}

/// A folder in the tree with what is below it.
struct TreeFolder: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let scope: LibraryScope
    var folders: [TreeFolder]
    var connections: [ConnectionEntry]
    /// The connections in it and below it (the number beside its name).
    var count: Int

    /// The sub-folders for an `OutlineGroup` (nil: a leaf, no chevron).
    var children: [TreeFolder]? { folders.isEmpty ? nil : folders }
}

/// A connection found in the tree, with its section and the path of its folder ("Büro / Labor").
struct LibraryHit: Identifiable, Hashable, Sendable {
    let section: TreeSection
    let path: String
    let entry: ConnectionEntry

    var id: String { entry.id }
}

/// A section of the library: the own one, then one per signed-in Matgate.
struct TreeSection: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    /// The Matgate of the section; nil for the own library.
    let account: MatgateAccount?
    var folders: [TreeFolder]
    var connections: [ConnectionEntry]
    var count: Int

    var scope: LibraryScope {
        account.map { .matgate(account: $0.id, path: "") } ?? .own(folder: nil)
    }
}

/// The library as a tree (ThixGate's `LibraryService.Tree`): the own folders with their sub-folders and connections, then the connections without a
/// folder, each level sorted by name; then every signed-in Matgate with the folders and connections of its library (from the copy on this device,
/// nothing taken over; only the protocols ThixGate knows), the Matgates by name. With a search only the connections that match and the folders above
/// them.
struct LibraryTree: Sendable {
    let sections: [TreeSection]
    private let index: [UUID: TreeFolder]

    init(library: LibraryData, accounts: [MatgateAccount], matgate: [UUID: MatgateLibrary], search: String = "") {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections = [Self.own(library, term: term)]
        for account in accounts.filter(\.isSignedIn).sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            if let section = Self.matgate(account, matgate[account.id], term: term) {
                sections.append(section)
            }
        }

        var index: [UUID: TreeFolder] = [:]
        func add(_ folders: [TreeFolder]) {
            for folder in folders {
                index[folder.id] = folder
                add(folder.folders)
            }
        }
        sections.forEach { add($0.folders) }
        self.sections = sections
        self.index = index
    }

    /// The own section.
    var own: TreeSection { sections[0] }

    /// The folders and connections directly in a scope.
    func contents(_ scope: LibraryScope) -> (folders: [TreeFolder], connections: [ConnectionEntry]) {
        if let id = scope.folderID {
            guard let folder = index[id] else { return ([], []) }
            return (folder.folders, folder.connections)
        }

        let section: TreeSection?
        switch scope {
        case .own: section = sections.first
        case .matgate(let account, _): section = sections.first { $0.account?.id == account }
        }
        return (section?.folders ?? [], section?.connections ?? [])
    }

    func folder(_ id: UUID) -> TreeFolder? {
        index[id]
    }

    /// Every connection of the tree (a search: the ones found), section by section, each with the path of its folder.
    var allConnections: [LibraryHit] {
        var result: [LibraryHit] = []
        func walk(_ section: TreeSection, _ folders: [TreeFolder], _ path: String) {
            for folder in folders {
                let inner = path.isEmpty ? folder.name : path + " / " + folder.name
                walk(section, folder.folders, inner)
                for entry in folder.connections {
                    result.append(LibraryHit(section: section, path: inner, entry: entry))
                }
            }
        }
        for section in sections {
            for entry in section.connections {
                result.append(LibraryHit(section: section, path: "", entry: entry))
            }
            walk(section, section.folders, "")
        }
        return result
    }

    /// The own favourites, by name.
    var favorites: [ConnectionEntry] {
        allConnections.map(\.entry).filter(\.isFavorite).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The fixed id of a Matgate folder in the tree, as ThixGate's `LibraryTreeRow.MatgateFolderId`: the first 16 bytes of
    /// SHA-256("{accountId:N}/{path.lower}") read as .NET's `new Guid(bytes)` (its first three parts little-endian) – the same id on every device.
    static func matgateFolderID(account: UUID, path: String) -> UUID {
        let n = account.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let hash = Array(SHA256.hash(data: Data("\(n)/\(path.lowercased())".utf8)))
        let b = [hash[3], hash[2], hash[1], hash[0], hash[5], hash[4], hash[7], hash[6]] + hash[8..<16]
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    // MARK: - building

    private static func byName(_ a: String, _ b: String) -> Bool {
        a.localizedCaseInsensitiveCompare(b) == .orderedAscending
    }

    private static func own(_ library: LibraryData, term: String) -> TreeSection {
        let folderIDs = Set(library.folders.map(\.id))
        let connections = term.isEmpty ? library.connections : library.connections.filter { ConnectionEntry.local($0).matches(term) }
        let byFolder = Dictionary(grouping: connections) { $0.folderId.flatMap { folderIDs.contains($0) ? $0 : nil } }
        let children = Dictionary(grouping: library.folders) { $0.parentId.flatMap { folderIDs.contains($0) ? $0 : nil } }
        var visited = Set<UUID>()

        func build(_ parent: UUID?) -> [TreeFolder] {
            var result: [TreeFolder] = []
            for folder in (children[parent] ?? []).sorted(by: { byName($0.name, $1.name) }) {
                // a loop of parents counts once
                guard visited.insert(folder.id).inserted else { continue }
                let sub = build(folder.id)
                let own = (byFolder[folder.id] ?? []).sorted { byName($0.name, $1.name) }.map(ConnectionEntry.local)
                let count = own.count + sub.reduce(0) { $0 + $1.count }
                if !term.isEmpty && count == 0 { continue }
                result.append(TreeFolder(id: folder.id, name: folder.name, scope: .own(folder: folder.id), folders: sub, connections: own, count: count))
            }
            return result
        }

        let folders = build(nil)
        let top = (byFolder[nil] ?? []).sorted { byName($0.name, $1.name) }.map(ConnectionEntry.local)
        return TreeSection(id: "own", title: String(localized: "On this device"), account: nil, folders: folders, connections: top,
                           count: top.count + folders.reduce(0) { $0 + $1.count })
    }

    /// A Matgate and its folders – the paths of its folders and of its connections – and connections (ThixGate's `AddMatgate`).
    private static func matgate(_ account: MatgateAccount, _ library: MatgateLibrary?, term: String) -> TreeSection? {
        let items = (library?.connections ?? []).map { item -> MatgateConnectionItem in
            var item = item
            item.opensTerminal = account.hasTerminals
            return item
        }.filter { $0.protocolKind != nil && (term.isEmpty || ConnectionEntry.matgate(account: account.id, item: $0).matches(term)) }
        if !term.isEmpty && items.isEmpty {
            return nil
        }

        func clean(_ path: String) -> String {
            path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
        }
        func parent(_ path: String) -> String {
            path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
        }

        // every folder with the folders above it; with a search only the ones on the way to a match (paths compared in any case)
        var paths: [String: String] = [:]
        let sources = (term.isEmpty ? (library?.folders ?? []).map(\.path) : []) + items.map(\.folder)
        for source in sources.map(clean) where !source.isEmpty {
            var path = source
            while !path.isEmpty, paths[path.lowercased()] == nil {
                paths[path.lowercased()] = path
                path = parent(path)
            }
        }

        let byFolder = Dictionary(grouping: items) { paths[clean($0.folder).lowercased()] != nil ? clean($0.folder).lowercased() : "" }
        let children = Dictionary(grouping: paths.values) { parent($0).lowercased() }

        func build(_ parentPath: String) -> [TreeFolder] {
            (children[parentPath] ?? []).sorted { byName($0, $1) }.map { path in
                let sub = build(path.lowercased())
                let own = (byFolder[path.lowercased()] ?? []).sorted { byName($0.name, $1.name) }.map { ConnectionEntry.matgate(account: account.id, item: $0) }
                let name = path.split(separator: "/").last.map(String.init) ?? path
                return TreeFolder(id: matgateFolderID(account: account.id, path: path), name: name, scope: .matgate(account: account.id, path: path),
                                  folders: sub, connections: own, count: own.count + sub.reduce(0) { $0 + $1.count })
            }
        }

        let folders = build("")
        let top = (byFolder[""] ?? []).sorted { byName($0.name, $1.name) }.map { ConnectionEntry.matgate(account: account.id, item: $0) }
        return TreeSection(id: account.id.uuidString, title: account.name, account: account, folders: folders, connections: top, count: items.count)
    }
}
