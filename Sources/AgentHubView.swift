import AppKit
import SwiftUI

// MARK: - Ask GODA (⌘J) — Local RAG Chat over Messages, Emails & GODA MiT Meetings

@MainActor
final class AskGodaViewModel: ObservableObject {
    @Published var question: String = ""
    @Published var allowCloud: Bool = false
    @Published var isAsking: Bool = false
    @Published var messages: [ChatTurn] = []

    struct ChatTurn: Identifiable {
        let id = UUID()
        let isUser: Bool
        let text: String
        let engineUsed: String
        let citations: [AIEngine.RAGCitation]
    }

    func ask(_ text: String, settings: AISettings) async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAsking else { return }
        question = ""
        messages.append(ChatTurn(isUser: true, text: q, engineUsed: "", citations: []))
        isAsking = true
        defer { isAsking = false }

        let res = await AIEngine.answerQuestionWithRAG(question: q, settings: settings, allowCloud: allowCloud)
        messages.append(ChatTurn(isUser: false, text: res.answer, engineUsed: res.engineUsed, citations: res.citations))
    }
}

struct AskGodaView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = AskGodaViewModel()

    private let starterPrompts = [
        "Ai đang chờ mình gửi file hoặc phản hồi?",
        "Các deadline quan trọng tuần này là gì?",
        "Tổng hợp các quyết định đã chốt trong các buổi họp gần đây",
        "Có báo giá hoặc yêu cầu gấp nào chưa xử lý không?",
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.title3)
                    .foregroundColor(GodaTheme.gold)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ask GODA — Hỏi đáp toàn bộ dữ liệu trên máy")
                        .font(.headline)
                        .foregroundColor(GodaTheme.navy)
                    Text("Tìm & tổng hợp xuyên suốt Zalo, FPT Chat, Messenger, Outlook và biên bản GODA MiT")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Toggle(isOn: $vm.allowCloud) {
                    Text(vm.allowCloud ? "Cloud OK" : "Chỉ Local")
                        .font(.caption2.bold())
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                Button("Đóng") { dismiss() }
                    .controlSize(.small)
            }
            .padding(14)
            .background(GodaTheme.goldTint.opacity(0.6))

            Divider()

            // Messages feed
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if vm.messages.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Gợi ý câu hỏi nhanh:")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                            ForEach(starterPrompts, id: \.self) { prompt in
                                Button {
                                    Task { await vm.ask(prompt, settings: app.config.aiSettings) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "sparkle")
                                            .font(.caption)
                                            .foregroundColor(GodaTheme.goldBronze)
                                        Text(prompt)
                                            .font(.system(size: 13))
                                            .foregroundColor(.primary)
                                        Spacer()
                                        Image(systemName: "arrow.up.right")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 12)
                    } else {
                        ForEach(vm.messages) { turn in
                            VStack(alignment: turn.isUser ? .trailing : .leading, spacing: 6) {
                                Text(turn.isUser ? "Bạn" : "Ask GODA • \(turn.engineUsed)")
                                    .font(.caption2.bold())
                                    .foregroundColor(turn.isUser ? GodaTheme.royalBlue : GodaTheme.goldText)

                                Text(turn.text)
                                    .font(.system(size: 13))
                                    .textSelection(.enabled)
                                    .padding(10)
                                    .background(
                                        turn.isUser ? Color(hex: "#EFF6FF") : Color(NSColor.controlBackgroundColor),
                                        in: RoundedRectangle(cornerRadius: 12)
                                    )

                                if !turn.citations.isEmpty {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Nguồn trích dẫn (bấm để mở gốc):")
                                            .font(.caption2.bold())
                                            .foregroundColor(.secondary)
                                        ForEach(Array(turn.citations.prefix(6).enumerated()), id: \.element.id) { idx, c in
                                            Button {
                                                openCitation(c)
                                            } label: {
                                                HStack(spacing: 6) {
                                                    Text("[\(idx + 1)]")
                                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                                        .foregroundColor(c.kind == .meeting ? GodaTheme.goldBronze : GodaTheme.royalBlue)
                                                    Image(systemName: c.kind == .meeting ? "waveform.and.doc" : "bubble.left.fill")
                                                        .font(.caption2)
                                                        .foregroundColor(c.kind == .meeting ? GodaTheme.goldBronze : GodaTheme.royalBlue)
                                                    Text(c.title)
                                                        .font(.caption2.bold())
                                                        .foregroundColor(.primary)
                                                        .lineLimit(1)
                                                    Text("— \(c.snippet)")
                                                        .font(.caption2)
                                                        .foregroundColor(.secondary)
                                                        .lineLimit(1)
                                                    Spacer()
                                                    Image(systemName: "arrow.up.right.square")
                                                        .font(.caption2)
                                                        .foregroundColor(.secondary)
                                                }
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 5)
                                                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: turn.isUser ? .trailing : .leading)
                        }
                    }

                    if vm.isAsking {
                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.65)
                            Text("Đang tìm trong SQLite & tổng hợp câu trả lời…")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(16)
            }

            Divider()

            // Input bar
            HStack(spacing: 8) {
                TextField("Hỏi bất cứ điều gì về tin nhắn, email hoặc cuộc họp…", text: $vm.question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        Task { await vm.ask(vm.question, settings: app.config.aiSettings) }
                    }
                Button {
                    Task { await vm.ask(vm.question, settings: app.config.aiSettings) }
                } label: {
                    Label("Hỏi", systemImage: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(GodaTheme.royalBlue)
                .disabled(vm.isAsking || vm.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12)
        }
        .frame(width: 720, height: 560)
    }

    private func openCitation(_ c: AIEngine.RAGCitation) {
        if let mid = c.meetingID {
            app.pendingOpenMeetingID = mid
            app.activeScreen = .meetings
            dismiss()
            return
        }
        if let accID = c.accountID {
            app.selectAccount(accID)
            if let acc = app.config.accounts.first(where: { $0.id == accID }), let thread = c.threadTitle, !thread.isEmpty {
                Task {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    let ok = await app.pool.session(for: acc).openThreadByTitle(thread)
                    if !ok {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(thread, forType: .string)
                    }
                }
            }
            dismiss()
        }
    }
}

// MARK: - Unified Triage & Follow-up Tracker (⌘⇧U)

@MainActor
final class TriageHubViewModel: ObservableObject {
    @Published var tab: Int = 0 // 0 = Cần rep, 1 = Chờ họ rep (Follow-ups), 2 = Gần đây
    @Published var recentMessages: [CapturedMessage] = []
    @Published var memory: WorkMemoryProfile = WorkMemoryProfile()
    @Published var workOnly: Bool = true
    @Published var newFollowUpTitle: String = ""
    @Published var newFollowUpThread: String = ""
    @Published var newFollowUpHours: Int = 24

    func reload(workOnlyDefault: Bool? = nil) {
        if let wo = workOnlyDefault { workOnly = wo }
        memory = DatabaseStore.shared.loadWorkMemory()
        recentMessages = DatabaseStore.shared.fetchRecentMessages(limit: 180)
            .map { AIEngine.repairMisattributedSidebarPreview($0) }
    }

    func dismissMessage(_ msg: CapturedMessage, app: AppState) {
        let key = "msg:\(msg.id)"
        if !memory.dismissedActionKeys.contains(key) {
            memory.dismissedActionKeys.append(key)
            if memory.dismissedActionKeys.count > 400 {
                memory.dismissedActionKeys.removeFirst(memory.dismissedActionKeys.count - 400)
            }
        }
        if !msg.threadTitle.isEmpty {
            let count = (memory.mutedThreads[msg.threadTitle] ?? 0) + 1
            memory.mutedThreads[msg.threadTitle] = count
        }
        DatabaseStore.shared.saveWorkMemory(memory)
        app.showToast("Đã bỏ qua tin này — GODA AI sẽ giảm ưu tiên dạng tin tương tự")
    }

    func markThreadPersonal(_ msg: CapturedMessage, app: AppState) {
        guard !msg.threadTitle.isEmpty else { return }
        WorkIntelligenceEngine.markThreadAsPersonal(accountName: msg.accountName, threadTitle: msg.threadTitle, in: &memory)
        DatabaseStore.shared.saveWorkMemory(memory)
        app.showToast("Đã đánh dấu \"\(msg.threadTitle)\" là Cá nhân — loại khỏi Hộp thư công việc!")
    }
}

struct UnifiedTriageView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = TriageHubViewModel()

    private var fontScale: CGFloat {
        CGFloat(min(1.25, max(0.95, app.config.dashboardFontScale)))
    }

    private func fs(_ base: CGFloat) -> CGFloat {
        round(base * fontScale * 10) / 10
    }

    private func filteredTriageItems(onlyNeedsReply: Bool) -> [(CapturedMessage, String)] {
        let accountsByID = Dictionary(uniqueKeysWithValues: app.config.accounts.map { ($0.id, $0) })
        let dismissed = Set(vm.memory.dismissedActionKeys)
        let completed = Set(vm.memory.completedActionKeys)
        let mutedLower = Set(vm.memory.mutedThreads.filter { $0.value >= 2 }.keys.map { $0.lowercased() })

        var seenFingerprints: Set<String> = []
        var out: [(CapturedMessage, String)] = []

        for msg in vm.recentMessages {
            // Skip AI chat assistants (ChatGPT/Gemini/Claude) from reply inbox
            if WorkIntelligenceEngine.isAIChatMessage(msg, accountsByID: accountsByID) { continue }
            let key = "msg:\(msg.id)"
            if dismissed.contains(key) || completed.contains(key) { continue }
            if onlyNeedsReply && mutedLower.contains(msg.threadTitle.lowercased()) { continue }

            // Respect Work-Only classification (excludes family, personal & FPT second-hand marketplace groups!)
            if vm.workOnly {
                let workCls = WorkIntelligenceEngine.classifyWorkVsPersonal(
                    message: msg,
                    account: accountsByID[msg.accountID],
                    memory: vm.memory
                )
                if !workCls.isWork { continue }
            }

            let cls = AIEngine.classifyNeedsReply(content: msg.content, title: msg.threadTitle, isMe: msg.isMe)
            if onlyNeedsReply && !cls.needsReply { continue }

            // Deduplicate identical repaired content
            let fp = "\(msg.accountID.uuidString)|\(msg.threadTitle.lowercased())|\(msg.content.prefix(80).lowercased())"
            if seenFingerprints.contains(fp) { continue }
            seenFingerprints.insert(fp)
            out.append((msg, cls.reason))
        }
        return out
    }

    var body: some View {
        let needsReplyCount = filteredTriageItems(onlyNeedsReply: true).count
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "tray.full.fill")
                    .font(.system(size: fs(20), weight: .semibold))
                    .foregroundColor(GodaTheme.royalBlue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hộp thư cần xử lý & Theo dõi phản hồi")
                        .font(.system(size: fs(17), weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Text("Tự lọc tin công việc có câu hỏi / gấp / duyệt từ mọi tài khoản & loại bỏ thông báo CC, tin cá nhân")
                        .font(.system(size: fs(11.5)))
                        .foregroundColor(.secondary)
                }
                Spacer()

                Toggle("Chỉ Công việc", isOn: $vm.workOnly)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: fs(11.5), weight: .semibold))

                Picker("", selection: $vm.tab) {
                    Text("Cần rep (\(needsReplyCount))").tag(0)
                    Text("Chờ họ rep (\(app.waitingFollowUpsCount))").tag(1)
                    Text("Gần đây").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 340)

                Button("Đóng") { dismiss() }
                    .controlSize(.regular)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.6))

            Divider()

            if vm.tab == 1 {
                followUpTab
            } else {
                messagesTriageTab(onlyNeedsReply: vm.tab == 0)
            }
        }
        .frame(minWidth: 960, idealWidth: 1020, minHeight: 650, idealHeight: 700)
        .onAppear {
            vm.reload(workOnlyDefault: app.config.dashboardWorkOnlyFilter)
        }
    }

    private func messagesTriageTab(onlyNeedsReply: Bool) -> some View {
        let items = filteredTriageItems(onlyNeedsReply: onlyNeedsReply)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 34))
                            .foregroundColor(.green.opacity(0.8))
                        Text(onlyNeedsReply
                             ? "Tuyệt vời! Chưa phát hiện tin công việc nào cần phản hồi gấp."
                             : "Chưa có tin nhắn công việc nào gần đây.")
                            .font(.system(size: fs(14), weight: .semibold))
                            .foregroundColor(GodaTheme.navy)
                        Text("Các thông báo CC, nhóm mua bán và tin cá nhân đã được tự động tách gọn.")
                            .font(.system(size: fs(12)))
                            .foregroundColor(.secondary)
                    }
                    .padding(44)
                    .frame(maxWidth: .infinity)
                } else {
                    ForEach(items, id: \.0.id) { msg, reason in
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 7) {
                                    Text(msg.accountName)
                                        .font(.system(size: fs(12), weight: .bold))
                                        .foregroundColor(GodaTheme.royalBlue)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(Color(hex: "#EFF6FF"), in: Capsule())
                                    Text(msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle)
                                        .font(.system(size: fs(13.5), weight: .bold))
                                        .foregroundColor(GodaTheme.navy)
                                        .lineLimit(1)
                                    Text(reason)
                                        .font(.system(size: fs(10.5), weight: .semibold))
                                        .foregroundColor(reason == "Chỉ để biết" || reason == "Thông báo / CC" ? .secondary : .white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2.5)
                                        .background(
                                            reason == "Chỉ để biết" || reason == "Thông báo / CC"
                                                ? Color.secondary.opacity(0.15)
                                                : (reason == "Gấp" || reason == "Khẩn" || reason == "Deadline" ? Color.red : GodaTheme.goldBronze),
                                            in: Capsule()
                                        )
                                    Spacer(minLength: 4)
                                    Text(formatDue(msg.capturedAt))
                                        .font(.system(size: fs(10.5), design: .monospaced))
                                        .foregroundColor(.secondary)
                                }

                                Text("\(msg.sender): \(msg.content.replacingOccurrences(of: "\n", with: " "))")
                                    .font(.system(size: fs(13.5)))
                                    .foregroundColor(.primary.opacity(0.92))
                                    .lineSpacing(3)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            VStack(alignment: .trailing, spacing: 7) {
                                HStack(spacing: 6) {
                                    Button {
                                        app.selectAccount(msg.accountID)
                                        if let acc = app.config.accounts.first(where: { $0.id == msg.accountID }), !msg.threadTitle.isEmpty {
                                            Task {
                                                try? await Task.sleep(nanoseconds: 250_000_000)
                                                _ = await app.pool.session(for: acc).openThreadByTitle(msg.threadTitle)
                                            }
                                        }
                                        dismiss()
                                    } label: {
                                        Label("Mở chat", systemImage: "arrow.up.right.square")
                                            .font(.system(size: fs(11.5), weight: .semibold))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(GodaTheme.royalBlue)
                                    .controlSize(.small)

                                    Button {
                                        vm.dismissMessage(msg, app: app)
                                    } label: {
                                        Label("Bỏ qua", systemImage: "xmark")
                                            .font(.system(size: fs(11.5), weight: .medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .help("Bỏ qua gợi ý này (AI tự nhớ để bớt gợi ý dạng tin không cần thiết)")
                                }

                                HStack(spacing: 6) {
                                    Button("Nhắc 24h") {
                                        app.addFollowUp(
                                            title: "Follow-up: \(msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle)",
                                            accountID: msg.accountID,
                                            accountName: msg.accountName,
                                            threadTitle: msg.threadTitle,
                                            note: String(msg.content.prefix(160)),
                                            inHours: 24
                                        )
                                        app.showToast("Đã thêm vào danh sách 'Chờ họ rep' (nhắc sau 24h)")
                                    }
                                    .controlSize(.small)

                                    Button("Reminders") {
                                        Task {
                                            let res = await RemindersBridge.pushReminder(
                                                title: "[\(msg.accountName)] \(msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle)",
                                                notes: msg.content
                                            )
                                            app.showToast(res.message)
                                        }
                                    }
                                    .controlSize(.small)

                                    if !msg.threadTitle.isEmpty {
                                        Button("Cá nhân") {
                                            vm.markThreadPersonal(msg, app: app)
                                        }
                                        .font(.system(size: fs(10.5)))
                                        .buttonStyle(.plain)
                                        .foregroundColor(.secondary)
                                        .help("Đánh dấu nhóm/luồng này là Cá nhân để không hiện trong Hộp thư công việc nữa")
                                    }
                                }
                            }
                        }
                        .padding(14)
                        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
                        .shadow(color: Color(hex: "#132248").opacity(0.03), radius: 5, y: 1)
                    }
                }
            }
            .padding(18)
        }
        .background(Color(hex: "#F8FAFC"))
    }

    private var followUpTab: some View {
        VStack(spacing: 0) {
            // Quick-add bar
            HStack(spacing: 8) {
                TextField("Nội dung cần theo dõi (vd: Khách A chưa duyệt báo giá)…", text: $vm.newFollowUpTitle)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                TextField("Tên nhóm/khách", text: $vm.newFollowUpThread)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .controlSize(.small)
                Picker("", selection: $vm.newFollowUpHours) {
                    Text("2h").tag(2)
                    Text("6h").tag(6)
                    Text("24h").tag(24)
                    Text("48h").tag(48)
                    Text("72h").tag(72)
                }
                .labelsHidden()
                .frame(width: 68)
                .controlSize(.small)
                Button("Thêm nhắc") {
                    let t = vm.newFollowUpTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return }
                    app.addFollowUp(
                        title: t,
                        accountID: app.activeAccount?.id,
                        accountName: app.activeAccount?.name ?? "GODA Chat",
                        threadTitle: vm.newFollowUpThread,
                        note: "",
                        inHours: vm.newFollowUpHours
                    )
                    vm.newFollowUpTitle = ""
                    vm.newFollowUpThread = ""
                }
                .buttonStyle(.borderedProminent)
                .tint(GodaTheme.goldBronze)
                .controlSize(.small)
            }
            .padding(12)
            .background(GodaTheme.goldTint.opacity(0.45))

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if app.followUps.isEmpty {
                        Text("Chưa có mục 'Chờ họ rep' nào. Bấm 'Nhắc 24h' trên bất kỳ tin nhắn hoặc việc cần làm nào để GODA Chat nhắc bạn tự động.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(32)
                            .frame(maxWidth: .infinity)
                    } else {
                        ForEach(app.followUps) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.status == .done ? "checkmark.circle.fill" : (item.isOverdue ? "bell.badge.fill" : "clock.fill"))
                                    .foregroundColor(item.status == .done ? .green : (item.isOverdue ? .red : GodaTheme.goldBronze))
                                    .font(.title3)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .strikethrough(item.status == .done)
                                        if item.isOverdue {
                                            Text("ĐẾN HẠN")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(Color.red, in: Capsule())
                                        }
                                    }
                                    Text("\(item.accountName)\(item.threadTitle.isEmpty ? "" : " • \(item.threadTitle)") • Hạn: \(formatDue(item.dueAt))")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    if !item.note.isEmpty {
                                        Text(item.note)
                                            .font(.caption2)
                                            .foregroundColor(.primary.opacity(0.75))
                                            .lineLimit(2)
                                    }
                                }
                                Spacer()
                                HStack(spacing: 5) {
                                    if item.status == .waiting {
                                        Button("Nháp nhắc") {
                                            Task {
                                                let draft = await AIEngine.draftFollowUpInUserTone(
                                                    topic: item.title,
                                                    recipientName: item.threadTitle.isEmpty ? item.accountName : item.threadTitle,
                                                    lastContext: item.note,
                                                    settings: app.config.aiSettings,
                                                    allowCloud: app.config.aiSettings.allowFallbackToCloud
                                                )
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(draft.draft, forType: .string)
                                                if let accID = item.accountID,
                                                   let acc = app.config.accounts.first(where: { $0.id == accID }) {
                                                    app.selectAccount(accID)
                                                    app.pool.session(for: acc).insertQuickReply(draft.draft)
                                                }
                                                app.showToast("Đã soạn & copy nháp đúng giọng bạn (\(draft.engineUsed))!")
                                            }
                                        }
                                        .controlSize(.mini)
                                        Button("+24h") {
                                            app.snoozeFollowUp(item.id, hours: 24)
                                        }
                                        .controlSize(.mini)
                                        Button("Xong") {
                                            app.markFollowUpDone(item.id)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.green)
                                        .controlSize(.mini)
                                    }
                                    Button {
                                        app.deleteFollowUp(item.id)
                                    } label: {
                                        Image(systemName: "trash").font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundColor(.secondary)
                                }
                            }
                            .padding(11)
                            .background(Color(NSColor.controlBackgroundColor).opacity(item.isOverdue ? 0.9 : 0.55), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(item.isOverdue ? Color.red.opacity(0.4) : Color.clear))
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private func formatDue(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm"
        return f.string(from: d)
    }
}
