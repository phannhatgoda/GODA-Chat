import AppKit
import Foundation

/// Exports formatted meeting minutes as a genuine .docx (Office Open XML) file
/// using macOS AppKit NSAttributedString HTML -> DOCX conversion (preserves Vietnamese, bold, headings, tables!).
enum DocxExporter {
    static func buildStyledHTML(meeting: MeetingRecord, bodyMarkdown: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM/yyyy HH:mm"

        let htmlBody = markdownToHTML(bodyMarkdown)
        return """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
        <meta charset="utf-8">
        <style>
          body { font-family: -apple-system, "Segoe UI", Arial, sans-serif; color: #132248; font-size: 11.5pt; line-height: 1.5; margin: 28px; }
          .banner { border-bottom: 3px solid #F0B55C; padding-bottom: 10px; margin-bottom: 16px; }
          h1 { color: #132248; font-size: 18pt; margin: 0 0 6px 0; }
          h2 { color: #1E40AF; font-size: 13pt; margin-top: 18px; margin-bottom: 6px; border-bottom: 1px solid #F4C77E; padding-bottom: 3px; }
          h3 { color: #132248; font-size: 11.5pt; margin-top: 12px; }
          .meta { font-size: 10pt; color: #475569; margin: 2px 0; }
          ul { margin-top: 4px; padding-left: 20px; }
          li { margin-bottom: 4px; }
          p { margin: 6px 0; }
          table { width: 100%; border-collapse: collapse; margin-top: 8px; font-size: 10.5pt; }
          th, td { border: 1px solid #cbd5e1; padding: 6px 8px; text-align: left; }
          th { background-color: #FBF6EA; color: #132248; }
          .footer { margin-top: 24px; font-size: 9pt; color: #64748b; border-top: 1px solid #e2e8f0; padding-top: 8px; }
        </style>
        </head>
        <body>
          <div class="banner">
            <h1>\(escapeHTML(meeting.title))</h1>
            <p class="meta"><b>Thời gian:</b> \(fmt.string(from: meeting.meetingDate)) &nbsp;|&nbsp; <b>Địa điểm:</b> \(escapeHTML(meeting.location)) &nbsp;|&nbsp; <b>Mẫu:</b> \(escapeHTML(meeting.template.rawValue))</p>
            <p class="meta"><b>Người tham dự:</b> \(escapeHTML(meeting.attendees.isEmpty ? "Chưa ghi nhận" : meeting.attendees))</p>
          </div>
          \(htmlBody)
          <div class="footer">Biên bản được tạo &amp; chỉnh sửa bằng <b>GODA Chat • GODA MiT</b> (\(escapeHTML(meeting.engineUsed))).</div>
        </body>
        </html>
        """
    }

    static func exportDOCX(meeting: MeetingRecord, bodyMarkdown: String, to url: URL) throws {
        let html = buildStyledHTML(meeting: meeting, bodyMarkdown: bodyMarkdown)
        guard let htmlData = html.data(using: .utf8) else {
            throw NSError(domain: "GODA", code: 1, userInfo: [NSLocalizedDescriptionKey: "Không mã hóa được HTML"])
        }
        let attr = try NSAttributedString(
            data: htmlData,
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue,
            ],
            documentAttributes: nil
        )
        let docxData = try attr.data(
            from: NSRange(location: 0, length: attr.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
        )
        try docxData.write(to: url, options: .atomic)
    }

    static func exportHTML(meeting: MeetingRecord, bodyMarkdown: String, to url: URL) throws {
        let html = buildStyledHTML(meeting: meeting, bodyMarkdown: bodyMarkdown)
        try html.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func markdownToHTML(_ md: String) -> String {
        var out: [String] = []
        var inList = false
        for rawLine in md.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if inList { out.append("</ul>"); inList = false }
                continue
            }
            if line.hasPrefix("# ") {
                if inList { out.append("</ul>"); inList = false }
                // Skip duplicate H1 title since banner already displays it
                continue
            } else if line.hasPrefix("## ") {
                if inList { out.append("</ul>"); inList = false }
                out.append("<h2>\(inlineMD(String(line.dropFirst(3))))</h2>")
            } else if line.hasPrefix("### ") {
                if inList { out.append("</ul>"); inList = false }
                out.append("<h3>\(inlineMD(String(line.dropFirst(4))))</h3>")
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- ") {
                if !inList { out.append("<ul>"); inList = true }
                let item = line.hasPrefix("- [ ] ") ? "☐ " + String(line.dropFirst(6))
                    : (line.hasPrefix("- [x] ") ? "☑ " + String(line.dropFirst(6)) : String(line.dropFirst(2)))
                out.append("<li>\(inlineMD(item))</li>")
            } else if line.hasPrefix("---") {
                if inList { out.append("</ul>"); inList = false }
                out.append("<hr/>")
            } else {
                if inList { out.append("</ul>"); inList = false }
                out.append("<p>\(inlineMD(line))</p>")
            }
        }
        if inList { out.append("</ul>") }
        return out.joined(separator: "\n")
    }

    private static func inlineMD(_ text: String) -> String {
        var s = escapeHTML(text)
        // Bold **text**
        if let bold = try? NSRegularExpression(pattern: #"\*\*(.+?)\*\*"#) {
            s = bold.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "<b>$1</b>")
        }
        // Italic _text_
        if let ital = try? NSRegularExpression(pattern: #"(?<!\w)_(.+?)_(?!\w)"#) {
            s = ital.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "<i>$1</i>")
        }
        return s
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
