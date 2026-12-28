import AppKit
import AuthenticationServices
import CryptoKit
import Foundation

extension KeychainKey {
    // Kept separate via raw values inside GoogleSyncManager Keychain helpers
}

/// Manages Google account login (OAuth 2.0 + PKCE -> Google Drive REST API)
/// AND instant 1-click sync with Google Drive for Desktop / iCloud Drive folder on macOS.
/// NEVER stores API keys or chat passwords in synced backup files!
@MainActor
final class GoogleSyncManager: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleSyncManager()

    @Published var isBusy: Bool = false
    @Published var statusText: String = "Chưa đồng bộ"
    @Published var connectedEmail: String = ""
    @Published var connectedName: String = ""
    @Published var detectedDriveFolders: [URL] = []

    private let emailKey = "goda_google_email"
    private let nameKey = "goda_google_name"
    private let tokenKey = "goda_google_access_token"
    private let refreshKey = "goda_google_refresh_token"
    private let clientIDKey = "goda_google_oauth_client_id"
    private var authSession: ASWebAuthenticationSession?

    private override init() {
        super.init()
        connectedEmail = readSecret(emailKey)
        connectedName = readSecret(nameKey)
        scanLocalDriveFolders()
    }

    var isSignedInWithOAuth: Bool {
        !readSecret(tokenKey).isEmpty && !connectedEmail.isEmpty
    }

    func savedClientID() -> String {
        readSecret(clientIDKey)
    }

    func saveClientID(_ value: String) {
        writeSecret(value.trimmingCharacters(in: .whitespacesAndNewlines), key: clientIDKey)
    }

    func scanLocalDriveFolders() {
        var found: [URL] = []
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage")
        if let items = try? FileManager.default.contentsOfDirectory(at: cloudStorage, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.lowercased().hasPrefix("googledrive-") {
                let myDrive = item.appendingPathComponent("My Drive")
                if FileManager.default.fileExists(atPath: myDrive.path) {
                    found.append(myDrive)
                } else {
                    found.append(item)
                }
            }
        }
        let iCloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: iCloud.path) {
            found.append(iCloud)
        }
        detectedDriveFolders = found
    }

    // MARK: - 1-Click Folder Sync (Google Drive Desktop / iCloud Drive)
    func syncToFolder(baseFolder: URL, config: AppConfig) -> (ok: Bool, message: String) {
        let fm = FileManager.default
        let syncDir = baseFolder.appendingPathComponent("GODA Chat Sync", isDirectory: true)
        let meetingsDir = syncDir.appendingPathComponent("GODA MiT Meetings", isDirectory: true)
        do {
            try fm.createDirectory(at: meetingsDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // config.json NEVER contains API keys or login cookies (strictly Keychain + WKWebsiteDataStore)
            let cfgData = try encoder.encode(config)
            try cfgData.write(to: syncDir.appendingPathComponent("config.json"), options: .atomic)

            let meetings = DatabaseStore.shared.fetchMeetings(limit: 200)
            let mtData = try encoder.encode(meetings)
            try mtData.write(to: syncDir.appendingPathComponent("meetings.json"), options: .atomic)

            // Also export formatted .docx for every meeting so user can open directly in Google Docs / Word!
            var docxCount = 0
            for m in meetings {
                let safeName = m.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                let dest = meetingsDir.appendingPathComponent("\(safeName).docx")
                if (try? DocxExporter.exportDOCX(meeting: m, bodyMarkdown: m.minutesMarkdown, to: dest)) != nil {
                    docxCount += 1
                }
            }

            let reports = DatabaseStore.shared.fetchDigestReports(limit: 100)
            let repData = try encoder.encode(reports)
            try repData.write(to: syncDir.appendingPathComponent("goda_ai_reports.json"), options: .atomic)

            let msg = "Đã đồng bộ cài đặt, \(meetings.count) cuộc họp (\(docxCount) file .docx) & \(reports.count) bản tin vào Google Drive."
            statusText = msg
            return (true, msg)
        } catch {
            let msg = "Lỗi đồng bộ thư mục Drive: \(error.localizedDescription)"
            statusText = msg
            return (false, msg)
        }
    }

    func restoreFromFolder(baseFolder: URL) -> (config: AppConfig?, meetingsRestored: Int, reportsRestored: Int, message: String) {
        let syncDir = baseFolder.appendingPathComponent("GODA Chat Sync", isDirectory: true)
        guard FileManager.default.fileExists(atPath: syncDir.path) else {
            return (nil, 0, 0, "Không tìm thấy thư mục 'GODA Chat Sync' trong Google Drive.")
        }
        let decoder = JSONDecoder()
        var loadedConfig: AppConfig?
        if let d = try? Data(contentsOf: syncDir.appendingPathComponent("config.json")) {
            loadedConfig = try? decoder.decode(AppConfig.self, from: d)
        }
        var mCount = 0
        if let d = try? Data(contentsOf: syncDir.appendingPathComponent("meetings.json")),
           let list = try? decoder.decode([MeetingRecord].self, from: d) {
            for m in list { DatabaseStore.shared.saveMeeting(m); mCount += 1 }
        }
        var rCount = 0
        if let d = try? Data(contentsOf: syncDir.appendingPathComponent("goda_ai_reports.json")),
           let list = try? decoder.decode([DigestReport].self, from: d) {
            for r in list { DatabaseStore.shared.saveDigestReport(r); rCount += 1 }
        }
        let msg = "Đã khôi phục cấu hình, \(mCount) cuộc họp và \(rCount) bản tin từ Google Drive."
        statusText = msg
        return (loadedConfig, mCount, rCount, msg)
    }

    // MARK: - Native Google OAuth 2.0 + PKCE (requires user's own Desktop OAuth Client ID)
    func signInWithGoogle(clientID: String) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains(".apps.googleusercontent.com") else {
            statusText = "Vui lòng nhập Google OAuth Client ID hợp lệ (Desktop app, dạng ...apps.googleusercontent.com)."
            return
        }
        saveClientID(trimmed)
        let prefix = trimmed.components(separatedBy: ".apps.googleusercontent.com").first ?? ""
        let callbackScheme = "com.googleusercontent.apps.\(prefix)"
        let redirectURI = "\(callbackScheme):/oauth2redirect"

        let verifier = generateCodeVerifier()
        let challenge = codeChallenge(from: verifier)
        let state = UUID().uuidString

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmed),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile https://www.googleapis.com/auth/drive.file"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        guard let authURL = comps.url else { return }

        isBusy = true
        statusText = "Đang mở trình duyệt đăng nhập Google…"

        let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
            Task { @MainActor in
                guard let self else { return }
                guard error == nil, let callbackURL,
                      let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
                      let code = items.first(where: { $0.name == "code" })?.value else {
                    self.isBusy = false
                    self.statusText = "Đã hủy hoặc đăng nhập Google không thành công."
                    return
                }
                await self.exchangeCode(code: code, clientID: trimmed, redirectURI: redirectURI, verifier: verifier)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        session.start()
    }

    private func exchangeCode(code: String, clientID: String, redirectURI: String, verifier: String) async {
        defer { isBusy = false }
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "client_id=\(clientID)",
            "code=\(code)",
            "code_verifier=\(verifier)",
            "grant_type=authorization_code",
            "redirect_uri=\(redirectURI)",
        ].joined(separator: "&")
        req.httpBody = body.data(using: .utf8)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            statusText = "Không lấy được token từ Google."
            return
        }
        writeSecret(accessToken, key: tokenKey)
        if let refresh = json["refresh_token"] as? String {
            writeSecret(refresh, key: refreshKey)
        }
        await fetchGoogleUserInfo(accessToken: accessToken)
    }

    private func fetchGoogleUserInfo(accessToken: String) async {
        guard let url = URL(string: "https://www.googleapis.com/oauth2/v3/userinfo") else { return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let email = (json["email"] as? String) ?? ""
        let name = (json["name"] as? String) ?? email
        writeSecret(email, key: emailKey)
        writeSecret(name, key: nameKey)
        connectedEmail = email
        connectedName = name
        statusText = "Đã đăng nhập Google: \(email)"
    }

    func uploadBackupToGoogleDriveAPI(config: AppConfig) async -> (ok: Bool, message: String) {
        let token = readSecret(tokenKey)
        guard !token.isEmpty else { return (false, "Chưa đăng nhập Google OAuth.") }
        isBusy = true
        defer { isBusy = false }

        let payload: [String: Any] = [
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "app": "GODA Chat",
            "configBase64": ((try? JSONEncoder().encode(config))?.base64EncodedString() ?? ""),
            "meetingsBase64": ((try? JSONEncoder().encode(DatabaseStore.shared.fetchMeetings(limit: 200)))?.base64EncodedString() ?? ""),
            "reportsBase64": ((try? JSONEncoder().encode(DatabaseStore.shared.fetchDigestReports(limit: 100)))?.base64EncodedString() ?? ""),
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload) else {
            return (false, "Không đóng gói được dữ liệu sao lưu.")
        }

        let boundary = "GODA-\(UUID().uuidString)"
        let metadata = #"{"name":"goda-chat-cloud-backup.json","mimeType":"application/json"}"#
        var body = Data()
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n\(metadata)\r\n".data(using: .utf8)!)
        body.append("--\(boundary)\r\nContent-Type: application/json\r\n\r\n".data(using: .utf8)!)
        body.append(jsonData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        guard let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart") else {
            return (false, "URL Drive lỗi")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return (false, "Upload Google Drive thất bại (token có thể đã hết hạn — hãy đăng nhập lại).")
        }
        let msg = "Đã tải bản sao lưu lên Google Drive (\(connectedEmail))!"
        statusText = msg
        return (true, msg)
    }

    func signOutGoogle() {
        deleteSecret(tokenKey)
        deleteSecret(refreshKey)
        deleteSecret(emailKey)
        deleteSecret(nameKey)
        connectedEmail = ""
        connectedName = ""
        statusText = "Đã đăng xuất tài khoản Google."
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }

    // MARK: - PKCE & Keychain Helpers
    private func generateCodeVerifier() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return String((0..<64).map { _ in chars.randomElement()! })
    }

    private func codeChallenge(from verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private let kcService = "com.goda.chat.google"
    private func writeSecret(_ val: String, key: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kcService,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(q as CFDictionary)
        guard !val.isEmpty, let data = val.data(using: .utf8) else { return }
        var attrs = q
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    private func readSecret(_ key: String) -> String {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kcService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var res: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &res) == errSecSuccess,
              let data = res as? Data,
              let str = String(data: data, encoding: .utf8) else { return "" }
        return str
    }

    private func deleteSecret(_ key: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kcService,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
