import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct AISummaryPayload: Codable {
    var headline: String
    var executiveSummary: String
    var threadSummaries: [AIThreadPayload]
    var actionItems: [AIActionPayload]
    var risks: [AIRiskPayload]
    var suggestedReplies: [AIReplyPayload]
}

struct AIThreadPayload: Codable {
    var accountName: String
    var threadTitle: String
    var tldr: String
    var keyPoints: [String]
    var needsReply: Bool
}

struct AIActionPayload: Codable {
    var title: String
    var owner: String
    var dueDate: String?
    var priority: String
    var sourceThread: String
    var accountName: String
}

struct AIRiskPayload: Codable {
    var title: String
    var detail: String
    var sourceThread: String
}

struct AIReplyPayload: Codable {
    var sourceThread: String
    var tone: String
    var text: String
}

enum AIEngine {
    static func appleIntelligenceStatus() -> (available: Bool, label: String) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return (true, "Sẵn sàng (chạy 100% trên máy)")
            case .unavailable(let reason):
                return (false, "Chưa sẵn sàng (\(reason)) — cần bật Apple Intelligence / tải model")
            @unknown default:
                return (false, "Không xác định")
            }
        } else {
            return (false, "Cần macOS 26+ để dùng FoundationModels")
        }
        #else
        return (false, "SDK hiện tại không có FoundationModels")
        #endif
    }

    static func checkOllama(endpoint: String) async -> (online: Bool, models: [String]) {
        let base = endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/api/tags") else { return (false, []) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2.5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = json["models"] as? [[String: Any]] else {
            return (false, [])
        }
        let names = arr.compactMap { $0["name"] as? String }
        return (true, names)
    }

    static func generateDigest(
        messages: [CapturedMessage],
        periodLabel: String,
        settings: AISettings,
        allAccountsAllowCloud: Bool,
        accountScopeLabel: String
    ) async -> DigestReport {
        let allLinks = Array(Set(messages.flatMap(\.links))).sorted().prefix(40).map { $0 }
        let accountNames = Array(Set(messages.map(\.accountName))).sorted()

        guard !messages.isEmpty else {
            return DigestReport(
                title: "Bản tin \(periodLabel)",
                generatedAt: Date(),
                periodLabel: periodLabel,
                engineUsed: "Offline",
                redactedForCloud: false,
                messageCount: 0,
                accountNames: accountNames,
                headline: "Chưa có tin nhắn/email mới trong khoảng thời gian này",
                executiveSummary: "Hãy mở nhóm chat hoặc hộp thư Outlook/FPT Chat/Zalo rồi bấm 'Quét & Tóm tắt ngay' để trích xuất tin nhắn vào kho cục bộ.",
                threadSummaries: [],
                actionItems: [],
                risks: [],
                collectedLinks: [],
                suggestedReplies: [],
                rawMarkdown: "### Bản tin \(periodLabel)\nChưa có tin nhắn mới để tóm tắt."
            )
        }

        let transcript = buildTranscript(messages)
        let systemPrompt = makeSystemPrompt()

        // 1) Try local providers first when requested
        var rawJSON: String?
        var engineUsed = "Offline Rule-Based (100% Local)"
        var wasRedacted = false

        let tryAppleLocal = { () async -> String? in
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
                do {
                    let session = LanguageModelSession(instructions: systemPrompt)
                    let resp = try await session.respond(to: "Phân tích và trả về JSON duy nhất cho đoạn dữ liệu sau:\n\n\(String(transcript.prefix(9000)))")
                    return resp.content
                } catch {
                    return nil
                }
            }
            #endif
            return nil
        }

        let tryOllama = { () async -> String? in
            let status = await checkOllama(endpoint: settings.ollamaEndpoint)
            guard status.online else { return nil }
            let model = settings.ollamaModel.isEmpty ? (status.models.first ?? "qwen2.5:7b") : settings.ollamaModel
            return await callOllama(endpoint: settings.ollamaEndpoint, model: model, system: systemPrompt, user: String(transcript.prefix(14000)))
        }

        let tryCloud = { (provider: AIProviderMode) async -> (String?, String) in
            guard allAccountsAllowCloud else {
                DatabaseStore.shared.logCloudAudit(CloudAuditEntry(
                    timestamp: Date(),
                    provider: provider.rawValue,
                    model: "blocked",
                    accountScope: accountScopeLabel,
                    charCount: 0,
                    wasRedacted: false,
                    status: "Chặn: có tài khoản Khóa Local"
                ))
                return (nil, "Blocked")
            }

            let redacted = PrivacyRedactor.redact(transcript, settings: settings)
            let safeText = String(redacted.text.prefix(24000))
            wasRedacted = settings.redactPIIBeforeCloud

            let (result, modelLabel): (String?, String)
            switch provider {
            case .gemini:
                let key = KeychainStore.load(.geminiAPIKey)
                guard !key.isEmpty else { return (nil, "Missing Key") }
                modelLabel = settings.geminiModel
                result = await callGemini(apiKey: key, model: modelLabel, system: systemPrompt, user: safeText)
            case .groq:
                let key = KeychainStore.load(.groqAPIKey)
                guard !key.isEmpty else { return (nil, "Missing Key") }
                modelLabel = settings.groqModel
                result = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: modelLabel, system: systemPrompt, user: safeText)
            case .anthropic:
                let key = KeychainStore.load(.anthropicAPIKey)
                guard !key.isEmpty else { return (nil, "Missing Key") }
                modelLabel = settings.anthropicModel
                result = await callAnthropic(apiKey: key, model: modelLabel, system: systemPrompt, user: safeText)
            case .openAICompat:
                let key = KeychainStore.load(.openAIAPIKey)
                guard !key.isEmpty else { return (nil, "Missing Key") }
                modelLabel = settings.openAIModel
                result = await callOpenAICompat(baseURL: settings.openAIBaseURL, apiKey: key, model: modelLabel, system: systemPrompt, user: safeText)
            default:
                return (nil, "N/A")
            }

            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(
                timestamp: Date(),
                provider: provider.rawValue,
                model: modelLabel,
                accountScope: accountScopeLabel,
                charCount: safeText.count,
                wasRedacted: settings.redactPIIBeforeCloud,
                status: result != nil ? "Thành công (ẩn \(redacted.redactionCount) PII)" : "Lỗi gọi API"
            ))
            return (result, modelLabel)
        }

        switch settings.preferredMode {
        case .localFirst:
            if let r = await tryAppleLocal() {
                rawJSON = r; engineUsed = "Apple Intelligence (Local)"
            } else if let r = await tryOllama() {
                rawJSON = r; engineUsed = "Ollama Local (\(settings.ollamaModel))"
            } else if settings.allowFallbackToCloud && allAccountsAllowCloud {
                for p in [AIProviderMode.gemini, .groq, .anthropic, .openAICompat] {
                    let (res, m) = await tryCloud(p)
                    if let res {
                        rawJSON = res; engineUsed = "\(p.rawValue) (\(m))"; break
                    }
                }
            }
        case .appleLocal:
            if let r = await tryAppleLocal() {
                rawJSON = r; engineUsed = "Apple Intelligence (Local)"
            }
        case .ollama:
            if let r = await tryOllama() {
                rawJSON = r; engineUsed = "Ollama Local (\(settings.ollamaModel))"
            }
        case .gemini, .groq, .anthropic, .openAICompat:
            let (res, m) = await tryCloud(settings.preferredMode)
            if let res {
                rawJSON = res; engineUsed = "\(settings.preferredMode.rawValue) (\(m))"
            }
        case .offlineRule:
            break
        }

        // Parse structured JSON if LLM responded
        if let rawJSON, let payload = parseSummaryJSON(rawJSON) {
            let threadMapCount = Dictionary(grouping: messages, by: { "\($0.accountName)||\($0.threadTitle)" }).mapValues(\.count)
            let threadSummaries = payload.threadSummaries.map { t in
                DigestThreadSummary(
                    accountName: t.accountName,
                    threadTitle: t.threadTitle,
                    tldr: t.tldr,
                    keyPoints: t.keyPoints,
                    needsReply: t.needsReply,
                    messageCount: threadMapCount["\(t.accountName)||\(t.threadTitle)"] ?? 0
                )
            }
            let actions = payload.actionItems.map { a in
                DigestActionItem(
                    title: a.title,
                    owner: a.owner,
                    dueDate: a.dueDate,
                    priority: a.priority,
                    sourceThread: a.sourceThread,
                    accountName: a.accountName
                )
            }
            let risks = payload.risks.map { DigestRiskItem(title: $0.title, detail: $0.detail, sourceThread: $0.sourceThread) }
            let replies = payload.suggestedReplies.map { DigestSuggestedReply(sourceThread: $0.sourceThread, tone: $0.tone, text: $0.text) }

            let report = DigestReport(
                title: "Bản tin \(periodLabel)",
                generatedAt: Date(),
                periodLabel: periodLabel,
                engineUsed: engineUsed,
                redactedForCloud: wasRedacted,
                messageCount: messages.count,
                accountNames: accountNames,
                headline: payload.headline,
                executiveSummary: payload.executiveSummary,
                threadSummaries: threadSummaries,
                actionItems: actions,
                risks: risks,
                collectedLinks: allLinks,
                suggestedReplies: replies,
                rawMarkdown: ""
            )
            return withMarkdown(report)
        }

        // Guaranteed rock-solid local fallback (Zero data leaves device!)
        let offline = buildOfflineReport(
            messages: messages,
            periodLabel: periodLabel,
            accountNames: accountNames,
            allLinks: allLinks,
            note: settings.preferredMode.isCloud && !allAccountsAllowCloud
                ? "Offline Rule-Based (Đã chặn Cloud vì có tài khoản Khóa Local)"
                : "Offline Rule-Based (100% Local)"
        )
        return withMarkdown(offline)
    }

    // MARK: - Helpers
    private static func buildTranscript(_ messages: [CapturedMessage]) -> String {
        let grouped = Dictionary(grouping: messages, by: { "\($0.accountName) :: \($0.threadTitle)" })
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM HH:mm"
        var chunks: [String] = []
        for (key, list) in grouped.sorted(by: { $0.value.count > $1.value.count }) {
            let lines = list.suffix(50).map { m in
                let linkStr = m.links.isEmpty ? "" : " [Links: \(m.links.prefix(3).joined(separator: ", "))]"
                return "[\(fmt.string(from: m.capturedAt))] \(m.isMe ? "Tôi" : m.sender): \(m.content)\(linkStr)"
            }
            chunks.append("### NGUỒN: \(key) (\(list.count) tin)\n" + lines.joined(separator: "\n"))
        }
        return chunks.joined(separator: "\n\n")
    }

    private static func makeSystemPrompt() -> String {
        let today = ISO8601DateFormatter().string(from: Date()).prefix(10)
        return """
        Bạn là trợ lý điều hành cao cấp (giống GODA OPS) chuyên tóm tắt nhanh chat nhóm và email công việc tiếng Việt.
        Hôm nay là \(today).
        Đọc toàn bộ hội thoại / email từ nhiều nguồn (Zalo, FPT Chat, Outlook, Telegram, Messenger...) và trả về DUY NHẤT một đối tượng JSON hợp lệ (không thêm markdown code fence nếu không cần) theo đúng schema:
        {
          "headline": "1 câu tiêu đề tóm gọn tình hình quan trọng nhất",
          "executiveSummary": "2-4 câu tổng quan giúp đọc 30 giây nắm trọn việc cần làm",
          "threadSummaries": [
            {
              "accountName": "Tên tài khoản",
              "threadTitle": "Tên nhóm hoặc tiêu đề mail",
              "tldr": "Tóm tắt 1-2 câu ngắn gọn",
              "keyPoints": ["ý chính 1", "ý chính 2"],
              "needsReply": true
            }
          ],
          "actionItems": [
            {
              "title": "Việc cần xử lý cụ thể",
              "owner": "Tên người phụ trách hoặc Tôi",
              "dueDate": "YYYY-MM-DD hoặc null",
              "priority": "high|medium|low",
              "sourceThread": "Tên nhóm/mail",
              "accountName": "Tên tài khoản"
            }
          ],
          "risks": [
            {
              "title": "Rủi ro / điểm nghẽn / thay đổi gấp",
              "detail": "Mô tả ngắn",
              "sourceThread": "Tên nhóm/mail"
            }
          ],
          "suggestedReplies": [
            {
              "sourceThread": "Tên nhóm cần trả lời nhất",
              "tone": "Ngắn gọn chuyên nghiệp",
              "text": "Nội dung trả lời gợi ý"
            }
          ]
        }
        Chỉ dựa trên dữ liệu thực tế trong hội thoại, không bịa đặt. Viết tiếng Việt rõ ràng, súc tích.
        """
    }

    private static func parseSummaryJSON(_ raw: String) -> AISummaryPayload? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AISummaryPayload.self, from: data)
    }

    // MARK: - Provider HTTP Clients
    private static func callOllama(endpoint: String, model: String, system: String, user: String) async -> String? {
        let base = endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/api/chat") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "format": "json",
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = json["message"] as? [String: Any],
              let content = msg["content"] as? String else { return nil }
        return content
    }

    private static func callGemini(apiKey: String, model: String, system: String, user: String) async -> String? {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": system]]],
            "contents": [["parts": [["text": user]]]],
            "generationConfig": ["responseMimeType": "application/json", "temperature": 0.2],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.first?["text"] as? String else { return nil }
        return text
    }

    private static func callOpenAICompat(baseURL: String, apiKey: String, model: String, system: String, user: String) async -> String? {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = msg["content"] as? String else { return nil }
        return content
    }

    private static func callAnthropic(apiKey: String, model: String, system: String, user: String) async -> String? {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2500,
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]],
              let text = content.first?["text"] as? String else { return nil }
        return text
    }

    // MARK: - Smart Offline Vietnamese Rule-Based Analyzer (Zero External Calls)
    private static func buildOfflineReport(
        messages: [CapturedMessage],
        periodLabel: String,
        accountNames: [String],
        allLinks: [String],
        note: String
    ) -> DigestReport {
        let grouped = Dictionary(grouping: messages, by: { "\($0.accountName)||\($0.threadTitle)" })
        let actionKeywords = ["cần", "nhờ", "giúp", "gửi", "duyệt", "kiểm tra", "check", "update", "cập nhật", "hoàn thành", "làm", "xử lý", "chốt", "deadline", "hạn", "báo giá", "xác nhận", "review", "họp"]
        let riskKeywords = ["gấp", "urgent", "trễ", "chậm", "lỗi", "bug", "hủy", "sai", "thiếu", "phát sinh", "khiếu nại", "chưa duyệt", "overdue"]
        let questionKeywords = ["?", "chưa ạ", "được không", "khi nào", "bao giờ", "xác nhận giúp", "cho em hỏi", "ai phụ trách"]

        var threadSummaries: [DigestThreadSummary] = []
        var actions: [DigestActionItem] = []
        var risks: [DigestRiskItem] = []
        var replies: [DigestSuggestedReply] = []

        for (_, list) in grouped.sorted(by: { $0.value.count > $1.value.count }) {
            guard let first = list.first else { continue }
            let lastNonMe = list.last(where: { !$0.isMe })
            let senders = Array(Set(list.filter { !$0.isMe }.map(\.sender))).prefix(4)
            let hasQuestion = list.suffix(5).contains { m in
                !m.isMe && questionKeywords.contains(where: { m.content.lowercased().contains($0) })
            }
            let keyPoints = list
                .filter { $0.content.count > 12 }
                .suffix(3)
                .map { "\($0.isMe ? "Tôi" : $0.sender): \(String($0.content.prefix(140)))" }

            threadSummaries.append(DigestThreadSummary(
                accountName: first.accountName,
                threadTitle: first.threadTitle,
                tldr: "\(list.count) tin từ \(senders.isEmpty ? "bạn" : senders.joined(separator: ", ")). Mới nhất: \(String((lastNonMe?.content ?? list.last?.content ?? "").prefix(110)))",
                keyPoints: keyPoints,
                needsReply: hasQuestion,
                messageCount: list.count
            ))

            if hasQuestion {
                replies.append(DigestSuggestedReply(
                    sourceThread: first.threadTitle,
                    tone: "Xác nhận nhanh",
                    text: "Dạ em đã nhận được thông tin trong \(first.threadTitle), em kiểm tra và phản hồi ngay ạ."
                ))
            }

            for m in list where !m.isMe {
                let lower = m.content.lowercased()
                if riskKeywords.contains(where: { lower.contains($0) }) {
                    risks.append(DigestRiskItem(
                        title: "Cảnh báo từ \(m.sender)",
                        detail: String(m.content.prefix(180)),
                        sourceThread: m.threadTitle
                    ))
                } else if actionKeywords.contains(where: { lower.contains($0) }) && m.content.count >= 15 {
                    let due = extractSimpleDate(from: m.content)
                    let prio = (lower.contains("gấp") || lower.contains("hôm nay") || lower.contains("urgent")) ? "high" : "medium"
                    actions.append(DigestActionItem(
                        title: String(m.content.prefix(150)),
                        owner: m.sender,
                        dueDate: due,
                        priority: prio,
                        sourceThread: m.threadTitle,
                        accountName: m.accountName
                    ))
                }
            }
        }

        let uniqueActions = Array(actions.prefix(12))
        let uniqueRisks = Array(risks.prefix(6))
        let needReplyCount = threadSummaries.filter(\.needsReply).count
        let headline = "Đã quét \(messages.count) tin từ \(threadSummaries.count) nhóm/hộp thư — \(uniqueActions.count) việc cần để ý, \(needReplyCount) mục cần trả lời"
        let exec = "Phân tích chạy hoàn toàn offline trên máy (không gửi dữ liệu ra ngoài). Bật Apple Intelligence, cài Ollama hoặc nhập API key (Gemini/Groq/Claude) trong Cài đặt › AI & Bảo mật để bản tóm tắt sâu hơn."

        return DigestReport(
            title: "Bản tin \(periodLabel)",
            generatedAt: Date(),
            periodLabel: periodLabel,
            engineUsed: note,
            redactedForCloud: false,
            messageCount: messages.count,
            accountNames: accountNames,
            headline: headline,
            executiveSummary: exec,
            threadSummaries: threadSummaries,
            actionItems: uniqueActions,
            risks: uniqueRisks,
            collectedLinks: allLinks,
            suggestedReplies: Array(replies.prefix(5)),
            rawMarkdown: ""
        )
    }

    private static func extractSimpleDate(from text: String) -> String? {
        let lower = text.lowercased()
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        if lower.contains("hôm nay") { return fmt.string(from: Date()) }
        if lower.contains("ngày mai") || lower.contains("mai ") {
            return fmt.string(from: cal.date(byAdding: .day, value: 1, to: Date()) ?? Date())
        }
        if let regex = try? NSRegularExpression(pattern: #"\b(\d{1,2})/(\d{1,2})(?:/(\d{4}))?\b"#),
           let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let dRange = Range(m.range(at: 1), in: text),
           let moRange = Range(m.range(at: 2), in: text) {
            let y = Range(m.range(at: 3), in: text).map { String(text[$0]) } ?? "\(cal.component(.year, from: Date()))"
            return String(format: "%@-%02d-%02d", y, Int(text[moRange]) ?? 1, Int(text[dRange]) ?? 1)
        }
        return nil
    }

    static func withMarkdown(_ r: DigestReport) -> DigestReport {
        var copy = r
        var lines: [String] = []
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM/yyyy HH:mm"
        lines.append("# \(r.title)")
        lines.append("_Tạo lúc \(fmt.string(from: r.generatedAt)) • Engine: \(r.engineUsed) • \(r.messageCount) tin_")
        lines.append("")
        lines.append("**\(r.headline)**")
        lines.append(r.executiveSummary)
        if !r.actionItems.isEmpty {
            lines.append("\n## Việc cần xử lý")
            for a in r.actionItems {
                let due = a.dueDate.map { " (Hạn: \($0))" } ?? ""
                lines.append("- [ ] **[\(a.accountName) / \(a.sourceThread)]** \(a.title) — _\(a.owner)_\(due)")
            }
        }
        if !r.risks.isEmpty {
            lines.append("\n## Rủi ro / Lưu ý gấp")
            for rk in r.risks {
                lines.append("- ⚠️ **\(rk.title)** (\(rk.sourceThread)): \(rk.detail)")
            }
        }
        if !r.threadSummaries.isEmpty {
            lines.append("\n## Tóm tắt theo nhóm / hộp thư")
            for t in r.threadSummaries {
                let tag = t.needsReply ? " `[Cần trả lời]`" : ""
                lines.append("### \(t.accountName) — \(t.threadTitle)\(tag)")
                lines.append(t.tldr)
                for p in t.keyPoints { lines.append("  - \(p)") }
            }
        }
        if !r.collectedLinks.isEmpty {
            lines.append("\n## Link & file quan trọng")
            for l in r.collectedLinks { lines.append("- \(l)") }
        }
        copy.rawMarkdown = lines.joined(separator: "\n")
        return copy
    }
}
