import XCTest
@testable import DSLoadKit

final class TOTPTests: XCTestCase {
    func testSHA1KnownVectors() {
        let hex = { (bytes: [UInt8]) in bytes.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(SHA1.hash(Array("abc".utf8))), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(hex(SHA1.hash([])), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        XCTAssertEqual(
            hex(SHA1.hmac(key: Array("key".utf8), message: Array("The quick brown fox jumps over the lazy dog".utf8))),
            "de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9"
        )
    }

    /// Vecteurs de la RFC 6238, annexe B (SHA-1, 8 chiffres).
    func testRFC6238Vectors() {
        let totp = TOTP(secret: Array("12345678901234567890".utf8), digits: 8)
        let vectors: [(TimeInterval, String)] = [
            (59, "94287082"),
            (1_111_111_109, "07081804"),
            (1_111_111_111, "14050471"),
            (1_234_567_890, "89005924"),
            (2_000_000_000, "69279037"),
            (20_000_000_000, "65353130"),
        ]
        for (time, expected) in vectors {
            XCTAssertEqual(totp.code(at: Date(timeIntervalSince1970: time)), expected, "t=\(time)")
        }
    }

    func testBase32AndOtpauthURI() throws {
        // "12345678901234567890" en Base32.
        let base32 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        XCTAssertEqual(Base32.decode(base32), Array("12345678901234567890".utf8))
        XCTAssertEqual(Base32.decode("gezd gnbv-gy3t qojq"), Base32.decode("GEZDGNBVGY3TQOJQ"))
        XCTAssertNil(Base32.decode("not base32 !"))

        let fromKey = try XCTUnwrap(TOTP(base32OrURI: base32))
        let fromURI = try XCTUnwrap(TOTP(base32OrURI: "otpauth://totp/DSM:admin?secret=\(base32)&issuer=DSM"))
        let date = Date(timeIntervalSince1970: 59)
        XCTAssertEqual(fromKey.code(at: date), "287082")
        XCTAssertEqual(fromURI.code(at: date), "287082")
        XCTAssertEqual(fromKey.secondsRemaining(at: date), 1)
    }

    func testFingerprintNormalization() {
        XCTAssertEqual(CertificateFingerprint.normalize("AB:cd 01"), "abcd01")
        XCTAssertEqual(CertificateFingerprint.display("ABCD01"), "ab:cd:01")
    }
}
