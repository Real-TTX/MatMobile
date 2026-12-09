import Foundation
import MatKit

/// The merge per field (ThixDo `docs/CONCEPT.md` › Conflicts): when a save meets a newer version, what this save changed against its base wins, every
/// other field comes from the newer version; comments and check-offs are merged by their ids. The bookkeeping (`revision`, `updatedAt`, `updatedBy`)
/// is set by the caller.
enum Merge {
    static let bookkeeping: Set<String> = ["revision", "updatedAt", "updatedBy"]
    static let byID: Set<String> = ["comments", "completions"]

    /// - Parameters:
    ///   - base: the version this device loaded (nil: none – everything of `mine` counts as changed).
    ///   - mine: the version this device saves.
    ///   - theirs: the newer version that is there.
    static func merge(base: [String: JSONValue]?, mine: [String: JSONValue], theirs: [String: JSONValue]) -> [String: JSONValue] {
        var result = theirs
        let keys = Set(mine.keys).union(base.map { Array($0.keys) } ?? [])
        for key in keys where !bookkeeping.contains(key) {
            if byID.contains(key) {
                result[key] = .array(mergeList(base: base?[key]?.array, mine: mine[key]?.array ?? [], theirs: theirs[key]?.array ?? [], key: key))
                continue
            }

            let mineValue = mine[key] ?? .null
            let baseValue = base?[key] ?? .null
            if base == nil || mineValue != baseValue {
                result[key] = mineValue
            }
        }

        return result
    }

    /// A list of things with ids: theirs, without what this device removed (in the base, not in mine), with what it added (in mine, in neither of the others).
    static func mergeList(base: [JSONValue]?, mine: [JSONValue], theirs: [JSONValue], key: String) -> [JSONValue] {
        func id(_ value: JSONValue) -> String? { value["id"]?.text }
        let baseIDs = Set((base ?? []).compactMap(id))
        let mineIDs = Set(mine.compactMap(id))
        let theirIDs = Set(theirs.compactMap(id))
        var result = theirs.filter { item in
            guard let itemID = id(item) else { return true }
            return !(baseIDs.contains(itemID) && !mineIDs.contains(itemID))
        }

        for item in mine {
            guard let itemID = id(item), !baseIDs.contains(itemID), !theirIDs.contains(itemID) else {
                continue
            }

            result.append(item)
        }

        // check-offs newest first (at most 100), comments oldest first
        let stamp = key == "completions" ? "at" : "createdAt"
        result.sort { a, b in
            let x = a[stamp]?.string.flatMap(ISODate.parse) ?? .distantPast
            let y = b[stamp]?.string.flatMap(ISODate.parse) ?? .distantPast
            return key == "completions" ? x > y : x < y
        }

        return key == "completions" ? Array(result.prefix(100)) : result
    }

    /// The same content (the bookkeeping left out).
    static func sameContent(_ a: [String: JSONValue], _ b: [String: JSONValue]) -> Bool {
        a.filter { !bookkeeping.contains($0.key) } == b.filter { !bookkeeping.contains($0.key) }
    }
}
