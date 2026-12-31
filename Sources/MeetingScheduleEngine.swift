import AppKit
import EventKit
import Foundation
import Vision

/// Smart Meeting Scheduler Engine for GODA MiT:
/// - Parses pasted chat/email invites, meeting URLs, and Vision-OCR screenshots into structured `ScheduledMeeting`s
/// - Syncs native macOS Calendars (EventKit: Google Calendar, Outlook/Exchange, iCloud) & remote `.ics` feeds
/// - Scans captured chat/email messages in GODA Chat for meeting invites
/// - Detects time overlaps/conflicts across all schedules and recommends conflict-free time slots
enum MeetingScheduleEngine {
    struct ScheduleConflict: Identifiable, Hashable {
        var id: String { "\(meetingID.uuidString)-\(otherID.uuidString)" }
        let meetingID: UUID
        let otherID: UUID
        let otherTitle: String
        let otherRangeText: String
        let overlapMinutes: Int
    }

    struct SuggestedSlot: Identifiable, Hashable {
        var id: String { "\(Int(startAt.timeIntervalSince1970))-\(Int(endAt.timeIntervalSince1970))" }
        let startAt: Date
        let endAt: Date
        let label: String
    }

    // MARK: - Meeting URL & Platform Extraction

    static func extractMeetingLink(from text: String) -> (url: String?, platform: MeetingPlatform) {
        let lower = text.lowercased()
        // Restrict URL characters to ASCII printable URL chars so glued Vietnamese text (e.g. `adhoc=1MeetCuộc`) never contaminates the URL!
        let urlPattern = #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#
        var urls: [String] = []
        if let rx = try? NSRegularExpression(pattern: urlPattern, options: [.caseInsensitive]) {
            let ns = text as NSString
            urls = rx.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
                var u = ns.substring(with: $0.range).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
                // Strip Zalo link-card glued suffix like `...adhoc=1MeetCuộc` where ASCII letters ("MeetCu") stick right after `adhoc=1`
                if u.lowercased().contains("meet.google.com/") {
                    u = u.replacingOccurrences(of: #"(adhoc=\d+)[A-Za-z]+$"#, with: "$1", options: .regularExpression)
                }
                return u
            }
        }

        // Prioritize dedicated conferencing links first
        for u in urls {
            let lu = u.lowercased()
            if lu.contains("meet.google.com/") { return (u, .googleMeet) }
            if lu.contains("teams.microsoft.com/") || lu.contains("teams.live.com/") { return (u, .msTeams) }
            if lu.contains("zoom.us/") || lu.contains("zoom.com/") { return (u, .zoom) }
            if lu.contains("webex.com/") { return (u, .webex) }
            if lu.contains("onmeeting") || lu.contains("meet.fpt") || lu.contains("chat.fpt.com") { return (u, .fptChat) }
            if lu.contains("zalo.me/") || lu.contains("chat.zalo.me/") { return (u, .zalo) }
            if lu.contains("meet.jit.si/") || lu.contains("larksuite.com/vc") { return (u, .other) }
        }

        // Fallback: platform keywords even without URL
        if lower.contains("webex") {
            return (urls.first, .webex)
        }
        if lower.contains("google meet") || lower.contains("gg meet") || lower.contains("gmeet") {
            return (urls.first, .googleMeet)
        }
        if lower.contains("ms teams") || lower.contains("microsoft teams") || lower.contains("hop teams") || lower.contains("họp teams") {
            return (urls.first, .msTeams)
        }
        if lower.contains("zoom") {
            return (urls.first, .zoom)
        }
        if lower.contains("zalo") {
            return (urls.first, .zalo)
        }
        if lower.contains("onmeeting") || lower.contains("fpt") {
            return (urls.first, .fptChat)
        }
        if lower.contains("phòng họp") || lower.contains("trực tiếp") || lower.contains("offline") || lower.contains("tại văn phòng") || lower.contains("tầng ") {
            return (nil, .inPerson)
        }
        return (urls.first, urls.isEmpty ? .other : .other)
    }

    // MARK: - Vision OCR for Calendar / Chat Screenshots

    static func extractTextFromImage(_ image: NSImage) -> String {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = ["vi-VN", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return ""
        }
    }

    static func extractTextFromImageURL(_ url: URL) -> String {
        guard let img = NSImage(contentsOf: url) else { return "" }
        return extractTextFromImage(img)
    }

    // MARK: - Vietnamese Natural-Language Rule-Based Invite Parser (+ AI Enhancement)

    static func parseInviteRuleBased(
        text: String,
        referenceDate: Date = Date(),
        source: ScheduledMeetingSource = .manual,
        defaultRemindMinutes: Int = 5
    ) -> ScheduledMeeting {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cal = Calendar.current
        let lower = cleaned.lowercased()

        // 1) Extract meeting link & platform
        let linkInfo = extractMeetingLink(from: cleaned)

        // 2) Extract date (relative VN phrases or explicit dd/mm(/yyyy) or yyyy-mm-dd)
        var targetDay = referenceDate
        var explicitDateFound = false

        if let rxISO = try? NSRegularExpression(pattern: #"\b(202\d)-(\d{1,2})-(\d{1,2})\b"#),
           let m = rxISO.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
           let yr = Range(m.range(at: 1), in: cleaned).flatMap({ Int(cleaned[$0]) }),
           let mo = Range(m.range(at: 2), in: cleaned).flatMap({ Int(cleaned[$0]) }),
           let dy = Range(m.range(at: 3), in: cleaned).flatMap({ Int(cleaned[$0]) }),
           (1...12).contains(mo), (1...31).contains(dy),
           let d = cal.date(from: DateComponents(year: yr, month: mo, day: dy)) {
            targetDay = d
            explicitDateFound = true
        } else if let rxVN = try? NSRegularExpression(pattern: #"(?:ngày\s*)?(\d{1,2})\s*[/\-]\s*(\d{1,2})(?:\s*[/\-]\s*(202\d))?"#, options: [.caseInsensitive]),
                  let m = rxVN.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
                  let dy = Range(m.range(at: 1), in: cleaned).flatMap({ Int(cleaned[$0]) }),
                  let mo = Range(m.range(at: 2), in: cleaned).flatMap({ Int(cleaned[$0]) }),
                  (1...31).contains(dy), (1...12).contains(mo) {
            let yr = Range(m.range(at: 3), in: cleaned).flatMap { Int(cleaned[$0]) } ?? cal.component(.year, from: referenceDate)
            if let d = cal.date(from: DateComponents(year: yr, month: mo, day: dy)) {
                targetDay = d
                explicitDateFound = true
            }
        } else if let rxThang = try? NSRegularExpression(pattern: #"ngày\s+(\d{1,2})\s+tháng\s+(\d{1,2})(?:\s+năm\s+(202\d))?"#, options: [.caseInsensitive]),
                  let m = rxThang.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
                  let dy = Range(m.range(at: 1), in: cleaned).flatMap({ Int(cleaned[$0]) }),
                  let mo = Range(m.range(at: 2), in: cleaned).flatMap({ Int(cleaned[$0]) }),
                  (1...31).contains(dy), (1...12).contains(mo) {
            let yr = Range(m.range(at: 3), in: cleaned).flatMap { Int(cleaned[$0]) } ?? cal.component(.year, from: referenceDate)
            if let d = cal.date(from: DateComponents(year: yr, month: mo, day: dy)) {
                targetDay = d
                explicitDateFound = true
            }
        }

        if !explicitDateFound {
            if lower.contains("ngày kia") || lower.contains("ngày mốt") || lower.contains(" mốt ") {
                targetDay = cal.date(byAdding: .day, value: 2, to: referenceDate) ?? referenceDate
                explicitDateFound = true
            } else if lower.contains("ngày mai") || lower.contains("sáng mai") || lower.contains("chiều mai") || lower.contains("tối mai") || lower.hasPrefix("mai ") || lower.contains(" mai ") {
                targetDay = cal.date(byAdding: .day, value: 1, to: referenceDate) ?? referenceDate
                explicitDateFound = true
            } else if lower.contains("hôm nay") || lower.contains("chiều nay") || lower.contains("sáng nay") || lower.contains("tối nay") {
                targetDay = referenceDate
                explicitDateFound = true
            } else if let wd = extractVietnameseWeekday(from: lower) {
                let isNextWeek = lower.contains("tuần sau") || lower.contains("tuần tới")
                targetDay = nextDateForWeekday(wd, from: referenceDate, forceNextWeek: isNextWeek)
                explicitDateFound = true
            }
        }

        // 3) Extract start/end time (`9h30 - 11h00`, `14:00-15:30`, `9h30`, `2h chiều`, `10:15 AM`)
        var startHour = cal.component(.hour, from: referenceDate) + 1
        var startMin = 0
        var endHour: Int? = nil
        var endMin: Int? = nil
        var foundTime = false

        let rangePat = #"(\d{1,2})\s*(?:h|g|:)\s*(\d{0,2})\s*(am|pm|sáng|chiều|tối)?\s*(?:-|–|—|đến|tới|to)\s*(\d{1,2})\s*(?:h|g|:)\s*(\d{0,2})\s*(am|pm|sáng|chiều|tối)?"#
        if let rx = try? NSRegularExpression(pattern: rangePat, options: [.caseInsensitive]),
           let m = rx.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
           let h1 = Range(m.range(at: 1), in: cleaned).flatMap({ Int(cleaned[$0]) }),
           let h2 = Range(m.range(at: 4), in: cleaned).flatMap({ Int(cleaned[$0]) }),
           (0...23).contains(h1), (0...23).contains(h2) {
            let m1 = Range(m.range(at: 2), in: cleaned).flatMap { Int(cleaned[$0]) } ?? 0
            let m2 = Range(m.range(at: 5), in: cleaned).flatMap { Int(cleaned[$0]) } ?? 0
            let p1 = Range(m.range(at: 3), in: cleaned).map { String(cleaned[$0]).lowercased() } ?? ""
            let p2 = Range(m.range(at: 6), in: cleaned).map { String(cleaned[$0]).lowercased() } ?? ""
            startHour = adjustHourForPeriod(h1, period: p1.isEmpty ? inferPeriodHint(lower) : p1)
            startMin = min(59, max(0, m1))
            endHour = adjustHourForPeriod(h2, period: p2.isEmpty ? p1 : p2)
            endMin = min(59, max(0, m2))
            if let eh = endHour, eh < startHour && eh <= 11 { endHour = eh + 12 }
            foundTime = true
        } else {
            let singlePat = #"(?:lúc\s*|vào\s*)?(\d{1,2})\s*(?:h|g|:)\s*(\d{0,2})\s*(am|pm|sáng|chiều|tối)?"#
            if let rx = try? NSRegularExpression(pattern: singlePat, options: [.caseInsensitive]),
               let m = rx.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
               let h1 = Range(m.range(at: 1), in: cleaned).flatMap({ Int(cleaned[$0]) }),
               (0...23).contains(h1) {
                let m1 = Range(m.range(at: 2), in: cleaned).flatMap { Int(cleaned[$0]) } ?? 0
                let p1 = Range(m.range(at: 3), in: cleaned).map { String(cleaned[$0]).lowercased() } ?? ""
                startHour = adjustHourForPeriod(h1, period: p1.isEmpty ? inferPeriodHint(lower) : p1)
                startMin = min(59, max(0, m1))
                foundTime = true
            }
        }

        if !foundTime {
            startHour = min(22, max(8, startHour))
            startMin = 0
        }

        var comps = cal.dateComponents([.year, .month, .day], from: targetDay)
        comps.hour = startHour
        comps.minute = startMin
        comps.second = 0
        var startAt = cal.date(from: comps) ?? referenceDate.addingTimeInterval(3600)
        // If no explicit date was mentioned and parsed time already passed today, bump to tomorrow!
        if !explicitDateFound && foundTime && startAt < referenceDate.addingTimeInterval(-300) {
            startAt = cal.date(byAdding: .day, value: 1, to: startAt) ?? startAt
        }

        let endAt: Date
        if let eh = endHour, let em = endMin {
            var eComps = cal.dateComponents([.year, .month, .day], from: startAt)
            eComps.hour = eh
            eComps.minute = em
            let candidate = cal.date(from: eComps) ?? startAt.addingTimeInterval(3600)
            endAt = candidate > startAt ? candidate : startAt.addingTimeInterval(3600)
        } else {
            endAt = startAt.addingTimeInterval(3600)
        }

        // 4) Extract clean title (strip raw URLs & keep meaningful first line/phrase)
        let title = extractCleanTitle(from: cleaned, meetingURL: linkInfo.url, platform: linkInfo.platform)

        // 5) Extract attendees hints (`với ...`, `cùng ...`, `tham dự: ...`, emails)
        let attendees = extractAttendeesHint(from: cleaned)

        return ScheduledMeeting(
            title: title,
            startAt: startAt,
            endAt: endAt,
            meetingURL: linkInfo.url,
            platform: linkInfo.platform,
            location: linkInfo.platform.rawValue,
            attendees: attendees,
            notes: String(cleaned.prefix(600)),
            source: source,
            remindBeforeMinutes: defaultRemindMinutes
        )
    }

    /// AI-enhanced invite parser: uses rule-based parser as safe anchor, then asks local Ollama or Cloud AI
    /// to clean up messy chat snippets / OCR screenshots into crisp title, start/end ISO timestamps, attendees & URL.
    static func parseMeetingInviteWithAI(
        text: String,
        referenceDate: Date = Date(),
        source: ScheduledMeetingSource = .manual,
        settings: AISettings,
        allowCloud: Bool,
        defaultRemindMinutes: Int = 5
    ) async -> ScheduledMeeting {
        let base = parseInviteRuleBased(text: text, referenceDate: referenceDate, source: source, defaultRemindMinutes: defaultRemindMinutes)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return base }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm (EEEE)"
        let nowStr = df.string(from: referenceDate)

        let system = """
        Bạn là trợ lý lịch họp GODA MiT.
        Thời điểm hiện tại là \(nowStr) (múi giờ máy người dùng).
        Hãy trích xuất thông tin cuộc họp từ đoạn chat / email / ảnh OCR bên dưới và trả về DUY NHẤT JSON hợp lệ:
        {
          "title": "Tiêu đề cuộc họp ngắn gọn, rõ chủ đề (5-14 từ)",
          "start": "YYYY-MM-DD HH:mm",
          "end": "YYYY-MM-DD HH:mm",
          "meetingURL": "https://... hoặc null",
          "location": "Google Meet | Microsoft Teams | Zoom | Zalo Call | Họp trực tiếp | tên phòng",
          "attendees": "Tên các người tham dự phân tách bằng dấu phẩy, hoặc chuỗi rỗng",
          "notes": "Mục tiêu/nội dung ngắn gọn cần chuẩn bị"
        }
        QUY TẮC:
        - Nếu văn bản không nêu giờ kết thúc, đặt `end` = `start` + 60 phút.
        - Giữ NGUYÊN chính xác `meetingURL` nếu có trong văn bản; tuyệt đối không tự bịa URL.
        """
        let user = "Nội dung mời họp:\n\(String(trimmed.prefix(3500)))"

        var rawJSON: String?
        if allowCloud {
            for p in [AIProviderMode.groq, .gemini, .openAICompat, .anthropic] {
                if let res = await AIEngine.callCloudProviderPublic(
                    provider: p,
                    settings: settings,
                    system: system,
                    user: user,
                    auditScope: "GODA MiT Phân tích lịch họp"
                ) {
                    rawJSON = res.text
                    break
                }
            }
        }
        if rawJSON == nil {
            let (ollamaTxt, _) = await AIEngine.callOllamaPublic(
                endpoint: settings.ollamaEndpoint,
                model: settings.ollamaModel,
                system: system,
                user: user,
                jsonMode: true
            )
            rawJSON = ollamaTxt
        }

        guard let rawJSON, let enhanced = applyAIInviteJSON(rawJSON, onto: base) else {
            return base
        }
        return enhanced
    }

    static func applyAIInviteJSON(_ raw: String, onto base: ScheduledMeeting) -> ScheduledMeeting? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let s = cleaned.firstIndex(of: "{"), let e = cleaned.lastIndex(of: "}"), s < e else { return nil }
        cleaned = String(cleaned[s...e])
        struct DTO: Decodable {
            let title: String?
            let start: String?
            let end: String?
            let meetingURL: String?
            let location: String?
            let attendees: String?
            let notes: String?
        }
        guard let data = cleaned.data(using: .utf8),
              let dto = try? JSONDecoder().decode(DTO.self, from: data) else { return nil }

        var copy = base
        if let t = dto.title?.trimmingCharacters(in: .whitespacesAndNewlines), t.count >= 2 {
            copy.title = t
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        if let sStr = dto.start?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsedStart = fmt.date(from: String(sStr.prefix(16))) {
            copy.startAt = parsedStart
            if let eStr = dto.end?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsedEnd = fmt.date(from: String(eStr.prefix(16))),
               parsedEnd > parsedStart {
                copy.endAt = parsedEnd
            } else {
                copy.endAt = parsedStart.addingTimeInterval(3600)
            }
        }
        if let u = dto.meetingURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           (u.lowercased().hasPrefix("http://") || u.lowercased().hasPrefix("https://")) {
            copy.meetingURL = u
            let detected = extractMeetingLink(from: u)
            copy.platform = detected.platform
        }
        if let loc = dto.location?.trimmingCharacters(in: .whitespacesAndNewlines), !loc.isEmpty {
            copy.location = loc
            if copy.meetingURL == nil {
                copy.platform = extractMeetingLink(from: loc).platform
            }
        }
        if let att = dto.attendees?.trimmingCharacters(in: .whitespacesAndNewlines), !att.isEmpty {
            copy.attendees = att
        }
        if let n = dto.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            copy.notes = n
        }
        return copy
    }

    // MARK: - ICS / iCalendar Parser (Outlook & Google Calendar .ics URLs or Files)

    static func parseICS(
        _ rawContent: String,
        calendarName: String,
        windowStart: Date? = nil,
        windowEnd: Date? = nil,
        defaultRemindMinutes: Int = 5
    ) -> [ScheduledMeeting] {
        // RFC 5545 line unfolding: CRLF/LF followed by space or tab joins previous line
        let normalized = rawContent.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var unfolded: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += String(line.dropFirst())
            } else {
                unfolded.append(line)
            }
        }

        var results: [ScheduledMeeting] = []
        var inEvent = false
        var uid = ""
        var summary = ""
        var dtStartRaw = ""
        var dtStartParams = ""
        var dtEndRaw = ""
        var dtEndParams = ""
        var location = ""
        var description = ""
        var explicitURL = ""
        var attendees: [String] = []

        func flushEvent() {
            guard !summary.isEmpty, let startAt = parseICSDate(dtStartRaw, params: dtStartParams) else { return }
            let endAt = parseICSDate(dtEndRaw, params: dtEndParams) ?? startAt.addingTimeInterval(3600)
            let safeEnd = endAt > startAt ? endAt : startAt.addingTimeInterval(3600)

            if let ws = windowStart, safeEnd < ws { return }
            if let we = windowEnd, startAt > we { return }

            let combined = [explicitURL, location, description].joined(separator: "\n")
            let linkInfo = extractMeetingLink(from: combined)
            let extID = uid.isEmpty ? "ics:\(calendarName):\(Int(startAt.timeIntervalSince1970)):\(summary.prefix(32))" : "ics:\(uid)"
            results.append(ScheduledMeeting(
                externalUID: extID,
                title: unescapeICSText(summary),
                startAt: startAt,
                endAt: safeEnd,
                meetingURL: linkInfo.url,
                platform: linkInfo.platform,
                location: location.isEmpty ? linkInfo.platform.rawValue : unescapeICSText(location),
                attendees: attendees.prefix(12).joined(separator: ", "),
                notes: String(unescapeICSText(description).prefix(800)),
                source: .icsFeed,
                calendarName: calendarName,
                remindBeforeMinutes: defaultRemindMinutes
            ))
        }

        for line in unfolded {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "BEGIN:VEVENT" {
                inEvent = true
                uid = ""; summary = ""; dtStartRaw = ""; dtStartParams = ""
                dtEndRaw = ""; dtEndParams = ""; location = ""; description = ""; explicitURL = ""
                attendees = []
                continue
            }
            if trimmed == "END:VEVENT" {
                if inEvent { flushEvent() }
                inEvent = false
                continue
            }
            guard inEvent, let colon = line.firstIndex(of: ":") else { continue }
            let left = String(line[..<colon])
            let val = String(line[line.index(after: colon)...])
            let parts = left.split(separator: ";", maxSplits: 1)
            let key = String(parts[0]).uppercased()
            let params = parts.count > 1 ? String(parts[1]) : ""

            switch key {
            case "UID": uid = val.trimmingCharacters(in: .whitespacesAndNewlines)
            case "SUMMARY": summary = val
            case "DTSTART": dtStartRaw = val.trimmingCharacters(in: .whitespacesAndNewlines); dtStartParams = params
            case "DTEND": dtEndRaw = val.trimmingCharacters(in: .whitespacesAndNewlines); dtEndParams = params
            case "LOCATION": location = val
            case "DESCRIPTION": description = val
            case "URL", "X-MICROSOFT-SKYPETEAMSMEETINGURL", "X-GOOGLE-CONFERENCE":
                if explicitURL.isEmpty { explicitURL = val.trimmingCharacters(in: .whitespacesAndNewlines) }
            case "ATTENDEE":
                if let cn = extractICSCN(from: params) ?? extractICSEmail(from: val), !cn.isEmpty {
                    if !attendees.contains(cn) { attendees.append(cn) }
                }
            default:
                break
            }
        }
        return results.sorted { $0.startAt < $1.startAt }
    }

    static func syncICSFeed(
        _ feed: CalendarFeedSource,
        daysAhead: Int = 14,
        defaultRemindMinutes: Int = 5
    ) async -> (meetings: [ScheduledMeeting], error: String?) {
        let trimmed = feed.icsURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let httpURLStr = trimmed.hasPrefix("webcal://")
            ? "https://" + trimmed.dropFirst("webcal://".count)
            : trimmed
        guard let url = URL(string: httpURLStr) else {
            return ([], "URL lịch ICS không hợp lệ.")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("GODA-Chat/1.18", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return ([], "Không tải được lịch ICS (HTTP \(code)). Kiểm tra lại link chia sẻ lịch.")
            }
            guard let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  content.contains("BEGIN:VCALENDAR") else {
                return ([], "Nội dung link không phải định dạng lịch ICS (.ics).")
            }
            let now = Date()
            let windowStart = now.addingTimeInterval(-3600 * 6)
            let windowEnd = Calendar.current.date(byAdding: .day, value: max(1, daysAhead), to: now) ?? now.addingTimeInterval(14 * 86400)
            let parsed = parseICS(content, calendarName: feed.name, windowStart: windowStart, windowEnd: windowEnd, defaultRemindMinutes: defaultRemindMinutes)
            return (parsed, nil)
        } catch {
            return ([], "Lỗi tải lịch ICS: \(error.localizedDescription)")
        }
    }

    // MARK: - Native macOS Calendar (EventKit — Google / Outlook / Exchange / iCloud)

    static func syncAppleCalendars(
        daysAhead: Int = 14,
        defaultRemindMinutes: Int = 5
    ) async -> (meetings: [ScheduledMeeting], calendarCount: Int, error: String?) {
        let store = EKEventStore()
        let granted: Bool
        do {
            if #available(macOS 14.0, *) {
                granted = try await store.requestFullAccessToEvents()
            } else {
                granted = try await withCheckedThrowingContinuation { cont in
                    store.requestAccess(to: .event) { ok, err in
                        if let err { cont.resume(throwing: err) }
                        else { cont.resume(returning: ok) }
                    }
                }
            }
        } catch {
            return ([], 0, "Không xin được quyền Lịch macOS: \(error.localizedDescription)")
        }
        guard granted else {
            return ([], 0, "Chưa cấp quyền Lịch (Cài đặt hệ thống › Quyền riêng tư › Lịch).")
        }

        let calendars = store.calendars(for: .event)
        let now = Date()
        let start = now.addingTimeInterval(-3600 * 4)
        let end = Calendar.current.date(byAdding: .day, value: max(1, daysAhead), to: now) ?? now.addingTimeInterval(14 * 86400)
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        let events = store.events(matching: pred).filter { !$0.isAllDay }

        let mapped: [ScheduledMeeting] = events.map { ev in
            let combined = [ev.url?.absoluteString ?? "", ev.location ?? "", ev.notes ?? ""].joined(separator: "\n")
            let linkInfo = extractMeetingLink(from: combined)
            let attendeeNames = (ev.attendees ?? []).compactMap { a -> String? in
                if let n = a.name, !n.isEmpty { return n }
                return a.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
            }.prefix(12).joined(separator: ", ")

            let extID = "ek:\(ev.calendarItemExternalIdentifier ?? ev.eventIdentifier ?? "\(Int(ev.startDate.timeIntervalSince1970))")"
            return ScheduledMeeting(
                externalUID: extID,
                title: ev.title ?? "Cuộc họp",
                startAt: ev.startDate,
                endAt: ev.endDate > ev.startDate ? ev.endDate : ev.startDate.addingTimeInterval(3600),
                meetingURL: linkInfo.url,
                platform: linkInfo.platform,
                location: (ev.location?.isEmpty == false) ? ev.location! : linkInfo.platform.rawValue,
                attendees: attendeeNames,
                notes: String((ev.notes ?? "").prefix(800)),
                source: .appleCalendar,
                calendarName: ev.calendar.title,
                remindBeforeMinutes: defaultRemindMinutes
            )
        }
        return (mapped.sorted { $0.startAt < $1.startAt }, calendars.count, nil)
    }

    static func pushToAppleCalendar(_ meeting: ScheduledMeeting) async -> (ok: Bool, message: String) {
        let store = EKEventStore()
        let granted: Bool
        do {
            if #available(macOS 14.0, *) {
                granted = try await store.requestFullAccessToEvents()
            } else {
                granted = try await withCheckedThrowingContinuation { cont in
                    store.requestAccess(to: .event) { ok, err in
                        if let err { cont.resume(throwing: err) }
                        else { cont.resume(returning: ok) }
                    }
                }
            }
        } catch {
            return (false, "Lỗi xin quyền Lịch: \(error.localizedDescription)")
        }
        guard granted else {
            return (false, "Chưa cấp quyền Lịch macOS (Cài đặt hệ thống › Quyền riêng tư › Lịch).")
        }

        let ev = EKEvent(eventStore: store)
        ev.title = meeting.title
        ev.startDate = meeting.startAt
        ev.endDate = meeting.endAt > meeting.startAt ? meeting.endAt : meeting.startAt.addingTimeInterval(3600)
        ev.location = meeting.location.isEmpty ? meeting.platform.rawValue : meeting.location
        if let uStr = meeting.meetingURL, let u = URL(string: uStr) { ev.url = u }
        var noteParts: [String] = []
        if !meeting.attendees.isEmpty { noteParts.append("Người tham dự: \(meeting.attendees)") }
        if let uStr = meeting.meetingURL, !uStr.isEmpty { noteParts.append("Link họp: \(uStr)") }
        if !meeting.notes.isEmpty { noteParts.append(meeting.notes) }
        ev.notes = noteParts.joined(separator: "\n")
        ev.calendar = store.defaultCalendarForNewEvents
        if meeting.remindBeforeMinutes > 0 {
            ev.addAlarm(EKAlarm(relativeOffset: -Double(meeting.remindBeforeMinutes * 60)))
        }
        do {
            try store.save(ev, span: .thisEvent, commit: true)
            return (true, "Đã lưu vào Lịch macOS (\(ev.calendar.title))!")
        } catch {
            return (false, "Không lưu được vào Lịch: \(error.localizedDescription)")
        }
    }

    // MARK: - Merge Synced Meetings Idempotently (Preserves User Auto-Join / Reminder Toggles!)

    static func mergeSyncedMeetings(existing: [ScheduledMeeting], incoming: [ScheduledMeeting]) -> [ScheduledMeeting] {
        var byUID: [String: Int] = [:]
        var merged = existing
        for (idx, m) in merged.enumerated() {
            if let uid = m.externalUID, !uid.isEmpty {
                byUID[uid] = idx
            }
        }
        for inc in incoming {
            if let uid = inc.externalUID, let idx = byUID[uid] {
                var cur = merged[idx]
                cur.title = inc.title
                cur.startAt = inc.startAt
                cur.endAt = inc.endAt
                cur.meetingURL = inc.meetingURL ?? cur.meetingURL
                cur.platform = inc.platform
                cur.location = inc.location
                if !inc.attendees.isEmpty { cur.attendees = inc.attendees }
                if !inc.notes.isEmpty { cur.notes = inc.notes }
                cur.calendarName = inc.calendarName
                cur.updatedAt = Date()
                merged[idx] = cur
            } else {
                // Soft dedup by identical start time (+/- 2 min) & identical lowercase title
                let dup = merged.contains {
                    abs($0.startAt.timeIntervalSince(inc.startAt)) <= 120 &&
                    $0.title.lowercased() == inc.title.lowercased()
                }
                if !dup {
                    if let uid = inc.externalUID { byUID[uid] = merged.count }
                    merged.append(inc)
                }
            }
        }
        return merged.sorted { $0.startAt < $1.startAt }
    }

    /// Strips common Google Meet / Zoom / Teams link-preview boilerplate sentences so they never become fake meeting titles or attendees.
    static func stripLinkPreviewBoilerplate(_ text: String) -> String {
        let boilerplatePatterns = [
            #"(?:cuộc\s*)?gọi trong thời gian thực của google\.?"#,
            #"chia sẻ video,\s*màn hình và bản trình bày với bạn cùng lớp và khách hàng bằng trình duyệt của bạn\.?"#,
            #"real-time meetings by google\.?"#,
            #"using your browser,\s*share your video,\s*desktop,\s*and presentations with teammates and customers\.?"#,
            #"join zoom meeting"#,
            #"microsoft teams need help\?"#,
            #"join on your computer,\s*mobile app or room device"#,
        ]
        var out = text
        for pat in boilerplatePatterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..<out.endIndex, in: out), withTemplate: " ")
            }
        }
        return out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Checks whether a text contains an explicit time or scheduled date expression (so ad-hoc links with no time NEVER fabricate fake meetings!).
    static func hasExplicitScheduleTimeOrDate(_ text: String) -> Bool {
        let lower = text.lowercased()
        let timeRx = try? NSRegularExpression(pattern: #"(?:^|[\s,(])(?:[01]?\d|2[0-3])\s*(?:h|g|:)\s*(?:[0-5]\d)?\s*(?:am|pm|sa|ch|sáng|chiều|tối)?(?=$|[\s,.)\-–])"#, options: [.caseInsensitive])
        if timeRx?.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil {
            return true
        }
        let dateRx = try? NSRegularExpression(pattern: #"(?:\b202\d-\d{1,2}-\d{1,2}\b|\b\d{1,2}/\d{1,2}(?:/202\d)?\b|ngày\s+\d{1,2}\s+tháng\s+\d{1,2})"#, options: [.caseInsensitive])
        if dateRx?.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil {
            return true
        }
        let relDays = ["ngày mai", "sáng mai", "chiều mai", "tối mai", "ngày kia", "ngày mốt", "tuần sau", "tuần tới", "thứ 2", "thứ 3", "thứ 4", "thứ 5", "thứ 6", "thứ 7", "chủ nhật", "thứ hai", "thứ ba", "thứ tư", "thứ năm", "thứ sáu", "thứ bảy"]
        return relDays.contains(where: { lower.contains($0) })
    }

    /// Detects leftover bogus chat-scan records (e.g. Google Meet link-preview boilerplate saved by v1.18.0).
    static func isLegacyBogusMeeting(_ m: ScheduledMeeting) -> Bool {
        guard m.source == .chatScan else { return false }
        let lowTitle = m.title.lowercased()
        let lowAtt = m.attendees.lowercased()
        if lowTitle.contains("gọi trong thời gian thực của google")
            || lowTitle.contains("chia sẻ video, màn hình")
            || lowTitle.contains("real-time meetings by google")
            || lowAtt.contains("bạn cùng lớp và khách hàng") {
            return true
        }
        return false
    }

    /// Extracts Google Meet `ijlm=<epoch_ms>` creation timestamp if present (reveals when an ad-hoc Meet link was actually created!).
    static func extractMeetURLTimestamp(_ urlString: String?) -> Date? {
        guard let urlString,
              let rx = try? NSRegularExpression(pattern: #"[?&]ijlm=(\d{12,14})\b"#),
              let m = rx.firstMatch(in: urlString, range: NSRange(urlString.startIndex..<urlString.endIndex, in: urlString)),
              let r = Range(m.range(at: 1), in: urlString),
              let ms = Double(urlString[r]),
              ms > 1_600_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000.0)
    }

    // MARK: - Scan Captured Messages in GODA Chat for Meeting Invites

    static func scanMeetingsFromMessages(
        _ messages: [CapturedMessage],
        referenceDate: Date = Date(),
        defaultRemindMinutes: Int = 5
    ) -> [ScheduledMeeting] {
        let cues = ["lịch họp", "mời họp", "link họp", "meet.google.com", "teams.microsoft.com", "zoom.us/j", "webex.com", "họp lúc", "họp vào", "meeting lúc"]
        var found: [ScheduledMeeting] = []
        var seenKeys = Set<String>()

        for msg in messages {
            let rawText = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard rawText.count >= 12 else { continue }
            let cleanedText = stripLinkPreviewBoilerplate(rawText)
            let lower = rawText.lowercased()

            let hasLink = lower.contains("meet.google.com") || lower.contains("teams.microsoft.com") || lower.contains("zoom.us/j") || lower.contains("webex.com")
            let hasCue = cues.contains(where: { lower.contains($0) })
            guard hasLink || hasCue else { continue }

            let hasExplicitSchedule = hasExplicitScheduleTimeOrDate(cleanedText)
            if !hasExplicitSchedule {
                // If a bare chat link has NO explicit date/time:
                // Use the link's own creation timestamp (`ijlm=...`) or the message's sent timestamp (`capturedAt`).
                // If it's already in the past (or older than 30 mins), SKIP it completely!
                guard hasLink else { continue }
                let linkInfo = extractMeetingLink(from: rawText)
                let inferredStart = extractMeetURLTimestamp(linkInfo.url) ?? msg.capturedAt
                let inferredEnd = inferredStart.addingTimeInterval(3600)
                // Only treat as live meeting if it started within the last 30 mins and is NOT past!
                guard inferredStart >= referenceDate.addingTimeInterval(-1800), inferredEnd > referenceDate else { continue }
                let cleanTitle = extractCleanTitle(from: cleanedText, meetingURL: linkInfo.url, platform: linkInfo.platform)
                var liveMeeting = ScheduledMeeting(
                    externalUID: "msg:\(msg.id)",
                    title: cleanTitle,
                    startAt: inferredStart,
                    endAt: inferredEnd,
                    meetingURL: linkInfo.url,
                    platform: linkInfo.platform,
                    location: linkInfo.platform.rawValue,
                    attendees: msg.isMe ? "" : msg.sender,
                    notes: String(cleanedText.prefix(400)),
                    source: .chatScan,
                    calendarName: "\(msg.accountName) • \(msg.threadTitle)",
                    remindBeforeMinutes: defaultRemindMinutes
                )
                if liveMeeting.title.isEmpty { liveMeeting.title = "Cuộc họp \(linkInfo.platform.rawValue)" }
                let dedup = "\(liveMeeting.title.lowercased())|\(Int(liveMeeting.startAt.timeIntervalSince1970 / 300))"
                if seenKeys.insert(dedup).inserted { found.append(liveMeeting) }
                continue
            }

            var parsed = parseInviteRuleBased(
                text: cleanedText,
                referenceDate: msg.capturedAt,
                source: .chatScan,
                defaultRemindMinutes: defaultRemindMinutes
            )
            // Drop any past meetings (never resurrect expired chats!)
            guard parsed.endAt > referenceDate else { continue }
            parsed.externalUID = "msg:\(msg.id)"
            parsed.calendarName = "\(msg.accountName) • \(msg.threadTitle)"
            if parsed.attendees.isEmpty && !msg.isMe {
                parsed.attendees = msg.sender
            }
            let dedup = "\(parsed.title.lowercased())|\(Int(parsed.startAt.timeIntervalSince1970 / 300))"
            if seenKeys.insert(dedup).inserted {
                found.append(parsed)
            }
        }
        return found.sorted { $0.startAt < $1.startAt }
    }

    // MARK: - Outlook Web (Authenticated OWA Tab) Direct Calendar Event Parser

    struct OutlookWebRawEvent: Decodable, Equatable {
        let title: String
        let ariaLabel: String
        let cellDateText: String
        let timeText: String
    }

    /// Parses events scraped directly from the user's logged-in corporate Outlook Web (`/calendar/view/month`) tab!
    /// Handles BOTH full Vietnamese/English OWA `aria-label` strings AND compact month-grid pills (`9 SA [MR] LỊCH HỌP ĐỊNH KỲ`).
    static func parseOutlookWebEvents(
        _ rawEvents: [OutlookWebRawEvent],
        monthHeader: String,
        calendarName: String = "Outlook Công ty",
        referenceDate: Date = Date(),
        defaultRemindMinutes: Int = 5
    ) -> [ScheduledMeeting] {
        let cal = Calendar.current
        let baseMonthYear = parseVietnameseOrEnglishMonthYear(monthHeader, fallback: referenceDate)
        var out: [ScheduledMeeting] = []
        var seen = Set<String>()

        for ev in rawEvents {
            let aria = ev.ariaLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTitle = ev.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let combinedMeta = [aria, rawTitle, ev.timeText, ev.cellDateText].joined(separator: " ")

            // 1) Resolve exact day
            let eventDay = parseOutlookCellOrAriaDate(aria: aria, cellDateText: ev.cellDateText, baseMonth: baseMonthYear.month, baseYear: baseMonthYear.year)
            guard let day = eventDay else { continue }

            // 2) Resolve start & end time (handles "9 SA", "2:20 CH", "1:15 CH", "09:00 đến 10:30", "9:00 AM to 10:30 AM")
            let times = parseOutlookTimeRange(aria: aria, pillText: "\(ev.timeText) \(rawTitle)")
            var sComps = cal.dateComponents([.year, .month, .day], from: day)
            sComps.hour = times.startHour
            sComps.minute = times.startMin
            sComps.second = 0
            guard let startAt = cal.date(from: sComps) else { continue }
            let endAt: Date = {
                if let eh = times.endHour, let em = times.endMin {
                    var eComps = sComps
                    eComps.hour = eh
                    eComps.minute = em
                    if let cand = cal.date(from: eComps), cand > startAt { return cand }
                }
                return startAt.addingTimeInterval(3600)
            }()

            // 3) Clean title (strip leading "9 SA ", "2:20 CH ", "14:00 " prefix from month pill!)
            let cleanTitle = cleanOutlookEventTitle(rawTitle: rawTitle, ariaLabel: aria)
            guard cleanTitle.count >= 2 else { continue }

            let linkInfo = extractMeetingLink(from: combinedMeta)
            let uid = "owa:\(calendarName):\(Int(startAt.timeIntervalSince1970)):\(cleanTitle.lowercased().prefix(40))"
            guard seen.insert(uid).inserted else { continue }

            out.append(ScheduledMeeting(
                externalUID: uid,
                title: cleanTitle,
                startAt: startAt,
                endAt: endAt,
                meetingURL: linkInfo.url,
                platform: linkInfo.platform == .other && combinedMeta.lowercased().contains("teams") ? .msTeams : linkInfo.platform,
                location: linkInfo.platform.rawValue,
                attendees: "",
                notes: aria.isEmpty ? rawTitle : String(aria.prefix(500)),
                source: .icsFeed,
                calendarName: calendarName,
                remindBeforeMinutes: defaultRemindMinutes
            ))
        }
        return out.sorted { $0.startAt < $1.startAt }
    }

    private static func parseVietnameseOrEnglishMonthYear(_ header: String, fallback: Date) -> (month: Int, year: Int) {
        let cal = Calendar.current
        let defMonth = cal.component(.month, from: fallback)
        let defYear = cal.component(.year, from: fallback)
        let lower = header.lowercased()

        let year: Int = {
            if let rx = try? NSRegularExpression(pattern: #"\b(202\d)\b"#),
               let m = rx.firstMatch(in: lower, range: NSRange(lower.startIndex..<lower.endIndex, in: lower)),
               let r = Range(m.range(at: 1), in: lower), let y = Int(lower[r]) {
                return y
            }
            return defYear
        }()

        let vnMonths: [(String, Int)] = [
            ("tháng mười hai", 12), ("tháng 12", 12), ("thg 12", 12), ("thg12", 12), ("december", 12), ("dec", 12),
            ("tháng mười một", 11), ("tháng 11", 11), ("thg 11", 11), ("thg11", 11), ("november", 11), ("nov", 11),
            ("tháng mười", 10), ("tháng 10", 10), ("thg 10", 10), ("thg10", 10), ("october", 10), ("oct", 10),
            ("tháng chín", 9), ("tháng 9", 9), ("thg 9", 9), ("thg9", 9), ("september", 9), ("sep", 9),
            ("tháng tám", 8), ("tháng 8", 8), ("thg 8", 8), ("thg8", 8), ("august", 8), ("aug", 8),
            ("tháng bảy", 7), ("tháng 7", 7), ("thg 7", 7), ("thg7", 7), ("july", 7), ("jul", 7),
            ("tháng sáu", 6), ("tháng 6", 6), ("thg 6", 6), ("thg6", 6), ("june", 6), ("jun", 6),
            ("tháng năm", 5), ("tháng 5", 5), ("thg 5", 5), ("thg5", 5), ("may", 5),
            ("tháng tư", 4), ("tháng 4", 4), ("thg 4", 4), ("thg4", 4), ("april", 4), ("apr", 4),
            ("tháng ba", 3), ("tháng 3", 3), ("thg 3", 3), ("thg3", 3), ("march", 3), ("mar", 3),
            ("tháng hai", 2), ("tháng 2", 2), ("thg 2", 2), ("thg2", 2), ("february", 2), ("feb", 2),
            ("tháng giêng", 1), ("tháng một", 1), ("tháng 1", 1), ("thg 1", 1), ("thg1", 1), ("january", 1), ("jan", 1),
        ]
        for (tok, num) in vnMonths where lower.contains(tok) {
            return (num, year)
        }
        return (defMonth, year)
    }

    /// Resolves exact calendar day from Outlook Web `aria-label` FIRST (authoritative date from Outlook!)
    /// and ONLY falls back to `cellDateText` if `aria-label` lacks a date. Supports Vietnamese spelled-out months
    /// (e.g. `"21 tháng Mười Hai 2026"`), numeric months (`"21 tháng 12 năm 2026"`), ISO & English dates.
    private static func parseOutlookCellOrAriaDate(aria: String, cellDateText: String, baseMonth: Int, baseYear: Int) -> Date? {
        if let fromAria = parseSingleOutlookDateString(aria, baseMonth: baseMonth, baseYear: baseYear) {
            return fromAria
        }
        return parseSingleOutlookDateString(cellDateText, baseMonth: baseMonth, baseYear: baseYear, allowBareDay: true)
    }

    private static func parseSingleOutlookDateString(_ raw: String, baseMonth: Int, baseYear: Int, allowBareDay: Bool = false) -> Date? {
        let cal = Calendar.current
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 1) Explicit ISO YYYY-MM-DD (e.g. data-date or aria)
        if let rx = try? NSRegularExpression(pattern: #"\b(202\d)-(\d{1,2})-(\d{1,2})\b"#),
           let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let yr = Range(m.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
           let mo = Range(m.range(at: 2), in: text).flatMap({ Int(text[$0]) }),
           let dy = Range(m.range(at: 3), in: text).flatMap({ Int(text[$0]) }) {
            return cal.date(from: DateComponents(year: yr, month: mo, day: dy))
        }

        // 2) Vietnamese numeric date: "ngày 28 tháng 12 năm 2026" or "28 tháng 12, 2026" or "28 Thg 12 2026"
        if let rx = try? NSRegularExpression(pattern: #"(?:ngày\s*)?(\d{1,2})\s*(?:tháng|thg)\s*(\d{1,2})(?:[\s,]+(?:năm\s*)?(202\d))?"#, options: [.caseInsensitive]),
           let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let dy = Range(m.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
           let mo = Range(m.range(at: 2), in: text).flatMap({ Int(text[$0]) }),
           (1...31).contains(dy), (1...12).contains(mo) {
            var yr = Range(m.range(at: 3), in: text).flatMap { Int(text[$0]) } ?? baseYear
            if Range(m.range(at: 3), in: text) == nil {
                if baseMonth == 12 && mo == 1 { yr = baseYear + 1 }
                else if baseMonth == 1 && mo == 12 { yr = baseYear - 1 }
            }
            return cal.date(from: DateComponents(year: yr, month: mo, day: dy))
        }

        // 2b) Vietnamese SPELLED-OUT months used by Outlook Web aria-labels:
        // e.g. "Thứ Hai, 21 tháng Mười Hai 2026" or "ngày 21 tháng mười hai, năm 2026"
        let vnSpelledMonths: [(String, Int)] = [
            ("mười hai", 12), ("mười một", 11), ("mười", 10),
            ("chín", 9), ("tám", 8), ("bảy", 7), ("sáu", 6),
            ("năm", 5), ("tư", 4), ("ba", 3), ("hai", 2), ("giêng", 1), ("một", 1)
        ]
        let lowText = text.lowercased()
        for (word, mo) in vnSpelledMonths {
            let pat = #"(?:ngày\s*)?(\d{1,2})\s*tháng\s*"# + NSRegularExpression.escapedPattern(for: word) + #"(?:[\s,]+(?:năm\s*)?(202\d))?"#
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
               let m = rx.firstMatch(in: lowText, range: NSRange(lowText.startIndex..<lowText.endIndex, in: lowText)),
               let dy = Range(m.range(at: 1), in: lowText).flatMap({ Int(lowText[$0]) }),
               (1...31).contains(dy) {
                var yr = Range(m.range(at: 2), in: lowText).flatMap { Int(lowText[$0]) } ?? baseYear
                if Range(m.range(at: 2), in: lowText) == nil {
                    if baseMonth == 12 && mo == 1 { yr = baseYear + 1 }
                    else if baseMonth == 1 && mo == 12 { yr = baseYear - 1 }
                }
                return cal.date(from: DateComponents(year: yr, month: mo, day: dy))
            }
        }

        // 3) dd/MM/yyyy or dd/MM
        if let rx = try? NSRegularExpression(pattern: #"\b(\d{1,2})/(\d{1,2})(?:/(202\d))?\b"#),
           let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let dy = Range(m.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
           let mo = Range(m.range(at: 2), in: text).flatMap({ Int(text[$0]) }),
           (1...31).contains(dy), (1...12).contains(mo) {
            let yr = Range(m.range(at: 3), in: text).flatMap { Int(text[$0]) } ?? baseYear
            return cal.date(from: DateComponents(year: yr, month: mo, day: dy))
        }

        // 4) English: "December 28, 2026" or "28 December 2026"
        let enMonths = ["january": 1, "february": 2, "march": 3, "april": 4, "may": 5, "june": 6, "july": 7, "august": 8, "september": 9, "october": 10, "november": 11, "december": 12]
        if let rx = try? NSRegularExpression(pattern: #"\b(January|February|March|April|May|June|July|August|September|October|November|December)\s+(\d{1,2})(?:,?\s*(202\d))?"#, options: [.caseInsensitive]),
           let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let moStr = Range(m.range(at: 1), in: text).map({ String(text[$0]).lowercased() }),
           let mo = enMonths[moStr],
           let dy = Range(m.range(at: 2), in: text).flatMap({ Int(text[$0]) }) {
            let yr = Range(m.range(at: 3), in: text).flatMap { Int(text[$0]) } ?? baseYear
            return cal.date(from: DateComponents(year: yr, month: mo, day: dy))
        }
        if let rx = try? NSRegularExpression(pattern: #"\b(\d{1,2})\s+(January|February|March|April|May|June|July|August|September|October|November|December)(?:,?\s*(202\d))?"#, options: [.caseInsensitive]),
           let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let dy = Range(m.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
           let moStr = Range(m.range(at: 2), in: text).map({ String(text[$0]).lowercased() }),
           let mo = enMonths[moStr] {
            let yr = Range(m.range(at: 3), in: text).flatMap { Int(text[$0]) } ?? baseYear
            return cal.date(from: DateComponents(year: yr, month: mo, day: dy))
        }

        // 5) Bare day number inside month cell (e.g. "03", "28")
        if allowBareDay, let dy = Int(text), (1...31).contains(dy) {
            return cal.date(from: DateComponents(year: baseYear, month: baseMonth, day: dy))
        }
        return nil
    }

    private static func parseOutlookTimeRange(aria: String, pillText: String) -> (startHour: Int, startMin: Int, endHour: Int?, endMin: Int?) {
        let src = aria.isEmpty ? pillText : "\(aria) | \(pillText)"

        // 1) Range: "09:00 đến 10:30" / "9:00 SA đến 10:30 SA" / "2:20 CH - 3:20 CH" / "9:00 AM to 10:00 AM"
        let rangePat = #"(\d{1,2})(?::(\d{2}))?\s*(SA|CH|AM|PM)?\s*(?:đến|tới|to|-|–)\s*(\d{1,2})(?::(\d{2}))?\s*(SA|CH|AM|PM)?"#
        if let rx = try? NSRegularExpression(pattern: rangePat, options: [.caseInsensitive]),
           let m = rx.firstMatch(in: src, range: NSRange(src.startIndex..<src.endIndex, in: src)),
           let h1 = Range(m.range(at: 1), in: src).flatMap({ Int(src[$0]) }),
           let h2 = Range(m.range(at: 4), in: src).flatMap({ Int(src[$0]) }),
           (0...23).contains(h1), (0...23).contains(h2) {
            let m1 = Range(m.range(at: 2), in: src).flatMap { Int(src[$0]) } ?? 0
            let m2 = Range(m.range(at: 5), in: src).flatMap { Int(src[$0]) } ?? 0
            let p1 = Range(m.range(at: 3), in: src).map { String(src[$0]).uppercased() } ?? ""
            let p2 = Range(m.range(at: 6), in: src).map { String(src[$0]).uppercased() } ?? ""
            let sh = adjustOutlookHour(h1, meridiem: p1.isEmpty ? p2 : p1)
            var eh = adjustOutlookHour(h2, meridiem: p2.isEmpty ? p1 : p2)
            if eh < sh && eh <= 11 { eh += 12 }
            return (sh, m1, eh, m2)
        }

        // 2) Single pill time: "9 SA", "2:20 CH", "1:15 CH", "14:00", "2 CH"
        let singlePat = #"(?:^|[\s,(])(\d{1,2})(?::(\d{2}))?\s*(SA|CH|AM|PM)\b"#
        if let rx = try? NSRegularExpression(pattern: singlePat, options: [.caseInsensitive]),
           let m = rx.firstMatch(in: src, range: NSRange(src.startIndex..<src.endIndex, in: src)),
           let h1 = Range(m.range(at: 1), in: src).flatMap({ Int(src[$0]) }),
           (1...12).contains(h1) {
            let m1 = Range(m.range(at: 2), in: src).flatMap { Int(src[$0]) } ?? 0
            let p1 = Range(m.range(at: 3), in: src).map { String(src[$0]).uppercased() } ?? ""
            return (adjustOutlookHour(h1, meridiem: p1), m1, nil, nil)
        }
        if let rx = try? NSRegularExpression(pattern: #"\b([01]?\d|2[0-3]):([0-5]\d)\b"#),
           let m = rx.firstMatch(in: src, range: NSRange(src.startIndex..<src.endIndex, in: src)),
           let h1 = Range(m.range(at: 1), in: src).flatMap({ Int(src[$0]) }),
           let m1 = Range(m.range(at: 2), in: src).flatMap({ Int(src[$0]) }) {
            return (h1, m1, nil, nil)
        }
        return (9, 0, 10, 0)
    }

    private static func adjustOutlookHour(_ hour: Int, meridiem: String) -> Int {
        if (meridiem == "CH" || meridiem == "PM") && hour >= 1 && hour <= 11 { return hour + 12 }
        if (meridiem == "SA" || meridiem == "AM") && hour == 12 { return 0 }
        return hour
    }

    private static func cleanOutlookEventTitle(rawTitle: String, ariaLabel: String) -> String {
        // In OWA aria-label, the FULL untruncated title comes BEFORE the first ", 9:00" or ", 09:00" or ", Thứ" or ", Monday"
        if !ariaLabel.isEmpty {
            let parts = ariaLabel.components(separatedBy: ",")
            if let first = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines),
               first.count >= 3,
               !first.lowercased().hasPrefix("sự kiện từ"),
               !first.lowercased().hasPrefix("event from") {
                let stripped = stripLeadingOutlookTime(first)
                if stripped.count >= 3 { return String(stripped.prefix(120)) }
            }
        }
        return String(stripLeadingOutlookTime(rawTitle).prefix(120))
    }

    private static func stripLeadingOutlookTime(_ s: String) -> String {
        s.replacingOccurrences(of: #"^\s*\d{1,2}(?::\d{2})?\s*(?:SA|CH|AM|PM)?\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Conflict Detection & Conflict-Free Slot Suggestions

    static func detectConflicts(in meetings: [ScheduledMeeting]) -> [UUID: [ScheduleConflict]] {
        let active = meetings.filter { $0.status != .skipped && $0.status != .completed }
        var map: [UUID: [ScheduleConflict]] = [:]
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"

        for i in 0..<active.count {
            for j in (i + 1)..<active.count {
                let a = active[i]
                let b = active[j]
                let overlapStart = max(a.startAt, b.startAt)
                let overlapEnd = min(a.endAt, b.endAt)
                let overlapSec = overlapEnd.timeIntervalSince(overlapStart)
                if overlapSec >= 60 {
                    let mins = max(1, Int(round(overlapSec / 60.0)))
                    map[a.id, default: []].append(ScheduleConflict(
                        meetingID: a.id,
                        otherID: b.id,
                        otherTitle: b.title,
                        otherRangeText: "\(tf.string(from: b.startAt))–\(tf.string(from: b.endAt))",
                        overlapMinutes: mins
                    ))
                    map[b.id, default: []].append(ScheduleConflict(
                        meetingID: b.id,
                        otherID: a.id,
                        otherTitle: a.title,
                        otherRangeText: "\(tf.string(from: a.startAt))–\(tf.string(from: a.endAt))",
                        overlapMinutes: mins
                    ))
                }
            }
        }
        return map
    }

    /// Recommends up to 3 conflict-free business-hour slots (`08:30–18:00`) near `target.startAt`.
    static func suggestFreeSlots(
        for target: ScheduledMeeting,
        against all: [ScheduledMeeting],
        now: Date = Date(),
        limit: Int = 3
    ) -> [SuggestedSlot] {
        let cal = Calendar.current
        let duration = max(1800, target.endAt.timeIntervalSince(target.startAt))
        let others = all.filter { $0.id != target.id && $0.status != .skipped && $0.status != .completed }
        let df = DateFormatter()
        df.dateFormat = "dd/MM"
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"

        var slots: [SuggestedSlot] = []
        let baseDay = cal.startOfDay(for: max(now, target.startAt))

        for dayOffset in 0...3 {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: baseDay) else { continue }
            var comps = cal.dateComponents([.year, .month, .day], from: day)
            comps.hour = 8; comps.minute = 30
            guard var cursor = cal.date(from: comps) else { continue }
            comps.hour = 18; comps.minute = 0
            guard let dayEnd = cal.date(from: comps) else { continue }

            while cursor.addingTimeInterval(duration) <= dayEnd {
                let candidateEnd = cursor.addingTimeInterval(duration)
                if cursor >= now.addingTimeInterval(300) {
                    let overlaps = others.contains { $0.startAt < candidateEnd && $0.endAt > cursor }
                    let sameAsCurrent = abs(cursor.timeIntervalSince(target.startAt)) < 60
                    if !overlaps && !sameAsCurrent {
                        let dayPrefix = cal.isDateInToday(cursor) ? "Hôm nay" : (cal.isDateInTomorrow(cursor) ? "Ngày mai" : df.string(from: cursor))
                        let label = "\(dayPrefix) \(tf.string(from: cursor))–\(tf.string(from: candidateEnd))"
                        slots.append(SuggestedSlot(startAt: cursor, endAt: candidateEnd, label: label))
                        if slots.count >= limit { return slots }
                        cursor = candidateEnd
                        continue
                    }
                }
                cursor = cursor.addingTimeInterval(1800) // Step 30 mins
            }
        }
        return slots
    }

    // MARK: - Private Parsing Helpers

    private static func adjustHourForPeriod(_ hour: Int, period: String) -> Int {
        let p = period.lowercased()
        if (p == "pm" || p == "chiều" || p == "tối") && hour >= 1 && hour <= 11 {
            return hour + 12
        }
        if (p == "am" || p == "sáng") && hour == 12 {
            return 0
        }
        return hour
    }

    private static func inferPeriodHint(_ lower: String) -> String {
        if lower.contains("chiều") || lower.contains("tối") { return "chiều" }
        if lower.contains("sáng") { return "sáng" }
        return ""
    }

    private static func extractVietnameseWeekday(from lower: String) -> Int? {
        if lower.contains("chủ nhật") || lower.contains("cn ") { return 1 }
        if lower.contains("thứ 2") || lower.contains("thứ hai") || lower.contains("t2") { return 2 }
        if lower.contains("thứ 3") || lower.contains("thứ ba") || lower.contains("t3") { return 3 }
        if lower.contains("thứ 4") || lower.contains("thứ tư") || lower.contains("t4") { return 4 }
        if lower.contains("thứ 5") || lower.contains("thứ năm") || lower.contains("t5") { return 5 }
        if lower.contains("thứ 6") || lower.contains("thứ sáu") || lower.contains("t6") { return 6 }
        if lower.contains("thứ 7") || lower.contains("thứ bảy") || lower.contains("t7") { return 7 }
        return nil
    }

    private static func nextDateForWeekday(_ targetWeekday: Int, from ref: Date, forceNextWeek: Bool) -> Date {
        let cal = Calendar.current
        let curWd = cal.component(.weekday, from: ref)
        var delta = (targetWeekday - curWd + 7) % 7
        if delta == 0 || forceNextWeek { delta += 7 }
        return cal.date(byAdding: .day, value: delta, to: ref) ?? ref
    }

    private static func extractCleanTitle(from text: String, meetingURL: String?, platform: MeetingPlatform) -> String {
        var work = text
        if let u = meetingURL { work = work.replacingOccurrences(of: u, with: "") }
        let lines = work.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("http") }
        let first = lines.first ?? ""
        if first.count >= 4 {
            let clean = first
                .replacingOccurrences(of: #"^(?:chủ đề|tiêu đề|subject|topic|lịch họp|mời họp)\s*[:\-]\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 3 {
                return String(clean.prefix(90))
            }
        }
        return "Cuộc họp \(platform.rawValue)"
    }

    private static func extractAttendeesHint(from text: String) -> String {
        var found: [String] = []
        if let rx = try? NSRegularExpression(pattern: #"(?:tham dự|người tham dự|attendees|với|cùng)\s*[:\-]?\s*([^\n.;]{2,80})"#, options: [.caseInsensitive]),
           let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let r = Range(m.range(at: 1), in: text) {
            let seg = String(text[r])
                .replacingOccurrences(of: #"\s+(?:qua|tại|lúc|vào|link|https?://).*$"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !seg.isEmpty { found.append(seg) }
        }
        return found.joined(separator: ", ")
    }

    private static func parseICSDate(_ raw: String, params: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        if s.hasSuffix("Z") {
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return df.date(from: s)
        }
        if s.contains("T") {
            if let tz = extractICSTZID(from: params) {
                df.timeZone = tz
            } else {
                df.timeZone = TimeZone.current
            }
            df.dateFormat = "yyyyMMdd'T'HHmmss"
            return df.date(from: s)
        }
        if s.count == 8 {
            df.timeZone = TimeZone.current
            df.dateFormat = "yyyyMMdd"
            return df.date(from: s)
        }
        return nil
    }

    private static func extractICSTZID(from params: String) -> TimeZone? {
        guard let rx = try? NSRegularExpression(pattern: #"TZID=([^;:]+)"#, options: [.caseInsensitive]),
              let m = rx.firstMatch(in: params, range: NSRange(params.startIndex..<params.endIndex, in: params)),
              let r = Range(m.range(at: 1), in: params) else { return nil }
        let tzName = String(params[r]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        if let direct = TimeZone(identifier: tzName) { return direct }
        if tzName.lowercased().contains("se asia") || tzName.lowercased().contains("bangkok") || tzName.lowercased().contains("ho chi minh") || tzName.lowercased().contains("indochina") {
            return TimeZone(identifier: "Asia/Ho_Chi_Minh")
        }
        return nil
    }

    private static func extractICSCN(from params: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: #"CN=([^;:]+)"#, options: [.caseInsensitive]),
              let m = rx.firstMatch(in: params, range: NSRange(params.startIndex..<params.endIndex, in: params)),
              let r = Range(m.range(at: 1), in: params) else { return nil }
        return String(params[r]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
    }

    private static func extractICSEmail(from val: String) -> String? {
        let s = val.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("mailto:") { return String(s.dropFirst(7)) }
        return s.contains("@") ? s : nil
    }

    private static func unescapeICSText(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
