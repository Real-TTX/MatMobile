import Foundation

/// What a person does in the browser of a TEST Matgate (the throwaway of `scripts/matgate-test-token.mjs`, never a real one): signs in with the test
/// account on `/login?local=1` (Matgate's cookie sign-in; the form has no CSRF field today – hidden fields are taken along should it get one), opens
/// `/app/device?code=` and allows the device (`_csrf` of that form, `decision=allow`). Compiled into the unit tests (`LiveMatgateAPITests`) and the UI
/// tests (`MatgateSignInTests`, project.yml), so it uses Foundation only and waits synchronously (a UI test runs on the main thread).
struct MatgateWebSignIn {
    let server: URL
    var user = "admin@example.com"
    var password = "Start12345"

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Allows the device that shows `code`; throws when the sign-in or the approval did not go through.
    func allow(code: String) throws {
        try answer(code: code, decision: "allow")
    }

    /// Refuses it (`decision=deny`).
    func deny(code: String) throws {
        try answer(code: code, decision: "deny")
    }

    private func answer(code: String, decision: String) throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let login = try load(session, get("/login?local=1"))
        var fields = Self.hiddenFields(login.text, action: "/login")
        fields["username"] = user
        fields["password"] = password
        fields["returnUrl"] = "/"
        _ = try load(session, post("/login", fields))

        let encoded = code.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? code
        let approval = try load(session, get("/app/device?code=\(encoded)"))
        var answer = Self.hiddenFields(approval.text, action: "/app/device")
        guard let csrf = answer["_csrf"], !csrf.isEmpty else {
            throw Failure(message: "no form to allow the device at \(approval.url?.path ?? "?") (status \(approval.status)): the test account not signed in, or the code unknown")
        }
        if answer["code"]?.isEmpty ?? true {
            answer["code"] = code
        }
        answer["decision"] = decision
        let done = try load(session, post("/app/device", answer))
        // Matgate answers 200 either way: its page of the answer (`data-app-device-done="allowed|refused"`), or the field for a code again when
        // the code was not open any more (`data-app-device-wrong`)
        let expected = decision == "allow" ? "allowed" : "refused"
        guard done.status < 400, done.text.contains("data-app-device-done=\"\(expected)\"") else {
            throw Failure(message: "Matgate did not take the decision (status \(done.status)\(done.text.contains("data-app-device-wrong") ? ", the code is not open" : ""))")
        }
    }

    // MARK: - HTTP

    private static let unreserved: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private func get(_ path: String) -> URLRequest {
        URLRequest(url: URL(string: server.absoluteString + path)!)
    }

    private func post(_ path: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: server.absoluteString + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? value)"
        }.joined(separator: "&").data(using: .utf8)
        return request
    }

    private struct Page {
        var status: Int
        var url: URL?
        var text: String
    }

    /// One request, waited for (redirects followed – the cookies of the sign-in stay in the session's own jar).
    private func load(_ session: URLSession, _ request: URLRequest) throws -> Page {
        var result: Result<Page, Error> = .failure(Failure(message: "no answer"))
        let done = DispatchSemaphore(value: 0)
        var timed = request
        timed.timeoutInterval = 20
        session.dataTask(with: timed) { data, response, error in
            if let error {
                result = .failure(error)
            } else {
                let http = response as? HTTPURLResponse
                result = .success(Page(status: http?.statusCode ?? 0, url: http?.url, text: String(decoding: data ?? Data(), as: UTF8.self)))
            }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }

    // MARK: - HTML

    /// The hidden fields of the form posting to `action` (Matgate's pages carry a logout form with its own `_csrf` too – the form of `action` counts).
    static func hiddenFields(_ html: String, action: String) -> [String: String] {
        let escaped = NSRegularExpression.escapedPattern(for: action)
        guard let formPattern = try? NSRegularExpression(pattern: "<form[^>]*action=\"\(escaped)\"[\\s\\S]*?</form>"),
              let form = formPattern.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)).flatMap({ Range($0.range, in: html) }) else {
            return [:]
        }

        let text = String(html[form])
        var fields: [String: String] = [:]
        let input = try! NSRegularExpression(pattern: "<input[^>]*>")
        for match in input.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let tag = String(text[range])
            guard tag.contains("type=\"hidden\""), let name = attribute("name", of: tag) else { continue }
            fields[name] = decode(attribute("value", of: tag) ?? "")
        }
        return fields
    }

    private static func attribute(_ name: String, of tag: String) -> String? {
        guard let pattern = try? NSRegularExpression(pattern: "\\s\(name)=\"([^\"]*)\""),
              let match = pattern.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let range = Range(match.range(at: 1), in: tag) else {
            return nil
        }
        return String(tag[range])
    }

    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }
}
