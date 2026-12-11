import CryptoKit
import Foundation

/// OpenBSD's `bcrypt_pbkdf` (OpenSSH `openbsd-compat/bcrypt_pbkdf.c`): the key derivation of an OpenSSH private key with a passphrase
/// (`kdfname` "bcrypt"). SHA-512 of the passphrase and of salt + counter, hashed by an expensive Blowfish key schedule ("eksblowfish") `rounds`
/// times, the outputs spread over the key with a stride, as the C does.
enum BcryptPBKDF {
    static func derive(password: [UInt8], salt: [UInt8], keyLength: Int, rounds: Int) -> [UInt8]? {
        guard rounds >= 1, !password.isEmpty, !salt.isEmpty, keyLength > 0, keyLength <= 32 * 32, salt.count <= 1 << 20 else { return nil }
        let hashLength = 32
        let stride = (keyLength + hashLength - 1) / hashLength
        var amount = (keyLength + stride - 1) / stride
        var key = [UInt8](repeating: 0, count: keyLength)
        let sha2pass = [UInt8](SHA512.hash(data: password))
        var remaining = keyLength
        var count: UInt32 = 1
        while remaining > 0 {
            var countSalt = salt
            countSalt += [UInt8(count >> 24), UInt8((count >> 16) & 0xFF), UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)]
            var sha2salt = [UInt8](SHA512.hash(data: countSalt))
            var tmp = hash(sha2pass: sha2pass, sha2salt: sha2salt)
            var out = tmp
            if rounds > 1 {
                for _ in 1..<rounds {
                    sha2salt = [UInt8](SHA512.hash(data: tmp))
                    tmp = hash(sha2pass: sha2pass, sha2salt: sha2salt)
                    for j in 0..<out.count { out[j] ^= tmp[j] }
                }
            }
            amount = min(amount, remaining)
            var written = 0
            for i in 0..<amount {
                let dest = i * stride + Int(count - 1)
                if dest >= keyLength { break }
                key[dest] = out[i]
                written += 1
            }
            remaining -= written
            count += 1
        }
        return key
    }

    /// `bcrypt_hash`: 32 bytes from the hashed passphrase and salt.
    static func hash(sha2pass: [UInt8], sha2salt: [UInt8]) -> [UInt8] {
        var state = Blowfish()
        state.expand(data: sha2salt, key: sha2pass)
        for _ in 0..<64 {
            state.expand0(key: sha2salt)
            state.expand0(key: sha2pass)
        }
        let magic = Array("OxychromaticBlowfishSwatDynamite".utf8)
        var cdata = [UInt32](repeating: 0, count: 8)
        var j = 0
        for i in 0..<8 { cdata[i] = Blowfish.streamWord(magic, &j) }
        for _ in 0..<64 {
            for block in 0..<4 {
                let (l, r) = state.encipher(cdata[2 * block], cdata[2 * block + 1])
                cdata[2 * block] = l
                cdata[2 * block + 1] = r
            }
        }
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<8 {
            // little-endian, as the C writes it
            out[4 * i + 3] = UInt8((cdata[i] >> 24) & 0xFF)
            out[4 * i + 2] = UInt8((cdata[i] >> 16) & 0xFF)
            out[4 * i + 1] = UInt8((cdata[i] >> 8) & 0xFF)
            out[4 * i] = UInt8(cdata[i] & 0xFF)
        }
        return out
    }
}

/// Blowfish with the expandable key schedule of bcrypt (OpenBSD `blowfish.c`): only what `bcrypt_pbkdf` needs.
struct Blowfish {
    var p: [UInt32] = BlowfishConstants.p
    var s: [UInt32] = BlowfishConstants.s

    /// The next 32 bits of `data` (big-endian), wrapping around.
    static func streamWord(_ data: [UInt8], _ j: inout Int) -> UInt32 {
        var word: UInt32 = 0
        for _ in 0..<4 {
            if j >= data.count { j = 0 }
            word = (word << 8) | UInt32(data[j])
            j += 1
        }
        return word
    }

    @inline(__always)
    private func f(_ x: UInt32) -> UInt32 {
        let a = s[Int(x >> 24)]
        let b = s[256 + Int((x >> 16) & 0xFF)]
        let c = s[512 + Int((x >> 8) & 0xFF)]
        let d = s[768 + Int(x & 0xFF)]
        return ((a &+ b) ^ c) &+ d
    }

    func encipher(_ left: UInt32, _ right: UInt32) -> (UInt32, UInt32) {
        var xl = left
        var xr = right
        xl ^= p[0]
        var i = 1
        while i <= 16 {
            xr ^= f(xl) ^ p[i]
            xl ^= f(xr) ^ p[i + 1]
            i += 2
        }
        return (xr ^ p[17], xl)
    }

    /// `Blowfish_expandstate`: the key into P, then P and S encrypted with the data mixed in.
    mutating func expand(data: [UInt8], key: [UInt8]) {
        var j = 0
        for i in 0..<18 { p[i] ^= Self.streamWord(key, &j) }
        j = 0
        var l: UInt32 = 0
        var r: UInt32 = 0
        var i = 0
        while i < 18 {
            l ^= Self.streamWord(data, &j)
            r ^= Self.streamWord(data, &j)
            (l, r) = encipher(l, r)
            p[i] = l
            p[i + 1] = r
            i += 2
        }
        i = 0
        while i < 1024 {
            l ^= Self.streamWord(data, &j)
            r ^= Self.streamWord(data, &j)
            (l, r) = encipher(l, r)
            s[i] = l
            s[i + 1] = r
            i += 2
        }
    }

    /// `Blowfish_expand0state`: the same without data.
    mutating func expand0(key: [UInt8]) {
        var j = 0
        for i in 0..<18 { p[i] ^= Self.streamWord(key, &j) }
        var l: UInt32 = 0
        var r: UInt32 = 0
        var i = 0
        while i < 18 {
            (l, r) = encipher(l, r)
            p[i] = l
            p[i + 1] = r
            i += 2
        }
        i = 0
        while i < 1024 {
            (l, r) = encipher(l, r)
            s[i] = l
            s[i + 1] = r
            i += 2
        }
    }
}
