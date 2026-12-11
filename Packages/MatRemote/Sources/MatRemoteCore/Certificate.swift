import CryptoKit
import Foundation
import Security

/// What the engines need of a server's X.509 certificate (DER), read with a tiny DER reader of our own: the SubjectPublicKey (what .NET's
/// `X509Certificate.GetPublicKey()` gives – CredSSP binds to it, MS-CSSP 3.1.5), the subject and issuer as a person reads them, the SHA-256.
/// Nothing here checks a signature or a chain: that is the system's trust (`SecTrust`), and then the person's decision.
public enum Certificate {
    /// SHA-256 of the DER, lowercase hex (the fingerprint known hosts are kept by).
    public static func sha256Hex(_ der: [UInt8]) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// The contents of the certificate's subjectPublicKey BIT STRING without its unused-bits byte: for RSA the PKCS#1 RSAPublicKey
    /// (`SEQUENCE { modulus, publicExponent }`), for EC the point (`04 || X || Y`).
    public static func subjectPublicKey(_ der: [UInt8]) throws -> [UInt8] {
        let info = try parts(der).subjectPublicKeyInfo
        var reader = DERReader(info)
        var spki = try reader.read(tag: 0x30).contents
        _ = try spki.read(tag: 0x30) // the algorithm
        let bits = try spki.read(tag: 0x03).value
        guard let unused = bits.first, unused == 0 else {
            throw ScreenError(.protocolError, "The server's certificate holds a public key that is not whole bytes.")
        }
        return Array(bits.dropFirst())
    }

    /// The subject as a person reads it: its common name, else the whole name ("O=…, OU=…").
    public static func subject(_ der: [UInt8]) throws -> String {
        try displayName(parts(der).subject)
    }

    /// The issuer as a person reads it: its common name, else the whole name.
    public static func issuer(_ der: [UInt8]) throws -> String {
        try displayName(parts(der).issuer)
    }

    /// What the person decides on, from the DER and what the system said of it.
    public static func info(der: [UInt8], host: String, port: Int, systemTrusted: Bool) -> CertificateInfo {
        let subject = (try? subject(der)).flatMap { $0.isEmpty ? nil : $0 } ?? summary(der) ?? ""
        let issuer = (try? issuer(der)) ?? ""
        return CertificateInfo(host: host, port: port, sha256: sha256Hex(der), subject: subject, issuer: issuer,
                               systemTrusted: systemTrusted, der: der)
    }

    /// The system's own short name of the certificate (SecCertificateCopySubjectSummary).
    static func summary(_ der: [UInt8]) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, Data(der) as CFData) else { return nil }
        return SecCertificateCopySubjectSummary(certificate) as String?
    }

    // Certificate ::= SEQUENCE { tbsCertificate, signatureAlgorithm, signatureValue }
    // TBSCertificate ::= SEQUENCE { [0] version OPTIONAL, serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo, … }
    struct Parts {
        var issuer: [UInt8]
        var subject: [UInt8]
        var subjectPublicKeyInfo: [UInt8]
    }

    static func parts(_ der: [UInt8]) throws -> Parts {
        var outer = DERReader(der)
        var certificate = try outer.read(tag: 0x30).contents
        var tbs = try certificate.read(tag: 0x30).contents
        if tbs.peekTag == 0xA0 { _ = try tbs.read() }      // version
        _ = try tbs.read(tag: 0x02)                          // serialNumber
        _ = try tbs.read(tag: 0x30)                          // signature
        let issuer = try tbs.read(tag: 0x30).value
        _ = try tbs.read(tag: 0x30)                          // validity
        let subject = try tbs.read(tag: 0x30).value
        let spki = try tbs.read(tag: 0x30).whole
        return Parts(issuer: issuer, subject: subject, subjectPublicKeyInfo: spki)
    }

    // Name ::= SEQUENCE OF RelativeDistinguishedName; RDN ::= SET OF AttributeTypeAndValue { type OID, value ANY }
    static func displayName(_ name: [UInt8]) throws -> String {
        var rdns = DERReader(name)
        var attributes: [(String, String)] = []
        while !rdns.isAtEnd {
            var set = try rdns.read(tag: 0x31).contents
            while !set.isAtEnd {
                var pair = try set.read(tag: 0x30).contents
                let oid = try pair.read(tag: 0x06).value
                let value = try pair.read()
                attributes.append((label(oid), string(value)))
            }
        }
        if let common = attributes.last(where: { $0.0 == "CN" }), !common.1.isEmpty {
            return common.1
        }
        return attributes.map { "\($0.0)=\($0.1)" }.joined(separator: ", ")
    }

    static func label(_ oid: [UInt8]) -> String {
        switch oid {
        case [0x55, 0x04, 0x03]: return "CN"
        case [0x55, 0x04, 0x06]: return "C"
        case [0x55, 0x04, 0x07]: return "L"
        case [0x55, 0x04, 0x08]: return "ST"
        case [0x55, 0x04, 0x0A]: return "O"
        case [0x55, 0x04, 0x0B]: return "OU"
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x01]: return "E"
        case [0x09, 0x92, 0x26, 0x89, 0x93, 0xF2, 0x2C, 0x64, 0x01, 0x19]: return "DC"
        default: return dotted(oid)
        }
    }

    static func dotted(_ oid: [UInt8]) -> String {
        guard let first = oid.first else { return "" }
        var parts = [Int(first) / 40, Int(first) % 40]
        var value = 0
        for byte in oid.dropFirst() {
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 { parts.append(value); value = 0 }
        }
        return parts.map(String.init).joined(separator: ".")
    }

    static func string(_ element: DERElement) -> String {
        switch element.tag {
        case 0x1E: // BMPString: UTF-16 big endian
            var units: [UInt16] = []
            var index = 0
            while index + 1 < element.value.count {
                units.append(UInt16(element.value[index]) << 8 | UInt16(element.value[index + 1]))
                index += 2
            }
            return String(decoding: units, as: UTF16.self)
        case 0x0C, 0x13, 0x16, 0x14, 0x1A: // UTF8String, PrintableString, IA5String, TeletexString, VisibleString
            return String(decoding: element.value, as: UTF8.self)
        default:
            return element.value.map { String(format: "%02x", $0) }.joined()
        }
    }
}

/// One DER element: its tag, its contents, and the element as it stood (tag and length included).
struct DERElement {
    var tag: UInt8
    var value: [UInt8]
    var whole: [UInt8]
    var contents: DERReader { DERReader(value) }
}

/// A tiny reader of DER (single-byte tags, definite lengths) – enough for a certificate's outer structure.
struct DERReader {
    private let bytes: [UInt8]
    private var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { position >= bytes.count }
    var peekTag: UInt8? { isAtEnd ? nil : bytes[position] }

    mutating func read(tag expected: UInt8? = nil) throws -> DERElement {
        let start = position
        guard position < bytes.count else { throw Self.broken }
        let tag = bytes[position]
        position += 1
        if let expected, tag != expected { throw Self.broken }
        guard position < bytes.count else { throw Self.broken }
        var length = Int(bytes[position])
        position += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard count >= 1, count <= 4, position + count <= bytes.count else { throw Self.broken }
            length = 0
            for _ in 0..<count {
                length = length << 8 | Int(bytes[position])
                position += 1
            }
        }
        guard length >= 0, position + length <= bytes.count else { throw Self.broken }
        let value = Array(bytes[position..<position + length])
        position += length
        return DERElement(tag: tag, value: value, whole: Array(bytes[start..<position]))
    }

    static let broken = ScreenError(.protocolError, "The server's certificate could not be read.")
}
