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

struct DailyWorkSnapshot: Identifiable, Codable, Equatable {
    var id: String { dayKey }
    var dayKey: String // yyyy-MM-dd
    var workMessagesCount: Int = 0
    var personalFilteredCount: Int = 0
    var urgentActionsCount: Int = 0
    var meetingsCount: Int = 0
    var aiChatQueriesCount: Int = 0
    var peakWorkHour: Int = 9
    var topTopic: String = ""
}

struct AIChatInsight: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var providerName: String // ChatGPT / Gemini / Claude / Perplexity
    var topic: String
    var detail: String
    var category: String = "Công việc"
    var count: Int = 1
    var lastSeenAt: Date = Date()
}

struct FilteredPersonalThread: Identifiable, Equatable {
    let id: String // threadKey
    let accountName: String
    let threadTitle: String
    let messageCount: Int
    let reason: String
}

struct WorkHabitInsights: Equatable {
    let peakHourRange: String          // e.g. "09:00 – 11:00"
    let peakWeekdayLabel: String       // e.g. "Thứ 4"
    let workloadDeltaPercent: Int      // e.g. +24 or -12 vs yesterday/7d avg
    let shiftHighlights: [String]      // Daily behavioral & workload change highlights
    let smartRecommendations: [String] // Concrete habit-based assistant recommendations
    let aiChatSummary: String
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
    var personalThreadKeys: [String] = [] // User-confirmed Personal threads (excluded from Work analytics)
    var workThreadKeys: [String] = []     // User-confirmed Work threads (always included in Work analytics)
    var personalAccountIDs: [String] = [] // Optional account-level Personal exclusion
    var dailySnapshots: [DailyWorkSnapshot] = []
    var aiChatInsights: [AIChatInsight] = []
    var daysTracked: [String] = []
    var completedDateKey: String = ""
    var completedCountToday: Int = 0
    var lastLearnedAt: Date? = nil
    var totalLearnCycles: Int = 0
    var persona: UserPersonaProfile = UserPersonaProfile()
    var pulseAnswers: [PulseAnswerRecord] = []
    var lastPulsePromptedAt: Date? = nil
    var pulseSnoozedUntil: Date? = nil
    var skippedPulseQuestionIDs: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userRoleSummary = (try? c.decode(String.self, forKey: .userRoleSummary)) ?? ""
        dailyExecutiveBrief = (try? c.decode(String.self, forKey: .dailyExecutiveBrief)) ?? ""
        projects = (try? c.decode([TrackedProject].self, forKey: .projects)) ?? []
        keyPeople = (try? c.decode([KeyPersonMemory].self, forKey: .keyPeople)) ?? []
        learnedRules = (try? c.decode([LearnedWorkRule].self, forKey: .learnedRules)) ?? []
        decisionAdvice = (try? c.decode([DecisionCard].self, forKey: .decisionAdvice)) ?? []
        completedActionKeys = (try? c.decode([String].self, forKey: .completedActionKeys)) ?? []
        dismissedActionKeys = (try? c.decode([String].self, forKey: .dismissedActionKeys)) ?? []
        boostedThreads = (try? c.decode([String: Int].self, forKey: .boostedThreads)) ?? [:]
        mutedThreads = (try? c.decode([String: Int].self, forKey: .mutedThreads)) ?? [:]
        personalThreadKeys = (try? c.decode([String].self, forKey: .personalThreadKeys)) ?? []
        workThreadKeys = (try? c.decode([String].self, forKey: .workThreadKeys)) ?? []
        personalAccountIDs = (try? c.decode([String].self, forKey: .personalAccountIDs)) ?? []
        dailySnapshots = (try? c.decode([DailyWorkSnapshot].self, forKey: .dailySnapshots)) ?? []
        aiChatInsights = (try? c.decode([AIChatInsight].self, forKey: .aiChatInsights)) ?? []
        daysTracked = (try? c.decode([String].self, forKey: .daysTracked)) ?? []
        completedDateKey = (try? c.decode(String.self, forKey: .completedDateKey)) ?? ""
        completedCountToday = (try? c.decode(Int.self, forKey: .completedCountToday)) ?? 0
        lastLearnedAt = try? c.decode(Date?.self, forKey: .lastLearnedAt)
        totalLearnCycles = (try? c.decode(Int.self, forKey: .totalLearnCycles)) ?? 0
        persona = (try? c.decode(UserPersonaProfile.self, forKey: .persona)) ?? UserPersonaProfile()
        pulseAnswers = (try? c.decode([PulseAnswerRecord].self, forKey: .pulseAnswers)) ?? []
        lastPulsePromptedAt = try? c.decode(Date?.self, forKey: .lastPulsePromptedAt)
        pulseSnoozedUntil = try? c.decode(Date?.self, forKey: .pulseSnoozedUntil)
        skippedPulseQuestionIDs = (try? c.decode([String].self, forKey: .skippedPulseQuestionIDs)) ?? []
    }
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

struct MemoryMaturityPillar: Identifiable, Equatable {
    let id: String
    let label: String
    let score: Int
    let maxScore: Int
    let detail: String
}

struct MemoryMaturityBreakdown: Equatable {
    let totalScore: Int
    let stageLabel: String
    let nextMilestoneHint: String
    let pillars: [MemoryMaturityPillar]
}

struct DashboardAnalytics: Equatable {
    let generatedAt: Date
    let totalMessages7d: Int
    let filteredPersonalCount7d: Int
    let filteredPersonalThreads: [FilteredPersonalThread]
    let aiChatMessages7d: Int
    let aiChatInsights: [AIChatInsight]
    let messagesToday: Int
    let needsReplyCount: Int
    let openActionsCount: Int
    let urgentActionsCount: Int
    let meetings7dCount: Int
    let overdueFollowUpsCount: Int
    let completedTodayCount: Int
    let focusHealthScore: Int
    let memoryMaturityScore: Int
    let memoryMaturityBreakdown: MemoryMaturityBreakdown
    let memoryDaysCount: Int
    let dailySeries: [DailyActivityPoint]
    let channelStats: [ChannelLoadStat]
    let unifiedActions: [UnifiedActionCard]
    let decisions: [DecisionCard]
    let hotProjects: [TrackedProject]
    let topPeople: [KeyPersonMemory]
    let habitInsights: WorkHabitInsights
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

    /// Honest, calibrated 5-pillar AI Work Understanding evaluation (0–100%).
    /// Prevents inflated scores on early days (e.g. 4 days of usage is ~20–30% "Đang làm quen", NOT 70%)
    /// and exposes transparent pillar breakdown so the user sees exactly why AI reached this score.
    static func computeMemoryMaturityBreakdown(
        memory: WorkMemoryProfile,
        messageDays: Int,
        meetingCount: Int,
        workMessagesCount: Int = 0,
        activeWorkChannels: Int = 0,
        workAIChatInsightsCount: Int? = nil
    ) -> MemoryMaturityBreakdown {
        let days = max(0, max(memory.daysTracked.count, messageDays))

        // Pillar 1: Real working-day span (max 25 pts -> requires ~30 working days to cover weekly & monthly cycles)
        let timeScore = min(25, Int(round(Double(min(days, 30)) / 30.0 * 25.0)))

        // Pillar 2: Multi-channel coverage & clean work volume (max 25 pts)
        let channelPts = min(8, activeWorkChannels * 2) // 4+ active work channels -> 8 pts
        let msgPts = min(10, Int(round(Double(min(workMessagesCount, 500)) / 500.0 * 10.0))) // 500+ clean work msgs -> 10 pts
        let mtgPts = min(7, meetingCount) // 7+ real GODA MiT meetings -> 7 pts
        let coverageScore = min(25, channelPts + msgPts + mtgPts)

        // Pillar 3: Direct user training & feedback signals (max 25 pts — strongest accuracy signal!)
        let surveyBonus = memory.persona.isPopulated ? 2 : 0
        let pulsePts = min(5, memory.pulseAnswers.count) // Answering periodic micro-pulse questions sharpens AI understanding!
        let rulePts = min(10, memory.learnedRules.count * 2) // 5+ explicit rules -> 10 pts
        let labeledThreads = Set(memory.personalThreadKeys)
            .union(memory.workThreadKeys)
            .union(memory.mutedThreads.keys)
            .union(memory.boostedThreads.keys).count
        let labelPts = min(8, labeledThreads) // 8+ classified threads -> 8 pts
        let actionFeedback = memory.completedActionKeys.count + memory.dismissedActionKeys.count
        let feedbackPts = min(7, actionFeedback / 4) // 28+ real user confirmations/dismissals -> 7 pts
        let trainingScore = min(25, rulePts + labelPts + feedbackPts + surveyBonus + pulsePts)

        // Pillar 4: Verified recurring projects, people & role context (max 15 pts)
        let repeatedProjects = memory.projects.filter { $0.mentionsCount >= 2 }.count
        let singleProjects = max(0, memory.projects.count - repeatedProjects)
        let projectPts = min(8, repeatedProjects * 2 + min(3, singleProjects))
        let verifiedPeople = memory.keyPeople.filter { $0.interactionCount >= 2 || !$0.roleHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        let peoplePts = min(5, verifiedPeople)
        let rolePts = memory.userRoleSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 2
        let contextScore = min(15, projectPts + peoplePts + rolePts)

        // Pillar 5: Sustained deep-learning cadence & clean work AI-chat insights (max 10 pts)
        let effectiveLearnDays = min(days, memory.totalLearnCycles)
        let learnPts = min(6, Int(round(Double(min(effectiveLearnDays, 14)) / 14.0 * 6.0)))
        let cleanAIInsightsCount = workAIChatInsightsCount ?? memory.aiChatInsights.filter { !isPersonalAIChatTopic($0.topic) }.count
        let aiInsightPts = min(4, cleanAIInsightsCount / 2)
        let learningScore = min(10, learnPts + aiInsightPts)

        let rawTotal = timeScore + coverageScore + trainingScore + contextScore + learningScore
        // Realism time-horizon ceiling: cannot claim deep understanding before observing enough work cycles!
        let ceiling: Int
        if days < 7 {
            ceiling = 35
        } else if days < 14 {
            ceiling = 55
        } else if days < 25 {
            ceiling = 78
        } else {
            ceiling = 100
        }
        let total = max(1, min(ceiling, min(100, rawTotal)))

        let stageLabel: String
        switch total {
        case 0..<25: stageLabel = "Mới khởi tạo"
        case 25..<50: stageLabel = "Đang làm quen"
        case 50..<75: stageLabel = "Hiểu khá tốt"
        case 75..<90: stageLabel = "Hiểu sâu công việc"
        default: stageLabel = "Trợ lý điều hành"
        }

        let hint: String
        if days < 7 {
            hint = "Mới thu thập \(days) ngày — cần tối thiểu 2–4 tuần làm việc thực tế & thêm quy tắc/phản hồi để AI nắm chuẩn nhịp việc."
        } else if memory.learnedRules.count < 3 {
            hint = "Hãy dạy thêm 2–3 quy tắc ưu tiên hoặc bấm Cá nhân / Bỏ qua trên các thẻ để AI hiểu chính xác gu lọc việc."
        } else if meetingCount < 3 {
            hint = "Ghi thêm biên bản cuộc họp GODA MiT giúp AI liên thông sâu quyết định họp với chat/email."
        } else if days < 25 {
            hint = "Đang tích lũy chu kỳ tuần (\(days)/30 ngày) — độ chính xác sẽ tăng mạnh khi đủ 1 chu kỳ báo cáo tháng."
        } else {
            hint = "AI đã tích lũy đủ chu kỳ dài hạn, tiếp tục phản hồi các thẻ hành động để giữ độ chính xác cao nhất."
        }

        let pillars: [MemoryMaturityPillar] = [
            MemoryMaturityPillar(id: "time", label: "Chu kỳ thời gian", score: timeScore, maxScore: 25, detail: "\(days)/30 ngày"),
            MemoryMaturityPillar(id: "coverage", label: "Dữ liệu sạch", score: coverageScore, maxScore: 25, detail: "\(activeWorkChannels) kênh · \(workMessagesCount) tin · \(meetingCount) họp"),
            MemoryMaturityPillar(id: "training", label: "Huấn luyện AI", score: trainingScore, maxScore: 25, detail: "\(memory.learnedRules.count) quy tắc · \(actionFeedback) phản hồi"),
            MemoryMaturityPillar(id: "context", label: "Dự án & Đầu mối", score: contextScore, maxScore: 15, detail: "\(memory.projects.count) dự án · \(memory.keyPeople.count) người"),
            MemoryMaturityPillar(id: "learning", label: "Học sâu & AI Chat", score: learningScore, maxScore: 10, detail: "\(memory.totalLearnCycles) lần · \(cleanAIInsightsCount) tri thức")
        ]

        return MemoryMaturityBreakdown(
            totalScore: total,
            stageLabel: stageLabel,
            nextMilestoneHint: hint,
            pillars: pillars
        )
    }

    /// Computes transparent 0–100% AI Work Memory maturity (backed by the calibrated 5-pillar model).
    static func computeMemoryMaturity(
        memory: WorkMemoryProfile,
        messageDays: Int,
        meetingCount: Int,
        workMessagesCount: Int = 0,
        activeWorkChannels: Int = 0
    ) -> Int {
        computeMemoryMaturityBreakdown(
            memory: memory,
            messageDays: messageDays,
            meetingCount: meetingCount,
            workMessagesCount: workMessagesCount,
            activeWorkChannels: activeWorkChannels
        ).totalScore
    }

    /// Filters out personal/lifestyle/entertainment prompts from ChatGPT/Gemini/Claude so only real work themes enter Work Memory.
    static func isPersonalAIChatTopic(_ text: String) -> Bool {
        let norm = DatabaseStore.normalizeForSearch(text)
        guard !norm.isEmpty else { return true }
        let personalPatterns = [
            "tu vi", "boi toan", "phong thuy", "nau an", "cong thuc nau", "mon an",
            "bai hat", "loi bai hat", "nhac suno", "prompt nhac", "tao nhac",
            "du lich tu tuc", "ve may bay", "dat phong khach san", "to tinh", "chuc sinh nhat",
            "hinh nen", "wallpaper", "xoa toa nha", "xoa vat the", "xoa nguoi",
            "them nguoi vao anh", "ghep anh", "chinh anh", "sua anh",
            "macbook cu", "dien thoai cu", "huy goi lightroom", "huy goi netflix", "huy goi spotify",
            "review phim", "choi game", "tap gym", "giam can", "cham soc da", "mua sam"
        ]
        return personalPatterns.contains(where: { norm.contains($0) })
    }

    /// Replaces impersonal generic Vietnamese phrases ("người dùng", "Người dùng", "chủ tài khoản")
    /// with the user's configured display name / honorific (e.g. "Anh Phan Nhật") everywhere in AI prose!
    static func personalizeUserPronouns(_ text: String, userGreetingName: String) -> String {
        let name = userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !text.isEmpty else { return text }
        var out = text
        let patterns: [(String, String)] = [
            (#"(?i)\bngười dùng hiện tại\b"#, name),
            (#"(?i)\bchủ tài khoản\b"#, name),
            (#"\bNgười dùng\b"#, name),
            (#"\bngười dùng\b"#, name),
            (#"\bNGƯỜI DÙNG\b"#, name.uppercased()),
        ]
        for (pat, rep) in patterns {
            if let rx = try? NSRegularExpression(pattern: pat) {
                out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..<out.endIndex, in: out), withTemplate: rep)
            }
        }
        return out
    }

    /// Retroactively personalizes all cached AI strings inside `WorkMemoryProfile` when the user updates their name.
    static func personalizeMemory(_ memory: inout WorkMemoryProfile, userGreetingName: String) {
        let name = userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        memory.userRoleSummary = personalizeUserPronouns(memory.userRoleSummary, userGreetingName: name)
        memory.dailyExecutiveBrief = personalizeUserPronouns(memory.dailyExecutiveBrief, userGreetingName: name)
        for i in memory.decisionAdvice.indices {
            memory.decisionAdvice[i].title = personalizeUserPronouns(memory.decisionAdvice[i].title, userGreetingName: name)
            memory.decisionAdvice[i].context = personalizeUserPronouns(memory.decisionAdvice[i].context, userGreetingName: name)
            memory.decisionAdvice[i].recommendation = personalizeUserPronouns(memory.decisionAdvice[i].recommendation, userGreetingName: name)
        }
        for i in memory.projects.indices {
            memory.projects[i].summary = personalizeUserPronouns(memory.projects[i].summary, userGreetingName: name)
            memory.projects[i].nextAction = personalizeUserPronouns(memory.projects[i].nextAction, userGreetingName: name)
        }
        for i in memory.learnedRules.indices {
            memory.learnedRules[i].text = personalizeUserPronouns(memory.learnedRules[i].text, userGreetingName: name)
            if memory.learnedRules[i].source.caseInsensitiveCompare("Người dùng") == .orderedSame {
                memory.learnedRules[i].source = name
            }
        }
    }

    static func threadClassificationKey(accountName: String, threadTitle: String) -> String {
        "\(DatabaseStore.normalizeForSearch(accountName))::\(DatabaseStore.normalizeForSearch(threadTitle))"
    }

    /// Identifies whether an account or captured message originates from a logged-in AI Assistant (ChatGPT, Gemini, Claude, Perplexity, Copilot).
    static func isAIChatAccount(_ account: ChatAccount) -> Bool {
        if account.category == .ai { return true }
        let hay = "\(account.serviceID) \(account.name) \(account.urlString)".lowercased()
        return hay.contains("chatgpt") || hay.contains("openai.com") || hay.contains("gemini.google")
            || hay.contains("claude.ai") || hay.contains("perplexity") || hay.contains("copilot.microsoft")
    }

    static func isAIChatMessage(_ msg: CapturedMessage, accountsByID: [UUID: ChatAccount]) -> Bool {
        if let acc = accountsByID[msg.accountID], isAIChatAccount(acc) { return true }
        let hay = "\(msg.accountName) \(msg.threadTitle)".lowercased()
        return hay.contains("chatgpt") || hay.contains("gemini") || hay.contains("claude")
            || hay.contains("perplexity") || hay.contains("copilot")
    }

    /// Classifies a message/thread strictly into **Work** vs **Personal** using user overrides, account category,
    /// thread/sender signals and Vietnamese/English business vs personal-life semantics.
    static func classifyWorkVsPersonal(
        message: CapturedMessage,
        account: ChatAccount?,
        memory: WorkMemoryProfile
    ) -> (isWork: Bool, confidence: Int, reason: String) {
        let tKey = threadClassificationKey(accountName: message.accountName, threadTitle: message.threadTitle)
        let normThread = DatabaseStore.normalizeForSearch(message.threadTitle)

        // 1) Explicit user overrides always win (100% accuracy!)
        if memory.personalThreadKeys.contains(tKey) || memory.personalThreadKeys.contains(normThread) {
            return (false, 100, "Bạn đã đánh dấu là Cá nhân")
        }
        if memory.workThreadKeys.contains(tKey) || memory.workThreadKeys.contains(normThread) {
            return (true, 100, "Bạn đã đánh dấu là Công việc")
        }
        if memory.personalAccountIDs.contains(message.accountID.uuidString) {
            return (false, 95, "Tài khoản đặt là Cá nhân")
        }

        let accNameLow = (account?.name ?? message.accountName).lowercased()
        let threadLow = message.threadTitle.lowercased()
        let senderLow = message.sender.lowercased()
        let contentLow = message.content.lowercased()
        let combined = "\(threadLow) \(senderLow) \(contentLow)"

        // 1.5) Immediate Personal / Buy-Sell Marketplace / Hobby Group filter
        // (Must run BEFORE work keywords so e.g. "[GIÁ CÔNG KHAI] Chợ đồ cũ FPT" is NEVER mistaken for FPT work!)
        let nonWorkMarketplaceGroups: [(String, String)] = [
            ("chợ đồ cũ", "Nhóm mua bán / Chợ đồ cũ"),
            ("cũ người mới ta", "Nhóm mua bán / Chợ đồ cũ"),
            ("giá công khai", "Nhóm mua bán / Thanh lý"),
            ("thanh lý đồ", "Nhóm thanh lý cá nhân"),
            ("pass đồ", "Nhóm pass đồ cá nhân"),
            ("chợ cư dân", "Nhóm cư dân / Mua bán"),
            ("gom đơn ăn", "Nhóm ăn uống / Gom đơn"),
            ("hội review quán", "Nhóm ăn uống / Giải trí"),
            ("đồng hương", "Nhóm đồng hương / Xã giao"),
            ("hội đồng niên", "Nhóm bạn bè / Đồng niên"),
        ]
        for (marker, reason) in nonWorkMarketplaceGroups where threadLow.contains(marker) {
            return (false, 94, reason)
        }

        var workScore = 0
        var personalScore = 0
        var workHit = ""
        var personalHit = ""

        // 2) Account category baseline
        if let acc = account {
            switch acc.category {
            case .work, .sales:
                workScore += 55
                workHit = "Kênh công việc (\(acc.name))"
            case .ai:
                workScore += 20
            case .messaging, .custom:
                if accNameLow.contains("fpt") || accNameLow.contains("agency") || accNameLow.contains("công việc") || accNameLow.contains("work") || accNameLow.contains("goda") || accNameLow.contains("oa") {
                    workScore += 35
                    workHit = "Tài khoản công việc"
                } else if accNameLow.contains("cá nhân") || accNameLow.contains("personal") || acc.adapter == .messenger {
                    personalScore += 18
                }
            }
        } else if accNameLow.contains("fpt") || accNameLow.contains("outlook") || accNameLow.contains("slack") || accNameLow.contains("teams") || accNameLow.contains("goda mit") {
            workScore += 55
            workHit = "Kênh công việc"
        }

        // 3) Strong business/work semantic markers
        let strongWorkTerms: [(String, Int)] = [
            ("báo cáo", 28), ("kpi", 32), ("doanh thu", 30), ("hợp đồng", 30), ("báo giá", 30),
            ("khách hàng", 26), ("dự án", 26), ("deadline", 28), ("phê duyệt", 28), ("duyệt", 20),
            ("ngân sách", 28), ("tạm ứng", 28), ("thanh toán", 24), ("hóa đơn", 24), ("kế hoạch", 22),
            ("chiến dịch", 26), ("biên bản", 30), ("lịch họp", 28), ("cuộc họp", 26), ("họp ", 20),
            ("slide", 22), ("ticket", 28), ("phân quyền", 28), ("nhân sự", 26), ("tuyển dụng", 26),
            ("chi nhánh", 26), ("phòng ban", 26), ("khối kinh doanh", 32), ("kỹ thuật viên", 26),
            ("năng suất", 26), ("công tác", 24), ("quy trình", 24), ("chỉ tiêu", 26), ("doanh số", 28),
            ("cskh", 28), ("bàn giao", 26), ("nghiệm thu", 28), ("đơn hàng", 22), ("tồn kho", 24),
            ("proposal", 26), ("brief", 24), ("invoice", 26), ("sprint", 26), ("release", 22),
            ("deploy", 24), ("roadmap", 26), ("meeting", 24), ("webex", 26), ("teams", 20),
            ("goda", 26), ("fpt", 24), ("ftel", 26), ("yep", 24), ("ecom", 24), ("marketing", 22),
            ("đối tác", 24), ("nhà cung cấp", 26), ("lương thưởng", 26), ("đào tạo", 22), ("tư vấn", 18)
        ]
        for (term, pts) in strongWorkTerms where combined.contains(term) {
            workScore += pts
            if workHit.isEmpty { workHit = "Từ khóa công việc: \(term.trimmingCharacters(in: .whitespaces))" }
        }

        // 4) Strong personal / family / social / casual markers
        let strongPersonalThreadTerms: [(String, Int, String)] = [
            ("gia đình", 60, "Nhóm gia đình"), ("nhà mình", 55, "Nhóm gia đình"), ("họ hàng", 60, "Nhóm gia đình"),
            ("vợ yêu", 65, "Người thân"), ("chồng yêu", 65, "Người thân"), ("bà xã", 65, "Người thân"), ("ông xã", 65, "Người thân"),
            ("mẹ ", 48, "Người thân"), ("mẹ yêu", 60, "Người thân"), ("ba ", 44, "Người thân"), ("bố ", 44, "Người thân"),
            ("con gái", 50, "Gia đình"), ("con trai", 50, "Gia đình"), ("hội bạn", 52, "Bạn bè cá nhân"),
            ("cấp 3", 55, "Bạn học cũ"), ("đại học", 35, "Bạn học"), ("đi nhậu", 55, "Sinh hoạt cá nhân"),
            ("bóng đá", 42, "Thể thao cá nhân"), ("pickleball", 42, "Thể thao cá nhân"), ("cầu lông", 42, "Thể thao cá nhân"),
            ("chạy bộ", 40, "Thể thao cá nhân"), ("du lịch", 36, "Du lịch cá nhân"), ("phụ huynh", 55, "Trường học/Phụ huynh"),
            ("lớp con", 55, "Trường học/Phụ huynh"), ("chung cư", 48, "Cư dân/Nhà ở"), ("cư dân", 48, "Cư dân/Nhà ở")
        ]
        for (term, pts, reason) in strongPersonalThreadTerms where threadLow.contains(term) || senderLow.contains(term) {
            personalScore += pts
            if personalHit.isEmpty { personalHit = reason }
        }

        let casualContentTerms: [(String, Int, String)] = [
            ("ăn cơm chưa", 48, "Trò chuyện cá nhân"), ("về chưa", 42, "Trò chuyện cá nhân"),
            ("ngủ ngon", 48, "Trò chuyện cá nhân"), ("đi chợ", 48, "Sinh hoạt cá nhân"),
            ("mua đồ ăn", 45, "Sinh hoạt cá nhân"), ("trà sữa", 38, "Ăn uống cá nhân"),
            ("đi nhậu", 48, "Tụ tập cá nhân"), ("sinh nhật", 35, "Sự kiện cá nhân"),
            ("đám cưới", 42, "Sự kiện cá nhân"), ("thiệp mời", 40, "Sự kiện cá nhân"),
            ("grabfood", 45, "Đặt đồ cá nhân"), ("shopeefood", 45, "Đặt đồ cá nhân"),
            ("tiền điện", 40, "Hóa đơn gia đình"), ("tiền nước", 40, "Hóa đơn gia đình"),
            ("đón con", 55, "Gia đình"), ("học phí", 45, "Gia đình"),
            ("chúc mừng năm mới", 32, "Lời chúc"), ("yêu quá", 45, "Tình cảm cá nhân"),
            ("nhớ anh", 52, "Tình cảm cá nhân"), ("nhớ em", 52, "Tình cảm cá nhân"),
            ("cuối tuần đi chơi", 48, "Giải trí cá nhân"), ("xem phim", 38, "Giải trí cá nhân")
        ]
        for (term, pts, reason) in casualContentTerms where contentLow.contains(term) {
            personalScore += pts
            if personalHit.isEmpty { personalHit = reason }
        }

        // Pure short chitchat on non-work messaging apps with 0 work terms
        let trimmedLen = contentLow.trimmingCharacters(in: .whitespacesAndNewlines).count
        if workScore == 0 && (account?.category == .messaging || accNameLow.contains("messenger")) {
            let pureChitChat = ["ok", "oke", "okay", "haha", "hihi", "hehe", "uh", "ừ", "dạ", "vâng", "được", "👍", "❤️", "😂"]
            if trimmedLen <= 14 || pureChitChat.contains(contentLow.trimmingCharacters(in: .whitespacesAndNewlines)) {
                personalScore += 24
                if personalHit.isEmpty { personalHit = "Tin trò chuyện ngắn không chứa ngữ cảnh công việc" }
            }
        }

        if personalScore > workScore && personalScore >= 24 {
            let conf = min(98, 55 + (personalScore - workScore))
            return (false, conf, personalHit.isEmpty ? "Nội dung cá nhân" : personalHit)
        }
        let conf = min(98, 55 + max(0, workScore - personalScore))
        return (true, conf, workHit.isEmpty ? "Ngữ cảnh công việc" : workHit)
    }

    static func markThreadAsPersonal(accountName: String, threadTitle: String, in memory: inout WorkMemoryProfile) {
        let key = threadClassificationKey(accountName: accountName, threadTitle: threadTitle)
        memory.workThreadKeys.removeAll { $0 == key }
        if !memory.personalThreadKeys.contains(key) {
            memory.personalThreadKeys.append(key)
        }
    }

    static func markThreadAsWork(accountName: String, threadTitle: String, in memory: inout WorkMemoryProfile) {
        let key = threadClassificationKey(accountName: accountName, threadTitle: threadTitle)
        memory.personalThreadKeys.removeAll { $0 == key }
        if !memory.workThreadKeys.contains(key) {
            memory.workThreadKeys.append(key)
        }
    }

    /// Distills work-relevant insights & active research themes from logged-in ChatGPT / Gemini / Claude / Perplexity sessions.
    static func extractAIChatInsights(
        from aiMessages: [CapturedMessage],
        existing: [AIChatInsight]
    ) -> [AIChatInsight] {
        // Retroactively purge any casual/personal topics previously stored in memory
        let cleanExisting = existing.filter { !isPersonalAIChatTopic($0.topic) && !isPersonalAIChatTopic($0.detail) }
        var byKey: [String: AIChatInsight] = Dictionary(uniqueKeysWithValues: cleanExisting.map {
            (DatabaseStore.normalizeForSearch("\($0.providerName)::\($0.topic)"), $0)
        })

        for msg in aiMessages where msg.isMe || msg.content.hasPrefix("[Chủ đề ") {
            let raw = msg.content
                .replacingOccurrences(of: "[Chủ đề ChatGPT gần đây]", with: "")
                .replacingOccurrences(of: "[Chủ đề Gemini gần đây]", with: "")
                .replacingOccurrences(of: "[Chủ đề Claude gần đây]", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw.count >= 6 else { continue }

            // Skip purely personal/casual AI prompts (recipes, horoscopes, music prompts, wallpapers, device shopping, etc.)
            if isPersonalAIChatTopic(raw) { continue }
            let low = raw.lowercased()

            let provider: String = {
                let a = msg.accountName.lowercased()
                if a.contains("chatgpt") || msg.content.contains("ChatGPT") { return "ChatGPT" }
                if a.contains("gemini") || msg.content.contains("Gemini") { return "Gemini" }
                if a.contains("claude") || msg.content.contains("Claude") { return "Claude" }
                if a.contains("perplexity") { return "Perplexity" }
                return msg.accountName
            }()

            let topic: String
            if !msg.threadTitle.isEmpty && !["chatgpt", "google gemini", "gemini", "claude ai", "claude"].contains(msg.threadTitle.lowercased()) && !msg.content.hasPrefix("[Chủ đề ") {
                topic = String(msg.threadTitle.prefix(72))
            } else {
                topic = String(raw.prefix(72))
            }
            let detail = raw.count > 140 ? String(raw.prefix(137)) + "…" : raw
            let cat: String = {
                if low.contains("code") || low.contains("swift") || low.contains("api") || low.contains("agent") || low.contains("automation") || low.contains("tự động") {
                    return "Công nghệ & AI"
                }
                if low.contains("kpi") || low.contains("doanh thu") || low.contains("kinh doanh") || low.contains("báo cáo") || low.contains("chiến lược") || low.contains("ngân sách") {
                    return "Kinh doanh & Chiến lược"
                }
                if low.contains("marketing") || low.contains("content") || low.contains("meta") || low.contains("slide") || low.contains("kịch bản") {
                    return "Marketing & Nội dung"
                }
                if low.contains("nhân sự") || low.contains("lương") || low.contains("đào tạo") || low.contains("quy trình") {
                    return "Vận hành & Nhân sự"
                }
                return "Nghiên cứu công việc"
            }()

            let key = DatabaseStore.normalizeForSearch("\(provider)::\(topic)")
            if var cur = byKey[key] {
                cur.count += 1
                if msg.capturedAt > cur.lastSeenAt {
                    cur.lastSeenAt = msg.capturedAt
                    cur.detail = detail
                }
                byKey[key] = cur
            } else {
                byKey[key] = AIChatInsight(
                    providerName: provider,
                    topic: topic,
                    detail: detail,
                    category: cat,
                    count: 1,
                    lastSeenAt: msg.capturedAt
                )
            }
        }

        return byKey.values
            .sorted { lhs, rhs in
                if lhs.lastSeenAt != rhs.lastSeenAt { return lhs.lastSeenAt > rhs.lastSeenAt }
                return lhs.count > rhs.count
            }
            .prefix(14)
            .map { $0 }
    }

    /// Compact context block injected into GODA AI Digest, GODA MiT Minutes & Ask GODA RAG
    /// so EVERY AI call gets measurably sharper as days pass!
    /// Set `forDigest: true` to include ONLY user preferences/rules/muted/boosted threads — NEVER stale
    /// historical projects or old `nextAction`s that small LLMs could hallucinate onto unrelated new chats.
    static func buildMemoryContextPrompt(from memory: WorkMemoryProfile, userGreetingName: String = "", forDigest: Bool = false) -> String {
        var parts: [String] = []
        let cleanName = userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty {
            parts.append("- Tên / danh xưng người dùng (hãy gọi trực tiếp bằng tên này, KHÔNG dùng từ chung chung 'người dùng'): \(cleanName)")
        }
        // Always include user's explicit persona preferences (style, decision mode, minutes depth) — these are static preferences, NOT stale tasks!
        let p = memory.persona
        var styleBits: [String] = []
        if !p.assistantStyle.isEmpty { styleBits.append("phong cách: \(p.assistantStyle)") }
        if !p.decisionStyle.isEmpty { styleBits.append("kiểu quyết định: \(p.decisionStyle)") }
        if !p.managementStyle.isEmpty { styleBits.append("vai trò vận hành: \(p.managementStyle)") }
        if !p.minutesStyle.isEmpty { styleBits.append("chuẩn biên bản MiT: \(p.minutesStyle)") }
        if !styleBits.isEmpty {
            parts.append("- Sở thích & phong cách trợ lý của chủ tài khoản: \(styleBits.joined(separator: "; "))")
        }
        if !forDigest {
            let role = memory.userRoleSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !role.isEmpty {
                parts.append("- Vai trò & trọng tâm công việc: \(role)")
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
            let aiTopics = memory.aiChatInsights.prefix(6)
            if !aiTopics.isEmpty {
                let aiStr = aiTopics.map { "[\($0.providerName) • \($0.category)] \($0.topic)" }.joined(separator: "; ")
                parts.append("- Chủ đề công việc gần đây thường trao đổi trên ChatGPT/Gemini/Claude: \(aiStr)")
            }
        }
        let rules = memory.learnedRules.prefix(10)
        if !rules.isEmpty {
            let rStr = rules.map { "[\($0.kind.rawValue)] \($0.text)" }.joined(separator: "; ")
            parts.append("- Quy tắc ưu tiên đã dạy: \(rStr)")
        }
        let muted = memory.mutedThreads.filter { $0.value >= 2 }.keys.sorted().prefix(6)
        if !muted.isEmpty {
            parts.append("- Nhóm/chủ đề thường bỏ qua (xếp FYI): \(muted.joined(separator: ", "))")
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

    /// Detects raw spoken transcript fragments accidentally saved as meeting action items by legacy offline fallback
    /// (e.g. `"[00:00] Bạn: rất là hay luôn..."` or `"Em nghĩ là sẽ có 3 việc"`).
    static func isRawTranscriptNoiseAction(_ task: String, owner: String = "") -> Bool {
        let trimmed = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return true }
        // Starts with transcript timestamp `[00:00]` or speaker prefix `Bạn:` / `Người bên kia:`
        if trimmed.range(of: #"^\[\d{1,2}:\d{2}(?::\d{2})?\]"#, options: .regularExpression) != nil { return true }
        if trimmed.hasPrefix("Bạn:") || trimmed.hasPrefix("Người bên kia:") || trimmed.hasPrefix("Người nói ") { return true }
        let low = trimmed.lowercased()
        let chatterStarts = ["em nghĩ là", "chị nghĩ là", "anh nghĩ là", "rất là hay", "vậy thì cái này", "đấy thì cái", "nên là cái", "tức là", "thì là"]
        if chatterStarts.contains(where: { low.hasPrefix($0) }) { return true }
        // Legacy offline fallback stamped owner == "Cần xác nhận" on raw long spoken sentences
        if owner == "Cần xác nhận" && (trimmed.contains("Bạn:") || trimmed.contains("Người bên kia:") || trimmed.count > 125) {
            return true
        }
        return false
    }

    /// Deterministic local executive analytics engine: runs in <15ms on startup with ZERO API latency.
    /// Separates Work vs Personal messages AND distills ChatGPT/Gemini/Claude knowledge streams automatically!
    static func computeDashboardAnalytics(
        messages: [CapturedMessage],
        meetings: [MeetingRecord],
        reports: [DigestReport],
        followUps: [FollowUpItem],
        accounts: [ChatAccount],
        memory: WorkMemoryProfile,
        workOnly: Bool = true,
        includeAIChatsLearning: Bool = true,
        userGreetingName: String = "",
        now: Date = Date()
    ) -> DashboardAnalytics {
        let cal = Calendar(identifier: .gregorian)
        let todayStart = cal.startOfDay(for: now)
        let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
        let sevenDaysAgo = cal.date(byAdding: .day, value: -6, to: todayStart) ?? now.addingTimeInterval(-6 * 86_400)
        let todayKey = isoDayKey(for: now)
        let accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })

        // Partition messages into: (A) AI Assistant Chats, (B) Work Messages (deduplicated per day/thread/prefix), (C) Personal Messages
        var aiChatMessagesAll: [CapturedMessage] = []
        var workMessagesAll: [CapturedMessage] = []
        var seenWorkDedupKeys = Set<String>()
        var filteredPersonal7dCount = 0
        var filteredPersonalMap: [String: (acc: String, title: String, count: Int, reason: String)] = [:]

        for rawMsg in messages {
            let m = AIEngine.repairMisattributedSidebarPreview(rawMsg)
            if isAIChatMessage(m, accountsByID: accountsByID) {
                aiChatMessagesAll.append(m)
                continue
            }
            let cls = classifyWorkVsPersonal(message: m, account: accountsByID[m.accountID], memory: memory)
            if workOnly && !cls.isWork {
                if m.capturedAt >= sevenDaysAgo {
                    filteredPersonal7dCount += 1
                    let tKey = threadClassificationKey(accountName: m.accountName, threadTitle: m.threadTitle)
                    var cur = filteredPersonalMap[tKey] ?? (m.accountName, m.threadTitle, 0, cls.reason)
                    cur.count += 1
                    filteredPersonalMap[tKey] = cur
                }
            } else {
                // Deduplicate identical DOM scrollback re-captures within the same day & thread so charts never double-count!
                let dayKey = isoDayKey(for: m.capturedAt)
                let normPrefix = DatabaseStore.normalizeForSearch(String(m.content.prefix(65)))
                let dedupKey = "\(dayKey)|\(m.accountID.uuidString)|\(m.threadTitle.lowercased().prefix(36))|\(normPrefix)"
                if !normPrefix.isEmpty && seenWorkDedupKeys.contains(dedupKey) {
                    continue
                }
                if !normPrefix.isEmpty { seenWorkDedupKeys.insert(dedupKey) }
                workMessagesAll.append(m)
            }
        }

        let filteredPersonalThreads = filteredPersonalMap
            .map { FilteredPersonalThread(id: $0.key, accountName: $0.value.acc, threadTitle: $0.value.title, messageCount: $0.value.count, reason: $0.value.reason) }
            .sorted { $0.messageCount > $1.messageCount }

        let recentMessages = workMessagesAll.filter { $0.capturedAt >= sevenDaysAgo }
        let todayMessages = workMessagesAll.filter { $0.capturedAt >= todayStart }
        let yesterdayMessages = workMessagesAll.filter { $0.capturedAt >= yesterdayStart && $0.capturedAt < todayStart }
        let recentAIMessages = includeAIChatsLearning ? aiChatMessagesAll.filter { $0.capturedAt >= sevenDaysAgo } : []
        let distilledAIInsights = includeAIChatsLearning
            ? extractAIChatInsights(from: recentAIMessages, existing: memory.aiChatInsights)
            : []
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

        // 3B) GODA MiT Meeting Action Items (recent 14 days — filter out legacy raw transcript noise & cap per meeting!)
        for mtg in meetings.prefix(8) {
            let cleanItems = mtg.actionItems
                .filter { !$0.isDone && !isRawTranscriptNoiseAction($0.task, owner: $0.owner) }
                .sorted { lhs, rhs in
                    let lScore = (lhs.priority.lowercased() == "high" ? 2 : 0) + (lhs.dueDate != nil ? 1 : 0)
                    let rScore = (rhs.priority.lowercased() == "high" ? 2 : 0) + (rhs.dueDate != nil ? 1 : 0)
                    return lScore > rScore
                }
                .prefix(5)
            for item in cleanItems {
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

        // 3C) Latest Digest Action Items (guard legacy unverified reports against ghost/hallucinated items!)
        if let latest = reports.first {
            for a in latest.actionItems {
                let key = "dig:\(DatabaseStore.normalizeForSearch(a.title).prefix(56))"
                let isMuted = mutedLower.contains(a.sourceThread.lowercased())
                if isMuted { continue }
                let detailText = (a.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // If this action item came from a legacy report without a verified evidence snippet,
                // strictly verify it against messages in THAT SAME account & thread before showing it on the Dashboard.
                if detailText.isEmpty && !recentMessages.isEmpty && a.accountName != "GODA MiT" {
                    let grounded = AIEngine.findBestGroundedSource(
                        title: a.title,
                        evidence: nil,
                        accountName: a.accountName,
                        sourceThread: a.sourceThread,
                        in: recentMessages,
                        strictScope: true
                    )
                    if grounded == nil { continue }
                }
                let high = a.priority.lowercased() == "high"
                let boosted = boostedLower.contains(a.sourceThread.lowercased()) ? 10 : 0
                let accID = accounts.first(where: { $0.name.caseInsensitiveCompare(a.accountName) == .orderedSame })?.id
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

        // 4) Decisions & Bottlenecks Radar (combine AI memory decisions + live heuristic triggers, always personalized!)
        var decisions: [DecisionCard] = memory.decisionAdvice.map { d in
            var copy = d
            copy.title = personalizeUserPronouns(d.title, userGreetingName: userGreetingName)
            copy.context = personalizeUserPronouns(d.context, userGreetingName: userGreetingName)
            copy.recommendation = personalizeUserPronouns(d.recommendation, userGreetingName: userGreetingName)
            return copy
        }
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
            .map { proj -> TrackedProject in
                var p = proj
                p.summary = personalizeUserPronouns(p.summary, userGreetingName: userGreetingName)
                p.nextAction = personalizeUserPronouns(p.nextAction, userGreetingName: userGreetingName)
                return p
            }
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
        let substantiveWorkMsgCount = workMessagesAll.filter {
            !AIEngine.isPureAcknowledgment($0.content)
                && AIEngine.classifyNeedsReply(content: $0.content, title: $0.threadTitle, isMe: false).reason != "Thông báo / CC"
        }.count
        let activeWorkChannelCount = Set(workMessagesAll.map(\.accountName)).count
        let maturityBreakdown = computeMemoryMaturityBreakdown(
            memory: memory,
            messageDays: allUniqueDayKeys.count,
            meetingCount: meetings.count,
            workMessagesCount: substantiveWorkMsgCount,
            activeWorkChannels: activeWorkChannelCount,
            workAIChatInsightsCount: distilledAIInsights.count
        )
        let memoryMaturity = maturityBreakdown.totalScore

        // 7) Daily Deep-Learning Habit & Shift Insights
        var hourHistogram: [Int: Int] = [:]
        var weekdayHistogram: [Int: Int] = [:]
        for m in recentMessages {
            let hr = cal.component(.hour, from: m.capturedAt)
            let wd = cal.component(.weekday, from: m.capturedAt)
            hourHistogram[hr, default: 0] += 1
            weekdayHistogram[wd, default: 0] += 1
        }
        let peakHour = hourHistogram.max(by: { $0.value < $1.value })?.key ?? 9
        let peakEnd = min(23, peakHour + 2)
        let peakHourRange = String(format: "%02d:00 – %02d:00", peakHour, peakEnd)
        let weekdayNames = [1: "Chủ nhật", 2: "Thứ 2", 3: "Thứ 3", 4: "Thứ 4", 5: "Thứ 5", 6: "Thứ 6", 7: "Thứ 7"]
        let peakWD = weekdayHistogram.max(by: { $0.value < $1.value })?.key ?? cal.component(.weekday, from: now)
        let peakWeekdayLabel = weekdayNames[peakWD] ?? "Thứ 4"

        let baselineDaily = max(1, yesterdayMessages.count > 0 ? yesterdayMessages.count : (recentMessages.count / 7))
        let workloadDeltaPercent = todayMessages.isEmpty && recentMessages.isEmpty
            ? 0
            : Int(round(Double(todayMessages.count - baselineDaily) / Double(baselineDaily) * 100.0))

        let greetPrefix = userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Bạn"
            : userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines)

        var shiftHighlights: [String] = []
        if workloadDeltaPercent >= 20 {
            shiftHighlights.append("Khối lượng tin công việc hôm nay tăng +\(workloadDeltaPercent)% so với nhịp thường ngày — cần tập trung xử lý \(urgentCount) đầu việc ưu tiên cao trước.")
        } else if workloadDeltaPercent <= -20 && !recentMessages.isEmpty {
            shiftHighlights.append("Nhịp tin công việc hôm nay nhẹ hơn \(abs(workloadDeltaPercent))% — khung giờ lý tưởng để chốt các đầu việc sâu hoặc rà soát kế hoạch.")
        } else if !recentMessages.isEmpty {
            shiftHighlights.append("Nhịp công việc ổn định, tập trung cao nhất vào khung \(peakHourRange) (ngày bận nhất tuần: \(peakWeekdayLabel)).")
        }
        if filteredPersonal7dCount > 0 {
            shiftHighlights.append("Bộ lọc Work-Only đã tự động tách \(filteredPersonal7dCount) tin nhắn cá nhân (\(filteredPersonalThreads.count) luồng) để chỉ số & biểu đồ phản ánh đúng 100% công việc.")
        }
        if let busiest = channelStats.first {
            shiftHighlights.append("Kênh công việc chiếm tỷ trọng lớn nhất 7 ngày qua là \(busiest.accountName) (\(Int(round(busiest.sharePercent)))% • \(busiest.needsReplyCount) tin cần phản hồi).")
        }
        if !distilledAIInsights.isEmpty {
            let providers = Array(Set(distilledAIInsights.map(\.providerName))).sorted().joined(separator: ", ")
            let topCats = Array(Set(distilledAIInsights.prefix(5).map(\.category))).prefix(2).joined(separator: " & ")
            shiftHighlights.append("Đã học từ \(providers): \(greetPrefix) đang tập trung nghiên cứu mạnh về \(topCats).")
        }

        var smartRecs: [String] = []
        if latestReplyByThread.count >= 3 {
            smartRecs.append("Nên dành 15 phút xử lý gọn \(latestReplyByThread.count) luồng đang chờ phản hồi trước khung cao điểm \(peakHourRange).")
        }
        if overdueFollowUpsCount > 0 {
            smartRecs.append("Có \(overdueFollowUpsCount) lời nhắc việc đã quá hạn — ưu tiên mở nguồn kiểm tra & chốt tiến độ ngay.")
        }
        if recentMeetings.count > 0 && sortedActions.contains(where: { $0.source == .meeting }) {
            let mitCount = sortedActions.filter { $0.source == .meeting }.count
            smartRecs.append("Còn \(mitCount) đầu việc rút từ biên bản họp GODA MiT chưa đóng — bấm 'Xong' hoặc 'Nhắc 4h' ngay trên thẻ.")
        }
        if distilledAIInsights.isEmpty {
            smartRecs.append("Đăng nhập ChatGPT / Gemini / Claude trong thanh bên để GODA AI hiểu thêm các chủ đề \(greetPrefix) đang nghiên cứu mỗi ngày.")
        }

        let aiChatSummary: String
        if distilledAIInsights.isEmpty {
            aiChatSummary = "Chưa có dữ liệu trao đổi công việc từ ChatGPT / Gemini / Claude. Mở tab trợ lý AI đã đăng nhập trong app rồi bấm 'Quét tri thức AI'."
        } else {
            let topTopic = distilledAIInsights.first?.topic ?? ""
            aiChatSummary = "Đã tổng hợp \(distilledAIInsights.count) chủ đề công việc từ trợ lý AI đã đăng nhập — nổi bật gần nhất: \"\(topTopic)\"."
        }

        let habitInsights = WorkHabitInsights(
            peakHourRange: peakHourRange,
            peakWeekdayLabel: peakWeekdayLabel,
            workloadDeltaPercent: workloadDeltaPercent,
            shiftHighlights: shiftHighlights,
            smartRecommendations: smartRecs,
            aiChatSummary: aiChatSummary
        )

        // 8) Executive Daily Headline (personalized with user's configured name — NEVER leaks "người dùng"!)
        let execHeadline: String
        if !memory.dailyExecutiveBrief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            execHeadline = personalizeUserPronouns(memory.dailyExecutiveBrief, userGreetingName: userGreetingName)
        } else if sortedActions.isEmpty {
            execHeadline = "Nhịp công việc của \(greetPrefix) đang rất gọn gàng! Bấm 'AI Học sâu & Phân tích' để GODA AI cập nhật bối cảnh mới nhất từ kênh làm việc, họp GODA MiT và ChatGPT/Gemini."
        } else {
            let topTask = sortedActions.first?.title ?? ""
            let filterNote = filteredPersonal7dCount > 0 ? " (đã lọc bỏ \(filteredPersonal7dCount) tin cá nhân)" : ""
            execHeadline = "Hôm nay \(greetPrefix) có \(sortedActions.count) việc công việc cần lưu ý\(filterNote): \(urgentCount) việc ưu tiên cao, \(latestReplyByThread.count) luồng chờ phản hồi. Ưu tiên số 1: \(topTask)"
        }

        return DashboardAnalytics(
            generatedAt: now,
            totalMessages7d: recentMessages.count,
            filteredPersonalCount7d: filteredPersonal7dCount,
            filteredPersonalThreads: filteredPersonalThreads,
            aiChatMessages7d: recentAIMessages.count,
            aiChatInsights: distilledAIInsights,
            messagesToday: todayMessages.count,
            needsReplyCount: latestReplyByThread.count,
            openActionsCount: sortedActions.count,
            urgentActionsCount: urgentCount,
            meetings7dCount: recentMeetings.count,
            overdueFollowUpsCount: overdueFollowUpsCount,
            completedTodayCount: completedToday,
            focusHealthScore: focusHealth,
            memoryMaturityScore: memoryMaturity,
            memoryMaturityBreakdown: maturityBreakdown,
            memoryDaysCount: max(1, allUniqueDayKeys.count),
            dailySeries: dailySeries,
            channelStats: Array(channelStats),
            unifiedActions: Array(sortedActions.prefix(18)),
            decisions: Array(decisions.prefix(6)),
            hotProjects: Array(hotProjects.prefix(8)),
            topPeople: Array(topPeople.prefix(8)),
            habitInsights: habitInsights,
            executiveSummary: execHeadline
        )
    }

    /// Records today's daily snapshot into `WorkMemoryProfile.dailySnapshots` so multi-day trends & habit shifts compound over time.
    static func recordDailySnapshot(
        analytics: DashboardAnalytics,
        in memory: inout WorkMemoryProfile,
        now: Date = Date()
    ) {
        let dayKey = isoDayKey(for: now)
        if !memory.daysTracked.contains(dayKey) {
            memory.daysTracked.append(dayKey)
            memory.daysTracked.sort()
        }
        let peakHour = Int(analytics.habitInsights.peakHourRange.prefix(2)) ?? 9
        let snap = DailyWorkSnapshot(
            dayKey: dayKey,
            workMessagesCount: analytics.messagesToday,
            personalFilteredCount: analytics.filteredPersonalCount7d,
            urgentActionsCount: analytics.urgentActionsCount,
            meetingsCount: analytics.meetings7dCount,
            aiChatQueriesCount: analytics.aiChatMessages7d,
            peakWorkHour: peakHour,
            topTopic: analytics.hotProjects.first?.name ?? analytics.aiChatInsights.first?.topic ?? ""
        )
        if let idx = memory.dailySnapshots.firstIndex(where: { $0.dayKey == dayKey }) {
            memory.dailySnapshots[idx] = snap
        } else {
            memory.dailySnapshots.append(snap)
            memory.dailySnapshots.sort { $0.dayKey < $1.dayKey }
            if memory.dailySnapshots.count > 60 {
                memory.dailySnapshots.removeFirst(memory.dailySnapshots.count - 60)
            }
        }
        if !analytics.aiChatInsights.isEmpty {
            memory.aiChatInsights = analytics.aiChatInsights
        }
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
        accounts: [ChatAccount] = [],
        settings: AISettings,
        allowCloud: Bool,
        workOnly: Bool = true,
        includeAIChatsLearning: Bool = true,
        userGreetingName: String = ""
    ) async -> (updated: WorkMemoryProfile, engineUsed: String) {
        var mem = currentMemory
        let todayKey = isoDayKey(for: Date())
        if !mem.daysTracked.contains(todayKey) {
            mem.daysTracked.append(todayKey)
        }
        let accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })

        var workMsgs: [CapturedMessage] = []
        var aiMsgs: [CapturedMessage] = []
        for rawM in messages {
            let m = rawM.adapter == "zalo" ? AIEngine.repairMisattributedSidebarPreview(rawM) : rawM
            let k = isoDayKey(for: m.capturedAt)
            if !mem.daysTracked.contains(k) { mem.daysTracked.append(k) }
            if isAIChatMessage(m, accountsByID: accountsByID) {
                aiMsgs.append(m)
            } else if !workOnly || classifyWorkVsPersonal(message: m, account: accountsByID[m.accountID], memory: mem).isWork {
                if !AIEngine.isPureAcknowledgment(m.content) && AIEngine.classifyNeedsReply(content: m.content, title: m.threadTitle, isMe: false).reason != "Thông báo / CC" {
                    workMsgs.append(m)
                }
            }
        }
        mem.daysTracked.sort()

        if includeAIChatsLearning && !aiMsgs.isEmpty {
            mem.aiChatInsights = extractAIChatInsights(from: aiMsgs, existing: mem.aiChatInsights)
        }

        let recentMsgs = workMsgs.suffix(120)
        let recentMtgs = meetings.prefix(6)

        var corpusLines: [String] = []
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM HH:mm"
        for m in recentMsgs {
            corpusLines.append("[\(fmt.string(from: m.capturedAt))][\(m.accountName) / \(m.threadTitle)] \(m.isMe ? "Tôi" : m.sender): \(String(m.content.prefix(240)))")
        }
        if includeAIChatsLearning {
            for aiM in aiMsgs.suffix(35) {
                corpusLines.append("[TRỢ LÝ AI \(aiM.accountName) • \(aiM.threadTitle)] \(aiM.isMe ? "Câu hỏi của tôi" : "Gợi ý AI"): \(String(aiM.content.prefix(220)))")
            }
        }
        for mtg in recentMtgs {
            let snippet = mtg.minutesMarkdown.isEmpty ? String(mtg.transcript.prefix(700)) : String(mtg.minutesMarkdown.prefix(900))
            corpusLines.append("[HỌP GODA MiT \(fmt.string(from: mtg.meetingDate))] \(mtg.title) (Tham dự: \(mtg.attendees)):\n\(snippet)")
        }
        // NOTE: Do NOT feed previous `reports.first` back into corpusLines to prevent AI-to-AI echo-chamber hallucination!

        let corpus = String(corpusLines.joined(separator: "\n").prefix(16_000))
        guard !corpus.isEmpty else {
            mem.lastLearnedAt = Date()
            return (mem, "Local (chưa có dữ liệu mới)")
        }

        let addressee = userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "bạn"
            : userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Pass `forDigest: true` so stale memory projects/nextActions are NOT echoed back into the new learning pass!
        let existingContext = buildMemoryContextPrompt(from: mem, userGreetingName: userGreetingName, forDigest: true)
        let systemPrompt = """
        Bạn là Trợ lý Điều hành Công việc AI (Chief of Staff) của GODA Chat, phục vụ trực tiếp cho \(addressee).
        Ngày hôm nay: \(todayKey).
        QUY TẮC XƯNG HÔ: Luôn gọi trực tiếp là "\(addressee)" trong nhận định và gợi ý — TUYỆT ĐỐI KHÔNG dùng cụm từ xa cách "người dùng".
        QUY TẮC PHẠM VI: Chỉ phân tích DỮ LIỆU CÔNG VIỆC (bỏ qua hoàn toàn chuyện đời tư, gia đình, ăn uống cá nhân nếu lọt vào). Kết hợp thêm chủ đề công việc \(addressee) đang trao đổi với ChatGPT / Gemini / Claude để hiểu sâu tư duy & trọng tâm hiện tại.
        Nhiệm vụ:
        1) Hiểu sâu vai trò, lĩnh vực và ưu tiên công việc của \(addressee).
        2) Tóm tắt ngắn gọn tình hình & trọng tâm cần tập trung HÔM NAY (2-3 câu súc tích, thực chiến, gọi tên \(addressee)).
        3) Cập nhật danh sách Dự án / luồng việc đang hoạt động (tối đa 6 dự án thật sự có trong dữ liệu).
        4) Cập nhật Nhân sự / đối tác quan trọng & vai trò của họ (tối đa 6 người).
        5) Đề xuất 2-4 Quyết định / hành động quan trọng nhất \(addressee) nên chốt hôm nay kèm gợi ý cụ thể.

        \(existingContext)

        Trả về DUY NHẤT JSON hợp lệ:
        {
          "userRoleSummary": "1-2 câu mô tả vai trò và trọng tâm công việc của \(addressee)",
          "dailyExecutiveBrief": "2-3 câu tổng quan ngắn gọn điều quan trọng nhất \(addressee) cần làm hôm nay",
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
        personalizeMemory(&mem, userGreetingName: userGreetingName)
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
