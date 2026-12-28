import AppKit
import Foundation

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    private let lastCheckKey = "GODAChat.LastUpdateCheckTimestamp"
    private let appBundleName = "GODA Chat.app"
    private let expectedBundleID = "com.goda.chat"
    private var periodicTimer: Timer?

    @Published var isChecking: Bool = false
    @Published var isDownloading: Bool = false
    @Published var availableVersion: String?
    @Published var availableReleaseNotes: String = ""
    @Published var availableReleaseURL: URL?
    @Published var availableZipURL: URL?
    @Published var lastCheckedAt: Date?
    @Published var statusText: String = "Sẵn sàng kiểm tra cập nhật"

    var autoCheckEnabled: (() -> Bool)?
    var autoInstallEnabled: (() -> Bool)?

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: String
        let body: String?
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var normalizedRepo: String {
        let raw = (Bundle.main.infoDictionary?["GODAGitHubRepo"] as? String ?? "phannhatgoda/GODA-Chat")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("https://github.com/") {
            return String(raw.dropFirst("https://github.com/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return raw.isEmpty ? "phannhatgoda/GODA-Chat" : raw
    }

    var hasUpdateAvailable: Bool {
        availableVersion != nil
    }

    private init() {
        let ts = UserDefaults.standard.double(forKey: lastCheckKey)
        if ts > 0 {
            lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
        startPeriodicCheck()
    }

    func startPeriodicCheck() {
        periodicTimer?.invalidate()
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 43_200, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkSilentlyIfDue()
            }
        }
    }

    func checkSilentlyIfDue() {
        guard autoCheckEnabled?() ?? true else { return }
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        let now = Date().timeIntervalSince1970
        if now - last < 43_200 { return }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isChecking && !isDownloading else { return }
        let repo = normalizedRepo
        guard repo.contains("/"),
              let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            statusText = "Không thể kiểm tra cập nhật lúc này."
            if userInitiated {
                showInfo(title: "Không thể kiểm tra cập nhật", message: statusText)
            }
            return
        }

        isChecking = true
        statusText = "Đang kiểm tra bản cập nhật..."
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        lastCheckedAt = Date()

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("GODAChat/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            Task { @MainActor in
                guard let self = self else { return }
                self.isChecking = false

                guard error == nil, let http = response as? HTTPURLResponse else {
                    self.statusText = "Không thể kết nối máy chủ cập nhật."
                    if userInitiated {
                        self.showInfo(title: "Không thể kiểm tra cập nhật", message: "Vui lòng kiểm tra kết nối mạng hoặc thử lại sau.")
                    }
                    return
                }

                if http.statusCode == 404 {
                    self.statusText = "Chưa có bản phát hành mới."
                    if userInitiated {
                        self.showInfo(title: "Chưa có bản cập nhật mới", message: "Bạn đang dùng GODA Chat v\(self.currentVersion).")
                    }
                    return
                }

                guard http.statusCode == 200,
                      let data = data,
                      let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
                    self.statusText = "Không thể đọc thông tin cập nhật."
                    if userInitiated {
                        self.showInfo(title: "Không thể kiểm tra cập nhật", message: self.statusText)
                    }
                    return
                }

                let remoteVer = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                if self.isVersion(remoteVer, newerThan: self.currentVersion) {
                    self.availableVersion = remoteVer
                    let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    self.availableReleaseNotes = notes.isEmpty ? "Bản cập nhật v\(remoteVer) đã sẵn sàng." : notes
                    self.availableReleaseURL = URL(string: release.html_url)
                    self.availableZipURL = release.assets
                        .first(where: { $0.name.lowercased().hasSuffix(".zip") })
                        .flatMap { URL(string: $0.browser_download_url) }
                    self.statusText = "Có bản mới: v\(remoteVer)"

                    if (self.autoInstallEnabled?() ?? false), let zipURL = self.availableZipURL, !userInitiated {
                        self.downloadAndInstall(zipURL: zipURL, version: remoteVer)
                    } else if userInitiated {
                        self.promptUpdateAlert()
                    }
                } else {
                    self.availableVersion = nil
                    self.availableZipURL = nil
                    self.statusText = "Bạn đang dùng phiên bản mới nhất (v\(self.currentVersion))"
                    if userInitiated {
                        self.showInfo(title: "GODA Chat đang ở bản mới nhất", message: "Phiên bản hiện tại: v\(self.currentVersion) (\(self.currentBuild)).")
                    }
                }
            }
        }.resume()
    }

    func installAvailableUpdate() {
        if let zipURL = availableZipURL, let ver = availableVersion {
            downloadAndInstall(zipURL: zipURL, version: ver)
        } else if let releaseURL = availableReleaseURL {
            NSWorkspace.shared.open(releaseURL)
        }
    }

    func promptUpdateAlert() {
        guard let remoteVersion = availableVersion else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Đã có phiên bản mới: GODA Chat v\(remoteVersion)"
        alert.informativeText = "Phiên bản hiện tại: v\(currentVersion)\n\n\(String(availableReleaseNotes.prefix(500)))"

        if availableZipURL != nil {
            alert.addButton(withTitle: "Cập nhật ngay")
            alert.addButton(withTitle: "Xem chi tiết")
            alert.addButton(withTitle: "Để sau")
        } else {
            alert.addButton(withTitle: "Mở trang tải về")
            alert.addButton(withTitle: "Để sau")
        }

        let resp = alert.runModal()
        if availableZipURL != nil {
            if resp == .alertFirstButtonReturn {
                installAvailableUpdate()
            } else if resp == .alertSecondButtonReturn, let u = availableReleaseURL {
                NSWorkspace.shared.open(u)
            }
        } else if resp == .alertFirstButtonReturn, let u = availableReleaseURL {
            NSWorkspace.shared.open(u)
        }
    }

    func openReleasesPage() {
        if let url = URL(string: "https://github.com/\(normalizedRepo)/releases") {
            NSWorkspace.shared.open(url)
        }
    }

    private func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0.prefix(while: \.isNumber)) }
        let pb = b.split(separator: ".").compactMap { Int($0.prefix(while: \.isNumber)) }
        let count = max(pa.count, pb.count)
        for i in 0..<count {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }

    private func downloadAndInstall(zipURL: URL, version: String) {
        guard !isDownloading else { return }
        isDownloading = true
        statusText = "Đang tải GODA Chat v\(version)..."

        let tempZip = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("GODA-Chat-update.zip")
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("GODA-Chat-update-extract")

        URLSession.shared.downloadTask(with: zipURL) { [weak self] localURL, _, error in
            Task { @MainActor in
                guard let self = self else { return }
                guard error == nil, let localURL = localURL else {
                    self.isDownloading = false
                    self.statusText = "Tải bản cập nhật thất bại."
                    self.showInfo(title: "Tải bản cập nhật thất bại", message: "Vui lòng kiểm tra kết nối mạng và thử lại sau.")
                    return
                }

                let fm = FileManager.default
                try? fm.removeItem(at: tempZip)
                try? fm.removeItem(at: tempDir)

                do {
                    try fm.moveItem(at: localURL, to: tempZip)
                    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

                    let unzip = Process()
                    unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    unzip.arguments = ["-xk", tempZip.path, tempDir.path]
                    try unzip.run()
                    unzip.waitUntilExit()

                    guard unzip.terminationStatus == 0 else {
                        self.isDownloading = false
                        self.statusText = "Giải nén file cập nhật thất bại."
                        self.showInfo(title: "Giải nén thất bại", message: self.statusText)
                        return
                    }

                    guard let extractedApp = self.findAppBundle(in: tempDir) else {
                        self.isDownloading = false
                        self.statusText = "Không tìm thấy \(self.appBundleName) trong gói tải về."
                        self.showInfo(title: "File cập nhật không hợp lệ", message: self.statusText)
                        return
                    }

                    if let bundle = Bundle(url: extractedApp),
                       let bid = bundle.bundleIdentifier,
                       bid != self.expectedBundleID {
                        self.isDownloading = false
                        self.statusText = "Bundle ID không khớp (\(bid))."
                        self.showInfo(title: "Gói cập nhật không hợp lệ", message: self.statusText)
                        return
                    }

                    let targetApp = Bundle.main.bundleURL.path.hasSuffix(".app")
                        ? Bundle.main.bundleURL.path
                        : "/Applications/\(self.appBundleName)"

                    self.statusText = "Đang cài đặt v\(version) và khởi động lại..."
                    let pid = ProcessInfo.processInfo.processIdentifier
                    let script = """
                    while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
                    rm -rf "\(targetApp)"
                    cp -R "\(extractedApp.path)" "\(targetApp)"
                    xattr -dr com.apple.quarantine "\(targetApp)" 2>/dev/null || true
                    rm -rf "\(tempZip.path)" "\(tempDir.path)"
                    open "\(targetApp)"
                    """

                    let updater = Process()
                    updater.executableURL = URL(fileURLWithPath: "/bin/sh")
                    updater.arguments = ["-c", script]
                    try updater.run()

                    NSApplication.shared.terminate(nil)
                } catch {
                    self.isDownloading = false
                    self.statusText = "Lỗi cập nhật: \(error.localizedDescription)"
                    self.showInfo(title: "Lỗi cập nhật", message: error.localizedDescription)
                }
            }
        }.resume()
    }

    private func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        let direct = directory.appendingPathComponent(appBundleName)
        if fm.fileExists(atPath: direct.path) { return direct }
        if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            return items.first(where: { $0.pathExtension == "app" })
        }
        return nil
    }

    private func showInfo(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Đóng")
        alert.runModal()
    }
}
