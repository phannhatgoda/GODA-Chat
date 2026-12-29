import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct AISummaryPayload: Codable {
    var headline: String?
    var executiveSummary: String?
    var threadSummaries: [AIThreadPayload]?
    var actionItems: [AIActionPayload]?
    var risks: [AIRiskPayload]?
    var suggestedReplies: [AIReplyPayload]?
}

struct AIThreadPayload: Codable {
    var accountName: String?
    var threadTitle: String?
    var tldr: String?
    var keyPoints: [String]?
    var needsReply: Bool?
}

struct AIActionPayload: Codable {
    var title: String?
    var owner: String?
    var dueDate: String?
    var priority: String?
    var sourceThread: String?
    var accountName: String?
}

struct AIRiskPayload: Codable {
    var title: String?
    var detail: String?
    var sourceThread: String?
}

struct AIReplyPayload: Codable {
    var sourceThread: String?
    var tone: String?
    var text: String?
}

struct MeetingMinutesAIResult {
    var engineUsed: String
    var markdown: String
    var actionItems: [MeetingActionItem]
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
        req.timeoutInterval = 3
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = json["models"] as? [[String: Any]] else {
            return (false, [])
        }
        let names = arr.compactMap { $0["name"] as? String }
        return (true, names)
    }

    static func defaultModels(for keyType: KeychainKey) -> [String] {
        switch keyType {
        case .geminiAPIKey:
            return ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"]
        case .groqAPIKey:
            return ["llama-3.3-70b-versatile", "llama-3.1-8b-instant", "meta-llama/llama-4-scout-17b-16e-instruct", "qwen/qwen3-32b"]
        case .anthropicAPIKey:
            return ["claude-sonnet-4-5", "claude-opus-4-5", "claude-3-5-haiku-latest"]
        case .openAIAPIKey:
            return ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini"]
        case .deepgramAPIKey:
            return ["nova-3", "nova-2"]
        case .localMCPToken, .godaOpsToken, .licenseKey, .trialStartTimestamp:
            return []
        }
    }

    /// Validates a saved Keychain API key against the provider's live `/models` endpoint
    /// and returns real available model IDs.
    static func testAPIKeyAndListModels(keyType: KeychainKey, openAIBaseURL: String) async -> (ok: Bool, models: [String], message: String) {
        let apiKey = KeychainStore.load(keyType)
        guard !apiKey.isEmpty else {
            return (false, [], "Chưa có API key trong Keychain.")
        }

        switch keyType {
        case .groqAPIKey:
            return await fetchOpenAIStyleModels(baseURL: "https://api.groq.com/openai/v1", apiKey: apiKey, providerLabel: "Groq")
        case .openAIAPIKey:
            return await fetchOpenAIStyleModels(baseURL: openAIBaseURL, apiKey: apiKey, providerLabel: "OpenAI-compat")
        case .geminiAPIKey:
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(apiKey)") else {
                return (false, [], "URL Gemini không hợp lệ.")
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                return (false, [], "Không kết nối được máy chủ Gemini.")
            }
            guard (200...299).contains(http.statusCode) else {
                return (false, [], "Key Gemini không hợp lệ (HTTP \(http.statusCode)).")
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = json["models"] as? [[String: Any]] else {
                return (true, defaultModels(for: keyType), "Key hợp lệ (không đọc được danh sách model).")
            }
            let models = arr.compactMap { item -> String? in
                guard let name = item["name"] as? String else { return nil }
                let methods = (item["supportedGenerationMethods"] as? [String]) ?? []
                guard methods.contains("generateContent") else { return nil }
                let clean = name.replacingOccurrences(of: "models/", with: "")
                return clean.contains("gemini") ? clean : nil
            }.sorted()
            return (true, models.isEmpty ? defaultModels(for: keyType) : models, "Key hợp lệ — đã tải \(models.count) model Gemini.")

        case .anthropicAPIKey:
            guard let url = URL(string: "https://api.anthropic.com/v1/models") else {
                return (false, [], "URL Anthropic không hợp lệ.")
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                return (false, [], "Không kết nối được máy chủ Anthropic.")
            }
            guard (200...299).contains(http.statusCode) else {
                return (false, [], "Key Claude không hợp lệ (HTTP \(http.statusCode)).")
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = json["data"] as? [[String: Any]] else {
                return (true, defaultModels(for: keyType), "Key Claude hợp lệ.")
            }
            let models = arr.compactMap { $0["id"] as? String }.sorted()
            return (true, models.isEmpty ? defaultModels(for: keyType) : models, "Key hợp lệ — đã tải \(models.count) model Claude.")

        case .deepgramAPIKey:
            guard let url = URL(string: "https://api.deepgram.com/v1/projects") else {
                return (false, [], "URL Deepgram không hợp lệ.")
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                return (false, [], "Không kết nối được máy chủ Deepgram.")
            }
            guard (200...299).contains(http.statusCode) else {
                return (false, [], "Key Deepgram không hợp lệ (HTTP \(http.statusCode)).")
            }
            let projCount: Int = {
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let arr = json["projects"] as? [[String: Any]] else { return 0 }
                return arr.count
            }()
            return (true, defaultModels(for: keyType), "Key Deepgram hợp lệ (\(projCount) project) — sẵn sàng tách đa người nói!")

        case .localMCPToken, .godaOpsToken, .licenseKey, .trialStartTimestamp:
            return (true, [], "Đã lưu.")
        }
    }

    private static func fetchOpenAIStyleModels(baseURL: String, apiKey: String, providerLabel: String) async -> (ok: Bool, models: [String], message: String) {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/models") else {
            return (false, [], "Base URL không hợp lệ.")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return (false, [], "Không kết nối được máy chủ \(providerLabel).")
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                return (false, [], "Key \(providerLabel) bị từ chối (HTTP \(http.statusCode)) — kiểm tra lại key.")
            }
            return (false, [], "Lỗi \(providerLabel) (HTTP \(http.statusCode)).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = json["data"] as? [[String: Any]] else {
            return (true, [], "Key \(providerLabel) hợp lệ.")
        }
        // Filter out whisper/tts/embedding-only models so user picks chat/summary models cleanly
        let models = arr.compactMap { item -> String? in
            guard let id = item["id"] as? String else { return nil }
            let low = id.lowercased()
            if low.contains("whisper") || low.contains("tts") || low.contains("embed") || low.contains("guard") || low.contains("moderation") {
                return nil
            }
            return id
        }.sorted()
        return (true, models, "Key \(providerLabel) hợp lệ — đã tải \(models.count) model.")
    }

    /// Clean raw DOM/email noise (CSS blocks, duplicated timestamps, extra whitespace) before AI or offline analysis.
    static func sanitizeText(_ raw: String) -> String {
        var s = raw
        // Strip CSS rules like `.rps_833c p {margin-top:0; margin-bottom:0}`
        if let cssRe = try? NSRegularExpression(pattern: #"\.[A-Za-z0-9_-]+(?:\s+[A-Za-z0-9_>+~:.\-]+)*\s*\{[^}]*\}"#) {
            s = cssRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: " ")
        }
        // Strip stuck timestamp clusters like `07:503107:50ANHN+2`
        if let tsRe = try? NSRegularExpression(pattern: #"\b\d{1,2}:\d{2}\d*\d{1,2}:\d{2}[A-Za-z0-9+]*\b"#) {
            s = tsRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: " ")
        }
        // Normalize spaces
        if let spRe = try? NSRegularExpression(pattern: #"\s+"#) {
            s = spRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: " ")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Deduplicates messages whose sanitized content starts identically (e.g. FPT Chat preview rows repeated).
    private static func cleanAndDedupMessages(_ messages: [CapturedMessage]) -> [CapturedMessage] {
        var seen = Set<String>()
        var result: [CapturedMessage] = []
        for m in messages {
            let cleanContent = sanitizeText(m.content)
            guard cleanContent.count >= 4 else { continue }
            if cleanContent.contains("margin-top:") || cleanContent.contains("font-family:") { continue }
            let key = "\(m.accountID.uuidString)|\(cleanContent.lowercased().prefix(55))"
            if seen.contains(key) { continue }
            seen.insert(key)
            var copy = m
            copy.content = cleanContent
            if copy.sender.count > 42 {
                copy.sender = copy.isMe ? "Tôi" : "Thành viên"
            }
            if copy.threadTitle.lowercased() == "tìm kiếm" || copy.threadTitle.lowercased() == "search" {
                copy.threadTitle = copy.accountName
            }
            result.append(copy)
        }
        return result
    }

    static func generateDigest(
        messages: [CapturedMessage],
        periodLabel: String,
        settings: AISettings,
        allAccountsAllowCloud: Bool,
        accountScopeLabel: String
    ) async -> DigestReport {
        let cleaned = cleanAndDedupMessages(messages)
        let allLinks = Array(Set(cleaned.flatMap(\.links))).sorted().prefix(40).map { $0 }
        let accountNames = Array(Set(cleaned.map(\.accountName))).sorted()

        guard !cleaned.isEmpty else {
            return DigestReport(
                title: "Bản tin \(periodLabel)",
                generatedAt: Date(),
                periodLabel: periodLabel,
                engineUsed: "Offline",
                redactedForCloud: false,
                messageCount: 0,
                accountNames: accountNames,
                headline: "Chưa có tin nhắn/email mới trong khoảng thời gian này",
                executiveSummary: "Hãy đăng nhập và mở một nhóm chat hoặc hộp thư (Zalo, FPT Chat, Outlook, Telegram, Messenger) rồi bấm 'Tóm tắt' để trích xuất dữ liệu mới.",
                threadSummaries: [],
                actionItems: [],
                risks: [],
                collectedLinks: [],
                suggestedReplies: [],
                rawMarkdown: "### Bản tin \(periodLabel)\nChưa có tin nhắn mới để tóm tắt."
            )
        }

        let transcript = buildTranscript(cleaned)
        let systemPrompt = makeDigestSystemPrompt()

        var rawJSON: String?
        var engineUsed = "Offline Rule-Based (100% Local)"
        var fallbackReason: String?
        var wasRedacted = false

        let tryAppleLocal: () async -> String? = {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
                do {
                    let session = LanguageModelSession(instructions: systemPrompt)
                    let resp = try await session.respond(to: "Phân tích và trả về JSON duy nhất cho đoạn dữ liệu sau:\n\n\(String(transcript.prefix(9000)))")
                    return resp.content
                } catch {
                    fallbackReason = "Apple Intelligence lỗi: \(error.localizedDescription)"
                    return nil
                }
            }
            #endif
            return nil
        }

        let tryOllama: () async -> String? = {
            let status = await checkOllama(endpoint: settings.ollamaEndpoint)
            guard status.online else {
                fallbackReason = "Ollama chưa chạy"
                return nil
            }
            let model = settings.ollamaModel.isEmpty ? (status.models.first ?? "qwen2.5:7b") : settings.ollamaModel
            let (text, err) = await callOllama(
                endpoint: settings.ollamaEndpoint,
                model: model,
                system: systemPrompt,
                user: String(transcript.prefix(12000)),
                jsonMode: true
            )
            if let text { return text }
            fallbackReason = err ?? "Ollama không phản hồi"
            return nil
        }

        let tryCloud: (AIProviderMode) async -> (String?, String) = { provider in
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
                fallbackReason = "Đã chặn Cloud vì có tài khoản Khóa Local"
                return (nil, "Blocked")
            }

            let redacted = PrivacyRedactor.redact(transcript, settings: settings)
            let safeText = String(redacted.text.prefix(24000))
            wasRedacted = settings.redactPIIBeforeCloud

            let (result, modelLabel): (String?, String)
            switch provider {
            case .gemini:
                let key = KeychainStore.load(.geminiAPIKey)
                guard !key.isEmpty else { fallbackReason = "Chưa nhập Gemini API key"; return (nil, "Missing Key") }
                modelLabel = settings.geminiModel
                result = await callGemini(apiKey: key, model: modelLabel, system: systemPrompt, user: safeText)
            case .groq:
                let key = KeychainStore.load(.groqAPIKey)
                guard !key.isEmpty else { fallbackReason = "Chưa nhập Groq API key"; return (nil, "Missing Key") }
                modelLabel = settings.groqModel
                result = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: modelLabel, system: systemPrompt, user: safeText)
            case .anthropic:
                let key = KeychainStore.load(.anthropicAPIKey)
                guard !key.isEmpty else { fallbackReason = "Chưa nhập Claude API key"; return (nil, "Missing Key") }
                modelLabel = settings.anthropicModel
                result = await callAnthropic(apiKey: key, model: modelLabel, system: systemPrompt, user: safeText)
            case .openAICompat:
                let key = KeychainStore.load(.openAIAPIKey)
                guard !key.isEmpty else { fallbackReason = "Chưa nhập OpenAI API key"; return (nil, "Missing Key") }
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
            if result == nil { fallbackReason = "Lỗi gọi \(provider.rawValue)" }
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

        if let rawJSON {
            if let payload = parseSummaryJSON(rawJSON) {
                let threadMapCount = Dictionary(grouping: cleaned, by: { "\($0.accountName)||\($0.threadTitle)" }).mapValues(\.count)
                let threadSummaries = (payload.threadSummaries ?? []).compactMap { t -> DigestThreadSummary? in
                    guard let title = t.threadTitle ?? t.accountName, !title.isEmpty else { return nil }
                    return DigestThreadSummary(
                        accountName: t.accountName ?? (accountNames.first ?? "Chat"),
                        threadTitle: title,
                        tldr: t.tldr ?? "",
                        keyPoints: t.keyPoints ?? [],
                        needsReply: t.needsReply ?? false,
                        messageCount: threadMapCount["\(t.accountName ?? "")||\(title)"] ?? 0
                    )
                }
                let actions = (payload.actionItems ?? []).compactMap { a -> DigestActionItem? in
                    guard let title = a.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
                    let validDue = validateDueDate(a.dueDate)
                    return DigestActionItem(
                        title: title,
                        owner: a.owner ?? "Tôi",
                        dueDate: validDue,
                        priority: (a.priority ?? "medium").lowercased(),
                        sourceThread: a.sourceThread ?? "Chat",
                        accountName: a.accountName ?? (accountNames.first ?? "Chat")
                    )
                }
                let risks = (payload.risks ?? []).compactMap { rk -> DigestRiskItem? in
                    guard let t = rk.title, !t.isEmpty else { return nil }
                    return DigestRiskItem(title: t, detail: rk.detail ?? "", sourceThread: rk.sourceThread ?? "Chat")
                }
                let replies = (payload.suggestedReplies ?? []).compactMap { rp -> DigestSuggestedReply? in
                    guard let txt = rp.text, !txt.isEmpty else { return nil }
                    return DigestSuggestedReply(sourceThread: rp.sourceThread ?? "Chat", tone: rp.tone ?? "Chuyên nghiệp", text: txt)
                }

                let report = DigestReport(
                    title: "Bản tin \(periodLabel)",
                    generatedAt: Date(),
                    periodLabel: periodLabel,
                    engineUsed: engineUsed,
                    redactedForCloud: wasRedacted,
                    messageCount: cleaned.count,
                    accountNames: accountNames,
                    headline: (payload.headline?.isEmpty == false) ? payload.headline! : "Tóm tắt \(cleaned.count) tin từ \(accountNames.joined(separator: ", "))",
                    executiveSummary: payload.executiveSummary ?? "",
                    threadSummaries: threadSummaries,
                    actionItems: actions,
                    risks: risks,
                    collectedLinks: allLinks,
                    suggestedReplies: replies,
                    rawMarkdown: ""
                )
                return withMarkdown(report)
            } else {
                fallbackReason = "AI trả về JSON không đúng cấu trúc"
            }
        }

        let note = fallbackReason != nil
            ? "Offline Rule-Based (\(fallbackReason!))"
            : "Offline Rule-Based (100% Local)"
        return withMarkdown(buildOfflineReport(messages: cleaned, periodLabel: periodLabel, accountNames: accountNames, allLinks: allLinks, note: note))
    }

    // MARK: - Package B: Ask GODA (Local RAG) & Smart Triage Classifier

    enum RAGSourceKind: String, Equatable {
        case message = "Tin nhắn / Email"
        case meeting = "Biên bản họp"
    }

    struct RAGCitation: Identifiable, Equatable {
        let id: String
        let kind: RAGSourceKind
        let title: String
        let subtitle: String
        let snippet: String
        let score: Int
        let accountID: UUID?
        let threadTitle: String?
        let meetingID: UUID?
        let timestamp: Date
    }

    struct RAGAnswerResult: Equatable {
        let answer: String
        let citations: [RAGCitation]
        let engineUsed: String
    }

    static func classifyNeedsReply(content: String, title: String = "", isMe: Bool = false) -> (needsReply: Bool, reason: String) {
        if isMe { return (false, "Tin bạn đã gửi") }
        let norm = DatabaseStore.normalizeForSearch("\(title) \(content)")
        guard !norm.isEmpty else { return (false, "Trống") }

        let fyiNoise = [
            "auto-reply", "no-reply", "noreply", "ban tin", "inform (closed)", "ticket closed",
            "da hoan thanh", "da dong", "reward notification", "newsletter", "thong bao tu dong",
            "approved", "finished"
        ]
        if fyiNoise.contains(where: { norm.contains($0) }) && !norm.contains("?") {
            return (false, "Thông báo / CC")
        }

        if content.contains("?") {
            return (true, "Có câu hỏi")
        }
        let urgentMarkers: [(String, String)] = [
            ("gap", "Gấp"),
            ("khan", "Khẩn"),
            ("deadline", "Deadline"),
            ("bao gia", "Báo giá"),
            ("duyet", "Cần duyệt"),
            ("xac nhan", "Cần xác nhận"),
            ("check giup", "Nhờ kiểm tra"),
            ("kiem tra giup", "Nhờ kiểm tra"),
            ("gui giup", "Nhờ gửi file"),
            ("gui lai", "Nhờ gửi lại"),
            ("cho phan hoi", "Chờ phản hồi"),
            ("khi nao", "Hỏi tiến độ"),
            ("xong chua", "Hỏi tiến độ"),
        ]
        for (needle, label) in urgentMarkers where norm.contains(needle) {
            return (true, label)
        }
        return (false, "Chỉ để biết")
    }

    static func retrieveRelevantContext(
        query: String,
        messages: [CapturedMessage],
        meetings: [MeetingRecord],
        maxItems: Int = 8
    ) -> [RAGCitation] {
        let normQuery = DatabaseStore.normalizeForSearch(query)
        let stopWords: Set<String> = [
            "la", "gi", "co", "khong", "cho", "cua", "va", "voi", "cac", "nhung", "mot",
            "trong", "den", "tu", "da", "se", "dang", "duoc", "bi", "tai", "ve", "nao",
            "ai", "sao", "nhu", "the", "hay", "hoac", "nay", "kia", "do", "minh", "toi", "em", "anh", "chi",
            "what", "when", "where", "who", "how", "is", "are", "the", "and", "for", "with"
        ]
        let tokens = normQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        let searchTerms = tokens.isEmpty ? [normQuery].filter { $0.count >= 2 } : tokens

        var ranked: [RAGCitation] = []
        let now = Date()

        for msg in messages {
            let hay = DatabaseStore.normalizeForSearch("\(msg.accountName) \(msg.threadTitle) \(msg.sender) \(msg.content)")
            var score = 0
            if !normQuery.isEmpty && hay.contains(normQuery) { score += 8 }
            for tok in searchTerms where hay.contains(tok) { score += 3 }
            guard score > 0 else { continue }
            let daysOld = max(0, now.timeIntervalSince(msg.capturedAt) / 86_400)
            if daysOld <= 2 { score += 2 } else if daysOld <= 7 { score += 1 }
            ranked.append(RAGCitation(
                id: "msg:\(msg.id)",
                kind: .message,
                title: "\(msg.accountName) • \(msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle)",
                subtitle: msg.sender,
                snippet: String(msg.content.replacingOccurrences(of: "\n", with: " ").prefix(260)),
                score: score,
                accountID: msg.accountID,
                threadTitle: msg.threadTitle.isEmpty ? msg.sender : msg.threadTitle,
                meetingID: nil,
                timestamp: msg.capturedAt
            ))
        }

        for m in meetings {
            let body = [m.userNotes, m.minutesMarkdown, m.transcript].joined(separator: "\n")
            let hay = DatabaseStore.normalizeForSearch("\(m.title) \(m.attendees) \(body)")
            var score = 0
            if !normQuery.isEmpty && hay.contains(normQuery) { score += 9 }
            for tok in searchTerms where hay.contains(tok) { score += 3 }
            guard score > 0 else { continue }
            let daysOld = max(0, now.timeIntervalSince(m.updatedAt) / 86_400)
            if daysOld <= 2 { score += 2 } else if daysOld <= 7 { score += 1 }
            // Boost slightly when query matches the user's prioritized Hybrid Notes
            if !m.userNotes.isEmpty {
                let noteNorm = DatabaseStore.normalizeForSearch(m.userNotes)
                if searchTerms.contains(where: { noteNorm.contains($0) }) { score += 1 }
            }
            let snippetSource = !m.minutesMarkdown.isEmpty ? m.minutesMarkdown : (!m.userNotes.isEmpty ? m.userNotes : m.transcript)
            ranked.append(RAGCitation(
                id: "mtg:\(m.id.uuidString)",
                kind: .meeting,
                title: m.title,
                subtitle: m.attendees.isEmpty ? m.template.rawValue : m.attendees,
                snippet: String(snippetSource.replacingOccurrences(of: "\n", with: " ").prefix(280)),
                score: score,
                accountID: nil,
                threadTitle: nil,
                meetingID: m.id,
                timestamp: m.updatedAt
            ))
        }

        return ranked.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.timestamp > $1.timestamp
        }.prefix(maxItems).map { $0 }
    }

    static func answerQuestionWithRAG(
        question: String,
        settings: AISettings,
        allowCloud: Bool
    ) async -> RAGAnswerResult {
        let messages = DatabaseStore.shared.fetchRecentMessages(limit: 500)
        let meetings = DatabaseStore.shared.fetchMeetings(limit: 60)
        let citations = retrieveRelevantContext(query: question, messages: messages, meetings: meetings, maxItems: 10)

        guard !citations.isEmpty else {
            return RAGAnswerResult(
                answer: "Mình chưa tìm thấy tin nhắn, email hay biên bản họp nào trên máy khớp với câu hỏi này. Hãy thử từ khóa ngắn hơn hoặc cuộn/quét thêm tin nhắn trong tài khoản.",
                citations: [],
                engineUsed: "Local RAG"
            )
        }

        let df = DateFormatter()
        df.dateFormat = "dd/MM HH:mm"
        let contextBlock = citations.enumerated().map { idx, c in
            "[\(idx + 1)] (\(c.kind.rawValue) • \(df.string(from: c.timestamp))) \(c.title) — \(c.snippet)"
        }.joined(separator: "\n")

        let systemPrompt = """
        Bạn là trợ lý điều hành cá nhân **Ask GODA**.
        CHỈ trả lời dựa trên các trích dẫn nguồn dưới đây (không bịa đặt ngoài dữ liệu).
        Trả lời bằng tiếng Việt ngắn gọn, rõ ràng, gạch đầu dòng nếu có nhiều việc/người, và ghi số nguồn `[1]`, `[2]` ở cuối ý liên quan.
        """
        let userPrompt = "Câu hỏi: \(question)\n\nDữ liệu trích xuất trên máy:\n\(contextBlock)"

        // Local-first (Ollama)
        let ollamaStatus = await checkOllama(endpoint: settings.ollamaEndpoint)
        if ollamaStatus.online {
            let model = settings.ollamaModel.isEmpty ? (ollamaStatus.models.first ?? "qwen2.5:7b") : settings.ollamaModel
            let (txt, _) = await callOllama(endpoint: settings.ollamaEndpoint, model: model, system: systemPrompt, user: userPrompt, jsonMode: false)
            if let txt, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return RAGAnswerResult(answer: txt, citations: citations, engineUsed: "Ollama Local (\(model))")
            }
        }

        // Optional Cloud API (only when explicitly allowed!)
        if allowCloud {
            let safeUser = PrivacyRedactor.redact(userPrompt, settings: settings).text
            let groqKey = KeychainStore.load(.groqAPIKey)
            if !groqKey.isEmpty, let txt = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: groqKey, model: settings.groqModel, system: systemPrompt, user: safeUser) {
                DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: "Ask GODA (RAG)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                return RAGAnswerResult(answer: txt, citations: citations, engineUsed: "Groq (\(settings.groqModel))")
            }
            let gemKey = KeychainStore.load(.geminiAPIKey)
            if !gemKey.isEmpty, let txt = await callGemini(apiKey: gemKey, model: settings.geminiModel, system: systemPrompt, user: safeUser) {
                DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Gemini", model: settings.geminiModel, accountScope: "Ask GODA (RAG)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                return RAGAnswerResult(answer: txt, citations: citations, engineUsed: "Gemini (\(settings.geminiModel))")
            }
        }

        // Clean Offline fallback listing top matched snippets
        let summaryLines = citations.prefix(5).enumerated().map { idx, c in
            "• **[\(idx + 1)] \(c.title):** \(c.snippet)"
        }.joined(separator: "\n")
        return RAGAnswerResult(
            answer: "Mình đã lọc được **\(citations.count) nguồn liên quan** ngay trên máy (chưa bật Ollama/Cloud để tổng hợp thành đoạn văn):\n\n\(summaryLines)",
            citations: citations,
            engineUsed: "Offline Local Search"
        )
    }

    static func extractUserToneSamples(from messages: [CapturedMessage], limit: Int = 5) -> [String] {
        messages
            .filter { $0.isMe }
            .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 10 && $0.count <= 220 }
            .prefix(limit)
            .map { $0 }
    }

    static func draftFollowUpInUserTone(
        topic: String,
        recipientName: String,
        lastContext: String,
        settings: AISettings,
        allowCloud: Bool
    ) async -> (draft: String, engineUsed: String) {
        let recent = DatabaseStore.shared.fetchRecentMessages(limit: 200)
        let samples = extractUserToneSamples(from: recent, limit: 5)
        let toneHint = samples.isEmpty
            ? "Giọng điệu: lịch sự, ngắn gọn, chuyên nghiệp, tiếng Việt tự nhiên."
            : "Học cách xưng hô & độ ngắn gọn tự nhiên từ các tin người dùng đã gửi gần đây:\n- " + samples.joined(separator: "\n- ")

        let systemPrompt = """
        Bạn là trợ lý soạn tin nhắn follow-up ngắn gọn thay người dùng (chỉ trả về DUY NHẤT nội dung tin nhắn sẵn sàng gửi, không giải thích).
        \(toneHint)
        """
        let userPrompt = "Người nhận/nhóm: \(recipientName)\nChủ đề: \(topic)\nBối cảnh gần nhất: \(String(lastContext.prefix(400)))"

        let ollamaStatus = await checkOllama(endpoint: settings.ollamaEndpoint)
        if ollamaStatus.online {
            let model = settings.ollamaModel.isEmpty ? (ollamaStatus.models.first ?? "qwen2.5:7b") : settings.ollamaModel
            let (txt, _) = await callOllama(endpoint: settings.ollamaEndpoint, model: model, system: systemPrompt, user: userPrompt, jsonMode: false)
            if let txt, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (txt.trimmingCharacters(in: .whitespacesAndNewlines), "Ollama Local (\(model))")
            }
        }
        if allowCloud {
            let safeUser = PrivacyRedactor.redact(userPrompt, settings: settings).text
            let groqKey = KeychainStore.load(.groqAPIKey)
            if !groqKey.isEmpty, let txt = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: groqKey, model: settings.groqModel, system: systemPrompt, user: safeUser) {
                DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: "Soạn nháp Follow-up", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                return (txt.trimmingCharacters(in: .whitespacesAndNewlines), "Groq (\(settings.groqModel))")
            }
        }
        let target = recipientName.isEmpty ? "mình" : recipientName
        return ("Chào \(target), mình nhắn hỏi thăm nhanh tiến độ phần \"\(topic)\" nhé. Khi nào thuận tiện cập nhật giúp mình với ạ!", "Mẫu nhanh Offline")
    }

    // MARK: - AI Auto-Identify Speakers from Meeting Context (Host Introductions / Self-Intros)

    struct SpeakerNameSuggestion: Equatable {
        let speakerLabel: String
        let suggestedName: String
        let confidence: String // "high" | "medium" | "low"
        let evidence: String
    }

    static func parseSpeakerSuggestionsJSON(_ raw: String, allowedLabels: Set<String>) -> [SpeakerNameSuggestion] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            if lines.count >= 3 {
                cleaned = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        struct RawItem: Decodable {
            let label: String?
            let speaker: String?
            let name: String?
            let suggestedName: String?
            let confidence: String?
            let evidence: String?
            let reason: String?
        }
        struct Wrapper: Decodable {
            let suggestions: [RawItem]?
        }

        let lowerToOriginal = Dictionary(uniqueKeysWithValues: allowedLabels.map { ($0.lowercased(), $0) })
        let items: [RawItem]
        if let startObj = cleaned.firstIndex(of: "{"),
           let endObj = cleaned.lastIndex(of: "}"),
           startObj < endObj,
           let data = String(cleaned[startObj...endObj]).data(using: .utf8),
           let wrapped = try? JSONDecoder().decode(Wrapper.self, from: data),
           let list = wrapped.suggestions {
            items = list
        } else if let startArr = cleaned.firstIndex(of: "["),
                  let endArr = cleaned.lastIndex(of: "]"),
                  startArr < endArr,
                  let data = String(cleaned[startArr...endArr]).data(using: .utf8),
                  let list = try? JSONDecoder().decode([RawItem].self, from: data) {
            items = list
        } else {
            return []
        }

        let invalidNames: Set<String> = [
            "unknown", "n/a", "none", "null", "không rõ", "chưa rõ", "chưa biết", "người nói"
        ]
        var seen: Set<String> = []
        var out: [SpeakerNameSuggestion] = []
        for it in items {
            let rawLabel = (it.label ?? it.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let matchedLabel = lowerToOriginal[rawLabel.lowercased()], !seen.contains(matchedLabel) else { continue }
            let rawName = (it.name ?? it.suggestedName ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
            guard rawName.count >= 2 && rawName.count <= 48 else { continue }
            let nameLower = rawName.lowercased()
            if nameLower == matchedLabel.lowercased() || invalidNames.contains(nameLower) || nameLower.hasPrefix("speaker ") {
                continue
            }
            let confRaw = (it.confidence ?? "medium").lowercased()
            let conf: String
            if confRaw.contains("high") || confRaw.contains("cao") { conf = "high" }
            else if confRaw.contains("low") || confRaw.contains("thấp") { conf = "low" }
            else { conf = "medium" }
            let ev = (it.evidence ?? it.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            seen.insert(matchedLabel)
            out.append(SpeakerNameSuggestion(speakerLabel: matchedLabel, suggestedName: rawName, confidence: conf, evidence: String(ev.prefix(120))))
        }
        return out
    }

    /// Zero-latency offline heuristic for clear Vietnamese/English self-intros and direct host handoffs.
    static func inferSpeakerNamesOffline(from transcript: String, allowedLabels: [String]) -> [SpeakerNameSuggestion] {
        struct Turn { let ts: String; let speaker: String; let text: String }
        var turns: [Turn] = []
        for line in transcript.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { continue }
            let ts = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard let colon = rest.firstIndex(of: ":") else { continue }
            let spk = String(rest[..<colon]).trimmingCharacters(in: .whitespaces)
            let body = String(rest[rest.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !spk.isEmpty && !body.isEmpty { turns.append(Turn(ts: ts, speaker: spk, text: body)) }
        }
        let allowedSet = Set(allowedLabels)
        var found: [String: SpeakerNameSuggestion] = [:]

        // Keep trigger words case-insensitive (?i:...) while requiring CAPITALIZED proper names ([\p{Lu}][\p{Ll}]*)
        // so Vietnamese trailing lowercase words like "bên thiết", "nói trước", "báo cáo" are NEVER captured!
        let selfIntroRegex = try? NSRegularExpression(
            pattern: #"\b(?i:mình|em|tôi|anh|chị|i'm|i am|my name is)\s+(?i:là|tên|tên là)\s+((?:\p{Lu}\p{Ll}+)(?:\s+\p{Lu}\p{Ll}+){0,2})\b"#
        )
        let hostHandoffRegex = try? NSRegularExpression(
            pattern: #"\b(?i:mời|xin mời|nhờ|chuyển sang|đến lượt|tiếp theo là)\s+((?:(?i:anh|chị|bạn|em|sếp)\s+)?\p{Lu}\p{Ll}+(?:\s+\p{Lu}\p{Ll}+){0,2})\b"#
        )
        let stopWords: Set<String> = [
            "anh", "chị", "bạn", "em", "sếp", "bên", "nói", "xem", "báo", "cáo", "phát", "biểu",
            "trình", "bày", "chia", "sẻ", "đọc", "chúng", "tôi", "mình", "nhóm", "mọi", "người", "trước", "đi"
        ]

        // 1) Explicit self-introductions (high confidence)
        for t in turns where allowedSet.contains(t.speaker) && found[t.speaker] == nil {
            guard let re = selfIntroRegex else { break }
            let ns = t.text as NSString
            if let m = re.firstMatch(in: t.text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 {
                let candidate = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let firstWord = candidate.components(separatedBy: " ").first?.lowercased() ?? ""
                if candidate.count >= 2 && !stopWords.contains(firstWord) {
                    found[t.speaker] = SpeakerNameSuggestion(
                        speakerLabel: t.speaker,
                        suggestedName: candidate,
                        confidence: "high",
                        evidence: "\(t.ts) — \"\(String(t.text.prefix(65)))\""
                    )
                }
            }
        }

        // 2) Host handoff -> next DIFFERENT speaker (medium confidence)
        for i in 0..<max(0, turns.count - 1) {
            let cur = turns[i]
            let nxt = turns[i + 1]
            guard nxt.speaker != cur.speaker, allowedSet.contains(nxt.speaker), found[nxt.speaker] == nil else { continue }
            guard let re = hostHandoffRegex else { break }
            let ns = cur.text as NSString
            if let m = re.firstMatch(in: cur.text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 {
                var words = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .whitespaces)
                while let last = words.last, stopWords.contains(last.lowercased()) { words.removeLast() }
                // Require at least one real capitalized name token (not just an honorific like "bạn"/"anh")
                let realNameTokens = words.filter { !stopWords.contains($0.lowercased()) }
                let candidate = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count >= 2 && !realNameTokens.isEmpty {
                    found[nxt.speaker] = SpeakerNameSuggestion(
                        speakerLabel: nxt.speaker,
                        suggestedName: candidate,
                        confidence: "medium",
                        evidence: "Sau \(cur.speaker) (\(cur.ts)): \"\(String(cur.text.prefix(55)))\""
                    )
                }
            }
        }

        return allowedLabels.compactMap { found[$0] }
    }

    static func suggestSpeakerNames(
        meeting: MeetingRecord,
        speakerLabels: [String],
        settings: AISettings
    ) async -> (suggestions: [SpeakerNameSuggestion], engineUsed: String, note: String?) {
        let cleanLabels = speakerLabels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanLabels.isEmpty, !meeting.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ([], "Offline", "Chưa có lời thoại để phân tích.")
        }

        let transcript = sanitizeText(meeting.transcript)
        let excerpt: String
        if transcript.count <= 15_000 {
            excerpt = transcript
        } else {
            excerpt = String(transcript.prefix(11_500)) + "\n...\n" + String(transcript.suffix(3_000))
        }
        let glossaryTerms = MeetingRecorder.parseGlossaryTerms(settings.godaMitGlossary)
        let glossaryHint = glossaryTerms.isEmpty ? "" : "\nDanh sách tên riêng / nhân sự gợi ý (giữ đúng chính tả): \(glossaryTerms.joined(separator: ", "))."
        let attSnippet = MeetingAttachmentManager.buildAIContextBlock(for: meeting.attachments, maxTotalChars: 2500)
        let attUserPrefix = attSnippet.isEmpty ? "" : "Tài liệu/Slide đính kèm (có thể chứa tên nhân sự / người trình bày):\n\(attSnippet)\n\n"

        let systemPrompt = """
        Bạn là chuyên gia phân tích transcript cuộc họp tiếng Việt.
        Nhiệm vụ: dựa vào lời giới thiệu đầu cuộc họp, cách tự xưng ("em Minh", "mình là Dương"), hoặc khi host mời ai nói ("mời chị Dương báo cáo" -> lượt người nói ngay sau đó trả lời), hãy suy đoán TÊN THẬT cho từng nhãn người nói dưới đây:
        \(cleanLabels.joined(separator: ", "))\(glossaryHint)

        Quy tắc chặt chẽ:
        - CHỈ đoán khi có bằng chứng rõ trong transcript (có thể đối chiếu tên chính tả từ slide/tài liệu đính kèm). Nếu không chắc, BỎ QUA nhãn đó (KHÔNG bịa tên).
        - Không gán cùng một tên cho 2 nhãn khác nhau trừ khi thực sự rõ ràng.
        - Trả về DUY NHẤT JSON hợp lệ:
        {"suggestions":[{"label":"Speaker 1","name":"Anh Nhật","confidence":"high|medium|low","evidence":"00:12 - câu trích ngắn làm bằng chứng"}]}
        """
        let userPrompt = "\(attUserPrefix)Transcript:\n\(excerpt)"

        var rawText: String?
        var engineUsed = ""
        var reason: String?

        let tryOllama: () async -> String? = {
            let status = await checkOllama(endpoint: settings.ollamaEndpoint)
            guard status.online else { reason = "Ollama chưa chạy"; return nil }
            let model = settings.ollamaModel.isEmpty ? (status.models.first ?? "qwen2.5:7b") : settings.ollamaModel
            let (txt, err) = await callOllama(endpoint: settings.ollamaEndpoint, model: model, system: systemPrompt, user: userPrompt, jsonMode: true)
            if txt == nil { reason = err ?? "Ollama lỗi" }
            return txt
        }

        let tryCloudList: ([AIProviderMode]) async -> Void = { order in
            guard meeting.allowCloudAI else {
                reason = "Bật 'Cloud OK' để dùng \(meeting.aiMode.rawValue) đoán tên"
                return
            }
            let safeUser = PrivacyRedactor.redact(userPrompt, settings: settings).text
            for p in order {
                switch p {
                case .gemini:
                    let key = KeychainStore.load(.geminiAPIKey)
                    guard !key.isEmpty else { continue }
                    if let txt = await callGemini(apiKey: key, model: settings.geminiModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "Gemini (\(settings.geminiModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Gemini", model: settings.geminiModel, accountScope: "GODA MiT Đoán tên", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    }
                case .groq:
                    let key = KeychainStore.load(.groqAPIKey)
                    guard !key.isEmpty else { continue }
                    if let txt = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: settings.groqModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "Groq (\(settings.groqModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: "GODA MiT Đoán tên", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    }
                case .anthropic:
                    let key = KeychainStore.load(.anthropicAPIKey)
                    guard !key.isEmpty else { continue }
                    if let txt = await callAnthropic(apiKey: key, model: settings.anthropicModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "Claude (\(settings.anthropicModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Claude", model: settings.anthropicModel, accountScope: "GODA MiT Đoán tên", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    }
                case .openAICompat:
                    let key = KeychainStore.load(.openAIAPIKey)
                    guard !key.isEmpty else { continue }
                    if let txt = await callOpenAICompat(baseURL: settings.openAIBaseURL, apiKey: key, model: settings.openAIModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "OpenAI (\(settings.openAIModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "OpenAI-compat", model: settings.openAIModel, accountScope: "GODA MiT Đoán tên", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    }
                default: break
                }
                if rawText != nil { break }
            }
        }

        switch meeting.aiMode {
        case .localFirst:
            if let r = await tryOllama() {
                rawText = r; engineUsed = "Ollama Local (\(settings.ollamaModel))"
            } else if meeting.allowCloudAI && settings.allowFallbackToCloud {
                await tryCloudList([.groq, .gemini, .anthropic, .openAICompat])
            }
        case .ollama, .appleLocal:
            if let r = await tryOllama() {
                rawText = r; engineUsed = "Ollama Local (\(settings.ollamaModel))"
            }
        case .gemini, .groq, .anthropic, .openAICompat:
            await tryCloudList([meeting.aiMode])
        case .offlineRule:
            break
        }

        let allowedSet = Set(cleanLabels)
        if let raw = rawText {
            let parsed = parseSpeakerSuggestionsJSON(raw, allowedLabels: allowedSet)
            if !parsed.isEmpty {
                return (parsed, engineUsed, nil)
            }
        }

        let offline = inferSpeakerNamesOffline(from: transcript, allowedLabels: cleanLabels)
        let note = reason ?? (offline.isEmpty ? "Chưa thấy đoạn giới thiệu rõ tên trong transcript." : "Đã dùng phân tích nhanh Offline.")
        return (offline, offline.isEmpty ? (engineUsed.isEmpty ? "Offline" : engineUsed) : "Offline Heuristic", note)
    }

    // MARK: - AI Meeting Minutes Generator (GODA MiT)
    /// Splits very long meeting transcripts (e.g., 1-3h calls > 22,000 chars) cleanly on newline boundaries
    /// for 2-stage Map-Reduce summarization so NO topic in the middle or end of a 3-hour meeting is ever truncated!
    static func splitTranscriptForMapReduce(_ text: String, maxChunkChars: Int = 15_000) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxChunkChars, maxChunkChars >= 1000 else {
            return trimmed.isEmpty ? [] : [trimmed]
        }
        var chunks: [String] = []
        var current = ""
        for line in trimmed.components(separatedBy: .newlines) {
            if !current.isEmpty && (current.count + line.count + 1) > maxChunkChars {
                chunks.append(current)
                current = line
            } else {
                current = current.isEmpty ? line : (current + "\n" + line)
            }
            // Handle single ultra-long paragraph without newlines
            while current.count > maxChunkChars {
                let idx = current.index(current.startIndex, offsetBy: maxChunkChars)
                chunks.append(String(current[..<idx]))
                current = String(current[idx...])
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private static func condenseLongTranscriptIfNeeded(
        _ cleanTranscript: String,
        meeting: MeetingRecord,
        settings: AISettings
    ) async -> String {
        guard cleanTranscript.count > 22_000 else { return cleanTranscript }
        let chunks = splitTranscriptForMapReduce(cleanTranscript, maxChunkChars: 15_000)
        guard chunks.count >= 2 else { return cleanTranscript }

        let mapSystem = """
        Bạn là thư ký cuộc họp GODA MiT. Đây là MỘT PHẦN của cuộc họp dài ("\(meeting.title)").
        Hãy tóm lược chi tiết phần này bằng gạch đầu dòng tiếng Việt, GIỮ NGUYÊN MỌI con số, KPI, tên người, quyết định đã chốt, đầu việc phân công (ai làm gì, hạn nào) và rủi ro được nêu. Không bịa thêm thông tin.
        """
        var condensedParts: [String] = []
        for (i, chunk) in chunks.prefix(12).enumerated() {
            let chunkUser = "Phần \(i + 1)/\(min(chunks.count, 12)) của transcript:\n\(chunk)"
            var partSummary: String? = nil

            if meeting.allowCloudAI {
                let safeUser = PrivacyRedactor.redact(chunkUser, settings: settings).text
                let cloudOrder: [AIProviderMode] = {
                    switch meeting.aiMode {
                    case .groq: return [.groq, .gemini, .openAICompat, .anthropic]
                    case .gemini: return [.gemini, .groq, .openAICompat, .anthropic]
                    case .anthropic: return [.anthropic, .gemini, .groq, .openAICompat]
                    case .openAICompat: return [.openAICompat, .groq, .gemini, .anthropic]
                    default: return [.gemini, .groq, .openAICompat, .anthropic]
                    }
                }()
                for p in cloudOrder {
                    if let res = await callCloudProviderPublic(
                        provider: p,
                        settings: settings,
                        system: mapSystem,
                        user: safeUser,
                        auditScope: "GODA MiT Map-Reduce (\(i + 1)/\(chunks.count)): \(meeting.title)"
                    ) {
                        partSummary = res.text
                        break
                    }
                }
            }
            if partSummary == nil {
                let (ollamaTxt, _) = await callOllamaPublic(
                    endpoint: settings.ollamaEndpoint,
                    model: settings.ollamaModel,
                    system: mapSystem,
                    user: chunkUser,
                    jsonMode: false
                )
                partSummary = ollamaTxt
            }
            let body = (partSummary?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? String(chunk.prefix(2200))
            condensedParts.append("### Phần \(i + 1)/\(min(chunks.count, 12))\n\(body)")
        }
        let merged = condensedParts.joined(separator: "\n\n")
        return merged.isEmpty ? String(cleanTranscript.prefix(20000)) : String(merged.prefix(24000))
    }

    static func generateMeetingMinutes(
        meeting: MeetingRecord,
        settings: AISettings
    ) async -> MeetingMinutesAIResult {
        let selectedMode = meeting.aiMode
        let cleanTranscript = sanitizeText(meeting.transcript)
        let effectiveTranscript = await condenseLongTranscriptIfNeeded(cleanTranscript, meeting: meeting, settings: settings)
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "dd/MM/yyyy HH:mm"
        let isoFmt = DateFormatter()
        isoFmt.dateFormat = "yyyy-MM-dd"
        let isoMeetingDate = isoFmt.string(from: meeting.meetingDate)
        let attachmentNames = meeting.attachments.map { "[\($0.kind.rawValue)] \($0.name)" }
        let attachmentHeaderLine = attachmentNames.isEmpty ? "" : "\n- **Tài liệu / Link đính kèm:** \(attachmentNames.joined(separator: "; "))"
        let headerMeta = """
        - **Tiêu đề:** \(meeting.title)
        - **Thời gian:** \(dateFmt.string(from: meeting.meetingDate))
        - **Địa điểm / Kênh:** \(meeting.location)
        - **Người tham dự:** \(meeting.attendees.isEmpty ? "(chưa ghi nhận)" : meeting.attendees)
        - **Mẫu biên bản:** \(meeting.template.rawValue)\(attachmentHeaderLine)
        """

        let glossaryTerms = MeetingRecorder.parseGlossaryTerms(settings.godaMitGlossary)
        let glossaryNote = glossaryTerms.isEmpty
            ? ""
            : "\nTừ điển tên riêng / nhân sự / dự án cần giữ ĐÚNG chính tả: \(glossaryTerms.joined(separator: ", ")).\n"

        let userNotesTrimmed = meeting.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let hybridNotesBlock = userNotesTrimmed.isEmpty
            ? ""
            : "\nGhi chú tay nhanh của người dùng (ƯU TIÊN CAO NHẤT — dùng làm khung trọng tâm & mở rộng bằng số liệu/chi tiết từ transcript):\n\(String(userNotesTrimmed.prefix(4000)))\n"

        let attachmentsContext = MeetingAttachmentManager.buildAIContextBlock(for: meeting.attachments, maxTotalChars: 12_000)
        let attachmentsBlock = attachmentsContext.isEmpty
            ? ""
            : "\n\nTài liệu / Slide / Link đính kèm cuộc họp (ĐỌC KỸ ĐỂ HIỂU NGỮ CẢNH, THUẬT NGỮ, SỐ LIỆU VÀ ĐỐI CHIẾU VỚI TRANSCRIPT):\n\(attachmentsContext)\n"

        let memoryBlock = WorkIntelligenceEngine.buildMemoryContextPrompt(from: DatabaseStore.shared.loadWorkMemory())
        let memorySection = memoryBlock.isEmpty ? "" : "\n\(memoryBlock)\n"

        let crossRefRule = attachmentsContext.isEmpty
            ? ""
            : """
        \nĐỐI CHIẾU TÀI LIỆU / SLIDE / LINK ĐÍNH KÈM (QUAN TRỌNG):
        - Đọc toàn bộ tài liệu đính kèm (slide, docs, bảng tính, ảnh OCR, link) để nắm ĐÚNG tên dự án, thuật ngữ chuyên ngành, tên nhân sự, hạng mục và con số gốc — dùng để sửa các từ nhận dạng giọng nói nghe nhầm trong transcript.
        - So sánh đối chiếu giữa nội dung đề xuất trên tài liệu/slide với những gì mọi người THỰC SỰ thảo luận, góp ý, sửa đổi hoặc chốt trong transcript.
        - Nếu cuộc họp điều chỉnh con số, hạng mục, tiến độ hoặc chưa chốt so với tài liệu gốc, hãy nêu rõ sự chênh lệch/điều chỉnh đó trong `discussions`, `decisions` hoặc `risks`.
        - KHÔNG biến toàn bộ nội dung trên slide thành quyết định đã chốt nếu transcript không xác nhận đã thống nhất.
        """

        let systemPrompt = """
        Bạn là thư ký điều hành chuyên nghiệp (phong cách GODA MiT & Granola).
        Ngày diễn ra cuộc họp là **\(isoMeetingDate)** (\(dateFmt.string(from: meeting.meetingDate))).
        Hãy đọc TOÀN BỘ transcript cuộc họp tiếng Việt dưới đây từ đầu đến cuối\(userNotesTrimmed.isEmpty ? "" : " VÀ kết hợp chặt chẽ với ghi chú tay nhanh của người dùng")\(attachmentsContext.isEmpty ? "" : " VÀ đối chiếu đầy đủ với tài liệu/slide/link đính kèm") để soạn **Biên bản cuộc họp hoàn chỉnh, đầy đủ MỌI chủ đề chính** (không bỏ sót chủ đề ở đầu hay giữa cuộc gọi).
        Lưu ý chuẩn hóa lỗi chính tả phổ biến của nhận dạng giọng nói theo ngữ cảnh (vd: "con Asian" -> "con Agent", "bộ sô/bộ sụt" -> "bộ source/mã nguồn", "bill" -> "build", "tích kịch" -> "ticket", "cấp quân bẩn quyền" -> "cấp phân quyền / bản quyền", "2 không 17" / "2.027" -> "2027").\(glossaryNote)\(crossRefRule)\(memorySection)
        Mẫu cuộc họp: \(meeting.template.rawValue).

        Trả về DUY NHẤT JSON hợp lệ theo schema:
        {
          "summary": "Tóm tắt điều hành 2-4 câu súc tích bao quát tất cả chủ đề chính",
          "discussions": ["Chủ đề/nội dung thảo luận chính 1 (đủ chi tiết & số liệu)", "Chủ đề 2", "Chủ đề 3"],
          "decisions": ["Quyết định đã chốt 1 (để mảng rỗng [] nếu chỉ trao đổi/chưa chốt)"],
          "actionItems": [
            { "task": "Việc cần làm cụ thể bắt đầu bằng động từ", "owner": "Tên người phụ trách", "dueDate": "YYYY-MM-DD hoặc null", "priority": "high|medium|low" }
          ],
          "risks": ["Rủi ro hoặc điểm cần lưu ý thực sự được nhắc tới"],
          "nextSteps": ["Bước tiếp theo cụ thể nếu có"]
        }
        QUY TẮC NGHIÊM NGẶT:
        - CHỈ dùng thông tin thực sự có trong transcript\(userNotesTrimmed.isEmpty ? "" : ", ghi chú tay")\(attachmentsContext.isEmpty ? "" : " và tài liệu đính kèm"), TUYỆT ĐỐI KHÔNG tự bịa thêm đầu việc hay chi tiết không có căn cứ.
        - TUYỆT ĐỐI KHÔNG đặt `dueDate` trước ngày họp (\(isoMeetingDate)). Nếu cuộc họp không nói rõ ngày hạn của một đầu việc cụ thể thì ĐỂ `dueDate: null` (không tự đoán ngày!).
        - Viết tiếng Việt chuẩn, súc tích, chuyên nghiệp.
        """

        let userPrompt = "Thông tin cuộc họp:\n\(headerMeta)\(hybridNotesBlock)\(attachmentsBlock)\n\nTranscript:\n\(String(effectiveTranscript.prefix(24000)))"

        var rawText: String?
        var engineUsed = "Offline Rule-Based (100% Local)"
        var reason: String?

        let tryApple: () async -> String? = {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
                let s = LanguageModelSession(instructions: systemPrompt)
                let resp = try? await s.respond(to: userPrompt).content
                if resp == nil { reason = "Apple Intelligence không phản hồi" }
                return resp
            }
            #endif
            reason = "Apple Intelligence chưa sẵn sàng"
            return nil
        }

        let tryOllama: () async -> String? = {
            let status = await checkOllama(endpoint: settings.ollamaEndpoint)
            guard status.online else {
                reason = "Ollama chưa chạy"
                return nil
            }
            let model = settings.ollamaModel.isEmpty ? (status.models.first ?? "qwen2.5:7b") : settings.ollamaModel
            let (txt, err) = await callOllama(endpoint: settings.ollamaEndpoint, model: model, system: systemPrompt, user: userPrompt, jsonMode: true)
            if txt == nil { reason = err ?? "Ollama lỗi" }
            return txt
        }

        let tryCloudList: ([AIProviderMode]) async -> Void = { order in
            guard meeting.allowCloudAI else {
                reason = "Đã chặn Cloud — bật 'Cloud OK' để dùng \(selectedMode.rawValue)"
                return
            }
            let redacted = PrivacyRedactor.redact(userPrompt, settings: settings)
            let safeUser = redacted.text
            for p in order {
                switch p {
                case .gemini:
                    let key = KeychainStore.load(.geminiAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Gemini API key"; continue }
                    if let txt = await callGemini(apiKey: key, model: settings.geminiModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "Google Gemini (\(settings.geminiModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Gemini", model: settings.geminiModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi Gemini API" }
                case .groq:
                    let key = KeychainStore.load(.groqAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Groq API key"; continue }
                    if let txt = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: settings.groqModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "Groq (\(settings.groqModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi Groq API" }
                case .anthropic:
                    let key = KeychainStore.load(.anthropicAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Claude API key"; continue }
                    if let txt = await callAnthropic(apiKey: key, model: settings.anthropicModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "Claude (\(settings.anthropicModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Claude", model: settings.anthropicModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi Claude API" }
                case .openAICompat:
                    let key = KeychainStore.load(.openAIAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập OpenAI API key"; continue }
                    if let txt = await callOpenAICompat(baseURL: settings.openAIBaseURL, apiKey: key, model: settings.openAIModel, system: systemPrompt, user: safeUser) {
                        rawText = txt; engineUsed = "OpenAI (\(settings.openAIModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "OpenAI-compat", model: settings.openAIModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi OpenAI API" }
                default: break
                }
                if rawText != nil { break }
            }
        }

        switch selectedMode {
        case .localFirst:
            if let r = await tryApple() {
                rawText = r; engineUsed = "Apple Intelligence (Local)"
            } else if let r = await tryOllama() {
                rawText = r; engineUsed = "Ollama Local (\(settings.ollamaModel))"
            } else if meeting.allowCloudAI && settings.allowFallbackToCloud {
                await tryCloudList([.gemini, .groq, .anthropic, .openAICompat])
            }
        case .appleLocal:
            if let r = await tryApple() {
                rawText = r; engineUsed = "Apple Intelligence (Local)"
            }
        case .ollama:
            if let r = await tryOllama() {
                rawText = r; engineUsed = "Ollama Local (\(settings.ollamaModel))"
            }
        case .gemini, .groq, .anthropic, .openAICompat:
            await tryCloudList([selectedMode])
        case .offlineRule:
            break
        }

        if rawText == nil, let reason {
            engineUsed = "Offline Rule-Based (\(reason))"
        }

        struct MinutesPayload: Codable {
            var summary: String?
            var discussions: [String]?
            var decisions: [String]?
            var actionItems: [MinutesAction]?
            var risks: [String]?
            var nextSteps: [String]?
            struct MinutesAction: Codable {
                var task: String?
                var owner: String?
                var dueDate: String?
                var priority: String?
            }
        }

        if let rawText, let parsed = decodeJSONFlexible(MinutesPayload.self, from: rawText) {
            let actions = (parsed.actionItems ?? []).compactMap { a -> MeetingActionItem? in
                guard let task = a.task?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else { return nil }
                return MeetingActionItem(
                    task: task,
                    owner: a.owner ?? "Chưa phân công",
                    dueDate: validateDueDate(a.dueDate, notBefore: meeting.meetingDate),
                    priority: (a.priority ?? "medium").lowercased()
                )
            }
            var lines: [String] = []
            lines.append("# BIÊN BẢN CUỘC HỌP: \(meeting.title)")
            lines.append(headerMeta)
            lines.append("")
            lines.append("## 1. Tóm tắt điều hành")
            lines.append(parsed.summary ?? "(Chưa có tóm tắt)")
            lines.append("")
            lines.append("## 2. Nội dung thảo luận chính")
            if let d = parsed.discussions, !d.isEmpty {
                for item in d { lines.append("- \(item)") }
            } else {
                lines.append("- (Không ghi nhận)")
            }
            lines.append("")
            lines.append("## 3. Quyết định đã chốt")
            if let dec = parsed.decisions, !dec.isEmpty {
                for item in dec { lines.append("- \(item)") }
            } else {
                lines.append("- (Chưa có quyết định cụ thể)")
            }
            lines.append("")
            lines.append("## 4. Phân công đầu việc (Action Items)")
            if actions.isEmpty {
                lines.append("- (Không có đầu việc mới)")
            } else {
                for a in actions {
                    let due = a.dueDate.map { " | Hạn: \($0)" } ?? ""
                    let p = a.priority == "high" ? " [Ưu tiên cao]" : ""
                    lines.append("- [ ] \(a.task) — **Phụ trách:** \(a.owner)\(due)\(p)")
                }
            }
            if let r = parsed.risks, !r.isEmpty {
                lines.append("")
                lines.append("## 5. Rủi ro & Lưu ý")
                for item in r { lines.append("- \(item)") }
            }
            if let ns = parsed.nextSteps, !ns.isEmpty {
                lines.append("")
                lines.append("## 6. Bước tiếp theo")
                for item in ns { lines.append("- \(item)") }
            }
            return MeetingMinutesAIResult(engineUsed: engineUsed, markdown: lines.joined(separator: "\n"), actionItems: actions)
        }

        // Clean Offline fallback for meetings
        let sentences = cleanTranscript
            .components(separatedBy: CharacterSet(charactersIn: ".\n!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > 12 }
        let actionKw = ["cần", "sẽ", "gửi", "làm", "xử lý", "chốt", "kiểm tra", "duyệt", "deadline", "hạn", "nhờ", "phụ trách"]
        var actions: [MeetingActionItem] = []
        for s in sentences where actionKw.contains(where: { s.lowercased().contains($0) }) {
            actions.append(MeetingActionItem(task: String(s.prefix(140)), owner: "Cần xác nhận", dueDate: extractSimpleDate(from: s)))
            if actions.count >= 8 { break }
        }
        var md: [String] = [
            "# BIÊN BẢN CUỘC HỌP: \(meeting.title)",
            headerMeta,
            "",
            "## 1. Tóm tắt nhanh",
            sentences.prefix(3).joined(separator: ". "),
            "",
            "## 2. Các ý chính từ transcript",
        ]
        for s in sentences.prefix(8) { md.append("- \(s)") }
        md.append("")
        md.append("## 3. Đầu việc dự kiến")
        if actions.isEmpty {
            md.append("- (Hãy bổ sung đầu việc hoặc bật Ollama qwen2.5:7b để AI bóc tách sâu hơn)")
        } else {
            for a in actions {
                let due = a.dueDate.map { " | Hạn: \($0)" } ?? ""
                md.append("- [ ] \(a.task) — **Phụ trách:** \(a.owner)\(due)")
            }
        }
        return MeetingMinutesAIResult(engineUsed: engineUsed, markdown: md.joined(separator: "\n"), actionItems: actions)
    }

    // MARK: - Offline Shared-Mic AI Speaker Diarization & Vietnamese Context Polish

    /// Parses JSON returned by `diarizeAndPolishOfflineTranscript`.
    /// Accepts `{"turns":[...]}` or a bare `[...]` array, sanitizes timestamps & speaker labels, and never drops everything on malformed output.
    static func parseOfflineDiarizedJSON(
        _ raw: String,
        fallback: [MeetingRecorder.AcousticTurnCue]
    ) -> [MeetingRecorder.DiarizedUtterance]? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            if lines.count >= 3 {
                cleaned = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        struct TurnDTO: Decodable {
            let start: Double?
            let end: Double?
            let speaker: String?
            let text: String?
        }
        struct WrapperDTO: Decodable {
            let turns: [TurnDTO]?
        }

        var decodedTurns: [TurnDTO]?
        if let s = cleaned.firstIndex(of: "{"), let e = cleaned.lastIndex(of: "}"), s < e,
           let d = String(cleaned[s...e]).data(using: .utf8),
           let w = try? JSONDecoder().decode(WrapperDTO.self, from: d),
           let arr = w.turns, !arr.isEmpty {
            decodedTurns = arr
        } else if let s = cleaned.firstIndex(of: "["), let e = cleaned.lastIndex(of: "]"), s < e,
                  let d = String(cleaned[s...e]).data(using: .utf8),
                  let arr = try? JSONDecoder().decode([TurnDTO].self, from: d), !arr.isEmpty {
            decodedTurns = arr
        }

        guard let list = decodedTurns else { return nil }
        let fallbackStart = fallback.first?.start ?? 0
        let fallbackEnd = fallback.last?.end ?? 10
        var out: [MeetingRecorder.DiarizedUtterance] = []
        for (idx, item) in list.enumerated() {
            let txt = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard txt.count >= 2, !MeetingRecorder.isWhisperHallucinationText(txt) else { continue }
            var spk = (item.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if spk.isEmpty || spk.lowercased() == "unknown" || spk.lowercased() == "không rõ" {
                spk = "Speaker 1"
            }
            let st = item.start ?? (idx < fallback.count ? fallback[idx].start : fallbackStart)
            let en = max(st, item.end ?? (idx < fallback.count ? fallback[idx].end : min(fallbackEnd, st + 3.0)))
            out.append(MeetingRecorder.DiarizedUtterance(start: max(0, st), end: max(st, en), speaker: spk, text: txt))
        }
        guard !out.isEmpty else { return nil }
        return MeetingRecorder.mergeDiarizedUtterances(out, maxGapSeconds: 1.0, maxMergedChars: 240)
    }

    /// Uses acoustic turn cues (near/far mic RMS, pitch/ZCR, silence gaps) + Vietnamese dialogue reasoning
    /// to separate multiple offline speakers sharing 1 microphone and fix obvious Vietnamese ASR homophone typos.
    static func diarizeAndPolishOfflineTranscript(
        turns: [MeetingRecorder.AcousticTurnCue],
        settings: AISettings,
        allowCloud: Bool
    ) async -> (utterances: [MeetingRecorder.DiarizedUtterance], engineUsed: String)? {
        guard !turns.isEmpty else { return nil }

        let avgRMS = turns.map(\.rms).reduce(0, +) / Double(turns.count)
        let avgZCR = turns.map(\.zcr).reduce(0, +) / Double(turns.count)
        let lines = turns.enumerated().map { idx, t -> String in
            let volTag = t.rms >= avgRMS * 1.15 ? "Gần mic/To" : (t.rms <= avgRMS * 0.78 ? "Xa mic/Nhỏ" : "Vừa")
            let pitchTag = t.zcr >= avgZCR * 1.12 ? "Giọng sáng/cao" : (t.zcr <= avgZCR * 0.88 ? "Giọng trầm" : "Trung tính")
            let pauseTag = t.gapBefore >= 0.8 ? String(format: ", nghỉ %.1fs", t.gapBefore) : ""
            return String(format: "#%d [%.1fs-%.1fs] (%@, %@%@): %@", idx, t.start, t.end, volTag, pitchTag, pauseTag, t.text)
        }.joined(separator: "\n")

        let glossaryTerms = MeetingRecorder.parseGlossaryTerms(settings.godaMitGlossary)
        let glossaryNote = glossaryTerms.isEmpty ? "" : "\nTỪ ĐIỂN TÊN RIÊNG / THUẬT NGỮ: \(glossaryTerms.joined(separator: ", "))."

        let system = """
        Bạn là chuyên gia xử lý hội thoại cuộc họp tiếng Việt (GODA MiT).
        Đầu vào là bản ghi âm cuộc họp TRỰC TIẾP (OFFLINE) nhiều người nói chung 1 micro, kèm gợi ý âm học (Gần/Xa mic, Giọng trầm/sáng, khoảng nghỉ giữa các câu).\(glossaryNote)

        NHIỆM VỤ BẮT BUỘC:
        1. **TÁCH ĐÚNG NGƯỜI NÓI (Speaker Diarization):**
           - Dựa vào ngữ cảnh hội thoại (hỏi – đáp, mời báo cáo, đổi vai) KẾT HỢP tín hiệu âm học (Gần mic vs Xa mic, Giọng trầm vs Giọng sáng, khoảng nghỉ dài > 1s).
           - Nếu trong cùng 1 câu có 2 người đối đáp ngắn liền nhau (ví dụ: người 1 nói "Ok." rồi người 2 hỏi "Nói gì vậy?"), HÃY TÁCH thành 2 mục riêng!
           - Dùng nhãn nhất quán: `"Speaker 1"`, `"Speaker 2"`, `"Speaker 3"`...
           - Nếu cuộc thoại gọi rõ tên người trả lời (ví dụ Speaker 1 gọi "Chị Diễm báo cáo về..." và người kế tiếp bắt đầu báo cáo), hãy gán luôn tên đó (ví dụ `"Chị Diễm"`) cho người trả lời; người mở đầu/điều phối có thể ghi `"Speaker 1"`.
        2. **CHUẨN HÓA LỖI NGHE NHẦM TIẾNG VIỆT (ASR Polish):**
           - CHỈ sửa các lỗi nhận dạng âm thanh tiếng Việt rõ ràng dựa theo ngữ cảnh (vd: "báo cá" -> "báo cáo", "áo đông phục" -> "áo đồng phục", "hận ứng cho bộ thanh tón" -> "tạm ứng cho bộ phận thanh toán", "tìm sang sau" -> "tìm sân sau", "vì Diễm" -> "Chị Diễm").
           - TUYỆT ĐỐI KHÔNG bịa thêm ý mới, KHÔNG xóa thông tin có thật, KHÔNG thay đổi nội dung người nói.
        3. Giữ đúng mốc thời gian `start`, `end` (tính bằng giây, số thực).

        Trả về DUY NHẤT JSON hợp lệ theo đúng mẫu:
        {"turns": [{"start": 0.0, "end": 4.2, "speaker": "Speaker 1", "text": "Lời thoại đã chuẩn hóa"}]}
        """

        let promptBody: String
        if allowCloud && settings.redactPIIBeforeCloud {
            promptBody = PrivacyRedactor.redact(lines, settings: settings).text
        } else {
            promptBody = lines
        }
        let user = "Hãy tách người nói và chuẩn hóa lỗi nghe nhầm tiếng Việt cho các câu sau:\n\n\(promptBody)"

        var rawJSON: String?
        var engineUsed = ""

        if allowCloud {
            for provider in [AIProviderMode.groq, .gemini, .openAICompat, .anthropic] {
                if let res = await callCloudProviderPublic(
                    provider: provider,
                    settings: settings,
                    system: system,
                    user: user,
                    auditScope: "GODA MiT Offline Diarize"
                ) {
                    rawJSON = res.text
                    engineUsed = res.engineUsed
                    break
                }
            }
        }

        if rawJSON == nil {
            let (ollamaTxt, _) = await callOllamaPublic(
                endpoint: settings.ollamaEndpoint,
                model: settings.ollamaModel,
                system: system,
                user: user,
                jsonMode: true
            )
            if let ollamaTxt {
                rawJSON = ollamaTxt
                engineUsed = "Ollama Local (\(settings.ollamaModel))"
            }
        }

        guard let rawJSON,
              let parsed = parseOfflineDiarizedJSON(rawJSON, fallback: turns),
              !parsed.isEmpty else {
            return nil
        }
        return (parsed, engineUsed)
    }

    // MARK: - Helpers
    private static func buildTranscript(_ messages: [CapturedMessage]) -> String {
        let grouped = Dictionary(grouping: messages, by: { "\($0.accountName) :: \($0.threadTitle)" })
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM HH:mm"
        var chunks: [String] = []
        for (key, list) in grouped.sorted(by: { $0.value.count > $1.value.count }) {
            let lines = list.suffix(40).map { m in
                let linkStr = m.links.isEmpty ? "" : " [Links: \(m.links.prefix(2).joined(separator: ", "))]"
                return "[\(fmt.string(from: m.capturedAt))] \(m.isMe ? "Tôi" : m.sender): \(String(m.content.prefix(280)))\(linkStr)"
            }
            chunks.append("### NGUỒN: \(key) (\(list.count) tin)\n" + lines.joined(separator: "\n"))
        }
        return chunks.joined(separator: "\n\n")
    }

    private static func makeDigestSystemPrompt() -> String {
        let today = ISO8601DateFormatter().string(from: Date()).prefix(10)
        let memoryBlock = WorkIntelligenceEngine.buildMemoryContextPrompt(from: DatabaseStore.shared.loadWorkMemory())
        let memorySection = memoryBlock.isEmpty ? "" : "\n\(memoryBlock)\n"
        return """
        Bạn là trợ lý điều hành cao cấp (GODA AI) chuyên tóm tắt chat nhóm & email công việc tiếng Việt.
        Hôm nay là \(today).\(memorySection)

        QUY TẮC PHÂN TÍCH SÂU (QUAN TRỌNG):
        1. **Phân biệt rõ vai trò người nhận Email/Tin nhắn:**
           - Nếu có `[To: ...]` ghi trực tiếp tôi / hoặc nội dung yêu cầu rõ tôi làm gì → đưa vào `actionItems`.
           - Nếu chỉ `[Cc: ...]` / thông báo chung / gửi toàn công ty / kết quả kỳ thi chung / thư khen thưởng đã hoàn tất → **KHÔNG bịa thành action item** và **KHÔNG bịa rủi ro giả**! Thay vào đó ghi rõ `[CC / Để biết]` hoặc `[Thông báo hệ thống]` trong `threadSummaries`.
           - Với **Ticket đã `Approved` / `Finished` / `Closed`**: chỉ ghi nhận đã hoàn tất, **TUYỆT ĐỐI KHÔNG** bịa rủi ro kiểu "nếu không giám sát sẽ trễ".
        2. **Liên thông đa nguồn (bao gồm cả biên bản `GODA MiT` nếu có):**
           - Nếu thấy cùng chủ đề giữa cuộc họp `GODA MiT` và chat/email (Zalo, FPT Chat, Outlook…), hãy đối chiếu và đưa ra **tư vấn hành động thông minh** trong `executiveSummary` (vd: nhắc việc đã chốt trong họp nhưng chưa thấy gửi qua mail/chat).
        3. KHÔNG copy nguyên văn tin nhắn thô vào `actionItems.title`. Viết ngắn gọn 6-16 chữ bắt đầu bằng động từ hành động dễ hiểu.
        4. `dueDate` CHỈ ghi khi có ngày thực tế hợp lệ dạng YYYY-MM-DD (không được suy diễn phân số như 82/82 hay 3/3 thành ngày!). Nếu không rõ thì ghi null.
        5. BỎ QUA mã CSS/HTML, chúc mừng sinh nhật, bản tin quảng cáo, tin trùng lặp.
        6. Giữ NGUYÊN trường `accountName` giống chính xác tên tài khoản trước dấu `::` trong dòng `### NGUỒN:`.

        Trả về DUY NHẤT JSON hợp lệ theo schema:
        {
          "headline": "1 câu tiêu đề tóm gọn tình hình quan trọng nhất",
          "executiveSummary": "2-3 câu ngắn giúp đọc 15 giây nắm trọn việc cần làm",
          "threadSummaries": [
            { "accountName": "Tên tài khoản", "threadTitle": "Tên nhóm/hộp thư", "tldr": "Tóm tắt 1-2 câu dễ hiểu", "keyPoints": ["ý chính 1"], "needsReply": true }
          ],
          "actionItems": [
            { "title": "Việc ngắn gọn dễ hiểu", "owner": "Người liên quan/Tôi", "dueDate": null, "priority": "high|medium|low", "sourceThread": "Tên nhóm/mail", "accountName": "Tên tài khoản" }
          ],
          "risks": [
            { "title": "Cảnh báo ngắn", "detail": "Chi tiết ngắn", "sourceThread": "Tên nhóm/mail" }
          ],
          "suggestedReplies": [
            { "sourceThread": "Tên nhóm cần trả lời nhất", "tone": "Chuyên nghiệp", "text": "Câu trả lời gợi ý" }
          ]
        }
        """
    }

    private static func parseSummaryJSON(_ raw: String) -> AISummaryPayload? {
        decodeJSONFlexible(AISummaryPayload.self, from: raw)
    }

    private static func decodeJSONFlexible<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func validateDueDate(_ raw: String?, notBefore referenceDate: Date? = nil) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s.lowercased() != "null" else { return nil }
        let parts = s.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let (y, m, d) = (parts[0], parts[1], parts[2])
        guard (2024...2035).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        let cal = Calendar(identifier: .gregorian)
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d
        guard let parsedDate = cal.date(from: comps),
              cal.component(.year, from: parsedDate) == y,
              cal.component(.month, from: parsedDate) == m,
              cal.component(.day, from: parsedDate) == d else {
            return nil
        }
        if let ref = referenceDate {
            let floorDay = cal.startOfDay(for: ref)
            if parsedDate < floorDay { return nil }
        }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    // MARK: - Provider HTTP Clients
    static func callOllamaPublic(endpoint: String, model: String, system: String, user: String, jsonMode: Bool) async -> (String?, String?) {
        await callOllama(endpoint: endpoint, model: model, system: system, user: user, jsonMode: jsonMode)
    }

    static func callCloudProviderPublic(
        provider: AIProviderMode,
        settings: AISettings,
        system: String,
        user: String,
        auditScope: String
    ) async -> (text: String, engineUsed: String)? {
        switch provider {
        case .gemini:
            let key = KeychainStore.load(.geminiAPIKey)
            guard !key.isEmpty, let txt = await callGemini(apiKey: key, model: settings.geminiModel, system: system, user: user) else { return nil }
            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Gemini", model: settings.geminiModel, accountScope: auditScope, charCount: user.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
            return (txt, "Google Gemini (\(settings.geminiModel))")
        case .groq:
            let key = KeychainStore.load(.groqAPIKey)
            guard !key.isEmpty, let txt = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: settings.groqModel, system: system, user: user) else { return nil }
            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: auditScope, charCount: user.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
            return (txt, "Groq (\(settings.groqModel))")
        case .anthropic:
            let key = KeychainStore.load(.anthropicAPIKey)
            guard !key.isEmpty, let txt = await callAnthropic(apiKey: key, model: settings.anthropicModel, system: system, user: user) else { return nil }
            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Claude", model: settings.anthropicModel, accountScope: auditScope, charCount: user.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
            return (txt, "Claude (\(settings.anthropicModel))")
        case .openAICompat:
            let key = KeychainStore.load(.openAIAPIKey)
            guard !key.isEmpty, let txt = await callOpenAICompat(baseURL: settings.openAIBaseURL, apiKey: key, model: settings.openAIModel, system: system, user: user) else { return nil }
            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "OpenAI-compat", model: settings.openAIModel, accountScope: auditScope, charCount: user.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
            return (txt, "OpenAI (\(settings.openAIModel))")
        default:
            return nil
        }
    }

    private static func callOllama(endpoint: String, model: String, system: String, user: String, jsonMode: Bool) async -> (String?, String?) {
        let base = endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/api/chat") else { return (nil, "URL Ollama lỗi") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 150
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": model,
            "stream": false,
            "keep_alive": "10m",
            "options": [
                "temperature": 0.15,
                "num_ctx": 8192,
            ],
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        if jsonMode { body["format"] = "json" }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return (nil, "Không có HTTP response") }
            guard http.statusCode == 200 else { return (nil, "Ollama HTTP \(http.statusCode)") }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let msg = json["message"] as? [String: Any],
                  let content = msg["content"] as? String else { return (nil, "Ollama response rỗng") }
            return (content, nil)
        } catch {
            return (nil, "Ollama timeout/lỗi: \(error.localizedDescription)")
        }
    }

    private static func callGemini(apiKey: String, model: String, system: String, user: String) async -> String? {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 75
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
        req.timeoutInterval = 75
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
        req.timeoutInterval = 75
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

    // MARK: - Smart Offline Vietnamese Rule-Based Analyzer (Cleaned & Validated!)
    private static func buildOfflineReport(
        messages: [CapturedMessage],
        periodLabel: String,
        accountNames: [String],
        allLinks: [String],
        note: String
    ) -> DigestReport {
        let grouped = Dictionary(grouping: messages, by: { "\($0.accountName)||\($0.threadTitle)" })
        let noiseKeywords = ["chúc mừng sinh nhật", "happy birthday", "bản tin esport", "fpt flash", "quảng cáo", "unsubscribe", "khuyến mãi"]
        let actionKeywords = ["cần ", "nhờ ", "giúp ", "gửi ", "duyệt", "kiểm tra", "check ", "cập nhật", "hoàn thành", "xử lý", "chốt ", "deadline", "báo giá", "xác nhận", "review", "họp "]
        let riskKeywords = ["gấp", "urgent", "trễ", "chậm", "lỗi", "bug", "hủy", "sai ", "thiếu ", "phát sinh", "khiếu nại", "chưa duyệt", "overdue"]
        let questionKeywords = ["?", "chưa ạ", "được không", "khi nào", "bao giờ", "xác nhận giúp", "cho em hỏi"]

        var threadSummaries: [DigestThreadSummary] = []
        var actions: [DigestActionItem] = []
        var risks: [DigestRiskItem] = []
        var replies: [DigestSuggestedReply] = []
        var seenActionPrefix = Set<String>()

        for (_, list) in grouped.sorted(by: { $0.value.count > $1.value.count }) {
            guard let first = list.first else { continue }
            let lastNonMe = list.last(where: { !$0.isMe })
            let senders = Array(Set(list.filter { !$0.isMe }.map(\.sender))).prefix(3)
            let hasQuestion = list.suffix(5).contains { m in
                !m.isMe && questionKeywords.contains(where: { m.content.lowercased().contains($0) })
            }
            let keyPoints = list
                .filter { m in
                    let l = m.content.lowercased()
                    return m.content.count > 12 && !noiseKeywords.contains(where: { l.contains($0) })
                }
                .suffix(3)
                .map { "\($0.isMe ? "Tôi" : $0.sender): \(String($0.content.prefix(120)))" }

            threadSummaries.append(DigestThreadSummary(
                accountName: first.accountName,
                threadTitle: first.threadTitle,
                tldr: "\(list.count) tin từ \(senders.isEmpty ? "bạn" : senders.joined(separator: ", ")). Gần nhất: \(String((lastNonMe?.content ?? list.last?.content ?? "").prefix(110)))",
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
                if noiseKeywords.contains(where: { lower.contains($0) }) { continue }
                let fp = String(lower.prefix(40))
                if seenActionPrefix.contains(fp) { continue }

                if riskKeywords.contains(where: { lower.contains($0) }) {
                    seenActionPrefix.insert(fp)
                    risks.append(DigestRiskItem(
                        title: "Cần chú ý từ \(m.sender)",
                        detail: String(m.content.prefix(140)),
                        sourceThread: m.threadTitle
                    ))
                } else if actionKeywords.contains(where: { lower.contains($0) }) && m.content.count >= 15 {
                    seenActionPrefix.insert(fp)
                    let due = extractSimpleDate(from: m.content)
                    let prio = (lower.contains("gấp") || lower.contains("hôm nay") || lower.contains("urgent")) ? "high" : "medium"
                    let cleanTitle = conciseActionTitle(from: m.content, sender: m.sender)
                    actions.append(DigestActionItem(
                        title: cleanTitle,
                        owner: m.sender,
                        dueDate: due,
                        priority: prio,
                        sourceThread: m.threadTitle,
                        accountName: m.accountName
                    ))
                }
            }
        }

        let uniqueActions = Array(actions.prefix(10))
        let uniqueRisks = Array(risks.prefix(6))
        let needReplyCount = threadSummaries.filter(\.needsReply).count
        let headline = "Đã lọc \(messages.count) tin từ \(threadSummaries.count) nguồn — \(uniqueActions.count) việc cần để ý, \(needReplyCount) mục cần trả lời"
        let exec = "Bản phân tích này dùng bộ lọc Offline trên máy (không gửi dữ liệu ra ngoài). Mở **Cài đặt › GODA AI & Bảo mật** để chọn Ollama (`qwen2.5:7b`) giúp AI viết lại đầu việc súc tích hơn."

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

    private static func conciseActionTitle(from content: String, sender: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstSentence = trimmed.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).first ?? trimmed
        if firstSentence.count <= 95 { return firstSentence }
        return String(firstSentence.prefix(92)) + "…"
    }

    /// Strict date extractor: validates 1<=day<=31 & 1<=month<=12 AND requires date keyword before dd/mm!
    /// Never mistakes "82/82 Chi nhánh" or "3/3" for dates.
    private static func extractSimpleDate(from text: String) -> String? {
        let lower = text.lowercased()
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        if lower.contains("hôm nay") { return fmt.string(from: Date()) }
        if lower.contains("ngày mai") {
            return fmt.string(from: cal.date(byAdding: .day, value: 1, to: Date()) ?? Date())
        }
        let pattern = #"(?:ngày|hạn|deadline|trước|chậm nhất)\s*(\d{1,2})/(\d{1,2})(?:/(\d{4}))?"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let dRange = Range(m.range(at: 1), in: text),
           let moRange = Range(m.range(at: 2), in: text),
           let day = Int(text[dRange]), let month = Int(text[moRange]),
           (1...31).contains(day), (1...12).contains(month) {
            let y = Range(m.range(at: 3), in: text).flatMap { Int(text[$0]) } ?? cal.component(.year, from: Date())
            return String(format: "%04d-%02d-%02d", y, month, day)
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
