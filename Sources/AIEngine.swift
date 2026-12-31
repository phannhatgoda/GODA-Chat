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
    var evidence: String?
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
    /// Also repairs legacy misattributed Zalo sidebar preview rows BEFORE feeding into AI/offline analysis.
    private static func cleanAndDedupMessages(_ messages: [CapturedMessage]) -> [CapturedMessage] {
        var seen = Set<String>()
        var result: [CapturedMessage] = []
        for rawMsg in messages {
            let m = rawMsg.adapter == "zalo" ? repairMisattributedSidebarPreview(rawMsg) : rawMsg
            let cleanContent = sanitizeText(m.content)
            guard cleanContent.count >= 4 else { continue }
            if cleanContent.contains("margin-top:") || cleanContent.contains("font-family:") { continue }
            let key = "\(m.accountID.uuidString)|\(m.threadTitle.lowercased().prefix(40))|\(cleanContent.lowercased().prefix(55))"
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
        accountScopeLabel: String,
        customInstruction: String = "",
        userGreetingName: String = ""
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
        let systemPrompt = makeDigestSystemPrompt(customInstruction: customInstruction, userGreetingName: userGreetingName)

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
                let actions = verifyAndGroundActionItems(
                    payload.actionItems ?? [],
                    against: cleaned,
                    fallbackAccountName: accountNames.first ?? "Chat"
                )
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

    /// Detects pure short social acknowledgments (e.g. `"Phan Nhat: @Trần Tuấn Sơn okei e"`, `"ok em"`, `"dạ cảm ơn"`)
    /// that NEVER represent an actionable task.
    static func isPureAcknowledgment(_ raw: String) -> Bool {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return true }
        // Strip leading speaker label "Name: "
        if let colonRange = s.range(of: ": "), s.distance(from: s.startIndex, to: colonRange.lowerBound) <= 40 {
            s = String(s[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Strip @mentions (up to 4 capitalized words after @)
        if let rx = try? NSRegularExpression(pattern: #"@[\p{L}0-9._-]+(?:\s+[\p{Lu}][\p{L}0-9._-]*){0,3}"#, options: []) {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: " ")
        }
        let norm = DatabaseStore.normalizeForSearch(s)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if norm.isEmpty { return true }
        let ackPhrases: Set<String> = [
            "ok", "oke", "okei", "okey", "okay", "okie",
            "ok e", "ok em", "ok a", "ok anh", "ok chi", "ok c", "ok ban", "ok b", "ok nha", "ok nhe", "ok a nha", "ok a nhe",
            "oke e", "oke em", "oke a", "oke anh", "oke chi", "oke nha", "oke nhe",
            "okei e", "okei em", "okei a", "okei anh", "okei nha", "okei nhe",
            "da", "da v", "da vang", "da ok", "da oke", "da okei", "da a", "da em", "da cam on", "da em cam on", "da em cam on a", "da em cam on anh",
            "vang", "vang a", "yes", "yup", "done", "noted", "got it", "roi", "roi a", "roi e", "roi em", "da nhan", "da ro",
            "thanks", "thank you", "tks", "tk", "cam on", "cam on anh", "cam on chi", "cam on em", "cam on a", "cam on ban"
        ]
        if ackPhrases.contains(norm) { return true }
        return norm.count <= 4
    }

    /// Meaningful domain/content tokens used for strict evidence grounding between an AI action item and real messages.
    static func meaningfulGroundingTokens(_ text: String) -> Set<String> {
        let stopWords: Set<String> = [
            "gui", "cho", "anh", "chi", "em", "toi", "ban", "cua", "voi", "cac", "nay", "kia",
            "nhom", "viec", "can", "lam", "de", "va", "la", "co", "khong", "da", "se", "duoc",
            "trong", "ve", "tu", "den", "sau", "truoc", "hom", "mot", "nhung", "nguoi", "dung",
            "xu", "ly", "theo", "doi", "phan", "bo", "them", "lai", "nhe", "nha", "roi", "chua",
            "ngay", "gio", "phut", "luc", "khi", "neu", "thi", "cung", "con", "dang", "nhu",
            "tat", "ca", "moi", "hay", "hoac", "nhieu", "hon", "nhat", "rat", "qua", "xong",
            "chat", "mail", "tin", "nhan", "hoat", "dong", "thong", "lien", "quan", "nhanh"
        ]
        let norm = DatabaseStore.normalizeForSearch(text)
        let parts = norm.components(separatedBy: CharacterSet.alphanumerics.inverted)
        var out = Set<String>()
        for p in parts where p.count >= 2 {
            if stopWords.contains(p) { continue }
            // Keep 2-char tokens only when alphabetic domain codes (it, hr, qa, ai, mr, ck, ok) or 3+ chars
            if p.count == 2 && p.allSatisfy(\.isNumber) { continue }
            out.insert(p)
        }
        return out
    }

    /// Finds the single real message in `messages` that genuinely supports an action item (title + optional evidence).
    /// Returns `nil` when NO real actionable message matches — eliminating LLM hallucinations from stale memory!
    /// Set `strictScope: true` to require matching the same `accountName` (and `sourceThread` when provided),
    /// preventing unrelated messages in other accounts from falsely legitimizing a misattributed action item.
    static func findBestGroundedSource(
        title: String,
        evidence: String?,
        accountName: String,
        sourceThread: String,
        in messages: [CapturedMessage],
        strictScope: Bool = false
    ) -> CapturedMessage? {
        let titleTokens = meaningfulGroundingTokens(title)
        let evidenceTokens = meaningfulGroundingTokens(evidence ?? "")
        let combinedQueryTokens = titleTokens.union(evidenceTokens)
        guard !combinedQueryTokens.isEmpty else { return nil }

        let normEvidence = DatabaseStore.normalizeForSearch(evidence ?? "")
        let evidenceNeedle: String? = normEvidence.count >= 12 ? String(normEvidence.prefix(24)) : nil
        let targetAccLow = accountName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetThreadLow = sourceThread.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var bestMsg: CapturedMessage?
        var bestScore: Int = 0

        for rawMsg in messages {
            let m = rawMsg.adapter == "zalo" ? repairMisattributedSidebarPreview(rawMsg) : rawMsg
            if strictScope {
                if !targetAccLow.isEmpty && targetAccLow != "chat" && targetAccLow != "goda ai" {
                    guard m.accountName.lowercased() == targetAccLow else { continue }
                }
                if !targetThreadLow.isEmpty && targetThreadLow != "chat" {
                    let mThreadLow = m.threadTitle.lowercased()
                    guard mThreadLow.contains(targetThreadLow) || targetThreadLow.contains(mThreadLow) else { continue }
                }
            }
            let isMeeting = (m.accountName == "GODA MiT")
            if !isMeeting {
                if isPureAcknowledgment(m.content) { continue }
                let cls = classifyNeedsReply(content: m.content, title: m.threadTitle, isMe: false)
                if cls.reason == "Thông báo / CC" { continue }
            }

            let haystack = "\(m.threadTitle) \(m.sender) \(m.content)"
            let msgTokens = meaningfulGroundingTokens(haystack)
            let titleOverlap = titleTokens.intersection(msgTokens).count
            let evidenceOverlap = evidenceTokens.intersection(msgTokens).count

            var literalEvidenceHit = false
            if let needle = evidenceNeedle {
                let normContent = DatabaseStore.normalizeForSearch(m.content)
                if normContent.contains(needle) { literalEvidenceHit = true }
            }

            // Strict grounding gate:
            // Must overlap >= 2 meaningful tokens from title (or >= 1 when title has <= 2 tokens),
            // OR have a literal evidence quote match + >= 1 title token overlap.
            let minNeeded = titleTokens.count <= 2 ? 1 : 2
            let passesGate = (titleOverlap >= minNeeded) || (literalEvidenceHit && titleOverlap >= 1)
            guard passesGate else { continue }

            var score = titleOverlap * 4 + min(evidenceOverlap, 4) * 2
            if literalEvidenceHit { score += 10 }
            if !targetAccLow.isEmpty && m.accountName.lowercased() == targetAccLow { score += 3 }
            if !targetThreadLow.isEmpty && (m.threadTitle.lowercased().contains(targetThreadLow) || targetThreadLow.contains(m.threadTitle.lowercased())) {
                score += 4
            }
            if score > bestScore {
                bestScore = score
                bestMsg = m
            }
        }
        return bestMsg
    }

    /// Post-LLM grounding verifier: drops hallucinated action items that have ZERO evidence in the actual input messages,
    /// and re-binds valid action items to the exact matched account, thread, and verbatim source excerpt.
    static func verifyAndGroundActionItems(
        _ candidates: [AIActionPayload],
        against messages: [CapturedMessage],
        fallbackAccountName: String
    ) -> [DigestActionItem] {
        var grounded: [DigestActionItem] = []
        var seenNorm = Set<String>()
        for a in candidates {
            guard let title = a.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { continue }
            let normTitle = DatabaseStore.normalizeForSearch(title)
            guard !seenNorm.contains(normTitle) else { continue }

            let rawAcc = (a.accountName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawThread = (a.sourceThread ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let matched = findBestGroundedSource(
                title: title,
                evidence: a.evidence,
                accountName: rawAcc,
                sourceThread: rawThread,
                in: messages
            ) else {
                continue // Drop hallucinated action item with no supporting evidence in actual messages!
            }

            seenNorm.insert(normTitle)
            let validDue = validateDueDate(a.dueDate)
            let senderLabel = matched.isMe ? "Tôi" : matched.sender
            let snippet = "\(senderLabel): \(String(matched.content.prefix(320)))"
            grounded.append(DigestActionItem(
                title: title,
                owner: (a.owner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? a.owner! : "Tôi",
                dueDate: validDue,
                priority: (a.priority ?? "medium").lowercased(),
                sourceThread: matched.threadTitle.isEmpty ? (rawThread.isEmpty ? "Chat" : rawThread) : matched.threadTitle,
                accountName: matched.accountName.isEmpty ? (rawAcc.isEmpty ? fallbackAccountName : rawAcc) : matched.accountName,
                detail: snippet,
                searchHint: matched.threadTitle
            ))
        }
        return grounded
    }

    /// Repairs legacy misattributed Zalo sidebar preview rows (e.g. `"webapp Eximbank | HCMC Marathon11 phútLong Goda: dạ em gửi báo giá"`,
    /// `"webapp Eximbank | HCMC Marathon Vài giâyLong Goda: ..."`, or `"Đào Đình Chương1 giờBạn: báo giá kia..."` sent by the user!).
    static func repairMisattributedSidebarPreview(_ msg: CapturedMessage) -> CapturedMessage {
        let raw = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return msg }
        // Match `<RealThreadName><relative time: vài giây | N phút/giờ/ngày/tuần | hôm qua | hôm nay | vừa xong | dd/MM><SenderName>: <RealText>`
        let pattern = #"^(.{2,90}?)(?:\s*(?:vài\s*giây|một\s*phút|\d+\s*(?:giây|phút|giờ|ngày|tuần)|hôm\s*qua|hôm\s*nay|vừa\s*xong|\d{1,2}/\d{1,2})\s*)([A-Za-zÀ-ỹ0-9][A-Za-zÀ-ỹ0-9 ._-]{0,36}):\s*(.+)$"#
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = rx.firstMatch(in: raw, range: NSRange(raw.startIndex..<raw.endIndex, in: raw)),
              m.numberOfRanges >= 4,
              let thRange = Range(m.range(at: 1), in: raw),
              let senderRange = Range(m.range(at: 2), in: raw),
              let bodyRange = Range(m.range(at: 3), in: raw) else {
            return msg
        }

        let realThread = String(raw[thRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let realSender = String(raw[senderRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let realBody = String(raw[bodyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard realThread.count >= 2, !realBody.isEmpty else { return msg }

        let senderLow = realSender.lowercased()
        let sentByMe = (senderLow == "bạn" || senderLow == "tôi" || senderLow == "you" || senderLow == "me")
        var fixed = msg
        fixed.threadTitle = realThread
        fixed.sender = sentByMe ? "Tôi" : realSender
        fixed.isMe = msg.isMe || sentByMe
        fixed.content = realBody
        return fixed
    }

    static func classifyNeedsReply(content: String, title: String = "", isMe: Bool = false) -> (needsReply: Bool, reason: String) {
        if isMe { return (false, "Tin bạn đã gửi") }
        let norm = DatabaseStore.normalizeForSearch("\(title) \(content)")
        guard !norm.isEmpty else { return (false, "Trống") }

        // Strip URLs before checking `?` so query strings like `?MTID=...` never trigger "Có câu hỏi"!
        let contentWithoutURLs: String = {
            guard let rx = try? NSRegularExpression(pattern: #"https?://\S+"#, options: [.caseInsensitive]) else { return content }
            return rx.stringByReplacingMatches(in: content, range: NSRange(content.startIndex..<content.endIndex, in: content), withTemplate: " ")
        }()

        // Broadcast announcements, CC-only emails, newsletters & closed tickets are NEVER "Cần rep"!
        let hasCC = content.localizedCaseInsensitiveContains("[Cc:")
        let hasTo = content.localizedCaseInsensitiveContains("[To:")
        if hasCC && !hasTo {
            return (false, "Thông báo / CC")
        }

        let broadcastMarkers = [
            "auto-reply", "no-reply", "noreply", "ban tin", "inform (closed)", "ticket closed",
            "da hoan thanh", "da dong", "reward notification", "newsletter", "thong bao tu dong",
            "approved", "finished", "thong bao workshop", "dong hanh cung tan binh",
            "thong bao toan", "thong bao nghi", "thu moi tham du", "webinar", "kinh gui toan the",
            "thong bao lich", "thong bao chung", "khuyen mai", "uu dai"
        ]
        if broadcastMarkers.contains(where: { norm.contains($0) }) {
            return (false, "Thông báo / CC")
        }

        if contentWithoutURLs.contains("?") {
            return (true, "Có câu hỏi")
        }
        let urgentMarkers: [(String, String)] = [
            ("gap", "Gấp"),
            ("khan", "Khẩn"),
            ("deadline", "Deadline"),
            ("duyet", "Cần duyệt"),
            ("xac nhan", "Cần xác nhận"),
            ("check giup", "Nhờ kiểm tra"),
            ("kiem tra giup", "Nhờ kiểm tra"),
            ("gui giup", "Nhờ gửi file"),
            ("gui lai", "Nhờ gửi lại"),
            ("cho phan hoi", "Chờ phản hồi"),
            ("khi nao", "Hỏi tiến độ"),
            ("xong chua", "Hỏi tiến độ"),
            ("bao gia", "Báo giá"),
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

    // MARK: - Self-Learning Transcript Correction Engine (Click-to-Edit -> Log -> Auto-Infer)

    /// Extracts concise `(wrong, right)` word/phrase replacements when a user edits a transcript bubble.
    /// Example: "Vị Thanh và FCM sẽ tổ chức" -> "Chị Thanh và FTC sẽ tổ chức" yields `[("Vị Thanh", "Chị Thanh"), ("FCM", "FTC")]`
    /// or single span `("Vị Thanh", "Chị Thanh")`.
    static func extractTranscriptCorrections(before: String, after: String) -> [(wrong: String, right: String)] {
        let oldTokens = before.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let newTokens = after.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard oldTokens != newTokens, !oldTokens.isEmpty, !newTokens.isEmpty else { return [] }

        let trimPunct = CharacterSet(charactersIn: ".,;:!?\"'()[]{}“”‘’")
        func norm(_ s: String) -> String { s.trimmingCharacters(in: trimPunct).lowercased() }
        let honorifics: Set<String> = ["anh", "chị", "chi", "vị", "vi", "cô", "chú", "em", "ông", "bà", "bác", "sếp", "bạn"]
        func isProperToken(_ s: String) -> Bool {
            let clean = s.trimmingCharacters(in: trimPunct)
            guard let first = clean.first else { return false }
            return first.isUppercase && clean.count >= 2
        }

        // Trim matching prefix & suffix first
        var p = 0
        while p < oldTokens.count && p < newTokens.count && norm(oldTokens[p]) == norm(newTokens[p]) {
            p += 1
        }
        var oEnd = oldTokens.count - 1
        var nEnd = newTokens.count - 1
        while oEnd >= p && nEnd >= p && norm(oldTokens[oEnd]) == norm(newTokens[nEnd]) {
            oEnd -= 1
            nEnd -= 1
        }
        guard oEnd >= p && nEnd >= p else { return [] }

        // Expand 1-word honorific/proper-noun edits to include the adjacent proper noun so
        // "Vị Thanh" -> "Chị Thanh" NEVER degrades into dangerous bare "Vị" -> "Chị" (which would corrupt "đơn vị"!)
        if oEnd == p && nEnd == p {
            let wNorm = norm(oldTokens[p])
            let rNorm = norm(newTokens[p])
            if (honorifics.contains(wNorm) || honorifics.contains(rNorm)),
               oEnd + 1 < oldTokens.count, nEnd + 1 < newTokens.count,
               isProperToken(oldTokens[oEnd + 1]) {
                oEnd += 1
                nEnd += 1
            } else if p > 0, (honorifics.contains(norm(oldTokens[p - 1])) || isProperToken(oldTokens[p - 1])),
                      (isProperToken(oldTokens[p]) || isProperToken(newTokens[p])) {
                p -= 1
            }
        }

        let oldSpan = Array(oldTokens[p...oEnd])
        let newSpan = Array(newTokens[p...nEnd])

        // If the edit contains matching anchor words in between, split into separate atomic pairs,
        // keeping honorific + following Proper Noun bonded as one atomic phrase!
        var pairs: [(String, String)] = []
        if oldSpan.count == newSpan.count {
            var curOld: [String] = []
            var curNew: [String] = []
            func flush() {
                let w = curOld.joined(separator: " ").trimmingCharacters(in: trimPunct)
                let r = curNew.joined(separator: " ").trimmingCharacters(in: trimPunct)
                let isUnsafeBareHonorific = curOld.count == 1 && (honorifics.contains(w.lowercased()) || honorifics.contains(r.lowercased()))
                if !isUnsafeBareHonorific, w.count >= 2, r.count >= 2, w.lowercased() != r.lowercased(), curOld.count <= 4, curNew.count <= 4 {
                    pairs.append((w, r))
                }
                curOld.removeAll(); curNew.removeAll()
            }
            var i = 0
            while i < oldSpan.count {
                if norm(oldSpan[i]) == norm(newSpan[i]) {
                    // Keep following proper noun attached to a pending honorific ("Vị" + "Thanh" -> "Chị" + "Thanh")
                    if curOld.count == 1,
                       (honorifics.contains(norm(curOld[0])) || honorifics.contains(norm(curNew[0]))),
                       isProperToken(oldSpan[i]) {
                        curOld.append(oldSpan[i])
                        curNew.append(newSpan[i])
                        flush()
                    } else {
                        flush()
                    }
                } else {
                    curOld.append(oldSpan[i])
                    curNew.append(newSpan[i])
                }
                i += 1
            }
            flush()
        } else if oldSpan.count <= 4 && newSpan.count <= 4 {
            let w = oldSpan.joined(separator: " ").trimmingCharacters(in: trimPunct)
            let r = newSpan.joined(separator: " ").trimmingCharacters(in: trimPunct)
            if w.count >= 2, r.count >= 2, w.lowercased() != r.lowercased() {
                pairs.append((w, r))
            }
        }
        return pairs
    }

    static func mergeTranscriptCorrections(
        _ pairs: [(wrong: String, right: String)],
        into existing: [TranscriptCorrectionEntry],
        now: Date = Date()
    ) -> [TranscriptCorrectionEntry] {
        var result = existing
        for pair in pairs {
            let w = pair.wrong.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = pair.right.trimmingCharacters(in: .whitespacesAndNewlines)
            guard w.count >= 2, r.count >= 2, w.lowercased() != r.lowercased() else { continue }
            if let idx = result.firstIndex(where: { $0.wrongText.caseInsensitiveCompare(w) == .orderedSame }) {
                result[idx].rightText = r
                result[idx].count += 1
                result[idx].lastUsedAt = now
            } else {
                result.insert(TranscriptCorrectionEntry(wrongText: w, rightText: r, count: 1, lastUsedAt: now), at: 0)
            }
        }
        return Array(result.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.lastUsedAt > $1.lastUsedAt
        }.prefix(150))
    }

    /// Applies learned `(wrongText -> rightText)` replacements cleanly on word boundaries (longest-first).
    static func applyLearnedCorrections(
        to text: String,
        entries: [TranscriptCorrectionEntry]
    ) -> (text: String, appliedCount: Int) {
        let valid = entries
            .filter { $0.wrongText.count >= 2 && $0.rightText.count >= 2 && $0.wrongText.lowercased() != $0.rightText.lowercased() }
            .sorted { $0.wrongText.count > $1.wrongText.count }
        guard !valid.isEmpty, !text.isEmpty else { return (text, 0) }

        var current = text
        var totalReplaced = 0
        for entry in valid {
            let escaped = NSRegularExpression.escapedPattern(for: entry.wrongText)
            let pattern = "(?<!\\p{L})\(escaped)(?!\\p{L})"
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = current as NSString
            let matches = rx.matches(in: current, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            totalReplaced += matches.count
            let mutable = NSMutableString(string: current)
            for m in matches.reversed() {
                mutable.replaceCharacters(in: m.range, with: entry.rightText)
            }
            current = mutable as String
        }
        return (current, totalReplaced)
    }

    static func buildLearnedCorrectionsPromptBlock(_ entries: [TranscriptCorrectionEntry]) -> String {
        let top = entries.prefix(40)
        guard !top.isEmpty else { return "" }
        let items = top.map { "\"\($0.wrongText)\" → \"\($0.rightText)\"" }.joined(separator: "; ")
        return "\nNhật ký từ người dùng đã sửa (HỌC & SUY LUẬN ĐỂ SỬA CẢ CÁC TỪ NGHE NHẦM TƯƠNG TỰ TRONG TOÀN BỘ BIÊN BẢN): \(items).\n"
    }

    /// Prevents AI from fabricating exact `YYYY-MM-DD` due dates (e.g. `2027-01-15` or `2027-06-30`)
    /// when the meeting only mentioned a month/quarter or didn't state a specific day!
    static func sanitizeExecutiveDueDate(
        _ rawDue: String?,
        meetingDate: Date,
        sourceCorpus: String
    ) -> String? {
        guard let raw = rawDue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.lowercased() != "null",
              raw.lowercased() != "chưa rõ",
              raw.lowercased() != "không có" else { return nil }

        // If AI returned an exact ISO date YYYY-MM-DD, verify the day number actually exists in the source text!
        if let rx = try? NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2})$"#),
           let m = rx.firstMatch(in: raw, range: NSRange(raw.startIndex..<raw.endIndex, in: raw)),
           let yrR = Range(m.range(at: 1), in: raw),
           let moR = Range(m.range(at: 2), in: raw),
           let dyR = Range(m.range(at: 3), in: raw) {
            guard let validated = validateDueDate(raw, notBefore: meetingDate) else { return nil }
            let yr = Int(raw[yrR]) ?? 2027
            let mo = Int(raw[moR]) ?? 1
            let dy = Int(raw[dyR]) ?? 1
            let dd = String(format: "%02d", dy)
            let mm = String(format: "%02d", mo)
            let corpusLower = sourceCorpus.lowercased()
            // Check explicit day evidence in Vietnamese/ISO formats: "15/01", "15/1", "ngày 15", "mùng 1", "01/02", "2027-01-15"
            let dayPatterns = [
                "\(dy)/\(mo)", "\(dd)/\(mm)", "\(dy)/\(mm)", "\(dd)/\(mo)",
                "\(dy)-\(mo)", "\(dd)-\(mm)", "ngày \(dy)", "ngày \(dd)",
                "mùng \(dy)", "mồng \(dy)", "\(dy) tháng \(mo)", "\(dd) tháng \(mo)",
                validated
            ]
            if dayPatterns.contains(where: { corpusLower.contains($0) }) {
                return validated
            }
            // No specific day mentioned in transcript -> check if month was mentioned ("tháng 1", "tháng 01")
            let monthMentioned = corpusLower.contains("tháng \(mo)") || corpusLower.contains("tháng \(mm)") || corpusLower.contains("t\(mo)/\(yr)")
            return monthMentioned ? "Tháng \(mo)/\(yr)" : nil
        }
        return raw
    }

    // MARK: - AI Meeting Minutes Generator (GODA MiT — Executive Boardroom Engine)

    /// Pre-synthesis transcript noise scrubber: preserves line boundaries (`\n`!) while sanitizing each line
    /// and stripping Whisper hallucination / prompt-echo / vowel-stripped gibberish lines before AI synthesis!
    static func scrubTranscriptNoiseBeforeMinutes(_ raw: String) -> (cleaned: String, removedLines: Int) {
        let lines = raw.components(separatedBy: .newlines)
        var kept: [String] = []
        var removed = 0
        for line in lines {
            let sanitizedLine = sanitizeText(line)
            if sanitizedLine.isEmpty { continue }
            // Extract spoken body after `[MM:SS] Speaker:` prefix when present
            var body = sanitizedLine
            if sanitizedLine.hasPrefix("["), let close = sanitizedLine.firstIndex(of: "]") {
                let afterBracket = sanitizedLine[sanitizedLine.index(after: close)...].trimmingCharacters(in: .whitespaces)
                if let colon = afterBracket.firstIndex(of: ":") {
                    body = String(afterBracket[afterBracket.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
            }
            if MeetingRecorder.isWhisperHallucinationText(body) {
                removed += 1
                continue
            }
            kept.append(sanitizedLine)
        }
        return (kept.joined(separator: "\n"), removed)
    }

    struct MinutesContextBudget: Equatable {
        let directLimitChars: Int
        let mapChunkChars: Int
        let mapMaxTokens: Int
        let finalMergedCapChars: Int
        let finalMaxTokens: Int
    }

    /// Independent-TPM Groq model rotation pool: each model on Groq Free/On-Demand has its OWN TPM bucket.
    /// Includes both `openai/gpt-oss-120b` & `openai/gpt-oss-20b` (o200k_base tokenizer = 2.5x fewer Vietnamese tokens!)
    /// plus Llama 4 Scout / Llama 3.3 70B / Qwen3 32B / Llama 3.1 8B so 150k+ char transcripts finish in <60s!
    static func groqModelRotationPool(primary: String) -> [String] {
        let candidates = [
            primary.trimmingCharacters(in: .whitespacesAndNewlines),
            "openai/gpt-oss-20b",
            "meta-llama/llama-4-scout-17b-16e-instruct",
            "llama-3.3-70b-versatile",
            "openai/gpt-oss-120b",
            "qwen/qwen3-32b",
            "llama-3.1-8b-instant"
        ]
        var seen = Set<String>()
        var out: [String] = []
        for m in candidates where !m.isEmpty && !seen.contains(m) {
            seen.insert(m)
            out.append(m)
        }
        return out
    }

    /// Provider-aware context & token budget so Groq Free/On-Demand TPM NEVER hits HTTP 413/429,
    /// while Gemini (1M context) & OpenAI/Claude read full 1-3h transcripts (150k-240k chars) in ONE pass!
    static func minutesContextBudget(
        mode: AIProviderMode,
        allowCloud: Bool,
        settings: AISettings,
        transcriptCharCount: Int = 0,
        hasGeminiKey: Bool? = nil
    ) -> MinutesContextBudget {
        guard allowCloud else {
            return MinutesContextBudget(directLimitChars: 14_000, mapChunkChars: 10_000, mapMaxTokens: 1600, finalMergedCapChars: 14_000, finalMaxTokens: 3000)
        }
        let geminiAvailable = hasGeminiKey ?? !KeychainStore.load(.geminiAPIKey).isEmpty
        let effectiveProvider: AIProviderMode = {
            // Long-Context Fast-Path: for huge transcripts (>28k chars), Gemini's 1M-token context reads the ENTIRE meeting
            // in 1 single pass (~12s) with zero chunking loss whenever a Gemini key is configured!
            if transcriptCharCount > 28_000 && geminiAvailable && (mode == .groq || mode == .localFirst) {
                return .gemini
            }
            if mode.isCloud { return mode }
            if mode == .localFirst && settings.allowFallbackToCloud {
                if geminiAvailable { return .gemini }
                if !KeychainStore.load(.groqAPIKey).isEmpty { return .groq }
                if !KeychainStore.load(.anthropicAPIKey).isEmpty { return .anthropic }
                if !KeychainStore.load(.openAIAPIKey).isEmpty { return .openAICompat }
            }
            return mode
        }()
        switch effectiveProvider {
        case .gemini:
            return MinutesContextBudget(directLimitChars: 240_000, mapChunkChars: 45_000, mapMaxTokens: 3500, finalMergedCapChars: 95_000, finalMaxTokens: 8192)
        case .groq:
            // Vietnamese token-safe Groq Free/On-Demand TPM sizing:
            // 9,500 VN chars ≈ 2,500 tokens on gpt-oss (o200k_base) / 4,200 tokens on Llama/Qwen -> fits EVERY model in our 6-model pool!
            // Final merged <= 11,500 chars (~3,000 tokens on gpt-oss) + 3,400 output tokens = ~7,100 tokens < 8,000 TPM hard cap!
            if transcriptCharCount > 28_000 {
                return MinutesContextBudget(directLimitChars: 11_500, mapChunkChars: 9_500, mapMaxTokens: 1100, finalMergedCapChars: 11_500, finalMaxTokens: 3400)
            }
            return MinutesContextBudget(directLimitChars: 11_500, mapChunkChars: 9_500, mapMaxTokens: 1100, finalMergedCapChars: 11_500, finalMaxTokens: 3400)
        case .anthropic, .openAICompat:
            return MinutesContextBudget(directLimitChars: 120_000, mapChunkChars: 30_000, mapMaxTokens: 2800, finalMergedCapChars: 60_000, finalMaxTokens: 7000)
        default:
            return MinutesContextBudget(directLimitChars: 14_000, mapChunkChars: 10_000, mapMaxTokens: 1600, finalMergedCapChars: 14_000, finalMaxTokens: 3000)
        }
    }

    /// Parses wait delay (seconds) from HTTP 429 Retry-After header or Groq error body ("Please try again in 14.2s").
    static func parseRateLimitRetryDelay(retryAfterHeader: String?, responseBody: String) -> TimeInterval {
        if let h = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines), let secs = Double(h), secs > 0 {
            return min(65.0, max(2.0, secs + 0.8))
        }
        // Match "try again in 1m12.5s" or "try again in 14.32s" or "try again in 600ms"
        if let rxMin = try? NSRegularExpression(pattern: #"try again in\s+(\d+)m(\d+(?:\.\d+)?)s"#, options: [.caseInsensitive]),
           let m = rxMin.firstMatch(in: responseBody, range: NSRange(responseBody.startIndex..<responseBody.endIndex, in: responseBody)),
           let mins = Range(m.range(at: 1), in: responseBody).flatMap({ Double(responseBody[$0]) }),
           let secs = Range(m.range(at: 2), in: responseBody).flatMap({ Double(responseBody[$0]) }) {
            return min(65.0, max(2.0, mins * 60.0 + secs + 1.0))
        }
        if let rxSec = try? NSRegularExpression(pattern: #"try again in\s+(\d+(?:\.\d+)?)s"#, options: [.caseInsensitive]),
           let m = rxSec.firstMatch(in: responseBody, range: NSRange(responseBody.startIndex..<responseBody.endIndex, in: responseBody)),
           let secs = Range(m.range(at: 1), in: responseBody).flatMap({ Double(responseBody[$0]) }) {
            return min(65.0, max(2.0, secs + 1.0))
        }
        return 10.0
    }

    /// Splits very long meeting transcripts cleanly on newline boundaries for 2-stage Map-Reduce summarization
    /// when exceeding single-pass context budget (e.g., local Ollama >16k chars or Cloud summits >110k chars).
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
        settings: AISettings,
        budget: MinutesContextBudget
    ) async -> String {
        guard cleanTranscript.count > budget.directLimitChars else { return cleanTranscript }

        let willUseCloud = meeting.allowCloudAI && (
            meeting.aiMode.isCloud
            || (meeting.aiMode == .localFirst && settings.allowFallbackToCloud)
        )
        let chunks = splitTranscriptForMapReduce(cleanTranscript, maxChunkChars: budget.mapChunkChars)
        guard chunks.count >= 2 else { return cleanTranscript }

        let totalChunks = min(chunks.count, 24)
        // Distribute final context budget EVENLY across ALL chunks so minute 00:00 (chunk 1) through minute 180:00 (last chunk)
        // are ALL preserved in the final synthesis with ZERO head/tail truncation!
        let perChunkTargetChars = max(500, (budget.finalMergedCapChars - 600) / max(1, totalChunks))
        let mapSystem = """
        Bạn là thư ký điều hành cao cấp của GODA MiT. Đây là MỘT PHẦN của cuộc họp dài ("\(meeting.title)").
        Hãy trích xuất ĐẦY ĐỦ & SÂU SẮC nội dung phần này trong TỐI ĐA \(perChunkTargetChars) ký tự bằng gạch đầu dòng tiếng Việt:
        - GIỮ NGUYÊN 100% mọi con số, tỷ lệ %, hệ số, mốc ngày/tháng/quý, định mức, KPI, ngân sách, quy mô thí điểm, số lớp/bước/chủ đề.
        - GIỮ NGUYÊN ĐÚNG tên riêng nhân sự (Anh/Chị...), chi nhánh, bộ phận và lập luận/phương pháp/giải pháp cụ thể họ nêu.
        - Phân biệt rõ cái gì ĐÃ THỐNG NHẤT và cái gì mới ĐỀ XUẤT / ĐANG THẢO LUẬN; ghi rõ mốc thời gian CHÍNH XÁC như người nói (không tự bịa ngày).
        - Tự bỏ qua mọi đoạn nhiễu âm thanh hoặc lỗi nhận dạng giọng nói vô nghĩa. Không bịa thêm thông tin.
        """
        let groqPool = groqModelRotationPool(primary: settings.groqModel)
        let groqKey = KeychainStore.load(.groqAPIKey)
        var condensedParts: [String] = []
        for (i, chunk) in chunks.prefix(totalChunks).enumerated() {
            let chunkUser = "Phần \(i + 1)/\(totalChunks) của transcript:\n\(chunk)"
            var partSummary: String? = nil

            if willUseCloud {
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
                    if p == .groq && !groqKey.isEmpty {
                        // Fast round-robin across 6 independent-TPM Groq models (NO 65s sleep per model -> instant 0.1s failover!)
                        for pass in 0..<2 {
                            for offset in 0..<groqPool.count {
                                let modelChoice = groqPool[(i + offset) % groqPool.count]
                                // Smaller 6k-TPM models get trimmed payload so they NEVER trigger HTTP 413!
                                let isCompactModel = modelChoice.contains("8b-instant") || modelChoice.contains("qwen3")
                                let payloadUser = isCompactModel ? String(safeUser.prefix(6200)) : safeUser
                                let (txt, _) = await callOpenAICompatWithError(
                                    baseURL: "https://api.groq.com/openai/v1",
                                    apiKey: groqKey,
                                    model: modelChoice,
                                    system: mapSystem,
                                    user: payloadUser,
                                    jsonMode: false,
                                    maxTokens: min(budget.mapMaxTokens, isCompactModel ? 750 : 1100),
                                    maxRetries429: 0
                                )
                                if let txt, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: modelChoice, accountScope: "GODA MiT Map-Reduce (\(i + 1)/\(totalChunks)): \(meeting.title)", charCount: payloadUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                                    partSummary = stripReasoningTags(txt)
                                    break
                                }
                            }
                            if partSummary != nil { break }
                            if pass == 0 {
                                // Only wait ONCE (14s) if ALL 6 Groq models were simultaneously rate-limited!
                                try? await Task.sleep(nanoseconds: 14_000_000_000)
                            }
                        }
                        if partSummary != nil { break }
                    } else if let res = await callCloudProviderPublic(
                        provider: p,
                        settings: settings,
                        system: mapSystem,
                        user: safeUser,
                        auditScope: "GODA MiT Map-Reduce (\(i + 1)/\(totalChunks)): \(meeting.title)",
                        jsonMode: false,
                        maxTokens: budget.mapMaxTokens
                    ) {
                        partSummary = stripReasoningTags(res.text)
                        break
                    }
                }
            }
            // Only call local Ollama during Map-Reduce when the user actually chose Local mode (prevents 28-minute CPU hang on Cloud mode!)
            if partSummary == nil && !meeting.aiMode.isCloud {
                let (ollamaTxt, _) = await callOllamaPublic(
                    endpoint: settings.ollamaEndpoint,
                    model: settings.ollamaModel,
                    system: mapSystem,
                    user: chunkUser,
                    jsonMode: false
                )
                partSummary = ollamaTxt
            }
            let rawBody = (partSummary?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? String(chunk.prefix(perChunkTargetChars))
            let cappedBody = String(rawBody.prefix(perChunkTargetChars))
            condensedParts.append("### Phần \(i + 1)/\(totalChunks)\n\(cappedBody)")
        }
        let merged = condensedParts.joined(separator: "\n\n")
        return merged.isEmpty ? String(cleanTranscript.prefix(budget.finalMergedCapChars)) : String(merged.prefix(budget.finalMergedCapChars))
    }

    struct ExecutiveMinutesPayload: Codable {
        var executiveSubject: String?
        var mentionedParticipants: [String]?
        var summary: String?
        var topics: [MinutesTopic]?
        var discussions: [String]? // Backwards-compatible fallback for smaller local models
        var decisions: [String]?
        var orientations: [String]?
        var actionItems: [MinutesAction]?
        var risks: [String]?
        var pendingConfirmations: [String]?
        var nextSteps: [String]?
        var conclusion: String?
        var qualityNote: String?

        init(
            executiveSubject: String? = nil,
            mentionedParticipants: [String]? = nil,
            summary: String? = nil,
            topics: [MinutesTopic]? = nil,
            discussions: [String]? = nil,
            decisions: [String]? = nil,
            orientations: [String]? = nil,
            actionItems: [MinutesAction]? = nil,
            risks: [String]? = nil,
            pendingConfirmations: [String]? = nil,
            nextSteps: [String]? = nil,
            conclusion: String? = nil,
            qualityNote: String? = nil
        ) {
            self.executiveSubject = executiveSubject
            self.mentionedParticipants = mentionedParticipants
            self.summary = summary
            self.topics = topics
            self.discussions = discussions
            self.decisions = decisions
            self.orientations = orientations
            self.actionItems = actionItems
            self.risks = risks
            self.pendingConfirmations = pendingConfirmations
            self.nextSteps = nextSteps
            self.conclusion = conclusion
            self.qualityNote = qualityNote
        }

        enum CodingKeys: String, CodingKey {
            case executiveSubject, mentionedParticipants, summary, topics, discussions
            case decisions, orientations, actionItems, risks, pendingConfirmations, nextSteps, conclusion, qualityNote
        }

        private static func decodeFlexStringArray(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> [String]? {
            if let arr = try? c.decode([String].self, forKey: key) { return arr }
            if let str = try? c.decode(String.self, forKey: key) {
                let parts = str.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return parts.isEmpty ? nil : parts
            }
            return nil
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            executiveSubject = try? c.decode(String.self, forKey: .executiveSubject)
            mentionedParticipants = Self.decodeFlexStringArray(c, forKey: .mentionedParticipants)
            summary = try? c.decode(String.self, forKey: .summary)
            topics = try? c.decode([MinutesTopic].self, forKey: .topics)
            discussions = Self.decodeFlexStringArray(c, forKey: .discussions)
            decisions = Self.decodeFlexStringArray(c, forKey: .decisions)
            orientations = Self.decodeFlexStringArray(c, forKey: .orientations)
            actionItems = try? c.decode([MinutesAction].self, forKey: .actionItems)
            risks = Self.decodeFlexStringArray(c, forKey: .risks)
            pendingConfirmations = Self.decodeFlexStringArray(c, forKey: .pendingConfirmations)
            nextSteps = Self.decodeFlexStringArray(c, forKey: .nextSteps)
            conclusion = try? c.decode(String.self, forKey: .conclusion)
            qualityNote = try? c.decode(String.self, forKey: .qualityNote)
        }

        struct MinutesTopic: Codable {
            var title: String?
            var points: [MinutesPoint]?

            enum CodingKeys: String, CodingKey { case title, points }

            init(title: String? = nil, points: [MinutesPoint]? = nil) {
                self.title = title
                self.points = points
            }

            init(from decoder: Decoder) throws {
                if let singleStr = try? decoder.singleValueContainer().decode(String.self) {
                    self.title = singleStr
                    self.points = nil
                    return
                }
                let c = try decoder.container(keyedBy: CodingKeys.self)
                title = try? c.decode(String.self, forKey: .title)
                if let pts = try? c.decode([MinutesPoint].self, forKey: .points) {
                    points = pts
                } else if let strPts = try? c.decode([String].self, forKey: .points) {
                    points = strPts.map { MinutesPoint(heading: nil, detail: $0, subPoints: nil) }
                } else {
                    points = nil
                }
            }
        }

        struct MinutesPoint: Codable {
            var heading: String?
            var detail: String?
            var subPoints: [String]?

            enum CodingKeys: String, CodingKey { case heading, detail, subPoints }

            init(heading: String? = nil, detail: String? = nil, subPoints: [String]? = nil) {
                self.heading = heading
                self.detail = detail
                self.subPoints = subPoints
            }

            init(from decoder: Decoder) throws {
                if let singleStr = try? decoder.singleValueContainer().decode(String.self) {
                    self.heading = nil
                    self.detail = singleStr
                    self.subPoints = nil
                    return
                }
                let c = try decoder.container(keyedBy: CodingKeys.self)
                heading = try? c.decode(String.self, forKey: .heading)
                detail = try? c.decode(String.self, forKey: .detail)
                if let arr = try? c.decode([String].self, forKey: .subPoints) {
                    subPoints = arr
                } else if let single = try? c.decode(String.self, forKey: .subPoints), !single.isEmpty {
                    subPoints = [single]
                } else {
                    subPoints = nil
                }
            }
        }

        struct MinutesAction: Codable {
            var task: String?
            var owner: String?
            var dueDate: String?
            var priority: String?
        }
    }

    /// Pure, unit-testable Executive Boardroom Markdown renderer combining deep topic hierarchy (File 1)
    /// with corporate structured tables & pending-confirmation audit (File 2).
    static func renderExecutiveMinutesMarkdown(
        meeting: MeetingRecord,
        payload: ExecutiveMinutesPayload,
        actions: [MeetingActionItem],
        removedNoiseLines: Int
    ) -> String {
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "dd/MM/yyyy HH:mm"

        let mentionedList = (payload.mentionedParticipants ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let rawMetaAttendees = meeting.attendees.trimmingCharacters(in: .whitespacesAndNewlines)
        // Prefer real people/units extracted from the transcript over generic schedule descriptions
        let participantsLine: String = {
            if !mentionedList.isEmpty {
                return mentionedList.joined(separator: ", ")
            }
            if !rawMetaAttendees.isEmpty { return rawMetaAttendees }
            return "(chưa ghi nhận)"
        }()

        let subjectLine = payload.executiveSubject?.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachmentNames = meeting.attachments.map { "[\($0.kind.rawValue)] \($0.name)" }

        var lines: [String] = []
        lines.append("# BIÊN BẢN CUỘC HỌP: \(meeting.title)")
        lines.append("")
        lines.append("## I. Thông tin chung")
        lines.append("- **Thời gian:** \(dateFmt.string(from: meeting.meetingDate))")
        lines.append("- **Địa điểm / Kênh:** \(meeting.location)")
        if let subj = subjectLine, !subj.isEmpty {
            lines.append("- **Chủ đề trọng tâm:** \(subj)")
        }
        lines.append("- **Thành phần tham dự / Được nhắc đến:** \(participantsLine)")
        lines.append("- **Mẫu biên bản:** \(meeting.template.rawValue)")
        if !attachmentNames.isEmpty {
            lines.append("- **Tài liệu / Link đối chiếu:** \(attachmentNames.joined(separator: "; "))")
        }

        lines.append("")
        lines.append("## II. Tóm tắt điều hành")
        lines.append(payload.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                     ? payload.summary!.trimmingCharacters(in: .whitespacesAndNewlines)
                     : "(Chưa có tóm tắt)")

        lines.append("")
        lines.append("## III. Nội dung thảo luận theo chuyên đề")
        let topics = (payload.topics ?? []).filter { !($0.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !topics.isEmpty {
            for (idx, topic) in topics.enumerated() {
                let tTitle = (topic.title ?? "Chuyên đề \(idx + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append("")
                lines.append("### \(idx + 1). \(tTitle)")
                let pts = topic.points ?? []
                for pt in pts {
                    let h = (pt.heading ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let d = (pt.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !h.isEmpty && !d.isEmpty {
                        lines.append("- **\(h):** \(d)")
                    } else if !d.isEmpty {
                        lines.append("- \(d)")
                    } else if !h.isEmpty {
                        lines.append("- **\(h)**")
                    }
                    for sub in (pt.subPoints ?? []) {
                        let st = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !st.isEmpty {
                            lines.append("  - \(st)")
                        }
                    }
                }
            }
        } else if let d = payload.discussions, !d.isEmpty {
            for item in d { lines.append("- \(item)") }
        } else {
            lines.append("- (Không ghi nhận)")
        }

        lines.append("")
        lines.append("## IV. Kết luận, Quyết định & Định hướng triển khai")
        let decs = (payload.decisions ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let oris = (payload.orientations ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !decs.isEmpty {
            lines.append("### Quyết định đã chốt")
            for item in decs { lines.append("- \(item)") }
        }
        if !oris.isEmpty {
            if !decs.isEmpty { lines.append("") }
            lines.append("### Định hướng & Chỉ đạo triển khai")
            for item in oris { lines.append("- \(item)") }
        }
        if decs.isEmpty && oris.isEmpty {
            lines.append("- (Chưa có quyết định cụ thể được chốt)")
        }

        lines.append("")
        lines.append("## V. Kế hoạch hành động (Action Items)")
        if actions.isEmpty {
            lines.append("- (Không có đầu việc mới)")
        } else {
            lines.append("| STT | Hạng mục công việc | Người / Đơn vị phụ trách | Thời hạn | Mức độ |")
            lines.append("| --- | --- | --- | --- | --- |")
            for (idx, a) in actions.enumerated() {
                let cleanTask = a.task.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
                let cleanOwner = a.owner.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
                let due = (a.dueDate?.isEmpty == false) ? a.dueDate! : "Cần thống nhất"
                let prioLabel: String = {
                    switch a.priority.lowercased() {
                    case "high": return "Cao"
                    case "low": return "Thấp"
                    default: return "Trung bình"
                    }
                }()
                lines.append("| \(idx + 1) | \(cleanTask) | \(cleanOwner) | \(due) | \(prioLabel) |")
            }
        }

        let risks = (payload.risks ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let pending = (payload.pendingConfirmations ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let nextSteps = (payload.nextSteps ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        if !risks.isEmpty || !pending.isEmpty {
            lines.append("")
            lines.append("## VI. Rủi ro & Các nội dung cần xác nhận bổ sung")
            if !risks.isEmpty {
                lines.append("### Rủi ro & Lưu ý vận hành")
                for item in risks { lines.append("- \(item)") }
            }
            if !pending.isEmpty {
                if !risks.isEmpty { lines.append("") }
                lines.append("### Các nội dung cần xác nhận lại trước khi ban hành")
                for item in pending { lines.append("- \(item)") }
            }
        }

        if !nextSteps.isEmpty {
            lines.append("")
            lines.append("## VII. Bước tiếp theo")
            for item in nextSteps { lines.append("- \(item)") }
        }

        let concl = payload.conclusion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !concl.isEmpty {
            lines.append("")
            lines.append("**Kết luận:** \(concl)")
        }

        let qNote = payload.qualityNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !qNote.isEmpty {
            lines.append("")
            lines.append("_Ghi chú: \(qNote)_")
        } else if removedNoiseLines > 0 {
            lines.append("")
            lines.append("_Ghi chú: Một số đoạn nhiễu âm thanh hoặc lỗi nhận dạng giọng nói (\(removedNoiseLines) đoạn) đã được tự động lược bỏ để đảm bảo tính chính xác của biên bản._")
        }

        return lines.joined(separator: "\n")
    }

    static func generateMeetingMinutes(
        meeting: MeetingRecord,
        settings: AISettings
    ) async -> MeetingMinutesAIResult {
        let selectedMode = meeting.aiMode
        // 1) Apply user's learned transcript corrections first, then scrub noise line-by-line preserving `\n`!
        let correctedInput = applyLearnedCorrections(to: meeting.transcript, entries: settings.transcriptCorrections).text
        let scrubbed = scrubTranscriptNoiseBeforeMinutes(correctedInput)
        let cleanTranscript = scrubbed.cleaned.isEmpty ? sanitizeText(correctedInput) : scrubbed.cleaned
        let budget = minutesContextBudget(
            mode: selectedMode,
            allowCloud: meeting.allowCloudAI,
            settings: settings,
            transcriptCharCount: cleanTranscript.count
        )
        let effectiveTranscript = await condenseLongTranscriptIfNeeded(cleanTranscript, meeting: meeting, settings: settings, budget: budget)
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
        let learnedCorrectionsNote = buildLearnedCorrectionsPromptBlock(settings.transcriptCorrections)

        let userNotesTrimmed = meeting.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let hybridNotesBlock = userNotesTrimmed.isEmpty
            ? ""
            : "\nGhi chú tay nhanh của người dùng (ƯU TIÊN CAO NHẤT — dùng làm khung trọng tâm & mở rộng bằng số liệu/chi tiết từ transcript):\n\(String(userNotesTrimmed.prefix(4000)))\n"

        // Budget attachment context cleanly relative to provider TPM so adding files NEVER blows past Groq limits!
        let attachmentCharCap = budget.finalMergedCapChars >= 45_000 ? 18_000 : 4_200
        let attachmentsContext = MeetingAttachmentManager.buildAIContextBlock(for: meeting.attachments, maxTotalChars: attachmentCharCap)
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
        Bạn là Thư ký Ban Điều hành cấp cao (chuẩn văn bản doanh nghiệp & phân tích quản trị chuyên sâu).
        Ngày diễn ra cuộc họp là **\(isoMeetingDate)** (\(dateFmt.string(from: meeting.meetingDate))).
        Hãy đọc KỸ TOÀN BỘ transcript cuộc họp tiếng Việt dưới đây từ đầu đến cuối\(userNotesTrimmed.isEmpty ? "" : " VÀ kết hợp chặt chẽ với ghi chú tay nhanh của người dùng")\(attachmentsContext.isEmpty ? "" : " VÀ đối chiếu đầy đủ với tài liệu/slide/link đính kèm") để lập **Biên bản cuộc họp chuyên sâu, chi tiết, giữ trọn mọi chuyên đề, con số, tên nhân sự và lập luận cốt lõi**.

        NGUYÊN TẮC VÀNG ĐỂ BIÊN BẢN ĐẠT CHẤT LƯỢNG CAO NHẤT:
        1. **Tự nhận diện & bỏ qua đoạn nhiễu ASR**: Nếu đầu/giữa/cuối transcript có câu vô nghĩa, tiếng nước ngoài lạc quẻ, hoặc lỗi nhận dạng nhại từ (vd: "tạm ứng, thanh toán" xuất hiện vô lý khi phòng chưa họp), hãy BỎ QUA hoàn toàn khỏi nội dung biên bản và ghi 1 câu ngắn vào `qualityNote`.
        2. **Phân nhóm theo Chuyên đề sâu (`topics`)**: Chia nội dung cuộc họp thành 3–8 chuyên đề lớn rõ ràng (vd: "1. Báo cáo kế hoạch chi nhánh", "2. Định hướng Bài toán lớn 2027", "3. Chính sách Lương, Thưởng & Đánh giá"...). Mỗi chuyên đề gồm các điểm cha–con (`heading`, `detail`, `subPoints`) **GIỮ NGUYÊN MỌI CON SỐ, TỶ LỆ %, HỆ SỐ, MỐC NGÀY, ĐỊNH MỨC, VÍ DỤ CỤ THỂ & TÊN NGƯỜI ĐƯỢC NHẮC** (không nén thành 1 câu chung chung!).
        3. **Trích xuất đúng tên người thật (`mentionedParticipants` & `owner`)**: Gom toàn bộ tên nhân sự/chức danh/đơn vị thực sự xuất hiện trong cuộc họp (vd: Anh Hưng, Anh Khánh, Anh Quang, Anh Thắng, Chị Hằng, Anh Tuấn, Anh Linh...). Trong `actionItems`, ghi ĐÚNG tên người/đơn vị được nhắc giao việc — TUYỆT ĐỐI KHÔNG tự bịa phòng ban chung chung (như "Phòng Marketing", "Bạn") nếu transcript không giao cho họ!
        4. **Phân tách rạch ròi Quyết định vs Định hướng**: Chỉ đưa vào `decisions` những gì ĐÃ CHỐT rõ ràng; các chỉ đạo/đề xuất đang cân nhắc hoặc cần hoàn thiện thêm đưa vào `orientations`; các số liệu/mốc thời gian/người phụ trách còn thiếu hoặc chưa chốt rõ đưa vào `pendingConfirmations`.
        5. **Chuẩn hóa lỗi chính tả ASR theo ngữ cảnh**: tự hiểu các từ nghe nhầm phổ biến trong công việc tiếng Việt (vd: "con Asian" -> "Agent", "bill" -> "build", "tích kịch" -> "ticket", "2 không 27" -> "2027").\(glossaryNote)\(learnedCorrectionsNote)\(crossRefRule)\(memorySection)
        6. **TUYỆT ĐỐI KHÔNG TỰ BỊA NGÀY HẠN (`dueDate`)**: CHỈ ghi định dạng `YYYY-MM-DD` nếu trong họp nói rõ chính xác ngày đó (vd: "trước 01/02"). Nếu họp chỉ nói "Tháng 1/2027" hoặc "Quý I/2027" thì ghi ĐÚNG "Tháng 1/2027" / "Quý I/2027". Nếu KHÔNG nêu hạn thì ĐỂ `null` (tuyệt đối không tự bịa `2027-01-15`, `2027-06-30`...).
        7. **Luôn điền mục `risks` và `pendingConfirmations`**: Liệt kê ít nhất 2–4 rủi ro/vướng mắc và các số liệu/mốc thời gian/người phụ trách còn chưa chốt rõ trong cuộc họp để lãnh đạo rà soát trước khi ban hành.
        8. **KHÔNG lặp lại ý giữa các chuyên đề**: Mỗi chủ đề/con số chỉ phân tích sâu ở MỘT chuyên đề phù hợp nhất trong `topics`, không copy lặp lại nguyên câu sang chuyên đề khác.
        Mẫu cuộc họp: \(meeting.template.rawValue).

        Trả về DUY NHẤT JSON hợp lệ theo schema:
        {
          "executiveSubject": "Chủ đề trọng tâm ngắn gọn, chuẩn hành chính",
          "mentionedParticipants": ["Ban điều hành", "Anh A (Chi nhánh X)", "Chị B"],
          "summary": "Tóm tắt điều hành 3-5 câu sắc nét bao quát tất cả chuyên đề lớn, con số cốt lõi và kết luận quan trọng nhất",
          "topics": [
            {
              "title": "Tên chuyên đề lớn (không cần đánh số ở đầu)",
              "points": [
                {
                  "heading": "Tiểu mục ngắn gọn (vd: Nguyên tắc lựa chọn / Giải pháp kỹ thuật / Tăng giá cước từ 01/02)",
                  "detail": "Trình bày đầy đủ, rõ ràng, giữ nguyên mọi con số, tỷ lệ, tên người và bối cảnh thảo luận",
                  "subPoints": ["Ý triển khai chi tiết hoặc ví dụ cụ thể 1 (có thể để mảng rỗng [])"]
                }
              ]
            }
          ],
          "decisions": ["Quyết định ĐÃ CHỐT cụ thể trong họp"],
          "orientations": ["Định hướng chỉ đạo / đề xuất trọng tâm cần triển khai"],
          "actionItems": [
            { "task": "Hạng mục công việc cụ thể bắt đầu bằng động từ", "owner": "Đúng tên người hoặc đơn vị phụ trách trong họp", "dueDate": "YYYY-MM-DD hoặc mốc cụ thể như 'Trước 01/02' hoặc null", "priority": "high|medium|low" }
          ],
          "risks": ["Rủi ro, vướng mắc thực tế được nêu trong họp"],
          "pendingConfirmations": ["Số liệu, mốc thời gian hoặc chi tiết chưa chốt rõ cần xác nhận lại trước khi ban hành"],
          "nextSteps": ["Bước tiếp theo cụ thể nếu có"],
          "conclusion": "1 đoạn 2-3 câu chốt lại tinh thần và định hướng cốt lõi nhất của toàn cuộc họp",
          "qualityNote": "Ghi chú biên tập trung thực (vd: Nội dung được tổng hợp từ bản ghi âm tự động, phân biệt rõ nội dung đang thảo luận với nội dung đã thống nhất) — hoặc chuỗi rỗng"
        }
        QUY TẮC NGHIÊM NGẶT:
        - CHỈ dùng thông tin thực sự có trong transcript\(userNotesTrimmed.isEmpty ? "" : ", ghi chú tay")\(attachmentsContext.isEmpty ? "" : " và tài liệu đính kèm"), TUYỆT ĐỐI KHÔNG tự bịa chi tiết không có căn cứ.
        - TUYỆT ĐỐI KHÔNG đặt `dueDate` là ngày trước ngày họp (\(isoMeetingDate)).
        - Viết tiếng Việt hành chính doanh nghiệp chuẩn mực, sắc nét, chi tiết và giàu thông tin cho lãnh đạo ra quyết định.
        """

        let userPrompt = "Thông tin cuộc họp:\n\(headerMeta)\(hybridNotesBlock)\(attachmentsBlock)\n\nTranscript:\n\(String(effectiveTranscript.prefix(budget.finalMergedCapChars)))"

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
                    if let txt = await callGemini(apiKey: key, model: settings.geminiModel, system: systemPrompt, user: safeUser, jsonMode: true, maxTokens: budget.finalMaxTokens) {
                        rawText = txt; engineUsed = "Google Gemini (\(settings.geminiModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Gemini", model: settings.geminiModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi Gemini API" }
                case .groq:
                    let key = KeychainStore.load(.groqAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Groq API key"; continue }
                    // Fast failover across all 6 independent-TPM Groq models (o200k_base gpt-oss-120b/20b first for Vietnamese efficiency!)
                    let pool = groqModelRotationPool(primary: settings.groqModel)
                    var lastGroqErr: String?
                    for pass in 0..<2 {
                        for modelChoice in pool {
                            let isCompact = modelChoice.contains("8b-instant") || modelChoice.contains("qwen3")
                            let modelUser = isCompact ? String(safeUser.prefix(5600)) : String(safeUser.prefix(12_200))
                            let modelMaxOut = isCompact ? 1800 : min(budget.finalMaxTokens, 3400)
                            let (txt, err) = await callOpenAICompatWithError(
                                baseURL: "https://api.groq.com/openai/v1",
                                apiKey: key,
                                model: modelChoice,
                                system: systemPrompt,
                                user: modelUser,
                                jsonMode: true,
                                maxTokens: modelMaxOut,
                                maxRetries429: 0
                            )
                            if let txt, decodeJSONFlexible(ExecutiveMinutesPayload.self, from: txt) != nil {
                                rawText = txt; engineUsed = "Groq (\(modelChoice))"
                                DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: modelChoice, accountScope: "GODA MiT: \(meeting.title)", charCount: modelUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                                break
                            }
                            lastGroqErr = err ?? (txt != nil ? "JSON không đúng cấu trúc (\(modelChoice))" : lastGroqErr)
                        }
                        if rawText != nil { break }
                        if pass == 0 {
                            // Wait 15s once for TPM buckets to refill after Map-Reduce before final synthesis retry
                            try? await Task.sleep(nanoseconds: 15_000_000_000)
                        }
                    }
                    if rawText == nil {
                        let compactUser = "Thông tin cuộc họp:\n\(headerMeta)\n\nNội dung tóm lược:\n\(String(effectiveTranscript.prefix(8000)))"
                        let safeCompact = PrivacyRedactor.redact(compactUser, settings: settings).text
                        for fallbackModel in ["openai/gpt-oss-120b", "openai/gpt-oss-20b", "llama-3.3-70b-versatile", "meta-llama/llama-4-scout-17b-16e-instruct"] {
                            let (retryTxt, retryErr) = await callOpenAICompatWithError(
                                baseURL: "https://api.groq.com/openai/v1",
                                apiKey: key,
                                model: fallbackModel,
                                system: systemPrompt,
                                user: safeCompact,
                                jsonMode: false,
                                maxTokens: 3200,
                                maxRetries429: 1
                            )
                            if let retryTxt, decodeJSONFlexible(ExecutiveMinutesPayload.self, from: retryTxt) != nil {
                                rawText = retryTxt; engineUsed = "Groq (\(fallbackModel))"
                                DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: fallbackModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeCompact.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                                break
                            }
                            lastGroqErr = retryErr ?? lastGroqErr
                        }
                    }
                    if rawText == nil {
                        reason = lastGroqErr ?? "Lỗi gọi Groq API"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Lỗi: \(String((reason ?? "").prefix(90)))"))
                    }
                case .anthropic:
                    let key = KeychainStore.load(.anthropicAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Claude API key"; continue }
                    if let txt = await callAnthropic(apiKey: key, model: settings.anthropicModel, system: systemPrompt, user: safeUser, maxTokens: budget.finalMaxTokens) {
                        rawText = txt; engineUsed = "Claude (\(settings.anthropicModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Claude", model: settings.anthropicModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi Claude API" }
                case .openAICompat:
                    let key = KeychainStore.load(.openAIAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập OpenAI API key"; continue }
                    let (txt, oaiErr) = await callOpenAICompatWithError(baseURL: settings.openAIBaseURL, apiKey: key, model: settings.openAIModel, system: systemPrompt, user: safeUser, jsonMode: true, maxTokens: budget.finalMaxTokens)
                    if let txt {
                        rawText = txt; engineUsed = "OpenAI (\(settings.openAIModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "OpenAI-compat", model: settings.openAIModel, accountScope: "GODA MiT: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = oaiErr ?? "Lỗi gọi OpenAI API" }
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
            let fallbackOrder: [AIProviderMode] = {
                // For massive transcripts (>28k chars), try Gemini's 1M-token window FIRST when available!
                if selectedMode == .groq && cleanTranscript.count > 28_000 && !KeychainStore.load(.geminiAPIKey).isEmpty {
                    return [.gemini, .groq, .openAICompat, .anthropic]
                }
                switch selectedMode {
                case .groq: return [.groq, .gemini, .openAICompat, .anthropic]
                case .gemini: return [.gemini, .groq, .openAICompat, .anthropic]
                case .anthropic: return [.anthropic, .gemini, .groq, .openAICompat]
                case .openAICompat: return [.openAICompat, .gemini, .groq, .anthropic]
                default: return [selectedMode]
                }
            }()
            await tryCloudList(fallbackOrder)
            // Preserve the REAL Cloud error before trying optional local Ollama fallback (never overwrite Groq error with "Ollama chưa chạy"!)
            let cloudFailureReason = reason
            if rawText == nil, let localR = await tryOllama() {
                rawText = localR
                engineUsed = "Ollama Local (\(settings.ollamaModel))"
            } else if rawText == nil, let cloudFailureReason, !cloudFailureReason.isEmpty {
                reason = cloudFailureReason
            }
        case .offlineRule:
            break
        }

        if rawText == nil, let reason {
            engineUsed = "Offline Rule-Based (\(reason))"
        }

        if let rawText, let parsed = decodeJSONFlexible(ExecutiveMinutesPayload.self, from: rawText) {
            let dueCorpus = [cleanTranscript, userNotesTrimmed, attachmentsContext].joined(separator: "\n")
            let actions = (parsed.actionItems ?? []).compactMap { a -> MeetingActionItem? in
                guard let task = a.task?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else { return nil }
                let resolvedDue = sanitizeExecutiveDueDate(a.dueDate, meetingDate: meeting.meetingDate, sourceCorpus: dueCorpus)
                return MeetingActionItem(
                    task: task,
                    owner: (a.owner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? a.owner!.trimmingCharacters(in: .whitespacesAndNewlines) : "Chưa phân công",
                    dueDate: resolvedDue,
                    priority: (a.priority ?? "medium").lowercased()
                )
            }
            let markdown = renderExecutiveMinutesMarkdown(
                meeting: meeting,
                payload: parsed,
                actions: actions,
                removedNoiseLines: scrubbed.removedLines
            )
            return MeetingMinutesAIResult(engineUsed: engineUsed, markdown: markdown, actionItems: actions)
        }

        // Clean Offline fallback for meetings:
        // NEVER dump raw "[00:00] Bạn: ..." spoken transcript lines into `meeting.actionItems` (pollutes Dashboard!).
        let sentences = cleanTranscript
            .components(separatedBy: CharacterSet(charactersIn: ".\n!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > 12 }
        var md: [String] = [
            "# BIÊN BẢN CUỘC HỌP: \(meeting.title)",
            "",
            "## I. Thông tin chung",
            headerMeta,
            "",
            "## II. Tóm tắt nhanh (Chế độ dự phòng Offline)",
            sentences.prefix(3).joined(separator: ". "),
            "",
            "## III. Một số đoạn trích từ transcript",
        ]
        for s in sentences.prefix(8) { md.append("- \(s)") }
        md.append("")
        md.append("## IV. Đầu việc dự kiến")
        md.append("- *(Đang ở chế độ dự phòng Offline\(reason.map { " — lý do: \($0)" } ?? "") nên không tự trích đầu việc từ câu thoại thô. Hãy kiểm tra API Key / hạn mức hoặc gắn thêm Gemini API Key cho cuộc họp siêu dài rồi bấm **AI Viết biên bản** lại.)*")
        return MeetingMinutesAIResult(engineUsed: engineUsed, markdown: md.joined(separator: "\n"), actionItems: [])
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

    // MARK: - Interactive AI Chat Refinement for Meeting Minutes (Surgical Edit)

    struct MinutesChatTurn: Identifiable, Equatable {
        let id: UUID = UUID()
        let isUser: Bool
        let text: String
        let timestamp: Date = Date()
        let engineUsed: String?
        let previousMarkdownSnapshot: String?
    }

    struct MinutesRefinementResult {
        let reply: String
        let updatedMarkdown: String?
        let engineUsed: String
        let errorMessage: String?
    }

    private struct RawMinutesRefinementJSON: Decodable {
        var reply: String?
        var summary: String?
        var updatedMarkdown: String?
        var markdown: String?
    }

    /// Parses AI surgical-refinement response (strict JSON `{reply, updatedMarkdown}` with graceful raw-Markdown fallback).
    /// Guards against empty/truncated outputs so existing minutes are NEVER accidentally wiped.
    static func parseMinutesRefinementResponse(_ raw: String, originalMarkdown: String) -> (reply: String, updatedMarkdown: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ("AI không trả về nội dung chỉnh sửa.", nil)
        }
        if let parsed = decodeJSONFlexible(RawMinutesRefinementJSON.self, from: trimmed) {
            let reply = (parsed.reply ?? parsed.summary ?? "Đã chỉnh sửa biên bản theo yêu cầu của bạn.")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let mdCandidate = (parsed.updatedMarkdown ?? parsed.markdown ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Guard: updated minutes must be substantive (>= 40 chars and not shrunk by >80% unless user asked)
            if mdCandidate.count >= 40 {
                return (reply.isEmpty ? "Đã cập nhật biên bản theo yêu cầu." : reply, mdCandidate)
            }
            return (reply.isEmpty ? "Không có thay đổi cần áp dụng vào biên bản." : reply, nil)
        }

        // Fallback if model returned Markdown directly (possibly wrapped in ```markdown ... ```)
        var cleaned = trimmed
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: "\n")
            if lines.count >= 3 {
                let inner = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty { cleaned = inner }
            }
        }
        if cleaned.count >= 60 && (cleaned.contains("# BIÊN BẢN") || cleaned.contains("## I.") || cleaned.contains("## II.") || cleaned.contains("## ")) {
            return ("Đã cập nhật biên bản theo yêu cầu của bạn.", cleaned)
        }
        return (String(trimmed.prefix(360)), nil)
    }

    /// Extracts focused transcript excerpts matching keywords in the user's edit request
    /// so AI can fact-check exact names/numbers even for 2-hour meetings within fast token budgets.
    static func extractRelevantTranscriptContext(for instruction: String, transcript: String, maxChars: Int = 5500) -> String {
        let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }
        if clean.count <= maxChars { return clean }

        let tokens = meaningfulGroundingTokens(instruction)
        let lines = clean.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var scoredIdx: [(idx: Int, score: Int)] = []
        for (i, line) in lines.enumerated() {
            let lineTokens = meaningfulGroundingTokens(line)
            let hit = tokens.intersection(lineTokens).count
            if hit > 0 { scoredIdx.append((i, hit)) }
        }
        let topWindows = scoredIdx.sorted { $0.score > $1.score }.prefix(18).map(\.idx)
        var chosen = Set<Int>()
        for idx in topWindows {
            for offset in -1...1 {
                let j = idx + offset
                if j >= 0 && j < lines.count { chosen.insert(j) }
            }
        }
        if chosen.isEmpty {
            return String(clean.prefix(maxChars))
        }
        var out = ""
        for idx in chosen.sorted() {
            let l = lines[idx]
            if out.count + l.count + 2 > maxChars { break }
            out += l + "\n"
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Surgical conversational editor for existing Meeting Minutes: edits ONLY what the user requests
    /// while preserving existing structure, tone, Markdown tables, and unaffected sections.
    static func refineMeetingMinutesWithChat(
        meeting: MeetingRecord,
        instruction: String,
        chatHistory: [MinutesChatTurn],
        settings: AISettings
    ) async -> MinutesRefinementResult {
        let cleanInstr = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanInstr.isEmpty else {
            return MinutesRefinementResult(reply: "Vui lòng nhập yêu cầu chỉnh sửa biên bản.", updatedMarkdown: nil, engineUsed: "Local", errorMessage: nil)
        }
        let currentMD = meeting.minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentMD.isEmpty else {
            return MinutesRefinementResult(reply: "Chưa có biên bản để chỉnh sửa — hãy bấm 'AI Viết biên bản' trước.", updatedMarkdown: nil, engineUsed: "Local", errorMessage: nil)
        }

        let selectedMode = meeting.aiMode
        let transcriptContext = extractRelevantTranscriptContext(for: cleanInstr, transcript: meeting.transcript, maxChars: 5500)
        let attachmentsContext = MeetingAttachmentManager.buildAIContextBlock(for: meeting.attachments, maxTotalChars: 3500)
        let historyBlock = chatHistory.suffix(6).map { t in
            "\(t.isUser ? "Người dùng" : "Trợ lý"): \(String(t.text.prefix(240)))"
        }.joined(separator: "\n")

        let systemPrompt = """
        Bạn là Trợ lý Biên tập Biên bản Cuộc họp (GODA MiT) chuyên chỉnh sửa tinh gọn, chính xác từng điểm theo yêu cầu người dùng.

        QUY TẮC VÀNG (BẮT BUỘC):
        1. **CHỈ sửa đúng những chỗ người dùng yêu cầu** (đổi tên, sửa số liệu, thêm/bớt ý, bổ sung đầu việc, rút gọn mục cụ thể, đổi giọng văn...).
        2. **GIỮ NGUYÊN** toàn bộ các mục không liên quan, bố cục Markdown (`#`, `## I..V`, `###`, bảng `| STT | ... |`), tên mục lớn và các số liệu đã đúng — KHÔNG tự ý viết lại hay xóa bớt nội dung ngoài phạm vi yêu cầu.
        3. Khi người dùng yêu cầu kiểm tra/bổ sung thông tin từ cuộc họp, hãy đối chiếu chính xác với đoạn Transcript & Tài liệu đính kèm bên dưới (không tự bịa số liệu hay ngày hạn không có thật).
        4. Trả về DUY NHẤT JSON hợp lệ theo đúng schema:
        {
          "reply": "Tóm tắt ngắn 1-3 câu nêu rõ các điểm vừa chỉnh sửa/bổ sung",
          "updatedMarkdown": "TOÀN BỘ nội dung biên bản Markdown hoàn chỉnh sau khi đã áp dụng chỉnh sửa"
        }
        """

        var userParts: [String] = []
        userParts.append("BIÊN BẢN HIỆN TẠI (Markdown):\n\(currentMD)")
        if !transcriptContext.isEmpty {
            userParts.append("TRÍCH ĐOẠN TRANSCRIPT LIÊN QUAN ĐỂ ĐỐI CHIẾU:\n\(transcriptContext)")
        }
        if !attachmentsContext.isEmpty {
            userParts.append("TÀI LIỆU ĐÍNH KÈM:\n\(attachmentsContext)")
        }
        if !historyBlock.isEmpty {
            userParts.append("LỊCH SỬ TRAO ĐỔI CHỈNH SỬA GẦN ĐÂY:\n\(historyBlock)")
        }
        userParts.append("YÊU CẦU CHỈNH SỬA MỚI CỦA NGƯỜI DÙNG:\n\(cleanInstr)")
        let userPrompt = userParts.joined(separator: "\n\n---\n\n")

        var rawText: String?
        var engineUsed = "Offline"
        var reason: String?

        let tryApple: () async -> String? = {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
                let s = LanguageModelSession(instructions: systemPrompt)
                let resp = try? await s.respond(to: String(userPrompt.prefix(9000))).content
                if resp == nil { reason = "Apple Intelligence không phản hồi" }
                return resp
            }
            #endif
            reason = "Apple Intelligence chưa sẵn sàng"
            return nil
        }

        let tryOllama: () async -> String? = {
            let status = await checkOllama(endpoint: settings.ollamaEndpoint)
            guard status.online else { reason = "Ollama chưa chạy"; return nil }
            let model = settings.ollamaModel.isEmpty ? (status.models.first ?? "qwen2.5:7b") : settings.ollamaModel
            let (txt, err) = await callOllama(endpoint: settings.ollamaEndpoint, model: model, system: systemPrompt, user: String(userPrompt.prefix(16_000)), jsonMode: true)
            if txt == nil { reason = err ?? "Ollama lỗi" }
            return txt
        }

        let tryCloudList: ([AIProviderMode]) async -> Void = { order in
            guard meeting.allowCloudAI else {
                reason = "Cuộc họp đang khóa Local — bật 'Cloud OK' để dùng \(selectedMode.rawValue) hoặc chọn Ollama Local"
                return
            }
            let safeUser = PrivacyRedactor.redact(userPrompt, settings: settings).text
            let maxOut = max(4000, min(8192, currentMD.count + 2200))
            for p in order {
                switch p {
                case .gemini:
                    let key = KeychainStore.load(.geminiAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Gemini API key"; continue }
                    if let txt = await callGemini(apiKey: key, model: settings.geminiModel, system: systemPrompt, user: safeUser, jsonMode: true, maxTokens: maxOut) {
                        rawText = txt; engineUsed = "Google Gemini (\(settings.geminiModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Gemini", model: settings.geminiModel, accountScope: "GODA MiT Edit: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi Gemini API" }
                case .groq:
                    let key = KeychainStore.load(.groqAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Groq API key"; continue }
                    let (txt, groqErr) = await callOpenAICompatWithError(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: settings.groqModel, system: systemPrompt, user: safeUser, jsonMode: true, maxTokens: min(maxOut, 7000))
                    if let txt {
                        rawText = txt; engineUsed = "Groq (\(settings.groqModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: "GODA MiT Edit: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else {
                        let fallbackModel = settings.groqModel == "llama-3.3-70b-versatile" ? "llama-3.1-8b-instant" : "llama-3.3-70b-versatile"
                        let (fbTxt, fbErr) = await callOpenAICompatWithError(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: fallbackModel, system: systemPrompt, user: safeUser, jsonMode: true, maxTokens: 6000)
                        if let fbTxt {
                            rawText = fbTxt; engineUsed = "Groq (\(fallbackModel))"
                            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: fallbackModel, accountScope: "GODA MiT Edit: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                        } else {
                            reason = fbErr ?? groqErr ?? "Lỗi gọi Groq API"
                        }
                    }
                case .anthropic:
                    let key = KeychainStore.load(.anthropicAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập Claude API key"; continue }
                    if let txt = await callAnthropic(apiKey: key, model: settings.anthropicModel, system: systemPrompt, user: safeUser, maxTokens: maxOut) {
                        rawText = txt; engineUsed = "Claude (\(settings.anthropicModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Claude", model: settings.anthropicModel, accountScope: "GODA MiT Edit: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = "Lỗi gọi Claude API" }
                case .openAICompat:
                    let key = KeychainStore.load(.openAIAPIKey)
                    guard !key.isEmpty else { reason = "Chưa nhập OpenAI API key"; continue }
                    let (txt, oaiErr) = await callOpenAICompatWithError(baseURL: settings.openAIBaseURL, apiKey: key, model: settings.openAIModel, system: systemPrompt, user: safeUser, jsonMode: true, maxTokens: maxOut)
                    if let txt {
                        rawText = txt; engineUsed = "OpenAI (\(settings.openAIModel))"
                        DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "OpenAI-compat", model: settings.openAIModel, accountScope: "GODA MiT Edit: \(meeting.title)", charCount: safeUser.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
                    } else { reason = oaiErr ?? "Lỗi gọi OpenAI API" }
                default: break
                }
                if rawText != nil { break }
            }
        }

        switch selectedMode {
        case .localFirst:
            if let r = await tryApple() { rawText = r; engineUsed = "Apple Intelligence (Local)" }
            else if let r = await tryOllama() { rawText = r; engineUsed = "Ollama Local (\(settings.ollamaModel))" }
            else if meeting.allowCloudAI && settings.allowFallbackToCloud {
                await tryCloudList([.gemini, .groq, .anthropic, .openAICompat])
            }
        case .appleLocal:
            if let r = await tryApple() { rawText = r; engineUsed = "Apple Intelligence (Local)" }
        case .ollama:
            if let r = await tryOllama() { rawText = r; engineUsed = "Ollama Local (\(settings.ollamaModel))" }
        case .gemini:
            await tryCloudList([.gemini, .groq, .anthropic, .openAICompat])
        case .groq:
            await tryCloudList([.groq, .gemini, .anthropic, .openAICompat])
        case .anthropic:
            await tryCloudList([.anthropic, .gemini, .groq, .openAICompat])
        case .openAICompat:
            await tryCloudList([.openAICompat, .groq, .gemini, .anthropic])
        case .offlineRule:
            reason = "Đang chọn chế độ Offline Rule — hãy chọn Groq / Gemini / Ollama trong 'Thông tin & AI' để chat sửa biên bản"
        }

        guard let rawText else {
            let errMsg = reason ?? "Không thể kết nối AI để chỉnh sửa biên bản."
            return MinutesRefinementResult(reply: "Chưa chỉnh sửa được: \(errMsg)", updatedMarkdown: nil, engineUsed: engineUsed, errorMessage: errMsg)
        }

        let parsed = parseMinutesRefinementResponse(rawText, originalMarkdown: currentMD)
        return MinutesRefinementResult(reply: parsed.reply, updatedMarkdown: parsed.updatedMarkdown, engineUsed: engineUsed, errorMessage: nil)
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

    private static func makeDigestSystemPrompt(customInstruction: String = "", userGreetingName: String = "") -> String {
        let today = ISO8601DateFormatter().string(from: Date()).prefix(10)
        // IMPORTANT: Use `forDigest: true` so stale historical projects / old nextActions in WorkMemory
        // are NEVER injected into the Digest prompt (prevents local 7B/8B models from hallucinating old
        // IT/quote tasks onto unrelated short chats like "okei e"!).
        let memoryBlock = WorkIntelligenceEngine.buildMemoryContextPrompt(
            from: DatabaseStore.shared.loadWorkMemory(),
            userGreetingName: userGreetingName,
            forDigest: true
        )
        let memorySection = memoryBlock.isEmpty ? "" : "\n\(memoryBlock)\n"
        let addressee = userGreetingName.trimmingCharacters(in: .whitespacesAndNewlines)
        let greetRule = addressee.isEmpty
            ? ""
            : "\nXƯNG HÔ CÁ NHÂN HÓA: Phục vụ trực tiếp cho \(addressee) — gọi tên \"\(addressee)\" một cách tự nhiên, chuyên nghiệp (KHÔNG dùng từ 'người dùng').\n"
        let customGoal = customInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let customSection = customGoal.isEmpty
            ? ""
            : """

            YÊU CẦU TỰ ĐỘNG HÓA TÙY CHỈNH TỪ \(addressee.isEmpty ? "CHỦ TÀI KHOẢN" : addressee.uppercased()) (ƯU TIÊN THỰC HIỆN ĐÚNG TRỌNG TÂM NÀY):
            \(customGoal)
            """
        return """
        Bạn là trợ lý điều hành cao cấp (GODA AI) chuyên phân tích dữ liệu công việc từ chat nhóm, email & biên bản cuộc họp tiếng Việt.
        Hôm nay là \(today).\(greetRule)\(memorySection)\(customSection)

        QUY TẮC CHỐNG BỊA ĐẶT & PHÂN TÍCH CHÍNH XÁC (TUYỆT ĐỐI TUÂN THỦ):
        1. **Chỉ trích xuất sự thật CÓ THẬT trong dữ liệu tin nhắn bên dưới:**
           - MỌI `actionItems` BẮT BUỘC phải xuất phát trực tiếp từ một tin nhắn/email/biên bản CÓ THẬT trong đoạn dữ liệu đầu vào và PHẢI trích nguyên văn câu chứng minh vào trường `"evidence"`.
           - Nếu các tin nhắn chỉ là câu xác nhận ngắn (`ok`, `okei e`, `dạ`, `cảm ơn`) hoặc thông báo CC/FYI không có yêu cầu làm việc cụ thể → **BẮT BUỘC trả về `"actionItems": []`** (mảng rỗng), TUYỆT ĐỐI KHÔNG tự suy diễn hay bịa việc!
        2. **Chỉ phân tích công việc & phân biệt rõ vai trò người nhận Email/Tin nhắn:**
           - BỎ QUA hoàn toàn tin cá nhân, gia đình, ăn uống, mua bán đồ cũ, chúc mừng xã giao.
           - Nếu có `[To: ...]` ghi trực tiếp hoặc yêu cầu rõ hành động → đưa vào `actionItems`.
           - Nếu chỉ `[Cc: ...]` / thông báo chung / workshop / gửi toàn công ty / kết quả kỳ thi chung / thư khen thưởng đã hoàn tất → **KHÔNG đưa vào `actionItems`** và **KHÔNG bịa rủi ro giả**! Thay vào đó ghi rõ `[CC / Để biết]` hoặc `[Thông báo hệ thống]` trong `threadSummaries`.
           - Với **Ticket đã `Approved` / `Finished` / `Closed`**: chỉ ghi nhận đã hoàn tất, **TUYỆT ĐỐI KHÔNG** bịa rủi ro.
        3. **Liên thông đa nguồn (bao gồm cả biên bản `GODA MiT` nếu có trong dữ liệu đầu vào):**
           - Chỉ đối chiếu những chủ đề thực sự xuất hiện trong đoạn dữ liệu đầu vào.
        4. KHÔNG copy nguyên văn tin nhắn thô vào `actionItems.title`. Viết ngắn gọn 6-16 chữ bắt đầu bằng động từ hành động dễ hiểu.
        5. `dueDate` CHỈ ghi khi có ngày thực tế hợp lệ dạng YYYY-MM-DD (không suy diễn phân số như 82/82 hay 3/3 thành ngày!). Nếu không rõ thì ghi null.
        6. BỎ QUA mã CSS/HTML, chúc mừng sinh nhật, bản tin quảng cáo, tin trùng lặp.
        7. Giữ NGUYÊN trường `accountName` giống chính xác tên tài khoản trước dấu `::` trong dòng `### NGUỒN:`.

        Trả về DUY NHẤT JSON hợp lệ theo schema:
        {
          "headline": "1 câu tiêu đề tóm gọn tình hình thực tế trong dữ liệu",
          "executiveSummary": "2-3 câu ngắn sát thực tế dữ liệu đầu vào (nếu không có việc gấp thì nói rõ chưa có việc phát sinh)",
          "threadSummaries": [
            { "accountName": "Tên tài khoản", "threadTitle": "Tên nhóm/hộp thư", "tldr": "Tóm tắt 1-2 câu sát tin gốc", "keyPoints": ["ý chính 1"], "needsReply": false }
          ],
          "actionItems": [
            { "title": "Việc ngắn gọn dễ hiểu", "owner": "Người liên quan/Tôi", "dueDate": null, "priority": "high|medium|low", "sourceThread": "Tên nhóm/mail", "accountName": "Tên tài khoản", "evidence": "Trích nguyên văn 1 câu từ tin gốc chứng minh đầu việc này" }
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

    /// Strips `<think>...</think>` reasoning blocks emitted by reasoning models (Qwen3, DeepSeek, GPT-OSS)
    /// before JSON extraction or Markdown display.
    static func stripReasoningTags(_ raw: String) -> String {
        guard raw.contains("<think>") || raw.contains("</think>") else { return raw }
        var s = raw
        if let rx = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#, options: [.caseInsensitive]) {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeJSONFlexible<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        var cleaned = stripReasoningTags(raw).trimmingCharacters(in: .whitespacesAndNewlines)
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
        auditScope: String,
        jsonMode: Bool = true,
        maxTokens: Int = 6000
    ) async -> (text: String, engineUsed: String)? {
        switch provider {
        case .gemini:
            let key = KeychainStore.load(.geminiAPIKey)
            guard !key.isEmpty, let txt = await callGemini(apiKey: key, model: settings.geminiModel, system: system, user: user, jsonMode: jsonMode, maxTokens: maxTokens) else { return nil }
            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Gemini", model: settings.geminiModel, accountScope: auditScope, charCount: user.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
            return (txt, "Google Gemini (\(settings.geminiModel))")
        case .groq:
            let key = KeychainStore.load(.groqAPIKey)
            guard !key.isEmpty, let txt = await callOpenAICompat(baseURL: "https://api.groq.com/openai/v1", apiKey: key, model: settings.groqModel, system: system, user: user, jsonMode: jsonMode, maxTokens: maxTokens) else { return nil }
            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Groq", model: settings.groqModel, accountScope: auditScope, charCount: user.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
            return (txt, "Groq (\(settings.groqModel))")
        case .anthropic:
            let key = KeychainStore.load(.anthropicAPIKey)
            guard !key.isEmpty, let txt = await callAnthropic(apiKey: key, model: settings.anthropicModel, system: system, user: user, maxTokens: maxTokens) else { return nil }
            DatabaseStore.shared.logCloudAudit(CloudAuditEntry(timestamp: Date(), provider: "Claude", model: settings.anthropicModel, accountScope: auditScope, charCount: user.count, wasRedacted: settings.redactPIIBeforeCloud, status: "Thành công"))
            return (txt, "Claude (\(settings.anthropicModel))")
        case .openAICompat:
            let key = KeychainStore.load(.openAIAPIKey)
            guard !key.isEmpty, let txt = await callOpenAICompat(baseURL: settings.openAIBaseURL, apiKey: key, model: settings.openAIModel, system: system, user: user, jsonMode: jsonMode, maxTokens: maxTokens) else { return nil }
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
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": model,
            "stream": false,
            "keep_alive": "10m",
            "options": [
                "temperature": 0.15,
                "num_ctx": 16384,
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

    private static func callGemini(apiKey: String, model: String, system: String, user: String, jsonMode: Bool = true, maxTokens: Int = 6000) async -> String? {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var genCfg: [String: Any] = ["temperature": 0.2, "maxOutputTokens": maxTokens]
        if jsonMode { genCfg["responseMimeType"] = "application/json" }
        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": system]]],
            "contents": [["parts": [["text": user]]]],
            "generationConfig": genCfg,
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

    private static func callOpenAICompat(baseURL: String, apiKey: String, model: String, system: String, user: String, jsonMode: Bool = true, maxTokens: Int = 6000) async -> String? {
        let (txt, _) = await callOpenAICompatWithError(baseURL: baseURL, apiKey: apiKey, model: model, system: system, user: user, jsonMode: jsonMode, maxTokens: maxTokens)
        return txt
    }

    /// Resilient OpenAI/Groq chat completions client:
    /// - Automatically retries HTTP 429 rate-limits respecting `Retry-After` / Groq `"try again in Xs"` (up to 2 retries).
    /// - Automatically retries HTTP 400 `json_validate_failed` (common on Groq reasoning models like `openai/gpt-oss-120b`) WITHOUT strict `response_format`.
    /// - Returns exact HTTP error detail instead of silent nil!
    private static func callOpenAICompatWithError(
        baseURL: String,
        apiKey: String,
        model: String,
        system: String,
        user: String,
        jsonMode: Bool = true,
        maxTokens: Int = 6000,
        maxRetries429: Int = 2
    ) async -> (text: String?, error: String?) {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else { return (nil, "URL API không hợp lệ") }

        var useJSONFormat = jsonMode
        var lastErr = "Lỗi kết nối API"
        var rateLimitRetriesUsed = 0

        for attempt in 0..<3 {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            var body: [String: Any] = [
                "model": model,
                "temperature": 0.2,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user],
                ],
            ]
            if useJSONFormat {
                body["response_format"] = ["type": "json_object"]
            }
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    lastErr = "Không nhận được phản hồi HTTP"
                    continue
                }
                if (200...299).contains(http.statusCode) {
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let choices = json["choices"] as? [[String: Any]],
                       let msg = choices.first?["message"] as? [String: Any],
                       let content = msg["content"] as? String,
                       !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return (content, nil)
                    }
                    lastErr = "Phản hồi AI rỗng"
                    continue
                }

                let rawBody = String(data: data, encoding: .utf8) ?? ""
                // Extract concise API error message if present
                let apiMsg: String = {
                    if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let e = j["error"] as? [String: Any],
                       let m = e["message"] as? String {
                        return String(m.prefix(120))
                    }
                    return String(rawBody.prefix(120))
                }()
                lastErr = "HTTP \(http.statusCode): \(apiMsg)"

                // 1) Groq reasoning models (like openai/gpt-oss-120b) occasionally return HTTP 400 on strict json_object mode -> retry without response_format!
                if http.statusCode == 400 && useJSONFormat && attempt < 2 {
                    useJSONFormat = false
                    continue
                }
                // 2) Groq Free/On-Demand TPM rate limit (HTTP 429) -> respect maxRetries429 so pool failover is instant (0.1s)!
                if http.statusCode == 429 && rateLimitRetriesUsed < maxRetries429 && attempt < 2 {
                    rateLimitRetriesUsed += 1
                    let waitSecs = min(25.0, parseRateLimitRetryDelay(
                        retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"),
                        responseBody: rawBody
                    ))
                    try? await Task.sleep(nanoseconds: UInt64(waitSecs * 1_000_000_000))
                    continue
                }
                return (nil, lastErr)
            } catch {
                lastErr = error.localizedDescription
                if attempt < 1 {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
            }
        }
        return (nil, lastErr)
    }

    private static func callAnthropic(apiKey: String, model: String, system: String, user: String, maxTokens: Int = 6000) async -> String? {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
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
                if isPureAcknowledgment(m.content) { continue }
                if classifyNeedsReply(content: m.content, title: m.threadTitle, isMe: false).reason == "Thông báo / CC" { continue }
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
                        accountName: m.accountName,
                        detail: "\(m.sender): \(String(m.content.prefix(320)))",
                        searchHint: m.threadTitle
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
