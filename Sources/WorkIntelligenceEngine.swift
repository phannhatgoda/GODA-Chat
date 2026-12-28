import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Persistent Self-Learning Work Memory Models

enum ProjectHealthStatus: String, Codable, CaseIterable, Identifiable {
    case urgent = "Gấp"
    case active = "Đang chạy"
    case waiting = "Chờ phản hồi"
    case done = "Hoàn thành"

    var id: String { rawValue }
}

struct TrackedProject: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var status: ProjectHealthStatus = .active
    var summary: String = ""
    var nextAction: String = ""
    var relatedPeople: [String] = []
    var channels: [String] = []
    var mentionsCount: Int = 1
    var lastSeenAt: Date = Date()
    var isPinnedByUser: Bool = false
}

struct KeyPersonMemory: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var roleHint: String = "Đồng nghiệp / Đối tác"
    var channels: [String] = []
    var interactionCount: Int = 1
    var waitingOnMeCount: Int = 0
    var waitingOnThemCount: Int = 0
    var lastSeenAt: Date = Date()
}

enum WorkRuleKind: String, Codable, CaseIterable, Identifiable {
    case prioritize = "Ưu tiên cao"
    case deprioritize = "Giảm nhiễu / FYI"
    case context = "Ngữ cảnh công việc"

    var id: String { rawValue }
}

struct LearnedWorkRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var text: String
    var kind: WorkRuleKind = .prioritize
    var source: String = "Người dùng"
    var createdAt: Date = Date()
}

struct DecisionCard: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var context: String
    var recommendation: String
    var impact: String = "Cao" // "Cao" | "Trung bình"
    var sourceLabel: String = ""
    var accountID: UUID? = nil
    var threadTitle: String? = nil
    var meetingID: UUID? = nil
}

struct WorkMemoryProfile: Codable, Equatable {
    var userRoleSummary: String = ""
    var dailyExecutiveBrief: String = ""
    var projects: [TrackedProject] = []
    var keyPeople: [KeyPersonMemory] = []
    var learnedRules: [LearnedWorkRule] = []
    var decisionAdvice: [DecisionCard] = []
    var completedActionKeys: [String] = []
    var dismissedActionKeys: [String] = []
    var boostedThreads: [String: Int] = [:]
    var mutedThreads: [String: Int] = [:]
    var daysTracked: [String] = []
    var completedDateKey: String = ""
    var completedCountToday: Int = 0
    var lastLearnedAt: Date? = nil
    var totalLearnCycles: Int = 0
}

// MARK: - Dashboard Analytics Models

struct DailyActivityPoint: Identifiable, Equatable {
    let id: String // yyyy-MM-dd
    let dayLabel: String // "T2", "28/12"...
    let totalMessages: Int
    let needsReplyMessages: Int
    let meetingsCount: Int
}

struct ChannelLoadStat: Identifiable, Equatable {
    let id: String
    let accountID: UUID?
    let accountName: String
    let colorHex: String
    let messageCount: Int
    let needsReplyCount: Int
    let sharePercent: Double
}

enum UnifiedActionSource: String, Equatable {
    case followUp = "Nhắc việc"
    case meeting = "GODA MiT"
    case digest = "GODA AI"
    case message = "Tin chờ rep"
}

struct UnifiedActionCard: Identifiable, Equatable {
    let id: String // deterministic key for completion/dismissal persistence!
    let title: String
    let detail: String
    let source: UnifiedActionSource
    let sourceBadge: String
    let owner: String
    let dueLabel: String?
    let priorityScore: Int // 0...100
    let isUrgent: Bool
    let isOverdue: Bool
    let accountID: UUID?
    let threadTitle: String?
    let meetingID: UUID?
    let followUpID: UUID?
    let timestamp: Date
}

struct DashboardAnalytics: Equatable {
    let generatedAt: Date
    let totalMessages7d: Int
    let messagesToday: Int
    let needsReplyCount: Int
    let openActionsCount: Int
    let urgentActionsCount: Int
    let meetings7dCount: Int
    let overdueFollowUpsCount: Int
    let completedTodayCount: Int
    let focusHealthScore: Int
    let memoryMaturityScore: Int
    let memoryDaysCount: Int
    let dailySeries: [DailyActivityPoint]
    let channelStats: [ChannelLoadStat]
    let unifiedActions: [UnifiedActionCard]
    let decisions: [DecisionCard]
    let hotProjects: [TrackedProject]
    let topPeople: [KeyPersonMemory]
    let executiveSummary: String
}

// MARK: - Work Intelligence & Self-Learning Engine

enum WorkIntelligenceEngine {
    static func isoDayKey(for date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    static func shortDayLabel(for date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "vi_VN")
        fmt.dateFormat = "dd/MM"
        return fmt.string(from: date)
    }

    /// Computes transparent 0–100% AI Work Memory maturity based on accumulated days, projects, people, rules & meetings.
    static func computeMemoryMaturity(
        memory: WorkMemoryProfile,
        messageDays: Int,
        meetingCount: Int
    ) -> Int {
        let days = max(memory.daysTracked.count, messageDays)
        let dayScore = min(30, days * 5) // 6+ active days -> full 30 pts
        let projectScore = min(20, memory.projects.count * 4)
        let peopleScore = min(15, memory.keyPeople.count * 3)
        let ruleScore = min(20, (memory.learnedRules.count * 5) + min(10, (memory.completedActionKeys.count + memory.dismissedActionKeys.count) * 2))
        let roleScore = memory.userRoleSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 10
        let meetingScore = min(5, meetingCount * 2)
        return max(5, min(100, dayScore + projectScore + peopleScore + ruleScore + roleScore + meetingScore))
    }

    /// Compact context block injected into GODA AI Digest, GODA MiT Minutes & Ask GODA RAG
    /// so EVERY AI call gets measurably sharper as days pass!
    static func buildMemoryContextPrompt(from memory: WorkMemoryProfile) -> String {
        var parts: [String] = []
        let role = memory.userRoleSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !role.isEmpty {
            parts.append("- Vai trò & trọng tâm người dùng: \(role)")
        }
        let activeProjects = memory.projects.filter { $0.status != .done }.prefix(8)
        if !activeProjects.isEmpty {
            let projStr = activeProjects.map { p in
                let next = p.nextAction.isEmpty ? "" : " (việc tiếp: \(p.nextAction))"
                return "\(p.name) [\(p.status.rawValue)]\(next)"
            }.joined(separator: "; ")
            parts.append("- Dự án / luồng việc đang theo dõi: \(projStr)")
        }
        let people = memory.keyPeople.prefix(8)
        if !people.isEmpty {
            let pStr = people.map { "\($0.name) (\($0.roleHint))" }.joined(separator: ", ")
            parts.append("- Nhân sự / đối tác thường liên hệ: \(pStr)")
        }
        let rules = memory.learnedRules.prefix(10)
        if !rules.isEmpty {
            let rStr = rules.map { "[\($0.kind.rawValue)] \($0.text)" }.joined(separator: "; ")
            parts.append("- Quy tắc ưu tiên người dùng đã dạy: \(rStr)")
        }
        let muted = memory.mutedThreads.filter { $0.value >= 2 }.keys.sorted().prefix(6)
        if !muted.isEmpty {
            parts.append("- Nhóm/chủ đề người dùng thường bỏ qua (xếp FYI): \(muted.joined(separator: ", "))")
        }
        let boosted = memory.boostedThreads.filter { $0.value >= 1 }.keys.sorted().prefix(6)
        if !boosted.isEmpty {
            parts.append("- Nhóm/chủ đề ưu tiên cao: \(boosted.joined(separator: ", "))")
        }
        guard !parts.isEmpty else { return "" }
        return """
        TRÍ NHỚ CÔNG VIỆC CÁ NHÂN HÓA (tích lũy qua \(max(1, memory.daysTracked.count)) ngày làm việc — dùng để ưu tiên & hiểu đúng ngữ cảnh):
        \(parts.joined(separator: "\n"))
        """
    }

    /// Deterministic local executive analytics engine: runs in <15ms on startup with ZERO API latency.
    static func computeDashboardAnalytics(
        messages: [CapturedMessage],
        meetings: [MeetingRecord],
        reports: [DigestReport],
        followUps: [FollowUpItem],
        accounts: [ChatAccount],
        memory: WorkMemoryProfile,
        now: Date = Date()
    ) -> DashboardAnalytics {
        let cal = Calendar(identifier: .gregorian)
        let todayStart = cal.startOfDay(for: now)
        let sevenDaysAgo = cal.date(byAdding: .day, value: -6, to: todayStart) ?? now.addingTimeInterval(-6 * 86_400)
        let todayKey = isoDayKey(for: now)

        let recentMessages = messages.filter { $0.capturedAt >= sevenDaysAgo }
        let todayMessages = messages.filter { $0.capturedAt >= todayStart }
        let recentMeetings = meetings.filter { $0.meetingDate >= sevenDaysAgo }

        let completedSet = Set(memory.completedActionKeys)
        let dismissedSet = Set(memory.dismissedActionKeys)
        let mutedLower = Set(memory.mutedThreads.filter { $0.value >= 2 }.keys.map { $0.lowercased() })
        let boostedLower = Set(memory.boostedThreads.filter { $0.value >= 1 }.keys.map { $0.lowercased() })

        // 1) Daily 7-day time series
        var dayBuckets: [String: (total: Int, reply: Int, mtg: Int)] = [:]
        var orderedDays: [(key: String, label: String)] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            let d = cal.date(byAdding: .day, value: -offset, to: todayStart) ?? now
            let k = isoDayKey(for: d)
            orderedDays.append((k, offset == 0 ? "Hôm nay" : shortDayLabel(for: d)))
            dayBuckets[k] = (0, 0, 0)
        }

        var allUniqueDayKeys: Set<String> = Set(memory.daysTracked)
        var needsReplyMessages: [CapturedMessage] = []
        for m in messages {
            allUniqueDayKeys.insert(isoDayKey(for: m.capturedAt))
        }
        for m in recentMessages {
            let k = isoDayKey(for: m.capturedAt)
            let triage = AIEngine.classifyNeedsReply(content: m.content, isMe: m.isMe)
            let isMuted = mutedLower.contains(m.threadTitle.lowercased()) || mutedLower.contains(m.sender.lowercased())
            let countsAsReply = triage.needsReply && !isMuted
            if countsAsReply { needsReplyMessages.append(m) }
            if var b = dayBuckets[k] {
                b.total += 1
                if countsAsReply { b.reply += 1 }
                dayBuckets[k] = b
            }
        }
        for mtg in recentMeetings {
            let k = isoDayKey(for: mtg.meetingDate)
            allUniqueDayKeys.insert(k)
            if var b = dayBuckets[k] {
                b.mtg += 1
                dayBuckets[k] = b
            }
        }

        let dailySeries = orderedDays.map { item -> DailyActivityPoint in
            let b = dayBuckets[item.key] ?? (0, 0, 0)
            return DailyActivityPoint(
                id: item.key,
                dayLabel: item.label,
                totalMessages: b.total,
                needsReplyMessages: b.reply,
                meetingsCount: b.mtg
            )
        }

        // 2) Channel load breakdown
        let colorByAccID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.colorHex) })
        var channelMap: [String: (accID: UUID?, name: String, color: String, total: Int, reply: Int)] = [:]
        for m in recentMessages {
            let key = m.accountName
            let triage = AIEngine.classifyNeedsReply(content: m.content, isMe: m.isMe)
            var cur = channelMap[key] ?? (m.accountID, m.accountName, colorByAccID[m.accountID] ?? "#1E40AF", 0, 0)
            cur.total += 1
            if triage.needsReply { cur.reply += 1 }
            channelMap[key] = cur
        }
        let totalChMsgs = max(1, recentMessages.count)
        let channelStats = channelMap.values
            .sorted { $0.total > $1.total }
            .prefix(7)
            .map { item in
                ChannelLoadStat(
                    id: item.name,
                    accountID: item.accID,
                    accountName: item.name,
                    colorHex: item.color,
                    messageCount: item.total,
                    needsReplyCount: item.reply,
                    sharePercent: Double(item.total) / Double(totalChMsgs) * 100.0
                )
            }

        // 3) Unified Prioritized Action Queue (Follow-ups + GODA MiT + Latest Digest + Needs-Reply)
        var rawActions: [UnifiedActionCard] = []
        var seenNormTitles: Set<String> = []

        func appendActionIfNew(_ card: UnifiedActionCard) {
            guard !completedSet.contains(card.id), !dismissedSet.contains(card.id) else { return }
            let norm = DatabaseStore.normalizeForSearch(card.title)
            guard !norm.isEmpty, !seenNormTitles.contains(norm) else { return }
            seenNormTitles.insert(norm)
            rawActions.append(card)
        }

        // 3A) Waiting/Overdue Follow-ups
        let waitingFollowUps = followUps.filter { $0.status == .waiting }
        let overdueFollowUpsCount = waitingFollowUps.filter { $0.dueAt < now }.count
        let dueFmt = DateFormatter()
        dueFmt.dateFormat = "dd/MM HH:mm"
        for fu in waitingFollowUps {
            let overdue = fu.dueAt < now
            let score = overdue ? 96 : 82
            appendActionIfNew(UnifiedActionCard(
                id: "fu:\(fu.id.uuidString)",
                title: fu.title,
                detail: fu.note.isEmpty ? "Đang chờ phản hồi tại \(fu.threadTitle.isEmpty ? fu.accountName : fu.threadTitle)" : fu.note,
                source: .followUp,
                sourceBadge: fu.accountName,
                owner: "Bạn",
                dueLabel: overdue ? "Quá hạn (\(dueFmt.string(from: fu.dueAt)))" : dueFmt.string(from: fu.dueAt),
                priorityScore: score,
                isUrgent: overdue,
                isOverdue: overdue,
                accountID: fu.accountID,
                threadTitle: fu.threadTitle.isEmpty ? nil : fu.threadTitle,
                meetingID: nil,
                followUpID: fu.id,
                timestamp: fu.dueAt
            ))
        }

        // 3B) GODA MiT Meeting Action Items (recent 14 days)
        for mtg in meetings.prefix(8) {
            for item in mtg.actionItems where !item.isDone {
                let key = "mtg:\(mtg.id.uuidString):\(DatabaseStore.normalizeForSearch(item.task).prefix(48))"
                let high = item.priority.lowercased() == "high"
                let boosted = boostedLower.contains(mtg.title.lowercased()) ? 8 : 0
                let score = (high ? 88 : 74) + boosted
                appendActionIfNew(UnifiedActionCard(
                    id: key,
                    title: item.task,
                    detail: "Từ biên bản họp \"\(mtg.title)\"",
                    source: .meeting,
                    sourceBadge: "GODA MiT",
                    owner: item.owner,
                    dueLabel: item.dueDate,
                    priorityScore: min(100, score),
                    isUrgent: high,
                    isOverdue: false,
                    accountID: nil,
                    threadTitle: nil,
                    meetingID: mtg.id,
                    followUpID: nil,
                    timestamp: mtg.updatedAt
                ))
            }
        }

        // 3C) Latest Digest Action Items
        if let latest = reports.first {
            for a in latest.actionItems {
                let key = "dig:\(DatabaseStore.normalizeForSearch(a.title).prefix(56))"
                let isMuted = mutedLower.contains(a.sourceThread.lowercased())
                if isMuted { continue }
                let high = a.priority.lowercased() == "high"
                let boosted = boostedLower.contains(a.sourceThread.lowercased()) ? 10 : 0
                let accID = accounts.first(where: { $0.name.caseInsensitiveCompare(a.accountName) == .orderedSame })?.id
                let detailText = (a.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                appendActionIfNew(UnifiedActionCard(
                    id: key,
                    title: a.title,
                    detail: detailText.isEmpty ? "\(a.accountName) • \(a.sourceThread)" : detailText,
                    source: .digest,
                    sourceBadge: a.accountName,
                    owner: a.owner,
                    dueLabel: a.dueDate,
                    priorityScore: min(100, (high ? 86 : 70) + boosted),
                    isUrgent: high,
                    isOverdue: false,
                    accountID: accID,
                    threadTitle: a.sourceThread.isEmpty ? nil : a.sourceThread,
                    meetingID: nil,
                    followUpID: nil,
                    timestamp: latest.generatedAt
                ))
            }
        }

        // 3D) High-signal Needs-Reply Messages (latest per thread so inbox isn't flooded!)
        var latestReplyByThread: [String: CapturedMessage] = [:]
        for m in needsReplyMessages.sorted(by: { $0.capturedAt > $1.capturedAt }) {
            let tKey = "\(m.accountID.uuidString)::\(m.threadTitle.lowercased())"
            if latestReplyByThread[tKey] == nil {
                latestReplyByThread[tKey] = m
            }
        }
        for (_, m) in latestReplyByThread.sorted(by: { $0.value.capturedAt > $1.value.capturedAt }).prefix(10) {
            let triage = AIEngine.classifyNeedsReply(content: m.content, isMe: m.isMe)
            let key = "msg:\(m.id)"
            let boosted = (boostedLower.contains(m.threadTitle.lowercased()) || boostedLower.contains(m.sender.lowercased())) ? 12 : 0
            let lc = m.content.lowercased()
            let urgent = lc.contains("gấp") || lc.contains("urgent") || lc.contains("duyệt") || lc.contains("deadline") || lc.contains("hôm nay") || lc.contains("báo giá")
            let snippet = m.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let shortTitle = snippet.count > 92 ? String(snippet.prefix(89)) + "…" : snippet
            appendActionIfNew(UnifiedActionCard(
                id: key,
                title: "Phản hồi \(m.sender): \(shortTitle)",
                detail: "\(m.accountName) › \(m.threadTitle) • \(triage.reason)",
                source: .message,
                sourceBadge: m.accountName,
                owner: "Bạn",
                dueLabel: nil,
                priorityScore: min(100, (urgent ? 84 : 64) + boosted),
                isUrgent: urgent,
                isOverdue: false,
                accountID: m.accountID,
                threadTitle: m.threadTitle,
                meetingID: nil,
                followUpID: nil,
                timestamp: m.capturedAt
            ))
        }

        let sortedActions = rawActions.sorted { lhs, rhs in
            if lhs.priorityScore != rhs.priorityScore { return lhs.priorityScore > rhs.priorityScore }
            return lhs.timestamp > rhs.timestamp
        }

        // 4) Decisions & Bottlenecks Radar (combine AI memory decisions + live heuristic triggers)
        var decisions: [DecisionCard] = memory.decisionAdvice
        let decisionKeywords = ["duyệt", "báo giá", "chốt", "quyết định", "phê duyệt", "ngân sách", "mua máy", "nâng cấp", "ký hợp đồng", "gấp", "approve", "quote"]
        var seenDecisionTitles = Set(decisions.map { DatabaseStore.normalizeForSearch($0.title) })
        for m in needsReplyMessages.sorted(by: { $0.capturedAt > $1.capturedAt }) where decisions.count < 5 {
            let lower = m.content.lowercased()
            guard decisionKeywords.contains(where: { lower.contains($0) }) else { continue }
            let title = "Cần chốt: \(m.threadTitle)"
            let norm = DatabaseStore.normalizeForSearch(title)
            guard !seenDecisionTitles.contains(norm) else { continue }
            seenDecisionTitles.insert(norm)
            decisions.append(DecisionCard(
                title: title,
                context: "\(m.sender) (\(m.accountName)): \"\(String(m.content.prefix(120)))\"",
                recommendation: "Mở luồng trao đổi để xác nhận phương án hoặc gửi phản hồi nhanh cho \(m.sender).",
                impact: lower.contains("gấp") || lower.contains("báo giá") || lower.contains("duyệt") ? "Cao" : "Trung bình",
                sourceLabel: m.accountName,
                accountID: m.accountID,
                threadTitle: m.threadTitle,
                meetingID: nil
            ))
        }

        // 5) Hot Projects & Top Key People (merge persistent WorkMemory + live signals!)
        var projectsByKey: [String: TrackedProject] = [:]
        for p in memory.projects {
            projectsByKey[DatabaseStore.normalizeForSearch(p.name)] = p
        }
        var threadCounts: [String: (title: String, acc: String, count: Int, urgent: Int, lastAt: Date, people: Set<String>)] = [:]
        for m in recentMessages {
            let title = m.threadTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title.count >= 3 else { continue }
            let k = DatabaseStore.normalizeForSearch(title)
            var cur = threadCounts[k] ?? (title, m.accountName, 0, 0, m.capturedAt, [])
            cur.count += 1
            if AIEngine.classifyNeedsReply(content: m.content, isMe: m.isMe).needsReply { cur.urgent += 1 }
            if m.capturedAt > cur.lastAt { cur.lastAt = m.capturedAt }
            if !m.isMe && !m.sender.isEmpty { cur.people.insert(m.sender) }
            threadCounts[k] = cur
        }
        for (k, info) in threadCounts where info.count >= 2 {
            if var existing = projectsByKey[k] {
                existing.mentionsCount = max(existing.mentionsCount, info.count)
                if info.lastAt > existing.lastSeenAt { existing.lastSeenAt = info.lastAt }
                if !existing.channels.contains(info.acc) { existing.channels.append(info.acc) }
                projectsByKey[k] = existing
            } else if !mutedLower.contains(info.title.lowercased()) {
                projectsByKey[k] = TrackedProject(
                    name: info.title,
                    status: info.urgent >= 2 ? .urgent : (info.urgent == 1 ? .waiting : .active),
                    summary: "\(info.count) tin nhắn trong 7 ngày qua trên \(info.acc).",
                    nextAction: info.urgent > 0 ? "Có \(info.urgent) tin cần phản hồi" : "",
                    relatedPeople: Array(info.people.prefix(4)),
                    channels: [info.acc],
                    mentionsCount: info.count,
                    lastSeenAt: info.lastAt
                )
            }
        }
        let hotProjects = projectsByKey.values
            .filter { $0.status != .done }
            .sorted { lhs, rhs in
                if lhs.isPinnedByUser != rhs.isPinnedByUser { return lhs.isPinnedByUser }
                if lhs.status == .urgent && rhs.status != .urgent { return true }
                if rhs.status == .urgent && lhs.status != .urgent { return false }
                return lhs.mentionsCount > rhs.mentionsCount
            }

        var peopleByKey: [String: KeyPersonMemory] = [:]
        for p in memory.keyPeople {
            peopleByKey[DatabaseStore.normalizeForSearch(p.name)] = p
        }
        for m in recentMessages where !m.isMe {
            let sender = m.sender.trimmingCharacters(in: .whitespacesAndNewlines)
            guard sender.count >= 2, sender.lowercased() != "tôi", sender.lowercased() != "bạn" else { continue }
            let k = DatabaseStore.normalizeForSearch(sender)
            var cur = peopleByKey[k] ?? KeyPersonMemory(name: sender, roleHint: "Liên hệ trên \(m.accountName)", channels: [m.accountName], interactionCount: 0, waitingOnMeCount: 0, waitingOnThemCount: 0, lastSeenAt: m.capturedAt)
            cur.interactionCount += 1
            if AIEngine.classifyNeedsReply(content: m.content, isMe: false).needsReply {
                cur.waitingOnMeCount += 1
            }
            if !cur.channels.contains(m.accountName) { cur.channels.append(m.accountName) }
            if m.capturedAt > cur.lastSeenAt { cur.lastSeenAt = m.capturedAt }
            peopleByKey[k] = cur
        }
        let topPeople = peopleByKey.values
            .sorted { lhs, rhs in
                if lhs.waitingOnMeCount != rhs.waitingOnMeCount { return lhs.waitingOnMeCount > rhs.waitingOnMeCount }
                return lhs.interactionCount > rhs.interactionCount
            }

        // 6) Executive Focus Health Score (0..100) & Memory Maturity Score (0..100)
        let completedToday = (memory.completedDateKey == todayKey) ? memory.completedCountToday : 0
        let urgentCount = sortedActions.filter(\.isUrgent).count
        let penalty = min(55, overdueFollowUpsCount * 15 + urgentCount * 8 + min(20, latestReplyByThread.count * 3))
        let bonus = min(15, completedToday * 5)
        let focusHealth = max(20, min(100, 95 - penalty + bonus))
        let memoryMaturity = computeMemoryMaturity(
            memory: memory,
            messageDays: allUniqueDayKeys.count,
            meetingCount: meetings.count
        )

        // 7) Executive Daily Headline
        let execHeadline: String
        if !memory.dailyExecutiveBrief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            execHeadline = memory.dailyExecutiveBrief
        } else if sortedActions.isEmpty {
            execHeadline = "Nhịp công việc đang gọn gàng! Bấm 'AI Học sâu & Phân tích' để GODA AI tổng hợp ngữ cảnh mới từ các kênh chat, email và biên bản họp."
        } else {
            let topTask = sortedActions.first?.title ?? ""
            execHeadline = "Hôm nay có \(sortedActions.count) việc cần để ý (\(urgentCount) việc ưu tiên cao, \(latestReplyByThread.count) luồng chờ bạn trả lời). Ưu tiên số 1: \(topTask)"
        }

        return DashboardAnalytics(
            generatedAt: now,
            totalMessages7d: recentMessages.count,
            messagesToday: todayMessages.count,
            needsReplyCount: latestReplyByThread.count,
            openActionsCount: sortedActions.count,
            urgentActionsCount: urgentCount,
            meetings7dCount: recentMeetings.count,
            overdueFollowUpsCount: overdueFollowUpsCount,
            completedTodayCount: completedToday,
            focusHealthScore: focusHealth,
            memoryMaturityScore: memoryMaturity,
            memoryDaysCount: max(1, allUniqueDayKeys.count),
            dailySeries: dailySeries,
            channelStats: Array(channelStats),
            unifiedActions: Array(sortedActions.prefix(18)),
            decisions: Array(decisions.prefix(6)),
            hotProjects: Array(hotProjects.prefix(8)),
            topPeople: Array(topPeople.prefix(8)),
            executiveSummary: execHeadline
        )
    }

    // MARK: - Behavioral Feedback Learning Loop (1-click Done / Dismiss / Boost)

    static func markActionCompleted(
        action: UnifiedActionCard,
        in memory: inout WorkMemoryProfile,
        now: Date = Date()
    ) {
        if !memory.completedActionKeys.contains(action.id) {
            memory.completedActionKeys.append(action.id)
            if memory.completedActionKeys.count > 400 {
                memory.completedActionKeys.removeFirst(memory.completedActionKeys.count - 400)
            }
        }
        let todayKey = isoDayKey(for: now)
        if memory.completedDateKey == todayKey {
            memory.completedCountToday += 1
        } else {
            memory.completedDateKey = todayKey
            memory.completedCountToday = 1
        }
        if !memory.daysTracked.contains(todayKey) {
            memory.daysTracked.append(todayKey)
        }
        if let thread = action.threadTitle, !thread.isEmpty {
            memory.boostedThreads[thread, default: 0] += 1
        }
    }

    static func markActionDismissed(
        action: UnifiedActionCard,
        in memory: inout WorkMemoryProfile,
        now: Date = Date()
    ) {
        if !memory.dismissedActionKeys.contains(action.id) {
            memory.dismissedActionKeys.append(action.id)
            if memory.dismissedActionKeys.count > 400 {
                memory.dismissedActionKeys.removeFirst(memory.dismissedActionKeys.count - 400)
            }
        }
        let todayKey = isoDayKey(for: now)
        if !memory.daysTracked.contains(todayKey) {
            memory.daysTracked.append(todayKey)
        }
        if let thread = action.threadTitle, !thread.isEmpty {
            let count = (memory.mutedThreads[thread] ?? 0) + 1
            memory.mutedThreads[thread] = count
            // Auto-learn a readable deprioritization rule once user dismisses a thread twice!
            if count == 2 {
                let ruleText = "Nhóm/luồng \"\(thread)\" thường là thông tin tham khảo (FYI), giảm ưu tiên tạo đầu việc."
                if !memory.learnedRules.contains(where: { $0.text == ruleText }) {
                    memory.learnedRules.insert(LearnedWorkRule(text: ruleText, kind: .deprioritize, source: "AI tự học"), at: 0)
                }
            }
        }
    }

    // MARK: - AI Deep Work Memory Synthesis (Local-first or Cloud API)

    struct WorkMemoryAIResponse: Codable {
        var userRoleSummary: String?
        var dailyExecutiveBrief: String?
        var projects: [AIProject]?
        var keyPeople: [AIPerson]?
        var decisions: [AIDecision]?

        struct AIProject: Codable {
            var name: String?
            var status: String?
            var summary: String?
            var nextAction: String?
            var relatedPeople: [String]?
        }
        struct AIPerson: Codable {
            var name: String?
            var roleHint: String?
        }
        struct AIDecision: Codable {
            var title: String?
            var context: String?
            var recommendation: String?
            var impact: String?
        }
    }

    static func refreshWorkMemoryWithAI(
        currentMemory: WorkMemoryProfile,
        messages: [CapturedMessage],
        meetings: [MeetingRecord],
        reports: [DigestReport],
        settings: AISettings,
        allowCloud: Bool
    ) async -> (updated: WorkMemoryProfile, engineUsed: String) {
        var mem = currentMemory
        let todayKey = isoDayKey(for: Date())
        if !mem.daysTracked.contains(todayKey) {
            mem.daysTracked.append(todayKey)
        }
        for m in messages {
            let k = isoDayKey(for: m.capturedAt)
            if !mem.daysTracked.contains(k) { mem.daysTracked.append(k) }
        }
        mem.daysTracked.sort()

        let recentMsgs = messages.suffix(120)
        let recentMtgs = meetings.prefix(6)

        var corpusLines: [String] = []
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM HH:mm"
        for m in recentMsgs {
            corpusLines.append("[\(fmt.string(from: m.capturedAt))][\(m.accountName) / \(m.threadTitle)] \(m.isMe ? "Tôi" : m.sender): \(String(m.content.prefix(240)))")
        }
        for mtg in recentMtgs {
            let snippet = mtg.minutesMarkdown.isEmpty ? String(mtg.transcript.prefix(700)) : String(mtg.minutesMarkdown.prefix(900))
            corpusLines.append("[HỌP GODA MiT \(fmt.string(from: mtg.meetingDate))] \(mtg.title) (Tham dự: \(mtg.attendees)):\n\(snippet)")
        }
        if let rep = reports.first {
            corpusLines.append("[BẢN TIN GẦN NHẤT] \(rep.headline) — \(rep.executiveSummary)")
        }

        let corpus = String(corpusLines.joined(separator: "\n").prefix(16_000))
        guard !corpus.isEmpty else {
            mem.lastLearnedAt = Date()
            return (mem, "Local (chưa có dữ liệu mới)")
        }

        let existingContext = buildMemoryContextPrompt(from: mem)
        let systemPrompt = """
        Bạn là Trợ lý Điều hành Công việc AI (Chief of Staff) của GODA Chat.
        Ngày hôm nay: \(todayKey).
        Nhiệm vụ: đọc dữ liệu chat, email & biên bản họp gần đây kết hợp với Trí nhớ công việc trước đó để:
        1) Hiểu sâu vai trò, lĩnh vực và ưu tiên công việc của người dùng.
        2) Tóm tắt ngắn gọn tình hình & trọng tâm cần tập trung HÔM NAY (2-3 câu súc tích, thực chiến).
        3) Cập nhật danh sách Dự án / luồng việc đang hoạt động (tối đa 6 dự án thật sự có trong dữ liệu).
        4) Cập nhật Nhân sự / đối tác quan trọng & vai trò của họ (tối đa 6 người).
        5) Đề xuất 2-4 Quyết định / hành động quan trọng nhất người dùng nên chốt hôm nay kèm gợi ý cụ thể.

        \(existingContext)

        Trả về DUY NHẤT JSON hợp lệ:
        {
          "userRoleSummary": "1-2 câu mô tả vai trò và trọng tâm công việc của người dùng",
          "dailyExecutiveBrief": "2-3 câu tổng quan ngắn gọn điều quan trọng nhất cần làm hôm nay",
          "projects": [
            { "name": "Tên dự án/nhóm việc", "status": "Gấp|Đang chạy|Chờ phản hồi|Hoàn thành", "summary": "Tình trạng hiện tại", "nextAction": "Bước tiếp theo ngắn gọn", "relatedPeople": ["Tên A"] }
          ],
          "keyPeople": [
            { "name": "Tên người", "roleHint": "Vai trò suy luận (vd: Đồng nghiệp, Khách hàng, IT...)" }
          ],
          "decisions": [
            { "title": "Quyết định cần chốt", "context": "Bối cảnh ngắn từ tin nhắn/họp", "recommendation": "Gợi ý phương án xử lý nhanh", "impact": "Cao|Trung bình" }
          ]
        }
        Chỉ dùng sự thật trong dữ liệu, KHÔNG bịa đặt. Viết tiếng Việt tự nhiên, chuyên nghiệp.
        """
        let userPrompt = "Dữ liệu công việc tích lũy:\n\(corpus)"

        var rawText: String?
        var engineUsed = "Phân tích cục bộ"

        let status = await AIEngine.checkOllama(endpoint: settings.ollamaEndpoint)
        if !allowCloud || settings.preferredMode == .localFirst || settings.preferredMode == .ollama {
            if status.online {
                let model = settings.ollamaModel.isEmpty ? (status.models.first ?? "qwen2.5:7b") : settings.ollamaModel
                let (txt, _) = await AIEngine.callOllamaPublic(endpoint: settings.ollamaEndpoint, model: model, system: systemPrompt, user: userPrompt, jsonMode: true)
                if let txt { rawText = txt; engineUsed = "Ollama Local (\(model))" }
            }
        }

        if rawText == nil && allowCloud {
            let safeUser = PrivacyRedactor.redact(userPrompt, settings: settings).text
            let order: [AIProviderMode] = {
                switch settings.preferredMode {
                case .groq: return [.groq, .gemini, .anthropic, .openAICompat]
                case .gemini: return [.gemini, .groq, .anthropic, .openAICompat]
                case .anthropic: return [.anthropic, .groq, .gemini, .openAICompat]
                case .openAICompat: return [.openAICompat, .groq, .gemini, .anthropic]
                default: return [.groq, .gemini, .anthropic, .openAICompat]
                }
            }()
            for p in order {
                if let res = await AIEngine.callCloudProviderPublic(provider: p, settings: settings, system: systemPrompt, user: safeUser, auditScope: "GODA AI Dashboard Memory") {
                    rawText = res.text
                    engineUsed = res.engineUsed
                    break
                }
            }
        }

        if let rawText, let parsed = decodeMemoryJSON(rawText) {
            if let role = parsed.userRoleSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
                mem.userRoleSummary = role
            }
            if let brief = parsed.dailyExecutiveBrief?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
                mem.dailyExecutiveBrief = brief
            }
            if let aiProjects = parsed.projects, !aiProjects.isEmpty {
                var byKey: [String: TrackedProject] = Dictionary(uniqueKeysWithValues: mem.projects.map { (DatabaseStore.normalizeForSearch($0.name), $0) })
                for ap in aiProjects {
                    guard let name = ap.name?.trimmingCharacters(in: .whitespacesAndNewlines), name.count >= 2 else { continue }
                    let k = DatabaseStore.normalizeForSearch(name)
                    let st = ProjectHealthStatus.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(ap.status ?? "") == .orderedSame }) ?? .active
                    if var existing = byKey[k] {
                        existing.status = st
                        if let s = ap.summary, !s.isEmpty { existing.summary = s }
                        if let n = ap.nextAction, !n.isEmpty { existing.nextAction = n }
                        if let ppl = ap.relatedPeople, !ppl.isEmpty { existing.relatedPeople = ppl }
                        existing.mentionsCount += 1
                        existing.lastSeenAt = Date()
                        byKey[k] = existing
                    } else {
                        byKey[k] = TrackedProject(
                            name: name,
                            status: st,
                            summary: ap.summary ?? "",
                            nextAction: ap.nextAction ?? "",
                            relatedPeople: ap.relatedPeople ?? [],
                            mentionsCount: 1,
                            lastSeenAt: Date()
                        )
                    }
                }
                mem.projects = Array(byKey.values.sorted { $0.lastSeenAt > $1.lastSeenAt }.prefix(24))
            }
            if let aiPeople = parsed.keyPeople, !aiPeople.isEmpty {
                var byKey: [String: KeyPersonMemory] = Dictionary(uniqueKeysWithValues: mem.keyPeople.map { (DatabaseStore.normalizeForSearch($0.name), $0) })
                for ap in aiPeople {
                    guard let name = ap.name?.trimmingCharacters(in: .whitespacesAndNewlines), name.count >= 2 else { continue }
                    let k = DatabaseStore.normalizeForSearch(name)
                    if var existing = byKey[k] {
                        if let rh = ap.roleHint, !rh.isEmpty { existing.roleHint = rh }
                        existing.interactionCount += 1
                        existing.lastSeenAt = Date()
                        byKey[k] = existing
                    } else {
                        byKey[k] = KeyPersonMemory(name: name, roleHint: ap.roleHint ?? "Liên hệ công việc", interactionCount: 1, lastSeenAt: Date())
                    }
                }
                mem.keyPeople = Array(byKey.values.sorted { $0.interactionCount > $1.interactionCount }.prefix(30))
            }
            if let aiDecs = parsed.decisions, !aiDecs.isEmpty {
                mem.decisionAdvice = aiDecs.compactMap { d in
                    guard let title = d.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
                    return DecisionCard(
                        title: title,
                        context: d.context ?? "",
                        recommendation: d.recommendation ?? "",
                        impact: (d.impact ?? "Cao").contains("Cao") ? "Cao" : "Trung bình",
                        sourceLabel: "GODA AI"
                    )
                }
            }
        }

        mem.lastLearnedAt = Date()
        mem.totalLearnCycles += 1
        return (mem, engineUsed)
    }

    static func decodeMemoryJSON(_ raw: String) -> WorkMemoryAIResponse? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end else {
            return nil
        }
        let slice = String(cleaned[start...end])
        return try? JSONDecoder().decode(WorkMemoryAIResponse.self, from: Data(slice.utf8))
    }
}
