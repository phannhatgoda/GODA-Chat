import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

/// Groups an ordered list of visible widgets into True 2-Column Masonry Bands and Full-Width Bands.
/// Consecutive half-width (`span == 1`) widgets pack tightly into independent Left & Right vertical stacks
/// so a short card next to a tall card NEVER leaves a giant dead void underneath — widgets below flow
/// right up underneath it! Users can also drag-reorder, switch Left/Right column, toggle 1/2 ↔ 100%,
/// and drag-resize the column split width!
enum DashboardLayoutEngine {
    enum Band: Identifiable, Equatable {
        case full(DashboardWidgetID)
        case masonry(id: String, left: [DashboardWidgetID], right: [DashboardWidgetID])

        var id: String {
            switch self {
            case .full(let w): return "full:\(w.rawValue)"
            case .masonry(let id, _, _): return "masonry:\(id)"
            }
        }
    }

    static func buildBands(
        order: [DashboardWidgetID],
        hidden: Set<String>,
        spans: [String: Int],
        columns: [String: String]
    ) -> [Band] {
        let visible = order.filter { !hidden.contains($0.rawValue) }
        var bands: [Band] = []
        var leftBuf: [DashboardWidgetID] = []
        var rightBuf: [DashboardWidgetID] = []

        func flushMasonry() {
            guard !leftBuf.isEmpty || !rightBuf.isEmpty else { return }
            if leftBuf.count + rightBuf.count == 1 {
                let sole = leftBuf.first ?? rightBuf.first!
                bands.append(.full(sole))
            } else if leftBuf.isEmpty {
                // Auto-balance if user hid everything on one side so there's never an empty half!
                let half = max(1, rightBuf.count / 2)
                let movedLeft = Array(rightBuf.prefix(half))
                let stayRight = Array(rightBuf.dropFirst(half))
                let key = (movedLeft + stayRight).map(\.rawValue).joined(separator: "+")
                bands.append(.masonry(id: key, left: movedLeft, right: stayRight))
            } else if rightBuf.isEmpty {
                let half = max(1, leftBuf.count / 2)
                let stayLeft = Array(leftBuf.prefix(half))
                let movedRight = Array(leftBuf.dropFirst(half))
                let key = (stayLeft + movedRight).map(\.rawValue).joined(separator: "+")
                bands.append(.masonry(id: key, left: stayLeft, right: movedRight))
            } else {
                let key = (leftBuf + rightBuf).map(\.rawValue).joined(separator: "+")
                bands.append(.masonry(id: key, left: leftBuf, right: rightBuf))
            }
            leftBuf.removeAll()
            rightBuf.removeAll()
        }

        for wid in visible {
            let span = spans[wid.rawValue] ?? wid.defaultSpan
            if span >= 2 {
                flushMasonry()
                bands.append(.full(wid))
            } else {
                let col = columns[wid.rawValue] ?? wid.defaultColumn
                if col == "right" {
                    rightBuf.append(wid)
                } else {
                    leftBuf.append(wid)
                }
            }
        }
        flushMasonry()
        return bands
    }

    static func moveWidget(
        _ source: DashboardWidgetID,
        before target: DashboardWidgetID,
        in order: [DashboardWidgetID]
    ) -> [DashboardWidgetID] {
        guard source != target,
              let fromIdx = order.firstIndex(of: source),
              let toIdx = order.firstIndex(of: target) else { return order }
        var copy = order
        let moved = copy.remove(at: fromIdx)
        copy.insert(moved, at: toIdx)
        return copy
    }
}

@MainActor
final class WorkDashboardViewModel: ObservableObject {
    @Published var memory: WorkMemoryProfile = WorkMemoryProfile()
    @Published var analytics: DashboardAnalytics?
    @Published var isLearning: Bool = false
    @Published var isScanningAIChats: Bool = false
    @Published var runningAutomationID: UUID? = nil
    @Published var allowCloudLearning: Bool = false
    @Published var actionFilter: DashboardActionFilter = .all
    @Published var draftingActionID: String? = nil

    // Layout, Animation & Popover Controls
    @Published var chartProgress: CGFloat = 0.0
    @Published var isEditingLayout: Bool = false
    @Published var draggingWidget: DashboardWidgetID? = nil
    @Published var showProfilePopover: Bool = false
    @Published var showFilteredPersonalPopover: Bool = false
    @Published var showHiddenWidgetsPopover: Bool = false
    @Published var showAutomationEditor: Bool = false
    @Published var editingSchedule: DigestSchedule? = nil

    // Profile Quick-Edit Drafts
    @Published var honorificDraft: String = ""
    @Published var displayNameDraft: String = ""

    // Memory Studio draft fields
    @Published var roleDraft: String = ""
    @Published var newRuleText: String = ""
    @Published var newRuleKind: WorkRuleKind = .prioritize
    @Published var newProjectName: String = ""
    @Published var newProjectNextAction: String = ""

    // Adaptive Periodic Micro-Pulse Check-in State
    @Published var activePulseQuestion: PulseQuestion? = nil
    @Published var pulseSelectedOptionID: String? = nil
    @Published var pulseFreeText: String = ""
    @Published var pulseUsedVoice: Bool = false

    func refreshDuePulseQuestion(forceNext: Bool = false) {
        let days = max(1, analytics?.memoryDaysCount ?? memory.daysTracked.count)
        let q = UserProfileSurveyEngine.nextDuePulseQuestion(
            memory: memory,
            daysActive: days,
            forceNext: forceNext
        )
        activePulseQuestion = q
        pulseSelectedOptionID = nil
        pulseFreeText = ""
        pulseUsedVoice = false
    }

    func submitPulseAnswer(option: PulseQuestionOption?, freeText: String, viaVoice: Bool, app: AppState) {
        guard let q = activePulseQuestion else { return }
        let msg = UserProfileSurveyEngine.applyPulseAnswer(
            question: q,
            selectedOption: option,
            freeTextOrVoice: freeText,
            answeredViaVoice: viaVoice,
            userName: app.userGreetingName,
            to: &memory
        )
        DatabaseStore.shared.saveWorkMemory(memory)
        activePulseQuestion = nil
        pulseSelectedOptionID = nil
        pulseFreeText = ""
        pulseUsedVoice = false
        recompute(app: app)
        app.showToast(msg)
    }

    func snoozePulse(app: AppState) {
        UserProfileSurveyEngine.snoozePulse(in: &memory, days: 2)
        DatabaseStore.shared.saveWorkMemory(memory)
        activePulseQuestion = nil
        app.showToast("Đã hẹn lại câu hỏi hiểu sâu sau 2 ngày")
    }

    func skipPulse(app: AppState) {
        guard let q = activePulseQuestion else { return }
        UserProfileSurveyEngine.skipPulseQuestion(q.id, in: &memory)
        DatabaseStore.shared.saveWorkMemory(memory)
        activePulseQuestion = nil
        app.showToast("Đã bỏ qua câu hỏi này")
    }

    func reload(app: AppState) {
        let loaded = DatabaseStore.shared.loadWorkMemory()
        memory = loaded
        if roleDraft.isEmpty && !loaded.userRoleSummary.isEmpty {
            roleDraft = loaded.userRoleSummary
        }
        honorificDraft = app.config.userHonorific
        displayNameDraft = app.config.userDisplayName
        recompute(app: app)
        if activePulseQuestion == nil {
            refreshDuePulseQuestion(forceNext: false)
        }
    }

    func recompute(app: AppState) {
        let messages = DatabaseStore.shared.fetchMessages(since: Date().addingTimeInterval(-14 * 86_400), limit: 4500)
        let meetings = DatabaseStore.shared.fetchMeetings()
        let reports = app.digest.reports
        let followUps = app.followUps
        let computed = WorkIntelligenceEngine.computeDashboardAnalytics(
            messages: messages,
            meetings: meetings,
            reports: reports,
            followUps: followUps,
            accounts: app.config.accounts,
            memory: memory,
            workOnly: app.config.dashboardWorkOnlyFilter,
            includeAIChatsLearning: app.config.learnFromAIChatAccounts,
            userGreetingName: app.userGreetingName
        )
        analytics = computed

        // Quietly persist today's snapshot so daily habit deltas compound automatically!
        var memCopy = memory
        let prevSnapCount = memCopy.dailySnapshots.count
        let prevTodayCount = memCopy.dailySnapshots.last?.workMessagesCount ?? -1
        WorkIntelligenceEngine.recordDailySnapshot(analytics: computed, in: &memCopy)
        if memCopy.dailySnapshots.count != prevSnapCount || memCopy.dailySnapshots.last?.workMessagesCount != prevTodayCount {
            memory = memCopy
            DatabaseStore.shared.saveWorkMemory(memCopy)
        }
    }

    func runDeepLearning(app: AppState) async {
        guard !isLearning else { return }
        isLearning = true
        defer { isLearning = false }

        if app.config.learnFromAIChatAccounts {
            _ = await app.scanLoggedInAIChatAccounts()
        }

        let messages = DatabaseStore.shared.fetchMessages(since: Date().addingTimeInterval(-14 * 86_400), limit: 800)
        let meetings = DatabaseStore.shared.fetchMeetings()
        let reports = app.digest.reports
        let res = await WorkIntelligenceEngine.refreshWorkMemoryWithAI(
            currentMemory: memory,
            messages: messages,
            meetings: meetings,
            reports: reports,
            accounts: app.config.accounts,
            settings: app.config.aiSettings,
            allowCloud: allowCloudLearning,
            workOnly: app.config.dashboardWorkOnlyFilter,
            includeAIChatsLearning: app.config.learnFromAIChatAccounts,
            userGreetingName: app.userGreetingName
        )
        memory = res.updated
        roleDraft = res.updated.userRoleSummary
        DatabaseStore.shared.saveWorkMemory(res.updated)
        recompute(app: app)
        app.showToast("GODA AI đã học sâu & cập nhật Dashboard (\(res.engineUsed))")
    }

    func scanAIChatKnowledge(app: AppState) async {
        guard !isScanningAIChats else { return }
        isScanningAIChats = true
        defer { isScanningAIChats = false }
        let res = await app.scanLoggedInAIChatAccounts()
        recompute(app: app)
        if res.accountsScanned == 0 {
            app.showToast("Chưa có tài khoản ChatGPT / Gemini / Claude nào trong thanh bên — hãy bấm '+' để thêm!")
        } else if res.itemsCaptured == 0 {
            app.showToast("Đã kiểm tra \(res.accountsScanned) tài khoản AI — hãy đăng nhập & mở cuộc trò chuyện để GODA học sâu hơn")
        } else {
            app.showToast("Đã đọc \(res.itemsCaptured) nội dung từ \(res.accountsScanned) trợ lý AI (ChatGPT/Gemini/Claude)!")
        }
    }

    func markThreadPersonal(accountName: String, threadTitle: String, app: AppState) {
        WorkIntelligenceEngine.markThreadAsPersonal(accountName: accountName, threadTitle: threadTitle, in: &memory)
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
        app.showToast("Đã chuyển \"\(threadTitle)\" sang Cá nhân — loại khỏi phân tích công việc!")
    }

    func markThreadWork(accountName: String, threadTitle: String, app: AppState) {
        WorkIntelligenceEngine.markThreadAsWork(accountName: accountName, threadTitle: threadTitle, in: &memory)
        DatabaseStore.shared.saveWorkMemory(memory)
        recompute(app: app)
        app.showToast("Đã đưa \"\(threadTitle)\" vào dữ liệu Công việc!")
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

    func runAutomationNow(_ sch: DigestSchedule, app: AppState, onOpenBriefing: @escaping () -> Void) async {
        guard runningAutomationID == nil else { return }
        runningAutomationID = sch.id
        defer { runningAutomationID = nil }
        app.showToast("Đang chạy nhiệm vụ tự động: \(sch.name)…")
        let report = await app.digest.runAutomationTask(
            sch,
            accounts: app.config.accounts,
            watchedThreads: app.config.watchedThreads,
            pool: app.pool,
            aiSettings: app.config.aiSettings,
            userGreetingName: app.userGreetingName
        )
        if let idx = app.config.schedules.firstIndex(where: { $0.id == sch.id }) {
            app.config.schedules[idx].lastRunAt = Date()
            app.config.schedules[idx].lastStatusSummary = "Hoàn tất (\(report.messageCount) tin): \(String(report.headline.prefix(75)))"
            app.saveConfig()
        }
        recompute(app: app)
        app.showToast("Đã chạy xong \"\(sch.name)\" — bấm Xem để đọc kết quả!")
        onOpenBriefing()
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
        memory.learnedRules.insert(LearnedWorkRule(text: t, kind: newRuleKind, source: app.userGreetingName.isEmpty ? "Tự dạy" : app.userGreetingName), at: 0)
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
            summary: "Dự án được ghim theo dõi",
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

// MARK: - Drag-and-Drop Reorder Delegate

private struct DashboardWidgetDropDelegate: DropDelegate {
    let target: DashboardWidgetID
    @ObservedObject var vm: WorkDashboardViewModel
    let onMove: (DashboardWidgetID, DashboardWidgetID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = vm.draggingWidget, dragged != target else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            onMove(dragged, target)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        vm.draggingWidget = nil
        return true
    }
}

// MARK: - Animated Numeric Counter & Donut Arc Primitives

private struct AnimatedMetricNumber: View, Animatable {
    var value: Double
    var suffix: String = ""
    var fontSize: CGFloat
    var color: Color

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text("\(Int(round(value)))\(suffix)")
            .font(.system(size: fontSize, weight: .bold, design: .rounded))
            .foregroundColor(color)
            .monospacedDigit()
    }
}

private struct TrendCurveShape: Shape {
    let values: [Double]
    let maxVal: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count >= 2, maxVal > 0 else { return path }
        let stepX = rect.width / CGFloat(values.count)
        let points: [CGPoint] = values.enumerated().map { idx, v in
            let x = stepX * (CGFloat(idx) + 0.5)
            let norm = min(1.0, max(0.0, v / maxVal))
            let y = rect.height - CGFloat(norm) * (rect.height - 10) - 5
            return CGPoint(x: x, y: y)
        }
        path.move(to: points[0])
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let midX = (prev.x + curr.x) / 2
            path.addCurve(
                to: curr,
                control1: CGPoint(x: midX, y: prev.y),
                control2: CGPoint(x: midX, y: curr.y)
            )
        }
        return path
    }
}

/// Native SwiftUI `Layout` that always spans 100% of the available desktop width inside any `ScrollView`
/// with exact proportional Left / Handle / Right column sizing — ZERO `GeometryReader` lag & ZERO right-side gap!
private struct ProportionalMasonrySplitLayout: Layout {
    var ratio: Double
    var dividerWidth: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let totalW = max(520, proposal.width ?? 1000)
        guard subviews.count == 3 else {
            let h = subviews.map { $0.sizeThatFits(proposal).height }.max() ?? 0
            return CGSize(width: totalW, height: h)
        }
        let clamped = CGFloat(min(0.66, max(0.34, ratio)))
        let leftW = floor((totalW - dividerWidth) * clamped)
        let rightW = max(200, totalW - dividerWidth - leftW)

        let leftH = subviews[0].sizeThatFits(ProposedViewSize(width: leftW, height: nil)).height
        let rightH = subviews[2].sizeThatFits(ProposedViewSize(width: rightW, height: nil)).height
        return CGSize(width: totalW, height: max(leftH, rightH))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let totalW = bounds.width
        let clamped = CGFloat(min(0.66, max(0.34, ratio)))
        let leftW = floor((totalW - dividerWidth) * clamped)
        let rightW = max(200, totalW - dividerWidth - leftW)

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: leftW, height: nil)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + leftW, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: dividerWidth, height: bounds.height)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX + leftW + dividerWidth, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: rightW, height: nil)
        )
    }
}

private struct MasonrySplitDragDivider: View {
    @Binding var ratio: Double
    var onEnded: () -> Void = {}

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 14)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.secondary.opacity(0.28))
                    .frame(width: 3, height: 48)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering { NSCursor.resizeLeftRight.push() }
                else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { val in
                        let deltaRatio = Double(val.translation.width / 1200.0)
                        ratio = min(0.66, max(0.34, ratio + deltaRatio * 0.45))
                    }
                    .onEnded { _ in onEnded() }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.16)) { ratio = 0.50 }
                onEnded()
            }
            .help("Kéo trái/phải để co giãn độ rộng 2 cột (nhấp đúp về 50/50)")
    }
}

// MARK: - Executive Dashboard View (Tab 0)

struct WorkDashboardContentView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var vm: WorkDashboardViewModel
    let onOpenMemoryTab: () -> Void
    let onOpenBriefingTab: () -> Void

    private var fontScale: CGFloat {
        CGFloat(min(1.30, max(0.88, app.config.dashboardFontScale)))
    }

    private func fs(_ base: CGFloat) -> CGFloat {
        round(base * fontScale * 10) / 10
    }

    private var greetingText: String {
        let hr = Calendar.current.component(.hour, from: Date())
        let timeGreeting: String
        if hr < 12 { timeGreeting = "Chào buổi sáng" }
        else if hr < 18 { timeGreeting = "Chào buổi chiều" }
        else { timeGreeting = "Chào buổi tối" }

        let name = app.userGreetingName
        if !name.isEmpty {
            return "\(timeGreeting), \(name)"
        }
        return "\(timeGreeting) — Bảng điều hành công việc"
    }

    private var todayLabel: String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "vi_VN")
        fmt.dateFormat = "EEEE, dd/MM/yyyy"
        return fmt.string(from: Date()).capitalized
    }

    private func triggerChartAnimation() {
        if !app.config.enableDashboardAnimations {
            vm.chartProgress = 1.0
            return
        }
        vm.chartProgress = 0.0
        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.88)) {
            vm.chartProgress = 1.0
        }
    }

    var body: some View {
        let data = vm.analytics
        let bands = DashboardLayoutEngine.buildBands(
            order: app.config.normalizedDashboardWidgets,
            hidden: Set(app.config.dashboardHiddenWidgets),
            spans: app.config.dashboardWidgetSpans,
            columns: app.config.dashboardWidgetColumns
        )

        VStack(alignment: .leading, spacing: 16) {
            desktopControlsBar(data)
            heroCommandCard(data)

            if let pulseQ = vm.activePulseQuestion {
                PeriodicPulseCardView(question: pulseQ, vm: vm)
            }

            if vm.isEditingLayout {
                layoutCustomizerBanner
            }

            if let data {
                ForEach(bands) { band in
                    switch band {
                    case .full(let wid):
                        widgetContainer(wid, data: data, isHalf: false)
                    case .masonry(_, let leftWidgets, let rightWidgets):
                        masonryTwoColumnBand(left: leftWidgets, right: rightWidgets, data: data)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(20)
        .onAppear {
            triggerChartAnimation()
        }
        .onChange(of: vm.analytics?.generatedAt) { _, _ in
            triggerChartAnimation()
        }
        .onChange(of: app.config.enableDashboardAnimations) { _, enabled in
            if !enabled {
                vm.chartProgress = 1.0
            } else {
                triggerChartAnimation()
            }
        }
        .sheet(isPresented: $vm.showAutomationEditor) {
            AutomationEditorSheet(
                existing: vm.editingSchedule,
                accounts: app.config.accounts,
                onSave: { updated in
                    if let idx = app.config.schedules.firstIndex(where: { $0.id == updated.id }) {
                        app.config.schedules[idx] = updated
                    } else {
                        app.config.schedules.append(updated)
                    }
                    app.saveConfig()
                    app.showToast("Đã lưu nhiệm vụ tự động \"\(updated.name)\"")
                }
            )
        }
    }

    // MARK: - Top Desktop Ergonomics & Intelligence Control Strip

    private func desktopControlsBar(_ data: DashboardAnalytics?) -> some View {
        HStack(spacing: 8) {
            // Work-Only Intelligence Filter Pill
            Button {
                vm.showFilteredPersonalPopover = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: app.config.dashboardWorkOnlyFilter ? "briefcase.fill" : "tray.2.fill")
                        .font(.system(size: fs(10.5), weight: .bold))
                        .foregroundColor(app.config.dashboardWorkOnlyFilter ? GodaTheme.royalBlue : .secondary)
                    if app.config.dashboardWorkOnlyFilter {
                        let filtered = data?.filteredPersonalCount7d ?? 0
                        Text(filtered > 0 ? "Chỉ dữ liệu Công việc (đã lọc \(filtered) tin cá nhân)" : "Chỉ phân tích Công việc")
                            .font(.system(size: fs(11), weight: .semibold))
                            .foregroundColor(GodaTheme.navy)
                    } else {
                        Text("Đang hiện tất cả (Công việc + Cá nhân)")
                            .font(.system(size: fs(11), weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    app.config.dashboardWorkOnlyFilter ? Color(hex: "#EFF6FF") : Color.secondary.opacity(0.1),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(app.config.dashboardWorkOnlyFilter ? GodaTheme.royalBlue.opacity(0.28) : Color.clear, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $vm.showFilteredPersonalPopover) {
                workFilterPopover(data)
            }

            Spacer()

            // Typography Scale Stepper (A- | 100% | A+)
            HStack(spacing: 3) {
                Button {
                    app.config.dashboardFontScale = max(0.90, round((app.config.dashboardFontScale - 0.08) * 100) / 100)
                    app.saveConfig()
                } label: {
                    Text("A-")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help("Thu nhỏ cỡ chữ Dashboard")

                Button {
                    app.config.dashboardFontScale = 1.0
                    app.saveConfig()
                } label: {
                    Text("\(Int(round(app.config.dashboardFontScale * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(GodaTheme.navy)
                        .frame(minWidth: 36)
                }
                .buttonStyle(.plain)
                .help("Đưa cỡ chữ về 100%")

                Button {
                    app.config.dashboardFontScale = min(1.30, round((app.config.dashboardFontScale + 0.08) * 100) / 100)
                    app.saveConfig()
                } label: {
                    Text("A+")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help("Phóng to cỡ chữ Dashboard để dễ đọc trên desktop")
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.18)))

            // Chart Animations Toggle (Resource-Saver)
            Button {
                app.config.enableDashboardAnimations.toggle()
                app.saveConfig()
                app.showToast(app.config.enableDashboardAnimations ? "Đã bật hiệu ứng chuyển động biểu đồ" : "Đã tắt hiệu ứng biểu đồ để tiết kiệm tài nguyên")
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: app.config.enableDashboardAnimations ? "waveform.path.ecg" : "bolt.slash.fill")
                        .font(.system(size: 10.5))
                        .foregroundColor(app.config.enableDashboardAnimations ? GodaTheme.goldBronze : .secondary)
                    Text(app.config.enableDashboardAnimations ? "Hiệu ứng: Bật" : "Hiệu ứng: Tắt")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.primary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .help("Bật/Tắt hiệu ứng mọc cột & vẽ đồ thị khi mở Dashboard (tắt để tiết kiệm CPU/pin)")

            // Customize & Drag-Reorder Layout Button
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    vm.isEditingLayout.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: vm.isEditingLayout ? "checkmark.circle.fill" : "square.grid.2x2")
                        .font(.system(size: 11))
                    Text(vm.isEditingLayout ? "Xong bố cục" : "Tùy chỉnh bố cục")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(vm.isEditingLayout ? .white : GodaTheme.navy)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(vm.isEditingLayout ? GodaTheme.royalBlue : GodaTheme.goldTint, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(vm.isEditingLayout ? GodaTheme.royalBlue : GodaTheme.gold.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .help("Kéo thả sắp xếp lại thứ tự, co giãn 1/2 cột ↔ 100% hoặc ẩn/hiện từng khu vực")
        }
    }

    private func workFilterPopover(_ data: DashboardAnalytics?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Phân tách Công việc vs Cá nhân", systemImage: "briefcase.fill")
                    .font(.headline)
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Toggle("Chỉ Công việc", isOn: $app.config.dashboardWorkOnlyFilter)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: app.config.dashboardWorkOnlyFilter) { _, _ in
                        app.saveConfig()
                        vm.recompute(app: app)
                    }
            }
            Text("GODA AI tự nhận diện tin nhắn gia đình, bạn bè, ăn uống cá nhân để loại khỏi KPI & biểu đồ công việc. Bạn có thể chỉnh sửa lại bên dưới — AI sẽ nhớ vĩnh viễn.")
                .font(.caption2)
                .foregroundColor(.secondary)

            Divider()

            let threads = data?.filteredPersonalThreads ?? []
            if threads.isEmpty {
                Text("Chưa phát hiện tin nhắn cá nhân nào bị lọc trong 7 ngày qua. Bạn cũng có thể bấm nút \"Cá nhân\" trên bất kỳ thẻ hành động nào để loại nhóm đó.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
            } else {
                Text("Đã lọc bỏ \(threads.count) luồng cá nhân (7 ngày):")
                    .font(.caption.bold())
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(threads.prefix(15)) { th in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(th.threadTitle)")
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                    Text("\(th.accountName) • \(th.messageCount) tin • \(th.reason)")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button("Là Công việc") {
                                    vm.markThreadWork(accountName: th.accountName, threadTitle: th.threadTitle, app: app)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            .padding(7)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
        .padding(14)
        .frame(width: 440)
    }

    private var layoutCustomizerBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.draw.fill")
                .foregroundColor(GodaTheme.royalBlue)
            Text("Chế độ Tùy chỉnh bố cục: **Kéo thả** tiêu đề từng khối để đổi vị trí, bấm **1/2 ↔ 100%** để tự động co giãn cột, hoặc ẩn khối không cần thiết.")
                .font(.system(size: fs(11.5)))
                .foregroundColor(GodaTheme.navy)
            Spacer()

            if !app.config.dashboardHiddenWidgets.isEmpty {
                Button("Hiện lại (\(app.config.dashboardHiddenWidgets.count))") {
                    vm.showHiddenWidgetsPopover = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $vm.showHiddenWidgetsPopover) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Các khối đang ẩn").font(.headline)
                        ForEach(app.config.dashboardHiddenWidgets, id: \.self) { raw in
                            if let wid = DashboardWidgetID(rawValue: raw) {
                                HStack {
                                    Image(systemName: wid.icon).foregroundColor(GodaTheme.royalBlue)
                                    Text(wid.title).font(.caption)
                                    Spacer()
                                    Button("Hiện lại") {
                                        app.config.dashboardHiddenWidgets.removeAll { $0 == raw }
                                        app.saveConfig()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(GodaTheme.royalBlue)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(width: 340)
                }
            }

            Button("Khôi phục mặc định") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    app.config.dashboardWidgetOrder = DashboardWidgetID.defaultOrder
                    app.config.dashboardHiddenWidgets = []
                    app.config.dashboardWidgetSpans = DashboardWidgetID.defaultSpans
                    app.config.dashboardWidgetColumns = DashboardWidgetID.defaultColumns
                    app.config.dashboardSplitRatio = 0.50
                    app.config.dashboardFontScale = 1.0
                    app.saveConfig()
                }
                app.showToast("Đã khôi phục bố cục Dashboard chuẩn mặc định")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(hex: "#EFF6FF"), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(GodaTheme.royalBlue.opacity(0.35), lineWidth: 1.2))
    }

    // MARK: - 1. Hero Command Card (Personalized by Name!)

    private func heroCommandCard(_ data: DashboardAnalytics?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: fs(11), weight: .bold))
                            .foregroundColor(GodaTheme.gold)
                        Text(todayLabel)
                            .font(.system(size: fs(11.5), weight: .semibold))
                            .foregroundColor(GodaTheme.gold.opacity(0.95))
                        if let last = vm.memory.lastLearnedAt {
                            Text("• AI học gần nhất \(shortTime(last))")
                                .font(.system(size: fs(10.5)))
                                .foregroundColor(.white.opacity(0.75))
                        }
                        if let d = data, d.habitInsights.workloadDeltaPercent != 0 {
                            let delta = d.habitInsights.workloadDeltaPercent
                            Text(delta > 0 ? "▲ +\(delta)% việc" : "▼ \(delta)% việc")
                                .font(.system(size: fs(10), weight: .bold))
                                .foregroundColor(delta > 20 ? Color(hex: "#FDE68A") : Color(hex: "#A7F3D0"))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                    }

                    HStack(spacing: 8) {
                        Text(greetingText)
                            .font(.system(size: fs(21), weight: .bold))
                            .foregroundColor(.white)

                        Button {
                            vm.honorificDraft = app.config.userHonorific
                            vm.displayNameDraft = app.config.userDisplayName
                            vm.showProfilePopover = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "pencil")
                                    .font(.system(size: 9.5, weight: .bold))
                                if app.userGreetingName.isEmpty {
                                    Text("Đặt tên bạn")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                            }
                            .foregroundColor(GodaTheme.gold)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Cài đặt Danh xưng & Tên gọi để GODA AI gọi đúng tên bạn")
                        .popover(isPresented: $vm.showProfilePopover) {
                            profileQuickEditPopover
                        }
                    }
                }
                Spacer()
                HStack(spacing: 8) {
                    Toggle(isOn: $vm.allowCloudLearning) {
                        Text(vm.allowCloudLearning ? "Cloud OK" : "Local")
                            .font(.system(size: fs(10.5), weight: .semibold))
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
                            Text(vm.isLearning ? "Đang học sâu…" : "AI Học sâu & Phân tích")
                                .font(.system(size: fs(12), weight: .bold))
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

            Text(data?.executiveSummary ?? "Đang tổng hợp dữ liệu công việc từ các kênh làm việc, cuộc họp GODA MiT và ChatGPT/Gemini…")
                .font(.system(size: fs(13.5)))
                .foregroundColor(.white.opacity(0.95))
                .lineSpacing(3)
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
                heroPillButton("+ Tự động hóa", icon: "clock.badge.checkmark") {
                    vm.editingSchedule = nil
                    vm.showAutomationEditor = true
                }
                if app.digest.selectedReport != nil {
                    heroPillButton("Bản tin gần nhất", icon: "doc.text.fill") {
                        onOpenBriefingTab()
                    }
                }
                Spacer()
                if let d = data {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(d.focusHealthScore >= 75 ? Color.green : (d.focusHealthScore >= 50 ? GodaTheme.gold : Color.red))
                            .frame(width: 8, height: 8)
                        Text("Sức khỏe công việc: \(d.focusHealthScore)/100")
                            .font(.system(size: fs(11), weight: .semibold))
                            .foregroundColor(.white.opacity(0.94))
                    }
                    .padding(.horizontal, 10)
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
                .stroke(GodaTheme.gold.opacity(0.48), lineWidth: 1.2)
        )
    }

    private var profileQuickEditPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Cài đặt tên gọi cá nhân", systemImage: "person.crop.circle.badge.checkmark")
                .font(.headline)
                .foregroundColor(GodaTheme.navy)
            Text("GODA Chat & GODA AI sẽ chào và xưng hô đúng tên này trên Dashboard, Bản tin và Tư vấn công việc.")
                .font(.caption2)
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                Picker("Danh xưng", selection: $vm.honorificDraft) {
                    Text("(Không)").tag("")
                    Text("Anh").tag("Anh")
                    Text("Chị").tag("Chị")
                    Text("Bạn").tag("Bạn")
                }
                .labelsHidden()
                .frame(width: 90)
                TextField("Tên hiển thị (vd: Nhật, Minh Anh…)", text: $vm.displayNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitProfileQuickEdit() }
            }

            HStack {
                Spacer()
                Button("Hủy") { vm.showProfilePopover = false }
                    .controlSize(.small)
                Button("Lưu tên gọi") { commitProfileQuickEdit() }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func commitProfileQuickEdit() {
        app.config.userHonorific = vm.honorificDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        app.config.userDisplayName = vm.displayNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        app.saveConfig()
        vm.showProfilePopover = false
        let resolved = app.userGreetingName
        if !resolved.isEmpty {
            WorkIntelligenceEngine.personalizeMemory(&vm.memory, userGreetingName: resolved)
            DatabaseStore.shared.saveWorkMemory(vm.memory)
        }
        vm.recompute(app: app)
        app.showToast(resolved.isEmpty ? "Đã cập nhật tên gọi" : "Xin chào \(resolved) — đã đồng bộ tên gọi cho toàn bộ Dashboard & AI!")
    }

    private func heroPillButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: fs(10.5)))
                Text(title).font(.system(size: fs(11.5), weight: .medium))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - True 2-Column Masonry Band (Always 100% Edge-to-Edge Full Width + Live Drag Splitter)

    private func masonryTwoColumnBand(left: [DashboardWidgetID], right: [DashboardWidgetID], data: DashboardAnalytics) -> some View {
        let ratio = min(0.66, max(0.34, app.config.dashboardSplitRatio))

        return VStack(alignment: .leading, spacing: 6) {
            if vm.isEditingLayout {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.caption2)
                        .foregroundColor(GodaTheme.royalBlue)
                    Text("Tỷ lệ cột Trái / Phải: \(Int(round(ratio * 100)))% / \(Int(round((1 - ratio) * 100)))% (kéo thanh ở giữa hoặc kéo thanh trượt)")
                        .font(.caption2.bold())
                        .foregroundColor(.secondary)
                    Slider(value: $app.config.dashboardSplitRatio, in: 0.34...0.66, step: 0.02)
                        .frame(width: 160)
                        .controlSize(.mini)
                        .onChange(of: app.config.dashboardSplitRatio) { _, _ in app.saveConfig() }
                    Button("50 / 50") {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            app.config.dashboardSplitRatio = 0.50
                            app.saveConfig()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }

            ProportionalMasonrySplitLayout(ratio: ratio, dividerWidth: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(left) { wid in
                        widgetContainer(wid, data: data, isHalf: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                MasonrySplitDragDivider(
                    ratio: $app.config.dashboardSplitRatio,
                    onEnded: { app.saveConfig() }
                )

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(right) { wid in
                        widgetContainer(wid, data: data, isHalf: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: - Modular Drag-Reorderable, Column-Swappable Widget Wrapper

    @ViewBuilder
    private func widgetContainer(_ widget: DashboardWidgetID, data: DashboardAnalytics, isHalf: Bool) -> some View {
        let currentSpan = app.config.dashboardWidgetSpans[widget.rawValue] ?? widget.defaultSpan
        let currentCol = app.config.dashboardWidgetColumns[widget.rawValue] ?? widget.defaultColumn
        let contentView = VStack(alignment: .leading, spacing: 0) {
            if vm.isEditingLayout {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(GodaTheme.royalBlue)
                    Text(widget.title)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                        .lineLimit(1)
                    Spacer()

                    if currentSpan < 2 {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                app.config.dashboardWidgetColumns[widget.rawValue] = (currentCol == "right" ? "left" : "right")
                                app.saveConfig()
                            }
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: currentCol == "right" ? "arrow.left" : "arrow.right")
                                Text(currentCol == "right" ? "Trái" : "Phải")
                            }
                            .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(GodaTheme.goldBronze)
                        .controlSize(.mini)
                        .help("Chuyển khối sang cột bên kia để cân bằng chiều cao")
                    }

                    Button {
                        moveWidgetStep(widget, delta: -1)
                    } label: {
                        Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Đẩy khối lên trên")

                    Button {
                        moveWidgetStep(widget, delta: 1)
                    } label: {
                        Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Đẩy khối xuống dưới")

                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            app.config.dashboardWidgetSpans[widget.rawValue] = (currentSpan >= 2 ? 1 : 2)
                            app.saveConfig()
                        }
                    } label: {
                        Text(currentSpan >= 2 ? "1/2 cột" : "100%")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(GodaTheme.royalBlue)
                    .controlSize(.mini)
                    .help("Chuyển đổi độ rộng giữa 1/2 cột song song và 100% toàn màn hình")

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if !app.config.dashboardHiddenWidgets.contains(widget.rawValue) {
                                app.config.dashboardHiddenWidgets.append(widget.rawValue)
                                app.saveConfig()
                            }
                        }
                    } label: {
                        Image(systemName: "eye.slash").font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Ẩn khối này (có thể bật lại bất kỳ lúc nào)")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(hex: "#EFF6FF"), in: RoundedRectangle(cornerRadius: 9))
                .padding(.bottom, 6)
            }

            widgetBody(widget, data: data)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .stroke(
                    vm.isEditingLayout
                        ? (vm.draggingWidget == widget ? GodaTheme.gold : GodaTheme.royalBlue.opacity(0.42))
                        : Color.clear,
                    style: StrokeStyle(lineWidth: vm.draggingWidget == widget ? 2.2 : 1.3, dash: [6, 4])
                )
        )
        .opacity(vm.draggingWidget == widget ? 0.68 : 1.0)

        if vm.isEditingLayout {
            contentView
                .onDrag {
                    vm.draggingWidget = widget
                    return NSItemProvider(object: widget.rawValue as NSString)
                }
                .onDrop(
                    of: [.plainText],
                    delegate: DashboardWidgetDropDelegate(target: widget, vm: vm) { src, dst in
                        let newOrder = DashboardLayoutEngine.moveWidget(src, before: dst, in: app.config.normalizedDashboardWidgets)
                        app.config.dashboardWidgetOrder = newOrder.map(\.rawValue)
                        let dstCol = app.config.dashboardWidgetColumns[dst.rawValue] ?? dst.defaultColumn
                        app.config.dashboardWidgetColumns[src.rawValue] = dstCol
                        app.saveConfig()
                    }
                )
        } else {
            contentView
        }
    }

    private func moveWidgetStep(_ widget: DashboardWidgetID, delta: Int) {
        var order = app.config.normalizedDashboardWidgets
        guard let idx = order.firstIndex(of: widget) else { return }
        let target = idx + delta
        guard target >= 0 && target < order.count else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            let item = order.remove(at: idx)
            order.insert(item, at: target)
            app.config.dashboardWidgetOrder = order.map(\.rawValue)
            app.saveConfig()
        }
    }

    @ViewBuilder
    private func widgetBody(_ widget: DashboardWidgetID, data: DashboardAnalytics) -> some View {
        switch widget {
        case .kpiStrip:
            kpiStrip(data)
        case .workPulseChart:
            workPulseChartCard(data)
        case .channelDonut:
            channelDonutCard(data)
        case .priorityActions:
            priorityActionsCard(data)
        case .decisionRadar:
            decisionRadarCard(data)
        case .hotProjects:
            hotProjectsCard(data)
        case .aiDeepLearning:
            aiDeepLearningCard(data)
        case .automationHub:
            automationHubCard()
        case .keyPeople:
            peopleStrip(data)
        }
    }

    // MARK: - Widget 1: Four Animated Executive KPI Cards

    private func kpiStrip(_ data: DashboardAnalytics) -> some View {
        let p = vm.chartProgress
        return HStack(spacing: 12) {
            kpiCard(
                title: "Việc công việc hôm nay",
                numericValue: Double(data.openActionsCount) * Double(p),
                subtitle: data.urgentActionsCount > 0
                    ? "\(data.urgentActionsCount) việc ưu tiên cao • \(data.completedTodayCount) đã xong"
                    : "\(data.completedTodayCount) việc đã xong hôm nay",
                icon: "checklist",
                accent: data.urgentActionsCount > 0 ? Color(hex: "#DC2626") : GodaTheme.royalBlue,
                onTap: { vm.actionFilter = data.urgentActionsCount > 0 ? .urgent : .all }
            )
            kpiCard(
                title: "Luồng chờ phản hồi",
                numericValue: Double(data.needsReplyCount) * Double(p),
                subtitle: "\(data.messagesToday) tin công việc hôm nay • \(data.totalMessages7d) tin/7 ngày",
                icon: "arrowshape.turn.up.left.fill",
                accent: GodaTheme.goldBronze,
                onTap: { app.showTriageSheet = true }
            )
            kpiCard(
                title: "Cuộc họp GODA MiT",
                numericValue: Double(data.meetings7dCount) * Double(p),
                subtitle: "Trong 7 ngày qua • tự gộp Action Items",
                icon: "waveform.and.doc",
                accent: Color(hex: "#0F766E"),
                onTap: { app.activeScreen = .meetings }
            )
            // Animated AI Work Maturity Card with radial sweep ring!
            Button(action: onOpenMemoryTab) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .stroke(Color.secondary.opacity(0.15), lineWidth: 5.5)
                        Circle()
                            .trim(from: 0, to: CGFloat(data.memoryMaturityScore) / 100.0 * p)
                            .stroke(
                                LinearGradient(colors: [GodaTheme.royalBlue, GodaTheme.gold], startPoint: .topLeading, endPoint: .bottomTrailing),
                                style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        AnimatedMetricNumber(
                            value: Double(data.memoryMaturityScore) * Double(p),
                            suffix: "%",
                            fontSize: fs(13),
                            color: GodaTheme.navy
                        )
                    }
                    .frame(width: 50, height: 50)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Độ hiểu việc AI")
                                .font(.system(size: fs(11.5), weight: .semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        Text(data.memoryMaturityBreakdown.stageLabel)
                            .font(.system(size: fs(13), weight: .bold))
                            .foregroundColor(GodaTheme.navy)
                        Text("Ngày \(data.memoryDaysCount)/30 • \(vm.memory.learnedRules.count) quy tắc • \(data.aiChatInsights.count) tri thức việc")
                            .font(.system(size: fs(10.5)))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(GodaTheme.gold.opacity(0.4), lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func kpiCard(title: String, numericValue: Double, subtitle: String, icon: String, accent: Color, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: fs(13), weight: .semibold))
                        .foregroundColor(accent)
                    Text(title)
                        .font(.system(size: fs(11.5), weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                AnimatedMetricNumber(value: numericValue, fontSize: fs(25), color: GodaTheme.navy)
                Text(subtitle)
                    .font(.system(size: fs(10.5)))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.secondary.opacity(0.14), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Widget 2: Animated 7-Day Stacked Bar + Smooth Trend Curve

    private func workPulseChartCard(_ data: DashboardAnalytics) -> some View {
        let maxVal = max(1, data.dailySeries.map(\.totalMessages).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Nhịp công việc 7 ngày & Đường xu hướng", systemImage: "chart.xyaxis.line")
                    .font(.system(size: fs(13.5), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Text("Cao điểm: \(data.habitInsights.peakHourRange)")
                    .font(.system(size: fs(10), weight: .semibold))
                    .foregroundColor(GodaTheme.goldText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(GodaTheme.goldTint, in: Capsule())
            }

            HStack(spacing: 12) {
                legendDot(color: GodaTheme.royalBlue, label: "Tin công việc")
                legendDot(color: GodaTheme.goldBronze, label: "Cần phản hồi")
                legendDot(color: Color(hex: "#0F766E"), label: "Họp MiT")
                Spacer()
            }

            ZStack(alignment: .bottom) {
                // Subtle horizontal grid lines
                VStack {
                    Divider().opacity(0.28)
                    Spacer()
                    Divider().opacity(0.22)
                    Spacer()
                    Divider().opacity(0.22)
                    Spacer()
                }
                .padding(.bottom, 22)
                .padding(.top, 18)

                // Animated Smooth Trend Curve drawn left-to-right!
                TrendCurveShape(
                    values: data.dailySeries.map { Double($0.totalMessages) },
                    maxVal: Double(maxVal)
                )
                .trim(from: 0, to: vm.chartProgress)
                .stroke(
                    GodaTheme.goldBronze.opacity(0.85),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round, dash: [5, 3])
                )
                .frame(height: 104)
                .padding(.bottom, 24)
                .allowsHitTesting(false)

                // Animated Growing Stacked Columns!
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(Array(data.dailySeries.enumerated()), id: \.element.id) { idx, pt in
                        let stagger = app.config.enableDashboardAnimations
                            ? min(1.0, max(0.0, (vm.chartProgress - CGFloat(idx) * 0.05) / 0.65))
                            : 1.0
                        let totalH = max(4.0, CGFloat(pt.totalMessages) / CGFloat(maxVal) * 98.0) * stagger
                        let replyH = pt.totalMessages > 0
                            ? min(totalH, max(pt.needsReplyMessages > 0 ? 5.0 : 0.0, CGFloat(pt.needsReplyMessages) / CGFloat(maxVal) * 98.0) * stagger)
                            : 0.0
                        let normalH = max(3.0 * stagger, totalH - replyH)

                        VStack(spacing: 4) {
                            if pt.meetingsCount > 0 {
                                HStack(spacing: 2) {
                                    Circle().fill(Color(hex: "#0F766E")).frame(width: 5, height: 5)
                                    Text("\(pt.meetingsCount)")
                                        .font(.system(size: fs(9), weight: .bold))
                                        .foregroundColor(Color(hex: "#0F766E"))
                                }
                            } else {
                                Color.clear.frame(height: 12)
                            }

                            Text(pt.totalMessages > 0 ? "\(pt.totalMessages)" : "0")
                                .font(.system(size: fs(9.5), weight: .semibold, design: .monospaced))
                                .foregroundColor(pt.totalMessages > 0 ? .primary : .secondary.opacity(0.45))

                            VStack(spacing: 1) {
                                if replyH > 0.5 {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(GodaTheme.goldBronze)
                                        .frame(height: replyH)
                                }
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(
                                        LinearGradient(
                                            colors: pt.dayLabel == "Hôm nay"
                                                ? [GodaTheme.sapphire, GodaTheme.navy]
                                                : [GodaTheme.royalBlue.opacity(0.85), GodaTheme.royalBlue.opacity(0.55)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(height: max(2, normalH))
                            }
                            .frame(maxWidth: 32)

                            Text(pt.dayLabel)
                                .font(.system(size: fs(10), weight: pt.dayLabel == "Hôm nay" ? .bold : .regular))
                                .foregroundColor(pt.dayLabel == "Hôm nay" ? GodaTheme.navy : .secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 162, alignment: .bottom)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
    }

    // MARK: - Widget 3: Animated Donut Ring + Channel Load Bars

    private func channelDonutCard(_ data: DashboardAnalytics) -> some View {
        let stats = Array(data.channelStats.prefix(5))
        let total = max(1, stats.map(\.messageCount).reduce(0, +))

        // Precompute donut start/end fractions
        var slices: [(stat: ChannelLoadStat, start: CGFloat, end: CGFloat)] = []
        var cursor: CGFloat = 0
        for s in stats {
            let frac = CGFloat(s.messageCount) / CGFloat(total)
            slices.append((s, cursor, cursor + frac))
            cursor += frac
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Phân bổ Khối lượng theo Kênh", systemImage: "chart.pie.fill")
                    .font(.system(size: fs(13.5), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Text("Chỉ tin công việc • 7 ngày")
                    .font(.system(size: fs(10)))
                    .foregroundColor(.secondary)
            }

            if stats.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "chart.pie")
                        .font(.title2)
                        .foregroundColor(.secondary.opacity(0.5))
                    Text("Mở các tài khoản làm việc (FPT Chat, Outlook, Zalo…) hoặc bấm Tóm tắt để vẽ đồ thị phân bổ kênh.")
                        .font(.system(size: fs(11.5)))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 162)
            } else {
                HStack(alignment: .center, spacing: 16) {
                    // Animated Donut Ring
                    ZStack {
                        Circle()
                            .stroke(Color.secondary.opacity(0.12), lineWidth: 16)
                        ForEach(Array(slices.enumerated()), id: \.element.stat.id) { _, sl in
                            let endClipped = min(sl.end, vm.chartProgress)
                            if endClipped > sl.start {
                                Circle()
                                    .trim(from: sl.start + 0.004, to: max(sl.start + 0.005, endClipped - 0.004))
                                    .stroke(Color(hex: sl.stat.colorHex), style: StrokeStyle(lineWidth: 16, lineCap: .butt))
                                    .rotationEffect(.degrees(-90))
                            }
                        }
                        VStack(spacing: 1) {
                            AnimatedMetricNumber(
                                value: Double(data.totalMessages7d) * Double(vm.chartProgress),
                                fontSize: fs(18),
                                color: GodaTheme.navy
                            )
                            Text("tin việc")
                                .font(.system(size: fs(9.5)))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(width: 112, height: 112)
                    .padding(.leading, 4)

                    // Animated Progress Bars per Channel
                    VStack(spacing: 8) {
                        ForEach(stats) { ch in
                            Button {
                                if let accID = ch.accountID { app.selectAccount(accID) }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Circle().fill(Color(hex: ch.colorHex)).frame(width: 8, height: 8)
                                        Text(ch.accountName)
                                            .font(.system(size: fs(11.5), weight: .semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if ch.needsReplyCount > 0 {
                                            Text("\(ch.needsReplyCount) rep")
                                                .font(.system(size: fs(9.5), weight: .bold))
                                                .foregroundColor(GodaTheme.goldBronze)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(GodaTheme.goldTint, in: Capsule())
                                        }
                                        Text("\(Int(round(ch.sharePercent)))%")
                                            .font(.system(size: fs(10.5), weight: .semibold, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.secondary.opacity(0.12))
                                            Capsule()
                                                .fill(Color(hex: ch.colorHex))
                                                .frame(width: max(6, geo.size.width * CGFloat(min(100, ch.sharePercent)) / 100.0 * vm.chartProgress))
                                        }
                                    }
                                    .frame(height: 6)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(minHeight: 162)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: fs(10))).foregroundColor(.secondary)
        }
    }

    // MARK: - Widget 4: Prioritized Work-Only Actions

    private func priorityActionsCard(_ data: DashboardAnalytics) -> some View {
        let filteredActions = data.unifiedActions.filter { item in
            switch vm.actionFilter {
            case .all: return true
            case .urgent: return item.isUrgent || item.isOverdue
            case .meeting: return item.source == .meeting
            case .reply: return item.source == .message || item.source == .followUp
            }
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Hành động ưu tiên (\(filteredActions.count))", systemImage: "bolt.circle.fill")
                    .font(.system(size: fs(13.5), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                HStack(spacing: 5) {
                    ForEach(DashboardActionFilter.allCases) { f in
                        Button {
                            vm.actionFilter = f
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: fs(10.5), weight: vm.actionFilter == f ? .bold : .medium))
                                .foregroundColor(vm.actionFilter == f ? .white : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(vm.actionFilter == f ? GodaTheme.royalBlue : Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if filteredActions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundColor(.green.opacity(0.8))
                    Text("Không còn đầu việc công việc nào tồn đọng trong mục này!")
                        .font(.system(size: fs(12.5), weight: .bold))
                    Text("Bấm \"AI Học sâu & Phân tích\" hoặc chạy Tóm tắt để quét thêm tin nhắn công việc mới.")
                        .font(.system(size: fs(11)))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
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
    }

    private func actionCard(_ item: UnifiedActionCard) -> some View {
        let dotColor: Color = item.isOverdue || item.isUrgent ? .red : (item.source == .meeting ? Color(hex: "#0F766E") : GodaTheme.goldBronze)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: fs(12.5), weight: .semibold))
                        .foregroundColor(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(item.source.rawValue)
                            .font(.system(size: fs(9.5), weight: .bold))
                            .foregroundColor(GodaTheme.royalBlue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(GodaTheme.royalBlue.opacity(0.12), in: Capsule())
                        Text(item.detail)
                            .font(.system(size: fs(10.5)))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let due = item.dueLabel, !due.isEmpty {
                    Text(due)
                        .font(.system(size: fs(9.5), weight: .bold))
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
                        .font(.system(size: fs(10.5), weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(.green)
                .controlSize(.mini)

                if item.accountID != nil || item.meetingID != nil {
                    Button {
                        vm.openSource(for: item, app: app)
                    } label: {
                        Label("Mở nguồn", systemImage: "arrow.up.right.square")
                            .font(.system(size: fs(10.5)))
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
                                .font(.system(size: fs(10.5)))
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
                            .font(.system(size: fs(10.5)))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Spacer()

                if let thread = item.threadTitle, !thread.isEmpty {
                    Button {
                        vm.markThreadPersonal(accountName: item.sourceBadge, threadTitle: thread, app: app)
                    } label: {
                        Text("Cá nhân")
                            .font(.system(size: fs(9.5)))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Đánh dấu luồng này là Cá nhân để loại hẳn khỏi dữ liệu công việc")
                }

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

    // MARK: - Widget 5A: Decision Radar (Independent Widget)

    private func decisionRadarCard(_ data: DashboardAnalytics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Radar Quyết định & Gợi ý AI", systemImage: "scale.3d")
                    .font(.system(size: fs(13.5), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Text("\(data.decisions.count)")
                    .font(.system(size: fs(10), weight: .bold))
                    .foregroundColor(GodaTheme.goldBronze)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(GodaTheme.goldTint, in: Capsule())
            }

            if data.decisions.isEmpty {
                Text("Chưa thấy quyết định gấp nào. Bấm \"AI Học sâu & Phân tích\" để AI rà soát đề xuất duyệt/báo giá/rủi ro từ toàn bộ kênh công việc & họp MiT.")
                    .font(.system(size: fs(11.5)))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(data.decisions.prefix(4)) { d in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(d.title)
                                .font(.system(size: fs(12.5), weight: .bold))
                                .foregroundColor(GodaTheme.navy)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Text(d.impact)
                                .font(.system(size: fs(9.5), weight: .bold))
                                .foregroundColor(d.impact == "Cao" ? .red : GodaTheme.goldBronze)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background((d.impact == "Cao" ? Color.red : GodaTheme.gold).opacity(0.14), in: Capsule())
                        }
                        if !d.context.isEmpty {
                            Text(d.context)
                                .font(.system(size: fs(11)))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                        if !d.recommendation.isEmpty {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: "lightbulb.fill")
                                    .font(.system(size: fs(10)))
                                    .foregroundColor(GodaTheme.goldBronze)
                                    .padding(.top, 2)
                                Text(d.recommendation)
                                    .font(.system(size: fs(11), weight: .semibold))
                                    .foregroundColor(GodaTheme.navy)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GodaTheme.goldTint.opacity(0.85), in: RoundedRectangle(cornerRadius: 7))
                        }
                        HStack {
                            if !d.sourceLabel.isEmpty {
                                Text(d.sourceLabel).font(.system(size: fs(10))).foregroundColor(.secondary)
                            }
                            Spacer()
                            if let thread = d.threadTitle, !thread.isEmpty, !d.sourceLabel.isEmpty {
                                Button("Cá nhân") {
                                    vm.markThreadPersonal(accountName: d.sourceLabel, threadTitle: thread, app: app)
                                }
                                .font(.system(size: fs(9.5)))
                                .foregroundColor(.secondary)
                                .buttonStyle(.plain)
                                .help("Loại nhóm này khỏi dữ liệu công việc")
                            }
                            Button("Xem ngữ cảnh ↗") {
                                vm.openDecisionSource(d, app: app)
                            }
                            .font(.system(size: fs(10.5), weight: .bold))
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
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
    }

    // MARK: - Widget 5B: Hot Projects (Independent Widget)

    private func hotProjectsCard(_ data: DashboardAnalytics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Dự án & Luồng việc đang nóng", systemImage: "flame.fill")
                    .font(.system(size: fs(13.5), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Button("Quản lý Trí nhớ →") { onOpenMemoryTab() }
                    .font(.system(size: fs(10.5), weight: .bold))
                    .buttonStyle(.plain)
                    .foregroundColor(GodaTheme.royalBlue)
            }

            if data.hotProjects.isEmpty {
                Text("AI sẽ tự tổng hợp các dự án & nhóm việc trọng tâm qua nhiều ngày sử dụng.")
                    .font(.system(size: fs(11.5)))
                    .foregroundColor(.secondary)
            } else {
                ForEach(data.hotProjects.prefix(5)) { proj in
                    HStack(alignment: .top, spacing: 8) {
                        Button {
                            vm.cycleProjectStatus(proj, app: app)
                        } label: {
                            Text(proj.status.rawValue)
                                .font(.system(size: fs(9.5), weight: .bold))
                                .foregroundColor(projectColor(proj.status))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(projectColor(proj.status).opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Bấm để đổi trạng thái dự án")

                        VStack(alignment: .leading, spacing: 2) {
                            Text(proj.name)
                                .font(.system(size: fs(12), weight: .semibold))
                                .lineLimit(1)
                            if !proj.nextAction.isEmpty {
                                Text("Tiếp theo: \(proj.nextAction)")
                                    .font(.system(size: fs(10.5)))
                                    .foregroundColor(GodaTheme.royalBlue)
                                    .lineLimit(1)
                            } else if !proj.summary.isEmpty {
                                Text(proj.summary)
                                    .font(.system(size: fs(10.5)))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(proj.mentionsCount) lượt")
                            .font(.system(size: fs(10), design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                    .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
    }

    // MARK: - Widget 6: Daily Deep Self-Learning + ChatGPT/Gemini/Claude Knowledge

    private func aiDeepLearningCard(_ data: DashboardAnalytics) -> some View {
        let aiAccountsCount = app.config.accounts.filter { WorkIntelligenceEngine.isAIChatAccount($0) }.count
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("Học sâu Thói quen & Tri thức AI", systemImage: "brain.head.profile")
                    .font(.system(size: fs(13.5), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Button {
                    Task { await vm.scanAIChatKnowledge(app: app) }
                } label: {
                    HStack(spacing: 4) {
                        if vm.isScanningAIChats {
                            ProgressView().scaleEffect(0.5).frame(width: 11, height: 11)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(vm.isScanningAIChats ? "Đang quét…" : "Quét ChatGPT/Gemini")
                    }
                    .font(.system(size: fs(10.5), weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(GodaTheme.royalBlue)
                .controlSize(.mini)
                .disabled(vm.isScanningAIChats)
            }

            // Daily Shift & Habit Highlights
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    habitPill(icon: "clock.fill", text: "Giờ vàng: \(data.habitInsights.peakHourRange)", tint: GodaTheme.royalBlue)
                    habitPill(icon: "calendar", text: "Bận nhất: \(data.habitInsights.peakWeekdayLabel)", tint: GodaTheme.goldBronze)
                    habitPill(icon: "cpu", text: "\(aiAccountsCount) app AI đã gắn", tint: Color(hex: "#0F766E"))
                }

                ForEach(data.habitInsights.shiftHighlights.prefix(3), id: \.self) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.system(size: fs(10)))
                            .foregroundColor(GodaTheme.royalBlue)
                            .padding(.top, 3)
                        Text(line)
                            .font(.system(size: fs(11.5)))
                            .foregroundColor(.primary.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !data.habitInsights.smartRecommendations.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Đề xuất hành động nhanh cho \(app.userGreetingName.isEmpty ? "bạn" : app.userGreetingName):")
                        .font(.system(size: fs(11), weight: .bold))
                        .foregroundColor(GodaTheme.goldText)
                    ForEach(data.habitInsights.smartRecommendations.prefix(2), id: \.self) { rec in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "lightbulb.fill")
                                .font(.system(size: fs(10)))
                                .foregroundColor(GodaTheme.goldBronze)
                                .padding(.top, 2)
                            Text(rec)
                                .font(.system(size: fs(11)))
                                .foregroundColor(GodaTheme.navy)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GodaTheme.goldTint.opacity(0.75), in: RoundedRectangle(cornerRadius: 9))
            }

            Divider().opacity(0.6)

            // Logged-in ChatGPT / Gemini / Claude Work Knowledge
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Chủ đề đã học từ ChatGPT / Gemini / Claude (\(data.aiChatInsights.count))")
                        .font(.system(size: fs(11.5), weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Spacer()
                    Toggle("Tự học từ AI Chat", isOn: $app.config.learnFromAIChatAccounts)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.system(size: fs(10)))
                        .onChange(of: app.config.learnFromAIChatAccounts) { _, _ in
                            app.saveConfig()
                            vm.recompute(app: app)
                        }
                }

                if data.aiChatInsights.isEmpty {
                    Text(data.habitInsights.aiChatSummary)
                        .font(.system(size: fs(11)))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(data.aiChatInsights.prefix(5)) { ins in
                        HStack(alignment: .top, spacing: 7) {
                            Text(ins.providerName)
                                .font(.system(size: fs(9.5), weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(aiProviderColor(ins.providerName), in: Capsule())
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ins.topic)
                                    .font(.system(size: fs(11.5), weight: .semibold))
                                    .lineLimit(1)
                                Text("\(ins.category) • \(ins.detail)")
                                    .font(.system(size: fs(10)))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(6)
                        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
    }

    private func habitPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: fs(9.5)))
            Text(text).font(.system(size: fs(10), weight: .semibold))
        }
        .foregroundColor(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private func aiProviderColor(_ name: String) -> Color {
        let l = name.lowercased()
        if l.contains("chatgpt") { return Color(hex: "#10A37F") }
        if l.contains("gemini") { return Color(hex: "#4285F4") }
        if l.contains("claude") { return Color(hex: "#D97757") }
        return GodaTheme.royalBlue
    }

    // MARK: - Widget 7: Task Automation Studio (Hourly / Daily / Weekly / Monthly / Yearly)

    private func automationHubCard() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Tự động hóa Công việc (\(app.config.schedules.count))", systemImage: "clock.badge.checkmark.fill")
                    .font(.system(size: fs(13.5), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Button {
                    vm.editingSchedule = nil
                    vm.showAutomationEditor = true
                } label: {
                    Label("+ Tạo tác vụ", systemImage: "plus")
                        .font(.system(size: fs(10.5), weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(GodaTheme.royalBlue)
                .controlSize(.mini)
            }

            Text("Tự cấu hình chạy theo **Giờ / Ngày / Thứ trong tuần / Ngày trong tháng / Ngày trong năm** (vd: báo cáo tuần, số liệu kinh doanh tháng, tổng kết năm).")
                .font(.system(size: fs(11)))
                .foregroundColor(.secondary)

            if app.config.schedules.isEmpty {
                VStack(spacing: 8) {
                    Text("Chưa có nhiệm vụ tự động hóa nào.")
                        .font(.system(size: fs(12), weight: .semibold))
                    HStack(spacing: 8) {
                        Button("+ Báo cáo tuần (Thứ 6 16:30)") {
                            let preset = DigestSchedule(
                                name: "Tổng hợp báo cáo tuần",
                                frequency: .weeklyCustom,
                                hour: 16,
                                minute: 30,
                                weekdays: [6],
                                lookbackHours: 168,
                                customPrompt: "Tổng hợp báo cáo công việc tuần: kết quả chính, số liệu kinh doanh nổi bật, đầu việc tồn đọng và kế hoạch ưu tiên tuần tới."
                            )
                            app.config.schedules.append(preset)
                            app.saveConfig()
                            app.showToast("Đã thêm tự động hóa Báo cáo tuần!")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("+ Số liệu tháng (Ngày 28)") {
                            let preset = DigestSchedule(
                                name: "Tổng hợp số liệu kinh doanh tháng",
                                frequency: .monthly,
                                hour: 9,
                                minute: 0,
                                dayOfMonth: 28,
                                lookbackHours: 720,
                                customPrompt: "Trích xuất và tổng hợp toàn bộ số liệu doanh thu, KPI, chi nhánh, rủi ro tài chính và quyết định quan trọng trong tháng thành báo cáo điều hành."
                            )
                            app.config.schedules.append(preset)
                            app.saveConfig()
                            app.showToast("Đã thêm tự động hóa Số liệu tháng!")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            } else {
                VStack(spacing: 8) {
                    ForEach(app.config.schedules.indices, id: \.self) { idx in
                        let sch = app.config.schedules[idx]
                        let isRunningThis = (vm.runningAutomationID == sch.id)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Toggle("", isOn: Binding(
                                    get: { app.config.schedules[idx].enabled },
                                    set: { val in
                                        app.config.schedules[idx].enabled = val
                                        app.saveConfig()
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sch.name)
                                        .font(.system(size: fs(12), weight: .bold))
                                        .foregroundColor(GodaTheme.navy)
                                        .lineLimit(1)
                                    Text(Self.describeSchedule(sch))
                                        .font(.system(size: fs(10.5)))
                                        .foregroundColor(GodaTheme.royalBlue)
                                }
                                Spacer()

                                Button {
                                    Task { await vm.runAutomationNow(sch, app: app, onOpenBriefing: onOpenBriefingTab) }
                                } label: {
                                    if isRunningThis {
                                        ProgressView().scaleEffect(0.45).frame(width: 12, height: 12)
                                    } else {
                                        Label("Chạy ngay", systemImage: "play.fill")
                                            .font(.system(size: fs(10), weight: .semibold))
                                    }
                                }
                                .buttonStyle(.bordered)
                                .tint(GodaTheme.goldBronze)
                                .controlSize(.mini)
                                .disabled(vm.runningAutomationID != nil || app.digest.isRunning)

                                Button {
                                    vm.editingSchedule = sch
                                    vm.showAutomationEditor = true
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Sửa lịch & yêu cầu tự động hóa")

                                Button {
                                    app.config.schedules.remove(at: idx)
                                    app.saveConfig()
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            if !sch.customPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("Yêu cầu: \(sch.customPrompt)")
                                    .font(.system(size: fs(10.5)))
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                            if !sch.lastStatusSummary.isEmpty {
                                Text("Lần chạy gần nhất: \(sch.lastStatusSummary)")
                                    .font(.system(size: fs(9.5)))
                                    .foregroundColor(Color(hex: "#0F766E"))
                                    .lineLimit(1)
                            }
                        }
                        .padding(9)
                        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(sch.enabled ? GodaTheme.royalBlue.opacity(0.22) : Color.secondary.opacity(0.14)))
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
    }

    static func describeSchedule(_ sch: DigestSchedule) -> String {
        let hm = String(format: "%02d:%02d", sch.hour, sch.minute)
        switch sch.frequency {
        case .everyHours:
            return "Mỗi \(sch.intervalHours) giờ • quét \(sch.lookbackHours)h"
        case .dailyMorning, .dailyEvening:
            return "Hàng ngày lúc \(hm)"
        case .weeklyMonday:
            return "Hàng tuần (Thứ 2) lúc \(hm)"
        case .weeklyCustom:
            let names = [1: "CN", 2: "T2", 3: "T3", 4: "T4", 5: "T5", 6: "T6", 7: "T7"]
            let dayStr = (sch.weekdays.isEmpty ? [2] : sch.weekdays).sorted().compactMap { names[$0] }.joined(separator: ", ")
            return "Hàng tuần (\(dayStr)) lúc \(hm)"
        case .monthly:
            return "Hàng tháng ngày \(sch.dayOfMonth) lúc \(hm)"
        case .yearly:
            return "Hàng năm ngày \(sch.dayOfMonth)/\(sch.monthOfYear) lúc \(hm)"
        }
    }

    // MARK: - Widget 8: Key People Strip

    private func peopleStrip(_ data: DashboardAnalytics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Nhân sự & Đối tác công việc trọng tâm (7 ngày)", systemImage: "person.2.fill")
                .font(.system(size: fs(13), weight: .bold))
                .foregroundColor(GodaTheme.navy)

            if data.topPeople.isEmpty {
                Text("Chưa có đủ dữ liệu liên hệ công việc trong 7 ngày gần nhất.")
                    .font(.system(size: fs(11.5)))
                    .foregroundColor(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(data.topPeople.prefix(8)) { person in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(GodaTheme.royalBlue.opacity(0.15))
                                        .frame(width: 24, height: 24)
                                        .overlay(
                                            Text(String(person.name.prefix(1)).uppercased())
                                                .font(.system(size: fs(10.5), weight: .bold))
                                                .foregroundColor(GodaTheme.royalBlue)
                                        )
                                    Text(person.name)
                                        .font(.system(size: fs(12), weight: .semibold))
                                        .lineLimit(1)
                                }
                                Text(person.roleHint)
                                    .font(.system(size: fs(10.5)))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text("\(person.interactionCount) tin")
                                        .font(.system(size: fs(10), design: .monospaced))
                                        .foregroundColor(.secondary)
                                    if person.waitingOnMeCount > 0 {
                                        Text("\(person.waitingOnMeCount) chờ rep")
                                            .font(.system(size: fs(9.5), weight: .bold))
                                            .foregroundColor(GodaTheme.goldBronze)
                                    }
                                }
                            }
                            .padding(10)
                            .frame(width: max(175, 175 * fontScale), alignment: .leading)
                            .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.14)))
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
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

// MARK: - Rich Task Automation Editor Sheet (Hourly / Daily / Weekly / Monthly / Yearly)

final class AutomationEditorFormModel: ObservableObject {
    @Published var name: String = "Tổng hợp báo cáo tuần"
    @Published var frequency: ScheduleFrequency = .weeklyCustom
    @Published var hour: Int = 8
    @Published var minute: Int = 30
    @Published var intervalHours: Int = 4
    @Published var weekdays: Set<Int> = [2]
    @Published var dayOfMonth: Int = 28
    @Published var monthOfYear: Int = 12
    @Published var lookbackHours: Int = 168
    @Published var includeOnlyPinned: Bool = false
    @Published var workOnly: Bool = true
    @Published var includeMeetings: Bool = true
    @Published var includeAIChats: Bool = false
    @Published var notifyWhenDone: Bool = true
    @Published var customPrompt: String = ""
    @Published var deliveryTargetID: String = "__NONE__"
}

struct AutomationEditorSheet: View {
    @Environment(\.dismiss) var dismiss
    let existing: DigestSchedule?
    let accounts: [ChatAccount]
    var onSave: (DigestSchedule) -> Void

    @StateObject private var form = AutomationEditorFormModel()

    private let weekdayOptions: [(Int, String)] = [
        (2, "T2"), (3, "T3"), (4, "T4"), (5, "T5"), (6, "T6"), (7, "T7"), (1, "CN")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(existing == nil ? "Tạo Nhiệm vụ Tự động hóa mới" : "Sửa Nhiệm vụ Tự động hóa", systemImage: "clock.badge.checkmark.fill")
                    .font(.title3.bold())
                    .foregroundColor(GodaTheme.navy)
                Spacer()
            }

            // 1-Click Executive Presets
            if existing == nil {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Mẫu nhanh 1 chạm:").font(.caption.bold()).foregroundColor(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            presetChip("Điểm tin sáng (08:15)") {
                                form.name = "Điểm tin công việc đầu ngày"
                                form.frequency = .dailyMorning
                                form.hour = 8; form.minute = 15; form.lookbackHours = 24
                                form.customPrompt = "Tóm tắt công việc 24h qua, lọc bỏ tin cá nhân, liệt kê 5 đầu việc quan trọng nhất cần xử lý trong buổi sáng."
                            }
                            presetChip("Báo cáo tuần (T6 16:30)") {
                                form.name = "Tổng hợp báo cáo tuần"
                                form.frequency = .weeklyCustom
                                form.weekdays = [6]; form.hour = 16; form.minute = 30; form.lookbackHours = 168
                                form.customPrompt = "Tổng hợp báo cáo tuần theo từng mảng việc & chi nhánh: kết quả đạt được, số liệu nổi bật, điểm nghẽn và 5 ưu tiên tuần tới."
                            }
                            presetChip("Số liệu tháng (Ngày 28)") {
                                form.name = "Tổng hợp số liệu kinh doanh tháng"
                                form.frequency = .monthly
                                form.dayOfMonth = 28; form.hour = 9; form.minute = 0; form.lookbackHours = 720
                                form.customPrompt = "Tổng hợp tất cả số liệu doanh thu, KPI, chi phí, nhân sự và biên bản họp trong tháng thành bản báo cáo lãnh đạo súc tích."
                            }
                            presetChip("Tổng kết năm (25/12)") {
                                form.name = "Tổng kết KPI & Chiến lược năm"
                                form.frequency = .yearly
                                form.monthOfYear = 12; form.dayOfMonth = 25; form.hour = 9; form.minute = 0; form.lookbackHours = 2160
                                form.customPrompt = "Tổng hợp bức tranh toàn cảnh cuối năm: thành tựu chính, dự án trọng tâm, rủi ro lớn và định hướng chiến lược năm mới."
                            }
                        }
                    }
                }
            }

            TextField("Tên nhiệm vụ tự động (vd: Tổng hợp báo cáo kinh doanh tuần)", text: $form.name)
                .textFieldStyle(.roundedBorder)

            // Frequency & Calendar Picker
            HStack(spacing: 10) {
                Picker("Chu kỳ chạy", selection: $form.frequency) {
                    ForEach(ScheduleFrequency.allCases) { f in Text(f.rawValue).tag(f) }
                }
                .frame(width: 245)

                if form.frequency == .everyHours {
                    Stepper("Mỗi \(form.intervalHours) giờ", value: $form.intervalHours, in: 1...24)
                } else {
                    Stepper("Giờ: \(String(format: "%02d", form.hour))", value: $form.hour, in: 0...23)
                    Stepper("Phút: \(String(format: "%02d", form.minute))", value: $form.minute, in: 0...55, step: 5)
                }
            }

            if form.frequency == .weeklyCustom {
                HStack(spacing: 6) {
                    Text("Chọn ngày trong tuần:").font(.caption.bold())
                    ForEach(weekdayOptions, id: \.0) { wd, label in
                        let on = form.weekdays.contains(wd)
                        Button {
                            if on && form.weekdays.count > 1 { form.weekdays.remove(wd) }
                            else { form.weekdays.insert(wd) }
                        } label: {
                            Text(label)
                                .font(.caption2.bold())
                                .foregroundColor(on ? .white : .primary)
                                .frame(width: 30, height: 24)
                                .background(on ? GodaTheme.royalBlue : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if form.frequency == .monthly {
                Stepper("Chạy vào ngày \(form.dayOfMonth) hàng tháng (tự khớp ngày cuối tháng nếu tháng ít ngày hơn)", value: $form.dayOfMonth, in: 1...31)
                    .font(.caption)
            } else if form.frequency == .yearly {
                HStack(spacing: 14) {
                    Stepper("Ngày: \(form.dayOfMonth)", value: $form.dayOfMonth, in: 1...31)
                    Stepper("Tháng: \(form.monthOfYear)", value: $form.monthOfYear, in: 1...12)
                }
                .font(.caption)
            }

            HStack(spacing: 14) {
                Picker("Phạm vi dữ liệu đọc lại", selection: $form.lookbackHours) {
                    Text("6 giờ qua").tag(6)
                    Text("24 giờ qua").tag(24)
                    Text("3 ngày qua").tag(72)
                    Text("7 ngày (1 tuần)").tag(168)
                    Text("30 ngày (1 tháng)").tag(720)
                    Text("90 ngày (1 quý)").tag(2160)
                }
                .frame(width: 240)

                Picker("Chèn nháp kết quả vào", selection: $form.deliveryTargetID) {
                    Text("Chỉ lưu Dashboard & Thông báo").tag("__NONE__")
                    ForEach(accounts.filter { !WorkIntelligenceEngine.isAIChatAccount($0) }) { acc in
                        Text("Soạn sẵn vào \(acc.name)").tag(acc.id.uuidString)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Yêu cầu cụ thể cho AI khi chạy nhiệm vụ này:")
                    .font(.caption.bold())
                    .foregroundColor(GodaTheme.navy)
                TextEditor(text: $form.customPrompt)
                    .font(.system(size: 12.5))
                    .frame(height: 78)
                    .padding(5)
                    .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.24)))
                Text("Ví dụ: \"Tổng hợp số liệu doanh thu theo chi nhánh, các vấn đề tồn đọng của kỹ thuật viên, và lập bảng 5 đầu việc ưu tiên tuần tới.\"")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 16) {
                Toggle("Chỉ phân tích Công việc", isOn: $form.workOnly).font(.caption)
                Toggle("Gộp họp GODA MiT", isOn: $form.includeMeetings).font(.caption)
                Toggle("Gộp tri thức ChatGPT/Gemini", isOn: $form.includeAIChats).font(.caption)
                Toggle("Báo Noti khi xong", isOn: $form.notifyWhenDone).font(.caption)
            }

            Toggle("Chỉ quét các nhóm/mail đã ghim trong Watchlist", isOn: $form.includeOnlyPinned).font(.caption)

            HStack {
                Spacer()
                Button("Hủy") { dismiss() }
                Button(existing == nil ? "Tạo tự động hóa" : "Lưu thay đổi") {
                    let targetUUID = UUID(uuidString: form.deliveryTargetID)
                    let saved = DigestSchedule(
                        id: existing?.id ?? UUID(),
                        name: form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? form.frequency.rawValue : form.name.trimmingCharacters(in: .whitespacesAndNewlines),
                        enabled: existing?.enabled ?? true,
                        frequency: form.frequency,
                        hour: form.hour,
                        minute: form.minute,
                        intervalHours: form.intervalHours,
                        weekdays: Array(form.weekdays).sorted(),
                        dayOfMonth: form.dayOfMonth,
                        monthOfYear: form.monthOfYear,
                        lookbackHours: form.lookbackHours,
                        includeOnlyPinned: form.includeOnlyPinned,
                        accountIDs: existing?.accountIDs ?? [],
                        customPrompt: form.customPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                        includeMeetings: form.includeMeetings,
                        includeAIChats: form.includeAIChats,
                        workOnly: form.workOnly,
                        deliveryTargetAccountID: targetUUID,
                        lastRunAt: existing?.lastRunAt,
                        lastStatusSummary: existing?.lastStatusSummary ?? "",
                        notifyWhenDone: form.notifyWhenDone
                    )
                    onSave(saved)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(GodaTheme.royalBlue)
            }
        }
        .padding(20)
        .frame(width: 580)
        .onAppear {
            guard let ex = existing else { return }
            form.name = ex.name
            form.frequency = ex.frequency
            form.hour = ex.hour
            form.minute = ex.minute
            form.intervalHours = ex.intervalHours
            form.weekdays = Set(ex.weekdays.isEmpty ? [2] : ex.weekdays)
            form.dayOfMonth = ex.dayOfMonth
            form.monthOfYear = ex.monthOfYear
            form.lookbackHours = ex.lookbackHours
            form.includeOnlyPinned = ex.includeOnlyPinned
            form.workOnly = ex.workOnly
            form.includeMeetings = ex.includeMeetings
            form.includeAIChats = ex.includeAIChats
            form.notifyWhenDone = ex.notifyWhenDone
            form.customPrompt = ex.customPrompt
            form.deliveryTargetID = ex.deliveryTargetAccountID?.uuidString ?? "__NONE__"
        }
    }

    private func presetChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.bold())
                .foregroundColor(GodaTheme.navy)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(GodaTheme.goldTint, in: Capsule())
                .overlay(Capsule().stroke(GodaTheme.gold.opacity(0.55)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Work Memory Studio View (Tab 2)

struct WorkMemoryStudioView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var vm: WorkDashboardViewModel

    var body: some View {
        let maturity = vm.analytics?.memoryMaturityScore ?? 10
        let days = vm.analytics?.memoryDaysCount ?? 1
        let userName = app.userGreetingName.isEmpty ? "bạn" : app.userGreetingName

        VStack(alignment: .leading, spacing: 16) {
            // Header + Maturity bar
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "brain.head.profile")
                        .font(.title2)
                        .foregroundColor(GodaTheme.goldBronze)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trí nhớ Công việc AI của \(userName) (Lưu 100% cục bộ)")
                            .font(.headline)
                            .foregroundColor(GodaTheme.navy)
                        Text("Mỗi ngày GODA AI tự học thêm từ tin công việc, biên bản họp GODA MiT và các cuộc trò chuyện ChatGPT/Gemini/Claude để hiểu sâu vai trò, thói quen và đưa ra quyết định nhanh hơn.")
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

                let breakdown = vm.analytics?.memoryMaturityBreakdown
                let stageLabel = breakdown?.stageLabel ?? "Mới khởi tạo"
                let cleanInsightsCount = vm.analytics?.aiChatInsights.count
                    ?? vm.memory.aiChatInsights.filter { !WorkIntelligenceEngine.isPersonalAIChatTopic($0.topic) }.count

                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text("Độ hiểu công việc: \(maturity)%")
                            .font(.caption.bold())
                            .foregroundColor(GodaTheme.navy)
                        Text(stageLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(GodaTheme.goldText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(GodaTheme.gold.opacity(0.22), in: Capsule())
                    }
                    ProgressView(value: Double(maturity), total: 100)
                        .tint(GodaTheme.goldBronze)
                    Text("\(days)/30 ngày • \(vm.memory.totalLearnCycles) lần học • \(cleanInsightsCount) tri thức việc")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if let breakdown {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 8)], spacing: 8) {
                        ForEach(breakdown.pillars) { p in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(p.label)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text("\(p.score)/\(p.maxScore)")
                                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                        .foregroundColor(GodaTheme.navy)
                                }
                                ProgressView(value: Double(p.score), total: Double(max(1, p.maxScore)))
                                    .tint(GodaTheme.royalBlue.opacity(0.8))
                                    .scaleEffect(x: 1, y: 0.72, anchor: .center)
                                Text(p.detail)
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.14)))
                        }
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption2)
                            .foregroundColor(GodaTheme.royalBlue)
                        Text(breakdown.nextMilestoneHint)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(14)
            .background(GodaTheme.goldTint.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(GodaTheme.gold.opacity(0.5)))

            // 0. Adaptive Persona & Periodic Check-in Studio (with Safe New-User Sandbox Test!)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "person.badge.shield.checkmark.fill")
                        .foregroundColor(GodaTheme.royalBlue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hồ sơ Khảo sát & Hỏi nhanh Định kỳ (\(vm.memory.pulseAnswers.count) lần trả lời)")
                            .font(.subheadline.bold())
                            .foregroundColor(GodaTheme.navy)
                        Text("AI định kỳ hỏi 1 câu dễ chọn (hỗ trợ nói giọng nói tiếng Việt) để hiểu sâu gu quyết định & vai trò của \(userName).")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            vm.refreshDuePulseQuestion(forceNext: true)
                        }
                    } label: {
                        Label("Hỏi thử 1 câu ngay", systemImage: "mic.badge.plus")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                    .controlSize(.small)

                    Button {
                        app.onboardingPreviewSandbox = true
                        app.showOnboardingSheet = true
                    } label: {
                        Label("Xem thử Người mới", systemImage: "flask.fill")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Mở mô phỏng 100% màn hình khảo sát dành cho người dùng mới cài (không ghi đè dữ liệu thật)")

                    Button {
                        app.onboardingPreviewSandbox = false
                        app.showOnboardingSheet = true
                    } label: {
                        Text("Làm lại khảo sát")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let activeQ = vm.activePulseQuestion {
                    PeriodicPulseCardView(question: activeQ, vm: vm)
                }

                let p = vm.memory.persona
                if p.isPopulated || !p.decisionStyle.isEmpty || !p.managementStyle.isEmpty || !p.minutesStyle.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), spacing: 8)], spacing: 8) {
                        if !p.roleCategory.isEmpty { personaTag("Vai trò", p.roleCategory, "briefcase.fill") }
                        if !p.assistantStyle.isEmpty { personaTag("Gu trợ lý", p.assistantStyle, "sparkles") }
                        if !p.decisionStyle.isEmpty { personaTag("Kiểu quyết định", p.decisionStyle, "scale.3d") }
                        if !p.managementStyle.isEmpty { personaTag("Vận hành", p.managementStyle, "person.3.fill") }
                        if !p.minutesStyle.isEmpty { personaTag("Chuẩn biên bản", p.minutesStyle, "doc.richtext") }
                        if !p.peakFocusWindow.isEmpty { personaTag("Giờ tập trung", p.peakFocusWindow, "clock.fill") }
                    }
                }

                if !vm.memory.pulseAnswers.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Lịch sử trả lời gần đây:")
                            .font(.caption2.bold())
                            .foregroundColor(.secondary)
                        ForEach(vm.memory.pulseAnswers.prefix(4)) { ans in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: ans.answeredViaVoice ? "mic.fill" : "checkmark.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(ans.answeredViaVoice ? GodaTheme.goldBronze : .green)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("[\(ans.dimension)] \(ans.selectedOptionLabel ?? "")\(ans.freeTextOrVoice.isEmpty ? "" : (ans.selectedOptionLabel == nil ? ans.freeTextOrVoice : " — \(ans.freeTextOrVoice)"))")
                                        .font(.caption)
                                        .foregroundColor(.primary)
                                    Text(ans.questionText)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

            // 1. User Role Summary
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("1. Vai trò & Ngữ cảnh công việc của \(userName)")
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
                Text("Gợi ý: mô tả ngắn vị trí, khối/nhóm phụ trách và việc ưu tiên nhất (vd: \"Quản lý Khối Kinh doanh / Agency, ưu tiên báo cáo KPI, doanh thu chi nhánh, báo giá & lịch họp Ban Điều Hành\").")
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
                    Text("Chưa có quy tắc nào. Khi bấm \"Bỏ qua\" 2 lần trên một nhóm nhiễu hoặc tự thêm ở trên, AI sẽ ghi nhớ vĩnh viễn.")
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

            // 4. Personal Thread Exclusions learned
            if !vm.memory.personalThreadKeys.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("4. Nhóm/luồng Cá nhân đã tách khỏi dữ liệu Công việc (\(vm.memory.personalThreadKeys.count))")
                        .font(.subheadline.bold())
                        .foregroundColor(GodaTheme.navy)
                    ForEach(vm.memory.personalThreadKeys, id: \.self) { key in
                        HStack {
                            Text(key.replacingOccurrences(of: "::", with: " › "))
                                .font(.caption)
                            Spacer()
                            Button("Bỏ lọc") {
                                vm.memory.personalThreadKeys.removeAll { $0 == key }
                                DatabaseStore.shared.saveWorkMemory(vm.memory)
                                vm.recompute(app: app)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(7)
                        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                .padding(14)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(20)
    }

    private func personaTag(_ label: String, _ value: String, _ icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundColor(GodaTheme.royalBlue)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(GodaTheme.navy)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.14)))
    }
}

// MARK: - Periodic Adaptive Micro-Pulse Card (1-Click Choice + Vietnamese Voice Input)

struct PeriodicPulseCardView: View {
    @EnvironmentObject var app: AppState
    let question: PulseQuestion
    @ObservedObject var vm: WorkDashboardViewModel
    @StateObject private var voice = QuickVoiceDictationController()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: question.icon)
                        .font(.system(size: 11, weight: .bold))
                    Text("Hỏi nhanh hiểu sâu • \(question.dimension)")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .foregroundColor(GodaTheme.royalBlue)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color(hex: "#EFF6FF"), in: Capsule())

                Spacer()

                Button("Để sau (2 ngày)") {
                    voice.stop()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.snoozePulse(app: app)
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundColor(.secondary)

                Button {
                    voice.stop()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.skipPulse(app: app)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Bỏ qua câu hỏi này")
            }

            Text(question.renderedPrompt(userName: app.userGreetingName))
                .font(.system(size: 13.5, weight: .bold))
                .foregroundColor(GodaTheme.navy)

            Text(question.hint)
                .font(.caption2)
                .foregroundColor(.secondary)

            // Quick 1-click choice chips
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                ForEach(question.options) { opt in
                    let isSelected = vm.pulseSelectedOptionID == opt.id
                    Button {
                        if vm.pulseFreeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !voice.isListening {
                            // Instant 1-tap answer!
                            voice.stop()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                vm.submitPulseAnswer(option: opt, freeText: "", viaVoice: false, app: app)
                            }
                        } else {
                            vm.pulseSelectedOptionID = (isSelected ? nil : opt.id)
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: opt.icon)
                                .font(.system(size: 11.5))
                                .foregroundColor(isSelected ? .white : GodaTheme.royalBlue)
                            Text(opt.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(isSelected ? .white : .primary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            isSelected ? GodaTheme.royalBlue : Color(NSColor.windowBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 9)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(isSelected ? GodaTheme.royalBlue : GodaTheme.royalBlue.opacity(0.22), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Optional Voice or Custom Text Input Row
            if question.allowVoiceFreeText {
                HStack(spacing: 8) {
                    TextField("Hoặc gõ / bấm 🎙 Nói nhanh ý riêng của bạn…", text: $vm.pulseFreeText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit { submitCustom() }

                    Button {
                        voice.toggle(
                            existingText: vm.pulseFreeText,
                            isMeetingRecording: app.meetingRecorder.isRecording
                        ) { spoken in
                            vm.pulseFreeText = spoken
                            vm.pulseUsedVoice = true
                        }
                    } label: {
                        Label(voice.isListening ? "Dừng nói" : "Nói", systemImage: voice.isListening ? "stop.circle.fill" : "mic.fill")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(voice.isListening ? .red : GodaTheme.goldBronze)
                    .controlSize(.small)
                    .help("Trả lời nhanh bằng giọng nói tiếng Việt")

                    Button("Lưu câu trả lời") {
                        submitCustom()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                    .controlSize(.small)
                    .disabled(vm.pulseFreeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && vm.pulseSelectedOptionID == nil)
                }

                if !voice.statusNote.isEmpty {
                    HStack(spacing: 5) {
                        if voice.isListening {
                            Circle().fill(Color.red).frame(width: 6, height: 6)
                        }
                        Text(voice.statusNote)
                            .font(.caption2)
                            .foregroundColor(voice.isListening ? .red : .secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [Color(hex: "#F8FAFF"), GodaTheme.goldTint.opacity(0.45)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(GodaTheme.royalBlue.opacity(0.24), lineWidth: 1)
        )
        .onDisappear {
            voice.stop()
        }
    }

    private func submitCustom() {
        voice.stop()
        let selectedOpt = question.options.first(where: { $0.id == vm.pulseSelectedOptionID })
        let clean = vm.pulseFreeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selectedOpt != nil || !clean.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.16)) {
            vm.submitPulseAnswer(option: selectedOpt, freeText: clean, viaVoice: vm.pulseUsedVoice, app: app)
        }
    }
}
