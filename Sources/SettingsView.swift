import AppKit
import SwiftUI
import UserNotifications

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "Chung"
    case accounts = "Tài khoản và dịch vụ"
    case godaAI = "GODA AI & Bảo mật"
    case mcp = "MCP & Tự động"
    case notifications = "Thông báo"
    case focus = "Tập trung"
    case shortcuts = "Phím tắt"
    case lock = "Khóa app"
    case backup = "Google Drive & Sao lưu"
    case license = "Bản quyền & Dùng thử"
    case about = "Giới thiệu"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .accounts: return "square.grid.2x2"
        case .godaAI: return "sparkles"
        case .mcp: return "point.3.connected.trianglepath.dotted"
        case .notifications: return "bell"
        case .focus: return "clock"
        case .shortcuts: return "keyboard"
        case .lock: return "lock"
        case .backup: return "externaldrive"
        case .license: return "key.fill"
        case .about: return "info.circle"
        }
    }
}

final class SettingsViewModel: ObservableObject {
    @Published var section: SettingsSection = .general
    @Published var searchQuery: String = ""
    @Published var mcpTokenPreview: String = ""
    @Published var geminiKeyInput = ""
    @Published var deepgramKeyInput = ""
    @Published var groqKeyInput = ""
    @Published var anthropicKeyInput = ""
    @Published var openAIKeyInput = ""
    @Published var godaOpsTokenInput = ""
    @Published var googleClientIDInput = ""
    @Published var licenseKeyInput = ""
    @Published var licenseFeedback: String? = nil
    @Published var ollamaStatusText = "Chưa kiểm tra"
    @Published var auditEntries: [CloudAuditEntry] = []
    @Published var notifStatus: UNAuthorizationStatus = .authorized

    // Live reactive Keychain preview + verification status + fetched models!
    @Published var keychainPreviews: [KeychainKey: String] = [:]
    @Published var keyHasValue: [KeychainKey: Bool] = [:]
    @Published var providerStatus: [KeychainKey: (ok: Bool, text: String)] = [:]
    @Published var providerTesting: Set<KeychainKey> = []
    @Published var availableModels: [KeychainKey: [String]] = [:]

    func refreshKeychainCache() {
        for k in KeychainKey.allCases {
            let val = KeychainStore.load(k)
            keyHasValue[k] = !val.isEmpty
            keychainPreviews[k] = KeychainStore.maskedPreview(k)
            if availableModels[k] == nil {
                availableModels[k] = AIEngine.defaultModels(for: k)
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var updater = UpdateManager.shared
    @ObservedObject var googleSync = GoogleSyncManager.shared
    @ObservedObject var license = LicenseManager.shared
    @StateObject private var vm = SettingsViewModel()

    var body: some View {
        HStack(spacing: 0) {
            // Left vertical sidebar (clean macOS Settings style + live search!)
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundColor(.secondary)
                    TextField("Tìm cài đặt…", text: $vm.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .padding([.horizontal, .top], 10)
                .padding(.bottom, 6)

                ScrollView {
                    let normQ = DatabaseStore.normalizeForSearch(vm.searchQuery)
                    let visibleSections = SettingsSection.allCases.filter { sec in
                        normQ.isEmpty || DatabaseStore.normalizeForSearch(sec.rawValue).contains(normQ)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(visibleSections) { sec in
                            Button {
                                vm.section = sec
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: sec.icon)
                                        .frame(width: 18)
                                        .foregroundColor(vm.section == sec ? Color(hex: "#1E40AF") : .secondary)
                                    Text(sec.rawValue)
                                        .font(.system(size: 12.5, weight: vm.section == sec ? .semibold : .regular))
                                        .foregroundColor(vm.section == sec ? .primary : .secondary)
                                    Spacer()
                                    if sec == .about && updater.hasUpdateAvailable {
                                        Circle().fill(Color.green).frame(width: 7, height: 7)
                                    }
                                    if sec == .mcp && LocalMCPServer.shared.isRunning {
                                        Circle().fill(Color.green).frame(width: 7, height: 7)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    vm.section == sec ? Color(hex: "#1E40AF").opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
            }
            .frame(width: 215)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.5))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(vm.section.rawValue)
                        .font(.title2.bold())

                    switch vm.section {
                    case .general: generalSection
                    case .accounts: accountsSection
                    case .godaAI: godaAISection
                    case .mcp: mcpSection
                    case .notifications: notificationsSection
                    case .focus: focusSection
                    case .shortcuts: shortcutsSection
                    case .lock: lockSection
                    case .backup: backupSection
                    case .license: licenseSection
                    case .about: aboutSection
                    }
                }
                .padding(22)
                .frame(maxWidth: 720, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(NSColor.windowBackgroundColor))
        }
        .onAppear {
            vm.refreshKeychainCache()
            vm.mcpTokenPreview = KeychainStore.maskedPreview(.localMCPToken)
            vm.auditEntries = DatabaseStore.shared.fetchCloudAudit()
            Task { vm.notifStatus = await NotificationManager.shared.authorizationStatus() }
        }
    }

    // MARK: - Sections
    private var mcpSection: some View {
        let mcp = LocalMCPServer.shared
        return VStack(alignment: .leading, spacing: 14) {
            GroupBox("Local MCP Context Bridge (chỉ đọc trên 127.0.0.1)") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Bật Local MCP Server (cho Claude Desktop / Cursor / Antigravity)", isOn: $app.config.enableLocalMCP)
                        .font(.subheadline.bold())
                        .onChange(of: app.config.enableLocalMCP) { _, on in
                            app.saveConfig()
                            if on {
                                mcp.start(port: app.config.localMCPPort)
                                vm.mcpTokenPreview = KeychainStore.maskedPreview(.localMCPToken)
                            } else {
                                mcp.stop()
                            }
                        }

                    HStack(spacing: 8) {
                        Circle().fill(mcp.isRunning ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                        Text(mcp.statusText).font(.caption).foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Port cục bộ:").font(.caption.bold())
                        TextField("48123", value: $app.config.localMCPPort, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 84)
                            .onChange(of: app.config.localMCPPort) { _, _ in app.saveConfig() }
                        if app.config.enableLocalMCP {
                            Button("Khởi động lại") {
                                mcp.start(port: app.config.localMCPPort)
                            }
                            .controlSize(.small)
                        }
                    }

                    Divider()

                    HStack(spacing: 8) {
                        Text("Bearer Token:").font(.caption.bold())
                        Text(vm.mcpTokenPreview.isEmpty ? "Chưa tạo" : vm.mcpTokenPreview)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Copy token") {
                            let tok = LocalMCPServer.ensureToken()
                            vm.mcpTokenPreview = KeychainStore.maskedPreview(.localMCPToken)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(tok, forType: .string)
                            app.showToast("Đã copy MCP Bearer Token")
                        }
                        .controlSize(.small)
                        Button("Tạo token mới") {
                            _ = LocalMCPServer.rotateToken()
                            vm.mcpTokenPreview = KeychainStore.maskedPreview(.localMCPToken)
                            app.showToast("Đã xoay vòng MCP Token mới")
                        }
                        .controlSize(.small)
                        Button("Copy JSON cấu hình") {
                            let tok = LocalMCPServer.ensureToken()
                            let json = LocalMCPServer.clientConfigSnippet(port: app.config.localMCPPort, token: tok)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(json, forType: .string)
                            app.showToast("Đã copy JSON cấu hình MCP cho AI Agent!")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(GodaTheme.royalBlue)
                        .controlSize(.small)
                    }

                    Text("Công cụ chỉ đọc được mở: `search_messages`, `search_meetings`, `list_followups`, `get_recent_triage`. Server chỉ lắng nghe loopback `127.0.0.1` — KHÔNG mở ra mạng LAN hay Internet.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(8)
            }

            GroupBox("Khảo sát Mở đầu & Phím tắt năng suất") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            app.onboardingPreviewSandbox = true
                            app.showOnboardingSheet = true
                        } label: {
                            Label("Xem thử màn hình Người mới (Chế độ Test)", systemImage: "flask.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(GodaTheme.goldBronze)
                        .controlSize(.small)
                        .help("Trải nghiệm đúng 100% khảo sát khởi đầu dành cho người mới cài — KHÔNG ghi đè dữ liệu & cài đặt thật của bạn")

                        Button {
                            app.onboardingPreviewSandbox = false
                            app.showOnboardingSheet = true
                        } label: {
                            Label("Chạy lại Khảo sát & Cập nhật hồ sơ thật", systemImage: "person.text.rectangle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Text("• Màn hình khảo sát mở đầu chỉ tự bật 1 lần cho người mới cài. Hai nút trên giúp bạn test an toàn (Chế độ Test) hoặc cập nhật lại hồ sơ cá nhân bất cứ lúc nào.\n• `⌘J`: Ask GODA  •  `⌘⇧U`: Cần xử lý  •  `⌘⇧R`: Ghi âm GODA MiT  •  `⌘⇧F`: Focus Mode")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(8)
            }
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Hồ sơ cá nhân & Hiển thị Desktop") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("Cách GODA AI gọi bạn:")
                            .font(.subheadline.bold())
                        Picker("", selection: $app.config.userHonorific) {
                            Text("(Không danh xưng)").tag("")
                            Text("Anh").tag("Anh")
                            Text("Chị").tag("Chị")
                            Text("Bạn").tag("Bạn")
                        }
                        .labelsHidden()
                        .frame(width: 120)
                        .onChange(of: app.config.userHonorific) { _, _ in
                            app.saveConfig()
                            var mem = DatabaseStore.shared.loadWorkMemory()
                            WorkIntelligenceEngine.personalizeMemory(&mem, userGreetingName: app.userGreetingName)
                            DatabaseStore.shared.saveWorkMemory(mem)
                        }

                        TextField("Tên hiển thị (vd: Nhật, Phan Nhật…)", text: $app.config.userDisplayName)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: app.config.userDisplayName) { _, _ in
                                app.saveConfig()
                                var mem = DatabaseStore.shared.loadWorkMemory()
                                WorkIntelligenceEngine.personalizeMemory(&mem, userGreetingName: app.userGreetingName)
                                DatabaseStore.shared.saveWorkMemory(mem)
                            }
                    }
                    Text("Hiển thị hiện tại: \"\(app.userGreetingName.isEmpty ? "Chưa đặt tên (sẽ lấy tên máy/Google)" : "Chào buổi sáng, \(app.userGreetingName)")\"")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Divider()

                    HStack {
                        Text("Cỡ chữ Dashboard: \(Int(round(app.config.dashboardFontScale * 100)))%")
                            .font(.caption.bold())
                            .frame(width: 170, alignment: .leading)
                        Slider(value: $app.config.dashboardFontScale, in: 0.90...1.30, step: 0.05)
                            .onChange(of: app.config.dashboardFontScale) { _, _ in app.saveConfig() }
                        Button("100%") { app.config.dashboardFontScale = 1.0; app.saveConfig() }
                            .controlSize(.mini)
                    }

                    HStack {
                        Text("Cỡ chữ GODA MiT: \(Int(round(app.config.mitFontScale * 100)))%")
                            .font(.caption.bold())
                            .frame(width: 170, alignment: .leading)
                        Slider(value: $app.config.mitFontScale, in: 0.88...1.30, step: 0.05)
                            .onChange(of: app.config.mitFontScale) { _, _ in app.saveConfig() }
                        Button("100%") { app.config.mitFontScale = 1.0; app.saveConfig() }
                            .controlSize(.mini)
                    }

                    Toggle("Bật hiệu ứng vẽ đồ thị & mọc cột biểu đồ trên Dashboard", isOn: $app.config.enableDashboardAnimations)
                        .font(.caption)
                        .onChange(of: app.config.enableDashboardAnimations) { _, _ in app.saveConfig() }
                    Toggle("Chỉ phân tích tin Công việc (tự lọc bỏ tin cá nhân/gia đình khỏi KPI)", isOn: $app.config.dashboardWorkOnlyFilter)
                        .font(.caption)
                        .onChange(of: app.config.dashboardWorkOnlyFilter) { _, _ in app.saveConfig() }
                    Toggle("Học sâu chủ đề công việc từ ChatGPT / Gemini / Claude đã đăng nhập", isOn: $app.config.learnFromAIChatAccounts)
                        .font(.caption)
                        .onChange(of: app.config.learnFromAIChatAccounts) { _, _ in app.saveConfig() }
                }
                .padding(8)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Mở GODA Chat khi đăng nhập máy", isOn: Binding(
                        get: { app.config.launchAtLogin },
                        set: { app.updateLaunchAtLogin($0) }
                    ))
                    Divider()
                    Toggle("Hiện biểu tượng trên thanh menu", isOn: $app.config.showMenuBarIcon)
                        .onChange(of: app.config.showMenuBarIcon) { _, _ in app.saveConfig() }
                    Toggle("Hiện số tin chưa đọc trên thanh menu", isOn: $app.config.showMenuBarUnread)
                        .onChange(of: app.config.showMenuBarUnread) { _, _ in app.saveConfig() }
                    Toggle("Hiện số tin chưa đọc trên Dock", isOn: $app.config.showDockBadge)
                        .onChange(of: app.config.showDockBadge) { _, _ in app.saveConfig() }
                    Toggle("Hỏi lại trước khi thoát ứng dụng", isOn: $app.config.askBeforeQuit)
                        .onChange(of: app.config.askBeforeQuit) { _, _ in app.saveConfig() }
                }
                .padding(8)
            }

            GroupBox("Thanh bên & Thanh công cụ") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Kiểu thanh bên")
                        Spacer()
                        Button("Thu gọn (84px)") { app.config.sidebarWidth = 84; app.saveConfig() }.controlSize(.small)
                        Button("Mở rộng (185px)") { app.config.sidebarWidth = 185; app.saveConfig() }.controlSize(.small)
                    }
                    Toggle("Hiện thanh địa chỉ & nút điều hướng (⌘L)", isOn: $app.config.showAddressBar)
                        .onChange(of: app.config.showAddressBar) { _, _ in app.saveConfig() }
                    Toggle("Tự mở file an toàn (PDF/ảnh/tài liệu) sau khi tải", isOn: $app.config.openFilesAfterDownload)
                        .onChange(of: app.config.openFilesAfterDownload) { _, _ in app.saveConfig() }
                }
                .padding(8)
            }

            updateCard
        }
    }

    private var updateCard: some View {
        GroupBox("Cập nhật phần mềm") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Phiên bản \(updater.currentVersion) (\(updater.currentBuild))")
                            .font(.system(size: 13, weight: .semibold))
                        Text(updater.statusText)
                            .font(.caption)
                            .foregroundColor(updater.hasUpdateAvailable ? .green : .secondary)
                    }
                    Spacer()
                    if updater.isChecking || updater.isDownloading {
                        ProgressView().scaleEffect(0.7)
                    }
                    Button("Kiểm tra ngay") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .disabled(updater.isChecking || updater.isDownloading)
                }

                if let newVer = updater.availableVersion {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Có bản mới: GODA Chat v\(newVer)").font(.caption.bold()).foregroundColor(.green)
                        if !updater.availableReleaseNotes.isEmpty {
                            Text(updater.availableReleaseNotes).font(.caption).foregroundColor(.secondary)
                        }
                        Button(updater.availableZipURL != nil ? "Cập nhật ngay lên v\(newVer)" : "Mở trang tải về") {
                            updater.installAvailableUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: "#1E40AF"))
                        .disabled(updater.isDownloading)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                Toggle("Tự động kiểm tra bản cập nhật (mỗi 12 giờ)", isOn: $app.config.autoCheckUpdates)
                    .font(.caption)
                    .onChange(of: app.config.autoCheckUpdates) { _, _ in app.saveConfig() }
                Toggle("Tự động tải và cài đặt khi có bản mới", isOn: $app.config.autoInstallUpdates)
                    .font(.caption)
                    .onChange(of: app.config.autoInstallUpdates) { _, _ in app.saveConfig() }
            }
            .padding(8)
        }
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Mỗi tài khoản có phiên đăng nhập tách biệt hoàn toàn — không giới hạn số lượng.")
                .font(.caption)
                .foregroundColor(.secondary)

            GroupBox {
                VStack(spacing: 0) {
                    ForEach(app.config.accounts) { acc in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Color(hex: acc.colorHex))
                                .frame(width: 26, height: 26)
                                .overlay(Image(systemName: acc.symbolName).font(.system(size: 12)).foregroundColor(.white))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(acc.name).font(.system(size: 13, weight: .semibold))
                                Text(acc.urlString).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Toggle("Luôn thức", isOn: Binding(
                                get: { acc.alwaysAwake },
                                set: { _ in
                                    app.toggleAlwaysAwake(acc)
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .font(.caption2)
                            .help("Không bao giờ tự ngủ để luôn nhận tin nhắn/thông báo tức thì")
                            Button("Nhân bản") { app.duplicateAccount(acc) }.controlSize(.small)
                            Toggle("Giảm hiệu ứng", isOn: Binding(
                                get: { acc.reduceMotion },
                                set: { val in
                                    var copy = acc; copy.reduceMotion = val; app.updateAccount(copy)
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .font(.caption2)
                            Button("Sửa") { app.editingAccount = acc }.controlSize(.small)
                            Button(role: .destructive) { app.deleteAccount(acc.id) } label: {
                                Image(systemName: "trash")
                            }
                            .controlSize(.small)
                        }
                        .padding(.vertical, 8)
                        if acc.id != app.config.accounts.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 8)
            }

            GroupBox("Quản lý bộ nhớ RAM (Ngủ thông minh)") {
                VStack(alignment: .leading, spacing: 10) {
                    Stepper("Mặc định tự ngủ sau \(app.config.defaultAutoSleepMinutes) phút", value: $app.config.defaultAutoSleepMinutes, in: 5...180, step: 5)
                        .onChange(of: app.config.defaultAutoSleepMinutes) { _, _ in app.saveConfig() }
                    HStack {
                        Text("Số tài khoản thức cùng lúc")
                        Spacer()
                        Picker("", selection: $app.config.maxAwakeAccounts) {
                            Text("Không giới hạn").tag(0)
                            Text("Tối đa 2").tag(2)
                            Text("Tối đa 3").tag(3)
                            Text("Tối đa 4").tag(4)
                            Text("Tối đa 6").tag(6)
                        }
                        .labelsHidden()
                        .frame(width: 150)
                        .onChange(of: app.config.maxAwakeAccounts) { _, _ in app.saveConfig() }
                    }
                    let alwaysAwakeCount = app.config.accounts.filter(\.alwaysAwake).count
                    Text("Tài khoản bật \"Luôn thức\" (\(alwaysAwakeCount)) sẽ tự mở khi khởi động và không bị cho ngủ bởi giới hạn tab nền.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    HStack {
                        Text("Đang thức \(app.pool.awakeCount()) trên \(app.config.accounts.count) tài khoản.")
                            .font(.caption2).foregroundColor(.secondary)
                        Spacer()
                        Button("Cho ngủ mọi tab nền ngay") {
                            app.sleepAllBackgroundAccounts()
                        }
                        .controlSize(.small)
                    }

                    Divider()

                    Toggle("Bật lịch tự thức / tự ngủ theo giờ", isOn: $app.config.enableSleepWakeSchedule)
                        .font(.subheadline.weight(.medium))
                        .onChange(of: app.config.enableSleepWakeSchedule) { _, _ in app.saveConfig() }

                    if app.config.enableSleepWakeSchedule {
                        HStack(spacing: 16) {
                            HStack(spacing: 6) {
                                Image(systemName: "sunrise.fill").foregroundColor(GodaTheme.goldBronze)
                                Text("Tự thức:").font(.caption.bold())
                                Picker("", selection: $app.config.autoWakeHour) {
                                    ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
                                }
                                .labelsHidden().frame(width: 58)
                                .onChange(of: app.config.autoWakeHour) { _, _ in app.saveConfig() }
                                Text(":")
                                Picker("", selection: $app.config.autoWakeMinute) {
                                    ForEach([0, 15, 30, 45], id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                                }
                                .labelsHidden().frame(width: 58)
                                .onChange(of: app.config.autoWakeMinute) { _, _ in app.saveConfig() }
                            }

                            HStack(spacing: 6) {
                                Image(systemName: "moon.stars.fill").foregroundColor(GodaTheme.navy)
                                Text("Tự ngủ:").font(.caption.bold())
                                Picker("", selection: $app.config.autoSleepHour) {
                                    ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
                                }
                                .labelsHidden().frame(width: 58)
                                .onChange(of: app.config.autoSleepHour) { _, _ in app.saveConfig() }
                                Text(":")
                                Picker("", selection: $app.config.autoSleepMinute) {
                                    ForEach([0, 15, 30, 45], id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                                }
                                .labelsHidden().frame(width: 58)
                                .onChange(of: app.config.autoSleepMinute) { _, _ in app.saveConfig() }
                            }
                        }

                        Toggle("Chỉ áp dụng Thứ 2 – Thứ 6", isOn: $app.config.sleepWakeWeekdaysOnly)
                            .font(.caption)
                            .onChange(of: app.config.sleepWakeWeekdaysOnly) { _, _ in app.saveConfig() }

                        Toggle("Khi tới giờ tự ngủ, cho ngủ cả tài khoản \"Luôn thức\"", isOn: $app.config.sleepAlwaysAwakeOnSchedule)
                            .font(.caption)
                            .onChange(of: app.config.sleepAlwaysAwakeOnSchedule) { _, _ in app.saveConfig() }

                        Text("Đang bật: Tự thức lúc \(String(format: "%02d:%02d", app.config.autoWakeHour, app.config.autoWakeMinute)) • Tự ngủ lúc \(String(format: "%02d:%02d", app.config.autoSleepHour, app.config.autoSleepMinute)) (\(app.config.sleepWakeWeekdaysOnly ? "Thứ 2 – Thứ 6" : "Mọi ngày")).")
                            .font(.caption2)
                            .foregroundColor(GodaTheme.royalBlue)
                    }
                }
                .padding(8)
            }

            Button("+ Thêm dịch vụ mới…") { app.showAddAccountSheet = true }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
        }
    }

    private var godaAISection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Chế độ AI ưu tiên (Local trước mặc định)") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Engine mặc định", selection: $app.config.aiSettings.preferredMode) {
                        ForEach(AIProviderMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .onChange(of: app.config.aiSettings.preferredMode) { _, _ in app.saveConfig() }

                    let fm = AIEngine.appleIntelligenceStatus()
                    HStack(spacing: 6) {
                        Image(systemName: fm.available ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .foregroundColor(fm.available ? .green : .orange)
                        Text("Apple Intelligence (FoundationModels): \(fm.label)")
                            .font(.caption)
                    }

                    Toggle("Cho phép tự fallback lên Cloud API khi Local không sẵn sàng (chỉ với tài khoản đã mở khóa)", isOn: $app.config.aiSettings.allowFallbackToCloud)
                        .font(.caption)
                        .onChange(of: app.config.aiSettings.allowFallbackToCloud) { _, _ in app.saveConfig() }

                    Toggle("Tự chụp nhanh hội thoại đang mở mỗi 5 phút vào SQLite cục bộ", isOn: $app.config.aiSettings.autoCaptureOnScroll)
                        .font(.caption)
                        .onChange(of: app.config.aiSettings.autoCaptureOnScroll) { _, _ in app.saveConfig() }
                }
                .padding(8)
            }

            GroupBox("GODA MiT (Ghi âm & Biên bản cuộc họp)") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("AI mặc định viết biên bản", selection: $app.config.aiSettings.godaMitDefaultAIMode) {
                        ForEach(AIProviderMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .onChange(of: app.config.aiSettings.godaMitDefaultAIMode) { _, _ in app.saveConfig() }

                    Picker("Engine ghi lời mặc định (STT)", selection: $app.config.aiSettings.godaMitDefaultSTTMode) {
                        ForEach(MeetingSTTMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .onChange(of: app.config.aiSettings.godaMitDefaultSTTMode) { _, _ in app.saveConfig() }

                    Picker("Tự phát hiện cuộc họp (Mic + Loa)", selection: $app.config.aiSettings.godaMitAutoDetectMode) {
                        ForEach(CallDetectMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .onChange(of: app.config.aiSettings.godaMitAutoDetectMode) { _, _ in
                        app.saveConfig()
                        app.meetingDetector.checkNow()
                    }

                    HStack(spacing: 8) {
                        Circle()
                            .fill(app.meetingDetector.detectedLabel != nil ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 8, height: 8)
                        Text(app.meetingDetector.statusSummary)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Kiểm tra ngay") {
                            app.meetingDetector.checkNow()
                        }
                        .controlSize(.mini)
                    }

                    Text("Mẹo: Chọn \"Tự động ghi âm\" để tự bật ghi khi có cuộc gọi Zalo/Zoom/Teams/Meet; mặc định \"Gợi ý ghi âm\" chỉ hiện thông báo & banner trong app.")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Từ điển tên riêng / nhân sự / dự án (phân tách bằng dấu phẩy)")
                            .font(.caption.bold())
                        TextField("vd: GODA, Nhật, Thùy Dương, FPT Chat, Agent, KPI", text: $app.config.aiSettings.godaMitGlossary)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .onChange(of: app.config.aiSettings.godaMitGlossary) { _, _ in app.saveConfig() }
                        Text("Giúp Deepgram Diarize, Gemini Audio và AI viết biên bản giữ đúng chính tả tên người & dự án.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    Toggle("Tự gộp biên bản GODA MiT vào phân tích tổng hợp của GODA AI", isOn: $app.config.aiSettings.includeMeetingsInGodaAI)
                        .font(.caption)
                        .onChange(of: app.config.aiSettings.includeMeetingsInGodaAI) { _, _ in app.saveConfig() }

                    Divider()

                    HStack(spacing: 10) {
                        Text("Tự dọn file ghi âm (.wav) sau:")
                            .font(.caption.bold())
                        Picker("", selection: $app.config.meetingAudioRetentionDays) {
                            Text("3 ngày").tag(3)
                            Text("7 ngày (Mặc định)").tag(7)
                            Text("14 ngày").tag(14)
                            Text("30 ngày").tag(30)
                            Text("Không tự xóa").tag(0)
                        }
                        .labelsHidden()
                        .frame(width: 150)
                        .controlSize(.small)
                        .onChange(of: app.config.meetingAudioRetentionDays) { _, _ in app.saveConfig() }
                        Spacer()
                    }

                    HStack(spacing: 10) {
                        Text("Tự dọn tài liệu/slide đính kèm sau:")
                            .font(.caption.bold())
                        Picker("", selection: $app.config.meetingAttachmentRetentionDays) {
                            Text("3 ngày").tag(3)
                            Text("7 ngày (Mặc định)").tag(7)
                            Text("14 ngày").tag(14)
                            Text("30 ngày").tag(30)
                        }
                        .labelsHidden()
                        .frame(width: 150)
                        .controlSize(.small)
                        .onChange(of: app.config.meetingAttachmentRetentionDays) { _, _ in app.saveConfig() }
                        Spacer()
                        Button("Dọn file cũ & thừa") {
                            let res = app.purgeAllExpiredMeetingStorage()
                            if res.deletedFiles > 0 {
                                app.showToast("Đã dọn \(res.deletedFiles) file (\(MeetingAttachmentManager.formattedByteSize(res.freedBytes)))")
                            } else {
                                app.showToast("Không có file ghi âm hay tài liệu nào quá hạn/thừa")
                            }
                        }
                        .controlSize(.mini)
                    }
                    let recInfo = MeetingAudioStorage.totalRecordingsStorage()
                    let usedBytes = MeetingAttachmentManager.totalManagedStorageBytes()
                    Text("Đang lưu cục bộ: \(recInfo.fileCount) file ghi âm (\(MeetingAttachmentManager.formattedByteSize(recInfo.bytes))) • Tài liệu đính kèm: \(MeetingAttachmentManager.formattedByteSize(usedBytes)). Tự dọn chỉ xóa file nặng quá hạn, luôn giữ nguyên Transcript & Biên bản (trừ file đã bấm Giữ lại).")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(8)
            }

            GroupBox("Ollama (AI chạy Local miễn phí)") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("Endpoint", text: $app.config.aiSettings.ollamaEndpoint)
                        TextField("Model (vd: qwen2.5:7b)", text: $app.config.aiSettings.ollamaModel)
                        Button("Kiểm tra") {
                            Task {
                                let res = await AIEngine.checkOllama(endpoint: app.config.aiSettings.ollamaEndpoint)
                                vm.ollamaStatusText = res.online
                                    ? "Đang chạy — \(res.models.count) model: \(res.models.prefix(3).joined(separator: ", "))"
                                    : "Chưa thấy Ollama (cài bằng brew install ollama)"
                            }
                        }
                        .controlSize(.small)
                    }
                    Text(vm.ollamaStatusText).font(.caption2).foregroundColor(.secondary)
                }
                .padding(8)
            }

            GroupBox("API Keys cá nhân (lưu trong macOS Keychain — KHÔNG lưu file JSON)") {
                VStack(alignment: .leading, spacing: 10) {
                    keyRow(label: "Google Gemini", keyType: .geminiAPIKey, input: $vm.geminiKeyInput, model: $app.config.aiSettings.geminiModel)
                    keyRow(label: "Groq", keyType: .groqAPIKey, input: $vm.groqKeyInput, model: $app.config.aiSettings.groqModel)
                    keyRow(label: "Anthropic Claude", keyType: .anthropicAPIKey, input: $vm.anthropicKeyInput, model: $app.config.aiSettings.anthropicModel)
                    keyRow(label: "OpenAI / Tương thích", keyType: .openAIAPIKey, input: $vm.openAIKeyInput, model: $app.config.aiSettings.openAIModel)
                    keyRow(label: "Deepgram (Đa người nói)", keyType: .deepgramAPIKey, input: $vm.deepgramKeyInput, model: $app.config.aiSettings.deepgramModel)
                    HStack {
                        Text("Base URL:").font(.caption)
                        TextField("https://api.openai.com/v1", text: $app.config.aiSettings.openAIBaseURL)
                            .onChange(of: app.config.aiSettings.openAIBaseURL) { _, _ in app.saveConfig() }
                    }
                }
                .padding(8)
            }

            GroupBox("Lọc thông tin nhạy cảm (PII) trước khi gửi Cloud API") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Bật bộ lọc ẩn PII cục bộ trước khi gửi Cloud", isOn: $app.config.aiSettings.redactPIIBeforeCloud)
                        .font(.caption.bold())
                    Group {
                        Toggle("Ẩn số điện thoại VN", isOn: $app.config.aiSettings.redactPhones)
                        Toggle("Ẩn địa chỉ Email", isOn: $app.config.aiSettings.redactEmails)
                        Toggle("Ẩn CCCD / CMND / MST", isOn: $app.config.aiSettings.redactIDNumbers)
                        Toggle("Ẩn OTP, mật khẩu, API key & số thẻ/TK", isOn: $app.config.aiSettings.redactBankAndOTP)
                        Toggle("Ẩn token nhạy cảm trong URL", isOn: $app.config.aiSettings.redactTokensInURLs)
                    }
                    .font(.caption)
                    .disabled(!app.config.aiSettings.redactPIIBeforeCloud)
                    .onChange(of: app.config.aiSettings) { _, _ in app.saveConfig() }
                }
                .padding(8)
            }

            GroupBox("Phân quyền & Engine AI riêng theo từng tài khoản") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Chọn riêng từng tài khoản chạy **Local** (vd: Outlook công ty) hay ưu tiên **AI ngoài** (vd: Zalo Agency → Groq / Gemini).")
                        .font(.caption2).foregroundColor(.secondary)
                    ForEach(app.config.accounts) { acc in
                        HStack(spacing: 8) {
                            Image(systemName: acc.allowCloudAI ? "cloud.fill" : "lock.fill")
                                .foregroundColor(acc.allowCloudAI ? .orange : .green)
                            Text(acc.name).font(.caption.bold()).frame(width: 120, alignment: .leading).lineLimit(1)
                            Picker("", selection: Binding<String>(
                                get: { acc.preferredAIMode?.rawValue ?? "__DEFAULT__" },
                                set: { val in
                                    var copy = acc
                                    if val == "__DEFAULT__" {
                                        copy.preferredAIMode = nil
                                    } else if let mode = AIProviderMode(rawValue: val) {
                                        copy.preferredAIMode = mode
                                        if mode.isCloud && !copy.allowCloudAI {
                                            copy.allowCloudAI = true
                                        }
                                    }
                                    app.updateAccount(copy)
                                }
                            )) {
                                Text("Mặc định chung").tag("__DEFAULT__")
                                ForEach(AIProviderMode.allCases) { m in
                                    Text(m.rawValue).tag(m.rawValue)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                            .controlSize(.small)
                            Spacer()
                            Toggle(acc.allowCloudAI ? "Cloud OK" : "Chỉ Local", isOn: Binding(
                                get: { acc.allowCloudAI },
                                set: { val in
                                    var copy = acc; copy.allowCloudAI = val; app.updateAccount(copy)
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(8)
            }

            GroupBox("Kho dữ liệu cục bộ (SQLite) & Nhật ký kiểm toán Cloud") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Stepper("Tự xóa sau \(app.config.aiSettings.retentionDays) ngày", value: $app.config.aiSettings.retentionDays, in: 7...365, step: 7)
                            .onChange(of: app.config.aiSettings.retentionDays) { _, _ in app.saveConfig() }
                        Spacer()
                        Button("Xóa toàn bộ dữ liệu local", role: .destructive) {
                            DatabaseStore.shared.wipeAllLocalData()
                            app.notifications = []
                            app.digest.refreshReports()
                            vm.auditEntries = []
                            app.showToast("Đã xóa sạch toàn bộ tin lưu & báo cáo local")
                        }
                        .controlSize(.small)
                    }
                    Divider()
                    HStack {
                        Text("Nhật ký gửi ra ngoài (\(vm.auditEntries.count))").font(.caption.bold())
                        Spacer()
                        Button("Làm mới") { vm.auditEntries = DatabaseStore.shared.fetchCloudAudit() }.controlSize(.mini)
                    }
                    if vm.auditEntries.isEmpty {
                        Text("Chưa có dữ liệu nào được gửi ra Cloud.").font(.caption2).foregroundColor(.green)
                    } else {
                        ForEach(vm.auditEntries.prefix(10)) { e in
                            HStack {
                                Text(e.timestamp, style: .time).font(.caption2)
                                Text("\(e.provider) • \(e.accountScope) • \(e.charCount) ký tự").font(.caption2).lineLimit(1)
                                Spacer()
                                Text(e.status).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    private var notificationsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if vm.notifStatus == .denied {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text("macOS đang chặn thông báo của GODA Chat. Bật lại trong Cài đặt hệ thống › Thông báo.")
                        .font(.caption)
                    Spacer()
                    Button("Mở Cài đặt hệ thống") {
                        NotificationManager.shared.openSystemNotificationSettings()
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Trạng thái quyền thông báo macOS")
                        Spacer()
                        Text(vm.notifStatus == .denied ? "Đang bị chặn" : (vm.notifStatus == .authorized ? "Đã cấp quyền" : "Chưa cấp quyền"))
                            .foregroundColor(vm.notifStatus == .authorized ? .green : .orange)
                            .font(.caption.bold())
                        Button("Thử báo noti ngay") {
                            NotificationManager.shared.requestPermission()
                            NotificationManager.shared.systemNotificationsEnabled = true
                            NotificationManager.shared.postMeetingNotification(
                                title: "GODA Chat — Thông báo thử nghiệm",
                                body: "Bạn sẽ nhận thông báo ra màn hình máy Mac giống như có tin nhắn mới!"
                            )
                            app.showToast("Đã gửi thông báo thử nghiệm ra góc màn hình máy Mac")
                        }
                        .controlSize(.mini)
                    }
                    Divider()
                    Toggle("Báo thông báo ra màn hình máy Mac (như có tin nhắn mới)", isOn: $app.config.enableSystemNotifications)
                        .font(.callout.weight(.semibold))
                        .onChange(of: app.config.enableSystemNotifications) { _, enabled in
                            NotificationManager.shared.systemNotificationsEnabled = enabled
                            if enabled { NotificationManager.shared.requestPermission() }
                            app.saveConfig()
                        }
                    Text("Khi tắt, app chỉ hiển thị dòng thông báo gọn bên trong ứng dụng và không bật banner ngoài màn hình macOS.")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Toggle("Đẩy cả sự kiện GODA MiT & Bot họp ra thông báo máy Mac", isOn: $app.config.mirrorAppAlertsToSystemNotif)
                        .disabled(!app.config.enableSystemNotifications)
                        .onChange(of: app.config.mirrorAppAlertsToSystemNotif) { _, _ in app.saveConfig() }
                    Text("Tự động báo ra máy khi: sắp đến giờ họp, Bot vừa vào phòng họp, tự dừng ghi âm, hoặc AI vừa viết xong biên bản (bên cạnh dòng thông báo trên app).")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Divider()
                    Toggle("Hiện nội dung tin nhắn xem trước", isOn: $app.config.showNotificationPreviewGlobally)
                        .disabled(!app.config.enableSystemNotifications)
                        .onChange(of: app.config.showNotificationPreviewGlobally) { _, _ in app.saveConfig() }
                    Toggle("Âm báo", isOn: $app.config.notificationSoundEnabled)
                        .disabled(!app.config.enableSystemNotifications)
                        .onChange(of: app.config.notificationSoundEnabled) { _, val in
                            NotificationManager.shared.defaultSoundEnabled = val
                            app.saveConfig()
                        }
                    Divider()
                    HStack {
                        Text("Tự đóng biểu ngữ thông báo")
                        Spacer()
                        Picker("", selection: $app.config.notificationAutoDismissSeconds) {
                            Text("3 giây").tag(3)
                            Text("5 giây (khuyên dùng)").tag(5)
                            Text("8 giây").tag(8)
                            Text("12 giây").tag(12)
                            Text("Theo macOS").tag(0)
                        }
                        .labelsHidden()
                        .frame(width: 170)
                        .onChange(of: app.config.notificationAutoDismissSeconds) { _, val in
                            NotificationManager.shared.defaultAutoDismissSeconds = val
                            app.saveConfig()
                        }
                        Button("Xóa noti đang treo") {
                            NotificationManager.shared.clearAllDeliveredNotifications()
                            app.showToast("Đã đóng toàn bộ thông báo macOS đang hiển thị")
                        }
                        .controlSize(.small)
                    }
                    Text("Nếu macOS đang đặt kiểu 'Cảnh báo' (giữ mãi trên màn hình), tùy chọn trên sẽ tự gỡ banner đúng giờ. Bạn cũng có thể chuyển sang 'Biểu ngữ' trong Cài đặt hệ thống › Thông báo.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(8)
            }

            GroupBox("Hộp thông báo cục bộ") {
                HStack {
                    Text("Đang lưu \(app.notifications.count) thông báo trên máy này.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Đánh dấu đã đọc") { app.markAllNotificationsRead() }.controlSize(.small)
                }
                .padding(8)
            }
        }
    }

    private var focusSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Không làm phiền") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Bật Không làm phiền ngay bây giờ", isOn: $app.config.manualDoNotDisturb)
                        .onChange(of: app.config.manualDoNotDisturb) { _, _ in app.saveConfig() }
                    Text("Số tin chưa đọc trên thanh bên và Dock vẫn cập nhật; chỉ tạm tắt banner & âm báo.")
                        .font(.caption2).foregroundColor(.secondary)
                }
                .padding(8)
            }

            GroupBox("Lịch không làm phiền tự động") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Tự bật theo lịch", isOn: $app.config.enableFocusQuietHours)
                        .onChange(of: app.config.enableFocusQuietHours) { _, _ in app.saveConfig() }
                    HStack(spacing: 6) {
                        Text("Ngày:").font(.caption)
                        let dayPairs: [(Int, String)] = [(2, "T2"), (3, "T3"), (4, "T4"), (5, "T5"), (6, "T6"), (7, "T7"), (1, "CN")]
                        ForEach(dayPairs, id: \.0) { code, label in
                            let on = app.config.focusDays.contains(code)
                            Button(label) {
                                if on {
                                    app.config.focusDays.removeAll { $0 == code }
                                } else {
                                    app.config.focusDays.append(code)
                                }
                                app.saveConfig()
                            }
                            .buttonStyle(.plain)
                            .font(.caption.bold())
                            .foregroundColor(on ? .white : .secondary)
                            .frame(width: 30, height: 26)
                            .background(on ? Color(hex: "#1E40AF") : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    HStack(spacing: 24) {
                        Stepper("Từ \(String(format: "%02d:00", app.config.focusStartHour))", value: $app.config.focusStartHour, in: 0...23)
                            .onChange(of: app.config.focusStartHour) { _, _ in app.saveConfig() }
                        Stepper("Đến \(String(format: "%02d:00", app.config.focusEndHour))", value: $app.config.focusEndHour, in: 0...23)
                            .onChange(of: app.config.focusEndHour) { _, _ in app.saveConfig() }
                    }
                }
                .padding(8)
                .disabled(!app.config.enableFocusQuietHours && false)
            }
        }
    }

    private var shortcutsSection: some View {
        GroupBox {
            VStack(spacing: 0) {
                shortcutRow("Bảng lệnh nhanh", "⌘ K")
                Divider()
                shortcutRow("Chuyển nhanh tài khoản 1 → 9", "⌘ 1 – ⌘ 9")
                Divider()
                shortcutRow("Mở trung tâm GODA AI", "⇧ ⌘ B")
                Divider()
                shortcutRow("Tóm tắt riêng tài khoản đang mở", "⇧ ⌘ S")
                Divider()
                shortcutRow("Mở / đóng hộp thông báo chung", "⇧ ⌘ I")
                Divider()
                shortcutRow("Bật / tắt Split View (2 tài khoản)", "⌘ D")
                Divider()
                shortcutRow("Ẩn / hiện thanh địa chỉ URL", "⌘ L")
                Divider()
                shortcutRow("Tải lại trang đang xem", "⌘ R")
                Divider()
                shortcutRow("Thêm tài khoản mới", "⌘ N")
            }
            .padding(.horizontal, 8)
        }
    }

    private func shortcutRow(_ title: String, _ key: String) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            Text(key)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.vertical, 8)
    }

    private var lockSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Khóa GODA Chat bằng Touch ID / mật khẩu máy", isOn: $app.config.enableTouchIDLock)
                        .onChange(of: app.config.enableTouchIDLock) { _, _ in app.saveConfig() }
                    Toggle("Tự khóa khi máy ngủ hoặc khóa màn hình", isOn: $app.config.lockOnScreenSleep)
                        .onChange(of: app.config.lockOnScreenSleep) { _, _ in app.saveConfig() }
                    Toggle("Ẩn nội dung thông báo khi đang khóa", isOn: $app.config.hidePreviewWhenLocked)
                        .onChange(of: app.config.hidePreviewWhenLocked) { _, _ in app.saveConfig() }
                }
                .padding(8)
            }
            Text("Khóa app là màn che bảo mật giao diện. Hãy bật FileVault của macOS để mã hóa ổ đĩa khi mất máy.")
                .font(.caption).foregroundColor(.secondary)
        }
    }

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Đồng bộ Google Drive (Tự động nhận Drive trên máy — 0 bước cấu hình)") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Lưu toàn bộ cài đặt (không gồm API key), lịch sử GODA AI và toàn bộ biên bản GODA MiT (kèm file Word `.docx` mở thẳng trên Google Docs).")
                        .font(.caption).foregroundColor(.secondary)

                    if !googleSync.detectedDriveFolders.isEmpty {
                        ForEach(googleSync.detectedDriveFolders, id: \.path) { folder in
                            HStack {
                                Image(systemName: "externaldrive.fill.badge.icloud").foregroundColor(Color(hex: "#1E40AF"))
                                Text(folder.lastPathComponent).font(.caption.bold())
                                Text("(\(folder.deletingLastPathComponent().lastPathComponent))").font(.caption2).foregroundColor(.secondary).lineLimit(1)
                                Spacer()
                                Button(app.config.googleDriveFolderPath == folder.path ? "Đang chọn" : "Chọn") {
                                    app.config.googleDriveFolderPath = folder.path
                                    app.saveConfig()
                                    app.showToast("Đã chọn thư mục đồng bộ: \(folder.path)")
                                }
                                .controlSize(.small)
                            }
                        }
                    }

                    HStack {
                        TextField("Đường dẫn thư mục Google Drive / iCloud", text: $app.config.googleDriveFolderPath)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: app.config.googleDriveFolderPath) { _, _ in app.saveConfig() }
                        Button("Chọn thư mục…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.begin { resp in
                                if resp == .OK, let u = panel.url {
                                    app.config.googleDriveFolderPath = u.path
                                    app.saveConfig()
                                }
                            }
                        }
                        .controlSize(.small)
                    }

                    HStack {
                        Button("Đồng bộ lên Drive ngay") {
                            let path = app.config.googleDriveFolderPath.isEmpty
                                ? (googleSync.detectedDriveFolders.first?.path ?? "")
                                : app.config.googleDriveFolderPath
                            guard !path.isEmpty else {
                                app.showToast("Hãy chọn thư mục Google Drive / iCloud trước")
                                return
                            }
                            app.config.googleDriveFolderPath = path
                            let res = googleSync.syncToFolder(baseFolder: URL(fileURLWithPath: path), config: app.config)
                            if res.ok { app.config.lastCloudSyncAt = Date(); app.saveConfig() }
                            app.showToast(res.message)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: "#1E40AF"))
                        .controlSize(.small)

                        Button("Khôi phục từ Drive") {
                            let path = app.config.googleDriveFolderPath
                            guard !path.isEmpty else { app.showToast("Chưa chọn thư mục đồng bộ"); return }
                            let res = googleSync.restoreFromFolder(baseFolder: URL(fileURLWithPath: path))
                            if let cfg = res.config { app.config = cfg; app.saveConfig() }
                            app.digest.refreshReports()
                            app.showToast(res.message)
                        }
                        .controlSize(.small)
                    }

                    Text(googleSync.statusText).font(.caption2).foregroundColor(.secondary)
                }
                .padding(8)
            }

            GroupBox("Đăng nhập Google trực tiếp (OAuth 2.0 + PKCE → Google Drive API)") {
                VStack(alignment: .leading, spacing: 8) {
                    if googleSync.isSignedInWithOAuth {
                        HStack {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                            Text("Đã đăng nhập: **\(googleSync.connectedName)** (\(googleSync.connectedEmail))")
                                .font(.caption)
                            Spacer()
                            Button("Upload backup") {
                                Task {
                                    let res = await googleSync.uploadBackupToGoogleDriveAPI(config: app.config)
                                    app.showToast(res.message)
                                }
                            }
                            .controlSize(.small)
                            Button("Đăng xuất") { googleSync.signOutGoogle() }.controlSize(.small)
                        }
                    } else {
                        Text("Tùy chọn khi máy chưa cài Google Drive Desktop: nhập Google OAuth Client ID (loại Desktop app từ Google Cloud Console, lưu an toàn trong Keychain).")
                            .font(.caption2).foregroundColor(.secondary)
                        HStack {
                            TextField("xxxx.apps.googleusercontent.com", text: $vm.googleClientIDInput)
                                .textFieldStyle(.roundedBorder)
                            Button("Đăng nhập Google") {
                                googleSync.signInWithGoogle(clientID: vm.googleClientIDInput.isEmpty ? googleSync.savedClientID() : vm.googleClientIDInput)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(hex: "#1E40AF"))
                            .controlSize(.small)
                        }
                    }
                }
                .padding(8)
            }

            GroupBox("Sao lưu thủ công JSON") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("File JSON chỉ chứa danh sách tài khoản, lịch GODA AI và cài đặt chung — KHÔNG chứa API key hay cookie đăng nhập.")
                        .font(.caption).foregroundColor(.secondary)
                    HStack {
                        Button("Xuất cấu hình JSON…") { app.exportConfigJSON() }
                        Button("Nhập từ JSON…") { app.importConfigJSON() }
                        Spacer()
                        Button("Đặt lại mặc định…") { app.resetDefaultsKeepAccounts() }
                    }
                }
                .padding(8)
            }

            if OwnerAccess.isOwner {
                GroupBox("Tích hợp GODA OPS (Riêng chủ sở hữu)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Chỉ hiển thị trên máy có cờ owner local — không xuất hiện ở bản gửi bạn bè.")
                            .font(.caption).foregroundColor(.secondary)
                        TextField("URL máy chủ nội bộ (https://...)", text: $app.config.aiSettings.godaOpsBaseURL)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: app.config.aiSettings.godaOpsBaseURL) { _, _ in app.saveConfig() }
                        HStack {
                            SecureField("Ingest Token (Keychain: \(KeychainStore.maskedPreview(.godaOpsToken)))", text: $vm.godaOpsTokenInput)
                                .textFieldStyle(.roundedBorder)
                            Button("Lưu Token") {
                                _ = KeychainStore.save(vm.godaOpsTokenInput, for: .godaOpsToken)
                                vm.godaOpsTokenInput = ""
                                app.showToast("Đã lưu GODA OPS Token vào Keychain")
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(8)
                }
            }
        }
        .onAppear {
            googleSync.scanLocalDriveFolders()
            if vm.googleClientIDInput.isEmpty {
                vm.googleClientIDInput = googleSync.savedClientID()
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 3) {
                    Text("GODA Chat").font(.title3.bold())
                    Text("Phiên bản \(updater.currentVersion) (\(updater.currentBuild))")
                        .font(.caption).foregroundColor(.secondary)
                    Text("Một sản phẩm thuộc hệ sinh thái GODA ONE • www.goda.media")
                        .font(.caption2).foregroundColor(.secondary)
                }
                Spacer()
                Button("GODA ONE (goda.media)") {
                    updater.openReleasesPage()
                }
                .controlSize(.small)
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 12))

            updateCard
        }
    }

    private func keyRow(label: String, keyType: KeychainKey, input: Binding<String>, model: Binding<String>) -> some View {
        let isSaved = vm.keyHasValue[keyType] ?? !KeychainStore.load(keyType).isEmpty
        let preview = vm.keychainPreviews[keyType] ?? KeychainStore.maskedPreview(keyType)
        let isTesting = vm.providerTesting.contains(keyType)
        let models = Array(Set((vm.availableModels[keyType] ?? AIEngine.defaultModels(for: keyType)) + [model.wrappedValue])).filter { !$0.isEmpty }.sorted()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isSaved ? Color.green : Color.secondary.opacity(0.35))
                        .frame(width: 7, height: 7)
                    Text(label).font(.caption.bold())
                }
                .frame(width: 140, alignment: .leading)

                SecureField(isSaved ? "Đã lưu: \(preview)" : "Dán API key vào đây…", text: input)
                    .textFieldStyle(.roundedBorder)

                Picker("", selection: model) {
                    ForEach(models, id: \.self) { m in
                        Text(m).tag(m)
                    }
                }
                .labelsHidden()
                .frame(width: 210)
                .onChange(of: model.wrappedValue) { _, _ in app.saveConfig() }

                Button("Lưu") {
                    guard !input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        app.showToast("Hãy dán API key trước khi bấm Lưu")
                        return
                    }
                    if KeychainStore.save(input.wrappedValue, for: keyType) {
                        input.wrappedValue = ""
                        vm.refreshKeychainCache()
                        app.showToast("Đã lưu key \(label) vào macOS Keychain")
                        Task { await testProviderKey(keyType, modelBinding: model) }
                    }
                }
                .controlSize(.small)

                Button {
                    Task { await testProviderKey(keyType, modelBinding: model) }
                } label: {
                    if isTesting {
                        ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
                    } else {
                        Text("Kiểm tra")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!isSaved || isTesting)

                if isSaved {
                    Button("Xóa") {
                        _ = KeychainStore.delete(keyType)
                        vm.providerStatus.removeValue(forKey: keyType)
                        vm.refreshKeychainCache()
                        app.showToast("Đã xóa key \(label)")
                    }
                    .controlSize(.small)
                }
            }

            if let st = vm.providerStatus[keyType] {
                HStack(spacing: 5) {
                    Image(systemName: st.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.caption2)
                        .foregroundColor(st.ok ? .green : .red)
                    Text(st.text)
                        .font(.caption2)
                        .foregroundColor(st.ok ? .green : .red)
                }
                .padding(.leading, 148)
            } else if isSaved {
                Text("Đã lưu trong Keychain (\(preview)) — bấm \"Kiểm tra\" để xác thực & tải danh sách model.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.leading, 148)
            }
            Divider().opacity(0.5)
        }
    }

    private var licenseSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Trạng thái bản quyền") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(license.status.isProUnlocked ? GodaTheme.navy : Color.orange.opacity(0.16))
                                .frame(width: 44, height: 44)
                            Image(systemName: license.status.isProUnlocked ? "crown.fill" : "clock.badge.exclamationmark")
                                .font(.system(size: 19))
                                .foregroundColor(license.status.isProUnlocked ? GodaTheme.goldHighlight : .orange)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(license.status.badgeText)
                                .font(.headline)
                            switch license.status {
                            case .ownerLifetime:
                                Text("Phiên bản Founder / Owner — mở khóa toàn bộ tính năng vĩnh viễn.")
                                    .font(.caption).foregroundColor(.secondary)
                            case .proActive(let name, let plan, let exp):
                                Text("Cấp cho: \(name) • Gói: \(plan.uppercased()) • Hạn: \(exp)")
                                    .font(.caption).foregroundColor(.secondary)
                            case .trialActive(let left, let total):
                                Text("Đang dùng thử miễn phí (\(left)/\(total) ngày còn lại). Bắt đầu: \(license.trialStartDate.formatted(date: .abbreviated, time: .omitted)).")
                                    .font(.caption).foregroundColor(.secondary)
                            case .trialExpired(let total):
                                Text("Đã hết \(total) ngày dùng thử. Nhập key Pro hoặc nâng cấp tại GODA ONE.")
                                    .font(.caption).foregroundColor(.red)
                            case .invalidKey(let msg):
                                Text(msg).font(.caption).foregroundColor(.red)
                            }
                        }
                        Spacer()
                        Button("Nâng cấp Pro") {
                            license.openUpgradePage()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(GodaTheme.royalBlue)
                        .controlSize(.small)
                    }

                    if !LicenseManager.enforcePaywall {
                        Text("Chế độ Preview mềm: bộ đếm dùng thử & xác thực key Ed25519 đã hoạt động, chưa khóa cứng tính năng cho tới khi bạn bật `enforcePaywall = true`.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(8)
            }

            GroupBox("Kích hoạt mã bản quyền (License Key Pro)") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Dán mã bắt đầu bằng `GODA-PRO-...` (xác thực chữ ký số Ed25519 ngoại tuyến 100%, lưu an toàn trong macOS Keychain).")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack {
                        TextField("GODA-PRO-...", text: $vm.licenseKeyInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Kích hoạt") {
                            let res = license.activate(key: vm.licenseKeyInput)
                            vm.licenseFeedback = res.message
                            if res.ok { vm.licenseKeyInput = "" }
                            app.showToast(res.message)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(GodaTheme.goldBronze)
                        .controlSize(.small)
                    }

                    if let fb = vm.licenseFeedback ?? license.lastError {
                        Text(fb)
                            .font(.caption2)
                            .foregroundColor(fb.contains("Đã kích hoạt") ? .green : .red)
                    }

                    if !OwnerAccess.isOwner && license.savedPayload != nil {
                        Button("Gỡ key khỏi máy này", role: .destructive) {
                            license.removeLicenseKey()
                            vm.licenseFeedback = "Đã gỡ mã bản quyền."
                        }
                        .controlSize(.small)
                    }
                }
                .padding(8)
            }

            GroupBox("Cấu hình gói dùng thử (GODA ONE)") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• Số ngày dùng thử mặc định: **\(LicenseManager.defaultTrialDays) ngày** (đổi trong `LicenseManager.defaultTrialDays`).")
                    Text("• Mốc bắt đầu dùng thử lưu trong **macOS Keychain** (xóa `config.json` không reset được).")
                    Text("• Chữ ký số **Ed25519** đảm bảo không ai tự tạo được key giả; công cụ cấp key chỉ chạy trên máy bạn (`~/.config/goda-chat/license_ed25519.priv`).")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(8)
            }
        }
    }

    private func testProviderKey(_ keyType: KeychainKey, modelBinding: Binding<String>) async {
        vm.providerTesting.insert(keyType)
        defer { vm.providerTesting.remove(keyType) }
        let res = await AIEngine.testAPIKeyAndListModels(keyType: keyType, openAIBaseURL: app.config.aiSettings.openAIBaseURL)
        vm.providerStatus[keyType] = (res.ok, res.message)
        if res.ok && !res.models.isEmpty {
            vm.availableModels[keyType] = res.models
            if !res.models.contains(modelBinding.wrappedValue), let first = res.models.first {
                modelBinding.wrappedValue = first
                app.saveConfig()
            }
        }
        app.showToast(res.message)
    }
}
