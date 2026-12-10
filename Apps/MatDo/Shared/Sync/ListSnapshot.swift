import Foundation
import MatKit

/// A change of a MatDo list waiting to be sent (the offline queue): the call as MatDo takes it, replayed in order. A record made here has an id of its own
/// (`local-…`) until MatDo answers with its number; later calls that name it are sent with the number (`idMap`). A create carries a `clientId`, so a
/// retry after a lost answer never makes a task twice.
struct PendingOp: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case task, project, label, none
    }

    var id = Format.newID()
    var method: String
    var path: String
    var body: JSONValue?
    /// What the answer is (`task` → it replaces the task).
    var kind: Kind
    /// The id of the record made here that the answer replaces.
    var localID: String?
    var attempts = 0

    static let localPrefix = "local-"

    static func isLocal(_ id: String?) -> Bool {
        id?.hasPrefix(localPrefix) == true
    }
}

/// What the app keeps of a list between starts (Application Support, one file per connection): the records, and what its sync needs – the cursor and
/// the queue of a MatDo list, the latest revision, the bases and the changes not pushed yet of a ThixCloud list.
struct ListSnapshot: Codable, Sendable {
    static let currentSchema = 1

    var schema = ListSnapshot.currentSchema
    var data = ListData()
    var lastSync: Date?

    // MatDo
    var cursor: String?
    var queue: [PendingOp] = []
    var idMap: [String: String] = [:]
    var me: MatDoMe?

    // ThixCloud
    var latest: Int64 = 0
    /// The version of each item as the cloud had it last (`collection/key`; null = deleted there): the base of the merge per field.
    var bases: [String: JSONValue] = [:]
    /// The items changed here and not pushed yet, with the moment of the change (a delete has no record to carry it).
    var dirty: [String: Date] = [:]
    /// The other lists of the person (`libraries`), as they came.
    var libraries: [String: JSONValue] = [:]
    /// The sync with ThixCloud was just switched on: after the first pull the settings and the inbox go up if the cloud has none.
    var linkBasics = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 0
        data = try c.decodeIfPresent(ListData.self, forKey: .data) ?? ListData()
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
        queue = try c.decodeIfPresent([PendingOp].self, forKey: .queue) ?? []
        idMap = try c.decodeIfPresent([String: String].self, forKey: .idMap) ?? [:]
        me = try c.decodeIfPresent(MatDoMe.self, forKey: .me)
        latest = try c.decodeIfPresent(Int64.self, forKey: .latest) ?? 0
        bases = try c.decodeIfPresent([String: JSONValue].self, forKey: .bases) ?? [:]
        dirty = try c.decodeIfPresent([String: Date].self, forKey: .dirty) ?? [:]
        libraries = try c.decodeIfPresent([String: JSONValue].self, forKey: .libraries) ?? [:]
        linkBasics = try c.decodeIfPresent(Bool.self, forKey: .linkBasics) ?? false
    }

    static func key(_ collection: String, _ id: String) -> String {
        "\(collection)/\(id)"
    }
}

/// Writes the snapshots one after the other, off the main thread.
actor SnapshotWriter {
    static let shared = SnapshotWriter()

    func write(_ snapshot: ListSnapshot, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // the next save tries again; the list is on the server
        }
    }

    func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
