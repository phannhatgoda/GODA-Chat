import AppKit
import Foundation
import UserNotifications

@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()
    var onOpenAccount: ((UUID) -> Void)?
    var onOpenBriefing: (() -> Void)?
    var onOpenMeetings: (() -> Void)?

    private var pendingDismissWork: [String: DispatchWorkItem] = [:]
    private var deliveredIDsByAccount: [UUID: Set<String>] = [:]
    var systemNotificationsEnabled: Bool = true
    var defaultSoundEnabled: Bool = true
    var defaultAutoDismissSeconds: Int = 5

    private override init() {
        super.init()
    }

    static func effectiveDismissDelay(requested: Int) -> TimeInterval? {
        guard requested > 0 else { return nil }
        return TimeInterval(min(60, max(2, requested)))
    }

    func requestPermission() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { cont in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                cont.resume(returning: settings.authorizationStatus)
            }
        }
    }

    func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func postChatNotification(
        account: ChatAccount,
        title: String,
        body: String,
        showPreviewGlobally: Bool = true,
        soundEnabled: Bool = true,
        autoDismissSeconds: Int? = nil
    ) {
        guard systemNotificationsEnabled, account.notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(account.name) — \(title.isEmpty ? "Tin nhắn mới" : title)"
        let hide = account.hideNotificationPreview || !showPreviewGlobally
        content.body = hide ? "Có tin nhắn mới (đã ẩn nội dung xem trước)" : (body.isEmpty ? "Mở để xem chi tiết" : body)
        content.sound = (!soundEnabled || account.isMuted) ? nil : .default
        content.userInfo = ["kind": "chat", "accountID": account.id.uuidString]

        let reqID = "chat-\(account.id.uuidString)-\(UUID().uuidString)"
        let req = UNNotificationRequest(identifier: reqID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)

        deliveredIDsByAccount[account.id, default: []].insert(reqID)
        scheduleAutoDismiss(identifier: reqID, accountID: account.id, seconds: autoDismissSeconds ?? defaultAutoDismissSeconds)
    }

    func postBriefingNotification(title: String, body: String, autoDismissSeconds: Int? = nil) {
        guard systemNotificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = defaultSoundEnabled ? .default : nil
        content.userInfo = ["kind": "briefing"]

        let reqID = "briefing-\(UUID().uuidString)"
        let req = UNNotificationRequest(identifier: reqID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)

        let secs = autoDismissSeconds ?? max(6, defaultAutoDismissSeconds == 0 ? 0 : defaultAutoDismissSeconds)
        scheduleAutoDismiss(identifier: reqID, accountID: nil, seconds: secs)
    }

    func postMeetingNotification(title: String, body: String, autoDismissSeconds: Int? = nil) {
        guard systemNotificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = defaultSoundEnabled ? .default : nil
        content.userInfo = ["kind": "meeting"]

        let reqID = "meeting-\(UUID().uuidString)"
        let req = UNNotificationRequest(identifier: reqID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)

        let secs = autoDismissSeconds ?? max(6, defaultAutoDismissSeconds == 0 ? 0 : defaultAutoDismissSeconds)
        scheduleAutoDismiss(identifier: reqID, accountID: nil, seconds: secs)
    }

    func scheduleAutoDismiss(identifier: String, accountID: UUID?, seconds: Int) {
        pendingDismissWork[identifier]?.cancel()
        pendingDismissWork.removeValue(forKey: identifier)
        guard let delay = Self.effectiveDismissDelay(requested: seconds) else { return }
        let work = DispatchWorkItem { [weak self] in
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
            Task { @MainActor in
                self?.pendingDismissWork.removeValue(forKey: identifier)
                if let accountID {
                    self?.deliveredIDsByAccount[accountID]?.remove(identifier)
                }
            }
        }
        pendingDismissWork[identifier] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func clearDeliveredNotifications(for accountID: UUID) {
        guard let ids = deliveredIDsByAccount.removeValue(forKey: accountID), !ids.isEmpty else { return }
        for id in ids {
            pendingDismissWork[id]?.cancel()
            pendingDismissWork.removeValue(forKey: id)
        }
        let arr = Array(ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: arr)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: arr)
    }

    func clearAllDeliveredNotifications() {
        for (_, work) in pendingDismissWork { work.cancel() }
        pendingDismissWork.removeAll()
        deliveredIDsByAccount.removeAll()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    func updateDockBadge(total: Int) {
        NSApp.dockTile.badgeLabel = total > 0 ? (total > 99 ? "99+" : "\(total)") : nil
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let reqID = response.notification.request.identifier
        Task { @MainActor in
            self.pendingDismissWork[reqID]?.cancel()
            self.pendingDismissWork.removeValue(forKey: reqID)
            NSApp.activate(ignoringOtherApps: true)
            if let kind = info["kind"] as? String, kind == "briefing" {
                self.onOpenBriefing?()
            } else if let kind = info["kind"] as? String, kind == "meeting" {
                self.onOpenMeetings?()
            } else if let idStr = info["accountID"] as? String, let id = UUID(uuidString: idStr) {
                self.clearDeliveredNotifications(for: id)
                self.onOpenAccount?(id)
            }
        }
        completionHandler()
    }
}
