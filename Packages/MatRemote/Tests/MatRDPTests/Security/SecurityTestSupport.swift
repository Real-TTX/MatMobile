import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/Hex.cs and FixedTime.cs, and what xUnit gives the C# tests for free (Assert.Throws, a seeded Random).
// The names carry "Security" so they do not meet the helpers of the other test folders in this module.

/// The specifications print their examples as hex dumps; the tests keep them in that shape.
enum SecurityHex {
    /// Spaces and line breaks between the digits do not count.
    static func bytes(_ hex: String) -> [UInt8] {
        let digits = Array(hex.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        precondition(digits.count % 2 == 0, "odd number of hex digits")
        var result: [UInt8] = []
        result.reserveCapacity(digits.count / 2)
        var index = 0
        while index < digits.count {
            result.append(UInt8(String(String.UnicodeScalarView(digits[index..<index + 2])), radix: 16)!)
            index += 2
        }
        return result
    }

    static func text<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// A seeded random source (SplitMix64) in place of the C#'s `new Random(seed)`: the same run every time, though not the C#'s numbers.
struct SecurityTestRandom {
    private var state: UInt64

    init(_ seed: UInt64) {
        state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0 ..< upperBound (Random.Next(max)).
    mutating func next(_ upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(nextUInt64() % UInt64(upperBound))
    }

    /// lower ..< upper (Random.Next(min, max)).
    mutating func next(_ lower: Int, _ upper: Int) -> Int {
        lower + next(upper - lower)
    }

    mutating func bytes(_ count: Int) -> [UInt8] {
        (0..<count).map { _ in UInt8(truncatingIfNeeded: nextUInt64()) }
    }
}

enum SecurityAssert {
    /// Assert.Throws<T>: the body throws an error of this type, which is returned.
    @discardableResult
    static func throwsError<E: Error>(_ expected: E.Type, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) -> E? {
        do {
            try body()
            XCTFail("Expected \(E.self), nothing was thrown", file: file, line: line)
        } catch let error as E {
            return error
        } catch {
            XCTFail("Expected \(E.self), got \(Swift.type(of: error)): \(error)", file: file, line: line)
        }
        return nil
    }

    /// ArgumentException, InvalidOperationException, ObjectDisposedException: a SecurityUsageError of that kind.
    static func misuse(_ kind: SecurityUsageError.Kind, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        if let error = throwsError(SecurityUsageError.self, file: file, line: line, body) {
            XCTAssertEqual(error.kind, kind, error.message, file: file, line: line)
        }
    }
}

extension Array where Element == UInt8 {
    /// The bytes one of the length/offset fields of an NTLM message points to.
    func securityField(_ field: Int) -> [UInt8] {
        let length = Int(SecurityPrimitives.u16(self, field))
        let offset = Int(SecurityPrimitives.u32(self, field + 4))
        return Array(self[offset..<offset + length])
    }
}
