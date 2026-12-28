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
    @Published var tab: Int = 0 // 0 = Cần rep, 1 = Chờ họ rep (Follow-ups), 2 = Tất cả
    @Published var recentMessages: [CapturedMessage] = []
    @Published var newFollowUpTitle: String = ""
    @Published var newFollowUpThread: String = ""
    @Published var newFollowUpHours: Int = 24

    func reload() {
        recentMessages = DatabaseStore.shared.fetchRecentMessages(limit: 120)
    }
}

struct UnifiedTriageView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = TriageHubViewModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "tray.full.fill")
                    .font(.title3)
                    .foregroundColor(GodaTheme.royalBlue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Hộp thư cần xử lý & Theo dõi phản hồi")
                        .font(.headline)
                        .foregroundColor(GodaTheme.navy)
                    Text("Gom tin có câu hỏi/gấp/deadline từ mọi tài khoản & nhắc tự động nếu quá hạn chưa rep")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Picker("", selection: $vm.tab) {
                    Text("Cần rep").tag(0)
                    Text("Chờ họ rep (\(app.waitingFollowUpsCount))").tag(1)
                    Text("Gần đây").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 300)

                Button("Đóng") { dismiss() }
                    .controlSize(.small)
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.6))

            Divider()

            if vm.tab == 1 {
                followUpTab
            } else {
                messagesTriageTab(onlyNeedsReply: vm.tab == 0)
            }
        }
        .frame(width: 780, height: 560)
        .onAppear {
            vm.reload()
        }
    }

    private func messagesTriageTab(onlyNeedsReply: Bool) -> some View {
        let items = vm.recentMessages.compactMap { msg -> (CapturedMessage, String)? in
            let cls = AIEngine.classifyNeedsReply(content: msg.content, title: msg.threadTitle, isMe: msg.isMe)
            if onlyNeedsReply && !cls.needsReply { return nil }
            return (msg, cls.reason)
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if items.isEmpty {
                    Text(onlyNeedsReply
                         ? "Tuyệt vời! Chưa phát hiện tin nhắn/email nào cần phản hồi gấp trong dữ liệu đã lưu."
                         : "Chưa có tin nhắn đã lưu. Hãy mở Zalo / FPT Chat / Outlook để app tự động quét nền.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(32)
                        .frame(maxWidth: .infinity)
                } else {
                    ForEach(items, id: \.0.id) { msg, reason in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(msg.accountName)
                                        .font(.caption2.bold())
                                        .foregroundColor(GodaTheme.royalBlue)
                                    Text("• \(msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle)")
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                    Text(reason)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(reason == "Chỉ để biết" || reason == "Thông báo / CC" ? .secondary : .white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            reason == "Chỉ để biết" || reason == "Thông báo / CC"
                                                ? Color.secondary.opacity(0.15)
                                                : (reason == "Gấp" || reason == "Khẩn" || reason == "Deadline" ? Color.red : GodaTheme.goldBronze),
                                            in: Capsule()
                                        )
                                }
                                Text("\(msg.sender): \(msg.content.replacingOccurrences(of: "\n", with: " "))")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.primary.opacity(0.9))
                                    .lineLimit(2)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 5) {
                                Button("Mở chat") {
                                    app.selectAccount(msg.accountID)
                                    if let acc = app.config.accounts.first(where: { $0.id == msg.accountID }), !msg.threadTitle.isEmpty {
                                        Task {
                                            try? await Task.sleep(nanoseconds: 250_000_000)
                                            _ = await app.pool.session(for: acc).openThreadByTitle(msg.threadTitle)
                                        }
                                    }
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(GodaTheme.royalBlue)
                                .controlSize(.mini)

                                HStack(spacing: 4) {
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
                                    .controlSize(.mini)

                                    Button("Reminders") {
                                        Task {
                                            let res = await RemindersBridge.pushReminder(
                                                title: "[\(msg.accountName)] \(msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle)",
                                                notes: msg.content
                                            )
                                            app.showToast(res.message)
                                        }
                                    }
                                    .controlSize(.mini)
                                }
                            }
                        }
                        .padding(11)
                        .background(Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(14)
        }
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
