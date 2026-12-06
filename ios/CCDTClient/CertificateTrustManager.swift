import CryptoKit
import Foundation
import Security

final class CertificateTrustManager: NSObject, URLSessionDelegate {
    static let shared = CertificateTrustManager()

    func evaluate(
        challenge: URLAuthenticationChallenge,
        configuredHost: String?,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let host = challenge.protectionSpace.host.lowercased()
        guard let targetHost = configuredHost?.lowercased(), host == targetHost else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if SecTrustEvaluateWithError(serverTrust, nil) {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
            return
        }

        guard let cfChain = SecTrustCopyCertificateChain(serverTrust),
              let chain = cfChain as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let certData = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: certData)
        let fingerprint = digest.map { String(format: "%02X", $0) }.joined(separator: ":")

        if let pinned = KeychainStore.pinnedFingerprint(for: host) {
            if pinned.uppercased() == fingerprint.uppercased() {
                completionHandler(.useCredential, URLCredential(trust: serverTrust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        } else {
            KeychainStore.savePinnedFingerprint(fingerprint, for: host)
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let configuredHost = KeychainStore.normalizedBaseURL(from: KeychainStore.serverURLString)?.host
        evaluate(challenge: challenge, configuredHost: configuredHost, completionHandler: completionHandler)
    }
}
