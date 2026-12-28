import AppKit
import CryptoKit
import Foundation

struct LicensePayload: Codable {
    var name: String
    var email: String?
    var plan: String // "pro" | "team" | "lifetime"
    var exp: String? // "YYYY-MM-DD" or nil for lifetime
    var issuedAt: String?
}

enum LicenseStatus: Equatable {
    case ownerLifetime
    case proActive(name: String, plan: String, expiryText: String)
    case trialActive(daysLeft: Int, totalDays: Int)
    case trialExpired(totalDays: Int)
    case invalidKey(String)

    var badgeText: String {
        switch self {
        case .ownerLifetime: return "Owner Pro (Vĩnh viễn)"
        case .proActive(_, let plan, _): return "PRO (\(plan.uppercased()))"
        case .trialActive(let left, _): return "Dùng thử: còn \(left) ngày"
        case .trialExpired: return "Hết hạn dùng thử"
        case .invalidKey: return "Key không hợp lệ"
        }
    }

    var isProUnlocked: Bool {
        switch self {
        case .ownerLifetime, .proActive, .trialActive:
            return true
        case .trialExpired, .invalidKey:
            return !LicenseManager.enforcePaywall
        }
    }
}

/// Clean offline-first Ed25519 asymmetric Trial & Pro License Manager.
/// - Public key is embedded here (safe for public distribution).
/// - Private key stays strictly on the owner's Mac at `~/.config/goda-chat/license_ed25519.priv` (never committed!).
/// - Trial start timestamp & license key live in macOS Keychain (cannot be reset by deleting config.json).
@MainActor
final class LicenseManager: ObservableObject {
    static let shared = LicenseManager()

    /// Số ngày dùng thử mặc định cho người dùng mới (bạn có thể đổi thành 7 / 14 / 30 tùy ý trước khi phát hành).
    static let defaultTrialDays: Int = 14

    /// Bật `true` khi bạn muốn khóa cứng tính năng Pro sau khi hết hạn dùng thử.
    /// Hiện để `false` (chế độ Preview mềm) để người dùng hiện tại xem đếm ngược & test nhập key mà chưa bị khóa.
    nonisolated static let enforcePaywall: Bool = false

    /// Link trang nâng cấp Pro (thay bằng URL thanh toán / landing page của GODA ONE khi mở bán).
    static let upgradeURLString: String = "https://www.goda.media"

    /// Khóa công khai Ed25519 (chỉ dùng để XÁC MINH key, không thể tạo key giả).
    private static let publicKeyBase64 = "2Xc4/dvW7ZeXHzTTCpWmu83H+SOsqC11RXEx/ke41KM="

    @Published private(set) var status: LicenseStatus = .trialActive(daysLeft: 14, totalDays: 14)
    @Published private(set) var savedPayload: LicensePayload? = nil
    @Published private(set) var trialDaysSetting: Int = defaultTrialDays
    @Published var lastError: String? = nil

    private init() {
        ensureTrialStartRecorded()
        refresh()
    }

    var trialStartDate: Date {
        let raw = KeychainStore.load(.trialStartTimestamp)
        if let ts = Double(raw), ts > 1_700_000_000 {
            return Date(timeIntervalSince1970: ts)
        }
        let now = Date()
        _ = KeychainStore.save(String(Int(now.timeIntervalSince1970)), for: .trialStartTimestamp)
        return now
    }

    private func ensureTrialStartRecorded() {
        let raw = KeychainStore.load(.trialStartTimestamp)
        if Double(raw) == nil {
            let now = Int(Date().timeIntervalSince1970)
            _ = KeychainStore.save(String(now), for: .trialStartTimestamp)
        }
    }

    func refresh() {
        if OwnerAccess.isOwner {
            savedPayload = LicensePayload(name: "Owner GODA", email: nil, plan: "lifetime", exp: nil, issuedAt: nil)
            status = .ownerLifetime
            return
        }

        let storedKey = KeychainStore.load(.licenseKey).trimmingCharacters(in: .whitespacesAndNewlines)
        if !storedKey.isEmpty {
            switch Self.verify(licenseKey: storedKey) {
            case .success(let payload):
                savedPayload = payload
                let expText = payload.exp ?? "Vĩnh viễn"
                status = .proActive(name: payload.name, plan: payload.plan, expiryText: expText)
                lastError = nil
                return
            case .failure(let err):
                savedPayload = nil
                lastError = err.localizedDescription
            }
        } else {
            savedPayload = nil
        }

        let elapsedDays = max(0, Calendar.current.dateComponents([.day], from: trialStartDate, to: Date()).day ?? 0)
        let left = trialDaysSetting - elapsedDays
        if left > 0 {
            status = .trialActive(daysLeft: left, totalDays: trialDaysSetting)
        } else {
            status = .trialExpired(totalDays: trialDaysSetting)
        }
    }

    @discardableResult
    func activate(key: String) -> (ok: Bool, message: String) {
        let cleaned = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return (false, "Vui lòng dán mã bản quyền Pro.")
        }
        switch Self.verify(licenseKey: cleaned) {
        case .success(let payload):
            _ = KeychainStore.save(cleaned, for: .licenseKey)
            lastError = nil
            refresh()
            return (true, "Đã kích hoạt GODA Chat Pro cho \(payload.name) (\(payload.exp ?? "Vĩnh viễn"))!")
        case .failure(let err):
            lastError = err.localizedDescription
            return (false, err.localizedDescription)
        }
    }

    func removeLicenseKey() {
        KeychainStore.delete(.licenseKey)
        lastError = nil
        refresh()
    }

    func openUpgradePage() {
        if let url = URL(string: Self.upgradeURLString) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Format: `GODA-PRO-<base64url-json>.<base64url-ed25519-sig>`
    static func verify(licenseKey: String) -> Result<LicensePayload, NSError> {
        func fail(_ msg: String) -> Result<LicensePayload, NSError> {
            .failure(NSError(domain: "GODALicense", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]))
        }
        let prefix = "GODA-PRO-"
        guard licenseKey.hasPrefix(prefix) else {
            return fail("Định dạng key không đúng (phải bắt đầu bằng GODA-PRO-).")
        }
        let body = String(licenseKey.dropFirst(prefix.count))
        let parts = body.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let payloadData = base64URLDecode(parts[0]),
              let sigData = base64URLDecode(parts[1]),
              let pubRaw = Data(base64Encoded: publicKeyBase64),
              let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw) else {
            return fail("Không giải mã được cấu trúc key bản quyền.")
        }
        guard pubKey.isValidSignature(sigData, for: payloadData) else {
            return fail("Chữ ký bản quyền không hợp lệ (key sai hoặc đã bị chỉnh sửa).")
        }
        guard let payload = try? JSONDecoder().decode(LicensePayload.self, from: payloadData) else {
            return fail("Dữ liệu bên trong key không hợp lệ.")
        }
        if let expStr = payload.exp {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyy-MM-dd"
            if let expDate = df.date(from: expStr), expDate.addingTimeInterval(86_400) < Date() {
                return fail("Key bản quyền đã hết hạn vào ngày \(expStr).")
            }
        }
        return .success(payload)
    }

    private static func base64URLDecode(_ s: String) -> Data? {
        var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        return Data(base64Encoded: b64)
    }
}
