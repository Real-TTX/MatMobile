import Foundation

/// A regular expression written as in .NET – the patterns of MatDo's parser are kept as they are there. ICU (NSRegularExpression) is the same engine
/// for everything the parser uses (lookbehind, `\p{L}`, named groups) except one thing: .NET lets several groups share a name (`bang` in each
/// alternative), ICU does not. The pattern is rewritten so each such group gets a name of its own (`bang`, `bangZ2`, …) and `group("bang")` looks at
/// all of them, as .NET does. Positions are UTF-16 offsets – the same as .NET's string indexes, so marks of the server and of this parser agree.
struct NetRegex: @unchecked Sendable {
    let regex: NSRegularExpression
    private let aliases: [String: [String]]

    init(_ pattern: String, ignoreCase: Bool = true, dotAll: Bool = false) {
        var aliases: [String: [String]] = [:]
        var rewritten = ""
        var rest = Substring(pattern)
        while let range = rest.range(of: "(?<") {
            rewritten += rest[..<range.upperBound]
            rest = rest[range.upperBound...]
            // (?<= and (?<! are lookbehinds, not names
            guard let first = rest.first, first.isLetter, let close = rest.firstIndex(of: ">") else {
                continue
            }

            let name = String(rest[..<close])
            var unique = name
            if let seen = aliases[name] {
                unique = "\(name)Z\(seen.count + 1)"
            }

            aliases[name, default: []].append(unique)
            rewritten += unique
            rest = rest[close...]
        }

        rewritten += rest
        var options: NSRegularExpression.Options = []
        if ignoreCase {
            options.insert(.caseInsensitive)
        }

        if dotAll {
            options.insert(.dotMatchesLineSeparators)
        }

        do {
            regex = try NSRegularExpression(pattern: rewritten, options: options)
        } catch {
            fatalError("pattern of the parser does not compile: \(rewritten) – \(error)")
        }

        self.aliases = aliases
    }

    /// Every match from left to right (no overlaps), as .NET's `Matches`.
    func matches(_ text: String) -> [NetMatch] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { NetMatch(result: $0, text: ns, aliases: aliases) }
    }

    /// The first match at `start` or later, seeing the text before it (lookbehind), as .NET's `Match(text, start)`.
    func match(_ text: String, from start: Int) -> NetMatch? {
        let ns = text as NSString
        guard start <= ns.length else {
            return nil
        }

        return regex.firstMatch(in: text, options: [.withTransparentBounds], range: NSRange(location: start, length: ns.length - start))
            .map { NetMatch(result: $0, text: ns, aliases: aliases) }
    }

    /// The match that starts exactly at `start` (`^…` of the rest of the text).
    func match(_ text: String, at start: Int) -> NetMatch? {
        let ns = text as NSString
        guard start <= ns.length else {
            return nil
        }

        return regex.firstMatch(in: text, options: [.anchored, .withTransparentBounds], range: NSRange(location: start, length: ns.length - start))
            .map { NetMatch(result: $0, text: ns, aliases: aliases) }
    }

    func replace(_ text: String, with template: String) -> String {
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    /// Escapes a word for a pattern as .NET's `Regex.Escape` does, a space becoming `\s+` (MatDo's keywords "Projekt Nummer").
    static func escape(_ word: String) -> String {
        var out = ""
        for ch in word {
            if ch.isWhitespace {
                out += "\\s+"
            } else if "\\*+?|{}[]()^$.#".contains(ch) {
                out += "\\" + String(ch)
            } else {
                out.append(ch)
            }
        }

        return out
    }
}

struct NetMatch {
    let result: NSTextCheckingResult
    let text: NSString
    let aliases: [String: [String]]

    var index: Int { result.range.location }
    var length: Int { result.range.length }
    var end: Int { index + length }
    var value: String { text.substring(with: result.range) }

    private func range(_ name: String) -> NSRange? {
        for alias in aliases[name] ?? [name] {
            let range = result.range(withName: alias)
            if range.location != NSNotFound {
                return range
            }
        }

        return nil
    }

    /// The group took part in the match (`Groups[name].Success`).
    func has(_ name: String) -> Bool {
        range(name) != nil
    }

    /// What the group matched, "" when it did not take part.
    func group(_ name: String) -> String {
        range(name).map { text.substring(with: $0) } ?? ""
    }

    func groupIndex(_ name: String) -> Int? {
        range(name)?.location
    }
}

/// What .NET's `char` methods say of one UTF-16 unit of a text.
enum NetChar {
    static func isWhiteSpace(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else {
            return false
        }

        return scalar.properties.isWhitespace
    }

    static func isLetterOrDigit(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else {
            return false
        }

        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber:
            return true
        default:
            return false
        }
    }
}
