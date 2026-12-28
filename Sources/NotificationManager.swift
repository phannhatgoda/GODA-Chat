import AppKit
import Foundation
import UserNotifications

@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()
    var onOpenAccount: ((UUID) -> Void)?
    var onOpenBriefing: (() -> Void)?

    private override init() {
        super.init()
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

    func postChatNotification(account: ChatAccount, title: String, body: String, showPreviewGlobally: Bool = true, soundEnabled: Bool = true) {
        guard account.notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(account.name) — \(title.isEmpty ? "Tin nhắn mới" : title)"
        let hide = account.hideNotificationPreview || !showPreviewGlobally
        content.body = hide ? "Có tin nhắn mới (đã ẩn nội dung xem trước)" : (body.isEmpty ? "Mở để xem chi tiết" : body)
        content.sound = (!soundEnabled || account.isMuted) ? nil : .default
        content.userInfo = ["kind": "chat", "accountID": account.id.uuidString]

        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func postBriefingNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["kind": "briefing"]

        let req = UNNotificationRequest(identifier: "briefing-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func updateDockBadge(total: Int) {
        NSApp.dockTile.badgeLabel = total > 0 ? (total > 99 ? "99+" : "\(total)") : nil
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            if let kind = info["kind"] as? String, kind == "briefing" {
                self.onOpenBriefing?()
            } else if let idStr = info["accountID"] as? String, let id = UUID(uuidString: idStr) {
                self.onOpenAccount?(id)
            }
        }
        completionHandler()
    }
}
