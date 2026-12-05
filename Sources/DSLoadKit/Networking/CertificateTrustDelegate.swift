#if canImport(Security) && canImport(CryptoKit)
import CryptoKit
import Foundation
import Security

/// Valide les certificats TLS : d'abord la validation système, puis, à défaut,
/// l'égalité exacte avec une empreinte SHA-256 épinglée par l'utilisateur.
/// Si le certificat est refusé, son empreinte est mémorisée pour être proposée à l'utilisateur.
final class CertificateTrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let pinned: Set<String>
    private let lock = NSLock()
    private var rejected: [String: String] = [:]

    init(pinnedSHA256: [String]) {
        self.pinned = Set(pinnedSHA256.map(CertificateFingerprint.normalize))
    }

    func rejectedFingerprint(for host: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return rejected[host]
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }

        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let fingerprint = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()

        if pinned.contains(fingerprint) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lock.lock()
            rejected[challenge.protectionSpace.host] = fingerprint
            lock.unlock()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
#endif
