import Security
import XCTest
@testable import MatRemoteCore

/// The certificate reader against certificates made with OpenSSL (`openssl req -x509 -newkey rsa:2048 -subj "/CN=matremote-test.local/O=Mat Test"`
/// and an EC P-256 one, `/CN=ec-test/O=Mat Test`), and against the system's own view of the key (SecCertificateCopyKey).
final class CertificateTests: XCTestCase {
    static let rsaCertificate = [UInt8](Data(base64Encoded: """
        MIIDRTCCAi2gAwIBAgIUYxdjPgqhH5c1rwD56Ww+WGRP1K0wDQYJKoZIhvcNAQELBQAwMjEdMBsGA1UEAwwUbWF0cmVtb3RlLXRlc3QubG9jYWwxETAPBgNV
        BAoMCE1hdCBUZXN0MB4XDTI2MTIxMTA4MDQxMFoXDTM2MTIwODA4MDQxMFowMjEdMBsGA1UEAwwUbWF0cmVtb3RlLXRlc3QubG9jYWwxETAPBgNVBAoMCE1h
        dCBUZXN0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEApYnZIooZEuyRrhYRMchyzz5AR58dZ5AcDXJP36bGL3WYfl/3lQwUaPIvsON0By83yL4p
        ba8CN8lFCgSeuDUQTpcok2LkmFIuj25duzELWy9A8gm4qbJdL+yVy+8zY7rA+ueaknjskgoP9fl+QZYnDcHSyxyEHrA76nNxFo96VMwagztRZeZKshm5Z0bD
        aYcl6lN1PLaBZz14BHsSAC9j3Y7VSPqqZIVces4I1pG225PeeUy+R1f8a5gDCMNAeZ4MXsgsNU6I7qgUeLYddl1c0nF5KZ67tL4eWzFWIYUevDkcjW/BOb21
        XALnr3ohFnzDILYwsJ71i5isilwnkqh4WwIDAQABo1MwUTAdBgNVHQ4EFgQUJExPbkWYkTbFX/26H2IRSrlwLNAwHwYDVR0jBBgwFoAUJExPbkWYkTbFX/26
        H2IRSrlwLNAwDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEAayqqj2mBs4r81u2nkX0GcKpyvYQoUXnbhOfvqzt4J2FLMznVnMh6rGDdG17O
        tAJmBVD2jgtDLinRKCpXGazjACLdj9NowBH8DsdsVfDY9JDzINM+TUT14XmyqpLWjGhTB0SGo/z3MSydW3m24GFz+JSeSTGjlkLCplXhqgHKDnNi85HYxv1c
        CzgJ0iyalvGDxifhVuMZ1CJnruWxlAA8OOUs0Scx7qWCJjHk3ITLxkheCx0s3a94XuzI0x2zSw5Ph1YcFyEseh4VsMe4RYW7DGxmUj7Fs2rS5TfQ/hAN2ffV
        YvV7VuyYRFqLAM6u1+yYO82Eub/9JFzJ6Ef1nef9ng==
        """, options: .ignoreUnknownCharacters)!)

    /// `openssl x509 -pubkey | openssl pkey -pubin -outform DER` without the SubjectPublicKeyInfo header: the PKCS#1 RSAPublicKey.
    static let rsaPublicKeyHex = """
        3082010a0282010100a589d9228a1912ec91ae161131c872cf3e40479f1d67901c0d724fdfa6c62f75987e5ff7950c1468f22fb0e374072f37c8be29
        6daf0237c9450a049eb835104e97289362e498522e8f6e5dbb310b5b2f40f209b8a9b25d2fec95cbef3363bac0fae79a9278ec920a0ff5f97e419627
        0dc1d2cb1c841eb03bea7371168f7a54cc1a833b5165e64ab219b96746c3698725ea53753cb681673d78047b12002f63dd8ed548faaa64855c7ace08
        d691b6db93de794cbe4757fc6b980308c340799e0c5ec82c354e88eea81478b61d765d5cd27179299ebbb4be1e5b315621851ebc391c8d6fc139bdb5
        5c02e7af7a21167cc320b630b09ef58b98ac8a5c2792a8785b0203010001
        """.filter { !$0.isWhitespace }

    static let ecCertificate = [UInt8](Data(base64Encoded: """
        MIIBizCCATKgAwIBAgIBBzAKBggqhkjOPQQDAjAlMRAwDgYDVQQDDAdlYy10ZXN0MREwDwYDVQQKDAhNYXQgVGVzdDAeFw0yNjEyMTEwODA0MTBaFw0zNjEy
        MDgwODA0MTBaMCUxEDAOBgNVBAMMB2VjLXRlc3QxETAPBgNVBAoMCE1hdCBUZXN0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE7wWgyo7eF04cPpd88eDG
        KvCVfALKjYfNpM/mxSMviy2G0tR7VNCl1lDvvameV/lH5Gu9CFP/wMU9un9W2zZPgKNTMFEwHQYDVR0OBBYEFBSneb+LFNN95uKj45upcIqJgy/MMB8GA1Ud
        IwQYMBaAFBSneb+LFNN95uKj45upcIqJgy/MMA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDRwAwRAIfEnugIqeCCbzxwjukkD6VnDK3XnSUVcmTImLF
        mR0+oAIhAOHJhvB48CVe5Bz/UoXnfbyqU/7VjDopdRRXARprsJaO
        """, options: .ignoreUnknownCharacters)!)

    static let ecPointHex = "04ef05a0ca8ede174e1c3e977cf1e0c62af0957c02ca8d87cda4cfe6c5232f8b2d86d2d47b54d0a5d650efbda99e57f947e46bbd0853ffc0c53dba7f56db364f80"

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    func testTheRsaPublicKeyIsThePkcs1KeyOfTheBitString() throws {
        let key = try Certificate.subjectPublicKey(Self.rsaCertificate)
        XCTAssertEqual(Self.hex(key), Self.rsaPublicKeyHex)
        XCTAssertEqual(Array(key.prefix(4)), [0x30, 0x82, 0x01, 0x0A])
    }

    func testTheEcPublicKeyIsThePoint() throws {
        XCTAssertEqual(Self.hex(try Certificate.subjectPublicKey(Self.ecCertificate)), Self.ecPointHex)
    }

    func testThePublicKeyIsWhatTheSystemGivesOfTheKey() throws {
        for der in [Self.rsaCertificate, Self.ecCertificate] {
            let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(der) as CFData))
            let secKey = try XCTUnwrap(SecCertificateCopyKey(certificate))
            let external = try XCTUnwrap(SecKeyCopyExternalRepresentation(secKey, nil) as Data?)
            XCTAssertEqual(try Certificate.subjectPublicKey(der), [UInt8](external))
        }
    }

    func testSubjectIssuerAndFingerprint() throws {
        XCTAssertEqual(try Certificate.subject(Self.rsaCertificate), "matremote-test.local")
        XCTAssertEqual(try Certificate.issuer(Self.rsaCertificate), "matremote-test.local")
        XCTAssertEqual(Certificate.sha256Hex(Self.rsaCertificate), "6f06bc2ab8ce873e51a727666bef88371bb4fc64b981fc8a2d1ccf38144e3c1b")
        XCTAssertEqual(Certificate.sha256Hex(Self.ecCertificate), "0fb20b0b72e89a2e11a27cc6bfe08211b88b9840cc97b51a8abf891c1f0cdf09")
        let info = Certificate.info(der: Self.ecCertificate, host: "10.0.0.1", port: 3389, systemTrusted: false)
        XCTAssertEqual(info.subject, "ec-test")
        XCTAssertEqual(info.issuer, "ec-test")
        XCTAssertEqual(info.host, "10.0.0.1")
        XCTAssertEqual(info.port, 3389)
        XCTAssertEqual(info.sha256, "0fb20b0b72e89a2e11a27cc6bfe08211b88b9840cc97b51a8abf891c1f0cdf09")
        XCTAssertEqual(info.der, Self.ecCertificate)
        XCTAssertFalse(info.systemTrusted)
    }

    func testANameWithoutCommonNameIsWrittenOut() throws {
        // SET { SEQUENCE { OID 2.5.4.10, UTF8String "Mat" } }, SET { SEQUENCE { OID 2.5.4.6, PrintableString "DE" } }
        let name: [UInt8] = [0x31, 0x0C, 0x30, 0x0A, 0x06, 0x03, 0x55, 0x04, 0x0A, 0x0C, 0x03, 0x4D, 0x61, 0x74,
                             0x31, 0x0B, 0x30, 0x09, 0x06, 0x03, 0x55, 0x04, 0x06, 0x13, 0x02, 0x44, 0x45]
        XCTAssertEqual(try Certificate.displayName(name), "O=Mat, C=DE")
        XCTAssertEqual(Certificate.dotted([0x2B, 0x06, 0x01, 0x04, 0x01, 0x82, 0x37]), "1.3.6.1.4.1.311")
    }

    func testBrokenCertificatesThrow() {
        XCTAssertThrowsError(try Certificate.subjectPublicKey([]))
        XCTAssertThrowsError(try Certificate.subjectPublicKey([0x30, 0x82, 0x01]))
        XCTAssertThrowsError(try Certificate.subjectPublicKey(Array(Self.rsaCertificate.prefix(200))))
        XCTAssertThrowsError(try Certificate.subjectPublicKey([0x02, 0x01, 0x00]))
    }
}
