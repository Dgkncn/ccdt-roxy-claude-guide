import SwiftUI
import UIKit
import WebKit

struct MobileWebView: UIViewRepresentable {
    let baseURL: URL
    let reloadToken: UUID
    let onSessionExpired: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSessionExpired: onSessionExpired)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true

        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "ccdtBridge")
        contentController.addUserScript(
            WKUserScript(source: Self.mobileAdaptationScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.07, green: 0.09, blue: 0.12, alpha: 1.0)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = false

        context.coordinator.loadedToken = reloadToken
        context.coordinator.loadedHost = baseURL.host
        let entryURL = URL(string: baseURL.absoluteString + "/") ?? baseURL
        webView.load(URLRequest(url: entryURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onSessionExpired = onSessionExpired
        if context.coordinator.loadedToken != reloadToken || context.coordinator.loadedHost != baseURL.host {
            context.coordinator.loadedToken = reloadToken
            context.coordinator.loadedHost = baseURL.host
            let entryURL = URL(string: baseURL.absoluteString + "/") ?? baseURL
            webView.load(URLRequest(url: entryURL))
        }
    }

    // MARK: - Injected iPhone Adaptation & Session Expiration Bridge

    private static let mobileAdaptationScript = #"""
    (function() {
      // 1. Lock viewport to prevent iOS input-tap auto-zoom & cover safe areas
      var meta = document.querySelector('meta[name="viewport"]');
      if (!meta) {
        meta = document.createElement('meta');
        meta.name = 'viewport';
        document.head.appendChild(meta);
      }
      meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover';

      // 2. Inject mobile-optimized CSS for iPhone screens, safe areas, keyboard & touch ergonomics
      if (!document.getElementById('ccdt-ios-mobile-style')) {
        var style = document.createElement('style');
        style.id = 'ccdt-ios-mobile-style';
        style.textContent = `
          :root {
            --ios-safe-bottom: env(safe-area-inset-bottom, 0px);
          }
          html, body, #root {
            width: 100% !important;
            max-width: 100vw !important;
            overflow-x: hidden !important;
            -webkit-tap-highlight-color: transparent;
            -webkit-text-size-adjust: 100%;
          }
          /* Prevent iOS WebKit auto-zoom on focus (requires >= 16px) */
          input, textarea, select, .message-input {
            font-size: 16px !important;
          }
          /* Hide web login form flash on all screen sizes while native Keychain+2FA sheet takes over */
          .login-page {
            opacity: 0 !important;
            pointer-events: none !important;
          }
          @media (max-width: 960px) {
            .shell {
              height: 100dvh !important;
              max-width: 100vw !important;
            }
            .composer-area {
              padding: 6px 10px calc(8px + var(--ios-safe-bottom)) !important;
            }
            .composer {
              border-radius: 16px !important;
            }
            .message-input {
              min-height: 44px !important;
              max-height: 34dvh !important;
              padding: 11px 14px 4px !important;
              line-height: 1.5 !important;
            }
            .composer-toolbar {
              flex-wrap: wrap !important;
              gap: 4px !important;
              min-height: 42px !important;
              padding: 4px 8px 6px !important;
            }
            .composer-controls {
              flex-wrap: wrap !important;
              gap: 4px !important;
            }
            /* Prevent wide code blocks or tables from breaking bubble width */
            pre, .help-code pre {
              max-width: calc(100vw - 44px) !important;
              overflow-x: auto !important;
              -webkit-overflow-scrolling: touch !important;
            }
            /* Comfortable thumb tap targets on mobile */
            button, .side-action {
              touch-action: manipulation;
            }
          }
        `;
        document.head.appendChild(style);
      }

      // 3. Detect if web session expired (.login-page rendered) and hand over to Native 2FA Unlock Sheet
      var notified = false;
      function checkLoginScreen() {
        var loginEl = document.querySelector('.login-page, input[autocomplete="current-password"]');
        if (loginEl && !notified) {
          notified = true;
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ccdtBridge) {
            window.webkit.messageHandlers.ccdtBridge.postMessage({ type: 'sessionExpired' });
          }
          setTimeout(function() { notified = false; }, 3000);
        }
      }
      var obs = new MutationObserver(checkLoginScreen);
      obs.observe(document.documentElement, { childList: true, subtree: true });
      setTimeout(checkLoginScreen, 300);
    })();
    """#

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var onSessionExpired: () -> Void
        var loadedToken: UUID?
        var loadedHost: String?

        init(onSessionExpired: @escaping () -> Void) {
            self.onSessionExpired = onSessionExpired
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "ccdtBridge",
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String,
                  type == "sessionExpired" else { return }
            DispatchQueue.main.async { [weak self] in
                self?.onSessionExpired()
            }
        }

        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let configuredHost = KeychainStore.normalizedBaseURL(from: KeychainStore.serverURLString)?.host
            CertificateTrustManager.shared.evaluate(
                challenge: challenge,
                configuredHost: configuredHost,
                completionHandler: completionHandler
            )
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                UIApplication.shared.open(url)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            presentAlert(title: nil, message: message, actions: [
                UIAlertAction(title: "好", style: .default) { _ in completionHandler() }
            ], fallback: completionHandler)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            presentAlert(title: nil, message: message, actions: [
                UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) },
                UIAlertAction(title: "确认", style: .default) { _ in completionHandler(true) }
            ], fallback: { completionHandler(false) })
        }

        private func presentAlert(title: String?, message: String, actions: [UIAlertAction], fallback: @escaping () -> Void) {
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
                fallback()
                return
            }
            var top = root
            while let presented = top.presentedViewController {
                top = presented
            }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            actions.forEach { alert.addAction($0) }
            top.present(alert, animated: true)
        }
    }
}
