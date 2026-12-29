import AppKit
import Foundation
import PDFKit
import Vision

/// Manages meeting context attachments (Slide, Docs, PDF, Sheet, Image OCR, Links),
/// local text extraction for AI cross-referencing, and automatic 7-day retention cleanup.
enum MeetingAttachmentManager {
    static let maxLocalCopyBytes: Int64 = 50 * 1024 * 1024 // 50 MB cap to keep storage lean
    static let maxExtractedCharsPerItem: Int = 24_000

    static var defaultStorageRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport
            .appendingPathComponent("GODA Chat", isDirectory: true)
            .appendingPathComponent("MeetingAttachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Kind Classification

    static func classifyKind(for url: URL) -> MeetingAttachmentKind {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pptx", "ppt", "key", "odp":
            return .slide
        case "pdf", "docx", "doc", "rtf", "rtfd", "pages", "odt", "txt", "md", "markdown":
            return .document
        case "xlsx", "xls", "csv", "tsv", "numbers":
            return .sheet
        case "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "bmp", "gif":
            return .image
        default:
            return .other
        }
    }

    // MARK: - Import File (Local Copy + Native Text / OCR Extraction)

    static func importFile(
        from sourceURL: URL,
        for meetingID: UUID,
        retentionDays: Int = 7,
        now: Date = Date(),
        storageRoot: URL? = nil
    ) async -> MeetingAttachment {
        let root = storageRoot ?? defaultStorageRoot
        let meetingDir = root.appendingPathComponent(meetingID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: meetingDir, withIntermediateDirectories: true)

        let originalName = sourceURL.lastPathComponent
        let kind = classifyKind(for: sourceURL)
        let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        let attID = UUID()
        let safeName = sanitizeFilename(originalName)
        let destURL = meetingDir.appendingPathComponent("\(attID.uuidString.prefix(8))-\(safeName)")

        var storedPath: String? = nil
        var copyNote = ""
        if fileSize <= maxLocalCopyBytes {
            do {
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
                storedPath = destURL.path
            } catch {
                copyNote = "Không lưu được bản sao cục bộ (\(error.localizedDescription))"
            }
        } else {
            copyNote = "Tệp >50MB — chỉ giữ nội dung trích xuất, không nhân bản tệp gốc"
        }

        let targetURL = storedPath.map { URL(fileURLWithPath: $0) } ?? sourceURL
        let extracted = await Task.detached(priority: .userInitiated) {
            extractTextFromLocalFile(url: targetURL, kind: kind)
        }.value

        let cleanText = String(extracted.text.prefix(maxExtractedCharsPerItem))
        let noteParts = [extracted.note, copyNote].filter { !$0.isEmpty }
        let safeDays = max(1, retentionDays)
        let expDate = Calendar.current.date(byAdding: .day, value: safeDays, to: now)

        return MeetingAttachment(
            id: attID,
            kind: kind,
            name: originalName,
            sourceURL: sourceURL.path,
            localFilePath: storedPath,
            fileSizeBytes: storedPath != nil ? fileSize : 0,
            extractedText: cleanText,
            extractionNote: noteParts.joined(separator: " • "),
            addedAt: now,
            expiresAt: expDate,
            keepForever: false
        )
    }

    // MARK: - Import Web / Cloud Link (Google Docs/Slides/Sheets & Web Pages)

    static func googleWorkspaceExportURL(for url: URL) -> (exportURL: URL, label: String)? {
        let host = (url.host ?? "").lowercased()
        guard host.contains("docs.google.com") else { return nil }
        let path = url.path
        if let id = extractGoogleDocID(from: path, segment: "/document/d/") {
            return (URL(string: "https://docs.google.com/document/d/\(id)/export?format=txt")!, "Google Docs")
        }
        if let id = extractGoogleDocID(from: path, segment: "/presentation/d/") {
            return (URL(string: "https://docs.google.com/presentation/d/\(id)/export/txt")!, "Google Slides")
        }
        if let id = extractGoogleDocID(from: path, segment: "/spreadsheets/d/") {
            return (URL(string: "https://docs.google.com/spreadsheets/d/\(id)/export?format=csv")!, "Google Sheets")
        }
        return nil
    }

    private static func extractGoogleDocID(from path: String, segment: String) -> String? {
        guard let range = path.range(of: segment) else { return nil }
        let rest = path[range.upperBound...]
        let id = rest.split(separator: "/").first.map(String.init) ?? ""
        return id.count >= 10 ? id : nil
    }

    static func importLink(
        _ rawInput: String,
        retentionDays: Int = 7,
        now: Date = Date()
    ) async -> MeetingAttachment? {
        var trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else { return nil }

        let safeDays = max(1, retentionDays)
        let expDate = Calendar.current.date(byAdding: .day, value: safeDays, to: now)

        var displayName = host
        var extractedText = ""
        var note = ""

        // Try direct export for public Google Docs / Slides / Sheets first
        if let gw = googleWorkspaceExportURL(for: url) {
            displayName = "\(gw.label) (\(host))"
            if let fetched = await fetchURLText(gw.exportURL, expectPlainText: true),
               !fetched.requiresLogin, !fetched.text.isEmpty {
                extractedText = String(fetched.text.prefix(maxExtractedCharsPerItem))
                note = "\(gw.label) • \(formatCharCount(extractedText.count))"
            } else {
                note = "\(gw.label) yêu cầu đăng nhập — giữ link tham chiếu (nên tải PDF/DOCX kéo thả vào để AI đọc toàn văn)"
            }
        } else {
            if let fetched = await fetchURLText(url, expectPlainText: false) {
                if let t = fetched.title, !t.isEmpty { displayName = t }
                if fetched.requiresLogin {
                    note = "Trang cần đăng nhập — giữ link tham chiếu"
                } else if !fetched.text.isEmpty {
                    extractedText = String(fetched.text.prefix(maxExtractedCharsPerItem))
                    note = "Đọc từ web • \(formatCharCount(extractedText.count))"
                } else {
                    note = "Đã lưu link (trang động không có văn bản tĩnh)"
                }
            } else {
                note = "Không tải được nội dung từ link — vẫn giữ URL tham chiếu"
            }
        }

        return MeetingAttachment(
            kind: .link,
            name: displayName,
            sourceURL: trimmed,
            localFilePath: nil,
            fileSizeBytes: 0,
            extractedText: extractedText,
            extractionNote: note,
            addedAt: now,
            expiresAt: expDate,
            keepForever: false
        )
    }

    private static func fetchURLText(_ url: URL, expectPlainText: Bool) async -> (title: String?, text: String, requiresLogin: Bool)? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            if http.statusCode == 401 || http.statusCode == 403 {
                return (nil, "", true)
            }
            guard (200...299).contains(http.statusCode) else { return nil }
            let finalURL = (resp.url?.absoluteString ?? "").lowercased()
            if finalURL.contains("accounts.google.com") || finalURL.contains("login.microsoftonline.com") {
                return (nil, "", true)
            }
            let capped = data.prefix(1_500_000)
            let rawStr = String(data: capped, encoding: .utf8) ?? String(data: capped, encoding: .isoLatin1) ?? ""
            if expectPlainText && !rawStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("<!doctype html") && !rawStr.lowercased().contains("<html") {
                return (nil, normalizeExtractedWhitespace(rawStr), false)
            }
            let parsed = stripHTMLToReadableText(rawStr)
            return (parsed.title, parsed.text, false)
        } catch {
            return nil
        }
    }

    // MARK: - Local Retention & Auto-Cleanup (Default 7 Days Unless Kept!)

    static func toggleKeepForever(
        _ attachment: MeetingAttachment,
        retentionDays: Int = 7,
        now: Date = Date()
    ) -> MeetingAttachment {
        var copy = attachment
        copy.keepForever.toggle()
        if copy.keepForever {
            copy.expiresAt = nil
        } else {
            copy.expiresAt = Calendar.current.date(byAdding: .day, value: max(1, retentionDays), to: now)
        }
        return copy
    }

    static func deleteAttachmentFiles(_ attachment: MeetingAttachment) {
        if let path = attachment.localFilePath, !path.isEmpty {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    static func deleteAllFiles(for meetingID: UUID, storageRoot: URL? = nil) {
        let root = storageRoot ?? defaultStorageRoot
        let dir = root.appendingPathComponent(meetingID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Automatically deletes expired local files and removes expired unpinned attachments (default 7 days).
    /// Pinned attachments (`keepForever == true`) are NEVER deleted!
    static func purgeExpiredAttachments(
        in meetings: [MeetingRecord],
        now: Date = Date(),
        storageRoot: URL? = nil
    ) -> (updatedMeetings: [MeetingRecord], changedIDs: [UUID], removedCount: Int, freedBytes: Int64) {
        var result: [MeetingRecord] = []
        var changedIDs: [UUID] = []
        var removedCount = 0
        var freedBytes: Int64 = 0

        for var m in meetings {
            guard !m.attachments.isEmpty else {
                result.append(m)
                continue
            }
            var kept: [MeetingAttachment] = []
            var didMutate = false
            for att in m.attachments {
                if !att.keepForever, let exp = att.expiresAt, exp <= now {
                    if let path = att.localFilePath, FileManager.default.fileExists(atPath: path) {
                        let sz = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? att.fileSizeBytes
                        freedBytes += max(0, sz)
                        try? FileManager.default.removeItem(atPath: path)
                    }
                    removedCount += 1
                    didMutate = true
                } else {
                    kept.append(att)
                }
            }
            if didMutate {
                m.attachments = kept
                changedIDs.append(m.id)
                // Clean empty folder if no local files remain
                if !kept.contains(where: { $0.localFilePath != nil }) {
                    deleteAllFiles(for: m.id, storageRoot: storageRoot)
                }
            }
            result.append(m)
        }
        return (result, changedIDs, removedCount, freedBytes)
    }

    static func totalManagedStorageBytes(storageRoot: URL? = nil) -> Int64 {
        let root = storageRoot ?? defaultStorageRoot
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               vals.isRegularFile == true {
                total += Int64(vals.fileSize ?? 0)
            }
        }
        return total
    }

    static func formattedByteSize(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB", max(1, kb)) }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }

    // MARK: - AI Context Builder (Cross-Reference Slide / Docs / Link vs Transcript)

    static func buildAIContextBlock(for attachments: [MeetingAttachment], maxTotalChars: Int = 14_000) -> String {
        guard !attachments.isEmpty else { return "" }
        let perItemBudget = max(1200, maxTotalChars / max(1, attachments.count))
        var sections: [String] = []
        var totalUsed = 0

        for (idx, att) in attachments.enumerated() {
            let urlHint = (att.kind == .link && !(att.sourceURL ?? "").isEmpty) ? " | URL: \(att.sourceURL!)" : ""
            let header = "### TÀI LIỆU \(idx + 1): [\(att.kind.rawValue)] \(att.name)\(urlHint)"
            let body = att.extractedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty {
                sections.append("\(header)\n(Không có nội dung văn bản trích xuất — dùng tiêu đề/URL để tham chiếu ngữ cảnh)")
                continue
            }
            let remaining = max(0, maxTotalChars - totalUsed)
            guard remaining > 120 else { break }
            let allowance = min(perItemBudget, remaining)
            let clipped = body.count > allowance ? (String(body.prefix(allowance)) + "\n…(còn tiếp)") : body
            sections.append("\(header)\n\(clipped)")
            totalUsed += clipped.count
        }
        return sections.joined(separator: "\n\n")
    }

    // MARK: - Native Text Extractors (PDF, PPTX, DOCX, XLSX, RTF/DOC, Plain Text, Image OCR)

    static func extractTextFromLocalFile(url: URL, kind: MeetingAttachmentKind) -> (text: String, note: String) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf":
            return extractPDF(url: url)
        case "pptx":
            return extractPPTX(url: url)
        case "docx":
            return extractDOCX(url: url)
        case "xlsx":
            return extractXLSX(url: url)
        case "txt", "md", "markdown", "csv", "tsv", "json", "yaml", "yml", "xml":
            if let s = try? String(contentsOf: url, encoding: .utf8) {
                let norm = normalizeExtractedWhitespace(s)
                return (norm, "Văn bản • \(formatCharCount(norm.count))")
            }
            return ("", "Không đọc được tệp văn bản UTF-8")
        case "doc", "rtf", "rtfd", "odt", "html", "htm", "webarchive":
            let txt = runTextutil(url: url)
            if !txt.isEmpty {
                return (txt, "Tài liệu • \(formatCharCount(txt.count))")
            }
            return ("", "Không trích xuất được văn bản từ .\(ext)")
        case "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "bmp":
            let ocr = ocrImageFile(url: url)
            if !ocr.isEmpty {
                return (ocr, "OCR ảnh • \(formatCharCount(ocr.count))")
            }
            return ("", "Ảnh không có chữ rõ để OCR")
        default:
            // Try plain textUtil or UTF-8 if small
            let txt = runTextutil(url: url)
            if !txt.isEmpty {
                return (txt, "\(kind.rawValue) • \(formatCharCount(txt.count))")
            }
            return ("", "Đã đính kèm (định dạng .\(ext) không hỗ trợ đọc văn bản tự động)")
        }
    }

    private static func extractPDF(url: URL) -> (text: String, note: String) {
        guard let doc = PDFDocument(url: url) else {
            return ("", "Không mở được tệp PDF")
        }
        let pageCount = doc.pageCount
        guard pageCount > 0 else { return ("", "PDF rỗng") }

        var parts: [String] = []
        var ocrPages = 0
        for idx in 0..<min(pageCount, 40) {
            guard let page = doc.page(at: idx) else { continue }
            var pageText = normalizeExtractedWhitespace(page.string ?? "")
            // If a PDF slide page has no selectable text (e.g. exported image slide), run on-device Vision OCR!
            if pageText.count < 20 && ocrPages < 10 {
                let img = page.thumbnail(of: NSSize(width: 1400, height: 1050), for: .mediaBox)
                if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let ocr = ocrCGImage(cg)
                    if !ocr.isEmpty {
                        pageText = ocr
                        ocrPages += 1
                    }
                }
            }
            if !pageText.isEmpty {
                parts.append("--- Trang \(idx + 1) ---\n\(pageText)")
            }
        }
        let joined = parts.joined(separator: "\n\n")
        let ocrSuffix = ocrPages > 0 ? " (OCR \(ocrPages) trang)" : ""
        return (joined, "\(pageCount) trang\(ocrSuffix) • \(formatCharCount(joined.count))")
    }

    static func extractPPTX(url: URL) -> (text: String, note: String) {
        let entries = listZipEntries(url: url)
        let slideEntries = entries
            .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
            .sorted { extractLeadingNumber($0) < extractLeadingNumber($1) }
        guard !slideEntries.isEmpty else {
            return ("", "Không tìm thấy slide trong tệp PPTX")
        }
        let noteEntries = Dictionary(uniqueKeysWithValues: entries
            .filter { $0.hasPrefix("ppt/notesSlides/notesSlide") && $0.hasSuffix(".xml") }
            .map { (extractLeadingNumber($0), $0) }
        )

        var slidesText: [String] = []
        for entry in slideEntries.prefix(60) {
            let num = extractLeadingNumber(entry)
            if let xml = readZipEntry(url: url, entry: entry) {
                let body = extractOpenXMLText(xml, textTag: "a:t", paragraphTag: "a:p")
                var block = "--- Slide \(num) ---\n\(body)"
                if let noteEntry = noteEntries[num], let noteXML = readZipEntry(url: url, entry: noteEntry) {
                    let noteTxt = extractOpenXMLText(noteXML, textTag: "a:t", paragraphTag: "a:p")
                    if !noteTxt.isEmpty {
                        block += "\n[Ghi chú diễn giả]: \(noteTxt)"
                    }
                }
                if !body.isEmpty || block.contains("[Ghi chú diễn giả]") {
                    slidesText.append(block)
                }
            }
        }
        let joined = slidesText.joined(separator: "\n\n")
        return (joined, "\(slideEntries.count) slide • \(formatCharCount(joined.count))")
    }

    static func extractDOCX(url: URL) -> (text: String, note: String) {
        guard let xml = readZipEntry(url: url, entry: "word/document.xml") else {
            let fallback = runTextutil(url: url)
            return (fallback, fallback.isEmpty ? "Không đọc được DOCX" : "DOCX • \(formatCharCount(fallback.count))")
        }
        let body = extractOpenXMLText(xml, textTag: "w:t", paragraphTag: "w:p")
        return (body, "DOCX • \(formatCharCount(body.count))")
    }

    static func extractXLSX(url: URL) -> (text: String, note: String) {
        let entries = listZipEntries(url: url)
        let sharedXML = readZipEntry(url: url, entry: "xl/sharedStrings.xml") ?? ""
        let sharedStrings = extractTagValues(from: sharedXML, tag: "t")
        let sheetEntries = entries
            .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
            .sorted { extractLeadingNumber($0) < extractLeadingNumber($1) }
        guard !sheetEntries.isEmpty else { return ("", "Không tìm thấy sheet trong XLSX") }

        var parts: [String] = []
        for entry in sheetEntries.prefix(3) {
            guard let xml = readZipEntry(url: url, entry: entry) else { continue }
            let rows = parseXLSXRows(xml: xml, sharedStrings: sharedStrings, maxRows: 80)
            if !rows.isEmpty {
                parts.append("--- Sheet \(extractLeadingNumber(entry)) ---\n" + rows.joined(separator: "\n"))
            }
        }
        let joined = parts.joined(separator: "\n\n")
        return (joined, "\(sheetEntries.count) sheet • \(formatCharCount(joined.count))")
    }

    private static func parseXLSXRows(xml: String, sharedStrings: [String], maxRows: Int) -> [String] {
        guard let rowRegex = try? NSRegularExpression(pattern: #"<row[^>]*>(.*?)</row>"#, options: [.dotMatchesLineSeparators]),
              let cellRegex = try? NSRegularExpression(pattern: #"<c([^>]*)>(.*?)</c>"#, options: [.dotMatchesLineSeparators]),
              let valRegex = try? NSRegularExpression(pattern: #"<v[^>]*>(.*?)</v>"#, options: [.dotMatchesLineSeparators]),
              let inlineRegex = try? NSRegularExpression(pattern: #"<t[^>]*>(.*?)</t>"#, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let ns = xml as NSString
        let rowMatches = rowRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
        var lines: [String] = []
        for rm in rowMatches.prefix(maxRows) {
            let rowStr = ns.substring(with: rm.range(at: 1))
            let rns = rowStr as NSString
            let cells = cellRegex.matches(in: rowStr, range: NSRange(location: 0, length: rns.length))
            var vals: [String] = []
            for cm in cells.prefix(16) {
                let attrs = rns.substring(with: cm.range(at: 1))
                let inner = rns.substring(with: cm.range(at: 2))
                let ins = inner as NSString
                if attrs.contains("t=\"s\""),
                   let vm = valRegex.firstMatch(in: inner, range: NSRange(location: 0, length: ins.length)),
                   let idx = Int(ins.substring(with: vm.range(at: 1))),
                   idx >= 0 && idx < sharedStrings.count {
                    vals.append(sharedStrings[idx])
                } else if let im = inlineRegex.firstMatch(in: inner, range: NSRange(location: 0, length: ins.length)) {
                    vals.append(decodeXMLEntities(ins.substring(with: im.range(at: 1))))
                } else if let vm = valRegex.firstMatch(in: inner, range: NSRange(location: 0, length: ins.length)) {
                    vals.append(decodeXMLEntities(ins.substring(with: vm.range(at: 1))))
                }
            }
            let nonEmpty = vals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !nonEmpty.isEmpty {
                lines.append(nonEmpty.joined(separator: " | "))
            }
        }
        return lines
    }

    // MARK: - Vision On-Device OCR

    private static func ocrImageFile(url: URL) -> String {
        guard let nsImg = NSImage(contentsOf: url),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return ""
        }
        return ocrCGImage(cg)
    }

    private static func ocrCGImage(_ cgImage: CGImage) -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = ["vi-VN", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return normalizeExtractedWhitespace(lines.joined(separator: "\n"))
        } catch {
            return ""
        }
    }

    // MARK: - Low-Level XML / ZIP / HTML Helpers

    static func extractOpenXMLText(_ xml: String, textTag: String, paragraphTag: String) -> String {
        let pPattern = "<\(paragraphTag)(?:\\s[^>]*)?>(.*?)</\(paragraphTag)>"
        guard let pRegex = try? NSRegularExpression(pattern: pPattern, options: [.dotMatchesLineSeparators]) else {
            return extractTagValues(from: xml, tag: textTag).joined(separator: " ")
        }
        let ns = xml as NSString
        let matches = pRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
        var paragraphs: [String] = []
        for m in matches {
            let chunk = ns.substring(with: m.range(at: 1))
            let pieces = extractTagValues(from: chunk, tag: textTag)
            let line = pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { paragraphs.append(line) }
        }
        return normalizeExtractedWhitespace(paragraphs.joined(separator: "\n"))
    }

    private static func extractTagValues(from xml: String, tag: String) -> [String] {
        let pattern = "<\(tag)(?:\\s[^>]*)?>(.*?)</\(tag)>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = xml as NSString
        return regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map {
            decodeXMLEntities(ns.substring(with: $0.range(at: 1)))
        }
    }

    static func stripHTMLToReadableText(_ html: String) -> (title: String?, text: String) {
        var title: String? = nil
        if let tRegex = try? NSRegularExpression(pattern: #"<title[^>]*>(.*?)</title>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]),
           let m = tRegex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
           let r = Range(m.range(at: 1), in: html) {
            let t = decodeXMLEntities(String(html[r])).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { title = t }
        }
        var work = html
        for stripPat in [
            #"<script\b[^>]*>.*?</script>"#,
            #"<style\b[^>]*>.*?</style>"#,
            #"<noscript\b[^>]*>.*?</noscript>"#,
            #"<svg\b[^>]*>.*?</svg>"#,
        ] {
            if let rx = try? NSRegularExpression(pattern: stripPat, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                work = rx.stringByReplacingMatches(in: work, range: NSRange(work.startIndex..<work.endIndex, in: work), withTemplate: " ")
            }
        }
        if let brRx = try? NSRegularExpression(pattern: #"</?(?:p|div|br|li|h[1-6]|tr|section|article)\b[^>]*>"#, options: [.caseInsensitive]) {
            work = brRx.stringByReplacingMatches(in: work, range: NSRange(work.startIndex..<work.endIndex, in: work), withTemplate: "\n")
        }
        if let tagRx = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: []) {
            work = tagRx.stringByReplacingMatches(in: work, range: NSRange(work.startIndex..<work.endIndex, in: work), withTemplate: " ")
        }
        let decoded = decodeXMLEntities(work)
        return (title, normalizeExtractedWhitespace(decoded))
    }

    private static func decodeXMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func listZipEntries(url: URL) -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-Z1", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0, let str = String(data: data, encoding: .utf8) else { return [] }
            return str.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        } catch {
            return []
        }
    }

    private static func readZipEntry(url: URL, entry: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path, entry]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private static func runTextutil(url: URL) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        p.arguments = ["-convert", "txt", "-stdout", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0, let str = String(data: data, encoding: .utf8) else { return "" }
            return normalizeExtractedWhitespace(str)
        } catch {
            return ""
        }
    }

    private static func extractLeadingNumber(_ entry: String) -> Int {
        let digits = entry.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
        return Int(digits) ?? 0
    }

    private static func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let clean = name.components(separatedBy: invalid).joined(separator: "_")
        return clean.isEmpty ? "attachment" : String(clean.prefix(90))
    }

    private static func normalizeExtractedWhitespace(_ raw: String) -> String {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    private static func formatCharCount(_ count: Int) -> String {
        if count >= 1000 {
            return String(format: "%.1fK ký tự", Double(count) / 1000.0)
        }
        return "\(count) ký tự"
    }
}
