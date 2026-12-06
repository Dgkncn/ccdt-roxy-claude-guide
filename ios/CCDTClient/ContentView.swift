import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var auth = AuthSessionManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showTokenPlain = false
    @State private var pillOffsetY: CGFloat = 140
    @State private var dragDeltaY: CGFloat = 0
    @FocusState private var isTotpFocused: Bool

    private let bgDark = Color(red: 0.067, green: 0.082, blue: 0.110)
    private let cardDark = Color(red: 0.106, green: 0.129, blue: 0.169)
    private let accentBlue = Color(red: 0.235, green: 0.510, blue: 0.965)

    var body: some View {
        ZStack {
            bgDark.ignoresSafeArea()

            switch auth.stage {
            case .checking:
                checkingView

            case .setup:
                setupView

            case .unlock2FA:
                unlock2FAView

            case .ready:
                if let baseURL = auth.activeBaseURL {
                    readyWebContainer(baseURL: baseURL)
                } else {
                    setupView
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await auth.bootstrap()
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                Task { await auth.recheckOnForeground() }
            }
        }
    }

    // MARK: - 1. Checking View

    private var checkingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.25)
                .tint(.white)
            Text("正在连接 CC Desk Tunnel…")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.72))
        }
    }

    // MARK: - 2. First-Time Setup View (Persists Server + PROXY_TOKEN in Keychain)

    private var setupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CC Desk Tunnel")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(.white)
                        Text("首次配置后，服务凭据将永久加密保存在 iOS 钥匙串中")
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.65))
                    }
                    Spacer()
                    if KeychainStore.hasSavedCredentials {
                        Button("返回解锁") {
                            auth.lockManually()
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(accentBlue)
                    }
                }
                .padding(.bottom, 4)

                // Server Address
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("服务端访问地址")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white.opacity(0.8))
                        Spacer()
                        Button("粘贴地址") {
                            if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                                auth.serverInput = clip
                            }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(accentBlue)
                    }

                    TextField("https://服务器IP:8787", text: $auth.serverInput)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(13)
                        .background(Color.black.opacity(0.28))
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                        .foregroundColor(.white)
                }

                // Service Token (Persisted in Keychain)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("服务凭据 (仅需输入一次，永久保存)")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white.opacity(0.8))
                        Spacer()
                        Button("一键粘贴凭据") {
                            if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                                auth.tokenInput = clip
                            }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(accentBlue)
                    }

                    HStack(spacing: 8) {
                        Group {
                            if showTokenPlain {
                                TextField("粘贴 64 位 PROXY_TOKEN 服务凭据", text: $auth.tokenInput)
                            } else {
                                SecureField("粘贴 64 位 PROXY_TOKEN 服务凭据", text: $auth.tokenInput)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundColor(.white)

                        Button {
                            showTokenPlain.toggle()
                        } label: {
                            Image(systemName: showTokenPlain ? "eye.slash" : "eye")
                                .foregroundColor(.white.opacity(0.6))
                        }
                    }
                    .padding(13)
                    .background(Color.black.opacity(0.28))
                    .cornerRadius(12)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                }

                // Optional 2FA Code on First Sign-in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("两步验证动态码 (6 位数字，未开启可留空)")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white.opacity(0.8))
                        Spacer()
                        Button("粘贴验证码") {
                            pasteTotpFromClipboard(autoSubmit: false)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(accentBlue)
                    }

                    TextField("000000", text: totpBinding(autoSubmitOnSix: false))
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .padding(13)
                        .background(Color.black.opacity(0.28))
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                        .foregroundColor(.white)
                }

                if !auth.errorMessage.isEmpty {
                    Text(auth.errorMessage)
                        .font(.footnote)
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    Task { await auth.submitSetupLogin() }
                } label: {
                    HStack(spacing: 8) {
                        if auth.isBusy {
                            ProgressView().tint(.white)
                        }
                        Text(auth.isBusy ? "正在验证并保存…" : "保存凭据并登录")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(accentBlue)
                    .foregroundColor(.white)
                    .cornerRadius(14)
                }
                .disabled(auth.isBusy)

                HStack {
                    Button("重置此服务器证书信任") {
                        auth.resetCertificatePin()
                    }
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.5))

                    Spacer()

                    if KeychainStore.hasSavedCredentials {
                        Button("清除已存凭据") {
                            KeychainStore.clearAllCredentials()
                            auth.tokenInput = ""
                            auth.errorMessage = "已清除钥匙串中的服务凭据"
                        }
                        .font(.caption)
                        .foregroundColor(.red.opacity(0.8))
                    }
                }
                .padding(.top, 4)
            }
            .padding(22)
            .background(cardDark)
            .cornerRadius(22)
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.vertical, 28)
        }
    }

    // MARK: - 3. Subsequent 2FA-Only Fast Unlock View (Zero Token Re-Entry!)

    private var unlock2FAView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)

            VStack(spacing: 20) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundColor(.green)
                        Text(auth.displayHost)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(999)

                    Spacer()

                    Button {
                        auth.openCredentialEditor()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                            Text("设置/换凭据")
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.7))
                    }
                }

                VStack(spacing: 6) {
                    Text("安全验证解锁")
                        .font(.system(size: 23, weight: .bold))
                        .foregroundColor(.white)
                    Text("✓ 服务凭据已从 iOS 钥匙串自动加载，仅需输入 6 位动态码")
                        .font(.footnote)
                        .foregroundColor(.green.opacity(0.9))
                        .multilineTextAlignment(.center)
                }

                // 6-digit TOTP box input (auto-submits immediately upon 6th digit)
                ZStack {
                    TextField("", text: totpBinding(autoSubmitOnSix: true))
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($isTotpFocused)
                        .opacity(0.02)
                        .frame(height: 58)

                    HStack(spacing: 8) {
                        ForEach(0..<6, id: \.self) { index in
                            let chars = Array(auth.totpCode)
                            let ch = index < chars.count ? String(chars[index]) : ""
                            let active = index == chars.count
                            Text(ch)
                                .font(.system(size: 24, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 56)
                                .background(Color.black.opacity(0.32))
                                .cornerRadius(12)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(active ? accentBlue : Color.white.opacity(0.14), lineWidth: active ? 2 : 1)
                                )
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isTotpFocused = true
                    }
                }

                if !auth.errorMessage.isEmpty {
                    Text(auth.errorMessage)
                        .font(.footnote)
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    pasteTotpFromClipboard(autoSubmit: true)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.on.clipboard")
                        Text("一键粘贴 6 位动态码并登录")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white.opacity(0.10))
                    .foregroundColor(.white)
                    .cornerRadius(13)
                }
                .disabled(auth.isBusy)

                Button {
                    Task { await auth.submitUnlock2FA() }
                } label: {
                    HStack(spacing: 8) {
                        if auth.isBusy {
                            ProgressView().tint(.white)
                        }
                        Text(auth.isBusy ? "正在验证…" : (auth.totpRequired ? "解锁进入" : "免密一键重连"))
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(accentBlue)
                    .foregroundColor(.white)
                    .cornerRadius(14)
                }
                .disabled(auth.isBusy)
            }
            .padding(22)
            .background(cardDark)
            .cornerRadius(24)
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.09), lineWidth: 1))
            .padding(.horizontal, 16)

            Spacer()
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                isTotpFocused = true
            }
        }
    }

    // MARK: - 4. Full-Screen Mobile-Adapted Web Container + Floating Quick Menu

    private func readyWebContainer(baseURL: URL) -> some View {
        ZStack(alignment: .topTrailing) {
            MobileWebView(
                baseURL: baseURL,
                reloadToken: auth.reloadToken,
                onSessionExpired: {
                    auth.handleWebSessionExpired()
                }
            )
            // Respect top notch / Dynamic Island safe area cleanly; bottom inset handled in CSS
            .ignoresSafeArea(.container, edges: .bottom)

            Menu {
                Button {
                    auth.reloadToken = UUID()
                } label: {
                    Label("刷新界面", systemImage: "arrow.clockwise")
                }

                Button {
                    auth.lockManually()
                } label: {
                    Label("锁定 (回 2FA 验证页)", systemImage: "lock")
                }

                Divider()

                Button {
                    auth.openCredentialEditor()
                } label: {
                    Label("服务器与凭据设置", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.15), lineWidth: 0.8))
            }
            .padding(.trailing, 8)
            .offset(y: max(56, min(520, pillOffsetY + dragDeltaY)))
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { val in
                        dragDeltaY = val.translation.height
                    }
                    .onEnded { val in
                        pillOffsetY = max(56, min(520, pillOffsetY + val.translation.height))
                        dragDeltaY = 0
                    }
            )
        }
    }

    // MARK: - Helpers

    private func totpBinding(autoSubmitOnSix: Bool) -> Binding<String> {
        Binding(
            get: { auth.totpCode },
            set: { newVal in
                let digits = String(newVal.filter(\.isNumber).prefix(6))
                let changed = digits != auth.totpCode
                auth.totpCode = digits
                if autoSubmitOnSix && changed && digits.count == 6 && !auth.isBusy {
                    Task { await auth.submitUnlock2FA() }
                }
            }
        )
    }

    private func pasteTotpFromClipboard(autoSubmit: Bool) {
        guard let raw = UIPasteboard.general.string else {
            auth.errorMessage = "剪贴板为空，请先复制 6 位验证码"
            return
        }
        let digits = String(raw.filter(\.isNumber).prefix(6))
        guard digits.count == 6 else {
            auth.errorMessage = "剪贴板中未识别到 6 位数字验证码"
            return
        }
        auth.totpCode = digits
        if autoSubmit && !auth.isBusy {
            Task { await auth.submitUnlock2FA() }
        }
    }
}
