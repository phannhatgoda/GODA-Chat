import AppKit
import Foundation

/// Exports formatted executive meeting minutes as a genuine `.docx` (Office Open XML) file
/// using macOS AppKit `NSAttributedString` HTML -> DOCX conversion:
/// - Preserves Vietnamese typography, bold/italic, nested 2-level bullets, Markdown tables (Action Items),
///   corporate metadata table, GODA Blue x Gold styling, and a 2-column signature block!
enum DocxExporter {
    static func buildStyledHTML(meeting: MeetingRecord, bodyMarkdown: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM/yyyy HH:mm"

        let hasSectionOneMeta = bodyMarkdown.contains("## I. Thông tin chung") || bodyMarkdown.contains("## I. THÔNG TIN CHUNG")
        let metaTableHTML: String = hasSectionOneMeta ? "" : """
          <table class="meta-table">
            <tr><td class="meta-key">Thời gian</td><td>\(fmt.string(from: meeting.meetingDate))</td></tr>
            <tr><td class="meta-key">Địa điểm / Kênh</td><td>\(escapeHTML(meeting.location))</td></tr>
            <tr><td class="meta-key">Mẫu biên bản</td><td>\(escapeHTML(meeting.template.rawValue))</td></tr>
            <tr><td class="meta-key">Thành phần tham dự</td><td>\(escapeHTML(meeting.attendees.isEmpty ? "Chưa ghi nhận" : meeting.attendees))</td></tr>
          </table>
        """

        let htmlBody = markdownToHTML(bodyMarkdown)
        return """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
        <meta charset="utf-8">
        <style>
          body { font-family: -apple-system, "Segoe UI", Arial, sans-serif; color: #132248; font-size: 11pt; line-height: 1.55; margin: 28px; }
          .doc-top { text-align: right; font-size: 9pt; color: #1E40AF; border-bottom: 1.5px solid #132248; padding-bottom: 4px; margin-bottom: 14px; letter-spacing: 0.4px; }
          .banner { text-align: center; border-bottom: 2.5px solid #F0B55C; padding-bottom: 10px; margin-bottom: 14px; }
          .banner-kicker { color: #1E40AF; font-size: 12pt; font-weight: 700; letter-spacing: 0.8px; margin: 0 0 4px 0; text-transform: uppercase; }
          h1 { color: #132248; font-size: 16.5pt; margin: 0; }
          h2 { color: #132248; font-size: 12.5pt; margin-top: 18px; margin-bottom: 6px; border-bottom: 1px solid #F4C77E; padding-bottom: 3px; }
          h3 { color: #1E40AF; font-size: 11.2pt; margin-top: 12px; margin-bottom: 4px; }
          ul { margin-top: 4px; margin-bottom: 6px; padding-left: 20px; }
          ul ul { margin-top: 3px; margin-bottom: 3px; padding-left: 18px; }
          li { margin-bottom: 4px; }
          p { margin: 6px 0; }
          table { width: 100%; border-collapse: collapse; margin-top: 8px; margin-bottom: 10px; font-size: 10.2pt; }
          th, td { border: 1px solid #cbd5e1; padding: 6px 8px; text-align: left; vertical-align: top; }
          th { background-color: #132248; color: #ffffff; font-weight: 600; }
          tr:nth-child(even) td { background-color: #f8fafc; }
          .meta-table td { border: 1px solid #dbeafe; }
          .meta-key { width: 26%; background-color: #eff6ff; color: #132248; font-weight: 600; }
          .sig-table { width: 100%; border-collapse: collapse; margin-top: 26px; }
          .sig-table td { border: none; text-align: center; width: 50%; padding: 8px 12px; background-color: transparent !important; }
          .sig-title { font-weight: 700; color: #132248; font-size: 10.5pt; }
          .sig-hint { font-style: italic; color: #64748b; font-size: 9.5pt; }
          .footer { margin-top: 24px; font-size: 8.8pt; color: #64748b; border-top: 1px solid #e2e8f0; padding-top: 6px; text-align: center; }
        </style>
        </head>
        <body>
          <div class="doc-top"><b>BIÊN BẢN CUỘC HỌP</b> &nbsp;|&nbsp; TÀI LIỆU NỘI BỘ</div>
          <div class="banner">
            <p class="banner-kicker">BIÊN BẢN CUỘC HỌP</p>
            <h1>\(escapeHTML(meeting.title))</h1>
          </div>
          \(metaTableHTML)
          \(htmlBody)
          <table class="sig-table">
            <tr>
              <td><div class="sig-title">NGƯỜI GHI BIÊN BẢN</div><div class="sig-hint">(Ký và ghi rõ họ tên)</div><br/><br/><br/></td>
              <td><div class="sig-title">CHỦ TRÌ CUỘC HỌP</div><div class="sig-hint">(Ký và ghi rõ họ tên)</div><br/><br/><br/></td>
            </tr>
          </table>
          <div class="footer">Biên bản được tổng hợp &amp; định dạng bằng <b>GODA Chat • GODA MiT</b>.</div>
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

    /// Converts executive Markdown (including H2/H3, 2-level nested bullets, and pipe-delimited Markdown tables) into clean HTML.
    static func markdownToHTML(_ md: String) -> String {
        let rawLines = md.components(separatedBy: .newlines)
        var out: [String] = []
        var listDepth = 0 // 0 = none, 1 = <ul>, 2 = <ul><ul>
        var i = 0

        func closeLists(to target: Int = 0) {
            while listDepth > target {
                out.append("</ul>")
                listDepth -= 1
            }
        }

        while i < rawLines.count {
            let raw = rawLines[i]
            let leadingSpaces = raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line.isEmpty {
                closeLists()
                i += 1
                continue
            }

            // Markdown pipe table block (`| A | B |` followed by `| --- | --- |`)
            if line.hasPrefix("|") && line.hasSuffix("|") {
                var tableRows: [[String]] = []
                while i < rawLines.count {
                    let tLine = rawLines[i].trimmingCharacters(in: .whitespaces)
                    guard tLine.hasPrefix("|") && tLine.hasSuffix("|") else { break }
                    let inner = tLine.dropFirst().dropLast()
                    let cells = inner.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    tableRows.append(cells)
                    i += 1
                }
                closeLists()
                if !tableRows.isEmpty {
                    out.append("<table>")
                    var bodyStart = 0
                    if tableRows.count >= 2 && tableRows[1].allSatisfy({ cell in
                        let c = cell.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "").trimmingCharacters(in: .whitespaces)
                        return c.isEmpty && cell.contains("-")
                    }) {
                        out.append("<thead><tr>" + tableRows[0].map { "<th>\(inlineMD($0))</th>" }.joined() + "</tr></thead>")
                        bodyStart = 2
                    }
                    out.append("<tbody>")
                    for r in tableRows.dropFirst(bodyStart) {
                        out.append("<tr>" + r.map { "<td>\(inlineMD($0))</td>" }.joined() + "</tr>")
                    }
                    out.append("</tbody></table>")
                }
                continue
            }

            if line.hasPrefix("# ") {
                closeLists()
                // Skip duplicate H1 title since corporate banner displays it
            } else if line.hasPrefix("## ") {
                closeLists()
                out.append("<h2>\(inlineMD(String(line.dropFirst(3))))</h2>")
            } else if line.hasPrefix("### ") {
                closeLists()
                out.append("<h3>\(inlineMD(String(line.dropFirst(4))))</h3>")
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- ") || line.hasPrefix("* ") {
                let targetDepth = leadingSpaces >= 2 ? 2 : 1
                if listDepth == 0 {
                    out.append("<ul>")
                    listDepth = 1
                }
                if targetDepth == 2 && listDepth == 1 {
                    out.append("<ul>")
                    listDepth = 2
                } else if targetDepth == 1 && listDepth == 2 {
                    out.append("</ul>")
                    listDepth = 1
                }
                let item: String
                if line.hasPrefix("- [ ] ") {
                    item = "☐ " + String(line.dropFirst(6))
                } else if line.hasPrefix("- [x] ") {
                    item = "☑ " + String(line.dropFirst(6))
                } else {
                    item = String(line.dropFirst(2))
                }
                out.append("<li>\(inlineMD(item))</li>")
            } else if line.hasPrefix("---") {
                closeLists()
                out.append("<hr/>")
            } else {
                closeLists()
                out.append("<p>\(inlineMD(line))</p>")
            }
            i += 1
        }
        closeLists()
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
