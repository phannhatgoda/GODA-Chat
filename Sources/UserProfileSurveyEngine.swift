import AVFoundation
import Foundation
import Speech

// MARK: - Adaptive User Persona & Periodic Pulse Models

struct UserPersonaProfile: Codable, Equatable {
    var honorific: String = ""
    var roleCategory: String = ""
    var roleDetail: String = ""
    var primaryGoals: [String] = []
    var assistantStyle: String = ""
    var peakFocusWindow: String = ""
    var noiseFilters: [String] = []
    var quarterlyFocus: String = ""
    var managementStyle: String = ""
    var decisionStyle: String = ""
    var minutesStyle: String = ""
    var followUpCadence: String = ""
    var surveyCompletedAt: Date? = nil

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        honorific = (try? c.decode(String.self, forKey: .honorific)) ?? ""
        roleCategory = (try? c.decode(String.self, forKey: .roleCategory)) ?? ""
        roleDetail = (try? c.decode(String.self, forKey: .roleDetail)) ?? ""
        primaryGoals = (try? c.decode([String].self, forKey: .primaryGoals)) ?? []
        assistantStyle = (try? c.decode(String.self, forKey: .assistantStyle)) ?? ""
        peakFocusWindow = (try? c.decode(String.self, forKey: .peakFocusWindow)) ?? ""
        noiseFilters = (try? c.decode([String].self, forKey: .noiseFilters)) ?? []
        quarterlyFocus = (try? c.decode(String.self, forKey: .quarterlyFocus)) ?? ""
        managementStyle = (try? c.decode(String.self, forKey: .managementStyle)) ?? ""
        decisionStyle = (try? c.decode(String.self, forKey: .decisionStyle)) ?? ""
        minutesStyle = (try? c.decode(String.self, forKey: .minutesStyle)) ?? ""
        followUpCadence = (try? c.decode(String.self, forKey: .followUpCadence)) ?? ""
        surveyCompletedAt = try? c.decode(Date?.self, forKey: .surveyCompletedAt)
    }

    var isPopulated: Bool {
        !roleCategory.isEmpty || !assistantStyle.isEmpty || !primaryGoals.isEmpty || !quarterlyFocus.isEmpty
    }
}

struct PulseQuestionOption: Identifiable, Hashable {
    let id: String
    let label: String
    let icon: String
    let learnedRuleText: String?
    let learnedRuleKind: WorkRuleKind
    let personaField: String?
    let personaValue: String?

    init(
        id: String,
        label: String,
        icon: String = "checkmark.circle",
        learnedRuleText: String? = nil,
        learnedRuleKind: WorkRuleKind = .context,
        personaField: String? = nil,
        personaValue: String? = nil
    ) {
        self.id = id
        self.label = label
        self.icon = icon
        self.learnedRuleText = learnedRuleText
        self.learnedRuleKind = learnedRuleKind
        self.personaField = personaField
        self.personaValue = personaValue
    }
}

struct PulseQuestion: Identifiable, Equatable {
    let id: String
    let dimension: String
    let icon: String
    let promptTemplate: String // Uses `{name}` placeholder for personalized greeting
    let hint: String
    let options: [PulseQuestionOption]
    let allowVoiceFreeText: Bool
    let minDaysActive: Int
    let repeatableAfterDays: Int? // nil = ask once, else can reappear after N days (e.g. weekly focus)

    func renderedPrompt(userName: String) -> String {
        let clean = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = clean.isEmpty ? "bạn" : clean
        return promptTemplate.replacingOccurrences(of: "{name}", with: label)
    }
}

struct PulseAnswerRecord: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var questionID: String
    var dimension: String
    var questionText: String
    var selectedOptionLabel: String?
    var freeTextOrVoice: String
    var answeredViaVoice: Bool = false
    var answeredAt: Date = Date()
}

struct OnboardingSurveySubmission {
    var honorific: String
    var displayName: String
    var roleCategory: String
    var roleDetail: String
    var primaryGoals: [String]
    var assistantStyle: String
    var peakFocusWindow: String
    var noiseFilters: [String]
    var quarterlyFocus: String
}

// MARK: - Adaptive Survey & Periodic Micro-Pulse Engine

enum UserProfileSurveyEngine {
    // Onboarding Choice Catalogs
    static let roleCategories: [(id: String, title: String, subtitle: String, icon: String)] = [
        ("exec", "Lãnh đạo / CEO / Founder", "Điều hành, chốt quyết định & KPI tổng thể", "crown.fill"),
        ("manager", "Quản lý Khối / Trưởng phòng", "Điều phối đội nhóm, báo cáo & duyệt đề xuất", "person.3.sequence.fill"),
        ("sales", "Kinh doanh / Đối tác / Account", "Báo giá, hợp đồng, bám sát khách hàng", "briefcase.fill"),
        ("ops", "Sản phẩm / Kỹ thuật / Vận hành", "Dự án, tiến độ, ticket & quy trình hệ thống", "gearshape.2.fill"),
        ("marketing", "Marketing / Agency / Sự kiện", "Chiến dịch, nội dung, khách hàng & timeline", "megaphone.fill"),
        ("specialist", "Chuyên gia / Tự do / Khác", "Tư vấn, nghiên cứu, quản lý nhiều đầu việc", "sparkles")
    ]

    static let goalOptions: [(id: String, title: String, icon: String)] = [
        ("unified_inbox", "Gom Zalo, Email, Chat vào 1 chỗ gọn nhẹ", "tray.full.fill"),
        ("mit_minutes", "GODA MiT tự ghi âm & viết biên bản họp", "waveform.and.mic"),
        ("triage_reply", "Tự lọc việc gấp & không bỏ sót tin cần rep", "bell.badge.fill"),
        ("exec_dashboard", "Dashboard chỉ số & tự động hóa báo cáo định kỳ", "chart.xyaxis.line"),
        ("personal_ai", "Trợ lý AI hiểu sâu công việc & tư vấn quyết định", "brain.head.profile")
    ]

    static let assistantStyles: [(id: String, title: String, desc: String, icon: String)] = [
        ("concise", "Súc tích & Đi thẳng quyết định", "Ưu tiên gạch đầu dòng, con số & 1 đề xuất rõ ràng", "bolt.fill"),
        ("analytical", "Chi tiết & Phân tích rủi ro", "Đầy đủ bối cảnh, điểm nghẽn và các phương án so sánh", "doc.text.magnifyingglass"),
        ("proactive", "Chủ động bám sát deadline", "Nhắc sớm việc sắp trễ, follow-up đối tác & nhân sự", "alarm.fill"),
        ("calm", "Nhẹ nhàng — chỉ tóm tắt khi cần", "Ít làm phiền, giữ giao diện tĩnh để tập trung sâu", "leaf.fill")
    ]

    static let focusWindows: [String] = [
        "Sáng sớm (07:00 – 10:00)",
        "Giữa ngày (10:00 – 15:00)",
        "Chiều muộn (15:00 – 18:00)",
        "Buổi tối (19:00 – 22:00)"
    ]

    static let noiseFilterOptions: [String] = [
        "Tin gia đình / cá nhân",
        "Email chỉ CC / thông báo toàn công ty",
        "Nhóm mua bán / chợ đồ cũ / xã giao",
        "Tin xác nhận ngắn (ok, okei, cảm ơn)"
    ]

    // 12 Progressive Adaptive Micro-Pulse Questions
    static let questionBank: [PulseQuestion] = [
        PulseQuestion(
            id: "pq_decision_style",
            dimension: "Phong cách quyết định",
            icon: "scale.3d",
            promptTemplate: "Khi có 2 phương án xử lý, {name} thích GODA AI gợi ý theo kiểu nào nhất?",
            hint: "Giúp AI trình bày Radar Quyết định đúng gu lãnh đạo của bạn.",
            options: [
                PulseQuestionOption(id: "single_best", label: "Đề xuất thẳng 1 phương án tối ưu", icon: "target", learnedRuleText: "Khi tư vấn quyết định, luôn đề xuất thẳng 1 phương án tối ưu nhất kèm lý do ngắn gọn", learnedRuleKind: .context, personaField: "decisionStyle", personaValue: "Đề xuất thẳng 1 phương án tối ưu"),
                PulseQuestionOption(id: "compare_pros_cons", label: "So sánh nhanh ưu – nhược điểm", icon: "arrow.left.arrow.right", learnedRuleText: "Khi tư vấn quyết định, so sánh ngắn gọn ưu/nhược của các phương án", learnedRuleKind: .context, personaField: "decisionStyle", personaValue: "So sánh nhanh ưu – nhược"),
                PulseQuestionOption(id: "risk_first", label: "Chỉ ra rủi ro lớn nhất trước", icon: "exclamationmark.triangle", learnedRuleText: "Luôn cảnh báo rủi ro và điểm nghẽn lớn nhất trước khi đề xuất phương án", learnedRuleKind: .prioritize, personaField: "decisionStyle", personaValue: "Cảnh báo rủi ro trước"),
                PulseQuestionOption(id: "facts_only", label: "Chỉ tóm gọn số liệu để tôi tự chốt", icon: "number.square", learnedRuleText: "Tập trung tóm tắt sự thật và con số chính xác, hạn chế suy diễn chủ quan", learnedRuleKind: .context, personaField: "decisionStyle", personaValue: "Tóm gọn số liệu để tự quyết")
            ],
            allowVoiceFreeText: true,
            minDaysActive: 0,
            repeatableAfterDays: nil
        ),
        PulseQuestion(
            id: "pq_delegation_role",
            dimension: "Vai trò & Năng lực",
            icon: "person.2.badge.gearshape.fill",
            promptTemplate: "Trong ngày làm việc thực tế, {name} thiên về vai trò nào hơn?",
            hint: "Để AI phân biệt đâu là việc bạn trực tiếp làm và đâu là việc giao/giám sát đội nhóm.",
            options: [
                PulseQuestionOption(id: "approve_direct", label: "Điều hành, định hướng & duyệt cuối", icon: "checkmark.seal", learnedRuleText: "Ưu tiên cao các đề xuất cần duyệt, ngân sách, hợp đồng và quyết định cấp quản lý", learnedRuleKind: .prioritize, personaField: "managementStyle", personaValue: "Điều hành & duyệt cuối"),
                PulseQuestionOption(id: "manage_team", label: "Quản lý đội nhóm & bám tiến độ", icon: "person.3", learnedRuleText: "Theo sát đầu việc đã giao cho nhân sự, cảnh báo sớm các hạng mục chậm tiến độ", learnedRuleKind: .prioritize, personaField: "managementStyle", personaValue: "Quản lý đội nhóm & tiến độ"),
                PulseQuestionOption(id: "hands_on", label: "Trực tiếp triển khai & làm việc khách hàng", icon: "hammer", learnedRuleText: "Tập trung nhắc phản hồi khách hàng, báo giá, tài liệu và đầu việc trực tiếp thực hiện", learnedRuleKind: .prioritize, personaField: "managementStyle", personaValue: "Trực tiếp triển khai"),
                PulseQuestionOption(id: "hybrid_lead", label: "Vừa quản lý đội vừa trực tiếp chốt việc lớn", icon: "star.leadinghalf.filled", learnedRuleText: "Cân bằng giữa theo dõi tiến độ đội nhóm và ưu tiên các deal/hạng mục trọng yếu trực tiếp phụ trách", learnedRuleKind: .context, personaField: "managementStyle", personaValue: "Quản lý kiêm trực tiếp chốt việc lớn")
            ],
            allowVoiceFreeText: true,
            minDaysActive: 0,
            repeatableAfterDays: nil
        ),
        PulseQuestion(
            id: "pq_minutes_depth",
            dimension: "Biên bản GODA MiT",
            icon: "doc.richtext",
            promptTemplate: "Biên bản cuộc họp GODA MiT, {name} thích trình bày ở mức độ nào?",
            hint: "Áp dụng tự động cho các biên bản GODA MiT tiếp theo.",
            options: [
                PulseQuestionOption(id: "one_page", label: "Gọn 1 trang — trọng tâm Quyết định & Việc", icon: "doc.plaintext", learnedRuleText: "Biên bản GODA MiT viết cô đọng tối đa 1 trang, tập trung Quyết định và Action Items", learnedRuleKind: .context, personaField: "minutesStyle", personaValue: "Cô đọng 1 trang"),
                PulseQuestionOption(id: "deep_numbers", label: "Chi tiết từng chuyên đề, giữ đủ con số", icon: "tablecells", learnedRuleText: "Biên bản GODA MiT giữ đầy đủ chuyên đề, tỷ lệ %, đơn giá, con số và lập luận chi tiết", learnedRuleKind: .prioritize, personaField: "minutesStyle", personaValue: "Chi tiết từng chuyên đề & con số"),
                PulseQuestionOption(id: "board_formal", label: "Văn phong hành chính gửi ngay Ban Giám đốc", icon: "building.2", learnedRuleText: "Biên bản GODA MiT dùng văn phong hành chính trang trọng chuẩn Ban Điều Hành", learnedRuleKind: .context, personaField: "minutesStyle", personaValue: "Chuẩn hành chính Ban Giám đốc"),
                PulseQuestionOption(id: "risk_action", label: "Nhấn mạnh điểm chưa chốt & rủi ro cần xử lý", icon: "shield.lefthalf.filled", learnedRuleText: "Biên bản GODA MiT luôn tách nổi bật các điểm chưa thống nhất và rủi ro cần chốt sớm", learnedRuleKind: .prioritize, personaField: "minutesStyle", personaValue: "Nhấn mạnh rủi ro & điểm chưa chốt")
            ],
            allowVoiceFreeText: true,
            minDaysActive: 1,
            repeatableAfterDays: nil
        ),
        PulseQuestion(
            id: "pq_urgency_threshold",
            dimension: "Nhịp độ & Ưu tiên",
            icon: "flame.fill",
            promptTemplate: "Tình huống nào khiến {name} muốn GODA gắn nhãn ĐỎ (Gấp) ngay?",
            hint: "Giảm báo động giả và đẩy đúng việc thật sự khẩn lên đầu danh sách.",
            options: [
                PulseQuestionOption(id: "vip_boss", label: "Chỉ tin từ Sếp hoặc Khách hàng trọng điểm", icon: "star.fill", learnedRuleText: "Chỉ gắn mức Gấp cho yêu cầu trực tiếp từ lãnh đạo hoặc khách hàng trọng điểm", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "quotes_contracts", label: "Báo giá, hợp đồng, tạm ứng/thanh toán", icon: "doc.badge.gearshape", learnedRuleText: "Luôn xếp ưu tiên cao mọi luồng liên quan báo giá, ký hợp đồng, thanh toán và tiến độ giao hàng", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "deadline_24h", label: "Bất kỳ việc nào có hạn chót trong 24 giờ", icon: "clock.badge.exclamationmark", learnedRuleText: "Gắn mức Gấp tự động cho mọi đầu việc có hạn hoàn thành trong vòng 24 giờ tới", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "quiet_digest", label: "Ít báo gấp thôi — gom vào bản tin định kỳ", icon: "moon.stars", learnedRuleText: "Hạn chế gắn cờ Gấp tràn lan, chỉ giữ các việc thực sự khẩn cấp để tránh phân tâm", learnedRuleKind: .deprioritize)
            ],
            allowVoiceFreeText: true,
            minDaysActive: 2,
            repeatableAfterDays: nil
        ),
        PulseQuestion(
            id: "pq_weekly_focus",
            dimension: "Mục tiêu tuần",
            icon: "flag.checkered",
            promptTemplate: "Tuần này, 1 việc quan trọng nhất {name} muốn chốt xong bằng được là gì?",
            hint: "Bấm Micro nói nhanh 1 câu để AI ưu tiên bám sát đúng trọng tâm tuần này.",
            options: [
                PulseQuestionOption(id: "close_deals", label: "Chốt báo giá / hợp đồng khách hàng", icon: "signature", learnedRuleText: "Trọng tâm tuần này: chốt nhanh báo giá và hợp đồng với khách hàng", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "plan_report", label: "Hoàn thiện kế hoạch / báo cáo định kỳ", icon: "chart.bar.doc.horizontal", learnedRuleText: "Trọng tâm tuần này: hoàn thiện số liệu báo cáo và kế hoạch trình duyệt", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "align_team", label: "Chốt nhân sự / phân công & tiến độ dự án", icon: "checklist", learnedRuleText: "Trọng tâm tuần này: phân công rõ đầu mối và đẩy nhanh tiến độ dự án trọng điểm", learnedRuleKind: .prioritize)
            ],
            allowVoiceFreeText: true,
            minDaysActive: 2,
            repeatableAfterDays: 10
        ),
        PulseQuestion(
            id: "pq_filter_accuracy",
            dimension: "Độ chính xác AI",
            icon: "slider.horizontal.3",
            promptTemplate: "Mấy ngày qua, việc GODA tách tin Công việc và Cá nhân đã đúng ý {name} chưa?",
            hint: "Phản hồi của bạn giúp bộ lọc Work-Only tinh chỉnh ngay lập tức.",
            options: [
                PulseQuestionOption(id: "accurate", label: "Khá chính xác, đúng trọng tâm", icon: "hand.thumbsup.fill", learnedRuleText: "Tiếp tục giữ ngưỡng lọc công việc/cá nhân hiện tại", learnedRuleKind: .context),
                PulseQuestionOption(id: "still_personal", label: "Vẫn còn lọt nhóm cá nhân / xã giao", icon: "line.3.horizontal.decrease.circle", learnedRuleText: "Siết chặt hơn bộ lọc loại bỏ nhóm xã giao, mua bán, hỏi thăm cá nhân khỏi Dashboard", learnedRuleKind: .deprioritize),
                PulseQuestionOption(id: "over_filtered", label: "Đôi khi lọc nhầm tin công việc quan trọng", icon: "eye", learnedRuleText: "Cẩn trọng hơn trước khi ẩn nhóm Zalo công việc có tên thân mật hoặc viết tắt", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "cc_noise", label: "Email CC & thông báo chung còn nhiều", icon: "envelope.badge.shield.half.filled", learnedRuleText: "Đưa toàn bộ email chỉ CC, thư mời sự kiện chung và thông báo hệ thống vào FYI", learnedRuleKind: .deprioritize)
            ],
            allowVoiceFreeText: true,
            minDaysActive: 3,
            repeatableAfterDays: 14
        ),
        PulseQuestion(
            id: "pq_followup_style",
            dimension: "Nhịp độ & Ưu tiên",
            icon: "clock.arrow.circlepath",
            promptTemplate: "Khi giao việc hoặc chờ đối tác trả lời, {name} muốn GODA nhắc lại sau bao lâu?",
            hint: "Tối ưu nhịp nhắc 'Chờ họ rep' phù hợp tốc độ vận hành của bạn.",
            options: [
                PulseQuestionOption(id: "4h", label: "Sau 4 giờ nếu là việc gấp", icon: "hare.fill", learnedRuleText: "Nhắc theo dõi phản hồi sớm sau 4 giờ với các yêu cầu gấp/báo giá", learnedRuleKind: .context, personaField: "followUpCadence", personaValue: "4 giờ"),
                PulseQuestionOption(id: "24h", label: "Sau 24 giờ (chuẩn 1 ngày làm việc)", icon: "clock.fill", learnedRuleText: "Nhắc theo dõi phản hồi mặc định sau 24 giờ làm việc", learnedRuleKind: .context, personaField: "followUpCadence", personaValue: "24 giờ"),
                PulseQuestionOption(id: "48h", label: "Sau 48 giờ để đối tác có thời gian xử lý", icon: "calendar", learnedRuleText: "Nhắc theo dõi phản hồi nhẹ nhàng sau 48 giờ", learnedRuleKind: .context, personaField: "followUpCadence", personaValue: "48 giờ"),
                PulseQuestionOption(id: "morning_only", label: "Chỉ gom nhắc vào Bản tin sáng hôm sau", icon: "sunrise.fill", learnedRuleText: "Gom các mục chờ phản hồi vào Bản tin đầu ngày thay vì nhắc lẻ trong ngày", learnedRuleKind: .deprioritize, personaField: "followUpCadence", personaValue: "Bản tin sáng")
            ],
            allowVoiceFreeText: true,
            minDaysActive: 4,
            repeatableAfterDays: nil
        ),
        PulseQuestion(
            id: "pq_morning_brief",
            dimension: "Phong cách quyết định",
            icon: "sun.max.fill",
            promptTemplate: "Mở app mỗi sáng, thông tin đầu tiên {name} muốn thấy ngay trong 10 giây là gì?",
            hint: "Định hình phần Tóm tắt điều hành đầu ngày của GODA AI.",
            options: [
                PulseQuestionOption(id: "top3_urgent", label: "Top 3 việc gấp phải xử lý hôm nay", icon: "list.number", learnedRuleText: "Bản tin đầu ngày luôn mở đầu bằng tối đa 3 việc gấp cần xử lý trong ngày", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "meetings_prep", label: "Lịch họp hôm nay & điểm cần chuẩn bị", icon: "calendar.badge.clock", learnedRuleText: "Bản tin đầu ngày ưu tiên điểm qua lịch họp và các tài liệu/số liệu cần chuẩn bị", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "client_waiting", label: "Khách hàng / đối tác đang chờ mình trả lời", icon: "bubble.left.and.exclamationmark.bubble.right", learnedRuleText: "Bản tin đầu ngày nêu rõ các khách hàng/đối tác đang chờ phản hồi lâu nhất", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "project_pulse", label: "Tiến độ tổng quan các dự án & KPI", icon: "chart.line.uptrend.xyaxis", learnedRuleText: "Bản tin đầu ngày tổng hợp ngắn tiến độ và cảnh báo lệch KPI các dự án chính", learnedRuleKind: .context)
            ],
            allowVoiceFreeText: true,
            minDaysActive: 5,
            repeatableAfterDays: nil
        ),
        PulseQuestion(
            id: "pq_meeting_blindspot",
            dimension: "Biên bản GODA MiT",
            icon: "magnifyingglass.circle.fill",
            promptTemplate: "Trong các cuộc họp gần đây, điều gì thường dễ bị trôi hoặc thiếu nhất?",
            hint: "GODA MiT sẽ tự soi kỹ hơn điểm này khi lập biên bản & trích Action Items.",
            options: [
                PulseQuestionOption(id: "owner_missing", label: "Chưa chốt rõ 1 người chịu trách nhiệm chính", icon: "person.fill.questionmark", learnedRuleText: "Trong biên bản họp, luôn đánh dấu rõ nếu đầu việc chưa chốt 1 đầu mối phụ trách duy nhất", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "due_missing", label: "Thiếu mốc thời hạn hoàn thành cụ thể", icon: "calendar.badge.exclamationmark", learnedRuleText: "Trong biên bản họp, luôn liệt kê rõ các đầu việc còn thiếu deadline để nhắc chốt lại", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "budget_numbers", label: "Con số ngân sách / đơn giá dễ bị hiểu lệch", icon: "dongsign.circle", learnedRuleText: "Trong biên bản họp, trích xuất thật chính xác và đối chiếu mọi con số đơn giá, KPI và ngân sách", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "post_followup", label: "Họp xong quên nhắc lại tiến độ sau 2–3 ngày", icon: "bell.and.waves.left.and.right", learnedRuleText: "Sau mỗi cuộc họp có Action Items quan trọng, tự đề xuất lịch nhắc kiểm tra lại tiến độ", learnedRuleKind: .prioritize)
            ],
            allowVoiceFreeText: true,
            minDaysActive: 6,
            repeatableAfterDays: nil
        ),
        PulseQuestion(
            id: "pq_automation_wish",
            dimension: "Tự động hóa",
            icon: "gearshape.arrow.triangle.2.circlepath",
            promptTemplate: "Nếu GODA AI tự làm thay {name} 1 việc lặp lại mỗi tuần, {name} muốn ưu tiên việc nào?",
            hint: "Giúp AI đề xuất đúng lịch tự động hóa tiết kiệm thời gian nhất cho bạn.",
            options: [
                PulseQuestionOption(id: "weekly_report", label: "Tổng hợp báo cáo công việc cuối tuần", icon: "doc.on.clipboard", learnedRuleText: "Ưu tiên hỗ trợ tổng hợp báo cáo tổng kết tuần theo các dự án chính", learnedRuleKind: .context),
                PulseQuestionOption(id: "kpi_summary", label: "Gom số liệu kinh doanh & KPI từ các nhóm", icon: "chart.pie.fill", learnedRuleText: "Ưu tiên trích xuất và tổng hợp các con số KPI, doanh thu, tiến độ từ chat và họp", learnedRuleKind: .prioritize),
                PulseQuestionOption(id: "draft_replies", label: "Soạn sẵn câu trả lời cho các tin chờ rep", icon: "text.bubble.fill", learnedRuleText: "Luôn kèm gợi ý câu trả lời ngắn gọn, đúng văn phong để xử lý nhanh tin chờ rep", learnedRuleKind: .context),
                PulseQuestionOption(id: "prep_brief", label: "Tóm tắt ngữ cảnh trước mỗi cuộc họp lớn", icon: "sparkles", learnedRuleText: "Trước các cuộc họp quan trọng, gom các tin nhắn/biên bản liên quan để chuẩn bị nhanh", learnedRuleKind: .prioritize)
            ],
            allowVoiceFreeText: true,
            minDaysActive: 7,
            repeatableAfterDays: nil
        )
    ]

    /// Picks the next due periodic micro-pulse question based on cadence, cooldown, and active days.
    /// Set `forceNext: true` when user explicitly clicks "Hỏi thử 1 câu ngay" to test or train AI immediately.
    static func nextDuePulseQuestion(
        memory: WorkMemoryProfile,
        daysActive: Int,
        now: Date = Date(),
        forceNext: Bool = false
    ) -> PulseQuestion? {
        if !forceNext {
            // Respect snooze window
            if let snooze = memory.pulseSnoozedUntil, now < snooze {
                return nil
            }
            // Cooldown: wait at least 48h after last answer or prompt so it feels gentle & unobtrusive
            let cooldownSec: TimeInterval = 48 * 3600
            if let lastAns = memory.pulseAnswers.map(\.answeredAt).max(),
               now.timeIntervalSince(lastAns) < cooldownSec {
                return nil
            }
            if let lastPrompt = memory.lastPulsePromptedAt,
               now.timeIntervalSince(lastPrompt) < cooldownSec {
                return nil
            }
            // Don't prompt in the very first few hours right after completing onboarding
            if let obDone = memory.persona.surveyCompletedAt,
               now.timeIntervalSince(obDone) < 24 * 3600 {
                return nil
            }
        }

        let skipped = Set(memory.skippedPulseQuestionIDs)
        var latestAnsweredByID: [String: Date] = [:]
        for ans in memory.pulseAnswers {
            if let prev = latestAnsweredByID[ans.questionID] {
                if ans.answeredAt > prev { latestAnsweredByID[ans.questionID] = ans.answeredAt }
            } else {
                latestAnsweredByID[ans.questionID] = ans.answeredAt
            }
        }

        let eligible = questionBank.filter { q in
            if skipped.contains(q.id) && !forceNext { return false }
            if !forceNext && daysActive < q.minDaysActive { return false }
            if let answeredAt = latestAnsweredByID[q.id] {
                if let repeatDays = q.repeatableAfterDays {
                    return now.timeIntervalSince(answeredAt) >= Double(repeatDays) * 86_400
                }
                return false
            }
            return true
        }

        if let first = eligible.first {
            return first
        }
        // In forceNext (test/manual mode), if all questions were already answered, return the least-recently answered one
        if forceNext {
            return questionBank.min { lhs, rhs in
                let d1 = latestAnsweredByID[lhs.id] ?? .distantPast
                let d2 = latestAnsweredByID[rhs.id] ?? .distantPast
                return d1 < d2
            }
        }
        return nil
    }

    /// Applies a completed Onboarding Survey into `WorkMemoryProfile` and returns a clean summary of generated rules & role.
    /// Does NOT touch `AppConfig` directly so Sandbox/Preview mode can call this on a throwaway copy with zero side effects!
    @discardableResult
    static func applyOnboardingSurvey(
        _ submission: OnboardingSurveySubmission,
        to memory: inout WorkMemoryProfile,
        now: Date = Date()
    ) -> (fullGreetingName: String, roleSummary: String, addedRulesCount: Int) {
        let cleanHonorific = submission.honorific.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = submission.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullName: String = {
            if cleanHonorific.isEmpty { return cleanName }
            if cleanName.isEmpty { return cleanHonorific }
            if cleanName.lowercased().hasPrefix(cleanHonorific.lowercased() + " ") {
                return cleanName
            }
            return "\(cleanHonorific) \(cleanName)"
        }()

        var p = memory.persona
        p.honorific = cleanHonorific
        p.roleCategory = submission.roleCategory
        p.roleDetail = submission.roleDetail.trimmingCharacters(in: .whitespacesAndNewlines)
        p.primaryGoals = submission.primaryGoals
        p.assistantStyle = submission.assistantStyle
        p.peakFocusWindow = submission.peakFocusWindow
        p.noiseFilters = submission.noiseFilters
        p.quarterlyFocus = submission.quarterlyFocus.trimmingCharacters(in: .whitespacesAndNewlines)
        p.surveyCompletedAt = now
        memory.persona = p

        // Synthesize crisp executive role summary
        var roleParts: [String] = []
        let subject = fullName.isEmpty ? "Chủ tài khoản" : fullName
        if !p.roleCategory.isEmpty {
            let detailSuffix = p.roleDetail.isEmpty ? "" : " (\(p.roleDetail))"
            roleParts.append("\(subject) đảm nhiệm vai trò \(p.roleCategory)\(detailSuffix).")
        } else if !p.roleDetail.isEmpty {
            roleParts.append("\(subject): \(p.roleDetail).")
        }
        if !p.quarterlyFocus.isEmpty {
            roleParts.append("Trọng tâm hiện tại: \(p.quarterlyFocus).")
        }
        if !p.assistantStyle.isEmpty {
            roleParts.append("Phong cách trợ lý ưu tiên: \(p.assistantStyle).")
        }
        let synthesizedRole = roleParts.joined(separator: " ")
        if !synthesizedRole.isEmpty {
            memory.userRoleSummary = synthesizedRole
        }

        // Convert selections into concrete deduplicated LearnedWorkRules
        var existingNorm = Set(memory.learnedRules.map { DatabaseStore.normalizeForSearch($0.text) })
        var added = 0
        func addRule(_ text: String, kind: WorkRuleKind) {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 6 else { return }
            let k = DatabaseStore.normalizeForSearch(clean)
            guard !existingNorm.contains(k) else { return }
            existingNorm.insert(k)
            memory.learnedRules.insert(LearnedWorkRule(text: clean, kind: kind, source: "Khảo sát mở đầu", createdAt: now), at: 0)
            added += 1
        }

        if !p.assistantStyle.isEmpty {
            addRule("Phong cách trả lời & phân tích ưu tiên: \(p.assistantStyle)", kind: .context)
        }
        if !p.peakFocusWindow.isEmpty {
            addRule("Khung giờ tập trung cao nhất: \(p.peakFocusWindow)", kind: .context)
        }
        if !p.quarterlyFocus.isEmpty {
            addRule("Trọng tâm công việc quý này: \(p.quarterlyFocus)", kind: .prioritize)
        }
        for nf in p.noiseFilters {
            addRule("Tự động lọc bỏ khỏi báo cáo công việc: \(nf)", kind: .deprioritize)
        }

        if memory.learnedRules.count > 24 {
            memory.learnedRules = Array(memory.learnedRules.prefix(24))
        }
        let todayKey = WorkIntelligenceEngine.isoDayKey(for: now)
        if !memory.daysTracked.contains(todayKey) {
            memory.daysTracked.append(todayKey)
            memory.daysTracked.sort()
        }
        return (fullName, synthesizedRole, added)
    }

    /// Records a periodic micro-pulse answer, updates persona & learned rules, and clears snooze/cooldown cleanly.
    @discardableResult
    static func applyPulseAnswer(
        question: PulseQuestion,
        selectedOption: PulseQuestionOption?,
        freeTextOrVoice: String,
        answeredViaVoice: Bool,
        userName: String,
        to memory: inout WorkMemoryProfile,
        now: Date = Date()
    ) -> String {
        let cleanFree = freeTextOrVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = PulseAnswerRecord(
            questionID: question.id,
            dimension: question.dimension,
            questionText: question.renderedPrompt(userName: userName),
            selectedOptionLabel: selectedOption?.label,
            freeTextOrVoice: cleanFree,
            answeredViaVoice: answeredViaVoice,
            answeredAt: now
        )
        memory.pulseAnswers.insert(record, at: 0)
        if memory.pulseAnswers.count > 40 {
            memory.pulseAnswers = Array(memory.pulseAnswers.prefix(40))
        }
        memory.lastPulsePromptedAt = now
        memory.pulseSnoozedUntil = nil
        memory.skippedPulseQuestionIDs.removeAll { $0 == question.id }

        if let opt = selectedOption, let field = opt.personaField, let val = opt.personaValue {
            switch field {
            case "decisionStyle": memory.persona.decisionStyle = val
            case "managementStyle": memory.persona.managementStyle = val
            case "minutesStyle": memory.persona.minutesStyle = val
            case "followUpCadence": memory.persona.followUpCadence = val
            default: break
            }
        }

        var existingNorm = Set(memory.learnedRules.map { DatabaseStore.normalizeForSearch($0.text) })
        func addPulseRule(_ text: String, kind: WorkRuleKind) {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 6 else { return }
            let k = DatabaseStore.normalizeForSearch(clean)
            guard !existingNorm.contains(k) else { return }
            existingNorm.insert(k)
            memory.learnedRules.insert(LearnedWorkRule(text: clean, kind: kind, source: answeredViaVoice ? "Trả lời giọng nói" : "Hỏi nhanh định kỳ", createdAt: now), at: 0)
        }

        if let ruleTxt = selectedOption?.learnedRuleText {
            addPulseRule(ruleTxt, kind: selectedOption?.learnedRuleKind ?? .context)
        }
        if cleanFree.count >= 6 {
            let prefix = "[\(question.dimension)] "
            addPulseRule(prefix + cleanFree, kind: question.id == "pq_weekly_focus" ? .prioritize : .context)
        }
        if memory.learnedRules.count > 28 {
            memory.learnedRules = Array(memory.learnedRules.prefix(28))
        }

        let summaryChoice = [selectedOption?.label, cleanFree.isEmpty ? nil : cleanFree].compactMap { $0 }.joined(separator: " • ")
        return summaryChoice.isEmpty ? "Đã ghi nhận câu trả lời" : "AI đã học: \(summaryChoice)"
    }

    static func snoozePulse(in memory: inout WorkMemoryProfile, days: Int = 2, now: Date = Date()) {
        memory.pulseSnoozedUntil = now.addingTimeInterval(Double(days) * 86_400)
        memory.lastPulsePromptedAt = now
    }

    static func skipPulseQuestion(_ questionID: String, in memory: inout WorkMemoryProfile, now: Date = Date()) {
        if !memory.skippedPulseQuestionIDs.contains(questionID) {
            memory.skippedPulseQuestionIDs.append(questionID)
        }
        memory.lastPulsePromptedAt = now
    }
}

// MARK: - Lightweight One-Tap Vietnamese Voice Input for Survey & Pulse Answers

@MainActor
final class QuickVoiceDictationController: ObservableObject {
    @Published var isListening: Bool = false
    @Published var liveText: String = ""
    @Published var statusNote: String = ""

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var lastHeardAt: Date = Date()
    private var onTextUpdate: ((String) -> Void)?

    func toggle(existingText: String, isMeetingRecording: Bool, onUpdate: @escaping (String) -> Void) {
        if isListening {
            stop()
            return
        }
        if isMeetingRecording {
            statusNote = "Đang ghi âm cuộc họp GODA MiT — tạm dừng nhập giọng nói để không chạm Micro cuộc họp."
            return
        }
        start(baseText: existingText, onUpdate: onUpdate)
    }

    private func start(baseText: String, onUpdate: @escaping (String) -> Void) {
        statusNote = "Đang xin quyền Micro & Nhận dạng giọng nói…"
        self.onTextUpdate = onUpdate

        SFSpeechRecognizer.requestAuthorization { [weak self] auth in
            Task { @MainActor in
                guard let self else { return }
                guard auth == .authorized else {
                    self.statusNote = "Chưa có quyền Nhận dạng giọng nói (Cài đặt hệ thống › Quyền riêng tư › Nhận dạng lời nói)."
                    return
                }
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] micOK in
                    Task { @MainActor in
                        guard let self else { return }
                        guard micOK else {
                            self.statusNote = "Chưa có quyền Micro."
                            return
                        }
                        self.beginEngine(baseText: baseText)
                    }
                }
            }
        }
    }

    private func beginEngine(baseText: String) {
        stop()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN")), recognizer.isAvailable else {
            statusNote = "Bộ nhận dạng tiếng Việt tạm thời chưa sẵn sàng."
            return
        }

        let engine = AVAudioEngine()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation

        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buffer, _ in
            req.append(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            statusNote = "Không mở được Micro: \(error.localizedDescription)"
            return
        }

        self.audioEngine = engine
        self.recognitionRequest = req
        self.isListening = true
        self.lastHeardAt = Date()
        self.statusNote = "Đang nghe tiếng Việt… bấm Dừng hoặc ngừng nói 4 giây để chốt"

        let prefix = baseText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if let result {
                    let spoken = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !spoken.isEmpty {
                        self.lastHeardAt = Date()
                        let combined = prefix.isEmpty ? spoken : "\(prefix) \(spoken)"
                        self.liveText = combined
                        self.onTextUpdate?(combined)
                    }
                    if result.isFinal {
                        self.stop()
                    }
                } else if err != nil {
                    self.stop()
                }
            }
        }

        let startedAt = Date()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                let now = Date()
                if now.timeIntervalSince(startedAt) >= 30.0 || (now.timeIntervalSince(self.lastHeardAt) >= 4.0 && !self.liveText.isEmpty) {
                    self.stop()
                }
            }
        }
    }

    func stop() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        if isListening {
            isListening = false
            statusNote = liveText.isEmpty ? "" : "Đã nhập xong bằng giọng nói"
        }
    }
}
