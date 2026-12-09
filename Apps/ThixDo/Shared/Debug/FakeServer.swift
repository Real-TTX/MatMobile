#if DEBUG
import Foundation
import MatKit

/// What a server in memory answers: a status with a body, or a network failure (offline).
enum FakeReply {
    case answer(Int, Data)
    case fail(URLError.Code)

    static func json(_ status: Int, _ value: JSONValue) -> FakeReply {
        .answer(status, value.encoded())
    }

    static func encoded<T: Encodable>(_ status: Int, _ value: T) -> FakeReply {
        let encoder = JSONEncoder()
        return .answer(status, (try? encoder.encode(value)) ?? Data())
    }

    static func error(_ status: Int, _ message: String, field: String? = nil) -> FakeReply {
        .json(status, ["message": .string(message), "field": .optional(field), "error": .string(message)])
    }
}

/// A server in memory (tests, the demo of the screenshots): it answers the requests to its host.
protocol FakeServer: AnyObject, Sendable {
    func handle(_ request: URLRequest, body: Data, reply: @escaping @Sendable (FakeReply) -> Void)
}

/// The URLProtocol that sends the requests of a session to the servers in memory, by host.
final class FakeServerProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: FakeServer] = [:]

    static func register(_ server: FakeServer, host: String) {
        lock.withLock { servers[host] = server }
    }

    static func unregister(host: String) {
        _ = lock.withLock { servers.removeValue(forKey: host) }
    }

    static func server(for host: String?) -> FakeServer? {
        lock.withLock { servers[host ?? ""] }
    }

    /// A session whose requests go to the servers in memory.
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServerProtocol.self]
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        server(for: request.url?.host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var stopped = false

    override func startLoading() {
        guard let server = Self.server(for: request.url?.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }

        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }

        let request = self.request
        server.handle(request, body: body) { [weak self] reply in
            guard let self, !self.stopped else { return }
            switch reply {
            case .fail(let code):
                self.client?.urlProtocol(self, didFailWithError: URLError(code))
            case .answer(let status, let data):
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/json; charset=utf-8", "X-MatCloud-Protocol": "1"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        stopped = true
    }
}

extension URLRequest {
    /// The path below a prefix (`/api/apps/v1/tasks/7` → `tasks/7`).
    func path(below prefix: String) -> String? {
        guard let path = url?.path, path.hasPrefix(prefix) else {
            return nil
        }

        return String(path.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func query(_ name: String) -> String? {
        url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == name }?.value
    }

    var bearer: String? {
        value(forHTTPHeaderField: "Authorization").flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
    }
}

/// MatCloud in memory: the sign-in in the browser (confirmed at the first poll), the account and the general sync with its rules – the last writer wins
/// by `updatedAt`, a push that lost gets the winner, every change the next revision, the long poll answers at once when something comes. The unit tests
/// talk to it, and `THIXDO_DEMO=1` makes it the cloud of a demo list with sample tasks (the screenshots).
final class FakeCloud: FakeServer, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: SyncItem] = [:]
    private var revision: Int64 = 0
    private var waiters: [(since: Int64, reply: @Sendable (FakeReply) -> Void)] = []
    var tokens: Set<String> = ["demo", "tok"]
    /// Requests fail as without a network.
    var offline = false
    /// The pushes it got (tests).
    private(set) var pushes: [[SyncItem]] = []
    var app = "do"
    /// Runs once right before the next push is applied.
    var beforePush: (@Sendable () -> Void)?

    func handle(_ request: URLRequest, body: Data, reply: @escaping @Sendable (FakeReply) -> Void) {
        if offline {
            reply(.fail(.notConnectedToInternet))
            return
        }

        guard let path = request.path(below: "/api/v1/") else {
            reply(.error(404, "Diese Adresse ist keine MatCloud."))
            return
        }

        switch (request.httpMethod ?? "GET", path) {
        case ("POST", "devices/link"):
            reply(.encoded(200, CloudLinkStart(code: "ABCD-EFGH", verificationUrl: "\(request.url!.scheme!)://\(request.url!.host!)/Connect?code=ABCD-EFGH",
                                               pollToken: "poll", expiresInSeconds: 600, intervalSeconds: 1)))
            return
        case ("POST", "devices/link/poll"):
            let account = CloudAccount(userName: "anna", displayName: "Anna", deviceName: "iPhone", app: app, serverVersion: "1.26.0")
            reply(.encoded(200, CloudLinkPoll(state: .approved, login: CloudLogin(token: "tok", deviceId: 1, account: account))))
            return
        default:
            break
        }

        guard let token = request.bearer, lock.withLock({ tokens.contains(token) }) else {
            reply(.error(401, "Anmeldung abgelehnt."))
            return
        }

        switch (request.httpMethod ?? "GET", path) {
        case ("GET", "account"):
            reply(.encoded(200, CloudAccount(userName: "anna", displayName: "Anna", deviceName: "iPhone", app: app, serverVersion: "1.26.0")))
        case ("GET", "sync/changes"):
            let since = Int64(request.query("since") ?? "0") ?? 0
            let limit = Int(request.query("limit") ?? "200") ?? 200
            let set: SyncChangeSet = lock.withLock {
                let above = items.values.filter { $0.revision > since }.sorted { $0.revision < $1.revision }
                let page = Array(above.prefix(limit))
                return SyncChangeSet(items: page, latest: page.last?.revision ?? since, hasMore: above.count > limit)
            }
            reply(.encoded(200, set))
        case ("GET", "sync/wait"):
            let since = Int64(request.query("since") ?? "0") ?? 0
            let timeout = min(Double(request.query("timeout") ?? "25") ?? 25, 30)
            let now: Int64? = lock.withLock {
                if revision > since { return revision }
                waiters.append((since, reply))
                return nil
            }
            if let now {
                reply(.encoded(200, SyncWaitResult(latest: now)))
            } else {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.wake(all: true)
                }
            }
        case ("POST", "sync/push"):
            struct Body: Decodable { let items: [SyncItem] }
            guard let pushed = try? JSONDecoder().decode(Body.self, from: body) else {
                reply(.error(400, "Ungültige Anfrage."))
                return
            }

            // another device that pushed just before (tests of a push that loses)
            if let before = lock.withLock({ () -> (@Sendable () -> Void)? in
                let hook = beforePush
                beforePush = nil
                return hook
            }) {
                before()
            }

            let response: SyncPushResponse = lock.withLock {
                pushes.append(pushed.items)
                var results: [SyncPushResult] = []
                for var item in pushed.items {
                    let key = "\(item.collection)/\(item.key)"
                    if let existing = items[key], existing.updatedAt > item.updatedAt {
                        results.append(SyncPushResult(collection: item.collection, key: item.key, revision: existing.revision, applied: false, current: existing))
                        continue
                    }

                    revision += 1
                    item.revision = revision
                    item.source = "iPhone"
                    if item.isDeleted {
                        item.data = nil
                    }

                    items[key] = item
                    results.append(SyncPushResult(collection: item.collection, key: item.key, revision: revision, applied: true))
                }

                return SyncPushResponse(results: results, latest: revision)
            }
            reply(.encoded(200, response))
            wake(all: false)
        case ("POST", "devices/logout"):
            lock.withLock { _ = tokens.remove(token) }
            reply(.answer(204, Data()))
        default:
            reply(.error(404, "Nicht gefunden."))
        }
    }

    private func wake(all: Bool) {
        let ready: [(@Sendable (FakeReply) -> Void, Int64)] = lock.withLock {
            let now = revision
            let due = waiters.filter { all || now > $0.since }
            waiters.removeAll { all || now > $0.since }
            return due.map { ($0.reply, now) }
        }

        for (reply, latest) in ready {
            reply(.encoded(200, SyncWaitResult(latest: latest)))
        }
    }

    // MARK: what another device does (tests, the demo)

    /// Writes an item as another device would (the next revision).
    func put(_ collection: String, _ key: String, _ value: JSONValue?, updatedAt: Date = Date(), source: String = "ANNA-PC") {
        lock.withLock {
            revision += 1
            items["\(collection)/\(key)"] = SyncItem(collection: collection, key: key, data: value?.jsonText, updatedAt: updatedAt,
                                                     isDeleted: value == nil, source: source, revision: revision)
        }

        wake(all: false)
    }

    func item(_ collection: String, _ key: String) -> SyncItem? {
        lock.withLock { items["\(collection)/\(key)"] }
    }

    func record(_ collection: String, _ key: String) -> JSONValue? {
        item(collection, key)?.data.flatMap { try? JSONValue.parse($0) }
    }

    func all(_ collection: String) -> [JSONValue] {
        lock.withLock { items.values.filter { $0.collection == collection && !$0.isDeleted } }.compactMap { $0.data.flatMap { try? JSONValue.parse($0) } }
    }

    var latest: Int64 { lock.withLock { revision } }
}

/// The demo list of the screenshots (`THIXDO_DEMO=1`): a cloud in memory with sample projects, labels and tasks around today.
enum DemoCloud {
    static let server = URL(string: "https://demo.thixdo.invalid")!

    static let shared: (cloud: FakeCloud, session: URLSession) = {
        let cloud = FakeCloud()
        FakeServerProtocol.register(cloud, host: server.host()!)
        seed(cloud)
        return (cloud, FakeServerProtocol.session())
    }()

    static func seed(_ cloud: FakeCloud, today: LocalDate = .today(), now: Date = Date()) {
        let device = "ANNA-PC"
        var data = ListData()
        let inbox = DoProject.new(name: "Eingang", color: "#808080", isInbox: true, sortOrder: 0, by: device, now: now)
        var home = DoProject.new(name: "Haus und Garten", color: "#299438", sortOrder: 1, by: device, now: now)
        home.isFavorite = true
        let planning = DoSection(id: Format.newID(), name: "Planung", sortOrder: 0)
        let doing = DoSection(id: Format.newID(), name: "Draußen", sortOrder: 1)
        home.sections = [planning, doing]
        let work = DoProject.new(name: "Arbeit", color: "#246fe0", sortOrder: 2, by: device, now: now)
        let trip = DoProject.new(name: "Urlaub Gardasee", color: "#eb8909", sortOrder: 3, by: device, now: now)
        for project in [inbox, home, work, trip] {
            data.projects[project.id] = project
        }

        let urgent = DoLabel.new(name: "wichtig", color: "#d03d33", sortOrder: 0, by: device, now: now)
        let phone = DoLabel.new(name: "telefon", color: "#14aaf5", sortOrder: 1, by: device, now: now)
        let shop = DoLabel.new(name: "einkauf", color: "#7ecc49", sortOrder: 2, by: device, now: now)
        for label in [urgent, phone, shop] {
            data.labels[label.id] = label
        }

        var order = 0
        @discardableResult
        func task(_ content: String, _ project: DoProject, section: DoSection? = nil, parent: DoTask? = nil, due: Int? = nil, time: LocalTime? = nil,
                  priority: Int = 4, labels: [DoLabel] = [], recurrence: String? = nil, recurrenceText: String? = nil, deadline: Int? = nil,
                  description: String? = nil, completed: Bool = false) -> DoTask {
            var t = DoTask.new(content: content, projectId: project.id, by: device, now: now)
            t.sectionId = section?.id
            t.parentId = parent?.id
            t.dueDate = due.map { today.adding(days: $0) }
            t.dueTime = time
            t.priority = priority
            t.labels = labels.map(\.id)
            t.recurrence = recurrence
            t.recurrenceText = recurrenceText
            t.deadlineDate = deadline.map { today.adding(days: $0) }
            t.description = description
            t.sortOrder = Double(order)
            order += 1
            if completed {
                t.isCompleted = true
                t.completedAt = now.addingTimeInterval(-3600 * Double(order))
                t.completions = [DoCompletion(at: t.completedAt!, by: "Anna", dueDate: t.dueDate, nextDue: nil)]
            }

            data.tasks[t.id] = t
            return t
        }

        task("Steuererklärung abgeben", work, due: -1, priority: 1, labels: [urgent], deadline: 3, description: "Belege von 2025 sammeln")
        task("Mama anrufen", inbox, due: 0, time: LocalTime(18, 0), priority: 2, labels: [phone])
        task("Milch kaufen", inbox, due: 0, labels: [shop])
        task("Tabletten nehmen", inbox, due: 0, time: LocalTime(8, 0), recurrence: "d:1", recurrenceText: "jeden Tag")
        let offer = task("Angebot für Müller schreiben", work, due: 1, time: LocalTime(9, 30), priority: 2)
        task("Preise prüfen", work, parent: offer, due: 1)
        task("Entwurf an Jonas schicken", work, parent: offer)
        task("Team-Meeting vorbereiten", work, due: 2, priority: 3, recurrence: "w:1:\(today.adding(days: 2).isoWeekday)", recurrenceText: "jede Woche")
        task("Rasen mähen", home, section: doing, due: 3, recurrence: "w:2:6", recurrenceText: "alle 2 Wochen am Samstag")
        task("Hecke schneiden", home, section: doing, due: 6)
        task("Gartenhaus streichen", home, section: planning, priority: 3)
        task("Angebote für Zaun einholen", home, section: planning, labels: [phone])
        task("Müll rausbringen", home, due: 4, recurrence: "w:1:\(today.adding(days: 4).isoWeekday)", recurrenceText: "jeden Donnerstag")
        task("Unterkunft buchen", trip, due: 9, priority: 1, labels: [urgent])
        task("Packliste schreiben", trip, due: 12)
        task("Ideen sammeln", inbox)
        task("Fahrrad reparieren", inbox, due: -2, priority: 3)
        task("Wasserfilter wechseln", home, due: 13, recurrence: "m:3;c", recurrenceText: "alle 3 Monate ab Erledigung")
        task("Rechnung bezahlt", work, due: -1, completed: true)
        task("Geschenk besorgt", inbox, completed: true)

        for project in data.projects.values {
            cloud.put("projects", project.id, project.json, updatedAt: now, source: device)
        }

        for label in data.labels.values {
            cloud.put("labels", label.id, label.json, updatedAt: now, source: device)
        }

        for t in data.tasks.values {
            cloud.put("tasks", t.id, t.json, updatedAt: now, source: device)
        }

        cloud.put("settings", "settings", .object(DoSettings.defaults(by: device, now: now).fields), updatedAt: now, source: device)
    }
}
#endif
