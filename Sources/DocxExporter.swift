import AppKit
import Foundation
import WebKit

/// Exports formatted executive meeting minutes as `.docx` (Office Open XML), vector `.pdf`, or styled `.html`,
/// AND powers the gorgeous in-app Docs viewer inside GODA MiT (`Biên bản (Docs)`).
enum DocxExporter {
    enum ExportFormat: String {
        case docx
        case pdf
        case html
    }

    static func buildStyledHTML(
        meeting: MeetingRecord,
        bodyMarkdown: String,
        forInAppPreview: Bool = false
    ) -> String {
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

        let htmlBody = markdownToHTML(bodyMarkdown, enhanceBadges: true)
        let pageWrapperCSS = forInAppPreview
            ? """
              html { background: #F3F4F6; }
              body { background: transparent; margin: 0; padding: 22px 24px 36px 24px; }
              .sheet {
                max-width: 840px;
                margin: 0 auto;
                background: #ffffff;
                border: 1px solid #e2e8f0;
                border-radius: 14px;
                padding: 32px 38px 34px 38px;
                box-shadow: 0 8px 28px rgba(19, 34, 72, 0.07);
              }
            """
            : """
              body { background: #ffffff; margin: 24px 28px; padding: 0; }
              .sheet { width: 100%; }
            """

        return """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
        <meta charset="utf-8">
        <style>
          \(pageWrapperCSS)
          body, .sheet { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Arial, sans-serif; color: #1E293B; font-size: 11pt; line-height: 1.6; }
          .doc-top { display: flex; justify-content: space-between; align-items: center; font-size: 8.8pt; color: #1E40AF; border-bottom: 1.5px solid #132248; padding-bottom: 6px; margin-bottom: 16px; letter-spacing: 0.4px; }
          .doc-top-right { color: #8F5810; font-weight: 600; }
          .banner { text-align: center; border-bottom: 2.5px solid #F0B55C; padding-bottom: 12px; margin-bottom: 18px; }
          .banner-kicker { color: #1E40AF; font-size: 10.5pt; font-weight: 700; letter-spacing: 1.2px; margin: 0 0 5px 0; text-transform: uppercase; }
          h1 { color: #132248; font-size: 17pt; font-weight: 800; margin: 0; line-height: 1.3; }
          h2 {
            color: #132248;
            font-size: 12.6pt;
            font-weight: 700;
            margin-top: 22px;
            margin-bottom: 8px;
            padding: 5px 10px;
            background: #F8FAFC;
            border-left: 4px solid #1E40AF;
            border-bottom: 1px solid #E2E8F0;
            border-radius: 4px;
          }
          h3 { color: #1E40AF; font-size: 11.2pt; font-weight: 700; margin-top: 14px; margin-bottom: 5px; }
          ul { margin-top: 4px; margin-bottom: 8px; padding-left: 20px; }
          ul ul { margin-top: 4px; margin-bottom: 4px; padding-left: 18px; list-style-type: circle; }
          li { margin-bottom: 5px; }
          li b { color: #132248; }
          p { margin: 6px 0 8px 0; }
          .summary-box {
            background: #FBF6EA;
            border: 1px solid #F0B55C;
            border-left: 4px solid #C9853E;
            border-radius: 8px;
            padding: 11px 14px;
            margin: 8px 0 12px 0;
            color: #132248;
          }
          table { width: 100%; border-collapse: collapse; margin-top: 10px; margin-bottom: 14px; font-size: 10pt; page-break-inside: auto; }
          tr { page-break-inside: avoid; }
          th, td { border: 1px solid #CBD5E1; padding: 7px 9px; text-align: left; vertical-align: top; }
          th { background-color: #132248; color: #FFFFFF; font-weight: 600; font-size: 9.6pt; }
          tr:nth-child(even) td { background-color: #F8FAFC; }
          .meta-table td { border: 1px solid #DBEAFE; }
          .meta-key { width: 26%; background-color: #EFF6FF; color: #132248; font-weight: 600; }
          .badge-high { display: inline-block; padding: 2px 8px; border-radius: 99px; background: #FEE2E2; color: #B91C1C; font-weight: 700; font-size: 8.8pt; }
          .badge-med { display: inline-block; padding: 2px 8px; border-radius: 99px; background: #FEF3C7; color: #92400E; font-weight: 700; font-size: 8.8pt; }
          .badge-low { display: inline-block; padding: 2px 8px; border-radius: 99px; background: #E2E8F0; color: #334155; font-weight: 600; font-size: 8.8pt; }
          .note-muted { font-style: italic; color: #64748B; font-size: 9.5pt; background: #F8FAFC; border-radius: 6px; padding: 7px 10px; border: 1px dashed #CBD5E1; margin-top: 14px; }
          .sig-table { width: 100%; border-collapse: collapse; margin-top: 28px; page-break-inside: avoid; }
          .sig-table td { border: none; text-align: center; width: 50%; padding: 8px 12px; background-color: transparent !important; }
          .sig-title { font-weight: 700; color: #132248; font-size: 10.5pt; }
          .sig-hint { font-style: italic; color: #64748B; font-size: 9.3pt; }
          .footer { margin-top: 22px; font-size: 8.6pt; color: #64748B; border-top: 1px solid #E2E8F0; padding-top: 7px; text-align: center; }
        </style>
        </head>
        <body>
          <div class="sheet">
            <div class="doc-top">
              <span><b>BIÊN BẢN CUỘC HỌP</b> &nbsp;|&nbsp; TÀI LIỆU NỘI BỘ</span>
              <span class="doc-top-right">\(fmt.string(from: meeting.meetingDate))</span>
            </div>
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
          </div>
        </body>
        </html>
        """
    }

    static func exportDOCX(meeting: MeetingRecord, bodyMarkdown: String, to url: URL) throws {
        let html = buildStyledHTML(meeting: meeting, bodyMarkdown: bodyMarkdown, forInAppPreview: false)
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

    /// Exports a crisp vector PDF preserving full CSS colors, shaded tables, priority badges & Vietnamese typography
    /// using macOS WebKit `WKWebView.createPDF`.
    @MainActor
    static func exportPDF(meeting: MeetingRecord, bodyMarkdown: String, to url: URL) async throws {
        let html = buildStyledHTML(meeting: meeting, bodyMarkdown: bodyMarkdown, forInAppPreview: false)
        let renderer = OffscreenPDFRenderer()
        let pdfData = try await renderer.renderPDF(html: html)
        try pdfData.write(to: url, options: .atomic)
    }

    static func exportHTML(meeting: MeetingRecord, bodyMarkdown: String, to url: URL) throws {
        let html = buildStyledHTML(meeting: meeting, bodyMarkdown: bodyMarkdown, forInAppPreview: true)
        try html.write(to: url, atomically: true, encoding: .utf8)
    }

    @MainActor
    static func writeTempExportFile(meeting: MeetingRecord, bodyMarkdown: String, format: ExportFormat) async throws -> URL {
        let safeBase = meeting.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = "\(safeBase.isEmpty ? "Bien-ban-hop" : String(safeBase.prefix(64))).\(format.rawValue)"
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("GODA-MiT-Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outURL = dir.appendingPathComponent(name)
        switch format {
        case .docx:
            try exportDOCX(meeting: meeting, bodyMarkdown: bodyMarkdown, to: outURL)
        case .pdf:
            try await exportPDF(meeting: meeting, bodyMarkdown: bodyMarkdown, to: outURL)
        case .html:
            try exportHTML(meeting: meeting, bodyMarkdown: bodyMarkdown, to: outURL)
        }
        return outURL
    }

    /// Converts executive Markdown (including H2/H3, 2-level nested bullets, summary callout & pipe-delimited tables) into rich HTML.
    static func markdownToHTML(_ md: String, enhanceBadges: Bool = true) -> String {
        let rawLines = md.components(separatedBy: .newlines)
        var out: [String] = []
        var listDepth = 0
        var inSummarySection = false
        var i = 0

        func closeLists(to target: Int = 0) {
            while listDepth > target {
                out.append("</ul>")
                listDepth -= 1
            }
        }

        func formatTableCell(_ rawCell: String) -> String {
            let trimmed = rawCell.trimmingCharacters(in: .whitespaces)
            if enhanceBadges {
                switch trimmed.lowercased() {
                case "cao", "high":
                    return "<span class=\"badge-high\">Cao</span>"
                case "trung bình", "medium":
                    return "<span class=\"badge-med\">Trung bình</span>"
                case "thấp", "low":
                    return "<span class=\"badge-low\">Thấp</span>"
                default:
                    break
                }
            }
            return inlineMD(trimmed)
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
                inSummarySection = false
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
                        out.append("<tr>" + r.map { "<td>\(formatTableCell($0))</td>" }.joined() + "</tr>")
                    }
                    out.append("</tbody></table>")
                }
                continue
            }

            if line.hasPrefix("# ") {
                closeLists()
                inSummarySection = false
            } else if line.hasPrefix("## ") {
                closeLists()
                let heading = String(line.dropFirst(3))
                inSummarySection = heading.lowercased().contains("tóm tắt")
                out.append("<h2>\(inlineMD(heading))</h2>")
            } else if line.hasPrefix("### ") {
                closeLists()
                inSummarySection = false
                out.append("<h3>\(inlineMD(String(line.dropFirst(4))))</h3>")
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- ") || line.hasPrefix("* ") {
                inSummarySection = false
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
                inSummarySection = false
                out.append("<hr/>")
            } else if line.hasPrefix("_Ghi chú:") && line.hasSuffix("_") {
                closeLists()
                inSummarySection = false
                out.append("<div class=\"note-muted\">\(inlineMD(line))</div>")
            } else {
                closeLists()
                if inSummarySection {
                    out.append("<div class=\"summary-box\">\(inlineMD(line))</div>")
                    inSummarySection = false
                } else {
                    out.append("<p>\(inlineMD(line))</p>")
                }
            }
            i += 1
        }
        closeLists()
        return out.joined(separator: "\n")
    }

    private static func inlineMD(_ text: String) -> String {
        var s = escapeHTML(text)
        if let bold = try? NSRegularExpression(pattern: #"\*\*(.+?)\*\*"#) {
            s = bold.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "<b>$1</b>")
        }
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

/// Offscreen `WKWebView` vector PDF generator for crisp color-preserved Vietnamese PDF export.
@MainActor
private final class OffscreenPDFRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var cont: CheckedContinuation<Data, Error>?

    func renderPDF(html: String) async throws -> Data {
        let cfg = WKWebViewConfiguration()
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 794, height: 1123), configuration: cfg)
        wv.navigationDelegate = self
        self.webView = wv

        return try await withCheckedThrowingContinuation { continuation in
            self.cont = continuation
            wv.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let pdfCfg = WKPDFConfiguration()
        webView.createPDF(configuration: pdfCfg) { [weak self] result in
            guard let self, let cont = self.cont else { return }
            self.cont = nil
            self.webView = nil
            switch result {
            case .success(let data):
                cont.resume(returning: data)
            case .failure(let err):
                cont.resume(throwing: err)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let cont = self.cont else { return }
        self.cont = nil
        self.webView = nil
        cont.resume(throwing: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let cont = self.cont else { return }
        self.cont = nil
        self.webView = nil
        cont.resume(throwing: error)
    }
}
