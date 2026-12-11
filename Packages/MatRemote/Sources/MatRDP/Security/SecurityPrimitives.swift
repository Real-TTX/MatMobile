import CryptoKit
import Foundation
import Security

// What .NET gives the C# of Mat.Remote/Rdp/Security for free and Swift does not: ArgumentException, InvalidOperationException and
// ObjectDisposedException as one error with a kind, CryptographicOperations (ZeroMemory, FixedTimeEquals), RandomNumberGenerator,
// HMACMD5/MD5/SHA256 and BinaryPrimitives' little-endian reads and writes. Nothing here is in the C#; it is only the floor the port stands on.

/// The caller used the security classes wrongly: an argument that cannot be (ArgumentException), a call at the wrong time
/// (InvalidOperationException), a call after `dispose()` (ObjectDisposedException). Never caused by what a server sends.
public struct SecurityUsageError: Error, CustomStringConvertible, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case argument
        case operation
        case disposed
    }

    public let kind: Kind
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var description: String { message }
}

enum SecurityPrimitives {
    /// CryptographicOperations.ZeroMemory: overwrites the bytes, in a way the optimiser does not drop. Swift arrays may have been copied before
    /// (copy on write), so this is as good as it gets without unsafe buffers everywhere - the same promise as the C#'s, no more.
    static func zeroMemory(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress, buffer.count > 0 else { return }
            _ = memset_s(base, buffer.count, 0, buffer.count)
        }
    }

    static func zeroMemory(_ bytes: inout ArraySlice<UInt8>) {
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress, buffer.count > 0 else { return }
            _ = memset_s(base, buffer.count, 0, buffer.count)
        }
    }

    /// CryptographicOperations.FixedTimeEquals: the time depends on the length only, not on where the first difference is.
    static func fixedTimeEquals<A: Collection, B: Collection>(_ left: A, _ right: B) -> Bool where A.Element == UInt8, B.Element == UInt8 {
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(left, right) { difference |= a ^ b }
        return difference == 0
    }

    /// RandomNumberGenerator.GetBytes: the system's cryptographic random.
    static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "The system has no random bytes to give.")
        return bytes
    }

    /// HMAC-MD5 over the parts one after the other (IncrementalHash.CreateHMAC(MD5) with AppendData for each).
    static func hmacMD5(key: [UInt8], _ parts: [UInt8]...) -> [UInt8] {
        var hmac = HMAC<Insecure.MD5>(key: SymmetricKey(data: key))
        for part in parts { hmac.update(data: part) }
        return Array(hmac.finalize())
    }

    static func md5(_ data: [UInt8]) -> [UInt8] {
        Array(Insecure.MD5.hash(data: data))
    }

    static func sha256(_ parts: [UInt8]...) -> [UInt8] {
        var hash = SHA256()
        for part in parts { hash.update(data: part) }
        return Array(hash.finalize())
    }

    // BinaryPrimitives, little-endian. The callers check the bounds first, as the C# does.
    static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
        UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }

    static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }

    static func putU16(_ bytes: inout [UInt8], _ at: Int, _ value: UInt16) {
        bytes[at] = UInt8(truncatingIfNeeded: value)
        bytes[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    static func putU32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
        for i in 0..<4 { bytes[at + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(i))) }
    }

    static func putU64(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
        for i in 0..<8 { bytes[at + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(i))) }
    }

    static func le32(_ value: UInt32) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        putU32(&bytes, 0, value)
        return bytes
    }

    /// DateTimeOffset.ToFileTime: 100-nanosecond intervals since 1 January 1601 (UTC).
    static func fileTime(_ date: Date) -> Int64 {
        let interval = date.timeIntervalSince1970
        let seconds = interval.rounded(.down)
        let fraction = interval - seconds
        return (Int64(seconds) + 11_644_473_600) * 10_000_000 + Int64((fraction * 10_000_000).rounded(.down))
    }

    /// String.ToUpperInvariant: the simple, one-to-one case mapping of each character, the way Windows folds a user name. Swift's
    /// `uppercased()` is the full mapping and would turn "ß" into "SS" - a different name, and so a different key.
    ///
    /// Swift only offers the full mapping per scalar (`uppercaseMapping`, UnicodeData plus the unconditional SpecialCasing). Where that
    /// is one scalar it is the simple mapping too. Where it is several, the simple mapping is the titlecase one when that is a single
    /// scalar (the Greek letters with ypogegrammeni: "ᾀ" → "ᾈ", not "ἈΙ") and the character itself otherwise ("ß", "ŉ", "ﬀ"). And .NET
    /// leaves the dotless "ı" (U+0131) as it is, as Windows' invariant table does, where ICU's simple mapping would make it "I".
    static func upperInvariant(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.value == 0x0131 {
                scalars.append(scalar)
                continue
            }

            let upper = scalar.properties.uppercaseMapping.unicodeScalars
            if upper.count == 1, let single = upper.first {
                scalars.append(single)
                continue
            }

            let title = scalar.properties.titlecaseMapping.unicodeScalars
            if upper.count > 1, title.count == 1, let single = title.first {
                scalars.append(single)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }
}
