import AppKit
import CryptoKit
import Foundation
import WebKit

struct ExtractedBatch: Decodable {
    let threadId: String
    let threadTitle: String
    let url: String
    let messages: [ExtractedMsg]
}

struct ExtractedMsg: Decodable {
    let externalId: String
    let sender: String
    let isMe: Bool
    let content: String
    let links: [String]
}

struct ScannedThread: Decodable, Identifiable, Hashable {
    var id: String { threadId }
    let threadId: String
    let threadTitle: String
    let unread: Int
}

@MainActor
final class AccountWebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate {
    let accountID: UUID
    var account: ChatAccount
    let webView: WKWebView

    @Published var isSleeping: Bool = false
    @Published var isLoading: Bool = false
    @Published var unreadCount: Int = 0
    @Published var pageTitle: String = ""
    @Published var favicon: NSImage?
    @Published var lastActiveAt: Date = Date()
    @Published var lastExtractedThreadTitle: String = ""
    var lastWokeAt: Date = Date()

    var onNotification: ((ChatAccount, String, String) -> Void)?
    var onBadgeChanged: ((UUID, Int) -> Void)?
    var onFaviconChanged: ((UUID) -> Void)?
    var onDownloadStarted: ((DownloadRecord) -> Void)?
    var onDownloadFinished: ((UUID, URL, Bool) -> Void)?
    var openFilesAfterDownload: Bool = false

    private var popupWindow: NSWindow?
    private weak var activePopupWebView: WKWebView?
    private var activePopupShown: Bool = false
    private var activeDownloads: [ObjectIdentifier: (UUID, URL)] = [:]
    private var lastFaviconURL: String = ""

    init(account: ChatAccount) {
        self.accountID = account.id
        self.account = account

        let config = WKWebViewConfiguration()
        // Dedicated persistent data store per account -> complete cookie/session isolation!
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: account.storeUUID)
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let ucc = WKUserContentController()
        let bridgeJS = BridgeScripts.coreBridgeScript(adapter: account.adapter, isMuted: account.isMuted, reduceMotion: account.reduceMotion)
        ucc.addUserScript(WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if !account.customCSS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let escaped = account.customCSS
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
            let cssScript = """
            document.addEventListener('DOMContentLoaded', () => {
              const s = document.createElement('style');
              s.textContent = `\(escaped)`;
              document.head.appendChild(s);
            });
            """
            ucc.addUserScript(WKUserScript(source: cssScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        config.userContentController = ucc

        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: config)
        super.init()

        ucc.add(self, name: "godaNotify")
        ucc.add(self, name: "godaBadge")
        ucc.add(self, name: "godaFavicon")

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.pageZoom = account.zoomLevel
        if !account.customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            webView.customUserAgent = account.customUserAgent
        } else {
            // Friendly modern Safari UA helps Outlook / FPT Chat / Zalo Web compatibility
            webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"
        }

        loadHome()
    }

    func updateAccount(_ updated: ChatAccount) {
        let muteChanged = updated.isMuted != account.isMuted
        let zoomChanged = updated.zoomLevel != account.zoomLevel
        let motionChanged = updated.reduceMotion != account.reduceMotion
        account = updated
        if zoomChanged {
            webView.pageZoom = updated.zoomLevel
        }
        if muteChanged {
            webView.evaluateJavaScript("window.__GODA_SET_MUTED__?.(\(updated.isMuted ? "true" : "false"));")
        }
        if motionChanged {
            webView.evaluateJavaScript("window.__GODA_SET_REDUCE_MOTION__?.(\(updated.reduceMotion ? "true" : "false"));")
        }
    }

    func loadHome() {
        isSleeping = false
        lastActiveAt = Date()
        lastWokeAt = Date()
        guard let url = URL(string: account.urlString) else { return }
        webView.load(URLRequest(url: url))
    }

    func reload() {
        isSleeping = false
        lastActiveAt = Date()
        if webView.url == nil {
            loadHome()
        } else {
            webView.reload()
        }
    }

    func sleep() {
        guard !isSleeping else { return }
        isSleeping = true
        // Preserve URL before clearing heavy JS/DOM; navigate to tiny empty page & clear WebContent caches
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        URLCache.shared.removeAllCachedResponses()
    }

    func wakeIfNeeded() {
        lastActiveAt = Date()
        if isSleeping || webView.url == nil || webView.url?.absoluteString == "about:blank" {
            loadHome()
        } else if account.adapter == .zalo {
            // Immediately clear Zalo's inactivity overlay if present
            webView.evaluateJavaScript("window.__GODA_ZALO_REACTIVATE__?.();")
        }
    }

    func insertQuickReply(_ text: String) {
        wakeIfNeeded()
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        webView.evaluateJavaScript("window.__GODA_INSERT_TEXT__?.(\"\(escaped)\");")
    }

    func extractCurrentMessages() async -> [CapturedMessage] {
        guard !isSleeping else { return [] }
        let script = BridgeScripts.extractMessagesScript(adapter: account.adapter)
        guard let raw = try? await webView.evaluateJavaScript(script) as? String,
              let data = raw.data(using: .utf8),
              let batch = try? JSONDecoder().decode(ExtractedBatch.self, from: data) else {
            return []
        }
        lastExtractedThreadTitle = batch.threadTitle
        let now = Date()
        return batch.messages.map { m in
            let hashInput = "\(account.id.uuidString)|\(batch.threadId)|\(m.externalId)|\(m.content.prefix(120))"
            let digest = SHA256.hash(data: Data(hashInput.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            return CapturedMessage(
                id: "dom_\(digest)",
                accountID: account.id,
                accountName: account.name,
                adapter: account.adapter.rawValue,
                threadID: batch.threadId,
                threadTitle: batch.threadTitle,
                sender: m.sender,
                isMe: m.isMe,
                content: m.content,
                links: m.links,
                capturedAt: now,
                source: "dom"
            )
        }
    }

    func scanThreads() async -> [ScannedThread] {
        guard !isSleeping else { return [] }
        let script = BridgeScripts.scanThreadListScript(adapter: account.adapter)
        guard let raw = try? await webView.evaluateJavaScript(script) as? String,
              let data = raw.data(using: .utf8),
              let threads = try? JSONDecoder().decode([ScannedThread].self, from: data) else {
            return []
        }
        return threads
    }

    func openThreadByTitle(_ title: String) async -> Bool {
        guard !isSleeping else { return false }
        let script = BridgeScripts.clickThreadByTitleScript(title: title, adapter: account.adapter)
        let res = (try? await webView.evaluateJavaScript(script) as? Bool) ?? false
        return res
    }

    /// Reads calendar events directly from this logged-in Outlook Web (`outlook.office.com` / `outlook.live.com`) session!
    /// If currently on Mail, briefly opens `/calendar/view/month` to load the month grid.
    func extractOutlookCalendarEvents() async -> (monthHeader: String, events: [MeetingScheduleEngine.OutlookWebRawEvent], navigatedToCalendar: Bool) {
        wakeIfNeeded()
        struct CalResp: Decodable {
            let isCalendarView: Bool
            let monthHeader: String
            let events: [MeetingScheduleEngine.OutlookWebRawEvent]
        }

        func evalOnce() async -> CalResp? {
            guard let raw = try? await webView.evaluateJavaScript(BridgeScripts.extractOutlookCalendarScript()) as? String,
                  let data = raw.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(CalResp.self, from: data)
        }

        var navigated = false
        var current = await evalOnce()
        if current?.isCalendarView != true {
            if let curURL = webView.url, let host = curURL.host, host.lowercased().contains("outlook") {
                if let calURL = URL(string: "https://\(host)/calendar/view/month") {
                    navigated = true
                    webView.load(URLRequest(url: calURL))
                    for _ in 0..<14 {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if let probe = await evalOnce(), probe.isCalendarView, (!probe.events.isEmpty || !probe.monthHeader.isEmpty) {
                            current = probe
                            if !probe.events.isEmpty { break }
                        }
                    }
                }
            }
        }
        return (current?.monthHeader ?? "", current?.events ?? [], navigated)
    }

    func markAllReadInWeb(maxChannels: Int = 45, onProgress: @escaping (Int) -> Void) async -> Int {
        guard !isSleeping else { return 0 }

        let prep = (try? await webView.evaluateJavaScript(BridgeScripts.markReadPrepareScript(adapter: account.adapter)) as? String) ?? "READY"
        if prep == "MARK_ALL_CLICKED" {
            unreadCount = 0
            onBadgeChanged?(accountID, 0)
            return 1
        }
        if prep == "UNREAD_FILTER_CLICKED" {
            try? await Task.sleep(nanoseconds: 700_000_000)
        }

        struct StepResp: Decodable {
            let clicked: Bool?
            let key: String?
            let scrolled: Bool?
            let remaining: Int?
        }

        var visited: [String] = []
        var openedCount = 0
        var emptyScrolls = 0

        for _ in 0..<(maxChannels + 12) {
            if openedCount >= maxChannels { break }
            let script = BridgeScripts.markReadClickNextScript(adapter: account.adapter, visitedKeys: visited)
            guard let raw = try? await webView.evaluateJavaScript(script) as? String,
                  let data = raw.data(using: .utf8),
                  let step = try? JSONDecoder().decode(StepResp.self, from: data) else {
                break
            }

            if step.clicked == true {
                if let k = step.key, !k.isEmpty { visited.append(k) }
                openedCount += 1
                emptyScrolls = 0
                onProgress(openedCount)
                try? await Task.sleep(nanoseconds: 340_000_000)
            } else if step.scrolled == true && emptyScrolls < 6 {
                emptyScrolls += 1
                try? await Task.sleep(nanoseconds: 450_000_000)
            } else {
                break
            }
        }

        _ = try? await webView.evaluateJavaScript(BridgeScripts.markReadFinishScript(adapter: account.adapter))
        if openedCount > 0 {
            unreadCount = 0
            onBadgeChanged?(accountID, 0)
        }
        return openedCount
    }

    /// Rejects dynamic canvas `data:` / `blob:` favicons and badged favicon URLs
    /// (e.g. Zalo's giant red numbers or Messenger's red-dot unread icon!).
    static func isCleanStaticFaviconURL(_ urlString: String, adapter: AdapterKind) -> Bool {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return false }
        if lower.contains("unread") || lower.contains("badge") { return false }
        if adapter == .zalo {
            // Allow standard static Zalo favicon paths (favicon-96x96.v1.png, favicon.ico), reject badged variants like favicon_1.ico / noti_2.png
            if let regex = try? NSRegularExpression(pattern: #"(favicon|noti|icon)[_-]\d{1,2}\.(png|ico|svg)"#, options: .caseInsensitive) {
                let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
                if regex.firstMatch(in: lower, range: range) != nil {
                    return false
                }
            }
        }
        if adapter == .messenger {
            // Messenger dynamically swaps `<link rel="icon">` to a hashed fbcdn `.ico` with a red dot baked onto the logo!
            // Keep ONLY the verified clean dot-free static Messenger icon (`qa11ER6rke_.ico`).
            return lower.contains("qa11er6rke_.ico")
        }
        return true
    }

    /// Detects chat-app outbound link redirectors (e.g. Zalo `l.zalo.me`, Facebook `l.facebook.com`, Outlook SafeLinks)
    /// that MUST always open in the user's default macOS browser rather than inside an unauthenticated in-app popup!
    static func isExternalLinkRedirector(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let redirectorHosts: Set<String> = [
            "l.zalo.me", "l.facebook.com", "lm.facebook.com", "l.messenger.com",
            "t.co", "bit.ly", "tinyurl.com"
        ]
        if redirectorHosts.contains(host) { return true }
        if host.hasSuffix(".safelinks.protection.outlook.com") || host == "safelinks.protection.outlook.com" { return true }
        return false
    }

    /// Pure unit-testable routing check: returns true if a clicked link / popup destination should open in the user's
    /// default browser (Chrome/Safari) instead of inside GODA Chat's isolated WebView / SSO popup!
    static func shouldOpenExternally(_ url: URL, for account: ChatAccount) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return false }
        if isExternalLinkRedirector(url) { return true }
        guard let host = url.host?.lowercased() else { return false }
        let allowed = ServiceCatalog.allowedHosts(for: account)
        return !allowed.contains { h in host == h || host.hasSuffix(".\(h)") }
    }

    // MARK: - WKScriptMessageHandler
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "godaNotify":
            guard let dict = message.body as? [String: Any] else { return }
            let title = (dict["title"] as? String) ?? ""
            let body = (dict["body"] as? String) ?? ""
            onNotification?(account, title, body)
            // Immediately refresh badge count when a web notification arrives (never dispatch synthetic 'load'!)
            webView.evaluateJavaScript("setTimeout(() => { window.__GODA_CHECK_BADGE__?.(); }, 350); setTimeout(() => { window.__GODA_CHECK_BADGE__?.(); }, 1800);")

        case "godaBadge":
            // CRITICAL: ignore hidden/third-party iframes so they NEVER overwrite main-frame unread count back to 0!
            guard message.frameInfo.isMainFrame else { return }
            guard let dict = message.body as? [String: Any] else { return }
            let count = (dict["count"] as? Int) ?? 0
            let title = (dict["title"] as? String) ?? ""
            if !title.isEmpty { pageTitle = title }
            if unreadCount != count {
                unreadCount = count
                onBadgeChanged?(accountID, count)
            }

        case "godaFavicon":
            guard message.frameInfo.isMainFrame else { return }
            guard let dict = message.body as? [String: Any],
                  let urlStr = dict["url"] as? String,
                  Self.isCleanStaticFaviconURL(urlStr, adapter: account.adapter),
                  urlStr != lastFaviconURL,
                  let url = URL(string: urlStr) else { return }
            lastFaviconURL = urlStr
            Task {
                if let (data, _) = try? await URLSession.shared.data(from: url),
                   let img = NSImage(data: data) {
                    self.favicon = img
                    self.onFaviconChanged?(self.accountID)
                }
            }

        default:
            break
        }
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if !isSleeping { isLoading = true }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        if !isSleeping, let t = webView.title, !t.isEmpty {
            pageTitle = t
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    private func closePopupWindow() {
        popupWindow?.close()
        popupWindow = nil
        activePopupWebView = nil
        activePopupShown = false
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "data" || scheme == "blob" {
            decisionHandler(.allow)
            return
        }
        if scheme == "mailto" || scheme == "tel" {
            NSWorkspace.shared.open(url)
            if webView === activePopupWebView { closePopupWindow() }
            decisionHandler(.cancel)
            return
        }

        // Intercept popups created via `window.open('about:blank')` -> `popup.location = externalURL` (Zalo Web / Messenger!)
        if webView === activePopupWebView {
            if Self.shouldOpenExternally(url, for: account) {
                NSWorkspace.shared.open(url)
                closePopupWindow()
                decisionHandler(.cancel)
                return
            }
            // Genuine in-app SSO/auth popup (e.g., login.microsoftonline.com, accounts.google.com, id.zalo.me) -> show window!
            if !activePopupShown {
                activePopupShown = true
                popupWindow?.center()
                popupWindow?.makeKeyAndOrderFront(nil)
            }
            decisionHandler(.allow)
            return
        }

        // Keep SSO / auth domains & same-service navigation inside the isolated WebView; open external links in default browser!
        if navigationAction.targetFrame == nil {
            if Self.shouldOpenExternally(url, for: account) {
                NSWorkspace.shared.open(url)
            } else {
                webView.load(URLRequest(url: url))
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    // MARK: - WKUIDelegate (SSO Popups + Camera/Mic + Alerts)
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let reqURL = navigationAction.request.url
        let scheme = reqURL?.scheme?.lowercased() ?? ""
        if let url = reqURL, (scheme == "http" || scheme == "https"), Self.shouldOpenExternally(url, for: account) {
            NSWorkspace.shared.open(url)
            return nil
        }

        // For `about:blank` or empty `window.open()` (Zalo Web opens clicked Google Sheets/Docs/external links via
        // `const w = window.open('about:blank'); w.location = url;`), create the popup HIDDEN first!
        // `decidePolicyFor` will either bounce external URLs straight to the default browser with zero popup flash,
        // or show `popupWindow` cleanly if it navigates to a genuine in-app SSO/auth domain.
        closePopupWindow()
        let popupWV = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
        popupWV.uiDelegate = self
        popupWV.navigationDelegate = self
        popupWV.customUserAgent = webView.customUserAgent
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Đăng nhập — \(account.name)"
        win.contentView = popupWV
        win.isReleasedWhenClosed = false
        popupWindow = win
        activePopupWebView = popupWV

        let isImmediateAllowedHTTP = (scheme == "http" || scheme == "https") && reqURL != nil
        if isImmediateAllowedHTTP {
            activePopupShown = true
            win.center()
            win.makeKeyAndOrderFront(nil)
        } else {
            activePopupShown = false
        }
        return popupWV
    }

    func webViewDidClose(_ webView: WKWebView) {
        if popupWindow?.contentView === webView {
            closePopupWindow()
        }
    }

    @available(macOS 12.0, *)
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.grant)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.begin { resp in
            completionHandler(resp == .OK ? panel.urls : nil)
        }
    }

    // MARK: - WKDownloadDelegate
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        var dest = downloadsDir.appendingPathComponent(suggestedFilename)
        var counter = 1
        let stem = dest.deletingPathExtension().lastPathComponent
        let ext = dest.pathExtension
        while FileManager.default.fileExists(atPath: dest.path) {
            let name = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            dest = downloadsDir.appendingPathComponent(name)
            counter += 1
        }
        let recID = UUID()
        activeDownloads[ObjectIdentifier(download)] = (recID, dest)
        onDownloadStarted?(DownloadRecord(id: recID, fileName: dest.lastPathComponent, destinationURL: dest, accountName: account.name, startedAt: Date()))
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        if let (recID, url) = activeDownloads.removeValue(forKey: key) {
            onDownloadFinished?(recID, url, false)
            if openFilesAfterDownload && Self.isSafeToAutoOpen(url) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        if let (recID, url) = activeDownloads.removeValue(forKey: key) {
            onDownloadFinished?(recID, url, true)
        }
    }

    private func isAllowedInApp(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return true }
        let allowed = ServiceCatalog.allowedHosts(for: account)
        return allowed.contains { h in host == h || host.hasSuffix(".\(h)") }
    }

    private static func isSafeToAutoOpen(_ url: URL) -> Bool {
        let safeExts: Set<String> = ["pdf", "png", "jpg", "jpeg", "webp", "gif", "txt", "csv", "xlsx", "docx", "pptx", "mp3", "m4a", "mp4"]
        return safeExts.contains(url.pathExtension.lowercased())
    }
}

@MainActor
final class WebViewPool: ObservableObject {
    @Published private(set) var sessions: [UUID: AccountWebSession] = [:]
    @Published var lastBadges: [UUID: Int] = [:] // Preserves badges even when tab is sleeping!

    var onNotification: ((ChatAccount, String, String) -> Void)?
    var onBadgeChanged: ((UUID, Int) -> Void)?
    var onFaviconChanged: ((UUID) -> Void)?
    var onDownloadStarted: ((DownloadRecord) -> Void)?
    var onDownloadFinished: ((UUID, URL, Bool) -> Void)?
    var openFilesAfterDownload: Bool = false {
        didSet {
            sessions.values.forEach { $0.openFilesAfterDownload = openFilesAfterDownload }
        }
    }

    /// Returns existing session WITHOUT spawning a heavy WKWebView (used by sidebar!).
    func existingSession(for accountID: UUID) -> AccountWebSession? {
        sessions[accountID]
    }

    func sleepAllExcept(_ activeAccountID: UUID?) {
        for (id, session) in sessions where id != activeAccountID && !session.account.alwaysAwake {
            session.sleep()
        }
        // Truly destroy sleeping WebViews so macOS reclaims the entire 400-700MB WebContent process!
        let toDrop = sessions.filter { $0.key != activeAccountID && $0.value.isSleeping }.map(\.key)
        for id in toDrop {
            sessions.removeValue(forKey: id)
        }
        objectWillChange.send()
    }

    func session(for account: ChatAccount) -> AccountWebSession {
        if let existing = sessions[account.id] {
            existing.updateAccount(account)
            return existing
        }
        let s = AccountWebSession(account: account)
        s.openFilesAfterDownload = openFilesAfterDownload
        s.onNotification = onNotification
        s.onBadgeChanged = onBadgeChanged
        s.onFaviconChanged = onFaviconChanged
        s.onDownloadStarted = onDownloadStarted
        s.onDownloadFinished = onDownloadFinished
        sessions[account.id] = s
        objectWillChange.send()
        return s
    }

    func syncAccounts(_ accounts: [ChatAccount]) {
        let validIDs = Set(accounts.map(\.id))
        for id in Array(sessions.keys) where !validIDs.contains(id) {
            sessions[id]?.sleep()
            sessions.removeValue(forKey: id)
        }
        for acc in accounts {
            if let existing = sessions[acc.id] {
                existing.updateAccount(acc)
            }
        }
    }

    func removeSession(for accountID: UUID) {
        sessions[accountID]?.sleep()
        sessions.removeValue(forKey: accountID)
        objectWillChange.send()
    }

    func checkAutoSleep(activeAccountID: UUID?, defaultMinutes: Int, maxAwake: Int = 0) {
        let now = Date()
        for (id, session) in sessions {
            if id == activeAccountID {
                session.lastActiveAt = now
                continue
            }
            if session.account.alwaysAwake || session.isSleeping { continue }
            let mins = session.account.autoSleepMinutes > 0 ? session.account.autoSleepMinutes : defaultMinutes
            if now.timeIntervalSince(session.lastActiveAt) > Double(mins * 60) {
                session.sleep()
            }
        }
        // Enforce optional max concurrent awake accounts (excluding active & Always Awake)
        // Truly remove sleeping WKWebView references so macOS terminates the WebContent process (reclaims 400-700MB each!)
        if maxAwake > 0 {
            let awakeOthers = sessions.values
                .filter { !$0.isSleeping && $0.accountID != activeAccountID && !$0.account.alwaysAwake }
                .sorted { $0.lastActiveAt > $1.lastActiveAt }
            let allowedOthers = max(0, maxAwake - 1)
            if awakeOthers.count > allowedOthers {
                for s in awakeOthers.dropFirst(allowedOthers) {
                    s.sleep()
                    sessions.removeValue(forKey: s.accountID)
                }
                objectWillChange.send()
            }
        }
        // Release any already-sleeping non-active sessions to keep RAM minimal
        let sleepingIDs = sessions.filter { $0.key != activeAccountID && $0.value.isSleeping }.map(\.key)
        if !sleepingIDs.isEmpty {
            for id in sleepingIDs { sessions.removeValue(forKey: id) }
            objectWillChange.send()
        }
    }

    func awakeCount() -> Int {
        sessions.values.filter { !$0.isSleeping }.count
    }

    /// Actively nudges awake (including background/detached) WebViews to refresh their unread badge count
    /// so macOS WebKit timer throttling on offscreen tabs never delays Zalo/Outlook/Messenger badges!
    func pollAwakeBadges() {
        for session in sessions.values where !session.isSleeping {
            session.webView.evaluateJavaScript("window.__GODA_CHECK_BADGE__?.();")
        }
    }

    func totalUnread() -> Int {
        var merged = lastBadges
        for (id, s) in sessions { merged[id] = s.unreadCount }
        return merged.values.reduce(0, +)
    }
}
