import Foundation

@MainActor
final class DigestManager: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var statusText: String = ""
    @Published var reports: [DigestReport] = []
    @Published var selectedReportID: UUID?

    init() {
        reports = DatabaseStore.shared.fetchDigestReports()
        selectedReportID = reports.first?.id
    }

    var selectedReport: DigestReport? {
        reports.first(where: { $0.id == selectedReportID }) ?? reports.first
    }

    func refreshReports() {
        reports = DatabaseStore.shared.fetchDigestReports()
        if selectedReportID == nil || !reports.contains(where: { $0.id == selectedReportID }) {
            selectedReportID = reports.first?.id
        }
    }

    func deleteReport(_ id: UUID) {
        DatabaseStore.shared.deleteDigestReport(id: id)
        refreshReports()
    }

    /// Captures visible messages from a single account's currently open chat/email thread
    func captureAccountNow(_ account: ChatAccount, pool: WebViewPool) async -> Int {
        let session = pool.session(for: account)
        let wasSleeping = session.isSleeping
        if wasSleeping {
            session.wakeIfNeeded()
            try? await Task.sleep(nanoseconds: 2_500_000_000)
        }
        let msgs = await session.extractCurrentMessages()
        DatabaseStore.shared.saveMessages(msgs)
        if wasSleeping && !account.alwaysAwake {
            session.sleep()
        }
        return msgs.count
    }

    /// Sweeps one or multiple accounts & their pinned threads silently (wakes temporarily if sleeping).
    /// When `explicitAccounts` is true (user clicked a specific account), does NOT drop it even if `includeInDigest == false`.
    func runDigest(
        accounts: [ChatAccount],
        watchedThreads: [WatchedThread],
        pool: WebViewPool,
        aiSettings: AISettings,
        periodLabel: String,
        lookbackHours: Int,
        includeOnlyPinned: Bool,
        sweepLiveWebViews: Bool = true,
        explicitAccounts: Bool = false,
        workOnly: Bool = true,
        includeMeetingsOverride: Bool? = nil,
        includeAIChats: Bool = false,
        customInstruction: String = "",
        userGreetingName: String = ""
    ) async -> DigestReport {
        isRunning = true
        defer {
            isRunning = false
            statusText = ""
        }

        let targetAccounts = (explicitAccounts ? accounts : accounts.filter(\.includeInDigest)).filter { acc in
            includeAIChats || !WorkIntelligenceEngine.isAIChatAccount(acc)
        }
        guard !targetAccounts.isEmpty else {
            let empty = DigestReport(
                title: "Bản tin \(periodLabel)",
                generatedAt: Date(),
                periodLabel: periodLabel,
                engineUsed: "Offline",
                redactedForCloud: false,
                messageCount: 0,
                accountNames: [],
                headline: "Chưa có tài khoản nào được bật trong Watchlist",
                executiveSummary: "Hãy tick chọn ít nhất 1 tài khoản trong Watchlist hoặc bấm nút ✨ bên cạnh từng tài khoản.",
                threadSummaries: [],
                actionItems: [],
                risks: [],
                collectedLinks: [],
                suggestedReplies: [],
                rawMarkdown: ""
            )
            return empty
        }
        var capturedCount = 0

        if sweepLiveWebViews {
            for acc in targetAccounts {
                statusText = "Đang quét \(acc.name)…"
                let session = pool.session(for: acc)
                let wasSleeping = session.isSleeping
                if wasSleeping {
                    session.wakeIfNeeded()
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                }

                // Always grab currently open thread
                let curMsgs = await session.extractCurrentMessages()
                DatabaseStore.shared.saveMessages(curMsgs)
                capturedCount += curMsgs.count

                // Visit pinned threads for this account to sweep fresh content
                let pinned = watchedThreads.filter { $0.accountID == acc.id && $0.pinnedForDigest }
                for wt in pinned.prefix(6) {
                    statusText = "Đang đọc \(acc.name) › \(wt.threadTitle)…"
                    let clicked = await session.openThreadByTitle(wt.threadTitle)
                    if clicked {
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        let msgs = await session.extractCurrentMessages()
                        DatabaseStore.shared.saveMessages(msgs)
                        capturedCount += msgs.count
                    }
                }

                if wasSleeping && !acc.alwaysAwake {
                    session.sleep()
                }
            }
        }

        // Respect per-account AI engine override when summarizing a single account!
        var effectiveSettings = aiSettings
        if targetAccounts.count == 1, let overrideMode = targetAccounts[0].preferredAIMode {
            effectiveSettings.preferredMode = overrideMode
        }

        statusText = "Đang phân tích bằng \(effectiveSettings.preferredMode.rawValue)…"
        let since = Date().addingTimeInterval(-Double(lookbackHours) * 3600)
        var msgs = DatabaseStore.shared.fetchMessages(accountIDs: targetAccounts.map(\.id), since: since, limit: 500)

        if includeOnlyPinned {
            let pinnedKeys = Set(watchedThreads.filter(\.pinnedForDigest).map { "\($0.accountID.uuidString)::\($0.threadTitle.lowercased())" })
            if !pinnedKeys.isEmpty {
                msgs = msgs.filter { pinnedKeys.contains("\($0.accountID.uuidString)::\($0.threadTitle.lowercased())") }
            }
        }

        if workOnly {
            let mem = DatabaseStore.shared.loadWorkMemory()
            let accMap = Dictionary(uniqueKeysWithValues: targetAccounts.map { ($0.id, $0) })
            let filtered = msgs.filter { m in
                if WorkIntelligenceEngine.isAIChatMessage(m, accountsByID: accMap) { return includeAIChats }
                return WorkIntelligenceEngine.classifyWorkVsPersonal(message: m, account: accMap[m.accountID], memory: mem).isWork
            }
            if !filtered.isEmpty || !msgs.isEmpty {
                msgs = filtered
            }
        }

        // Cross-include recent GODA MiT meeting minutes so GODA AI gives unified executive advice!
        var allAllowCloud = !targetAccounts.isEmpty && targetAccounts.allSatisfy(\.allowCloudAI)
        var scopeNames = targetAccounts.map(\.name)
        let shouldIncludeMeetings = includeMeetingsOverride ?? (aiSettings.includeMeetingsInGodaAI && (!explicitAccounts || targetAccounts.count > 1))
        if shouldIncludeMeetings {
            let recentMeetings = DatabaseStore.shared.fetchMeetings(limit: 20)
                .filter { $0.updatedAt >= since && (!$0.minutesMarkdown.isEmpty || !$0.transcript.isEmpty) }
            for m in recentMeetings {
                if !m.allowCloudAI { allAllowCloud = false }
                let body = m.minutesMarkdown.isEmpty ? m.transcript : m.minutesMarkdown
                msgs.append(CapturedMessage(
                    id: "mit_\(m.id.uuidString)",
                    accountID: m.id,
                    accountName: "GODA MiT",
                    adapter: "generic",
                    threadID: "mit:\(m.id.uuidString)",
                    threadTitle: m.title,
                    sender: "Biên bản họp",
                    isMe: false,
                    content: "[Biên bản GODA MiT • \(m.template.rawValue)] \(String(body.prefix(2400)))",
                    links: [],
                    capturedAt: m.updatedAt,
                    source: "manual"
                ))
            }
            if !recentMeetings.isEmpty {
                scopeNames.append("GODA MiT (\(recentMeetings.count) họp)")
            }
        }

        let scopeLabel = scopeNames.joined(separator: ", ")

        let report = await AIEngine.generateDigest(
            messages: msgs,
            periodLabel: periodLabel,
            settings: effectiveSettings,
            allAccountsAllowCloud: allAllowCloud,
            accountScopeLabel: scopeLabel,
            customInstruction: customInstruction,
            userGreetingName: userGreetingName
        )

        DatabaseStore.shared.saveDigestReport(report)
        refreshReports()
        selectedReportID = report.id
        statusText = "Hoàn tất (đã quét \(capturedCount) tin mới)"
        return report
    }

    /// Pure, deterministic schedule evaluator supporting Hourly, Daily, Weekly (any weekdays),
    /// Monthly (with month-end clamping e.g. 31st -> Feb 28/29), and Yearly automations!
    nonisolated static func isScheduleDue(
        _ sch: DigestSchedule,
        at now: Date,
        calendar cal: Calendar = Calendar.current
    ) -> Bool {
        guard sch.enabled else { return false }
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: now)
        let curHour = comps.hour ?? 0
        let curMin = comps.minute ?? 0
        let curWeekday = comps.weekday ?? 1
        let curDay = comps.day ?? 1
        let curMonth = comps.month ?? 1

        let withinWindow: Bool = {
            let nowTotal = curHour * 60 + curMin
            let targetTotal = sch.hour * 60 + sch.minute
            let diff = nowTotal - targetTotal
            return diff >= 0 && diff <= 12
        }()
        let ranToday = sch.lastRunAt.map { cal.isDate($0, inSameDayAs: now) } ?? false

        switch sch.frequency {
        case .everyHours:
            let hours = max(1, sch.intervalHours)
            let elapsed = now.timeIntervalSince(sch.lastRunAt ?? .distantPast)
            return elapsed >= Double(hours * 3600)
        case .dailyMorning, .dailyEvening:
            return withinWindow && !ranToday
        case .weeklyMonday:
            return curWeekday == 2 && withinWindow && !ranToday
        case .weeklyCustom:
            let days = sch.weekdays.isEmpty ? [2] : sch.weekdays
            return days.contains(curWeekday) && withinWindow && !ranToday
        case .monthly:
            let maxDaysInMonth = cal.range(of: .day, in: .month, for: now)?.count ?? 28
            let effectiveDay = min(max(1, sch.dayOfMonth), maxDaysInMonth)
            let ranThisMonth = sch.lastRunAt.map {
                cal.component(.year, from: $0) == comps.year && cal.component(.month, from: $0) == curMonth
            } ?? false
            return curDay == effectiveDay && withinWindow && !ranThisMonth
        case .yearly:
            let targetMonth = min(12, max(1, sch.monthOfYear))
            guard curMonth == targetMonth else { return false }
            let maxDaysInMonth = cal.range(of: .day, in: .month, for: now)?.count ?? 28
            let effectiveDay = min(max(1, sch.dayOfMonth), maxDaysInMonth)
            let ranThisYear = sch.lastRunAt.map {
                cal.component(.year, from: $0) == comps.year
            } ?? false
            return curDay == effectiveDay && withinWindow && !ranThisYear
        }
    }

    /// Executes a single automation task on demand ("Chạy ngay") or on schedule, optionally drafting into a target Chat/Email account.
    func runAutomationTask(
        _ sch: DigestSchedule,
        accounts: [ChatAccount],
        watchedThreads: [WatchedThread],
        pool: WebViewPool,
        aiSettings: AISettings,
        userGreetingName: String = ""
    ) async -> DigestReport {
        let scoped = sch.accountIDs.isEmpty ? accounts : accounts.filter { sch.accountIDs.contains($0.id) }
        let report = await runDigest(
            accounts: scoped,
            watchedThreads: watchedThreads,
            pool: pool,
            aiSettings: aiSettings,
            periodLabel: sch.name,
            lookbackHours: sch.lookbackHours,
            includeOnlyPinned: sch.includeOnlyPinned,
            sweepLiveWebViews: true,
            explicitAccounts: !sch.accountIDs.isEmpty,
            workOnly: sch.workOnly,
            includeMeetingsOverride: sch.includeMeetings,
            includeAIChats: sch.includeAIChats,
            customInstruction: sch.customPrompt,
            userGreetingName: userGreetingName
        )

        if let targetID = sch.deliveryTargetAccountID,
           let targetAcc = accounts.first(where: { $0.id == targetID }) {
            let sess = pool.session(for: targetAcc)
            sess.wakeIfNeeded()
            let snippet = "[\(sch.name)]\n\(report.headline)\n\n\(report.executiveSummary)"
            sess.insertQuickReply(snippet)
        }

        if sch.notifyWhenDone {
            NotificationManager.shared.postBriefingNotification(
                title: "GODA Automation — \(sch.name)",
                body: report.headline
            )
        }
        return report
    }

    /// Checks whether any schedule is due now
    func checkDueSchedules(
        schedules: inout [DigestSchedule],
        accounts: [ChatAccount],
        watchedThreads: [WatchedThread],
        pool: WebViewPool,
        aiSettings: AISettings,
        userGreetingName: String = ""
    ) async -> Bool {
        guard !isRunning else { return false }
        let now = Date()
        var updated = false

        for idx in schedules.indices {
            let sch = schedules[idx]
            guard Self.isScheduleDue(sch, at: now) else { continue }

            schedules[idx].lastRunAt = now
            updated = true
            let report = await runAutomationTask(
                sch,
                accounts: accounts,
                watchedThreads: watchedThreads,
                pool: pool,
                aiSettings: aiSettings,
                userGreetingName: userGreetingName
            )
            schedules[idx].lastStatusSummary = "Hoàn tất (\(report.messageCount) tin): \(String(report.headline.prefix(80)))"
        }
        return updated
    }

    /// Optional push to GODA OPS `/api/zalo/ingest` reusing the user's existing contract
    func pushToGodaOps(baseURL: String, groupName: String, messages: [CapturedMessage]) async -> (ok: Bool, info: String) {
        let token = KeychainStore.load(.godaOpsToken)
        let cleanBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleanBase.isEmpty, !token.isEmpty else {
            return (false, "Chưa cấu hình URL GODA OPS hoặc Ingest Token trong Cài đặt › GODA OPS.")
        }
        guard let url = URL(string: "\(cleanBase)/api/zalo/ingest") else {
            return (false, "URL GODA OPS không hợp lệ.")
        }

        let payloadMsgs: [[String: Any]] = messages.suffix(80).map { m in
            [
                "externalMsgId": m.id,
                "senderName": m.isMe ? "Tôi (GODA)" : m.sender,
                "senderRole": m.isMe ? "team" : "unknown",
                "msgType": m.links.isEmpty ? "text" : "link",
                "content": m.content,
                "attachments": m.links.map { ["name": String($0.prefix(80)), "url": $0] },
            ]
        }
        let body: [String: Any] = [
            "groupId": "godachat:" + groupName.lowercased().replacingOccurrences(of: " ", with: "_"),
            "groupName": groupName,
            "messages": payloadMsgs,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return (false, "Không kết nối được tới máy chủ GODA OPS.")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if (200...299).contains(http.statusCode) {
            let inserted = json["inserted"] as? Int ?? 0
            return (true, "Đã gửi \(inserted) tin mới của \"\(groupName)\" sang GODA OPS.")
        }
        return (false, (json["error"] as? String) ?? "HTTP \(http.statusCode)")
    }
}
