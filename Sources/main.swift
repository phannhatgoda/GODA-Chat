import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NotificationManager.shared.requestPermission()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app = appState, app.config.askBeforeQuit else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Thoát GODA Chat?"
        alert.informativeText = "Khi thoát, GODA Chat sẽ tạm ngừng nhận thông báo và chạy lịch GODA AI tự động."
        alert.addButton(withTitle: "Thoát")
        alert.addButton(withTitle: "Hủy")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}

struct GodaChatCommands: Commands {
    @ObservedObject var app: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Thêm tài khoản mới…") { app.showAddAccountSheet = true }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(after: .appInfo) {
            Button("Kiểm tra cập nhật…") {
                app.updateManager.checkForUpdates(userInitiated: true)
            }
        }
        CommandMenu("GODA Chat") {
            Button("Bảng lệnh nhanh") { app.showCommandPalette = true }
                .keyboardShortcut("k", modifiers: .command)
            Button("Mở GODA AI") { app.activeScreen = .godaAI }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Mở GODA MiT (Biên bản AI)") { app.activeScreen = .meetings }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Tóm tắt GODA AI tài khoản hiện tại") { app.summarizeActiveAccountNow() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Hộp thông báo chung") { app.showNotificationsDrawer.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Ẩn/hiện thanh điều hướng URL") {
                app.config.showAddressBar.toggle()
                app.saveConfig()
            }
            .keyboardShortcut("l", modifiers: .command)
            Button("Bật/tắt Split View") { app.toggleSplitView() }
                .keyboardShortcut("d", modifiers: .command)
            Button("Tải lại trang hiện tại") {
                if let acc = app.activeAccount { app.pool.session(for: acc).reload() }
            }
            .keyboardShortcut("r", modifiers: .command)
            Divider()
            ForEach(Array(app.config.accounts.prefix(9).enumerated()), id: \.element.id) { idx, acc in
                Button(acc.name) { app.selectAccount(acc.id) }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
            }
        }
    }
}

@main
struct GodaChatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup("GODA Chat") {
            MainView()
                .environmentObject(app)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear { appDelegate.appState = app }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1320, height: 840)
        .commands {
            GodaChatCommands(app: app)
        }

        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Text("GODA Chat (\(app.totalUnread) chưa đọc)")
                    .font(.headline)
                Button("Mở GODA AI") {
                    NSApp.activate(ignoringOtherApps: true)
                    app.activeScreen = .godaAI
                }
                Button("Tóm tắt tất cả ngay") {
                    NSApp.activate(ignoringOtherApps: true)
                    app.activeScreen = .godaAI
                    Task {
                        _ = await app.digest.runDigest(
                            accounts: app.config.accounts,
                            watchedThreads: app.config.watchedThreads,
                            pool: app.pool,
                            aiSettings: app.config.aiSettings,
                            periodLabel: "Tất cả (từ Menu Bar)",
                            lookbackHours: 24,
                            includeOnlyPinned: false,
                            sweepLiveWebViews: true
                        )
                    }
                }
                Divider()
                ForEach(app.config.accounts.prefix(8)) { acc in
                    let count = app.pool.existingSession(for: acc.id)?.unreadCount ?? 0
                    Button(count > 0 ? "\(acc.name) (\(count))" : acc.name) {
                        NSApp.activate(ignoringOtherApps: true)
                        app.selectAccount(acc.id)
                    }
                }
                Button("Cho ngủ tất cả tab nền (giải phóng RAM)") {
                    app.sleepAllBackgroundAccounts()
                }
                Divider()
                Button(app.config.manualDoNotDisturb ? "Tắt Không làm phiền" : "Bật Không làm phiền") {
                    app.config.manualDoNotDisturb.toggle()
                    app.saveConfig()
                }
                Button("Kiểm tra cập nhật…") {
                    app.updateManager.checkForUpdates(userInitiated: true)
                }
                Divider()
                Button("Thoát GODA Chat") { NSApp.terminate(nil) }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: app.totalUnread > 0 ? "bubble.left.and.exclamationmark.bubble.right.fill" : "sparkles.rectangle.stack")
                if app.config.showMenuBarUnread && app.totalUnread > 0 {
                    Text(app.totalUnread > 99 ? "99+" : "\(app.totalUnread)")
                }
            }
        }
    }
}
