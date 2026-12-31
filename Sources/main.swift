import AppKit
import SwiftUI

extension Notification.Name {
    static let godaRefreshStatusBar = Notification.Name("com.goda.chat.refreshStatusBar")
    static let godaToggleMeetingRecord = Notification.Name("com.goda.chat.toggleMeetingRecord")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    weak var appState: AppState?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NotificationManager.shared.requestPermission()
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRefreshStatusBar),
            name: .godaRefreshStatusBar,
            object: nil
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.syncStatusBarItem()
        }
    }

    @MainActor @objc private func handleRefreshStatusBar() {
        syncStatusBarItem()
    }

    @MainActor
    func syncStatusBarItem() {
        guard let app = appState else { return }
        if !app.config.showMenuBarIcon {
            if let existing = statusItem {
                NSStatusBar.system.removeStatusItem(existing)
                statusItem = nil
            }
            return
        }
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let btn = item.button {
            let unread = app.totalUnread
            let symName = unread > 0 ? "bubble.left.and.exclamationmark.bubble.right.fill" : "sparkles.rectangle.stack"
            btn.image = NSImage(systemSymbolName: symName, accessibilityDescription: "GODA Chat")
            btn.imagePosition = .imageLeading
            btn.title = (app.config.showMenuBarUnread && unread > 0) ? " \(unread > 99 ? "99+" : "\(unread)")" : ""
        }
        if item.menu == nil {
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
        }
    }

    @MainActor
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let app = appState else { return }
        let titleItem = NSMenuItem(title: "GODA Chat (\(app.totalUnread) chưa đọc)", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.addItem(.separator())

        let openAI = NSMenuItem(title: "Mở GODA AI", action: #selector(openGodaAI), keyEquivalent: "")
        openAI.target = self
        menu.addItem(openAI)

        let sleepBg = NSMenuItem(title: "Cho ngủ tab nền (giải phóng RAM)", action: #selector(sleepBgTabs), keyEquivalent: "")
        sleepBg.target = self
        menu.addItem(sleepBg)

        let hideIcon = NSMenuItem(title: "Ẩn biểu tượng thanh menu trên cùng", action: #selector(hideMenuBarIcon), keyEquivalent: "")
        hideIcon.target = self
        menu.addItem(hideIcon)

        let checkUpd = NSMenuItem(title: "Kiểm tra cập nhật…", action: #selector(checkUpdates), keyEquivalent: "")
        checkUpd.target = self
        menu.addItem(checkUpd)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Thoát GODA Chat", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @MainActor @objc private func openGodaAI() {
        NSApp.activate(ignoringOtherApps: true)
        appState?.activeScreen = .godaAI
    }
    @MainActor @objc private func sleepBgTabs() {
        appState?.sleepAllBackgroundAccounts()
    }
    @MainActor @objc private func hideMenuBarIcon() {
        guard let app = appState else { return }
        app.config.showMenuBarIcon = false
        app.saveConfig()
        app.showToast("Đã ẩn biểu tượng thanh menu (bật lại trong Cài đặt › Chung)")
    }
    @MainActor @objc private func checkUpdates() {
        appState?.updateManager.checkForUpdates(userInitiated: true)
    }
    @objc private func quitApp() {
        NSApp.terminate(nil)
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
            Button("Bảng lệnh & Tìm kiếm toàn văn") { app.showCommandPalette = true }
                .keyboardShortcut("k", modifiers: .command)
            Button("Ask GODA (Hỏi đáp toàn dữ liệu)") { app.showAskGodaSheet = true }
                .keyboardShortcut("j", modifiers: .command)
            Button("Hộp thư cần xử lý & Theo dõi rep") { app.showTriageSheet = true }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Mở GODA AI") { app.activeScreen = .godaAI }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Mở GODA AI (phím phụ)") { app.activeScreen = .godaAI }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Mở GODA MiT (Biên bản AI)") { app.activeScreen = .meetings }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Bắt đầu / Dừng ghi âm GODA MiT") {
                app.activeScreen = .meetings
                app.pendingToggleMeetingRecord = true
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Tóm tắt GODA AI tài khoản hiện tại") { app.summarizeActiveAccountNow() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Hộp thông báo chung") { app.showNotificationsDrawer.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Phím tắt & Bảng lệnh") { app.showCommandPalette = true }
                .keyboardShortcut("/", modifiers: .command)
            Button("Ẩn/hiện thanh điều hướng URL") {
                app.config.showAddressBar.toggle()
                app.saveConfig()
            }
            .keyboardShortcut("l", modifiers: .command)
            Button("Bật/tắt Chế độ tập trung (Ngủ tab nền)") { app.toggleFocusMode() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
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
    @StateObject private var app: AppState

    init() {
        // Disable macOS inline autocorrect / auto-capitalization / predictive pill inside WKWebView.
        // Prevents the native "[ Thịnh | x ]" correction bubble on web search boxes (Zalo/Messenger/FPT Chat)
        // from consuming the 1st click and forcing users to click a contact twice.
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: "WebAutomaticSpellingCorrectionEnabled")
        defaults.set(false, forKey: "NSAutomaticSpellingCorrectionEnabled")
        defaults.set(false, forKey: "NSAutomaticCapitalizationEnabled")
        defaults.set(false, forKey: "NSAutomaticInlinePredictionEnabled")
        defaults.set(false, forKey: "WebAutomaticTextReplacementEnabled")
        defaults.set(false, forKey: "NSAutomaticTextReplacementEnabled")
        _app = StateObject(wrappedValue: AppState())
    }

    var body: some Scene {
        WindowGroup("GODA Chat") {
            MainView()
                .environmentObject(app)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    appDelegate.appState = app
                    appDelegate.syncStatusBarItem()
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1320, height: 840)
        .commands {
            GodaChatCommands(app: app)
        }
    }
}
