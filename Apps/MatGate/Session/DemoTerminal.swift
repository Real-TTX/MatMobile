import Foundation
import MatRemoteCore
import MatSSH

/// The invented shell of the demo (DEBUG `MATGATE_DEMO`, the tours and screenshots): a greeting, a prompt, the line typed echoed, a few commands
/// answered (`ls`, `uname -a`, `uptime`, `df -h`, `top`-like `htop` text, `echo`, `clear`, `exit`). No network, no sign-in – nothing of a real server.
final class DemoTerminal: TerminalBackend, @unchecked Sendable {
    var onOutput: (@Sendable ([UInt8]) -> Void)?

    private let lock = NSLock()
    private var line = ""
    private var size = (columns: 80, rows: 24)
    private var waiter: CheckedContinuation<EndReason, Never>?
    private var ended: EndReason?

    static let prompt = "\u{1b}[1;32mdemo@werkstatt\u{1b}[0m:\u{1b}[1;34m~\u{1b}[0m$ "

    func connect(host: SSHHost, columns: Int, rows: Int) async throws {
        lock.withLock { size = (columns, rows) }
        try await Task.sleep(nanoseconds: 200_000_000)
        // an invented host key, asked as a real one is (trust on first use)
        let key = SSHHostKey(host: "nas.local", port: 22, openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEbW2t4m3Tq9Vv0Xc4tJ1yQn8n2mGq7oZr5sWkPpLx1D demo")
        guard await host.trust(key) != .reject else { throw ScreenError(.certificate, "The host key was not trusted.") }
        print("Linux werkstatt 6.12.0-matgate #1 SMP aarch64\r\n\r\n"
            + "  System load:  0.08               Processes:    142\r\n"
            + "  Usage of /:   41.2% of 58.4GB    Users logged in: 1\r\n"
            + "  Memory usage: 23%                IPv4 address: 192.168.178.40\r\n\r\n"
            + "Last login: Fri Dec 11 09:12:44 2026 from 192.168.178.21\r\n" + Self.prompt)
    }

    func run() async -> EndReason {
        await withCheckedContinuation { continuation in
            let done: EndReason? = lock.withLock {
                if let ended { return ended }
                waiter = continuation
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    func send(_ bytes: [UInt8]) {
        for byte in bytes {
            switch byte {
            case 0x0D, 0x0A:
                let command = lock.withLock { () -> String in
                    defer { line = "" }
                    return line
                }
                print("\r\n")
                execute(command.trimmingCharacters(in: .whitespaces))
            case 0x7F, 0x08:
                let removed = lock.withLock { () -> Bool in
                    guard !line.isEmpty else { return false }
                    line.removeLast()
                    return true
                }
                if removed { print("\u{8} \u{8}") }
            case 0x03:
                lock.withLock { line = "" }
                print("^C\r\n" + Self.prompt)
            case 0x0C:
                print("\u{1b}[H\u{1b}[2J" + Self.prompt + lock.withLock { line })
            case 0x1B:
                // escape sequences (arrows …) are not edited here
                return
            default:
                guard byte >= 0x20 else { continue }
                let text = String(decoding: [byte], as: UTF8.self)
                lock.withLock { line += text }
                onOutput?([byte])
            }
        }
    }

    private func execute(_ command: String) {
        let (columns, rows) = lock.withLock { size }
        switch command.split(separator: " ").first.map(String.init) ?? "" {
        case "":
            break
        case "ls":
            print("\u{1b}[1;34mbackups\u{1b}[0m  \u{1b}[1;34mdocker\u{1b}[0m  \u{1b}[1;34mprojekte\u{1b}[0m  notizen.md  \u{1b}[1;32mupdate.sh\u{1b}[0m\r\n")
        case "uname":
            print("Linux werkstatt 6.12.0-matgate #1 SMP aarch64 GNU/Linux\r\n")
        case "uptime":
            print(" 09:14:02 up 12 days,  3:41,  1 user,  load average: 0.08, 0.11, 0.09\r\n")
        case "df":
            print("Filesystem      Size  Used Avail Use% Mounted on\r\n/dev/sda2        58G   24G   32G  43% /\r\n"
                + "/dev/sdb1       3.6T  1.9T  1.7T  53% /srv/daten\r\n")
        case "stty":
            print("\(rows) \(columns)\r\n")
        case "echo":
            print(String(command.dropFirst(4)).trimmingCharacters(in: .whitespaces) + "\r\n")
        case "clear":
            print("\u{1b}[H\u{1b}[2J")
        case "htop", "top":
            print("\u{1b}[1mPID USER      PRI  NI  VIRT   RES  CPU% MEM%   TIME+  Command\u{1b}[0m\r\n"
                + " 812 root       20   0  1.2G  210M   2.1  5.4  4:12.33 dockerd\r\n"
                + "1044 demo       20   0  9.8M  4.1M   0.3  0.1  0:00.41 bash\r\n"
                + "1201 www-data   20   0  356M   88M   0.2  2.2  1:03.90 nginx\r\n")
        case "exit", "logout":
            print("logout\r\n")
            finish(.remoteClosed("exit 0"))
            return
        default:
            print("bash: \(command.split(separator: " ").first ?? ""): command not found\r\n")
        }
        print(Self.prompt)
    }

    private func print(_ text: String) {
        onOutput?(Array(text.utf8))
    }

    func resize(columns: Int, rows: Int) {
        lock.withLock { size = (columns, rows) }
    }

    func close() {
        finish(.userClosed)
    }

    private func finish(_ reason: EndReason) {
        let waiting: CheckedContinuation<EndReason, Never>? = lock.withLock {
            if ended != nil { return nil }
            ended = reason
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(returning: reason)
    }
}
