import AppKit
import SwiftUI

enum GodaAIWorkspaceTab: Int, CaseIterable, Identifiable {
    case dashboard = 0
    case briefing = 1
    case memory = 2

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .dashboard: return "Tổng quan & Điều hành"
        case .briefing: return "Bản tin chi tiết"
        case .memory: return "Trí nhớ AI"
        }
    }
    var icon: String {
        switch self {
        case .dashboard: return "chart.bar.doc.horizontal.fill"
        case .briefing: return "doc.richtext.fill"
        case .memory: return "brain.head.profile"
        }
    }
}

enum DashboardActionFilter: String, CaseIterable, Identifiable {
    case all = "Tất cả"
    case urgent = "Gấp"
    case meeting = "Họp MiT"
    case reply = "Chờ rep"

    var id: String { rawValue }
}

@MainActor
final class WorkDashboardViewModel: ObservableObject {
    @Published var memory: WorkMemoryProfile = WorkMemoryProfile()
    @Published var analytics: DashboardAnalytics?
    @Published var isLearning: Bool = false
    @Published var allowCloudLearning: Bool = false
    @Published var actionFilter: DashboardActionFilter = .all
    @Published var draftingActionID: String? = nil

    // Memory Studio draft fields
    @Published var roleDraft: String = ""
    @Published var newRuleText: String = ""
    @Published var newRuleKind: WorkRuleKind = .prioritize
    @Published var newProjectName: String = ""
    @Published var newProjectNextAction: String = ""

    func reload(app: AppState) {
        let loaded = DatabaseStore.shared.loadWorkMemory()
        memory = loaded
        if roleDraft.isEmpty && !loaded.userRoleSummary.isEmpty {
            roleDraft = loaded.userRoleSummary
        }
        recompute(app: app)
    }

    func recompute(app: AppState) {
        let messages = DatabaseStore.shared.fetchMessages(since: Date().addingTimeInterval(-14 * 86_400), limit: 900)
        let meetings = DatabaseStore.shared.fetchMeetings()
        let reports = app.digest.reports
        let followUps = app.followUps
        analytics = WorkIntelligenceEngine.computeDashboardAnalytics(
            messages: messages,
            meetings: meetings,
            reports: reports,
            followUps: followUps,
            accounts: app.config.accounts,
            memory: memory
        )
    }

    func runDeepLearning(app: AppState) async {
        guard !isLearning else { return }
        isLearning = true
        defer { isLearning = false }

        let messages = DatabaseStore.shared.fetchMessages(since: Date().addingTimeInterval(-14 * 86_400), limit: 600)
        let meetings = DatabaseStore.shared.fetchMeetings()
        let reports = app.digest.reports
        let res = await WorkIntelligenceEngine.refreshWorkMemoryWithAI(
            currentMemory: memory,
            messages: messages,
            meetings: meetings,
            reports: reports,
            settings: app.config.aiSettings,
            allowCloud: allowCloudLearning
        )
        memory = res.updated
        roleDraft = res.updated.userRoleSummary
        DatabaseStore.shared.saveWorkMemory(res.updated)
        recompute(app: app)
        app.showToast("GODA AI đã học sâu & cập nhật Dashboard (\(res.engineUsed))")
    }

    func completeAction(_ action: UnifiedActionCard, app: AppState) {
        WorkIntelligenceEngine.markActionCompleted(action: action, in: &memory)
        DatabaseStore.shared.saveWorkMemory(memory)
        if let fid = action.followUpID {
            app.markFollowUpDone(fid)
        }
        recompute(app: app)
        app.showToast("Đã hoàn thành & ghi nhớ ưu tiên cho AI!")
    }

    func dismissAction(_ action: UnifiedActionCard, app: AppState) {
        WorkIntelligenceEngine.markActionDismissed(action: action, in: &memory)
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
        app.showToast("Đã bỏ qua — AI sẽ giảm ưu tiên dạng tin tương tự")
    }

    func addFollowUpReminder(for action: UnifiedActionCard, hours: Int = 4, app: AppState) {
        app.addFollowUp(
            title: action.title,
            accountID: action.accountID,
            accountName: action.sourceBadge,
            threadTitle: action.threadTitle ?? "",
            note: action.detail,
            inHours: hours
        )
        recompute(app: app)
        app.showToast("Đã hẹn nhắc việc sau \(hours) giờ")
    }

    func openSource(for action: UnifiedActionCard, app: AppState) {
        if let mid = action.meetingID {
            app.pendingOpenMeetingID = mid
            app.activeScreen = .meetings
            return
        }
        if let accID = action.accountID {
            app.selectAccount(accID)
            if let acc = app.config.accounts.first(where: { $0.id == accID }),
               let thread = action.threadTitle, !thread.isEmpty {
                Task {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    let ok = await app.pool.session(for: acc).openThreadByTitle(thread)
                    if !ok {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(thread, forType: .string)
                        app.showToast("Đã copy tên nhóm \"\(thread)\" để bạn tìm nhanh")
                    }
                }
            }
        }
    }

    func openDecisionSource(_ d: DecisionCard, app: AppState) {
        if let mid = d.meetingID {
            app.pendingOpenMeetingID = mid
            app.activeScreen = .meetings
            return
        }
        if let accID = d.accountID {
            app.selectAccount(accID)
            if let acc = app.config.accounts.first(where: { $0.id == accID }),
               let thread = d.threadTitle, !thread.isEmpty {
                Task {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    _ = await app.pool.session(for: acc).openThreadByTitle(thread)
                }
            }
        } else {
            app.showAskGodaSheet = true
        }
    }

    func draftAndOpenReply(for action: UnifiedActionCard, app: AppState) async {
        guard let accID = action.accountID,
              let acc = app.config.accounts.first(where: { $0.id == accID }) else { return }
        draftingActionID = action.id
        defer { draftingActionID = nil }
        let res = await AIEngine.draftFollowUpInUserTone(
            topic: action.title,
            recipientName: action.threadTitle ?? acc.name,
            lastContext: action.detail,
            settings: app.config.aiSettings,
            allowCloud: acc.allowCloudAI || allowCloudLearning
        )
        let draft = res.draft
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(draft, forType: .string)
        app.selectAccount(accID)
        if let thread = action.threadTitle, !thread.isEmpty {
            try? await Task.sleep(nanoseconds: 250_000_000)
            _ = await app.pool.session(for: acc).openThreadByTitle(thread)
        }
        app.pool.session(for: acc).insertQuickReply(draft)
        app.showToast("Đã soạn & chèn câu trả lời vào \(acc.name) (đã copy sẵn)")
    }

    // MARK: - Memory Studio mutations

    func saveRole(app: AppState) {
        memory.userRoleSummary = roleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let todayKey = WorkIntelligenceEngine.isoDayKey()
        if !memory.daysTracked.contains(todayKey) { memory.daysTracked.append(todayKey) }
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
        app.showToast("Đã lưu hồ sơ công việc vào Trí nhớ AI")
    }

    func addRule(app: AppState) {
        let t = newRuleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        memory.learnedRules.insert(LearnedWorkRule(text: t, kind: newRuleKind, source: "Người dùng"), at: 0)
        newRuleText = ""
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
        app.showToast("Đã dạy thêm quy tắc mới cho GODA AI!")
    }

    func deleteRule(_ id: UUID, app: AppState) {
        memory.learnedRules.removeAll(where: { $0.id == id })
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
    }

    func addProject(app: AppState) {
        let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let proj = TrackedProject(
            name: name,
            status: .active,
            summary: "Dự án do bạn ghim theo dõi",
            nextAction: newProjectNextAction.trimmingCharacters(in: .whitespacesAndNewlines),
            mentionsCount: 1,
            lastSeenAt: Date(),
            isPinnedByUser: true
        )
        memory.projects.insert(proj, at: 0)
        newProjectName = ""
        newProjectNextAction = ""
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
        app.showToast("Đã thêm dự án \"\(name)\" vào Trí nhớ AI")
    }

    func cycleProjectStatus(_ project: TrackedProject, app: AppState) {
        let order: [ProjectHealthStatus] = [.urgent, .active, .waiting, .done]
        let nextIdx = ((order.firstIndex(of: project.status) ?? 0) + 1) % order.count
        let nextStatus = order[nextIdx]
        if let idx = memory.projects.firstIndex(where: { $0.id == project.id || DatabaseStore.normalizeForSearch($0.name) == DatabaseStore.normalizeForSearch(project.name) }) {
            memory.projects[idx].status = nextStatus
            memory.projects[idx].lastSeenAt = Date()
        } else {
            var copy = project
            copy.status = nextStatus
            copy.isPinnedByUser = true
            memory.projects.insert(copy, at: 0)
        }
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
    }

    func deleteProject(_ id: UUID, app: AppState) {
        memory.projects.removeAll(where: { $0.id == id })
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
    }
}

// MARK: - Executive Dashboard View (Tab 0)

struct WorkDashboardContentView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var vm: WorkDashboardViewModel
    let onOpenMemoryTab: () -> Void
    let onOpenBriefingTab: () -> Void

    private var greetingText: String {
        let hr = Calendar.current.component(.hour, from: Date())
        if hr < 12 { return "Chào buổi sáng — Bảng điều hành công việc" }
        if hr < 18 { return "Chào buổi chiều — Nhịp độ công việc hôm nay" }
        return "Chào buổi tối — Tổng kết & chuẩn bị ngày mai"
    }

    private var todayLabel: String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "vi_VN")
        fmt.dateFormat = "EEEE, dd/MM/yyyy"
        return fmt.string(from: Date()).capitalized
    }

    var body: some View {
        let data = vm.analytics
        VStack(alignment: .leading, spacing: 16) {
            heroCommandCard(data)

            if let data {
                kpiStrip(data)
                chartsRow(data)
                actionAndDecisionRow(data)
                peopleStrip(data)
            }
        }
        .padding(20)
    }

    // 1. Hero Command Card (GODA Navy -> Royal Blue + Champagne Gold)
    private func heroCommandCard(_ data: DashboardAnalytics?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(GodaTheme.gold)
                        Text(todayLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(GodaTheme.gold.opacity(0.92))
                        if let last = vm.memory.lastLearnedAt {
                            Text("• AI cập nhật \(shortTime(last))")
                                .font(.system(size: 10.5))
                                .foregroundColor(.white.opacity(0.72))
                        }
                    }
                    Text(greetingText)
                        .font(.system(size: 19, weight: .bold))
                        .foregroundColor(.white)
                }
                Spacer()
                HStack(spacing: 8) {
                    Toggle(isOn: $vm.allowCloudLearning) {
                        Text(vm.allowCloudLearning ? "Cloud OK" : "Local")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    Button {
                        Task { await vm.runDeepLearning(app: app) }
                    } label: {
                        HStack(spacing: 5) {
                            if vm.isLearning {
                                ProgressView().scaleEffect(0.55).frame(width: 12, height: 12)
                            } else {
                                Image(systemName: "brain.head.profile")
                            }
                            Text(vm.isLearning ? "Đang học…" : "AI Học sâu & Phân tích")
                                .font(.system(size: 12, weight: .bold))
                        }
                        .foregroundColor(GodaTheme.navy)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(GodaTheme.gold, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isLearning)
                }
            }

            Text(data?.executiveSummary ?? "Đang tổng hợp dữ liệu công việc từ các tài khoản chat, email và cuộc họp GODA MiT…")
                .font(.system(size: 13.5))
                .foregroundColor(.white.opacity(0.94))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                heroPillButton("Hỏi GODA (⌘J)", icon: "bubble.left.and.text.bubble.right.fill") {
                    app.showAskGodaSheet = true
                }
                heroPillButton("Hộp thư cần rep (⌘⇧U)", icon: "tray.full.fill") {
                    app.showTriageSheet = true
                }
                heroPillButton("Mở GODA MiT", icon: "waveform.and.mic") {
                    app.activeScreen = .meetings
                }
                if app.digest.selectedReport != nil {
                    heroPillButton("Xem bản tin gần nhất", icon: "doc.text.fill") {
                        onOpenBriefingTab()
                    }
                }
                Spacer()
                if let d = data {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(d.focusHealthScore >= 75 ? Color.green : (d.focusHealthScore >= 50 ? GodaTheme.gold : Color.red))
                            .frame(width: 8, height: 8)
                        Text("Nhịp độ công việc: \(d.focusHealthScore)/100")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.14), in: Capsule())
                }
            }
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [GodaTheme.navy, GodaTheme.royalBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(GodaTheme.gold.opacity(0.45), lineWidth: 1.2)
        )
    }

    private func heroPillButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10.5))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // 2. Four Executive KPI Cards
    private func kpiStrip(_ data: DashboardAnalytics) -> some View {
        HStack(spacing: 12) {
            kpiCard(
                title: "Việc cần làm hôm nay",
                value: "\(data.openActionsCount)",
                subtitle: data.urgentActionsCount > 0 ? "\(data.urgentActionsCount) việc ưu tiên cao • \(data.completedTodayCount) xong" : "\(data.completedTodayCount) việc đã xong hôm nay",
                icon: "checklist",
                accent: data.urgentActionsCount > 0 ? Color(hex: "#DC2626") : GodaTheme.royalBlue,
                onTap: { vm.actionFilter = data.urgentActionsCount > 0 ? .urgent : .all }
            )
            kpiCard(
                title: "Luồng chờ bạn trả lời",
                value: "\(data.needsReplyCount)",
                subtitle: "\(data.messagesToday) tin mới hôm nay • \(data.totalMessages7d) tin/7 ngày",
                icon: "arrowshape.turn.up.left.fill",
                accent: GodaTheme.goldBronze,
                onTap: { app.showTriageSheet = true }
            )
            kpiCard(
                title: "Cuộc họp GODA MiT",
                value: "\(data.meetings7dCount)",
                subtitle: "Trong 7 ngày qua • tự gộp đầu việc",
                icon: "waveform.and.doc",
                accent: Color(hex: "#0F766E"),
                onTap: { app.activeScreen = .meetings }
            )
            Button(action: onOpenMemoryTab) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(GodaTheme.royalBlue)
                        Text("Độ hiểu việc của AI")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(data.memoryMaturityScore)%")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundColor(GodaTheme.navy)
                        Text("• \(data.memoryDaysCount) ngày")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(GodaTheme.goldBronze)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.15))
                            Capsule()
                                .fill(LinearGradient(colors: [GodaTheme.royalBlue, GodaTheme.gold], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(8, geo.size.width * CGFloat(data.memoryMaturityScore) / 100.0))
                        }
                    }
                    .frame(height: 6)
                    Text("\(data.hotProjects.count) dự án • \(vm.memory.learnedRules.count) quy tắc đã học")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(GodaTheme.gold.opacity(0.35), lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, icon: String, accent: Color, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(accent)
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                Text(value)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundColor(GodaTheme.navy)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.14), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // 3. Visual Charts Row (7-Day Activity Stacked Bar + Channel Distribution)
    private func chartsRow(_ data: DashboardAnalytics) -> some View {
        HStack(alignment: .top, spacing: 14) {
            // Left: 7-Day Activity Chart
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Nhịp công việc 7 ngày qua", systemImage: "chart.bar.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Spacer()
                    HStack(spacing: 10) {
                        legendDot(color: GodaTheme.royalBlue, label: "Tin công việc")
                        legendDot(color: GodaTheme.goldBronze, label: "Cần phản hồi")
                        legendDot(color: Color(hex: "#0F766E"), label: "Họp")
                    }
                }

                let maxVal = max(1, data.dailySeries.map(\.totalMessages).max() ?? 1)
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(data.dailySeries) { pt in
                        VStack(spacing: 5) {
                            if pt.meetingsCount > 0 {
                                HStack(spacing: 2) {
                                    Circle().fill(Color(hex: "#0F766E")).frame(width: 5, height: 5)
                                    Text("\(pt.meetingsCount)")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(Color(hex: "#0F766E"))
                                }
                            } else {
                                Color.clear.frame(height: 12)
                            }

                            Text(pt.totalMessages > 0 ? "\(pt.totalMessages)" : "0")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(pt.totalMessages > 0 ? .primary : .secondary.opacity(0.5))

                            let totalH = max(4.0, CGFloat(pt.totalMessages) / CGFloat(maxVal) * 96.0)
                            let replyH = pt.totalMessages > 0
                                ? min(totalH, max(pt.needsReplyMessages > 0 ? 5.0 : 0.0, CGFloat(pt.needsReplyMessages) / CGFloat(maxVal) * 96.0))
                                : 0.0
                            let normalH = max(0, totalH - replyH)

                            VStack(spacing: 1) {
                                if replyH > 0 {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(GodaTheme.goldBronze)
                                        .frame(height: replyH)
                                }
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(pt.dayLabel == "Hôm nay" ? GodaTheme.royalBlue : GodaTheme.royalBlue.opacity(0.68))
                                    .frame(height: max(3, normalH))
                            }
                            .frame(maxWidth: 30)

                            Text(pt.dayLabel)
                                .font(.system(size: 10, weight: pt.dayLabel == "Hôm nay" ? .bold : .regular))
                                .foregroundColor(pt.dayLabel == "Hôm nay" ? GodaTheme.navy : .secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 152, alignment: .bottom)
                .padding(.top, 4)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))

            // Right: Channel Load Breakdown
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Phân bổ khối lượng theo Kênh", systemImage: "chart.pie.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Spacer()
                    Text("7 ngày")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if data.channelStats.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.title2)
                            .foregroundColor(.secondary.opacity(0.5))
                        Text("Mở các tài khoản chat/email hoặc bấm Tóm tắt để AI bắt đầu vẽ biểu đồ kênh.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 152)
                } else {
                    VStack(spacing: 8) {
                        ForEach(data.channelStats.prefix(5)) { ch in
                            Button {
                                if let accID = ch.accountID { app.selectAccount(accID) }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Circle().fill(Color(hex: ch.colorHex)).frame(width: 8, height: 8)
                                        Text(ch.accountName)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if ch.needsReplyCount > 0 {
                                            Text("\(ch.needsReplyCount) cần rep")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundColor(GodaTheme.goldBronze)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(GodaTheme.goldTint, in: Capsule())
                                        }
                                        Text("\(ch.messageCount) tin (\(Int(round(ch.sharePercent)))%)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.secondary.opacity(0.12))
                                            Capsule()
                                                .fill(Color(hex: ch.colorHex))
                                                .frame(width: max(6, geo.size.width * CGFloat(min(100, ch.sharePercent)) / 100.0))
                                        }
                                    }
                                    .frame(height: 6)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(minHeight: 152, alignment: .top)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: 10)).foregroundColor(.secondary)
        }
    }

    // 4. Next Best Actions + Decision Radar & Hot Projects
    private func actionAndDecisionRow(_ data: DashboardAnalytics) -> some View {
        let filteredActions = data.unifiedActions.filter { item in
            switch vm.actionFilter {
            case .all: return true
            case .urgent: return item.isUrgent || item.isOverdue
            case .meeting: return item.source == .meeting
            case .reply: return item.source == .message || item.source == .followUp
            }
        }

        return HStack(alignment: .top, spacing: 14) {
            // Left: Prioritized Action Queue
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Hành động ưu tiên hôm nay (\(filteredActions.count))", systemImage: "bolt.circle.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Spacer()
                }

                HStack(spacing: 6) {
                    ForEach(DashboardActionFilter.allCases) { f in
                        Button {
                            vm.actionFilter = f
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: 10.5, weight: vm.actionFilter == f ? .bold : .medium))
                                .foregroundColor(vm.actionFilter == f ? .white : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(vm.actionFilter == f ? GodaTheme.royalBlue : Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if filteredActions.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title2)
                            .foregroundColor(.green.opacity(0.8))
                        Text("Không còn đầu việc tồn đọng trong nhóm này!")
                            .font(.callout.bold())
                        Text("Bấm \"AI Học sâu & Phân tích\" hoặc chạy Tóm tắt để quét thêm tin nhắn mới.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    VStack(spacing: 8) {
                        ForEach(filteredActions.prefix(10)) { item in
                            actionCard(item)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))

            // Right: Decisions + Hot Projects
            VStack(alignment: .leading, spacing: 14) {
                // Decision Radar
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Cần ra quyết định & Gợi ý AI", systemImage: "scale.3d")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(GodaTheme.navy)
                        Spacer()
                        Text("\(data.decisions.count)")
                            .font(.caption2.bold())
                            .foregroundColor(GodaTheme.goldBronze)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(GodaTheme.goldTint, in: Capsule())
                    }

                    if data.decisions.isEmpty {
                        Text("Chưa thấy quyết định gấp nào. Bấm \"AI Học sâu & Phân tích\" để AI rà soát đề xuất duyệt/báo giá/rủi ro từ toàn bộ chat & biên bản họp.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(data.decisions.prefix(4)) { d in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(d.title)
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundColor(GodaTheme.navy)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                    Text(d.impact)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundColor(d.impact == "Cao" ? .red : GodaTheme.goldBronze)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((d.impact == "Cao" ? Color.red : GodaTheme.gold).opacity(0.14), in: Capsule())
                                }
                                if !d.context.isEmpty {
                                    Text(d.context)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                                if !d.recommendation.isEmpty {
                                    HStack(alignment: .top, spacing: 5) {
                                        Image(systemName: "lightbulb.fill")
                                            .font(.system(size: 10))
                                            .foregroundColor(GodaTheme.goldBronze)
                                            .padding(.top, 2)
                                        Text(d.recommendation)
                                            .font(.caption2.bold())
                                            .foregroundColor(GodaTheme.navy)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(GodaTheme.goldTint.opacity(0.8), in: RoundedRectangle(cornerRadius: 7))
                                }
                                HStack {
                                    if !d.sourceLabel.isEmpty {
                                        Text(d.sourceLabel).font(.system(size: 9.5)).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button("Xem ngữ cảnh ↗") {
                                        vm.openDecisionSource(d, app: app)
                                    }
                                    .font(.caption2.bold())
                                    .buttonStyle(.plain)
                                    .foregroundColor(GodaTheme.royalBlue)
                                }
                            }
                            .padding(10)
                            .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(GodaTheme.gold.opacity(0.45), lineWidth: 1))
                        }
                    }
                }
                .padding(14)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))

                // Hot Projects
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Dự án & Luồng việc đang nóng", systemImage: "flame.fill")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(GodaTheme.navy)
                        Spacer()
                        Button("Quản lý Trí nhớ →") { onOpenMemoryTab() }
                            .font(.caption2.bold())
                            .buttonStyle(.plain)
                            .foregroundColor(GodaTheme.royalBlue)
                    }

                    if data.hotProjects.isEmpty {
                        Text("AI sẽ tự tổng hợp các dự án & nhóm việc trọng tâm qua nhiều ngày bạn sử dụng.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(data.hotProjects.prefix(5)) { proj in
                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    vm.cycleProjectStatus(proj, app: app)
                                } label: {
                                    Text(proj.status.rawValue)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundColor(projectColor(proj.status))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(projectColor(proj.status).opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help("Bấm để đổi trạng thái dự án")

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(proj.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    if !proj.nextAction.isEmpty {
                                        Text("Tiếp theo: \(proj.nextAction)")
                                            .font(.caption2)
                                            .foregroundColor(GodaTheme.royalBlue)
                                            .lineLimit(1)
                                    } else if !proj.summary.isEmpty {
                                        Text(proj.summary)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text("\(proj.mentionsCount) lượt")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            .padding(8)
                            .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .padding(14)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func actionCard(_ item: UnifiedActionCard) -> some View {
        let dotColor: Color = item.isOverdue || item.isUrgent ? .red : (item.source == .meeting ? Color(hex: "#0F766E") : GodaTheme.goldBronze)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(item.source.rawValue)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(GodaTheme.royalBlue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(GodaTheme.royalBlue.opacity(0.12), in: Capsule())
                        Text(item.detail)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let due = item.dueLabel, !due.isEmpty {
                    Text(due)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(item.isOverdue ? .red : GodaTheme.goldBronze)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((item.isOverdue ? Color.red : GodaTheme.gold).opacity(0.14), in: Capsule())
                }
            }

            HStack(spacing: 6) {
                Button {
                    vm.completeAction(item, app: app)
                } label: {
                    Label("Xong", systemImage: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(.green)
                .controlSize(.mini)

                if item.accountID != nil || item.meetingID != nil {
                    Button {
                        vm.openSource(for: item, app: app)
                    } label: {
                        Label("Mở nguồn", systemImage: "arrow.up.right.square")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                if item.accountID != nil {
                    Button {
                        Task { await vm.draftAndOpenReply(for: item, app: app) }
                    } label: {
                        if vm.draftingActionID == item.id {
                            ProgressView().scaleEffect(0.45).frame(width: 12, height: 12)
                        } else {
                            Label("Gợi ý rep", systemImage: "sparkles")
                                .font(.system(size: 10.5))
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(GodaTheme.royalBlue)
                    .controlSize(.mini)
                }

                if item.followUpID == nil {
                    Button {
                        vm.addFollowUpReminder(for: item, hours: 4, app: app)
                    } label: {
                        Label("Nhắc 4h", systemImage: "clock")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Spacer()

                Button {
                    vm.dismissAction(item, app: app)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help("Bỏ qua (dạy AI giảm ưu tiên loại tin này)")
            }
            .padding(.leading, 16)
        }
        .padding(10)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(item.isOverdue ? Color.red.opacity(0.4) : Color.secondary.opacity(0.14), lineWidth: 1))
    }

    // 5. Key People Strip
    private func peopleStrip(_ data: DashboardAnalytics) -> some View {
        Group {
            if !data.topPeople.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Nhân sự & Đối tác tương tác chính (7 ngày)", systemImage: "person.2.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(data.topPeople.prefix(8)) { person in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(GodaTheme.royalBlue.opacity(0.15))
                                            .frame(width: 22, height: 22)
                                            .overlay(
                                                Text(String(person.name.prefix(1)).uppercased())
                                                    .font(.system(size: 10.5, weight: .bold))
                                                    .foregroundColor(GodaTheme.royalBlue)
                                            )
                                        Text(person.name)
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    Text(person.roleHint)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text("\(person.interactionCount) tin")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.secondary)
                                        if person.waitingOnMeCount > 0 {
                                            Text("\(person.waitingOnMeCount) chờ rep")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundColor(GodaTheme.goldBronze)
                                        }
                                    }
                                }
                                .padding(10)
                                .frame(width: 175, alignment: .leading)
                                .background(Color(NSColor.controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.14)))
                            }
                        }
                    }
                }
            }
        }
    }

    private func projectColor(_ st: ProjectHealthStatus) -> Color {
        switch st {
        case .urgent: return .red
        case .active: return GodaTheme.royalBlue
        case .waiting: return GodaTheme.goldBronze
        case .done: return .green
        }
    }

    private func shortTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm dd/MM"
        return f.string(from: d)
    }
}

// MARK: - Work Memory Studio View (Tab 2)

struct WorkMemoryStudioView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var vm: WorkDashboardViewModel

    var body: some View {
        let maturity = vm.analytics?.memoryMaturityScore ?? 10
        let days = vm.analytics?.memoryDaysCount ?? 1

        VStack(alignment: .leading, spacing: 16) {
            // Header + Maturity bar
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "brain.head.profile")
                        .font(.title2)
                        .foregroundColor(GodaTheme.goldBronze)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trí nhớ Công việc AI (Lưu 100% cục bộ trên máy)")
                            .font(.headline)
                            .foregroundColor(GodaTheme.navy)
                        Text("Càng dùng nhiều ngày, GODA AI càng hiểu vai trò, dự án, đối tác và quy tắc ưu tiên của bạn — tự động áp dụng vào mọi Bản tin, Biên bản họp & Hỏi đáp.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await vm.runDeepLearning(app: app) }
                    } label: {
                        Label(vm.isLearning ? "Đang học…" : "AI Học sâu ngay", systemImage: "sparkles")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                    .disabled(vm.isLearning)
                }

                HStack(spacing: 12) {
                    Text("Độ hiểu công việc: \(maturity)%")
                        .font(.caption.bold())
                        .foregroundColor(GodaTheme.navy)
                    ProgressView(value: Double(maturity), total: 100)
                        .tint(GodaTheme.goldBronze)
                    Text("\(days) ngày • \(vm.memory.totalLearnCycles) lần học")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .padding(14)
            .background(GodaTheme.goldTint.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(GodaTheme.gold.opacity(0.5)))

            // 1. User Role Summary
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("1. Vai trò & Ngữ cảnh công việc của bạn")
                        .font(.subheadline.bold())
                        .foregroundColor(GodaTheme.navy)
                    Spacer()
                    Button("Lưu vai trò") { vm.saveRole(app: app) }
                        .buttonStyle(.borderedProminent)
                        .tint(GodaTheme.royalBlue)
                        .controlSize(.small)
                }
                TextEditor(text: $vm.roleDraft)
                    .font(.system(size: 13))
                    .frame(height: 68)
                    .padding(6)
                    .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.22)))
                Text("Gợi ý: mô tả ngắn vị trí, nhóm phụ trách và việc ưu tiên nhất (vd: \"Quản lý dự án Agency, ưu tiên báo giá sự kiện, duyệt thiết kế, hợp đồng khách hàng & yêu cầu IT gấp\").")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

            // 2. Learned Rules
            VStack(alignment: .leading, spacing: 10) {
                Text("2. Quy tắc ưu tiên & lọc nhiễu AI đã học (\(vm.memory.learnedRules.count))")
                    .font(.subheadline.bold())
                    .foregroundColor(GodaTheme.navy)
                HStack(spacing: 8) {
                    Picker("", selection: $vm.newRuleKind) {
                        ForEach(WorkRuleKind.allCases) { k in Text(k.rawValue).tag(k) }
                    }
                    .labelsHidden()
                    .frame(width: 145)
                    .controlSize(.small)

                    TextField("Dạy AI quy tắc mới (vd: Tin từ nhóm YEP luôn ưu tiên cao…)", text: $vm.newRuleText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit { vm.addRule(app: app) }

                    Button("Thêm quy tắc") { vm.addRule(app: app) }
                        .buttonStyle(.borderedProminent)
                        .tint(GodaTheme.goldBronze)
                        .controlSize(.small)
                        .disabled(vm.newRuleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if vm.memory.learnedRules.isEmpty {
                    Text("Chưa có quy tắc nào. Khi bạn bấm \"Bỏ qua\" 2 lần trên một nhóm nhiễu hoặc tự thêm ở trên, AI sẽ ghi nhớ vĩnh viễn.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(vm.memory.learnedRules) { r in
                        HStack(spacing: 8) {
                            Text(r.kind.rawValue)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(r.kind == .prioritize ? .red : (r.kind == .deprioritize ? .secondary : GodaTheme.royalBlue))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                            Text(r.text)
                                .font(.system(size: 12.5))
                            Spacer()
                            Text(r.source)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Button {
                                vm.deleteRule(r.id, app: app)
                            } label: {
                                Image(systemName: "trash").font(.caption).foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(8)
                        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

            // 3. Tracked Projects
            VStack(alignment: .leading, spacing: 10) {
                Text("3. Dự án & Luồng việc AI đang theo dõi (\(vm.memory.projects.count))")
                    .font(.subheadline.bold())
                    .foregroundColor(GodaTheme.navy)
                HStack(spacing: 8) {
                    TextField("Tên dự án mới…", text: $vm.newProjectName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    TextField("Việc tiếp theo (tùy chọn)…", text: $vm.newProjectNextAction)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit { vm.addProject(app: app) }
                    Button("+ Thêm dự án") { vm.addProject(app: app) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(vm.newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(vm.memory.projects) { p in
                    HStack(spacing: 8) {
                        Button {
                            vm.cycleProjectStatus(p, app: app)
                        } label: {
                            Text(p.status.rawValue)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(GodaTheme.goldTint, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.system(size: 12.5, weight: .semibold))
                            if !p.summary.isEmpty {
                                Text(p.summary).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Button {
                            vm.deleteProject(p.id, app: app)
                        } label: {
                            Image(systemName: "trash").font(.caption).foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(8)
                    .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(20)
    }
}
