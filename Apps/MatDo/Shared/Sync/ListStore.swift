import Foundation
import MatKit
import Observation

/// Where the sync of a list stands (the views say it in their language).
enum SyncState: Equatable, Sendable {
    case idle
    case ok
    /// No network: the changes wait on the device.
    case offline
    /// The server refused or failed (its message).
    case failed(String)
    /// The token is not accepted any more: the person signs in again.
    case signedOut
    /// The server has no API for apps (an older MatDo, a cloud without app `do`).
    case needsUpdate
}

/// What the quick add takes from the page it was opened on – defaults: what the text says wins.
struct QuickDefaults: Equatable, Sendable {
    var projectId: String?
    var sectionId: String?
    var parentId: String?
    var dueDate: LocalDate?
    var labelIds: [String] = []
}

/// The tasks of a list as the views need them, built once per change.
struct ListIndex: Sendable {
    /// Open tasks under their parent, in order.
    var children: [String: [DoTask]] = [:]
    /// Open top-level tasks of each project (and their sub-tasks under `children`).
    var byProject: [String: [DoTask]] = [:]
    var open: [DoTask] = []
    var projects: [DoProject] = []
    var labels: [DoLabel] = []
    var labelsByID: [String: DoLabel] = [:]
    var projectsByID: [String: DoProject] = [:]
    /// Archived projects (not in the lists; MatDo's archive).
    var archived: [DoProject] = []

    init() {}

    init(_ data: ListData) {
        open = data.tasks.values.filter { !$0.isCompleted }.sorted(by: ListIndex.order)
        for task in open {
            if let parent = task.parentId, data.tasks[parent].map({ !$0.isCompleted }) == true {
                children[parent, default: []].append(task)
            } else {
                byProject[task.projectId ?? "", default: []].append(task)
            }
        }

        projects = data.projects.values.filter { !$0.isArchived }.sorted { a, b in
            if a.isInbox != b.isInbox { return a.isInbox }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        archived = data.projects.values.filter(\.isArchived).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        labels = data.labels.values.sorted { ($0.sortOrder, $0.name.lowercased()) < ($1.sortOrder, $1.name.lowercased()) }
        labelsByID = data.labels
        projectsByID = data.projects
    }

    /// The order within a list: the order of the project, then when it was made.
    static func order(_ a: DoTask, _ b: DoTask) -> Bool {
        if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
        return (a.createdAt ?? .distantPast, a.id) < (b.createdAt ?? .distantPast, b.id)
    }

    /// The order of a list of days: date, time (none last), priority.
    static func byDue(_ a: DoTask, _ b: DoTask) -> Bool {
        let da = a.dueDate ?? LocalDate(9999, 12, 31)!
        let db = b.dueDate ?? LocalDate(9999, 12, 31)!
        if da != db { return da < db }
        let ta = a.dueTime?.minutes ?? 10_000
        let tb = b.dueTime?.minutes ?? 10_000
        if ta != tb { return ta < tb }
        if a.priority != b.priority { return a.priority < b.priority }
        return order(a, b)
    }
}

/// One list of tasks – a ThixCloud list, a MatDo or a list on this iPhone – kept on the device and in sync: every change is made here at once (it works
/// offline) and goes to the server by the sync. **MatDo**: the change feed (`changes?since=`, a full one replaces everything), the offline queue of calls
/// replayed in order, `events` while the app is in front. **ThixCloud**: the items of app `do` (changes, the long poll while in front, push); a push that
/// lost is merged per field against its base and pushed again; check-offs follow MatDo's rules (`ListData`). A 401 signs the list out with a message.
/// **This iPhone** (`local`): a ThixCloud list without the sync – the same records, changed by the same code (`keepsRecords`), nothing to push.
@MainActor
@Observable
final class ListStore {
    let connection: Connection
    private(set) var data = ListData()
    private(set) var index = ListIndex()
    private(set) var state: SyncState = .idle
    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    /// Changes not on the server yet.
    private(set) var pending = 0
    private(set) var me: MatDoMe?
    /// A change the server refused (its message), shown once.
    var message: String?

    /// The day and the moment (tests set them).
    @ObservationIgnored var today: () -> LocalDate = { LocalDate.today() }
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored let session: URLSession
    @ObservationIgnored private var snapshot = ListSnapshot()
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    /// `me` was read since the start.
    @ObservationIgnored private var meRead = false
    /// The last write of the snapshot: the next one waits for it (the order on disk is the order of the changes), `flush` too.
    @ObservationIgnored private var writing: Task<Void, Never>?
    /// The list was removed: nothing is written any more.
    @ObservationIgnored private var forgotten = false
    /// Called after every change of the data (notifications, the badge).
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var tokenProvider: () -> String?

    /// A list on this iPhone that syncs with ThixCloud.
    var isCloud: Bool { connection.syncsWithCloud }
    var isMatDo: Bool { connection.kind == .matdo }
    /// A list on this iPhone (synced with ThixCloud or not).
    var isLocal: Bool { connection.kind == .local }
    /// On this iPhone only: nothing to sync.
    var isUnsynced: Bool { isLocal && !isCloud }
    /// The records themselves are what changes (a list on this iPhone: FORMAT.md); a MatDo list sends calls instead.
    var keepsRecords: Bool { isLocal }
    var device: String { Connections.deviceName }
    var person: String { me?.name ?? connection.accountName ?? device }

    static let userAgent = "MatDo/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0") (ios)"

    /// - Parameter folder: where the snapshot is kept (nil: only in memory, the tests).
    init(connection: Connection, session: URLSession? = nil, folder: URL? = ListStore.defaultFolder, token: (() -> String?)? = nil) {
        self.connection = connection
        self.session = session ?? Connections.session(for: connection)
        let id = connection.id
        tokenProvider = token ?? { Connections.token(for: id) }
        file = folder?.appendingPathComponent(Self.fileName(connection.id))
        if let file, let bytes = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(ListSnapshot.self, from: bytes),
           stored.schema == ListSnapshot.currentSchema {
            snapshot = stored
        }

        if isUnsynced && (snapshot.data.projects[DoProject.inboxID] == nil || snapshot.data.settings == nil) {
            // a new list on this iPhone: its inbox `inbox` and MatDo's keywords at once (with the sync on they wait for the cloud: it may have them)
            ensureBasics()
            save()
        }

        publish()
    }

    nonisolated static func fileName(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) + ".json"
    }

    /// Moves the snapshot of a list into another folder (a ThixCloud list of 0.1 became a list on this iPhone); one already there stays.
    nonisolated static func moveSnapshot(of id: String, from: URL, to: URL) {
        let source = from.appendingPathComponent(fileName(id))
        let target = to.appendingPathComponent(fileName(id))
        guard source != target, FileManager.default.fileExists(atPath: source.path), !FileManager.default.fileExists(atPath: target.path) else { return }
        try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: source, to: target)
    }

    /// Where the snapshots of the MatDo lists are kept (the app's Application Support).
    nonisolated static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lists")
    }

    /// Where the lists on this iPhone are kept: Application Support in the app group (their one copy; shared with the widgets).
    nonisolated static var localFolder: URL {
        AppGroup.applicationSupport.appendingPathComponent("Lists", isDirectory: true)
    }

    nonisolated static func folder(for kind: Connection.Kind) -> URL {
        kind == .local ? localFolder : defaultFolder
    }

    /// The file of the list (nil: only in memory).
    var fileURL: URL? { file }

    /// Forgets what is kept of the list (the connection was removed; a list on this iPhone is deleted with it).
    func forget() {
        stopLive()
        forgotten = true
        if let file {
            let previous = writing
            writing = Task {
                await previous?.value
                await SnapshotWriter.shared.remove(file)
            }
        }
    }

    private func save() {
        guard let file, !forgotten else { return }
        let copy = snapshot
        let previous = writing
        writing = Task {
            await previous?.value
            await SnapshotWriter.shared.write(copy, to: file)
        }
    }

    /// Waits until what was changed is on disk (before a list is removed after a move, the tests).
    func flush() async {
        await writing?.value
    }

    private func publish() {
        data = snapshot.data
        index = ListIndex(snapshot.data)
        pending = isCloud ? snapshot.dirty.count : isMatDo ? snapshot.queue.count : 0
        lastSync = snapshot.lastSync
        me = snapshot.me
        onChange?()
    }

    /// Saved and shown after a change of this device, then sent.
    private func changed() {
        save()
        publish()
        Task { await sync() }
    }

    // MARK: - sync

    /// Brings the list up to date both ways. A second call while one runs waits for it and runs once more.
    func sync() async {
        if let running = syncTask {
            syncAgain = true
            await running.value
            return
        }

        let task = Task { await self.runSyncs() }
        syncTask = task
        await task.value
        syncTask = nil
    }

    private func runSyncs() async {
        repeat {
            syncAgain = false
            await syncOnce()
        } while syncAgain && state != .signedOut
    }

    private func syncOnce() async {
        if isUnsynced {
            // nothing to sync: the list is only here
            state = .ok
            return
        }

        guard let token = tokenProvider(), let server = connection.serverURL else {
            state = .signedOut
            return
        }

        isSyncing = true
        defer { isSyncing = false }
        do {
            if isCloud {
                try await syncCloud(MatCloudClient(server: server, token: token, userAgent: Self.userAgent, session: session))
            } else {
                try await syncMatDo(MatDoAPI(server: server, token: token, session: session))
            }

            snapshot.lastSync = now()
            state = .ok
        } catch {
            handle(error)
        }

        save()
        publish()
    }

    private func handle(_ error: Error) {
        if let error = error as? MatAPIError {
            switch error.status {
            case 401:
                state = .signedOut
                Connections.signOut(connection.id)
                stopLive()
            case 404:
                state = .needsUpdate
            case 0, 408, 429, 500...:
                state = .offline
            default:
                state = .failed(error.message)
            }
        } else if error is URLError {
            state = .offline
        } else if error is CancellationError {
            return
        } else {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: MatDo

    private func syncMatDo(_ api: MatDoAPI) async throws {
        guard try await replayQueue(api) else {
            return
        }

        if snapshot.me == nil || snapshot.cursor == nil || !meRead {
            // once per start too: an updated MatDo brings new features (teams, the rotation)
            snapshot.me = try await api.me()
            meRead = true
        }

        let changes = try await api.changes(since: snapshot.cursor)
        // a change made meanwhile is applied first: what the feed says of it is older than what MatDo answers to the change
        guard snapshot.queue.isEmpty else {
            syncAgain = true
            return
        }

        apply(changes)
    }

    /// Sends the queue in order; true when it is empty. A network failure or a 5xx stops it (sent again later); a refusal (4xx) drops that change
    /// with MatDo's message; 401 throws.
    private func replayQueue(_ api: MatDoAPI) async throws -> Bool {
        while let op = snapshot.queue.first {
            guard let call = resolve(op) else {
                drop(op)
                continue
            }

            do {
                let answer = try await api.call(call.method, call.path, body: call.body)
                snapshot.queue.removeAll { $0.id == op.id }
                applyAnswer(op, answer)
            } catch let error as MatAPIError where (400..<500).contains(error.status) && ![401, 408, 429].contains(error.status) {
                if !(op.method == "DELETE" && error.status == 404) {
                    message = error.message
                }

                drop(op)
            } catch let error as MatAPIError {
                bump(op)
                throw error
            } catch {
                bump(op)
                throw error
            }

            publish()
        }

        return true
    }

    private func bump(_ op: PendingOp) {
        if let index = snapshot.queue.firstIndex(where: { $0.id == op.id }) {
            snapshot.queue[index].attempts += 1
        }
    }

    /// A change that cannot be sent goes, and what it made here with it.
    private func drop(_ op: PendingOp) {
        snapshot.queue.removeAll { $0.id == op.id }
        if let local = op.localID {
            switch op.kind {
            case .task: snapshot.data.tasks.removeValue(forKey: local)
            case .project: snapshot.data.projects.removeValue(forKey: local)
            case .label: snapshot.data.labels.removeValue(forKey: local)
            case .none: break
            }
        }

        // what the refused change did here is taken back by reading the whole list again (the feed would not bring an unchanged record)
        snapshot.cursor = nil
    }

    /// The call with the numbers of what MatDo made meanwhile; nil when it still names a record that never reached MatDo.
    private func resolve(_ op: PendingOp) -> PendingOp? {
        var call = op
        call.path = op.path.split(separator: "/").map { part in snapshot.idMap[String(part)] ?? String(part) }.joined(separator: "/")
        if call.path.contains(PendingOp.localPrefix) {
            return nil
        }

        if let body = op.body {
            var unresolved = false
            call.body = mapIDs(body, unresolved: &unresolved)
            if unresolved {
                return nil
            }
        }

        return call
    }

    private func mapIDs(_ value: JSONValue, unresolved: inout Bool) -> JSONValue {
        switch value {
        case .string(let text) where PendingOp.isLocal(text):
            if let mapped = snapshot.idMap[text] {
                return .string(mapped)
            }

            unresolved = true
            return value
        case .array(let items):
            return .array(items.map { mapIDs($0, unresolved: &unresolved) })
        case .object(let object):
            return .object(object.mapValues { mapIDs($0, unresolved: &unresolved) })
        default:
            return value
        }
    }

    private func applyAnswer(_ op: PendingOp, _ answer: JSONValue?) {
        guard let answer, answer["id"]?.text != nil else {
            return
        }

        switch op.kind {
        case .task:
            guard let task = DoTask(json: answer) else { return }
            if let local = op.localID {
                rename(local, to: task.id)
            }

            // deleted here meanwhile (its DELETE waits in the queue): MatDo's answer to an earlier change must not bring it back
            guard !waitsForDelete(task) else { return }
            snapshot.data.tasks[task.id] = task
        case .project:
            guard let project = DoProject(json: answer) else { return }
            if let local = op.localID {
                if op.path.hasSuffix("/sections") {
                    // a section made here: the one of that name in MatDo's answer
                    let name = op.body?["name"]?.string ?? ""
                    if let section = project.sections.last(where: { $0.name == name }) {
                        rename(local, to: section.id)
                    }
                } else {
                    rename(local, to: project.id)
                }
            }

            snapshot.data.projects[project.id] = project
        case .label:
            guard let label = DoLabel(json: answer) else { return }
            if let local = op.localID {
                rename(local, to: label.id)
            }

            snapshot.data.labels[label.id] = label
        case .none:
            break
        }
    }

    /// A `DELETE` of that task (or of a task above it) is still to be sent.
    private func waitsForDelete(_ task: DoTask) -> Bool {
        let deleting = Set(snapshot.queue.filter { $0.method == "DELETE" && $0.path.hasPrefix("tasks/") }.map { op in
            let named = String(op.path.dropFirst("tasks/".count))
            return snapshot.idMap[named] ?? named
        })
        guard !deleting.isEmpty else { return false }
        if deleting.contains(task.id) { return true }
        var current = task.parentId
        var seen: Set<String> = []
        while let step = current, seen.insert(step).inserted {
            if deleting.contains(step) { return true }
            current = snapshot.data.tasks[step]?.parentId
        }

        return false
    }

    /// A record made here got its number in MatDo: every reference to it follows.
    private func rename(_ local: String, to id: String) {
        snapshot.idMap[local] = id
        snapshot.data.tasks.removeValue(forKey: local)
        snapshot.data.projects.removeValue(forKey: local)
        snapshot.data.labels.removeValue(forKey: local)
        for (key, var task) in snapshot.data.tasks {
            var touched = false
            if task.parentId == local { task.parentId = id; touched = true }
            if task.projectId == local { task.projectId = id; touched = true }
            if task.sectionId == local { task.sectionId = id; touched = true }
            if task.labels.contains(local) { task.labels = task.labels.map { $0 == local ? id : $0 }; touched = true }
            if touched { snapshot.data.tasks[key] = task }
        }
    }

    private func apply(_ changes: MatDoChanges) {
        if changes.full {
            var fresh = ListData()
            changes.projects.forEach { fresh.projects[$0.id] = $0 }
            changes.labels.forEach { fresh.labels[$0.id] = $0 }
            changes.tasks.forEach { fresh.tasks[$0.id] = $0 }
            fresh.settings = changes.settings ?? snapshot.data.settings
            snapshot.data = fresh
        } else {
            // a record may come twice: the newer revision stays
            for p in changes.projects where (snapshot.data.projects[p.id]?.revision ?? .min) <= p.revision { snapshot.data.projects[p.id] = p }
            for l in changes.labels where (snapshot.data.labels[l.id]?.revision ?? .min) <= l.revision { snapshot.data.labels[l.id] = l }
            for t in changes.tasks where (snapshot.data.tasks[t.id]?.revision ?? .min) <= t.revision { snapshot.data.tasks[t.id] = t }
            if let settings = changes.settings {
                snapshot.data.settings = settings
            }

            for entry in changes.deleted {
                switch entry.kind {
                case "task": snapshot.data.tasks.removeValue(forKey: entry.id)
                case "project": snapshot.data.projects.removeValue(forKey: entry.id)
                case "label": snapshot.data.labels.removeValue(forKey: entry.id)
                default: break
                }
            }
        }

        if snapshot.data.settings == nil, let keywords = snapshot.me?.keywords {
            snapshot.data.settings = DoSettings(fields: ["id": "settings", "keywords": keywords])
        }

        if let cursor = changes.cursor {
            snapshot.cursor = cursor
        }
    }

    private func enqueue(_ op: PendingOp) {
        snapshot.queue.append(op)
    }

    // MARK: ThixCloud

    private static let collections: Set<String> = ["projects", "labels", "tasks", "settings"]

    private func syncCloud(_ client: MatCloudClient) async throws {
        let (items, latest) = try await client.allChanges(since: snapshot.latest)
        for item in items {
            applyRemote(item)
        }

        snapshot.latest = max(snapshot.latest, latest)
        if snapshot.linkBasics {
            // the sync was just switched on: the settings and the inbox of this list go up only when the cloud has none (no base after the pull)
            if snapshot.bases[ListSnapshot.key("settings", "settings")] == nil, snapshot.data.settings != nil {
                dirty("settings", ["settings"])
            }

            if snapshot.bases[ListSnapshot.key("projects", DoProject.inboxID)] == nil, snapshot.data.projects[DoProject.inboxID] != nil {
                dirty("projects", [DoProject.inboxID])
            }

            snapshot.linkBasics = false
        }

        ensureBasics()
        publish()
        try await push(client)
    }

    /// A ThixCloud list has its inbox `inbox` (FORMAT.md) and the keywords of a new MatDo account – made once the cloud was read without them (two devices
    /// that do it at once write the same record); another project with `isInbox` gives its tasks to `inbox` and goes.
    private func ensureBasics() {
        if snapshot.data.projects[DoProject.inboxID] == nil {
            let inbox = DoProject.new(name: "Eingang", isInbox: true, sortOrder: 0, by: device, now: now())
            snapshot.data.projects[inbox.id] = inbox
            dirty("projects", [inbox.id])
        }

        let adopted = snapshot.data.adoptStrayInboxes(now: now(), device: device)
        dirty("tasks", adopted.tasks)
        for project in adopted.projects {
            dirty("projects", [project])
        }

        if snapshot.data.settings == nil {
            snapshot.data.settings = DoSettings.defaults(by: device, now: now())
            dirty("settings", ["settings"])
        }
    }

    private func record(_ collection: String, _ id: String) -> [String: JSONValue]? {
        switch collection {
        case "projects": return snapshot.data.projects[id]?.fields
        case "labels": return snapshot.data.labels[id]?.fields
        case "tasks": return snapshot.data.tasks[id]?.fields
        case "settings": return snapshot.data.settings?.fields
        default: return nil
        }
    }

    private func setRecord(_ collection: String, _ id: String, _ fields: [String: JSONValue]?) {
        switch collection {
        case "projects": snapshot.data.projects[id] = fields.map(DoProject.init(fields:))
        case "labels": snapshot.data.labels[id] = fields.map(DoLabel.init(fields:))
        case "tasks": snapshot.data.tasks[id] = fields.map(DoTask.init(fields:))
        case "settings": snapshot.data.settings = fields.map(DoSettings.init(fields:))
        default: break
        }
    }

    private func applyRemote(_ item: SyncItem) {
        let key = ListSnapshot.key(item.collection, item.key)
        let remote = item.isDeleted ? nil : item.data.flatMap { try? JSONValue.parse($0) }?.object
        if !item.isDeleted && remote == nil {
            return
        }

        if item.collection == "libraries" {
            snapshot.libraries[item.key] = remote.map(JSONValue.object)
            return
        }

        guard Self.collections.contains(item.collection) else {
            return
        }

        if snapshot.dirty[key] != nil {
            let local = record(item.collection, item.key)
            if let remote, let local {
                var merged = Merge.merge(base: snapshot.bases[key]?.object, mine: local, theirs: remote)
                let moment = max(now(), item.updatedAt.addingTimeInterval(0.001))
                merged["revision"] = .int(max(remote["revision"]?.int ?? 0, local["revision"]?.int ?? 0) + 1)
                merged["updatedAt"] = .string(ISODate.format(moment))
                merged["updatedBy"] = .string(device)
                setRecord(item.collection, item.key, merged)
                snapshot.dirty[key] = moment
            } else if remote == nil && local == nil {
                snapshot.dirty.removeValue(forKey: key)
            }
            // otherwise a delete meets a change: the push decides (the later one wins)
        } else {
            setRecord(item.collection, item.key, remote)
        }

        snapshot.bases[key] = remote.map(JSONValue.object) ?? .null
    }

    private func push(_ client: MatCloudClient) async throws {
        var round = 0
        while !snapshot.dirty.isEmpty && round < 4 {
            round += 1
            var items: [SyncItem] = []
            for (key, moment) in snapshot.dirty {
                let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                if let fields = record(parts[0], parts[1]) {
                    let updated = fields["updatedAt"]?.string.flatMap(ISODate.parse) ?? moment
                    items.append(SyncItem(collection: parts[0], key: parts[1], data: JSONValue.object(fields).jsonText, updatedAt: updated))
                } else {
                    items.append(SyncItem(collection: parts[0], key: parts[1], data: nil, updatedAt: moment, isDeleted: true))
                }
            }

            let pushed = try await client.push(items)
            for key in pushed.tooLong {
                if let item = items.first(where: { $0.key == key }) {
                    snapshot.dirty.removeValue(forKey: ListSnapshot.key(item.collection, key))
                }
            }

            for result in pushed.results {
                let key = ListSnapshot.key(result.collection, result.key)
                guard let sent = items.first(where: { $0.collection == result.collection && $0.key == result.key }) else { continue }
                if result.applied {
                    let current = record(result.collection, result.key).map { JSONValue.object($0).jsonText }
                    // changed again while it was on the way: it stays to be pushed
                    if current == sent.data {
                        snapshot.dirty.removeValue(forKey: key)
                    }

                    snapshot.bases[key] = sent.data.flatMap { try? JSONValue.parse($0) } ?? .null
                } else if let current = result.current {
                    lost(key, collection: result.collection, id: result.key, current: current)
                }
            }

            publish()
        }
    }

    /// A push that lost: the winner comes in; what this device changed against its base is merged into it and pushed again.
    private func lost(_ key: String, collection: String, id: String, current: SyncItem) {
        let remote = current.isDeleted ? nil : current.data.flatMap { try? JSONValue.parse($0) }?.object
        let base = snapshot.bases[key]?.object
        snapshot.bases[key] = remote.map(JSONValue.object) ?? .null
        guard let remote else {
            setRecord(collection, id, nil)
            snapshot.dirty.removeValue(forKey: key)
            return
        }

        guard let local = record(collection, id) else {
            setRecord(collection, id, remote)
            snapshot.dirty.removeValue(forKey: key)
            return
        }

        var merged = Merge.merge(base: base, mine: local, theirs: remote)
        if Merge.sameContent(merged, remote) {
            setRecord(collection, id, remote)
            snapshot.dirty.removeValue(forKey: key)
            return
        }

        let moment = max(now(), current.updatedAt.addingTimeInterval(0.001))
        merged["revision"] = .int(max(remote["revision"]?.int ?? 0, local["revision"]?.int ?? 0) + 1)
        merged["updatedAt"] = .string(ISODate.format(moment))
        merged["updatedBy"] = .string(device)
        setRecord(collection, id, merged)
        snapshot.dirty[key] = moment
    }

    // MARK: switching the sync with ThixCloud

    /// Before the sync with ThixCloud is switched on: every record of the list is to be pushed (no base: what the cloud has of the same record is merged
    /// per field on the pull, this device's fields win); the settings and an inbox without sections only if the cloud has none (`linkBasics`), so the
    /// keywords of the account stay. Saved; the store of the list with the sync on reads it.
    func prepareCloudLink() async {
        let moment = now()
        snapshot.latest = 0
        snapshot.bases = [:]
        snapshot.dirty = [:]
        snapshot.libraries = [:]
        snapshot.lastSync = nil
        for project in snapshot.data.projects.values where !(project.id == DoProject.inboxID && project.sections.isEmpty) {
            snapshot.dirty[ListSnapshot.key("projects", project.id)] = moment
        }

        for id in snapshot.data.labels.keys { snapshot.dirty[ListSnapshot.key("labels", id)] = moment }
        for id in snapshot.data.tasks.keys { snapshot.dirty[ListSnapshot.key("tasks", id)] = moment }
        snapshot.linkBasics = true
        save()
        await flush()
    }

    /// The sync is switched off: the list stays on this iPhone as it is, what the cloud sync kept goes. Saved.
    func dropCloudState() async {
        stopLive()
        snapshot.latest = 0
        snapshot.bases = [:]
        snapshot.dirty = [:]
        snapshot.libraries = [:]
        snapshot.linkBasics = false
        snapshot.lastSync = nil
        save()
        await flush()
    }

    /// Marks items to be pushed (a list on this iPhone pushes nothing).
    private func dirty(_ collection: String, _ ids: [String]) {
        guard isCloud else { return }
        for id in ids {
            snapshot.dirty[ListSnapshot.key(collection, id)] = now()
        }
    }

    // MARK: - live while the app is in front

    /// MatDo: `events` (and every 30 s); ThixCloud: the long poll. Stopped when the app goes to the background. A list on this iPhone has nothing to wait for.
    func startLive() {
        guard liveTask == nil, state != .signedOut, !isUnsynced else {
            return
        }

        liveTask = Task { [weak self] in
            await self?.liveLoop()
        }
    }

    func stopLive() {
        liveTask?.cancel()
        liveTask = nil
    }

    private func liveLoop() async {
        while !Task.isCancelled {
            await sync()
            if state == .signedOut || Task.isCancelled {
                break
            }

            guard let token = tokenProvider(), let server = connection.serverURL else {
                break
            }

            if isCloud {
                let client = MatCloudClient(server: server, token: token, userAgent: Self.userAgent, session: session)
                while !Task.isCancelled {
                    do {
                        let latest = try await client.wait(since: snapshot.latest, timeout: 25)
                        if latest > snapshot.latest || !snapshot.dirty.isEmpty {
                            await sync()
                        }
                    } catch {
                        if (error as? MatAPIError)?.status == 401 {
                            handle(error)
                            return
                        }

                        try? await Task.sleep(nanoseconds: 15_000_000_000)
                        break
                    }
                }
            } else {
                let api = MatDoAPI(server: server, token: token, session: session)
                if me?.has("events") == true {
                    try? await api.events { [weak self] in await self?.sync() }
                }

                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    // MARK: - changes of this device

    /// Whether a task may be changed here (a record of a newer format is only shown).
    func canEdit(_ id: String) -> Bool {
        data.tasks[id].map { !$0.isReadOnly } ?? false
    }

    /// The id a record has now: one made here (`local-…`) has MatDo's number once MatDo answered (a task a shortcut made a moment ago).
    func currentID(_ id: String) -> String {
        if data.tasks[id] != nil || data.projects[id] != nil || data.labels[id] != nil {
            return id
        }

        return snapshot.idMap[id] ?? id
    }

    /// The quick add: the text read by the parser (MatDo: by MatDo – the task shown at once is the local parser's, MatDo's answer replaces it), with the
    /// defaults of the page. Answers the id of the new task. `off` = kinds the text is not read for (the x of a chip, a choice made by hand): MatDo's
    /// `tasks/quick` cannot be told so, so such a task goes to MatDo as fields (`POST tasks`) as this parser read it – with MatDo's keywords, which the
    /// list has.
    @discardableResult
    func quickAdd(_ text: String, defaults: QuickDefaults = QuickDefaults(), off: Set<TokenKind> = []) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let result = localParse(trimmed, off: off)
        var task = DoTask.new(content: result.title.isEmpty ? trimmed : result.title, projectId: nil, by: device, now: now())
        let project = result.project.flatMap { snapshot.data.project(named: $0) }
        task.projectId = project?.id ?? defaults.projectId ?? snapshot.data.inbox?.id
        if let name = result.section, let section = snapshot.data.projects[task.projectId ?? ""]?.sections.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            task.sectionId = section.id
        } else if project == nil || project?.id == defaults.projectId {
            task.sectionId = defaults.sectionId
            task.parentId = defaults.parentId
        }

        task.priority = result.priority ?? 4
        task.dueDate = result.dueDate ?? defaults.dueDate
        task.dueTime = result.dueTime
        task.recurrence = result.recurrence
        task.recurrenceText = result.recurrenceText
        task.deadlineDate = result.deadline
        task.description = result.description
        task.sortOrder = snapshot.data.nextSortOrder(projectId: task.projectId)
        var labelIDs = defaults.labelIds
        var newLabels: [DoLabel] = []
        for name in result.labels {
            if let label = snapshot.data.label(named: name) ?? newLabels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                if !labelIDs.contains(label.id) { labelIDs.append(label.id) }
            } else if keepsRecords {
                let label = DoLabel.new(name: name, sortOrder: snapshot.data.labels.count + newLabels.count, by: device, now: now())
                newLabels.append(label)
                labelIDs.append(label.id)
            } else if !off.isEmpty {
                // MatDo makes the labels of a `tasks/quick` itself; a task sent as fields needs them made first
                labelIDs.append(addLabel(name: name, color: "#808080"))
            }
        }

        task.labels = labelIDs
        if keepsRecords {
            for label in newLabels {
                snapshot.data.labels[label.id] = label
            }

            snapshot.data.tasks[task.id] = task
            dirty("labels", newLabels.map(\.id))
            dirty("tasks", [task.id])
        } else {
            let clientID = Format.newID()
            task.fields["id"] = .string(PendingOp.localPrefix + clientID)
            snapshot.data.tasks[task.id] = task
            if off.isEmpty {
                var body: [String: JSONValue] = ["text": .string(trimmed), "clientId": .string(clientID)]
                if let projectId = defaults.projectId { body["projectId"] = .string(projectId) }
                if let sectionId = defaults.sectionId { body["sectionId"] = .string(sectionId) }
                if let parentId = defaults.parentId { body["parentId"] = .string(parentId) }
                if let due = defaults.dueDate { body["dueDate"] = .string(due.iso) }
                enqueue(PendingOp(method: "POST", path: "tasks/quick", body: .object(body), kind: .task, localID: task.id))
                if !defaults.labelIds.isEmpty {
                    enqueue(PendingOp(method: "PATCH", path: "tasks/\(task.id)", body: ["labels": .array(task.labels.map(JSONValue.string))], kind: .task))
                }
            } else {
                var body = task.fields
                for key in ["id", "revision", "updatedAt", "updatedBy", "createdAt", "comments", "completions", "formatVersion"] {
                    body.removeValue(forKey: key)
                }

                body["clientId"] = .string(clientID)
                enqueue(PendingOp(method: "POST", path: "tasks", body: .object(body), kind: .task, localID: task.id))
            }
        }

        changed()
        return task.id
    }

    /// A task from fields (MatDo: `POST tasks` with a clientId).
    @discardableResult
    func addTask(_ draft: DoTask) -> String {
        var task = draft
        task.stamp(by: device, at: now())
        if task.projectId == nil {
            task.projectId = snapshot.data.inbox?.id
        }

        if keepsRecords {
            snapshot.data.tasks[task.id] = task
            dirty("tasks", [task.id])
        } else {
            let clientID = Format.newID()
            task.fields["id"] = .string(PendingOp.localPrefix + clientID)
            snapshot.data.tasks[task.id] = task
            var body = task.fields
            for key in ["id", "revision", "updatedAt", "updatedBy", "createdAt", "comments", "completions", "formatVersion"] {
                body.removeValue(forKey: key)
            }

            body["clientId"] = .string(clientID)
            enqueue(PendingOp(method: "POST", path: "tasks", body: .object(body), kind: .task, localID: task.id))
        }

        changed()
        return task.id
    }

    /// Changes fields of a task (`null` clears; `labels` = the full list of ids).
    func update(_ id: String, _ changes: [String: JSONValue]) {
        guard var task = snapshot.data.tasks[id], !task.isReadOnly, !changes.isEmpty else {
            return
        }

        let moves = changes.keys.contains { ["projectId", "sectionId", "parentId"].contains($0) }
        var rest = changes
        if moves {
            let projectId = changes["projectId"].map(\.text) ?? task.projectId
            let sectionId = changes["sectionId"].map(\.text) ?? (changes["projectId"] != nil ? nil : task.sectionId)
            let parentId = changes["parentId"].map(\.text) ?? (changes["projectId"] != nil ? nil : task.parentId)
            snapshot.data.move(id, projectId: projectId, sectionId: sectionId, parentId: parentId, now: now(), device: device).forEach { markTask($0) }
            task = snapshot.data.tasks[id] ?? task
            rest.removeValue(forKey: "projectId")
            rest.removeValue(forKey: "sectionId")
            rest.removeValue(forKey: "parentId")
            if !keepsRecords {
                var body: [String: JSONValue] = ["projectId": .optional(projectId), "sectionId": .optional(sectionId), "parentId": .optional(parentId)]
                body.merge(rest) { _, new in new }
                enqueue(PendingOp(method: "PATCH", path: "tasks/\(id)", body: .object(body), kind: .task))
                rest = [:]
            }
        }

        if !rest.isEmpty {
            for (key, value) in rest {
                task.fields[key] = value
            }

            task.stamp(by: device, at: now())
            snapshot.data.tasks[id] = task
            if keepsRecords {
                dirty("tasks", [id])
            } else {
                enqueue(PendingOp(method: "PATCH", path: "tasks/\(id)", body: .object(rest), kind: .task))
            }
        }

        changed()
    }

    private func markTask(_ id: String) {
        if keepsRecords {
            dirty("tasks", [id])
        }
    }

    func complete(_ id: String) {
        let ids = snapshot.data.complete(id, today: today(), now: now(), by: person, device: device)
        guard !ids.isEmpty else { return }
        if keepsRecords {
            dirty("tasks", ids)
        } else {
            enqueue(PendingOp(method: "POST", path: "tasks/\(id)/complete", kind: .task))
        }

        changed()
    }

    func reopen(_ id: String) {
        let ids = snapshot.data.reopen(id, now: now(), device: device)
        guard !ids.isEmpty else { return }
        if keepsRecords {
            dirty("tasks", ids)
        } else {
            enqueue(PendingOp(method: "POST", path: "tasks/\(id)/reopen", kind: .task))
        }

        changed()
    }

    func delete(_ id: String) {
        let ids = snapshot.data.deleteTask(id)
        guard !ids.isEmpty else { return }
        if keepsRecords {
            dirty("tasks", ids)
        } else {
            enqueue(PendingOp(method: "DELETE", path: "tasks/\(id)", kind: .none))
        }

        changed()
    }

    /// The choice of the schedule sheet (`Schedule.resolve` made it): only the fields that change – a local list changes the record, MatDo gets a
    /// `PATCH` of `dueDate`/`dueTime`/`recurrence`/`recurrenceText` (queued offline as every change).
    func schedule(_ id: String, _ value: DueValue) {
        guard let task = snapshot.data.tasks[id] else { return }
        update(id, Schedule.changes(task, to: value))
    }

    /// A new date from a menu (today, tomorrow …); none removes the time and the repetition too.
    func setDue(_ id: String, _ date: LocalDate?) {
        guard snapshot.data.tasks[id] != nil else { return }
        snapshot.data.setDue(id, date, now: now(), device: device)
        if keepsRecords {
            dirty("tasks", [id])
        } else {
            var body: [String: JSONValue] = ["dueDate": .optional(date?.iso)]
            if date == nil {
                body["dueTime"] = .null
                body["recurrence"] = .null
                body["recurrenceText"] = .null
            }

            enqueue(PendingOp(method: "PATCH", path: "tasks/\(id)", body: .object(body), kind: .task))
        }

        changed()
    }

    func addComment(_ taskID: String, text: String) {
        guard var task = snapshot.data.tasks[taskID], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        task.comments = task.comments + [DoComment(author: person, text: text, at: now())]
        task.stamp(by: device, at: now())
        snapshot.data.tasks[taskID] = task
        if keepsRecords {
            dirty("tasks", [taskID])
        } else {
            enqueue(PendingOp(method: "POST", path: "tasks/\(taskID)/comments", body: ["text": .string(text)], kind: .task))
        }

        changed()
    }

    func deleteComment(_ taskID: String, commentID: String) {
        guard var task = snapshot.data.tasks[taskID] else { return }
        task.comments = task.comments.filter { $0.id != commentID }
        task.stamp(by: device, at: now())
        snapshot.data.tasks[taskID] = task
        if keepsRecords {
            dirty("tasks", [taskID])
        } else {
            enqueue(PendingOp(method: "DELETE", path: "tasks/\(taskID)/comments/\(commentID)", kind: .task))
        }

        changed()
    }

    // MARK: projects, sections, labels

    /// A new project; `team` (MatDo) makes it a project of that team (id and name).
    @discardableResult
    func addProject(name: String, color: String, favorite: Bool = false, team: (id: String, name: String)? = nil) -> String {
        var project = DoProject.new(name: name, color: color, sortOrder: (snapshot.data.projects.values.map { Int($0.sortOrder) }.max() ?? 0) + 1,
                                    by: device, now: now())
        project.isFavorite = favorite
        if keepsRecords {
            snapshot.data.projects[project.id] = project
            dirty("projects", [project.id])
        } else {
            project.fields["id"] = .string(PendingOp.localPrefix + Format.newID())
            var body: [String: JSONValue] = ["name": .string(name), "color": .string(color), "isFavorite": .bool(favorite)]
            if let team {
                project.fields["teamId"] = .string(team.id)
                project.fields["teamName"] = .string(team.name)
                body["teamId"] = .string(team.id)
            }

            snapshot.data.projects[project.id] = project
            enqueue(PendingOp(method: "POST", path: "projects", body: .object(body), kind: .project, localID: project.id))
        }

        changed()
        return project.id
    }

    func updateProject(_ id: String, _ changes: [String: JSONValue]) {
        guard var project = snapshot.data.projects[id], !project.isReadOnly else { return }
        for (key, value) in changes {
            project.fields[key] = value
        }

        project.stamp(by: device, at: now())
        snapshot.data.projects[id] = project
        if keepsRecords {
            dirty("projects", [id])
        } else {
            enqueue(PendingOp(method: "PATCH", path: "projects/\(id)", body: .object(changes), kind: .project))
        }

        changed()
    }

    /// A project with its tasks (the inbox stays).
    func deleteProject(_ id: String) {
        guard let project = snapshot.data.projects[id], !project.isInbox else { return }
        snapshot.data.projects.removeValue(forKey: id)
        let tasks = snapshot.data.tasks.values.filter { $0.projectId == id }.map(\.id)
        tasks.forEach { snapshot.data.tasks.removeValue(forKey: $0) }
        if keepsRecords {
            dirty("projects", [id])
            dirty("tasks", tasks)
        } else {
            enqueue(PendingOp(method: "DELETE", path: "projects/\(id)", kind: .none))
        }

        changed()
    }

    func addSection(_ projectID: String, name: String) {
        guard var project = snapshot.data.projects[projectID] else { return }
        let localID = keepsRecords ? Format.newID() : PendingOp.localPrefix + Format.newID()
        project.sections = project.sections + [DoSection(id: localID, name: name, sortOrder: project.sections.count)]
        project.stamp(by: device, at: now())
        snapshot.data.projects[projectID] = project
        if keepsRecords {
            dirty("projects", [projectID])
        } else {
            enqueue(PendingOp(method: "POST", path: "projects/\(projectID)/sections", body: ["name": .string(name)], kind: .project, localID: localID))
        }

        changed()
    }

    func renameSection(_ projectID: String, sectionID: String, name: String) {
        guard var project = snapshot.data.projects[projectID] else { return }
        project.sections = project.sections.map { section in
            var section = section
            if section.id == sectionID { section.name = name }
            return section
        }
        project.stamp(by: device, at: now())
        snapshot.data.projects[projectID] = project
        if keepsRecords {
            dirty("projects", [projectID])
        } else {
            enqueue(PendingOp(method: "PATCH", path: "sections/\(sectionID)", body: ["name": .string(name)], kind: .project))
        }

        changed()
    }

    /// A section goes; its tasks stay in the project.
    func deleteSection(_ projectID: String, sectionID: String) {
        guard var project = snapshot.data.projects[projectID] else { return }
        project.sections = project.sections.filter { $0.id != sectionID }
        project.stamp(by: device, at: now())
        snapshot.data.projects[projectID] = project
        var touched: [String] = []
        for (key, var task) in snapshot.data.tasks where task.sectionId == sectionID {
            task.sectionId = nil
            task.stamp(by: device, at: now())
            snapshot.data.tasks[key] = task
            touched.append(key)
        }

        if keepsRecords {
            dirty("projects", [projectID])
            dirty("tasks", touched)
        } else {
            enqueue(PendingOp(method: "DELETE", path: "sections/\(sectionID)", kind: .project))
        }

        changed()
    }

    @discardableResult
    func addLabel(name: String, color: String) -> String {
        var label = DoLabel.new(name: name, color: color, sortOrder: snapshot.data.labels.count, by: device, now: now())
        if keepsRecords {
            snapshot.data.labels[label.id] = label
            dirty("labels", [label.id])
        } else {
            label.fields["id"] = .string(PendingOp.localPrefix + Format.newID())
            snapshot.data.labels[label.id] = label
            enqueue(PendingOp(method: "POST", path: "labels", body: ["name": .string(name), "color": .string(color)], kind: .label, localID: label.id))
        }

        changed()
        return label.id
    }

    func updateLabel(_ id: String, _ changes: [String: JSONValue]) {
        guard var label = snapshot.data.labels[id], !label.isReadOnly else { return }
        for (key, value) in changes {
            label.fields[key] = value
        }

        label.stamp(by: device, at: now())
        snapshot.data.labels[id] = label
        if keepsRecords {
            dirty("labels", [id])
        } else {
            enqueue(PendingOp(method: "PATCH", path: "labels/\(id)", body: .object(changes), kind: .label))
        }

        changed()
    }

    /// A label goes, and off every task.
    func deleteLabel(_ id: String) {
        snapshot.data.labels.removeValue(forKey: id)
        var touched: [String] = []
        for (key, var task) in snapshot.data.tasks where task.labels.contains(id) {
            task.labels = task.labels.filter { $0 != id }
            task.stamp(by: device, at: now())
            snapshot.data.tasks[key] = task
            touched.append(key)
        }

        if keepsRecords {
            dirty("labels", [id])
            dirty("tasks", touched)
        } else {
            enqueue(PendingOp(method: "DELETE", path: "labels/\(id)", kind: .none))
        }

        changed()
    }

    /// The order of the sections of a project (ids in the new order): MatDo gets a `PATCH sections/{id}` with the `sortOrder` of each that moved.
    func reorderSections(_ projectID: String, _ ids: [String]) {
        guard var project = snapshot.data.projects[projectID], !project.isReadOnly else { return }
        let old = project.sections
        var moved: [(id: String, order: Int)] = []
        var sections: [DoSection] = []
        for (order, id) in ids.enumerated() {
            guard var section = old.first(where: { $0.id == id }) else { continue }
            if Int(section.sortOrder) != order || old.firstIndex(of: section) != order {
                moved.append((id, order))
            }

            section.fields["sortOrder"] = .int(Int64(order))
            sections.append(section)
        }

        sections += old.filter { !ids.contains($0.id) }
        guard !moved.isEmpty else { return }
        project.sections = sections
        project.stamp(by: device, at: now())
        snapshot.data.projects[projectID] = project
        if keepsRecords {
            dirty("projects", [projectID])
        } else {
            for entry in moved {
                enqueue(PendingOp(method: "PATCH", path: "sections/\(entry.id)", body: ["sortOrder": .int(Int64(entry.order))], kind: .project))
            }
        }

        changed()
    }

    /// The order of one list of tasks (a section of a project, the loose tasks of a project): `sortOrder` 1, 2, … – MatDo `POST tasks/reorder`.
    func reorder(_ ids: [String]) {
        var touched: [String] = []
        for (index, id) in ids.enumerated() {
            guard var task = snapshot.data.tasks[id], !task.isReadOnly else { continue }
            if task.sortOrder != Double(index + 1) {
                task.sortOrder = Double(index + 1)
                task.stamp(by: device, at: now())
                snapshot.data.tasks[id] = task
                touched.append(id)
            }
        }

        guard !touched.isEmpty else { return }
        if keepsRecords {
            dirty("tasks", touched)
        } else {
            enqueue(PendingOp(method: "POST", path: "tasks/reorder", body: ["ids": .array(ids.map(JSONValue.string))], kind: .none))
        }

        changed()
    }

    /// The keywords of a list on this iPhone (with the sync: of the cloud account – ThixDo reads the same record). A MatDo list keeps MatDo's (its page
    /// Einstellungen › Schlüsselwörter).
    func setKeywords(_ keywords: [KeywordKind: [String]]) {
        guard keepsRecords else { return }
        var settings = snapshot.data.settings ?? DoSettings.defaults(by: device, now: now())
        var words: [String: JSONValue] = [:]
        for kind in KeywordKind.allCases {
            words[kind.rawValue] = .array((keywords[kind] ?? []).map(JSONValue.string))
        }

        settings.fields["keywords"] = .object(words)
        settings.fields["revision"] = .int((settings.fields["revision"]?.int ?? 0) + 1)
        settings.fields["updatedAt"] = .string(ISODate.format(now()))
        settings.fields["updatedBy"] = .string(device)
        snapshot.data.settings = settings
        dirty("settings", ["settings"])
        changed()
    }

    // MARK: teams (MatDo, online)

    /// MatDo's API of this list for what needs the network (the teams, the plan of a team); nil for a list on this iPhone or without a token.
    var api: MatDoAPI? {
        guard isMatDo, let token = tokenProvider(), let server = connection.serverURL else { return nil }
        return MatDoAPI(server: server, token: token, session: session)
    }

    /// MatDo manages its teams through the app (`teamAdmin`); an older MatDo only shows the team projects.
    var managesTeams: Bool { isMatDo && me?.has("teamAdmin") == true }

    /// A MatDo list with projects of a team: assignees, "Assigned to me".
    var hasTeamProjects: Bool { isMatDo && data.projects.values.contains { $0.teamId != nil } }

    /// A repeating task of a team project can rotate among its members (`rotation`).
    var rotates: Bool { isMatDo && me?.has("rotation") == true }

    /// The teams the projects of this list belong to (id, name), in the order of their names – what the list knows without asking MatDo.
    var teamsOfProjects: [(id: String, name: String)] {
        var seen: [String: String] = [:]
        for project in data.projects.values {
            if let id = project.teamId {
                seen[id] = project.teamName ?? seen[id] ?? id
            }
        }

        return seen.map { (id: $0.key, name: $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: what MatDo knows better

    /// MatDo's own reading of the text (live marks), or nil when it cannot be asked (offline, an older MatDo): the local parser stands in.
    func serverParse(_ text: String) async -> ParsePreview? {
        guard isMatDo, me?.has("parse") != false, let token = tokenProvider(), let server = connection.serverURL else {
            return nil
        }

        return try? await MatDoAPI(server: server, token: token, session: session).parse(text)
    }

    func localParse(_ text: String, off: Set<TokenKind> = []) -> ParseResult {
        var context = snapshot.data.parseContext(today: today(), now: LocalTime.now(now()))
        context.disabled = off
        return QuickAddParser.parse(text, context)
    }

    /// The members of a team project (the assignee), MatDo only.
    func members(of projectID: String) async -> [(id: String, name: String)] {
        guard isMatDo, let token = tokenProvider(), let server = connection.serverURL, !PendingOp.isLocal(projectID) else {
            return []
        }

        return (try? await MatDoAPI(server: server, token: token, session: session).members(project: projectID)) ?? []
    }

    // MARK: tests

    var snapshotForTests: ListSnapshot { snapshot }
}
