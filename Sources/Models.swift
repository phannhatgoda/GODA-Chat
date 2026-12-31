import Foundation
import SwiftUI

/// Official GODA Design System v3.1 — Blue × Champagne Gold (v2)
enum GodaTheme {
    static let navy = Color(hex: "#132248")          // Midnight Royal Navy
    static let navyDeep = Color(hex: "#0B1530")      // Shell Deep Navy
    static let royalBlue = Color(hex: "#1E40AF")     // Executive Primary CTA
    static let sapphire = Color(hex: "#2563EB")      // Fresh Electric Sapphire
    static let goldHighlight = Color(hex: "#F4C77E") // Champagne Gold Highlight
    static let gold = Color(hex: "#F0B55C")          // Signature Logo Gold v2
    static let goldHover = Color(hex: "#D99943")     // Hover / Border Gold
    static let goldBronze = Color(hex: "#C9853E")    // Bronze Midtone
    static let goldText = Color(hex: "#8F5810")      // Accessible Gold text on light
    static let goldTint = Color(hex: "#FBF6EA")      // Soft Champagne-Cream tint
    static let pearl = Color(hex: "#F7F6F3")         // Warm Pearl canvas

    static let navyGradient = LinearGradient(
        colors: [navy, royalBlue],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let goldGradient = LinearGradient(
        colors: [goldHighlight, gold, goldBronze],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Gates internal GODA OPS integration strictly for the owner's Mac.
/// Public builds / friends NEVER see GODA OPS settings or push buttons unless
/// `~/.config/goda-chat/owner.enable` exists locally (or built with `-DGODA_INTERNAL_BUILD`).
enum OwnerAccess {
    static var flagURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/goda-chat/owner.enable")
    }

    static var isOwner: Bool {
        #if GODA_INTERNAL_BUILD
        return true
        #else
        return FileManager.default.fileExists(atPath: flagURL.path)
        #endif
    }
}

enum ServiceCategory: String, Codable, CaseIterable, Identifiable {
    case messaging = "Nhắn tin"
    case work = "Công việc & Mail"
    case sales = "Bán hàng & Marketing"
    case ai = "Trợ lý AI"
    case custom = "Tùy chỉnh"

    var id: String { rawValue }
}

enum AdapterKind: String, Codable, CaseIterable {
    case zalo
    case telegram
    case messenger
    case fptChat
    case outlook
    case gmail
    case slack
    case teams
    case discord
    case whatsapp
    case generic
}

struct ServicePreset: Identifiable, Hashable {
    let id: String
    let name: String
    let shortName: String
    let category: ServiceCategory
    let urlString: String
    let allowedAuthHosts: [String]
    let adapter: AdapterKind
    let symbolName: String
    let colorHex: String
    let defaultAlwaysAwake: Bool
    let userAgentHint: String?
    let notes: String?
}

struct Workspace: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var symbol: String = "square.grid.2x2"
    var colorHex: String = "#1D4ED8"
}

struct ChatAccount: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var storeUUID: UUID = UUID()
    var serviceID: String
    var name: String
    var urlString: String
    var adapter: AdapterKind
    var category: ServiceCategory
    var workspaceID: UUID?
    var colorHex: String
    var symbolName: String
    var alwaysAwake: Bool = false
    var autoSleepMinutes: Int = 25
    var isMuted: Bool = false
    var reduceMotion: Bool = false
    var hideNotificationPreview: Bool = false
    var includeInDigest: Bool = true
    var allowCloudAI: Bool = false // Local-only by default
    var preferredAIMode: AIProviderMode? = nil // nil = follow global setting
    var zoomLevel: Double = 1.0
    var customCSS: String = ""
    var customUserAgent: String = ""
    var notificationsEnabled: Bool = true
    var godaOpsGroupSync: Bool = false
    var createdAt: Date = Date()
    var sortOrder: Int = 0

    init(
        id: UUID = UUID(),
        storeUUID: UUID = UUID(),
        serviceID: String,
        name: String,
        urlString: String,
        adapter: AdapterKind,
        category: ServiceCategory,
        workspaceID: UUID? = nil,
        colorHex: String,
        symbolName: String,
        alwaysAwake: Bool = false,
        autoSleepMinutes: Int = 25,
        isMuted: Bool = false,
        reduceMotion: Bool = false,
        hideNotificationPreview: Bool = false,
        includeInDigest: Bool = true,
        allowCloudAI: Bool = false,
        preferredAIMode: AIProviderMode? = nil,
        zoomLevel: Double = 1.0,
        customCSS: String = "",
        customUserAgent: String = "",
        notificationsEnabled: Bool = true,
        godaOpsGroupSync: Bool = false,
        createdAt: Date = Date(),
        sortOrder: Int = 0
    ) {
        self.id = id
        self.storeUUID = storeUUID
        self.serviceID = serviceID
        self.name = name
        self.urlString = urlString
        self.adapter = adapter
        self.category = category
        self.workspaceID = workspaceID
        self.colorHex = colorHex
        self.symbolName = symbolName
        self.alwaysAwake = alwaysAwake
        self.autoSleepMinutes = autoSleepMinutes
        self.isMuted = isMuted
        self.reduceMotion = reduceMotion
        self.hideNotificationPreview = hideNotificationPreview
        self.includeInDigest = includeInDigest
        self.allowCloudAI = allowCloudAI
        self.preferredAIMode = preferredAIMode
        self.zoomLevel = zoomLevel
        self.customCSS = customCSS
        self.customUserAgent = customUserAgent
        self.notificationsEnabled = notificationsEnabled
        self.godaOpsGroupSync = godaOpsGroupSync
        self.createdAt = createdAt
        self.sortOrder = sortOrder
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        storeUUID = (try? c.decode(UUID.self, forKey: .storeUUID)) ?? UUID()
        serviceID = (try? c.decode(String.self, forKey: .serviceID)) ?? "custom"
        name = (try? c.decode(String.self, forKey: .name)) ?? "Tài khoản"
        urlString = (try? c.decode(String.self, forKey: .urlString)) ?? "https://"
        adapter = (try? c.decode(AdapterKind.self, forKey: .adapter)) ?? .generic
        category = (try? c.decode(ServiceCategory.self, forKey: .category)) ?? .custom
        workspaceID = try? c.decode(UUID?.self, forKey: .workspaceID)
        colorHex = (try? c.decode(String.self, forKey: .colorHex)) ?? "#1E40AF"
        symbolName = (try? c.decode(String.self, forKey: .symbolName)) ?? "globe"
        alwaysAwake = (try? c.decode(Bool.self, forKey: .alwaysAwake)) ?? false
        autoSleepMinutes = (try? c.decode(Int.self, forKey: .autoSleepMinutes)) ?? 25
        isMuted = (try? c.decode(Bool.self, forKey: .isMuted)) ?? false
        reduceMotion = (try? c.decode(Bool.self, forKey: .reduceMotion)) ?? false
        hideNotificationPreview = (try? c.decode(Bool.self, forKey: .hideNotificationPreview)) ?? false
        includeInDigest = (try? c.decode(Bool.self, forKey: .includeInDigest)) ?? true
        allowCloudAI = (try? c.decode(Bool.self, forKey: .allowCloudAI)) ?? false
        preferredAIMode = try? c.decode(AIProviderMode?.self, forKey: .preferredAIMode)
        zoomLevel = (try? c.decode(Double.self, forKey: .zoomLevel)) ?? 1.0
        customCSS = (try? c.decode(String.self, forKey: .customCSS)) ?? ""
        customUserAgent = (try? c.decode(String.self, forKey: .customUserAgent)) ?? ""
        notificationsEnabled = (try? c.decode(Bool.self, forKey: .notificationsEnabled)) ?? true
        godaOpsGroupSync = (try? c.decode(Bool.self, forKey: .godaOpsGroupSync)) ?? false
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        sortOrder = (try? c.decode(Int.self, forKey: .sortOrder)) ?? 0
    }
}

struct NotificationItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var accountID: UUID
    var accountName: String
    var threadID: String?
    var title: String
    var body: String
    var receivedAt: Date
    var isRead: Bool
}

enum FollowUpStatus: String, Codable, CaseIterable, Identifiable {
    case waiting = "Đang chờ"
    case done = "Đã xong"

    var id: String { rawValue }
}

struct FollowUpItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var accountID: UUID?
    var accountName: String
    var threadTitle: String
    var note: String = ""
    var dueAt: Date
    var status: FollowUpStatus = .waiting
    var createdAt: Date = Date()
    var notified: Bool = false

    var isOverdue: Bool {
        status == .waiting && dueAt <= Date()
    }
}

struct CapturedMessage: Identifiable, Codable, Hashable {
    var id: String
    var accountID: UUID
    var accountName: String
    var adapter: String
    var threadID: String
    var threadTitle: String
    var sender: String
    var isMe: Bool
    var content: String
    var links: [String]
    var capturedAt: Date
    var source: String
}

struct WatchedThread: Identifiable, Codable, Hashable {
    var id: String { "\(accountID.uuidString)::\(threadID)" }
    var accountID: UUID
    var threadID: String
    var threadTitle: String
    var pinnedForDigest: Bool = true
    var lastMessageAt: Date?
    var unreadHint: Int = 0
}

struct DigestActionItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var owner: String
    var dueDate: String?
    var priority: String
    var sourceThread: String
    var accountName: String
    var detail: String? = nil
    var searchHint: String? = nil
    var isDone: Bool = false
}

struct DigestThreadSummary: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var accountName: String
    var threadTitle: String
    var tldr: String
    var keyPoints: [String]
    var needsReply: Bool
    var messageCount: Int
}

struct DigestRiskItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var detail: String
    var sourceThread: String
}

struct DigestSuggestedReply: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var sourceThread: String
    var tone: String
    var text: String
}

struct DigestReport: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var generatedAt: Date
    var periodLabel: String
    var engineUsed: String
    var redactedForCloud: Bool
    var messageCount: Int
    var accountNames: [String]
    var headline: String
    var executiveSummary: String
    var threadSummaries: [DigestThreadSummary]
    var actionItems: [DigestActionItem]
    var risks: [DigestRiskItem]
    var collectedLinks: [String]
    var suggestedReplies: [DigestSuggestedReply]
    var rawMarkdown: String
}

enum ScheduleFrequency: String, Codable, CaseIterable, Identifiable {
    case everyHours = "Mỗi N giờ"
    case dailyMorning = "Đầu ngày"
    case dailyEvening = "Cuối ngày"
    case weeklyMonday = "Đầu tuần (Thứ 2)"
    case weeklyCustom = "Hàng tuần (chọn thứ)"
    case monthly = "Hàng tháng"
    case yearly = "Hàng năm"

    var id: String { rawValue }
}

struct DigestSchedule: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var enabled: Bool = true
    var frequency: ScheduleFrequency
    var hour: Int = 8
    var minute: Int = 0
    var intervalHours: Int = 4
    var weekdays: [Int] = [2] // Calendar weekday: 1=CN, 2=T2 ... 7=T7
    var dayOfMonth: Int = 1   // 1...31 (clamped to month's last day automatically)
    var monthOfYear: Int = 12 // 1...12 for yearly tasks
    var lookbackHours: Int = 24
    var includeOnlyPinned: Bool = false
    var accountIDs: [UUID] = []
    var customPrompt: String = "" // Custom automation goal (e.g. weekly sales report, monthly KPI summary)
    var includeMeetings: Bool = true
    var includeAIChats: Bool = false
    var workOnly: Bool = true
    var deliveryTargetAccountID: UUID? = nil
    var lastRunAt: Date?
    var lastStatusSummary: String = ""
    var notifyWhenDone: Bool = true

    init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        frequency: ScheduleFrequency,
        hour: Int = 8,
        minute: Int = 0,
        intervalHours: Int = 4,
        weekdays: [Int] = [2],
        dayOfMonth: Int = 1,
        monthOfYear: Int = 12,
        lookbackHours: Int = 24,
        includeOnlyPinned: Bool = false,
        accountIDs: [UUID] = [],
        customPrompt: String = "",
        includeMeetings: Bool = true,
        includeAIChats: Bool = false,
        workOnly: Bool = true,
        deliveryTargetAccountID: UUID? = nil,
        lastRunAt: Date? = nil,
        lastStatusSummary: String = "",
        notifyWhenDone: Bool = true
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.frequency = frequency
        self.hour = hour
        self.minute = minute
        self.intervalHours = intervalHours
        self.weekdays = weekdays
        self.dayOfMonth = dayOfMonth
        self.monthOfYear = monthOfYear
        self.lookbackHours = lookbackHours
        self.includeOnlyPinned = includeOnlyPinned
        self.accountIDs = accountIDs
        self.customPrompt = customPrompt
        self.includeMeetings = includeMeetings
        self.includeAIChats = includeAIChats
        self.workOnly = workOnly
        self.deliveryTargetAccountID = deliveryTargetAccountID
        self.lastRunAt = lastRunAt
        self.lastStatusSummary = lastStatusSummary
        self.notifyWhenDone = notifyWhenDone
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Nhiệm vụ tự động"
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        frequency = (try? c.decode(ScheduleFrequency.self, forKey: .frequency)) ?? .dailyMorning
        hour = (try? c.decode(Int.self, forKey: .hour)) ?? 8
        minute = (try? c.decode(Int.self, forKey: .minute)) ?? 0
        intervalHours = (try? c.decode(Int.self, forKey: .intervalHours)) ?? 4
        weekdays = (try? c.decode([Int].self, forKey: .weekdays)) ?? [2]
        dayOfMonth = (try? c.decode(Int.self, forKey: .dayOfMonth)) ?? 1
        monthOfYear = (try? c.decode(Int.self, forKey: .monthOfYear)) ?? 12
        lookbackHours = (try? c.decode(Int.self, forKey: .lookbackHours)) ?? 24
        includeOnlyPinned = (try? c.decode(Bool.self, forKey: .includeOnlyPinned)) ?? false
        accountIDs = (try? c.decode([UUID].self, forKey: .accountIDs)) ?? []
        customPrompt = (try? c.decode(String.self, forKey: .customPrompt)) ?? ""
        includeMeetings = (try? c.decode(Bool.self, forKey: .includeMeetings)) ?? true
        includeAIChats = (try? c.decode(Bool.self, forKey: .includeAIChats)) ?? false
        workOnly = (try? c.decode(Bool.self, forKey: .workOnly)) ?? true
        deliveryTargetAccountID = try? c.decode(UUID?.self, forKey: .deliveryTargetAccountID)
        lastRunAt = try? c.decode(Date?.self, forKey: .lastRunAt)
        lastStatusSummary = (try? c.decode(String.self, forKey: .lastStatusSummary)) ?? ""
        notifyWhenDone = (try? c.decode(Bool.self, forKey: .notifyWhenDone)) ?? true
    }
}

enum DashboardWidgetID: String, Codable, CaseIterable, Identifiable {
    case kpiStrip = "kpi_strip"
    case workPulseChart = "work_pulse_chart"
    case channelDonut = "channel_donut"
    case priorityActions = "priority_actions"
    case decisionRadar = "decision_radar"
    case hotProjects = "hot_projects"
    case aiDeepLearning = "ai_deep_learning"
    case automationHub = "automation_hub"
    case keyPeople = "key_people"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kpiStrip: return "Chỉ số Điều hành (KPI)"
        case .workPulseChart: return "Biểu đồ Nhịp công việc & Xu hướng"
        case .channelDonut: return "Phân bổ Khối lượng theo Kênh"
        case .priorityActions: return "Hành động ưu tiên & Quyết định nhanh"
        case .decisionRadar: return "Radar Quyết định & Gợi ý AI"
        case .hotProjects: return "Dự án & Luồng việc đang nóng"
        case .aiDeepLearning: return "Học sâu Thói quen & Tri thức ChatGPT/Gemini"
        case .automationHub: return "Tự động hóa Công việc theo lịch"
        case .keyPeople: return "Nhân sự & Đối tác trọng tâm"
        }
    }

    var icon: String {
        switch self {
        case .kpiStrip: return "gauge.with.dots.needle.67percent"
        case .workPulseChart: return "chart.xyaxis.line"
        case .channelDonut: return "chart.pie.fill"
        case .priorityActions: return "bolt.circle.fill"
        case .decisionRadar: return "scale.3d"
        case .hotProjects: return "flame.fill"
        case .aiDeepLearning: return "brain.head.profile"
        case .automationHub: return "clock.badge.checkmark.fill"
        case .keyPeople: return "person.2.fill"
        }
    }

    var defaultSpan: Int {
        switch self {
        case .kpiStrip, .keyPeople: return 2
        case .workPulseChart, .channelDonut, .priorityActions, .decisionRadar, .hotProjects, .aiDeepLearning, .automationHub: return 1
        }
    }

    /// Preferred column inside 2-column Masonry bands (`"left"` or `"right"`) for balanced visual heights.
    var defaultColumn: String {
        switch self {
        case .workPulseChart, .priorityActions, .aiDeepLearning, .automationHub:
            return "left"
        case .channelDonut, .decisionRadar, .hotProjects:
            return "right"
        case .kpiStrip, .keyPeople:
            return "left"
        }
    }

    static var defaultOrder: [String] { allCases.map(\.rawValue) }
    static var defaultSpans: [String: Int] {
        Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0.defaultSpan) })
    }
    static var defaultColumns: [String: String] {
        Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0.defaultColumn) })
    }
}

enum AIProviderMode: String, Codable, CaseIterable, Identifiable {
    case localFirst = "Tự động Local trước"
    case appleLocal = "Apple Intelligence (Local)"
    case ollama = "Ollama (Local)"
    case gemini = "Google Gemini API"
    case groq = "Groq API"
    case anthropic = "Anthropic Claude API"
    case openAICompat = "OpenAI / Tương thích"
    case offlineRule = "Phân tích Offline (Không AI)"

    var id: String { rawValue }

    var isCloud: Bool {
        switch self {
        case .gemini, .groq, .anthropic, .openAICompat: return true
        default: return false
        }
    }
}

struct TranscriptCorrectionEntry: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var wrongText: String
    var rightText: String
    var count: Int = 1
    var lastUsedAt: Date = Date()
}

struct AISettings: Codable, Hashable {
    var preferredMode: AIProviderMode = .localFirst
    var allowFallbackToCloud: Bool = false
    var redactPIIBeforeCloud: Bool = true
    var redactPhones: Bool = true
    var redactEmails: Bool = true
    var redactIDNumbers: Bool = true
    var redactBankAndOTP: Bool = true
    var redactTokensInURLs: Bool = true
    var ollamaEndpoint: String = "http://127.0.0.1:11434"
    var ollamaModel: String = "qwen2.5:7b"
    var geminiModel: String = "gemini-2.5-flash"
    var groqModel: String = "llama-3.3-70b-versatile"
    var anthropicModel: String = "claude-sonnet-4-5"
    var openAIBaseURL: String = "https://api.openai.com/v1"
    var openAIModel: String = "gpt-4o-mini"
    var deepgramModel: String = "nova-3"
    var retentionDays: Int = 30
    var autoCaptureOnScroll: Bool = true
    var includeMeetingsInGodaAI: Bool = true
    var godaMitDefaultAIMode: AIProviderMode = .localFirst
    var godaMitDefaultSTTMode: MeetingSTTMode = .appleSpeechLocal
    var godaMitWhisperModelPath: String = ""
    var godaMitAutoDetectMode: CallDetectMode = .suggest
    var godaMitAutoWriteMinutesOnStop: Bool = true
    var godaMitGlossary: String = ""
    var transcriptCorrections: [TranscriptCorrectionEntry] = []
    var godaOpsBaseURL: String = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preferredMode = (try? c.decode(AIProviderMode.self, forKey: .preferredMode)) ?? .localFirst
        allowFallbackToCloud = (try? c.decode(Bool.self, forKey: .allowFallbackToCloud)) ?? false
        redactPIIBeforeCloud = (try? c.decode(Bool.self, forKey: .redactPIIBeforeCloud)) ?? true
        redactPhones = (try? c.decode(Bool.self, forKey: .redactPhones)) ?? true
        redactEmails = (try? c.decode(Bool.self, forKey: .redactEmails)) ?? true
        redactIDNumbers = (try? c.decode(Bool.self, forKey: .redactIDNumbers)) ?? true
        redactBankAndOTP = (try? c.decode(Bool.self, forKey: .redactBankAndOTP)) ?? true
        redactTokensInURLs = (try? c.decode(Bool.self, forKey: .redactTokensInURLs)) ?? true
        ollamaEndpoint = (try? c.decode(String.self, forKey: .ollamaEndpoint)) ?? "http://127.0.0.1:11434"
        ollamaModel = (try? c.decode(String.self, forKey: .ollamaModel)) ?? "qwen2.5:7b"
        geminiModel = (try? c.decode(String.self, forKey: .geminiModel)) ?? "gemini-2.5-flash"
        groqModel = (try? c.decode(String.self, forKey: .groqModel)) ?? "llama-3.3-70b-versatile"
        anthropicModel = (try? c.decode(String.self, forKey: .anthropicModel)) ?? "claude-sonnet-4-5"
        openAIBaseURL = (try? c.decode(String.self, forKey: .openAIBaseURL)) ?? "https://api.openai.com/v1"
        openAIModel = (try? c.decode(String.self, forKey: .openAIModel)) ?? "gpt-4o-mini"
        deepgramModel = (try? c.decode(String.self, forKey: .deepgramModel)) ?? "nova-3"
        retentionDays = (try? c.decode(Int.self, forKey: .retentionDays)) ?? 30
        autoCaptureOnScroll = (try? c.decode(Bool.self, forKey: .autoCaptureOnScroll)) ?? true
        includeMeetingsInGodaAI = (try? c.decode(Bool.self, forKey: .includeMeetingsInGodaAI)) ?? true
        godaMitDefaultAIMode = (try? c.decode(AIProviderMode.self, forKey: .godaMitDefaultAIMode)) ?? .localFirst
        godaMitDefaultSTTMode = (try? c.decode(MeetingSTTMode.self, forKey: .godaMitDefaultSTTMode)) ?? .appleSpeechLocal
        godaMitWhisperModelPath = (try? c.decode(String.self, forKey: .godaMitWhisperModelPath)) ?? ""
        godaMitAutoDetectMode = (try? c.decode(CallDetectMode.self, forKey: .godaMitAutoDetectMode)) ?? .suggest
        godaMitAutoWriteMinutesOnStop = (try? c.decode(Bool.self, forKey: .godaMitAutoWriteMinutesOnStop)) ?? true
        godaMitGlossary = (try? c.decode(String.self, forKey: .godaMitGlossary)) ?? ""
        transcriptCorrections = (try? c.decode([TranscriptCorrectionEntry].self, forKey: .transcriptCorrections)) ?? []
        godaOpsBaseURL = (try? c.decode(String.self, forKey: .godaOpsBaseURL)) ?? ""
    }
}

struct CloudAuditEntry: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var timestamp: Date
    var provider: String
    var model: String
    var accountScope: String
    var charCount: Int
    var wasRedacted: Bool
    var status: String
}

struct QuickReplySnippet: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var shortcut: String
    var title: String
    var body: String
}

struct DownloadRecord: Identifiable, Hashable {
    var id: UUID = UUID()
    var fileName: String
    var destinationURL: URL
    var accountName: String
    var startedAt: Date
    var finishedAt: Date?
    var isFailed: Bool = false
}

// MARK: - AI Meeting Minutes (GODA MiT)
enum MeetingTemplate: String, Codable, CaseIterable, Identifiable {
    case general = "Họp chung"
    case weeklyStandup = "Họp tuần (Standup)"
    case clientBrief = "Họp khách hàng / Brief"
    case kickoff = "Kickoff dự án"
    case internalTraining = "Nội bộ / Đào tạo"

    var id: String { rawValue }
}

enum MeetingSTTMode: String, Codable, CaseIterable, Identifiable {
    case appleSpeechLocal = "macOS Speech (Local)"
    case whisperLocal = "Whisper CLI (Local)"
    case deepgramDiarize = "Deepgram Diarize (Đa người nói)"
    case groqWhisper = "Groq Whisper API (Cloud)"
    case geminiAudio = "Gemini Audio (Đa người nói)"

    var id: String { rawValue }

    var isCloud: Bool {
        self == .deepgramDiarize || self == .groqWhisper || self == .geminiAudio
    }
}

struct MeetingActionItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var task: String
    var owner: String
    var dueDate: String?
    var priority: String = "medium"
    var isDone: Bool = false
}

enum MeetingAttachmentKind: String, Codable, CaseIterable, Identifiable {
    case slide = "Slide"
    case document = "Tài liệu"
    case sheet = "Bảng tính"
    case image = "Hình ảnh"
    case link = "Liên kết"
    case other = "Tệp khác"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .slide: return "rectangle.stack.fill"
        case .document: return "doc.text.fill"
        case .sheet: return "tablecells.fill"
        case .image: return "photo.fill"
        case .link: return "link"
        case .other: return "paperclip"
        }
    }
}

struct MeetingAttachment: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var kind: MeetingAttachmentKind
    var name: String
    var sourceURL: String? = nil
    var localFilePath: String? = nil
    var fileSizeBytes: Int64 = 0
    var extractedText: String = ""
    var extractionNote: String = ""
    var addedAt: Date = Date()
    var expiresAt: Date? = nil
    var keepForever: Bool = false

    func daysRemaining(from now: Date = Date()) -> Int? {
        guard !keepForever, let exp = expiresAt else { return nil }
        let secs = exp.timeIntervalSince(now)
        if secs <= 0 { return 0 }
        return max(1, Int(ceil(secs / 86_400.0)))
    }
}

struct MeetingMinutesRevision: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var versionNumber: Int
    var createdAt: Date = Date()
    var sourceLabel: String = "AI viết biên bản"
    var minutesMarkdown: String
}

struct MeetingRecord: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var meetingDate: Date = Date()
    var location: String = "Trực tuyến"
    var attendees: String = ""
    var template: MeetingTemplate = .general
    var aiMode: AIProviderMode = .localFirst
    var allowCloudAI: Bool = false // Local-first by default!
    var engineUsed: String = ""
    var audioFilePath: String?
    var keepAudioForever: Bool = false // Pin audio to prevent automatic deletion after retention period
    var durationSeconds: Double = 0
    var transcript: String = ""
    var userNotes: String = "" // Hybrid Notes (Granola-style rough bullets prioritized by AI)
    var attachments: [MeetingAttachment] = [] // Slides, Docs, PDFs, Sheets, Images (OCR), Links (auto-cleaned after 7d unless pinned)
    var minutesMarkdown: String = ""
    var actionItems: [MeetingActionItem] = []
    var minutesUpdatedAt: Date? = nil
    var minutesVersion: Int = 0
    var minutesRevisions: [MeetingMinutesRevision] = []
    var updatedAt: Date = Date()

    init(
        id: UUID = UUID(),
        title: String,
        meetingDate: Date = Date(),
        location: String = "Trực tuyến",
        attendees: String = "",
        template: MeetingTemplate = .general,
        aiMode: AIProviderMode = .localFirst,
        allowCloudAI: Bool = false,
        engineUsed: String = "",
        audioFilePath: String? = nil,
        keepAudioForever: Bool = false,
        durationSeconds: Double = 0,
        transcript: String = "",
        userNotes: String = "",
        attachments: [MeetingAttachment] = [],
        minutesMarkdown: String = "",
        actionItems: [MeetingActionItem] = [],
        minutesUpdatedAt: Date? = nil,
        minutesVersion: Int = 0,
        minutesRevisions: [MeetingMinutesRevision] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.meetingDate = meetingDate
        self.location = location
        self.attendees = attendees
        self.template = template
        self.aiMode = aiMode
        self.allowCloudAI = allowCloudAI
        self.engineUsed = engineUsed
        self.audioFilePath = audioFilePath
        self.keepAudioForever = keepAudioForever
        self.durationSeconds = durationSeconds
        self.transcript = transcript
        self.userNotes = userNotes
        self.attachments = attachments
        self.minutesMarkdown = minutesMarkdown
        self.actionItems = actionItems
        self.minutesUpdatedAt = minutesUpdatedAt
        self.minutesVersion = minutesVersion
        self.minutesRevisions = minutesRevisions
        self.updatedAt = updatedAt
    }

    /// Effective display version number (legacy meetings with minutes default to v1).
    var effectiveMinutesVersion: Int {
        let hasBody = !minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasBody { return 0 }
        return max(1, minutesVersion)
    }

    /// Archives the current minutes (if non-empty) and replaces it with newly generated AI minutes,
    /// incrementing `minutesVersion` and stamping `minutesUpdatedAt` so old vs new versions are unmistakably clear.
    mutating func applyNewGeneratedMinutes(
        markdown: String,
        actionItems: [MeetingActionItem],
        engineUsed: String,
        sourceLabel: String = "AI viết biên bản",
        at now: Date = Date()
    ) {
        let oldTrimmed = minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if !oldTrimmed.isEmpty {
            let oldVersion = max(1, minutesVersion)
            let alreadyArchived = minutesRevisions.first?.minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines) == oldTrimmed
            if !alreadyArchived {
                let rev = MeetingMinutesRevision(
                    versionNumber: oldVersion,
                    createdAt: minutesUpdatedAt ?? updatedAt,
                    sourceLabel: "Bản v\(oldVersion) (trước khi viết lại)",
                    minutesMarkdown: minutesMarkdown
                )
                minutesRevisions.insert(rev, at: 0)
                if minutesRevisions.count > 10 {
                    minutesRevisions = Array(minutesRevisions.prefix(10))
                }
            }
            minutesVersion = oldVersion + 1
        } else {
            minutesVersion = max(1, minutesVersion + 1)
        }
        minutesMarkdown = markdown
        self.actionItems = actionItems
        self.engineUsed = engineUsed
        minutesUpdatedAt = now
        updatedAt = now
    }

    /// Restores an archived minutes revision while safely archiving the active one so nothing is ever lost.
    mutating func restoreMinutesRevision(_ revision: MeetingMinutesRevision, at now: Date = Date()) {
        let currentTrimmed = minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetTrimmed = revision.minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetTrimmed.isEmpty, currentTrimmed != targetTrimmed else { return }
        if !currentTrimmed.isEmpty {
            let curV = max(1, minutesVersion)
            let snap = MeetingMinutesRevision(
                versionNumber: curV,
                createdAt: minutesUpdatedAt ?? updatedAt,
                sourceLabel: "Bản v\(curV) (trước khi khôi phục)",
                minutesMarkdown: minutesMarkdown
            )
            minutesRevisions.insert(snap, at: 0)
            if minutesRevisions.count > 10 {
                minutesRevisions = Array(minutesRevisions.prefix(10))
            }
        }
        minutesMarkdown = revision.minutesMarkdown
        minutesVersion = max(1, minutesVersion) + 1
        minutesUpdatedAt = now
        updatedAt = now
    }

    /// Prevents accidentally recording over a completed meeting (which would keep the old title/minutes mixed with new audio).
    var shouldCreateFreshMeetingBeforeRecording: Bool {
        let hasAudio = !(audioFilePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasTranscript = !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasMinutes = !minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasAudio || hasTranscript || hasMinutes
    }

    /// Returns remaining days before local `.wav` audio is auto-pruned (nil when pinned, retention disabled, or no audio).
    func audioDaysRemaining(retentionDays: Int, now: Date = Date()) -> Int? {
        guard !keepAudioForever, retentionDays > 0,
              let path = audioFilePath, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let exp = Calendar.current.date(byAdding: .day, value: retentionDays, to: meetingDate) else {
            return nil
        }
        let secs = exp.timeIntervalSince(now)
        if secs <= 0 { return 0 }
        return max(1, Int(ceil(secs / 86_400.0)))
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        title = (try? c.decode(String.self, forKey: .title)) ?? "Cuộc họp"
        meetingDate = (try? c.decode(Date.self, forKey: .meetingDate)) ?? Date()
        location = (try? c.decode(String.self, forKey: .location)) ?? "Trực tuyến"
        attendees = (try? c.decode(String.self, forKey: .attendees)) ?? ""
        template = (try? c.decode(MeetingTemplate.self, forKey: .template)) ?? .general
        aiMode = (try? c.decode(AIProviderMode.self, forKey: .aiMode)) ?? .localFirst
        allowCloudAI = (try? c.decode(Bool.self, forKey: .allowCloudAI)) ?? false
        engineUsed = (try? c.decode(String.self, forKey: .engineUsed)) ?? ""
        audioFilePath = try? c.decode(String?.self, forKey: .audioFilePath)
        keepAudioForever = (try? c.decode(Bool.self, forKey: .keepAudioForever)) ?? false
        durationSeconds = (try? c.decode(Double.self, forKey: .durationSeconds)) ?? 0
        transcript = (try? c.decode(String.self, forKey: .transcript)) ?? ""
        userNotes = (try? c.decode(String.self, forKey: .userNotes)) ?? ""
        attachments = (try? c.decode([MeetingAttachment].self, forKey: .attachments)) ?? []
        minutesMarkdown = (try? c.decode(String.self, forKey: .minutesMarkdown)) ?? ""
        actionItems = (try? c.decode([MeetingActionItem].self, forKey: .actionItems)) ?? []
        minutesUpdatedAt = try? c.decode(Date?.self, forKey: .minutesUpdatedAt)
        minutesVersion = (try? c.decode(Int.self, forKey: .minutesVersion)) ?? (minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
        minutesRevisions = (try? c.decode([MeetingMinutesRevision].self, forKey: .minutesRevisions)) ?? []
        updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? Date()
    }
}

struct AppConfig: Codable {
    var workspaces: [Workspace] = []
    var accounts: [ChatAccount] = []
    var selectedWorkspaceID: UUID?
    var selectedAccountID: UUID?
    var schedules: [DigestSchedule] = []
    var watchedThreads: [WatchedThread] = []
    var aiSettings: AISettings = AISettings()
    var quickReplies: [QuickReplySnippet] = QuickReplySnippet.defaults

    // User Profile & Personalization (used in Greetings, Dashboard, GODA AI & GODA MiT)
    var userHonorific: String = "" // e.g. "Anh", "Chị", "Bạn"
    var userDisplayName: String = "" // e.g. "Nhật", "Phan Nhật"

    // Dashboard & GODA MiT Desktop Layout / Typography / Animation Controls
    var dashboardFontScale: Double = 1.0 // 0.90 ... 1.30
    var enableDashboardAnimations: Bool = true
    var dashboardWorkOnlyFilter: Bool = true
    var learnFromAIChatAccounts: Bool = true
    var dashboardWidgetOrder: [String] = DashboardWidgetID.defaultOrder
    var dashboardHiddenWidgets: [String] = []
    var dashboardWidgetSpans: [String: Int] = DashboardWidgetID.defaultSpans
    var dashboardWidgetColumns: [String: String] = DashboardWidgetID.defaultColumns
    var dashboardSplitRatio: Double = 0.50
    var mitFontScale: Double = 1.0 // 0.90 ... 1.30
    var mitSidebarWidth: Double = 260
    var mitRecorderPanelWidth: Double = 360
    var mitCalendarSidebarWidth: Double = 390
    var mitSwapRecorderSide: Bool = false

    // General & Window UX
    var defaultAutoSleepMinutes: Int = 15
    var maxAwakeAccounts: Int = 3 // Lazy + auto-sleep keeps RAM lean on 16GB Macs! (0 = unlimited)
    var enableSleepWakeSchedule: Bool = false
    var autoWakeHour: Int = 8
    var autoWakeMinute: Int = 0
    var autoSleepHour: Int = 18
    var autoSleepMinute: Int = 30
    var sleepWakeWeekdaysOnly: Bool = true
    var sleepAlwaysAwakeOnSchedule: Bool = true
    var sidebarWidth: Double = 84
    var aiPanelWidth: Double = 330
    var splitViewRatio: Double = 0.5
    var notificationsDrawerWidth: Double = 340
    var showAddressBar: Bool = false
    var showMenuBarIcon: Bool = true
    var showMenuBarUnread: Bool = true
    var showDockBadge: Bool = true
    var askBeforeQuit: Bool = false
    var launchAtLogin: Bool = false
    var openFilesAfterDownload: Bool = false
    var autoCheckUpdates: Bool = true
    var autoInstallUpdates: Bool = false

    // Notifications & Privacy
    var enableSystemNotifications: Bool = true // Master switch: push native macOS notifications (like new chat alerts)
    var mirrorAppAlertsToSystemNotif: Bool = true // Mirror key GODA MiT / Bot / AI alerts to macOS banners alongside in-app toast
    var showNotificationPreviewGlobally: Bool = true
    var notificationSoundEnabled: Bool = true
    var notificationAutoDismissSeconds: Int = 5 // 0 = follow macOS; >0 auto-closes stuck banners/alerts
    var hidePreviewWhenLocked: Bool = true

    // Lock
    var enableTouchIDLock: Bool = false
    var lockOnScreenSleep: Bool = true

    // Focus / Do Not Disturb
    var manualDoNotDisturb: Bool = false
    var enableFocusQuietHours: Bool = false
    var focusStartHour: Int = 22
    var focusEndHour: Int = 7
    var focusDays: [Int] = [1, 2, 3, 4, 5, 6, 7] // 1=Sun, 2=Mon...7=Sat

    // Google Drive Cloud Sync
    var googleDriveFolderPath: String = ""
    var autoSyncToGoogleDrive: Bool = false
    var lastCloudSyncAt: Date?

    // Package C — Local MCP Server & Onboarding
    var enableLocalMCP: Bool = false
    var localMCPPort: Int = 48123
    var hasCompletedOnboarding: Bool = false
    var meetingAttachmentRetentionDays: Int = 7 // Auto-prune unpinned meeting files after 7 days!
    var meetingAudioRetentionDays: Int = 7 // Auto-prune unpinned meeting .wav recordings after 7 days (0 = never)!
    var calendarFeeds: [CalendarFeedSource] = [] // Outlook / Google Calendar .ics subscription URLs
    var enableAppleCalendarSync: Bool = false // Native macOS EventKit sync (Google/Outlook/iCloud calendars)
    var defaultMeetingRemindMinutes: Int = 5
    var autoJoinBotDisplayName: String = "GODA MiT Assistant"
    var autoJoinBotEmail: String = ""
    var autoJoinUseBuiltInBot: Bool = true
    var autoJoinKeepMacAwake: Bool = true

    // Resilient decoding so v1.0 config.json upgrades seamlessly to v1.1+
    init(
        workspaces: [Workspace] = [],
        accounts: [ChatAccount] = [],
        selectedWorkspaceID: UUID? = nil,
        selectedAccountID: UUID? = nil,
        schedules: [DigestSchedule] = [],
        watchedThreads: [WatchedThread] = [],
        aiSettings: AISettings = AISettings(),
        quickReplies: [QuickReplySnippet] = QuickReplySnippet.defaults
    ) {
        self.workspaces = workspaces
        self.accounts = accounts
        self.selectedWorkspaceID = selectedWorkspaceID
        self.selectedAccountID = selectedAccountID
        self.schedules = schedules
        self.watchedThreads = watchedThreads
        self.aiSettings = aiSettings
        self.quickReplies = quickReplies
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaces = (try? c.decode([Workspace].self, forKey: .workspaces)) ?? []
        accounts = (try? c.decode([ChatAccount].self, forKey: .accounts)) ?? []
        selectedWorkspaceID = try? c.decode(UUID?.self, forKey: .selectedWorkspaceID)
        selectedAccountID = try? c.decode(UUID?.self, forKey: .selectedAccountID)
        schedules = (try? c.decode([DigestSchedule].self, forKey: .schedules)) ?? []
        watchedThreads = (try? c.decode([WatchedThread].self, forKey: .watchedThreads)) ?? []
        aiSettings = (try? c.decode(AISettings.self, forKey: .aiSettings)) ?? AISettings()
        quickReplies = (try? c.decode([QuickReplySnippet].self, forKey: .quickReplies)) ?? QuickReplySnippet.defaults
        userHonorific = (try? c.decode(String.self, forKey: .userHonorific)) ?? ""
        userDisplayName = (try? c.decode(String.self, forKey: .userDisplayName)) ?? ""
        dashboardFontScale = (try? c.decode(Double.self, forKey: .dashboardFontScale)) ?? 1.0
        enableDashboardAnimations = (try? c.decode(Bool.self, forKey: .enableDashboardAnimations)) ?? true
        dashboardWorkOnlyFilter = (try? c.decode(Bool.self, forKey: .dashboardWorkOnlyFilter)) ?? true
        learnFromAIChatAccounts = (try? c.decode(Bool.self, forKey: .learnFromAIChatAccounts)) ?? true
        dashboardWidgetOrder = (try? c.decode([String].self, forKey: .dashboardWidgetOrder)) ?? DashboardWidgetID.defaultOrder
        dashboardHiddenWidgets = (try? c.decode([String].self, forKey: .dashboardHiddenWidgets)) ?? []
        dashboardWidgetSpans = (try? c.decode([String: Int].self, forKey: .dashboardWidgetSpans)) ?? DashboardWidgetID.defaultSpans
        dashboardWidgetColumns = (try? c.decode([String: String].self, forKey: .dashboardWidgetColumns)) ?? DashboardWidgetID.defaultColumns
        dashboardSplitRatio = (try? c.decode(Double.self, forKey: .dashboardSplitRatio)) ?? 0.50
        mitFontScale = (try? c.decode(Double.self, forKey: .mitFontScale)) ?? 1.0
        mitSidebarWidth = (try? c.decode(Double.self, forKey: .mitSidebarWidth)) ?? 260
        mitRecorderPanelWidth = (try? c.decode(Double.self, forKey: .mitRecorderPanelWidth)) ?? 360
        mitCalendarSidebarWidth = (try? c.decode(Double.self, forKey: .mitCalendarSidebarWidth)) ?? 390
        mitSwapRecorderSide = (try? c.decode(Bool.self, forKey: .mitSwapRecorderSide)) ?? false
        defaultAutoSleepMinutes = (try? c.decode(Int.self, forKey: .defaultAutoSleepMinutes)) ?? 25
        maxAwakeAccounts = (try? c.decode(Int.self, forKey: .maxAwakeAccounts)) ?? 0
        enableSleepWakeSchedule = (try? c.decode(Bool.self, forKey: .enableSleepWakeSchedule)) ?? false
        autoWakeHour = (try? c.decode(Int.self, forKey: .autoWakeHour)) ?? 8
        autoWakeMinute = (try? c.decode(Int.self, forKey: .autoWakeMinute)) ?? 0
        autoSleepHour = (try? c.decode(Int.self, forKey: .autoSleepHour)) ?? 18
        autoSleepMinute = (try? c.decode(Int.self, forKey: .autoSleepMinute)) ?? 30
        sleepWakeWeekdaysOnly = (try? c.decode(Bool.self, forKey: .sleepWakeWeekdaysOnly)) ?? true
        sleepAlwaysAwakeOnSchedule = (try? c.decode(Bool.self, forKey: .sleepAlwaysAwakeOnSchedule)) ?? true
        sidebarWidth = (try? c.decode(Double.self, forKey: .sidebarWidth)) ?? 84
        aiPanelWidth = (try? c.decode(Double.self, forKey: .aiPanelWidth)) ?? 330
        splitViewRatio = (try? c.decode(Double.self, forKey: .splitViewRatio)) ?? 0.5
        notificationsDrawerWidth = (try? c.decode(Double.self, forKey: .notificationsDrawerWidth)) ?? 340
        showAddressBar = (try? c.decode(Bool.self, forKey: .showAddressBar)) ?? false
        showMenuBarIcon = (try? c.decode(Bool.self, forKey: .showMenuBarIcon)) ?? true
        showMenuBarUnread = (try? c.decode(Bool.self, forKey: .showMenuBarUnread)) ?? true
        showDockBadge = (try? c.decode(Bool.self, forKey: .showDockBadge)) ?? true
        askBeforeQuit = (try? c.decode(Bool.self, forKey: .askBeforeQuit)) ?? false
        launchAtLogin = (try? c.decode(Bool.self, forKey: .launchAtLogin)) ?? false
        openFilesAfterDownload = (try? c.decode(Bool.self, forKey: .openFilesAfterDownload)) ?? false
        autoCheckUpdates = (try? c.decode(Bool.self, forKey: .autoCheckUpdates)) ?? true
        autoInstallUpdates = (try? c.decode(Bool.self, forKey: .autoInstallUpdates)) ?? false
        enableSystemNotifications = (try? c.decode(Bool.self, forKey: .enableSystemNotifications)) ?? true
        mirrorAppAlertsToSystemNotif = (try? c.decode(Bool.self, forKey: .mirrorAppAlertsToSystemNotif)) ?? true
        showNotificationPreviewGlobally = (try? c.decode(Bool.self, forKey: .showNotificationPreviewGlobally)) ?? true
        notificationSoundEnabled = (try? c.decode(Bool.self, forKey: .notificationSoundEnabled)) ?? true
        notificationAutoDismissSeconds = (try? c.decode(Int.self, forKey: .notificationAutoDismissSeconds)) ?? 5
        hidePreviewWhenLocked = (try? c.decode(Bool.self, forKey: .hidePreviewWhenLocked)) ?? true
        enableTouchIDLock = (try? c.decode(Bool.self, forKey: .enableTouchIDLock)) ?? false
        lockOnScreenSleep = (try? c.decode(Bool.self, forKey: .lockOnScreenSleep)) ?? true
        manualDoNotDisturb = (try? c.decode(Bool.self, forKey: .manualDoNotDisturb)) ?? false
        enableFocusQuietHours = (try? c.decode(Bool.self, forKey: .enableFocusQuietHours)) ?? false
        focusStartHour = (try? c.decode(Int.self, forKey: .focusStartHour)) ?? 22
        focusEndHour = (try? c.decode(Int.self, forKey: .focusEndHour)) ?? 7
        focusDays = (try? c.decode([Int].self, forKey: .focusDays)) ?? [1, 2, 3, 4, 5, 6, 7]
        googleDriveFolderPath = (try? c.decode(String.self, forKey: .googleDriveFolderPath)) ?? ""
        autoSyncToGoogleDrive = (try? c.decode(Bool.self, forKey: .autoSyncToGoogleDrive)) ?? false
        lastCloudSyncAt = try? c.decode(Date?.self, forKey: .lastCloudSyncAt)
        enableLocalMCP = (try? c.decode(Bool.self, forKey: .enableLocalMCP)) ?? false
        localMCPPort = (try? c.decode(Int.self, forKey: .localMCPPort)) ?? 48123
        hasCompletedOnboarding = (try? c.decode(Bool.self, forKey: .hasCompletedOnboarding)) ?? false
        meetingAttachmentRetentionDays = (try? c.decode(Int.self, forKey: .meetingAttachmentRetentionDays)) ?? 7
        meetingAudioRetentionDays = (try? c.decode(Int.self, forKey: .meetingAudioRetentionDays)) ?? 7
        calendarFeeds = (try? c.decode([CalendarFeedSource].self, forKey: .calendarFeeds)) ?? []
        enableAppleCalendarSync = (try? c.decode(Bool.self, forKey: .enableAppleCalendarSync)) ?? false
        defaultMeetingRemindMinutes = (try? c.decode(Int.self, forKey: .defaultMeetingRemindMinutes)) ?? 5
        autoJoinBotDisplayName = (try? c.decode(String.self, forKey: .autoJoinBotDisplayName)) ?? "GODA MiT Assistant"
        autoJoinBotEmail = (try? c.decode(String.self, forKey: .autoJoinBotEmail)) ?? ""
        autoJoinUseBuiltInBot = (try? c.decode(Bool.self, forKey: .autoJoinUseBuiltInBot)) ?? true
        autoJoinKeepMacAwake = (try? c.decode(Bool.self, forKey: .autoJoinKeepMacAwake)) ?? true
    }

    /// Resolves the personalized user name from Settings (Honorific + Display Name),
    /// falling back to connected Google profile name or clean macOS full name.
    func resolvedGreetingName(googleAccountName: String = "", macFullName: String = NSFullUserName()) -> String {
        let name = userDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let honor = userHonorific.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            if !honor.isEmpty && !name.lowercased().hasPrefix(honor.lowercased() + " ") {
                return "\(honor) \(name)"
            }
            return name
        }
        let gName = googleAccountName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !gName.isEmpty {
            return honor.isEmpty ? gName : "\(honor) \(gName)"
        }
        let cleanMac = macFullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksLikeDomainOrHandle = cleanMac.contains(".") || cleanMac.contains("@") || cleanMac.lowercased() == "admin" || cleanMac.lowercased() == "user"
        if !cleanMac.isEmpty && !looksLikeDomainOrHandle {
            return honor.isEmpty ? cleanMac : "\(honor) \(cleanMac)"
        }
        return ""
    }

    /// Normalized visible dashboard widget order with any newly introduced widgets appended automatically.
    var normalizedDashboardWidgets: [DashboardWidgetID] {
        var out: [DashboardWidgetID] = []
        for raw in dashboardWidgetOrder {
            if let wid = DashboardWidgetID(rawValue: raw), !out.contains(wid) {
                out.append(wid)
            }
        }
        for wid in DashboardWidgetID.allCases where !out.contains(wid) {
            out.append(wid)
        }
        return out
    }
}

// MARK: - GODA MiT Smart Meeting Scheduler & Calendar Sync Models

enum ScheduledMeetingSource: String, Codable, CaseIterable, Identifiable {
    case manual = "Chat / Nhập tay"
    case screenshot = "Ảnh chụp màn hình"
    case chatScan = "Quét từ Chat/Email"
    case appleCalendar = "Lịch macOS"
    case icsFeed = "Lịch ICS (Outlook/Google)"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .manual: return "text.badge.plus"
        case .screenshot: return "camera.viewfinder"
        case .chatScan: return "bubble.left.and.text.bubble.right"
        case .appleCalendar: return "calendar"
        case .icsFeed: return "calendar.badge.clock"
        }
    }
}

enum MeetingPlatform: String, Codable, CaseIterable, Identifiable {
    case googleMeet = "Google Meet"
    case msTeams = "Microsoft Teams"
    case zoom = "Zoom"
    case webex = "Webex"
    case zalo = "Zalo Call"
    case fptChat = "FPT / OnMeeting"
    case inPerson = "Họp trực tiếp"
    case other = "Trực tuyến"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .googleMeet: return "video.fill"
        case .msTeams: return "person.3.fill"
        case .zoom: return "video.circle.fill"
        case .webex: return "video.badge.checkmark"
        case .zalo: return "phone.bubble.left.fill"
        case .fptChat: return "building.2.fill"
        case .inPerson: return "person.2.fill"
        case .other: return "globe"
        }
    }
}

enum ScheduledMeetingStatus: String, Codable, CaseIterable {
    case upcoming
    case inProgress
    case completed
    case skipped
}

struct CalendarFeedSource: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var icsURL: String
    var enabled: Bool = true
    var lastSyncedAt: Date? = nil
}

struct ScheduledMeeting: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var externalUID: String? = nil
    var title: String
    var startAt: Date
    var endAt: Date
    var meetingURL: String? = nil
    var platform: MeetingPlatform = .other
    var location: String = ""
    var attendees: String = ""
    var notes: String = ""
    var source: ScheduledMeetingSource = .manual
    var calendarName: String? = nil
    var remindBeforeMinutes: Int = 5
    var autoOpenAndRecord: Bool = false
    var attendeeAbsentAutoBrief: Bool = false
    var status: ScheduledMeetingStatus = .upcoming
    var remindedPre: Bool = false
    var remindedStart: Bool = false
    var autoStarted: Bool = false
    var linkedMeetingRecordID: UUID? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    var durationMinutes: Int {
        max(15, Int(round(endAt.timeIntervalSince(startAt) / 60.0)))
    }
}

extension QuickReplySnippet {
    static let defaults: [QuickReplySnippet] = [
        QuickReplySnippet(shortcut: "/chao", title: "Chào & xác nhận", body: "Dạ chào anh/chị, em đã nhận được thông tin và sẽ phản hồi chi tiết ngay ạ."),
        QuickReplySnippet(shortcut: "/ok", title: "Đã ghi nhận", body: "Dạ em đã ghi nhận và triển khai theo yêu cầu ạ."),
        QuickReplySnippet(shortcut: "/hen", title: "Hẹn gửi lại", body: "Dạ phần này em đang tổng hợp và sẽ gửi lại anh/chị trong hôm nay ạ."),
        QuickReplySnippet(shortcut: "/goda", title: "Chữ ký GODA", body: "Trân trọng,\nĐội ngũ GODA Media"),
    ]
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        default:
            r = 0.11; g = 0.31; b = 0.85
        }
        self.init(red: r, green: g, blue: b)
    }
}
