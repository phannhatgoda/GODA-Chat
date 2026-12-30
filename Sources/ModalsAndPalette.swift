import AppKit
import SwiftUI

final class AccountEditorModel: ObservableObject {
    @Published var selectedPresetID: String = "zalo"
    @Published var name: String = ""
    @Published var urlString: String = "https://chat.zalo.me"
    @Published var colorHex: String = "#0068FF"
    @Published var alwaysAwake: Bool = false
    @Published var autoSleepMinutes: Int = 25
    @Published var includeInDigest: Bool = true
    @Published var allowCloudAI: Bool = false
    @Published var preferredAIModeKey: String = "__DEFAULT__"
    @Published var reduceMotion: Bool = false
    @Published var hidePreview: Bool = false
    @Published var customCSS: String = ""
    @Published var customUserAgent: String = ""
}

struct AccountEditorSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let existing: ChatAccount?
    @StateObject private var vm = AccountEditorModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "Thêm tài khoản mới (Không giới hạn)" : "Chỉnh sửa tài khoản")
                .font(.title3.bold())

            if existing == nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ServiceCatalog.presets) { p in
                            Button {
                                vm.selectedPresetID = p.id
                                vm.name = p.name
                                vm.urlString = p.urlString
                                vm.colorHex = p.colorHex
                                vm.alwaysAwake = p.defaultAlwaysAwake
                            } label: {
                                VStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(Color(hex: p.colorHex))
                                        .frame(width: 36, height: 36)
                                        .overlay(Image(systemName: p.symbolName).foregroundColor(.white))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .stroke(vm.selectedPresetID == p.id ? Color.primary : Color.clear, lineWidth: 2)
                                        )
                                    Text(p.shortName).font(.caption2).foregroundColor(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Form {
                TextField("Tên hiển thị (vd: Zalo Khách VIP)", text: $vm.name)
                TextField("Địa chỉ URL", text: $vm.urlString)
                Toggle("Luôn thức (không tự ngủ tiết kiệm RAM)", isOn: $vm.alwaysAwake)
                if !vm.alwaysAwake {
                    Stepper("Tự ngủ sau \(vm.autoSleepMinutes) phút không mở", value: $vm.autoSleepMinutes, in: 5...180, step: 5)
                }
                Toggle("Tắt hiệu ứng chuyển động & blur (tiết kiệm RAM/GPU)", isOn: $vm.reduceMotion)
                Toggle("Gộp vào GODA AI & Watchlist", isOn: $vm.includeInDigest)
                Toggle("Cho phép gửi sang Cloud AI (mặc định TẮT = Chỉ Local)", isOn: $vm.allowCloudAI)
                Picker("Engine AI ưu tiên cho tài khoản này", selection: $vm.preferredAIModeKey) {
                    Text("Theo mặc định chung").tag("__DEFAULT__")
                    ForEach(AIProviderMode.allCases) { m in
                        Text(m.rawValue).tag(m.rawValue)
                    }
                }
                .onChange(of: vm.preferredAIModeKey) { _, val in
                    if let mode = AIProviderMode(rawValue: val), mode.isCloud {
                        vm.allowCloudAI = true
                    }
                }
                Toggle("Ẩn nội dung xem trước trong thông báo macOS", isOn: $vm.hidePreview)
                TextField("Custom User-Agent (tùy chọn)", text: $vm.customUserAgent)
                TextField("Custom CSS (tùy chọn)", text: $vm.customCSS)
            }
            .formStyle(.grouped)

            HStack {
                if let existing {
                    Button("Xóa tài khoản", role: .destructive) {
                        app.deleteAccount(existing.id)
                        dismiss()
                    }
                }
                Spacer()
                Button("Hủy") { dismiss() }
                Button(existing == nil ? "Thêm tài khoản" : "Lưu thay đổi") {
                    let preset = ServiceCatalog.preset(for: vm.selectedPresetID)
                    if var copy = existing {
                        copy.name = vm.name.isEmpty ? copy.name : vm.name
                        copy.urlString = vm.urlString
                        copy.colorHex = vm.colorHex
                        copy.alwaysAwake = vm.alwaysAwake
                        copy.autoSleepMinutes = vm.autoSleepMinutes
                        copy.includeInDigest = vm.includeInDigest
                        copy.allowCloudAI = vm.allowCloudAI
                        copy.preferredAIMode = vm.preferredAIModeKey == "__DEFAULT__" ? nil : AIProviderMode(rawValue: vm.preferredAIModeKey)
                        copy.reduceMotion = vm.reduceMotion
                        copy.hideNotificationPreview = vm.hidePreview
                        copy.customCSS = vm.customCSS
                        copy.customUserAgent = vm.customUserAgent
                        app.updateAccount(copy)
                    } else {
                        let newAcc = ChatAccount(
                            serviceID: vm.selectedPresetID,
                            name: vm.name.isEmpty ? (preset?.name ?? "Tài khoản") : vm.name,
                            urlString: vm.urlString,
                            adapter: preset?.adapter ?? .generic,
                            category: preset?.category ?? .custom,
                            colorHex: vm.colorHex,
                            symbolName: preset?.symbolName ?? "globe",
                            alwaysAwake: vm.alwaysAwake,
                            autoSleepMinutes: vm.autoSleepMinutes,
                            reduceMotion: vm.reduceMotion,
                            hideNotificationPreview: vm.hidePreview,
                            includeInDigest: vm.includeInDigest,
                            allowCloudAI: vm.allowCloudAI,
                            preferredAIMode: vm.preferredAIModeKey == "__DEFAULT__" ? nil : AIProviderMode(rawValue: vm.preferredAIModeKey),
                            customCSS: vm.customCSS,
                            customUserAgent: vm.customUserAgent
                        )
                        app.addAccount(newAcc)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
            }
        }
        .padding(18)
        .frame(width: 520, height: 520)
        .onAppear {
            if let e = existing {
                vm.selectedPresetID = e.serviceID
                vm.name = e.name
                vm.urlString = e.urlString
                vm.colorHex = e.colorHex
                vm.alwaysAwake = e.alwaysAwake
                vm.autoSleepMinutes = e.autoSleepMinutes
                vm.includeInDigest = e.includeInDigest
                vm.allowCloudAI = e.allowCloudAI
                vm.preferredAIModeKey = e.preferredAIMode?.rawValue ?? "__DEFAULT__"
                vm.reduceMotion = e.reduceMotion
                vm.hidePreview = e.hideNotificationPreview
                vm.customCSS = e.customCSS
                vm.customUserAgent = e.customUserAgent
            } else if let p = ServiceCatalog.preset(for: "zalo") {
                vm.name = p.name
                vm.urlString = p.urlString
                vm.colorHex = p.colorHex
            }
        }
    }
}

@MainActor
final class SearchTextModel: ObservableObject {
    @Published var text = ""
    @Published var matchedMessages: [CapturedMessage] = []
    @Published var matchedMeetings: [MeetingRecord] = []
    @Published var isSearching: Bool = false
    private var searchTask: Task<Void, Never>?

    func updateQuery(_ q: String) {
        searchTask?.cancel()
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            matchedMessages = []
            matchedMeetings = []
            isSearching = false
            return
        }
        isSearching = true
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            let results = await Task.detached(priority: .userInitiated) {
                (
                    DatabaseStore.shared.searchMessages(query: trimmed, limit: 12),
                    DatabaseStore.shared.searchMeetings(query: trimmed, limit: 8)
                )
            }.value
            guard !Task.isCancelled, let self else { return }
            self.matchedMessages = results.0
            self.matchedMeetings = results.1
            self.isSearching = false
        }
    }
}

struct CommandPaletteView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = SearchTextModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Tìm toàn văn tin nhắn, email, biên bản họp, tài khoản…", text: $vm.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .onChange(of: vm.text) { _, newVal in
                        vm.updateQuery(newVal)
                    }
                if vm.isSearching {
                    ProgressView().scaleEffect(0.55).frame(width: 16, height: 16)
                }
                Button("Esc") { dismiss() }.buttonStyle(.borderless).font(.caption).foregroundColor(.secondary)
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    let q = DatabaseStore.normalizeForSearch(vm.text)

                    if q.isEmpty {
                        // Keyboard shortcuts cheat-sheet pill bar (Superhuman speed!)
                        HStack(spacing: 6) {
                            shortcutChip("⌘1–9", "Tài khoản")
                            shortcutChip("⌘⇧A", "GODA AI")
                            shortcutChip("⌘⇧M", "GODA MiT")
                            shortcutChip("⌘⇧R", "Ghi/Dừng")
                            shortcutChip("⌘D", "Split View")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        Divider().padding(.vertical, 2)
                    }

                    // 1) Unified Global Search — GODA MiT Meetings
                    if !vm.matchedMeetings.isEmpty {
                        Text("Biên bản họp GODA MiT (\(vm.matchedMeetings.count))")
                            .font(.caption2.bold())
                            .foregroundColor(Color(hex: "#C9853E"))
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                        ForEach(vm.matchedMeetings) { m in
                            let snippet = Self.matchSnippet(in: [m.userNotes, m.minutesMarkdown, m.transcript].joined(separator: " "), query: vm.text)
                            paletteRow(
                                icon: "waveform.and.doc",
                                title: m.title,
                                subtitle: snippet.isEmpty ? m.template.rawValue : snippet,
                                tint: Color(hex: "#C9853E")
                            ) {
                                app.pendingOpenMeetingID = m.id
                                app.activeScreen = .meetings
                                dismiss()
                            }
                        }
                        Divider().padding(.vertical, 4)
                    }

                    // 2) Unified Global Search — Captured Messages & Emails (Zalo / FPT Chat / Messenger / Outlook)
                    if !vm.matchedMessages.isEmpty {
                        Text("Tin nhắn & Email (\(vm.matchedMessages.count))")
                            .font(.caption2.bold())
                            .foregroundColor(Color(hex: "#1E40AF"))
                            .padding(.horizontal, 10)
                            .padding(.top, 2)
                        ForEach(vm.matchedMessages) { msg in
                            let header = "\(msg.accountName) • \(msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle)"
                            let bodyPreview = "\(msg.sender): \(msg.content.replacingOccurrences(of: "\n", with: " "))"
                            paletteRow(
                                icon: msg.adapter == "outlook" || msg.adapter == "gmail" ? "envelope.fill" : "bubble.left.fill",
                                title: header,
                                subtitle: bodyPreview,
                                tint: Color(hex: "#1E40AF")
                            ) {
                                let threadTarget = msg.threadTitle
                                app.selectAccount(msg.accountID)
                                if let acc = app.config.accounts.first(where: { $0.id == msg.accountID }), !threadTarget.isEmpty {
                                    Task {
                                        try? await Task.sleep(nanoseconds: 250_000_000)
                                        let ok = await app.pool.session(for: acc).openThreadByTitle(threadTarget)
                                        if !ok {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(threadTarget, forType: .string)
                                        }
                                    }
                                }
                                dismiss()
                            }
                        }
                        Divider().padding(.vertical, 4)
                    }

                    if q.isEmpty || "goda ai tom tat".contains(q) {
                        paletteRow(icon: "sparkles.rectangle.stack.fill", title: "Ask GODA — Hỏi đáp toàn bộ dữ liệu local", subtitle: "⌘J", tint: Color(hex: "#F0B55C")) {
                            dismiss(); app.showAskGodaSheet = true
                        }
                        paletteRow(icon: "tray.full.fill", title: "Hộp thư cần xử lý & Theo dõi rep", subtitle: "⌘⇧U", tint: Color(hex: "#1E40AF")) {
                            dismiss(); app.showTriageSheet = true
                        }
                        paletteRow(icon: "sparkles", title: "Mở GODA AI & Tóm tắt ngay", subtitle: "⌘⇧A", tint: Color(hex: "#F0B55C")) {
                            app.activeScreen = .godaAI; dismiss()
                        }
                    }
                    if q.isEmpty || "goda mit ghi am bien ban hop".contains(q) {
                        paletteRow(icon: "waveform.and.mic", title: "Mở GODA MiT (Ghi âm & Biên bản AI)", subtitle: "⌘⇧M", tint: Color(hex: "#C9853E")) {
                            app.activeScreen = .meetings; dismiss()
                        }
                        paletteRow(icon: "record.circle.fill", title: "Bắt đầu / Dừng ghi âm cuộc họp ngay", subtitle: "⌘⇧R", tint: .red) {
                            dismiss()
                            app.activeScreen = .meetings
                            app.pendingToggleMeetingRecord = true
                        }
                    }
                    if q.isEmpty || "them tai khoan add".contains(q) {
                        paletteRow(icon: "plus.circle.fill", title: "Thêm tài khoản mới", subtitle: "⌘N", tint: Color(hex: "#1E40AF")) {
                            dismiss(); app.showAddAccountSheet = true
                        }
                    }
                    if q.isEmpty || "split view chia man".contains(q) {
                        paletteRow(icon: "rectangle.split.2x1", title: app.isSplitView ? "Tắt Split View" : "Bật Split View (2 tài khoản)", subtitle: "⌘D", tint: .secondary) {
                            app.toggleSplitView(); dismiss()
                        }
                    }
                    if q.isEmpty || "focus tap trung ngu tab dnd".contains(q) {
                        paletteRow(icon: "moon.stars.fill", title: app.config.manualDoNotDisturb ? "Tắt Chế độ tập trung" : "Bật Chế độ tập trung (Ngủ tab nền)", subtitle: "⌘⇧F", tint: Color(hex: "#1E40AF")) {
                            app.toggleFocusMode(); dismiss()
                        }
                    }
                    if q.isEmpty || "cai dat bao mat settings ai".contains(q) {
                        paletteRow(icon: "gearshape.fill", title: "Cài đặt & Bảo mật AI", subtitle: "", tint: .secondary) {
                            app.activeScreen = .settings; dismiss()
                        }
                    }

                    let matchedAccounts = app.config.accounts.filter {
                        q.isEmpty || DatabaseStore.normalizeForSearch($0.name).contains(q)
                    }
                    if !matchedAccounts.isEmpty {
                        Divider().padding(.vertical, 4)
                        Text("Tài khoản (\(matchedAccounts.count))").font(.caption2.bold()).foregroundColor(.secondary).padding(.horizontal, 10)
                        ForEach(Array(matchedAccounts.enumerated()), id: \.element.id) { idx, acc in
                            paletteRow(
                                icon: acc.symbolName,
                                title: "Chuyển sang \(acc.name)",
                                subtitle: idx < 9 ? "⌘\(idx + 1)" : "",
                                tint: Color(hex: acc.colorHex)
                            ) {
                                app.selectAccount(acc.id); dismiss()
                            }
                        }
                    }

                    if !q.isEmpty {
                        let matchedNotifs = app.notifications.filter {
                            DatabaseStore.normalizeForSearch($0.title + " " + $0.body).contains(q)
                        }.prefix(6)
                        if !matchedNotifs.isEmpty {
                            Divider().padding(.vertical, 4)
                            Text("Thông báo khớp").font(.caption2.bold()).foregroundColor(.secondary).padding(.horizontal, 10)
                            ForEach(Array(matchedNotifs)) { n in
                                paletteRow(icon: "bell.fill", title: n.accountName, subtitle: "\(n.title) — \(n.body)", tint: .blue) {
                                    app.selectAccount(n.accountID); dismiss()
                                }
                            }
                        }
                    }

                    if q.count >= 2 && !vm.isSearching && vm.matchedMessages.isEmpty && vm.matchedMeetings.isEmpty && matchedAccounts.isEmpty {
                        Text("Không tìm thấy tin nhắn, email hay biên bản họp nào khớp \"\(vm.text)\".")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .padding(8)
            }
        }
        .frame(width: 600, height: 470)
    }

    private func shortcutChip(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
    }

    private static func matchSnippet(in text: String, query: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return "" }
        let normFlat = DatabaseStore.normalizeForSearch(flat)
        let normQ = DatabaseStore.normalizeForSearch(query)
        guard !normQ.isEmpty, let range = normFlat.range(of: normQ) else {
            return String(flat.prefix(90))
        }
        let pos = normFlat.distance(from: normFlat.startIndex, to: range.lowerBound)
        let startOffset = max(0, pos - 28)
        let sIdx = flat.index(flat.startIndex, offsetBy: min(startOffset, flat.count))
        let eIdx = flat.index(sIdx, offsetBy: min(100, flat.distance(from: sIdx, to: flat.endIndex)))
        return (startOffset > 0 ? "…" : "") + String(flat[sIdx..<eIdx])
    }

    private func paletteRow(icon: String, title: String, subtitle: String = "", tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundColor(tint).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if !subtitle.isEmpty && !["⌘⇧A", "⌘⇧M", "⌘⇧R", "⌘N", "⌘D"].contains(subtitle) && !subtitle.hasPrefix("⌘") {
                        Text(subtitle).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if subtitle.hasPrefix("⌘") {
                    Text(subtitle)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct NotificationsDrawer: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm = SearchTextModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Hộp thông báo chung").font(.headline)
                Spacer()
                Button("Đã đọc hết") { app.markEverythingAllRead() }
                    .font(.caption.bold())
                    .foregroundColor(Color(hex: "#1E40AF"))
                    .buttonStyle(.borderless)
                    .help("Xóa toàn bộ thông báo & tự đánh dấu đã đọc hết các tài khoản")
                Button {
                    app.showNotificationsDrawer = false
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(12)

            HStack(spacing: 8) {
                Toggle("Báo noti ra máy Mac", isOn: $app.config.enableSystemNotifications)
                    .font(.caption2.bold())
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .onChange(of: app.config.enableSystemNotifications) { _, enabled in
                        NotificationManager.shared.systemNotificationsEnabled = enabled
                        if enabled { NotificationManager.shared.requestPermission() }
                        app.saveConfig()
                    }
                Spacer()
                if app.config.enableSystemNotifications {
                    Toggle("Cả GODA MiT", isOn: $app.config.mirrorAppAlertsToSystemNotif)
                        .font(.caption2)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .onChange(of: app.config.mirrorAppAlertsToSystemNotif) { _, _ in app.saveConfig() }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            TextField("Tìm không dấu (vd: hop, bao gia…)", text: $vm.text)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let q = DatabaseStore.normalizeForSearch(vm.text)
                    let list = app.notifications.filter {
                        q.isEmpty || ($0.accountName + " " + $0.title + " " + $0.body).folding(options: .diacriticInsensitive, locale: .current).lowercased().contains(q)
                    }
                    if list.isEmpty {
                        Text("Chưa có thông báo nào.").font(.caption).foregroundColor(.secondary).padding(20)
                    } else {
                        ForEach(list) { item in
                            Button {
                                app.selectAccount(item.accountID)
                                app.showNotificationsDrawer = false
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(item.accountName)
                                            .font(.caption2.bold())
                                            .foregroundColor(Color(hex: "#1E40AF"))
                                        Spacer()
                                        Text(item.receivedAt, style: .time).font(.caption2).foregroundColor(.secondary)
                                    }
                                    Text(item.title).font(.system(size: 12.5, weight: item.isRead ? .regular : .semibold)).lineLimit(1)
                                    if !item.body.isEmpty {
                                        Text(item.body).font(.caption).foregroundColor(.secondary).lineLimit(2)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(item.isRead ? Color.clear : Color(hex: "#1E40AF").opacity(0.05))
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
            }
        }
        .background(Color(NSColor.windowBackgroundColor))
    }
}

final class QuickReplyEditorModel: ObservableObject {
    @Published var newShortcut = ""
    @Published var newBody = ""
}

struct QuickRepliesPopover: View {
    @EnvironmentObject var app: AppState
    let targetAccount: ChatAccount
    @StateObject private var vm = QuickReplyEditorModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mẫu câu trả lời nhanh").font(.headline)
            Text("Bấm để dán thẳng vào khung chat của \(targetAccount.name).")
                .font(.caption)
                .foregroundColor(.secondary)

            ForEach(app.config.quickReplies) { sn in
                HStack {
                    Button {
                        app.pool.session(for: targetAccount).insertQuickReply(sn.body)
                        app.showQuickRepliesPopover = false
                        app.showToast("Đã chèn mẫu \(sn.shortcut)")
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(sn.shortcut) — \(sn.title)").font(.system(size: 12, weight: .semibold))
                            Text(sn.body).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        app.config.quickReplies.removeAll { $0.id == sn.id }
                        app.saveConfig()
                    } label: {
                        Image(systemName: "trash").font(.caption2).foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Divider()
            }

            HStack {
                TextField("/tat", text: $vm.newShortcut).frame(width: 68)
                TextField("Nội dung mẫu…", text: $vm.newBody)
                Button("Thêm") {
                    guard !vm.newBody.isEmpty else { return }
                    let sc = vm.newShortcut.isEmpty ? "/mau" : vm.newShortcut
                    app.config.quickReplies.append(QuickReplySnippet(shortcut: sc, title: sc, body: vm.newBody))
                    app.saveConfig()
                    vm.newShortcut = ""; vm.newBody = ""
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

struct DownloadsPopover: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tệp đã tải về").font(.headline)
            if app.downloads.isEmpty {
                Text("Chưa có tệp tải về trong phiên này.").font(.caption).foregroundColor(.secondary)
            } else {
                ForEach(app.downloads.prefix(12)) { d in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.fileName).font(.caption.bold()).lineLimit(1)
                            Text("\(d.accountName) • \(d.isFailed ? "Lỗi" : (d.finishedAt == nil ? "Đang tải…" : "Xong"))")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if d.finishedAt != nil && !d.isFailed {
                            Button("Mở") { NSWorkspace.shared.open(d.destinationURL) }.controlSize(.mini)
                            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([d.destinationURL]) }.controlSize(.mini)
                        }
                    }
                    Divider()
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}
