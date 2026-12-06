import Foundation
import WebKit

@MainActor
final class AuthSessionManager: ObservableObject {
    enum Stage: Equatable {
        case checking
        case setup
        case unlock2FA
        case ready
    }

    @Published var stage: Stage = .checking
    @Published var serverInput: String = KeychainStore.serverURLString
    @Published var tokenInput: String = KeychainStore.serviceToken
    @Published var totpCode: String = ""
    @Published var totpRequired: Bool = true
    @Published var isBusy: Bool = false
    @Published var errorMessage: String = ""
    @Published var reloadToken: UUID = UUID()

    private lazy var urlSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        return URLSession(configuration: cfg, delegate: CertificateTrustManager.shared, delegateQueue: nil)
    }()

    var activeBaseURL: URL? {
        KeychainStore.normalizedBaseURL(from: KeychainStore.serverURLString)
    }

    var displayHost: String {
        guard let url = activeBaseURL else { return KeychainStore.serverURLString }
        if let port = url.port {
            return "\(url.host ?? ""):\(port)"
        }
        return url.host ?? url.absoluteString
    }

    func bootstrap() async {
        errorMessage = ""
        serverInput = KeychainStore.serverURLString
        tokenInput = KeychainStore.serviceToken

        guard KeychainStore.hasSavedCredentials, let baseURL = activeBaseURL else {
            stage = .setup
            return
        }

        stage = .checking
        await checkExistingSession(baseURL: baseURL, allowSilentLoginIfNoTotp: true)
    }

    func recheckOnForeground() async {
        guard stage == .ready, let baseURL = activeBaseURL else { return }
        do {
            let state = try await fetchSessionState(baseURL: baseURL)
            totpRequired = state.totpEnabled
            if !state.authenticated {
                if !state.totpEnabled {
                    await submitUnlock2FA()
                } else {
                    totpCode = ""
                    errorMessage = ""
                    stage = .unlock2FA
                }
            }
        } catch {
            // Keep current view on transient mobile network switch
        }
    }

    func handleWebSessionExpired() {
        guard stage == .ready else { return }
        totpCode = ""
        errorMessage = ""
        if KeychainStore.hasSavedCredentials {
            stage = .unlock2FA
            if !totpRequired {
                Task { await submitUnlock2FA() }
            }
        } else {
            stage = .setup
        }
    }

    func openCredentialEditor() {
        serverInput = KeychainStore.serverURLString
        tokenInput = KeychainStore.serviceToken
        totpCode = ""
        errorMessage = ""
        stage = .setup
    }

    func lockManually() {
        guard KeychainStore.hasSavedCredentials else {
            stage = .setup
            return
        }
        totpCode = ""
        errorMessage = ""
        stage = .unlock2FA
    }

    func resetCertificatePin() {
        if let host = KeychainStore.normalizedBaseURL(from: serverInput)?.host {
            KeychainStore.clearPinnedFingerprint(for: host)
            errorMessage = "已重置该服务器的证书指纹记录，下次连接将重新绑定。"
        }
    }

    func submitSetupLogin() async {
        errorMessage = ""
        guard let baseURL = KeychainStore.normalizedBaseURL(from: serverInput) else {
            errorMessage = "请输入有效的服务器地址（例如 https://1.2.3.4:8787）"
            return
        }
        let cleanToken = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanToken.count >= 16 else {
            errorMessage = "服务凭据长度不正确，请粘贴完整的服务凭据"
            return
        }

        let previousHost = KeychainStore.normalizedBaseURL(from: KeychainStore.serverURLString)?.host
        if let prev = previousHost, prev.lowercased() != baseURL.host?.lowercased() {
            KeychainStore.clearPinnedFingerprint(for: prev)
        }
        KeychainStore.serverURLString = baseURL.absoluteString

        isBusy = true
        defer { isBusy = false }

        do {
            let sessionInfo = try await fetchSessionState(baseURL: baseURL)
            totpRequired = sessionInfo.totpEnabled
            let cleanCode = totpCode.filter(\.isNumber)
            if sessionInfo.totpEnabled && cleanCode.count != 6 {
                // Save token immediately so user only needs to enter 6-digit 2FA
                KeychainStore.serviceToken = cleanToken
                totpCode = ""
                errorMessage = "该服务端已开启两步验证，请输入 6 位动态验证码完成首次登录"
                stage = .unlock2FA
                return
            }

            try await performLogin(baseURL: baseURL, password: cleanToken, code: sessionInfo.totpEnabled ? cleanCode : nil)
            KeychainStore.serviceToken = cleanToken
            totpCode = ""
            reloadToken = UUID()
            stage = .ready
        } catch {
            errorMessage = friendlyError(error)
        }
    }

    func submitUnlock2FA() async {
        guard !isBusy else { return }
        errorMessage = ""
        guard let baseURL = activeBaseURL else {
            stage = .setup
            return
        }
        let savedToken = KeychainStore.serviceToken
        guard !savedToken.isEmpty else {
            stage = .setup
            return
        }

        let cleanCode = totpCode.filter(\.isNumber)
        if totpRequired && cleanCode.count != 6 {
            errorMessage = "请输入完整的 6 位数字动态验证码"
            return
        }

        isBusy = true
        defer { isBusy = false }

        do {
            try await performLogin(baseURL: baseURL, password: savedToken, code: totpRequired ? cleanCode : nil)
            totpCode = ""
            reloadToken = UUID()
            stage = .ready
        } catch {
            totpCode = ""
            errorMessage = friendlyError(error)
        }
    }

    // MARK: - Internal Networking & Cookie Sync

    private struct SessionStateResponse: Decodable {
        let authenticated: Bool
        let totpEnabled: Bool
    }

    private struct ErrorResponse: Decodable {
        let error: String?
        let code: String?
    }

    private func originString(for baseURL: URL) -> String {
        var comps = URLComponents()
        comps.scheme = baseURL.scheme ?? "https"
        comps.host = baseURL.host
        comps.port = baseURL.port
        return comps.string ?? baseURL.absoluteString
    }

    private func checkExistingSession(baseURL: URL, allowSilentLoginIfNoTotp: Bool) async {
        do {
            let state = try await fetchSessionState(baseURL: baseURL)
            totpRequired = state.totpEnabled
            if state.authenticated {
                stage = .ready
            } else if allowSilentLoginIfNoTotp && !state.totpEnabled {
                stage = .unlock2FA
                await submitUnlock2FA()
            } else {
                totpCode = ""
                stage = .unlock2FA
            }
        } catch {
            totpCode = ""
            errorMessage = friendlyError(error)
            stage = .unlock2FA
        }
    }

    private func fetchSessionState(baseURL: URL) async throws -> SessionStateResponse {
        let sessionURL = URL(string: baseURL.absoluteString + "/api/session")!
        var req = URLRequest(url: sessionURL)
        req.httpMethod = "GET"
        let origin = originString(for: baseURL)
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue(baseURL.absoluteString + "/", forHTTPHeaderField: "Referer")

        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let matching = cookies.filter { cookieMatches($0, url: sessionURL) }
        if !matching.isEmpty {
            let headers = HTTPCookie.requestHeaderFields(with: matching)
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }

        let (data, resp) = try await urlSession.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw NSError(domain: "CCDT", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的服务端响应"])
        }
        if http.statusCode == 404 {
            throw NSError(domain: "CCDT", code: 404, userInfo: [NSLocalizedDescriptionKey: "服务端返回 404：请确认已开启 Web 访问，且访问路径填写正确"])
        }
        guard (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "CCDT", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "检查会话状态失败 (HTTP \(http.statusCode))"])
        }
        return try JSONDecoder().decode(SessionStateResponse.self, from: data)
    }

    private func performLogin(baseURL: URL, password: String, code: String?) async throws {
        let loginURL = URL(string: baseURL.absoluteString + "/api/login")!
        var req = URLRequest(url: loginURL)
        req.httpMethod = "POST"
        let origin = originString(for: baseURL)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue(baseURL.absoluteString + "/", forHTTPHeaderField: "Referer")

        var payload: [String: String] = ["password": password]
        if let code = code, !code.isEmpty {
            payload["code"] = code
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await urlSession.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw NSError(domain: "CCDT", code: -1, userInfo: [NSLocalizedDescriptionKey: "服务端无响应"])
        }

        if !(200..<300).contains(http.statusCode) {
            if let errObj = try? JSONDecoder().decode(ErrorResponse.self, from: data),
               let msg = errObj.error, !msg.isEmpty {
                throw NSError(domain: "CCDT", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            if http.statusCode == 401 {
                throw NSError(domain: "CCDT", code: 401, userInfo: [NSLocalizedDescriptionKey: "验证未通过：请检查 6 位动态验证码是否正确（若更换过服务端凭据，请点右上角更新凭据）"])
            }
            if http.statusCode == 429 {
                throw NSError(domain: "CCDT", code: 429, userInfo: [NSLocalizedDescriptionKey: "尝试过于频繁，请稍等几秒后再试"])
            }
            throw NSError(domain: "CCDT", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "登录失败 (HTTP \(http.statusCode))"])
        }

        // Extract Set-Cookie headers and sync into WKWebView's cookie store
        var headerFields: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let ks = k as? String, let vs = v as? String {
                headerFields[ks] = vs
            }
        }
        let responseCookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: loginURL)
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in responseCookies {
            await store.setCookie(cookie)
        }
        if let sessionCookies = urlSession.configuration.httpCookieStorage?.cookies(for: loginURL) {
            for cookie in sessionCookies {
                await store.setCookie(cookie)
            }
        }
    }

    private func cookieMatches(_ cookie: HTTPCookie, url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return host == domain || host.hasSuffix("." + domain)
    }

    private func friendlyError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut:
                return "连接服务器超时，请检查手机网络或服务器端口是否可达"
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost:
                return "无法连接到服务器，请核对地址与端口"
            case NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed:
                return "TLS 证书校验未通过（若服务器刚更换过证书，请点右上角重置证书信任）"
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
