import AppKit
import SwiftUI

final class BriefingViewModel: ObservableObject {
    @Published var workspaceTab: GodaAIWorkspaceTab = .dashboard
    @Published var lookbackHours: Int = 24
    @Published var includeOnlyPinned: Bool = false
    @Published var selectedScopeAccountID: UUID? = nil // nil = ALL accounts
    @Published var scannedThreadsByAccount: [UUID: [ScannedThread]] = [:]
    @Published var isScanningGroups: Bool = false
    @Published var showAddSchedule: Bool = false
    @Published var editingSchedule: DigestSchedule? = nil
    @Published var opsPushResult: String?
    @Published var deleteReportCandidate: DigestReport?
    @Published var expandedActionIDs: Set<UUID> = []
    @Published var expandedRiskIDs: Set<UUID> = []
    @Published var expandedThreadIDs: Set<UUID> = []
}

final class ScheduleEditorModel: ObservableObject {
    @Published var name = "Tóm tắt đầu ngày"
    @Published var frequency: ScheduleFrequency = .dailyMorning
    @Published var hour = 8
    @Published var minute = 0
    @Published var intervalHours = 4
    @Published var lookbackHours = 24
    @Published var onlyPinned = false
}

struct BriefingView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var digest: DigestManager
    @StateObject private var vm = BriefingViewModel()
    @StateObject private var dashVM = WorkDashboardViewModel()

    private var targetAccounts: [ChatAccount] {
        if let id = vm.selectedScopeAccountID,
           let single = app.config.accounts.first(where: { $0.id == id }) {
            return [single]
        }
        return app.config.accounts.filter(\.includeInDigest)
    }

    private var scopeTitle: String {
        if let id = vm.selectedScopeAccountID,
           let single = app.config.accounts.first(where: { $0.id == id }) {
            return single.name
        }
        return "Tất cả (\(app.config.accounts.filter(\.includeInDigest).count))"
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    runNowCard
                    watchlistCard
                    schedulesCard
                    historyCard
                }
                .padding(14)
            }
            .frame(width: CGFloat(app.config.aiPanelWidth))
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45))

            VerticalDragDivider(
                value: $app.config.aiPanelWidth,
                range: 270...480,
                resetValue: 330,
                onEnded: { app.saveConfig() }
            )

            VStack(spacing: 0) {
                // Sleek top mode bar: Dashboard (default!) | Briefing Detail | Work Memory
                HStack(spacing: 8) {
                    ForEach(GodaAIWorkspaceTab.allCases) { tab in
                        let selected = vm.workspaceTab == tab
                        Button {
                            vm.workspaceTab = tab
                            if tab == .dashboard || tab == .memory {
                                dashVM.reload(app: app)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text(tab.title)
                                    .font(.system(size: 12, weight: selected ? .bold : .medium))
                            }
                            .foregroundColor(selected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? GodaTheme.navy : Color.secondary.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if vm.workspaceTab == .dashboard {
                        Button {
                            dashVM.reload(app: app)
                            app.showToast("Đã làm mới dữ liệu Dashboard")
                        } label: {
                            Label("Làm mới", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.55))

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if digest.isRunning {
                            HStack(spacing: 10) {
                                ProgressView().scaleEffect(0.8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("GODA AI đang xử lý…")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundColor(GodaTheme.navy)
                                    Text(digest.statusText.isEmpty ? "Đang quét hội thoại và phân tích…" : digest.statusText)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .padding(14)
                            .background(GodaTheme.goldTint, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(GodaTheme.gold, lineWidth: 1.5))
                            .padding(.horizontal, 20)
                            .padding(.top, 16)
                        }

                        switch vm.workspaceTab {
                        case .dashboard:
                            WorkDashboardContentView(
                                vm: dashVM,
                                onOpenMemoryTab: {
                                    dashVM.reload(app: app)
                                    vm.workspaceTab = .memory
                                },
                                onOpenBriefingTab: {
                                    vm.workspaceTab = .briefing
                                }
                            )
                        case .briefing:
                            if let report = digest.selectedReport {
                                reportDetail(report)
                                    .padding(20)
                            } else if !digest.isRunning {
                                emptyBriefingState
                                    .padding(40)
                            }
                        case .memory:
                            WorkMemoryStudioView(vm: dashVM)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(Color(NSColor.windowBackgroundColor))
            .onAppear {
                dashVM.reload(app: app)
            }
            .onChange(of: digest.reports.count) { _, _ in
                dashVM.recompute(app: app)
            }
            .onChange(of: app.meetingsRevision) { _, _ in
                dashVM.recompute(app: app)
            }
            .onChange(of: app.followUps.count) { _, _ in
                dashVM.recompute(app: app)
            }
        }
        .sheet(isPresented: $vm.showAddSchedule) {
            AutomationEditorSheet(
                existing: vm.editingSchedule,
                accounts: app.config.accounts,
                onSave: { newSch in
                    if let idx = app.config.schedules.firstIndex(where: { $0.id == newSch.id }) {
                        app.config.schedules[idx] = newSch
                    } else {
                        app.config.schedules.append(newSch)
                    }
                    app.saveConfig()
                    app.showToast("Đã lưu nhiệm vụ tự động \"\(newSch.name)\"")
                }
            )
        }
        .alert("Xóa bản tin?", isPresented: Binding(
            get: { vm.deleteReportCandidate != nil },
            set: { if !$0 { vm.deleteReportCandidate = nil } }
        )) {
            Button("Hủy", role: .cancel) { vm.deleteReportCandidate = nil }
            Button("Xóa", role: .destructive) {
                if let r = vm.deleteReportCandidate {
                    let title = r.title
                    digest.deleteReport(r.id)
                    vm.deleteReportCandidate = nil
                    app.showToast("Đã xóa bản tin \"\(title)\"")
                }
            }
        } message: {
            Text("Bản tin \"\(vm.deleteReportCandidate?.title ?? "")\" sẽ bị xóa khỏi lịch sử trên máy.")
        }
    }

    private var runNowCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "sparkles")
                    .foregroundColor(Color(hex: "#F0B55C"))
                Text("GODA AI — Tóm tắt")
                    .font(.headline)
            }
            Text("Chọn tóm tắt **Tất cả** hoặc **tách riêng từng tài khoản** Zalo, Telegram, Messenger, FPT Chat, Outlook…")
                .font(.caption)
                .foregroundColor(.secondary)

            // Account scope chip bar (All OR single account!)
            VStack(alignment: .leading, spacing: 4) {
                Text("Phạm vi tài khoản:").font(.caption.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        scopeChip(label: "Tất cả", colorHex: "#1E40AF", isSelected: vm.selectedScopeAccountID == nil) {
                            vm.selectedScopeAccountID = nil
                        }
                        ForEach(app.config.accounts) { acc in
                            scopeChip(label: acc.name, colorHex: acc.colorHex, isSelected: vm.selectedScopeAccountID == acc.id) {
                                vm.selectedScopeAccountID = acc.id
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            HStack {
                Text("Khoảng thời gian:").font(.caption.bold())
                Picker("", selection: $vm.lookbackHours) {
                    Text("12 giờ").tag(12)
                    Text("24 giờ").tag(24)
                    Text("3 ngày").tag(72)
                    Text("7 ngày").tag(168)
                }
                .labelsHidden()
                .controlSize(.small)
            }

            Toggle("Chỉ lấy nhóm/mail đã ghim", isOn: $vm.includeOnlyPinned)
                .font(.caption)
            Toggle("Gộp biên bản họp GODA MiT", isOn: $app.config.aiSettings.includeMeetingsInGodaAI)
                .font(.caption)
                .onChange(of: app.config.aiSettings.includeMeetingsInGodaAI) { _, _ in app.saveConfig() }

            // Per-account AI engine picker when a single account chip is selected!
            if let sid = vm.selectedScopeAccountID,
               let acc = app.config.accounts.first(where: { $0.id == sid }) {
                HStack(spacing: 6) {
                    Image(systemName: (acc.preferredAIMode ?? app.config.aiSettings.preferredMode).isCloud ? "cloud.fill" : "desktopcomputer")
                        .font(.system(size: 10))
                        .foregroundColor((acc.preferredAIMode ?? app.config.aiSettings.preferredMode).isCloud ? .orange : .green)
                    Text("AI cho \(acc.name):")
                        .font(.system(size: 11, weight: .semibold))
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
                                    app.showToast("Đã bật Cloud OK cho \(acc.name) (\(mode.rawValue))")
                                }
                            }
                            app.updateAccount(copy)
                        }
                    )) {
                        Text("Theo mặc định chung").tag("__DEFAULT__")
                        ForEach(AIProviderMode.allCases) { m in
                            Text(m.rawValue).tag(m.rawValue)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.mini)
                }
            } else {
                let engineBadge = app.config.aiSettings.preferredMode.rawValue
                HStack(spacing: 4) {
                    Image(systemName: app.config.aiSettings.preferredMode.isCloud ? "cloud.fill" : "desktopcomputer")
                        .font(.system(size: 10))
                    Text("Engine chung: \(engineBadge)")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundColor(app.config.aiSettings.preferredMode.isCloud ? .orange : .green)
            }

            Button {
                let accountsSnapshot = targetAccounts
                let isSingleExplicit = (vm.selectedScopeAccountID != nil)
                let label = isSingleExplicit
                    ? "\(scopeTitle) • \(vm.lookbackHours <= 24 ? "\(vm.lookbackHours)h" : "\(vm.lookbackHours / 24) ngày")"
                    : "Tất cả • \(vm.lookbackHours <= 24 ? "\(vm.lookbackHours)h" : "\(vm.lookbackHours / 24) ngày")"
                app.showToast("Đang bắt đầu tóm tắt \(scopeTitle)…")
                vm.workspaceTab = .briefing
                Task {
                    _ = await app.digest.runDigest(
                        accounts: accountsSnapshot,
                        watchedThreads: app.config.watchedThreads,
                        pool: app.pool,
                        aiSettings: app.config.aiSettings,
                        periodLabel: label,
                        lookbackHours: vm.lookbackHours,
                        includeOnlyPinned: vm.includeOnlyPinned,
                        sweepLiveWebViews: true,
                        explicitAccounts: isSingleExplicit,
                        workOnly: app.config.dashboardWorkOnlyFilter,
                        userGreetingName: app.userGreetingName
                    )
                }
            } label: {
                HStack {
                    if app.digest.isRunning {
                        ProgressView().scaleEffect(0.6).frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "play.fill")
                    }
                    Text(app.digest.isRunning ? "Đang quét & phân tích…" : "Tóm tắt: \(scopeTitle)")
                        .fontWeight(.semibold)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(hex: "#1E40AF"))
            .disabled(app.digest.isRunning || targetAccounts.isEmpty)

            Text("Đã lưu cục bộ: \(DatabaseStore.shared.messageCount()) tin nhắn/email")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(12)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.16)))
    }

    private func scopeChip(label: String, colorHex: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .white : .primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(isSelected ? Color(hex: colorHex) : Color.secondary.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var watchlistCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Watchlist (Tách riêng từng acc)")
                    .font(.subheadline.bold())
                Spacer()
                Button {
                    Task { await scanAllAccountGroups() }
                } label: {
                    if vm.isScanningGroups {
                        ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
                    } else {
                        Label("Dò nhóm", systemImage: "magnifyingglass")
                            .font(.caption2)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            ForEach(app.config.accounts) { acc in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { acc.includeInDigest },
                            set: { val in
                                var copy = acc; copy.includeInDigest = val; app.updateAccount(copy)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)

                        Circle()
                            .fill(Color(hex: acc.colorHex))
                            .frame(width: 10, height: 10)
                        Text(acc.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Spacer()

                        Button {
                            vm.selectedScopeAccountID = acc.id
                            vm.workspaceTab = .briefing
                            app.showToast("Đang bắt đầu tóm tắt riêng \(acc.name)…")
                            Task {
                                _ = await app.digest.runDigest(
                                    accounts: [acc],
                                    watchedThreads: app.config.watchedThreads,
                                    pool: app.pool,
                                    aiSettings: app.config.aiSettings,
                                    periodLabel: "\(acc.name) • \(vm.lookbackHours <= 24 ? "\(vm.lookbackHours)h" : "\(vm.lookbackHours / 24) ngày")",
                                    lookbackHours: vm.lookbackHours,
                                    includeOnlyPinned: vm.includeOnlyPinned,
                                    sweepLiveWebViews: true,
                                    explicitAccounts: true,
                                    workOnly: app.config.dashboardWorkOnlyFilter,
                                    userGreetingName: app.userGreetingName
                                )
                            }
                        } label: {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10))
                                .foregroundColor(Color(hex: "#1E40AF"))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(app.digest.isRunning)
                        .help("Tóm tắt riêng tài khoản \(acc.name)")

                        Image(systemName: acc.allowCloudAI ? "cloud" : "lock.fill")
                            .font(.system(size: 10))
                            .foregroundColor(acc.allowCloudAI ? .orange : .green)
                            .help(acc.allowCloudAI ? "Cho phép Cloud AI (đã lọc PII)" : "Chỉ AI Local")
                    }

                    let pinned = app.config.watchedThreads.filter { $0.accountID == acc.id }
                    if !pinned.isEmpty {
                        ForEach(pinned) { wt in
                            HStack(spacing: 4) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundColor(Color(hex: "#F0B55C"))
                                Text(wt.threadTitle)
                                    .font(.caption2)
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    app.togglePinThread(accountID: acc.id, threadID: wt.threadID, threadTitle: wt.threadTitle)
                                } label: {
                                    Image(systemName: "xmark").font(.system(size: 8.5)).foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.leading, 22)
                        }
                    }

                    if let candidates = vm.scannedThreadsByAccount[acc.id], !candidates.isEmpty {
                        ForEach(candidates.prefix(8)) { th in
                            let alreadyPinned = app.config.watchedThreads.contains(where: { $0.accountID == acc.id && $0.threadID == th.threadId })
                            if !alreadyPinned {
                                Button {
                                    app.togglePinThread(accountID: acc.id, threadID: th.threadId, threadTitle: th.threadTitle)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus.circle").font(.system(size: 9))
                                        Text(th.threadTitle).font(.caption2).lineLimit(1)
                                        Spacer()
                                        if th.unread > 0 {
                                            Text("\(th.unread)").font(.system(size: 9, weight: .bold)).foregroundColor(Color(hex: "#1E40AF"))
                                        }
                                    }
                                    .foregroundColor(.secondary)
                                    .padding(.leading, 22)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.16)))
    }

    private var schedulesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tự động hóa theo lịch")
                    .font(.subheadline.bold())
                Spacer()
                Button {
                    vm.editingSchedule = nil
                    vm.showAddSchedule = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if app.config.schedules.isEmpty {
                Text("Chưa có lịch tự động nào — bấm '+' để tạo báo cáo theo giờ/ngày/tuần/tháng/năm.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else {
                ForEach(app.config.schedules.indices, id: \.self) { idx in
                    let sch = app.config.schedules[idx]
                    HStack(spacing: 6) {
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

                        Button {
                            vm.editingSchedule = sch
                            vm.showAddSchedule = true
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(sch.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text(scheduleSubtitle(sch)).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            vm.workspaceTab = .briefing
                            Task {
                                _ = await app.digest.runAutomationTask(
                                    sch,
                                    accounts: app.config.accounts,
                                    watchedThreads: app.config.watchedThreads,
                                    pool: app.pool,
                                    aiSettings: app.config.aiSettings,
                                    userGreetingName: app.userGreetingName
                                )
                            }
                        } label: {
                            Image(systemName: "play.fill").font(.system(size: 9.5)).foregroundColor(GodaTheme.royalBlue)
                        }
                        .buttonStyle(.plain)
                        .disabled(app.digest.isRunning)
                        .help("Chạy thử ngay")

                        Button {
                            app.config.schedules.remove(at: idx)
                            app.saveConfig()
                        } label: {
                            Image(systemName: "trash").font(.system(size: 10)).foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.16)))
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lịch sử bản tin (\(digest.reports.count))")
                .font(.subheadline.bold())

            if digest.reports.isEmpty {
                Text("Chưa có bản tin nào.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(digest.reports.prefix(20)) { r in
                    let isSelected = (digest.selectedReport?.id == r.id)
                    HStack(spacing: 6) {
                        Button {
                            digest.selectedReportID = r.id
                            vm.workspaceTab = .briefing
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                    .foregroundColor(isSelected ? GodaTheme.navy : .primary)
                                    .lineLimit(1)
                                Text("\(formatDate(r.generatedAt)) • \(r.messageCount) tin")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            vm.deleteReportCandidate = r
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .padding(5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Xóa bản tin này")
                    }
                    .padding(7)
                    .background(isSelected ? Color(hex: "#1E40AF").opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? Color(hex: "#1E40AF").opacity(0.35) : Color.clear, lineWidth: 1)
                    )
                }
            }
        }
        .padding(12)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.16)))
    }

    private func reportDetail(_ report: DigestReport) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(report.title)
                        .font(.title2.bold())
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report.rawMarkdown, forType: .string)
                        app.showToast("Đã copy bản tin dạng Markdown")
                    } label: {
                        Label("Copy Markdown", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)

                    if OwnerAccess.isOwner && !app.config.aiSettings.godaOpsBaseURL.isEmpty {
                        Button {
                            Task {
                                let msgs = DatabaseStore.shared.fetchMessages(since: report.generatedAt.addingTimeInterval(-86400), limit: 80)
                                let res = await app.digest.pushToGodaOps(
                                    baseURL: app.config.aiSettings.godaOpsBaseURL,
                                    groupName: report.title,
                                    messages: msgs
                                )
                                vm.opsPushResult = res.info
                                app.showToast(res.info)
                            }
                        } label: {
                            Label("Đẩy GODA OPS", systemImage: "arrow.up.forward.app")
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 10) {
                    Label(formatDate(report.generatedAt), systemImage: "clock")
                    Label("\(report.messageCount) tin", systemImage: "bubble.left.and.bubble.right")
                    Label(report.engineUsed, systemImage: report.engineUsed.lowercased().contains("local") || report.engineUsed.lowercased().contains("offline") ? "lock.shield.fill" : "cpu")
                    if report.redactedForCloud {
                        Label("Đã lọc PII", systemImage: "checkmark.shield.fill").foregroundColor(.green)
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)

                if !report.accountNames.isEmpty {
                    Text("Nguồn: \(report.accountNames.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if let opsPushResult = vm.opsPushResult {
                    Text(opsPushResult).font(.caption).foregroundColor(Color(hex: "#1E40AF"))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(report.headline)
                    .font(.system(size: 16, weight: .semibold))
                Text(report.executiveSummary)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Quick Decision / Triage Summary Row (especially helpful for Outlook email digests!)
                let replyCount = report.threadSummaries.filter(\.needsReply).count
                let fyiCount = report.threadSummaries.filter { !$0.needsReply }.count
                HStack(spacing: 8) {
                    triagePill(label: "Cần trả lời: \(replyCount)", color: replyCount > 0 ? .red : .secondary)
                    triagePill(label: "Việc cần làm: \(report.actionItems.count)", color: report.actionItems.isEmpty ? .green : GodaTheme.royalBlue)
                    triagePill(label: "Rủi ro: \(report.risks.count)", color: report.risks.isEmpty ? .secondary : .orange)
                    triagePill(label: "FYI / Đã xong: \(fyiCount)", color: .secondary)
                }
                .padding(.top, 2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [Color(hex: "#1E40AF").opacity(0.10), Color(hex: "#F0B55C").opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: "#1E40AF").opacity(0.22)))

            sectionCard(
                title: report.actionItems.isEmpty ? "Việc cần xử lý (0)" : "Việc cần xử lý (\(report.actionItems.count)) — bấm để xem chi tiết & mở nguồn",
                icon: "checklist",
                tint: report.actionItems.isEmpty ? .green : Color(hex: "#1E40AF")
            ) {
                if report.actionItems.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        Text("Không có đầu việc bắt buộc cần xử lý — các email/nhóm này đều là thông báo (FYI/CC) hoặc ticket đã hoàn tất.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(report.actionItems) { item in
                            let expanded = vm.expandedActionIDs.contains(item.id)
                            VStack(alignment: .leading, spacing: 6) {
                                Button {
                                    if expanded { vm.expandedActionIDs.remove(item.id) }
                                    else { vm.expandedActionIDs.insert(item.id) }
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(item.priority == "high" ? Color.red : (item.priority == "medium" ? GodaTheme.gold : Color.blue))
                                            .frame(width: 8, height: 8)
                                            .padding(.top, 5)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(.primary)
                                                .multilineTextAlignment(.leading)
                                            HStack(spacing: 8) {
                                                Text("\(item.accountName) › \(item.sourceThread)")
                                                Text("• \(item.owner)")
                                                if let due = item.dueDate {
                                                    Text("• Hạn: \(due)").foregroundColor(.red).fontWeight(.semibold)
                                                }
                                            }
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if expanded {
                                    let resolvedAccount = item.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? (report.accountNames.first ?? "Chat")
                                        : item.accountName
                                    VStack(alignment: .leading, spacing: 6) {
                                        if let excerpt = findSourceExcerpt(for: item, report: report) {
                                            Text("Trích từ tin gốc:")
                                                .font(.caption2.bold())
                                                .foregroundColor(GodaTheme.goldText)
                                            Text(excerpt)
                                                .font(.caption)
                                                .foregroundColor(.primary.opacity(0.88))
                                                .textSelection(.enabled)
                                        } else {
                                            Text("Không tìm thấy tin gốc khớp trực tiếp với đầu việc này — nên bấm Tóm tắt lại để làm mới dữ liệu.")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        HStack(spacing: 8) {
                                            Button {
                                                app.jumpToSource(
                                                    accountName: resolvedAccount,
                                                    fallbackAccountNames: report.accountNames,
                                                    threadTitle: item.sourceThread,
                                                    searchHint: item.searchHint ?? item.sourceThread
                                                )
                                            } label: {
                                                Label("Mở trong \(resolvedAccount)", systemImage: "arrow.up.right.square.fill")
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .tint(GodaTheme.royalBlue)
                                            .controlSize(.small)

                                            Button("Copy tiêu đề") {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(item.title, forType: .string)
                                                app.showToast("Đã copy đầu việc")
                                            }
                                            .controlSize(.small)

                                            Button("Nhắc 24h") {
                                                let accID = app.config.accounts.first(where: { $0.name == item.accountName })?.id
                                                app.addFollowUp(
                                                    title: item.title,
                                                    accountID: accID,
                                                    accountName: item.accountName,
                                                    threadTitle: item.sourceThread,
                                                    note: item.detail ?? "",
                                                    inHours: 24
                                                )
                                                app.showToast("Đã thêm vào 'Chờ họ rep' (nhắc sau 24h)")
                                            }
                                            .controlSize(.small)

                                            Button("Reminders") {
                                                Task {
                                                    let res = await RemindersBridge.pushReminder(
                                                        title: item.title,
                                                        notes: "[\(item.accountName) • \(item.sourceThread)] \(item.detail ?? "")",
                                                        dueDateString: item.dueDate
                                                    )
                                                    app.showToast(res.message)
                                                }
                                            }
                                            .controlSize(.small)
                                        }
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(GodaTheme.goldTint, in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            if item.id != report.actionItems.last?.id { Divider().opacity(0.5) }
                        }
                    }
                }
            }

            if !report.risks.isEmpty {
                sectionCard(title: "Rủi ro / Điểm nghẽn (\(report.risks.count))", icon: "exclamationmark.triangle.fill", tint: .orange) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(report.risks) { rk in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(rk.title).font(.system(size: 13, weight: .semibold))
                                    Spacer()
                                    Button {
                                        app.jumpToSource(
                                            accountName: report.accountNames.first ?? "",
                                            fallbackAccountNames: report.accountNames,
                                            threadTitle: rk.sourceThread
                                        )
                                    } label: {
                                        Label("Mở nguồn", systemImage: "arrow.up.right")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                Text(rk.detail).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                                Text(rk.sourceThread).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            if !report.threadSummaries.isEmpty {
                sectionCard(title: "Chi tiết theo nhóm / hộp thư (\(report.threadSummaries.count))", icon: "tray.full.fill", tint: GodaTheme.navy) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(report.threadSummaries) { t in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("\(t.accountName) — \(t.threadTitle)")
                                        .font(.system(size: 13, weight: .semibold))
                                    if t.needsReply {
                                        Text("Cần trả lời")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.red, in: Capsule())
                                    } else {
                                        Text("Chỉ để biết / Đã xong")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundColor(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.secondary.opacity(0.12), in: Capsule())
                                    }
                                    Spacer()
                                    Button {
                                        app.jumpToSource(
                                            accountName: t.accountName,
                                            fallbackAccountNames: report.accountNames,
                                            threadTitle: t.threadTitle
                                        )
                                    } label: {
                                        Label("Mở đích", systemImage: "arrow.up.right.square")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    if t.messageCount > 0 {
                                        Text("\(t.messageCount) tin").font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                Text(t.tldr).font(.system(size: 12.5)).foregroundColor(.primary.opacity(0.9)).textSelection(.enabled)
                                ForEach(t.keyPoints, id: \.self) { kp in
                                    Text("• \(kp)").font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                                }
                            }
                            if t.id != report.threadSummaries.last?.id { Divider() }
                        }
                    }
                }
            }

            sectionCard(title: "Gợi ý trả lời nhanh", icon: "text.bubble.fill", tint: report.suggestedReplies.isEmpty ? .secondary : Color(hex: "#10B981")) {
                if report.suggestedReplies.isEmpty {
                    Text("Không cần phản hồi bắt buộc cho đợt bản tin này.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(report.suggestedReplies) { sr in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(sr.sourceThread) • \(sr.tone)")
                                        .font(.caption.bold())
                                        .foregroundColor(.secondary)
                                    Text(sr.text).font(.system(size: 12.5))
                                }
                                Spacer()
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(sr.text, forType: .string)
                                    app.showToast("Đã copy gợi ý trả lời")
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            if !report.collectedLinks.isEmpty {
                sectionCard(title: "Link & Tài liệu thu thập (\(report.collectedLinks.count))", icon: "link", tint: Color(hex: "#6366F1")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(report.collectedLinks, id: \.self) { link in
                            Button {
                                if let url = URL(string: link) { NSWorkspace.shared.open(url) }
                            } label: {
                                Text(link)
                                    .font(.caption)
                                    .foregroundColor(Color(hex: "#1E40AF"))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func triagePill(label: String, color: Color) -> some View {
        Text(label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.11), in: Capsule())
    }

    private func sectionCard<Content: View>(title: String, icon: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundColor(tint)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.14)))
    }

    private var emptyBriefingState: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 46))
                .foregroundColor(Color(hex: "#1E40AF").opacity(0.7))
            Text("Chưa có bản tin GODA AI nào")
                .font(.title3.bold())
            Text("1. Đăng nhập Zalo, Telegram, Messenger, FPT Chat, Outlook ở thanh bên.\n2. Chọn **Tất cả** hoặc **từng tài khoản riêng**, bấm \"Dò nhóm\" để ghim các nhóm quan trọng.\n3. Bấm **Tóm tắt** hoặc đặt lịch tự động đầu ngày / đầu tuần.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .font(.callout)
        }
        .frame(maxWidth: .infinity)
    }

    private func findSourceExcerpt(for item: DigestActionItem, report: DigestReport) -> String? {
        // 1) Prefer verified verbatim snippet stamped by AIEngine.verifyAndGroundActionItems!
        if let saved = item.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
            return saved
        }
        // 2) For legacy saved reports, strictly match against messages using account + meaningful keyword grounding
        //    (NEVER blindly return an unrelated "okei e" message from the same thread!).
        let msgs = DatabaseStore.shared.fetchMessages(since: report.generatedAt.addingTimeInterval(-7 * 86_400), limit: 400)
        guard let matched = AIEngine.findBestGroundedSource(
            title: item.title,
            evidence: nil,
            accountName: item.accountName,
            sourceThread: item.sourceThread,
            in: msgs,
            strictScope: true
        ) else {
            return nil
        }
        let senderLabel = matched.isMe ? "Tôi" : matched.sender
        return "\(senderLabel): \(String(matched.content.prefix(360)))"
    }

    private func scanAllAccountGroups() async {
        vm.isScanningGroups = true
        defer { vm.isScanningGroups = false }
        for acc in app.config.accounts where acc.includeInDigest {
            let session = app.pool.session(for: acc)
            if !session.isSleeping {
                let threads = await session.scanThreads()
                vm.scannedThreadsByAccount[acc.id] = threads
            }
        }
        app.showToast("Đã dò danh sách nhóm từ các tài khoản đang thức")
    }

    private func scheduleSubtitle(_ sch: DigestSchedule) -> String {
        WorkDashboardContentView.describeSchedule(sch)
    }

    private func formatDate(_ d: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM HH:mm"
        return fmt.string(from: d)
    }
}

struct AddScheduleSheet: View {
    @Environment(\.dismiss) var dismiss
    var onSave: (DigestSchedule) -> Void
    @StateObject private var vm = ScheduleEditorModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Thêm lịch tóm tắt tự động").font(.title3.bold())
            TextField("Tên lịch (vd: Điểm tin sáng FPT)", text: $vm.name)
                .textFieldStyle(.roundedBorder)
            Picker("Tần suất", selection: $vm.frequency) {
                ForEach(ScheduleFrequency.allCases) { f in Text(f.rawValue).tag(f) }
            }
            if vm.frequency == .everyHours {
                Stepper("Mỗi \(vm.intervalHours) giờ", value: $vm.intervalHours, in: 1...24)
            } else {
                HStack {
                    Stepper("Giờ: \(String(format: "%02d", vm.hour))", value: $vm.hour, in: 0...23)
                    Stepper("Phút: \(String(format: "%02d", vm.minute))", value: $vm.minute, in: 0...55, step: 5)
                }
            }
            Stepper("Đọc lại \(vm.lookbackHours) giờ gần nhất", value: $vm.lookbackHours, in: 4...168, step: 4)
            Toggle("Chỉ tóm tắt các nhóm đã ghim trong Watchlist", isOn: $vm.onlyPinned)

            HStack {
                Spacer()
                Button("Hủy") { dismiss() }
                Button("Lưu lịch") {
                    onSave(DigestSchedule(
                        name: vm.name.isEmpty ? vm.frequency.rawValue : vm.name,
                        enabled: true,
                        frequency: vm.frequency,
                        hour: vm.hour,
                        minute: vm.minute,
                        intervalHours: vm.intervalHours,
                        lookbackHours: vm.lookbackHours,
                        includeOnlyPinned: vm.onlyPinned
                    ))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
