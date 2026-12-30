import AppKit
import Foundation
import WebKit

/// Exports formatted executive meeting minutes as:
/// 1) Native Office Open XML (`.docx`) built directly as valid Word XML (`word/document.xml`) with:
///    - GODA Navy/Sapphire shaded section headers + left accent bar
///    - Champagne Gold callout box for Executive Summary
///    - Real bordered Word tables with Navy headers, alternating row shading, non-splitting rows & colored Priority cells
///    - Clean 2-level hanging bullets & bold lead-ins
///    - Borderless 2-column side-by-side Signature Table (`NGƯỜI GHI BIÊN BẢN | CHỦ TRÌ CUỘC HỌP`)
/// 2) Crisp vector `.pdf` via offscreen `WKWebView.createPDF`
/// 3) Rich `.html` powering both HTML export and the in-app `Xem đẹp (Docs)` viewer!
enum DocxExporter {
    enum ExportFormat: String {
        case docx
        case pdf
        case html
    }

    static func buildStyledHTML(
        meeting: MeetingRecord,
        bodyMarkdown: String,
        forInAppPreview: Bool = false,
        interactiveEditor: Bool = false
    ) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM/yyyy HH:mm"
        let displayDate = meeting.minutesUpdatedAt ?? meeting.meetingDate
        let versionPrefix = meeting.effectiveMinutesVersion > 0 ? "Bản v\(meeting.effectiveMinutesVersion) • " : ""
        let topRightStamp = forInAppPreview
            ? "\(versionPrefix)\(fmt.string(from: displayDate))"
            : fmt.string(from: meeting.meetingDate)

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
              body { background: transparent; margin: 0; padding: 18px 24px 36px 24px; }
              .sheet {
                max-width: 840px;
                margin: 0 auto;
                background: #ffffff;
                border: 1px solid #e2e8f0;
                border-radius: 14px;
                padding: 30px 38px 34px 38px;
                box-shadow: 0 8px 28px rgba(19, 34, 72, 0.07);
              }
            """
            : """
              body { background: #ffffff; margin: 24px 28px; padding: 0; }
              .sheet { width: 100%; }
            """

        let interactiveCSS = interactiveEditor
            ? """
              .edit-hint {
                display: flex;
                align-items: center;
                justify-content: space-between;
                font-size: 8.6pt;
                color: #475569;
                background: #F8FAFC;
                border: 1px dashed #CBD5E1;
                border-radius: 8px;
                padding: 6px 11px;
                margin-bottom: 14px;
              }
              .edit-hint b { color: #1E40AF; }
              #goda-doc-title[contenteditable="true"] {
                outline: none;
                border-radius: 6px;
                padding: 2px 8px;
                transition: background 0.14s ease, box-shadow 0.14s ease;
              }
              #goda-doc-title[contenteditable="true"]:hover {
                background: #F8FAFC;
              }
              #goda-doc-title[contenteditable="true"]:focus {
                background: #EFF6FF;
                box-shadow: 0 0 0 2px rgba(30, 64, 175, 0.22);
              }
              #goda-doc-body[contenteditable="true"] {
                outline: none;
                min-height: 220px;
                caret-color: #1E40AF;
              }
              #goda-doc-body[contenteditable="true"] h2:hover,
              #goda-doc-body[contenteditable="true"] h3:hover,
              #goda-doc-body[contenteditable="true"] p:hover,
              #goda-doc-body[contenteditable="true"] li:hover {
                background-color: rgba(30, 64, 175, 0.03);
                border-radius: 4px;
              }
              #goda-doc-body[contenteditable="true"] td:focus,
              #goda-doc-body[contenteditable="true"] td:hover,
              #goda-doc-body[contenteditable="true"] th:hover {
                box-shadow: inset 0 0 0 1.5px rgba(30, 64, 175, 0.35);
              }
              #goda-doc-body[contenteditable="true"] .summary-box:focus-within {
                box-shadow: 0 0 0 2px rgba(201, 133, 62, 0.32);
              }
            """
            : ""

        let editHintHTML = interactiveEditor
            ? """
            <div class="edit-hint" contenteditable="false">
              <span><b>Chỉnh sửa trực tiếp trên Docs:</b> Bấm vào tiêu đề, nội dung hoặc ô bảng bất kỳ để sửa ngay — tự động lưu &amp; xuất chuẩn ra .docx / .pdf.</span>
              <span id="goda-save-indicator" style="color:#0F766E;font-weight:600;">Đã đồng bộ</span>
            </div>
            """
            : ""

        let titleEditableAttr = interactiveEditor ? " id=\"goda-doc-title\" contenteditable=\"true\" spellcheck=\"false\"" : ""
        let bodyOpenTag = interactiveEditor ? "<div id=\"goda-doc-body\" contenteditable=\"true\" spellcheck=\"false\">" : "<div>"
        let editorScriptTag = interactiveEditor ? "<script>\n\(wysiwygEditorScript)\n</script>" : ""

        return """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
        <meta charset="utf-8">
        <style>
          \(pageWrapperCSS)
          body, .sheet { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Arial, sans-serif; color: #1E293B; font-size: 11pt; line-height: 1.6; }
          .doc-top { display: flex; justify-content: space-between; align-items: center; font-size: 8.8pt; color: #1E40AF; border-bottom: 1.5px solid #132248; padding-bottom: 6px; margin-bottom: 14px; letter-spacing: 0.4px; }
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
          \(interactiveCSS)
        </style>
        </head>
        <body>
          <div class="sheet">
            \(editHintHTML)
            <div class="doc-top" contenteditable="false">
              <span><b>BIÊN BẢN CUỘC HỌP</b> &nbsp;|&nbsp; TÀI LIỆU NỘI BỘ</span>
              <span class="doc-top-right">\(escapeHTML(topRightStamp))</span>
            </div>
            <div class="banner">
              <p class="banner-kicker" contenteditable="false">BIÊN BẢN CUỘC HỌP</p>
              <h1\(titleEditableAttr)>\(escapeHTML(meeting.title))</h1>
            </div>
            \(metaTableHTML)
            \(bodyOpenTag)
            \(htmlBody)
            </div>
            <table class="sig-table" contenteditable="false">
              <tr>
                <td><div class="sig-title">NGƯỜI GHI BIÊN BẢN</div><div class="sig-hint">(Ký và ghi rõ họ tên)</div><br/><br/><br/></td>
                <td><div class="sig-title">CHỦ TRÌ CUỘC HỌP</div><div class="sig-hint">(Ký và ghi rõ họ tên)</div><br/><br/><br/></td>
              </tr>
            </table>
            <div class="footer" contenteditable="false">Biên bản được tổng hợp &amp; định dạng bằng <b>GODA Chat • GODA MiT</b>.</div>
          </div>
          \(editorScriptTag)
        </body>
        </html>
        """
    }

    /// Client-side WYSIWYG Docs editor script that synchronizes direct visual edits back to clean Executive Markdown.
    static let wysiwygEditorScript: String = #"""
    (function() {
      function cleanSpaces(str) {
        return (str || '').replace(/\u00A0/g, ' ').replace(/\r/g, '');
      }

      function serializeInline(node) {
        if (!node) return '';
        if (node.nodeType === 3) {
          return cleanSpaces(node.nodeValue || '');
        }
        if (node.nodeType !== 1) return '';
        var tag = node.tagName.toLowerCase();
        if (tag === 'br') return ' ';
        if (tag === 'ul' || tag === 'ol') return '';

        var inner = '';
        for (var i = 0; i < node.childNodes.length; i++) {
          inner += serializeInline(node.childNodes[i]);
        }
        var trimmed = inner.trim();
        if (!trimmed) return inner ? ' ' : '';

        var style = (node.getAttribute('style') || '').toLowerCase();
        var isBold = (tag === 'b' || tag === 'strong') || (tag === 'span' && /font-weight\s*:\s*(bold|[6-9]00)/.test(style));
        var isItalic = (tag === 'i' || tag === 'em') || (tag === 'span' && /font-style\s*:\s*italic/.test(style));

        if (node.classList && (node.classList.contains('badge-high') || node.classList.contains('badge-med') || node.classList.contains('badge-low'))) {
          return trimmed;
        }
        if (isBold && isItalic) return '***' + trimmed + '***';
        if (isBold) {
          var lead = /^\s/.test(inner) ? ' ' : '';
          var trail = /\s$/.test(inner) ? ' ' : '';
          return lead + '**' + trimmed + '**' + trail;
        }
        if (isItalic) {
          var iLead = /^\s/.test(inner) ? ' ' : '';
          var iTrail = /\s$/.test(inner) ? ' ' : '';
          return iLead + '_' + trimmed + '_' + iTrail;
        }
        return inner;
      }

      function serializeList(listEl, depth) {
        var lines = [];
        var indent = depth > 0 ? '  '.repeat(depth) : '';
        var children = listEl.children || [];
        for (var i = 0; i < children.length; i++) {
          var child = children[i];
          var tag = child.tagName.toLowerCase();
          if (tag === 'ul' || tag === 'ol') {
            lines = lines.concat(serializeList(child, depth + 1));
            continue;
          }
          if (tag !== 'li') continue;
          var textParts = [];
          var nestedLists = [];
          for (var j = 0; j < child.childNodes.length; j++) {
            var cn = child.childNodes[j];
            if (cn.nodeType === 1 && (cn.tagName.toLowerCase() === 'ul' || cn.tagName.toLowerCase() === 'ol')) {
              nestedLists.push(cn);
            } else {
              textParts.push(serializeInline(cn));
            }
          }
          var lineText = textParts.join('').replace(/\s+/g, ' ').trim();
          if (lineText) {
            if (lineText.indexOf('☐ ') === 0) {
              lines.push(indent + '- [ ] ' + lineText.slice(2).trim());
            } else if (lineText.indexOf('☑ ') === 0) {
              lines.push(indent + '- [x] ' + lineText.slice(2).trim());
            } else {
              lines.push(indent + '- ' + lineText);
            }
          }
          for (var k = 0; k < nestedLists.length; k++) {
            lines = lines.concat(serializeList(nestedLists[k], depth + 1));
          }
        }
        return lines;
      }

      function serializeTable(tbl) {
        var rows = tbl.querySelectorAll('tr');
        if (!rows || !rows.length) return '';
        var mdRows = [];
        var colCount = 0;
        for (var r = 0; r < rows.length; r++) {
          var cells = rows[r].querySelectorAll('th, td');
          if (!cells.length) continue;
          var vals = [];
          for (var c = 0; c < cells.length; c++) {
            var v = serializeInline(cells[c]).replace(/\s+/g, ' ').replace(/\|/g, '/').trim();
            vals.push(v);
          }
          if (vals.length > colCount) colCount = vals.length;
          mdRows.push({ isHeader: rows[r].querySelector('th') !== null && r === 0, vals: vals });
        }
        if (!mdRows.length || colCount === 0) return '';
        var out = [];
        for (var idx = 0; idx < mdRows.length; idx++) {
          var padded = mdRows[idx].vals.slice();
          while (padded.length < colCount) padded.push('');
          out.push('| ' + padded.join(' | ') + ' |');
          if (idx === 0) {
            var sep = [];
            for (var s = 0; s < colCount; s++) sep.push('---');
            out.push('| ' + sep.join(' | ') + ' |');
          }
        }
        return out.join('\n');
      }

      function serializeBlocks(container) {
        var blocks = [];
        var nodes = container.childNodes || [];
        for (var i = 0; i < nodes.length; i++) {
          var n = nodes[i];
          if (n.nodeType === 3) {
            var t = cleanSpaces(n.nodeValue || '').trim();
            if (t) blocks.push(t);
            continue;
          }
          if (n.nodeType !== 1) continue;
          var tag = n.tagName.toLowerCase();
          if (tag === 'h1') {
            var h1 = serializeInline(n).replace(/\s+/g, ' ').trim();
            if (h1) blocks.push('# ' + h1);
          } else if (tag === 'h2') {
            var h2 = serializeInline(n).replace(/\s+/g, ' ').trim();
            if (h2) blocks.push('## ' + h2);
          } else if (tag === 'h3') {
            var h3 = serializeInline(n).replace(/\s+/g, ' ').trim();
            if (h3) blocks.push('### ' + h3);
          } else if (tag === 'ul' || tag === 'ol') {
            var listLines = serializeList(n, 0);
            if (listLines.length) blocks.push(listLines.join('\n'));
          } else if (tag === 'table') {
            var tblMD = serializeTable(n);
            if (tblMD) blocks.push(tblMD);
          } else if (tag === 'hr') {
            blocks.push('---');
          } else if (n.classList && n.classList.contains('note-muted')) {
            var note = serializeInline(n).replace(/\s+/g, ' ').trim();
            if (note) {
              if (note.charAt(0) === '_' && note.charAt(note.length - 1) === '_') {
                blocks.push(note);
              } else {
                blocks.push('_' + note.replace(/^_+|_+$/g, '') + '_');
              }
            }
          } else if (n.classList && n.classList.contains('summary-box')) {
            var sum = serializeInline(n).replace(/\s+/g, ' ').trim();
            if (sum) blocks.push(sum);
          } else if (tag === 'p' || tag === 'div') {
            var hasBlockChild = n.querySelector && n.querySelector('h2, h3, ul, ol, table, hr, .summary-box, .note-muted');
            if (hasBlockChild) {
              var sub = serializeBlocks(n);
              if (sub) blocks.push(sub);
            } else {
              var para = serializeInline(n).replace(/\s+/g, ' ').trim();
              if (para) blocks.push(para);
            }
          }
        }
        return blocks.join('\n\n').replace(/\n{3,}/g, '\n\n').trim();
      }

      function buildFullMarkdown() {
        var titleEl = document.getElementById('goda-doc-title');
        var bodyEl = document.getElementById('goda-doc-body');
        var title = titleEl ? cleanSpaces(titleEl.innerText || titleEl.textContent || '').replace(/\s+/g, ' ').trim() : '';
        var bodyMD = bodyEl ? serializeBlocks(bodyEl) : '';
        var fullMD = title ? ('# BIÊN BẢN CUỘC HỌP: ' + title + '\n\n' + bodyMD) : bodyMD;
        return { title: title, markdown: fullMD.trim() };
      }

      var timer = null;
      function setIndicator(text, color) {
        var el = document.getElementById('goda-save-indicator');
        if (!el) return;
        el.textContent = text;
        el.style.color = color;
      }

      function postUpdate() {
        var payload = buildFullMarkdown();
        setIndicator('Đã lưu ✓', '#0F766E');
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.godaDocsEditor) {
            window.webkit.messageHandlers.godaDocsEditor.postMessage({
              type: 'contentChanged',
              title: payload.title,
              markdown: payload.markdown
            });
          }
        } catch (e) {}
        return payload;
      }

      function scheduleUpdate() {
        setIndicator('Đang sửa…', '#C9853E');
        if (timer) clearTimeout(timer);
        timer = setTimeout(function() {
          timer = null;
          postUpdate();
        }, 320);
      }

      function flushNow() {
        if (timer) { clearTimeout(timer); timer = null; }
        return postUpdate();
      }

      function addTableRow() {
        var bodyEl = document.getElementById('goda-doc-body');
        if (!bodyEl) return false;
        var tables = bodyEl.querySelectorAll('table');
        if (!tables.length) return false;
        var tbl = tables[tables.length - 1];
        var tbody = tbl.querySelector('tbody') || tbl;
        var existingRows = tbody.querySelectorAll('tr');
        var headerCells = tbl.querySelectorAll('thead th');
        var cols = headerCells.length || (existingRows.length ? existingRows[0].children.length : 5);
        var tr = document.createElement('tr');
        for (var c = 0; c < cols; c++) {
          var td = document.createElement('td');
          if (c === 0) td.textContent = String(existingRows.length + 1);
          else if (c === cols - 1) td.innerHTML = '<span class="badge-med">Trung bình</span>';
          else td.textContent = c === 1 ? 'Hạng mục mới' : 'Cần xác nhận';
          tr.appendChild(td);
        }
        tbody.appendChild(tr);
        flushNow();
        if (tr.children[1]) {
          tr.children[1].scrollIntoView({ behavior: 'smooth', block: 'center' });
        }
        return true;
      }

      function execFormat(cmd, value) {
        var bodyEl = document.getElementById('goda-doc-body');
        if (bodyEl && document.activeElement !== bodyEl && !bodyEl.contains(document.activeElement)) {
          bodyEl.focus();
        }
        try {
          if (cmd === 'addTableRow') {
            addTableRow();
            return true;
          }
          document.execCommand(cmd, false, value || null);
          scheduleUpdate();
          return true;
        } catch (e) {
          return false;
        }
      }

      var bodyEl = document.getElementById('goda-doc-body');
      var titleEl = document.getElementById('goda-doc-title');
      if (bodyEl) {
        bodyEl.addEventListener('input', scheduleUpdate);
        bodyEl.addEventListener('blur', flushNow);
      }
      if (titleEl) {
        titleEl.addEventListener('keydown', function(e) {
          if (e.key === 'Enter') { e.preventDefault(); if (bodyEl) bodyEl.focus(); }
        });
        titleEl.addEventListener('input', scheduleUpdate);
        titleEl.addEventListener('blur', flushNow);
      }

      window.godaDocsEditor = {
        serializeMarkdown: function() { return buildFullMarkdown().markdown; },
        getPayload: buildFullMarkdown,
        flushNow: flushNow,
        execFormat: execFormat,
        addTableRow: addTableRow
      };
    })();
    """#

    // MARK: - Native Office Open XML (.docx) Builder (Pixel-Matched to In-App Docs & PDF!)

    /// Generates the complete `word/document.xml` payload with native Word tables, shaded Navy/Gold callouts,
    /// clean sans-serif typography, repeating table headers, non-splitting rows, colored priority cells, and side-by-side signatures.
    static func buildNativeWordDocumentXML(meeting: MeetingRecord, bodyMarkdown: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM/yyyy HH:mm"
        let dateStr = fmt.string(from: meeting.meetingDate)

        var blocks: [String] = []

        // 1) Top running bar: left "BIÊN BẢN CUỘC HỌP | TÀI LIỆU NỘI BỘ", right date, bottom Navy line
        blocks.append("""
        <w:tbl>
          <w:tblPr>
            <w:tblW w:w="9638" w:type="dxa"/>
            <w:tblBorders>
              <w:top w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:left w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:right w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:insideH w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:insideV w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:bottom w:val="single" w:sz="12" w:space="0" w:color="132248"/>
            </w:tblBorders>
            <w:tblLayout w:type="fixed"/>
            <w:tblCellMar>
              <w:top w:w="0" w:type="dxa"/><w:bottom w:w="80" w:type="dxa"/>
              <w:left w:w="0" w:type="dxa"/><w:right w:w="0" w:type="dxa"/>
            </w:tblCellMar>
          </w:tblPr>
          <w:tblGrid><w:gridCol w:w="6638"/><w:gridCol w:w="3000"/></w:tblGrid>
          <w:tr>
            <w:tc><w:tcPr><w:tcW w:w="6638" w:type="dxa"/></w:tcPr>
              <w:p><w:pPr><w:spacing w:before="0" w:after="0"/></w:pPr>
                \(xmlRun("BIÊN BẢN CUỘC HỌP", bold: true, color: "1E40AF", sizeHalfPt: 18))
                \(xmlRun("  |  TÀI LIỆU NỘI BỘ", bold: false, color: "475569", sizeHalfPt: 18))
              </w:p>
            </w:tc>
            <w:tc><w:tcPr><w:tcW w:w="3000" w:type="dxa"/></w:tcPr>
              <w:p><w:pPr><w:spacing w:before="0" w:after="0"/><w:jc w:val="right"/></w:pPr>
                \(xmlRun(dateStr, bold: true, color: "8F5810", sizeHalfPt: 18))
              </w:p>
            </w:tc>
          </w:tr>
        </w:tbl>
        """)

        // 2) Centered Kicker + Title + Champagne Gold underline
        blocks.append("""
        <w:p>
          <w:pPr><w:spacing w:before="200" w:after="60"/><w:jc w:val="center"/></w:pPr>
          \(xmlRun("BIÊN BẢN CUỘC HỌP", bold: true, color: "1E40AF", sizeHalfPt: 22))
        </w:p>
        <w:p>
          <w:pPr>
            <w:pBdr><w:bottom w:val="single" w:sz="18" w:space="10" w:color="F0B55C"/></w:pBdr>
            <w:spacing w:before="0" w:after="200"/>
            <w:jc w:val="center"/>
          </w:pPr>
          \(xmlRun(meeting.title, bold: true, color: "132248", sizeHalfPt: 34))
        </w:p>
        """)

        // 3) Fallback Metadata Table if Markdown lacks `## I. Thông tin chung`
        let hasSectionOneMeta = bodyMarkdown.contains("## I. Thông tin chung") || bodyMarkdown.contains("## I. THÔNG TIN CHUNG")
        if !hasSectionOneMeta {
            let metaPairs: [(String, String)] = [
                ("Thời gian", dateStr),
                ("Địa điểm / Kênh", meeting.location),
                ("Mẫu biên bản", meeting.template.rawValue),
                ("Thành phần tham dự", meeting.attendees.isEmpty ? "Chưa ghi nhận" : meeting.attendees),
            ]
            blocks.append(xmlMetadataTable(rows: metaPairs))
        }

        // 4) Parse Markdown body into crisp native Word XML blocks
        let rawLines = bodyMarkdown.components(separatedBy: .newlines)
        var i = 0
        var inSummarySection = false
        var inInfoSection = false
        var pendingInfoPairs: [(String, String)] = []

        func flushInfoTableIfNeeded() {
            guard !pendingInfoPairs.isEmpty else { return }
            blocks.append(xmlMetadataTable(rows: pendingInfoPairs))
            pendingInfoPairs.removeAll()
        }

        while i < rawLines.count {
            let raw = rawLines[i]
            let leadingSpaces = raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line.isEmpty {
                i += 1
                continue
            }

            // Markdown pipe table -> Native Word Table with Navy Header + Zebra Rows + Priority Badges!
            if line.hasPrefix("|") && line.hasSuffix("|") {
                flushInfoTableIfNeeded()
                inSummarySection = false
                inInfoSection = false
                var tableRows: [[String]] = []
                while i < rawLines.count {
                    let tLine = rawLines[i].trimmingCharacters(in: .whitespaces)
                    guard tLine.hasPrefix("|") && tLine.hasSuffix("|") else { break }
                    let inner = tLine.dropFirst().dropLast()
                    let cells = inner.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    tableRows.append(cells)
                    i += 1
                }
                if !tableRows.isEmpty {
                    blocks.append(xmlActionTable(rows: tableRows))
                }
                continue
            }

            if line.hasPrefix("# ") {
                // Skip duplicate H1 since corporate banner already displays title
            } else if line.hasPrefix("## ") {
                flushInfoTableIfNeeded()
                let heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let low = heading.lowercased()
                inSummarySection = low.contains("tóm tắt")
                inInfoSection = low.contains("thông tin chung")
                blocks.append(xmlSectionH2(heading))
            } else if line.hasPrefix("### ") {
                flushInfoTableIfNeeded()
                inSummarySection = false
                inInfoSection = false
                let sub = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                blocks.append(xmlSectionH3(sub))
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- ") || line.hasPrefix("* ") {
                let itemText: String
                if line.hasPrefix("- [ ] ") {
                    itemText = "☐ " + String(line.dropFirst(6))
                } else if line.hasPrefix("- [x] ") {
                    itemText = "☑ " + String(line.dropFirst(6))
                } else {
                    itemText = String(line.dropFirst(2))
                }
                // Convert `## I. Thông tin chung` key-value bullets directly into a crisp shaded 2-column Metadata Table!
                if inInfoSection, let kv = parseBoldKeyValue(itemText) {
                    pendingInfoPairs.append(kv)
                } else {
                    flushInfoTableIfNeeded()
                    inSummarySection = false
                    let level = leadingSpaces >= 2 ? 2 : 1
                    blocks.append(xmlBulletParagraph(itemText, level: level))
                }
            } else if line.hasPrefix("---") {
                flushInfoTableIfNeeded()
                inSummarySection = false
                inInfoSection = false
                blocks.append("""
                <w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="CBD5E1"/></w:pBdr><w:spacing w:before="80" w:after="80"/></w:pPr></w:p>
                """)
            } else if line.hasPrefix("_Ghi chú:") && line.hasSuffix("_") {
                flushInfoTableIfNeeded()
                inSummarySection = false
                inInfoSection = false
                let cleaned = String(line.dropFirst().dropLast())
                blocks.append(xmlMutedNoteBox(cleaned))
            } else {
                flushInfoTableIfNeeded()
                inInfoSection = false
                if inSummarySection {
                    blocks.append(xmlSummaryCalloutBox(line))
                    inSummarySection = false
                } else {
                    blocks.append(xmlBodyParagraph(line))
                }
            }
            i += 1
        }
        flushInfoTableIfNeeded()

        // 5) Executive 2-Column Side-by-Side Signature Table (never stacks vertically!)
        blocks.append("""
        <w:p><w:pPr><w:spacing w:before="220" w:after="0"/></w:pPr></w:p>
        <w:tbl>
          <w:tblPr>
            <w:tblW w:w="9638" w:type="dxa"/>
            <w:tblBorders>
              <w:top w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:left w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:bottom w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:right w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:insideH w:val="none" w:sz="0" w:space="0" w:color="auto"/>
              <w:insideV w:val="none" w:sz="0" w:space="0" w:color="auto"/>
            </w:tblBorders>
            <w:tblLayout w:type="fixed"/>
          </w:tblPr>
          <w:tblGrid><w:gridCol w:w="4819"/><w:gridCol w:w="4819"/></w:tblGrid>
          <w:tr>
            <w:trPr><w:cantSplit/></w:trPr>
            <w:tc><w:tcPr><w:tcW w:w="4819" w:type="dxa"/></w:tcPr>
              <w:p><w:pPr><w:spacing w:before="60" w:after="40"/><w:jc w:val="center"/></w:pPr>
                \(xmlRun("NGƯỜI GHI BIÊN BẢN", bold: true, color: "132248", sizeHalfPt: 21))
              </w:p>
              <w:p><w:pPr><w:spacing w:before="0" w:after="680"/><w:jc w:val="center"/></w:pPr>
                \(xmlRun("(Ký và ghi rõ họ tên)", italic: true, color: "64748B", sizeHalfPt: 19))
              </w:p>
            </w:tc>
            <w:tc><w:tcPr><w:tcW w:w="4819" w:type="dxa"/></w:tcPr>
              <w:p><w:pPr><w:spacing w:before="60" w:after="40"/><w:jc w:val="center"/></w:pPr>
                \(xmlRun("CHỦ TRÌ CUỘC HỌP", bold: true, color: "132248", sizeHalfPt: 21))
              </w:p>
              <w:p><w:pPr><w:spacing w:before="0" w:after="680"/><w:jc w:val="center"/></w:pPr>
                \(xmlRun("(Ký và ghi rõ họ tên)", italic: true, color: "64748B", sizeHalfPt: 19))
              </w:p>
            </w:tc>
          </w:tr>
        </w:tbl>
        """)

        // 6) Clean centered footer line
        blocks.append("""
        <w:p>
          <w:pPr>
            <w:pBdr><w:top w:val="single" w:sz="4" w:space="6" w:color="E2E8F0"/></w:pBdr>
            <w:spacing w:before="200" w:after="0"/>
            <w:jc w:val="center"/>
          </w:pPr>
          \(xmlRun("Biên bản được tổng hợp & định dạng bằng ", color: "64748B", sizeHalfPt: 17))
          \(xmlRun("GODA Chat • GODA MiT", bold: true, color: "132248", sizeHalfPt: 17))
          \(xmlRun(".", color: "64748B", sizeHalfPt: 17))
        </w:p>
        """)

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            \(blocks.joined(separator: "\n"))
            <w:sectPr>
              <w:pgSz w:w="11906" w:h="16838"/>
              <w:pgMar w:top="1080" w:right="1134" w:bottom="1080" w:left="1134" w:header="708" w:footer="708" w:gutter="0"/>
            </w:sectPr>
          </w:body>
        </w:document>
        """
    }

    static func exportDOCX(meeting: MeetingRecord, bodyMarkdown: String, to url: URL) throws {
        let documentXML = buildNativeWordDocumentXML(meeting: meeting, bodyMarkdown: bodyMarkdown)
        let stageDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("goda-docx-\(UUID().uuidString)", isDirectory: true)
        let relsDir = stageDir.appendingPathComponent("_rels", isDirectory: true)
        let wordDir = stageDir.appendingPathComponent("word", isDirectory: true)
        let wordRelsDir = wordDir.appendingPathComponent("_rels", isDirectory: true)

        try FileManager.default.createDirectory(at: relsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wordRelsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stageDir) }

        let contentTypesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        </Types>
        """

        let rootRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """

        let docRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """

        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:docDefaults>
            <w:rPrDefault>
              <w:rPr>
                <w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:eastAsia="Arial" w:cs="Arial"/>
                <w:color w:val="1E293B"/>
                <w:sz w:val="21"/>
                <w:szCs w:val="21"/>
              </w:rPr>
            </w:rPrDefault>
            <w:pPrDefault>
              <w:pPr>
                <w:spacing w:after="100" w:line="300" w:lineRule="auto"/>
              </w:pPr>
            </w:pPrDefault>
          </w:docDefaults>
        </w:styles>
        """

        try contentTypesXML.write(to: stageDir.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)
        try rootRelsXML.write(to: relsDir.appendingPathComponent(".rels"), atomically: true, encoding: .utf8)
        try docRelsXML.write(to: wordRelsDir.appendingPathComponent("document.xml.rels"), atomically: true, encoding: .utf8)
        try stylesXML.write(to: wordDir.appendingPathComponent("styles.xml"), atomically: true, encoding: .utf8)
        try documentXML.write(to: wordDir.appendingPathComponent("document.xml"), atomically: true, encoding: .utf8)

        let tmpZip = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("goda-out-\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: tmpZip) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = stageDir
        proc.arguments = ["-q", "-r", tmpZip.path, "[Content_Types].xml", "_rels", "word"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, FileManager.default.fileExists(atPath: tmpZip.path) else {
            throw NSError(domain: "GODA", code: 2, userInfo: [NSLocalizedDescriptionKey: "Không đóng gói được file .docx"])
        }
        let data = try Data(contentsOf: tmpZip)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Native OOXML Helpers

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func xmlRun(_ text: String, bold: Bool = false, italic: Bool = false, color: String = "1E293B", sizeHalfPt: Int = 21) -> String {
        let bTag = bold ? "<w:b/><w:bCs/>" : ""
        let iTag = italic ? "<w:i/><w:iCs/>" : ""
        return """
        <w:r><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:eastAsia="Arial" w:cs="Arial"/>\(bTag)\(iTag)<w:color w:val="\(color)"/><w:sz w:val="\(sizeHalfPt)"/><w:szCs w:val="\(sizeHalfPt)"/></w:rPr><w:t xml:space="preserve">\(xmlEscape(text))</w:t></w:r>
        """
    }

    /// Parses inline `**bold**` and `_italic_` into native Word `<w:r>` runs.
    private static func xmlInlineRuns(_ text: String, defaultColor: String = "1E293B", boldColor: String = "132248", sizeHalfPt: Int = 21) -> String {
        var out = ""
        let pattern = #"\*\*(.+?)\*\*|(?<!\w)_(.+?)_(?!\w)"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else {
            return xmlRun(text, color: defaultColor, sizeHalfPt: sizeHalfPt)
        }
        let ns = text as NSString
        let matches = rx.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                let plain = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                out += xmlRun(plain, color: defaultColor, sizeHalfPt: sizeHalfPt)
            }
            if m.range(at: 1).location != NSNotFound {
                let boldTxt = ns.substring(with: m.range(at: 1))
                out += xmlRun(boldTxt, bold: true, color: boldColor, sizeHalfPt: sizeHalfPt)
            } else if m.range(at: 2).location != NSNotFound {
                let italTxt = ns.substring(with: m.range(at: 2))
                out += xmlRun(italTxt, italic: true, color: defaultColor, sizeHalfPt: sizeHalfPt)
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            out += xmlRun(tail, color: defaultColor, sizeHalfPt: sizeHalfPt)
        }
        return out.isEmpty ? xmlRun(text, color: defaultColor, sizeHalfPt: sizeHalfPt) : out
    }

    private static func parseBoldKeyValue(_ bulletBody: String) -> (String, String)? {
        guard let rx = try? NSRegularExpression(pattern: #"^\*\*(.+?):?\*\*:?\s+(.+)$"#),
              let m = rx.firstMatch(in: bulletBody, range: NSRange(bulletBody.startIndex..<bulletBody.endIndex, in: bulletBody)),
              let kR = Range(m.range(at: 1), in: bulletBody),
              let vR = Range(m.range(at: 2), in: bulletBody) else { return nil }
        return (String(bulletBody[kR]).trimmingCharacters(in: .whitespaces), String(bulletBody[vR]).trimmingCharacters(in: .whitespaces))
    }

    private static func xmlSectionH2(_ title: String) -> String {
        """
        <w:p>
          <w:pPr>
            <w:keepNext/>
            <w:pBdr>
              <w:left w:val="single" w:sz="24" w:space="8" w:color="1E40AF"/>
              <w:bottom w:val="single" w:sz="6" w:space="4" w:color="E2E8F0"/>
            </w:pBdr>
            <w:shd w:val="clear" w:color="auto" w:fill="F8FAFC"/>
            <w:spacing w:before="240" w:after="110"/>
            <w:ind w:left="60"/>
          </w:pPr>
          \(xmlRun(title, bold: true, color: "132248", sizeHalfPt: 25))
        </w:p>
        """
    }

    private static func xmlSectionH3(_ title: String) -> String {
        """
        <w:p>
          <w:pPr>
            <w:keepNext/>
            <w:spacing w:before="160" w:after="70"/>
          </w:pPr>
          \(xmlRun(title, bold: true, color: "1E40AF", sizeHalfPt: 22))
        </w:p>
        """
    }

    private static func xmlBodyParagraph(_ text: String) -> String {
        """
        <w:p>
          <w:pPr><w:spacing w:before="40" w:after="90" w:line="300" w:lineRule="auto"/></w:pPr>
          \(xmlInlineRuns(text))
        </w:p>
        """
    }

    private static func xmlBulletParagraph(_ text: String, level: Int) -> String {
        let indent = level >= 2 ? 720 : 360
        let bulletChar = level >= 2 ? "◦  " : "•  "
        let bulletColor = level >= 2 ? "64748B" : "1E40AF"
        return """
        <w:p>
          <w:pPr>
            <w:spacing w:before="30" w:after="70" w:line="295" w:lineRule="auto"/>
            <w:ind w:left="\(indent)" w:hanging="200"/>
          </w:pPr>
          \(xmlRun(bulletChar, bold: true, color: bulletColor, sizeHalfPt: 21))
          \(xmlInlineRuns(text))
        </w:p>
        """
    }

    private static func xmlSummaryCalloutBox(_ text: String) -> String {
        """
        <w:tbl>
          <w:tblPr>
            <w:tblW w:w="9638" w:type="dxa"/>
            <w:tblBorders>
              <w:top w:val="single" w:sz="6" w:space="0" w:color="F0B55C"/>
              <w:right w:val="single" w:sz="6" w:space="0" w:color="F0B55C"/>
              <w:bottom w:val="single" w:sz="6" w:space="0" w:color="F0B55C"/>
              <w:left w:val="single" w:sz="24" w:space="0" w:color="C9853E"/>
            </w:tblBorders>
            <w:tblLayout w:type="fixed"/>
            <w:tblCellMar>
              <w:top w:w="130" w:type="dxa"/><w:bottom w:w="130" w:type="dxa"/>
              <w:left w:w="180" w:type="dxa"/><w:right w:w="180" w:type="dxa"/>
            </w:tblCellMar>
          </w:tblPr>
          <w:tblGrid><w:gridCol w:w="9638"/></w:tblGrid>
          <w:tr>
            <w:trPr><w:cantSplit/></w:trPr>
            <w:tc>
              <w:tcPr>
                <w:tcW w:w="9638" w:type="dxa"/>
                <w:shd w:val="clear" w:color="auto" w:fill="FBF6EA"/>
              </w:tcPr>
              <w:p>
                <w:pPr><w:spacing w:before="0" w:after="0" w:line="310" w:lineRule="auto"/></w:pPr>
                \(xmlInlineRuns(text, defaultColor: "132248", boldColor: "132248", sizeHalfPt: 21))
              </w:p>
            </w:tc>
          </w:tr>
        </w:tbl>
        """
    }

    private static func xmlMutedNoteBox(_ text: String) -> String {
        """
        <w:p>
          <w:pPr>
            <w:pBdr>
              <w:top w:val="dashed" w:sz="4" w:space="4" w:color="CBD5E1"/>
              <w:left w:val="dashed" w:sz="4" w:space="6" w:color="CBD5E1"/>
              <w:bottom w:val="dashed" w:sz="4" w:space="4" w:color="CBD5E1"/>
              <w:right w:val="dashed" w:sz="4" w:space="6" w:color="CBD5E1"/>
            </w:pBdr>
            <w:shd w:val="clear" w:color="auto" w:fill="F8FAFC"/>
            <w:spacing w:before="140" w:after="100" w:line="270" w:lineRule="auto"/>
          </w:pPr>
          \(xmlRun(text, italic: true, color: "64748B", sizeHalfPt: 19))
        </w:p>
        """
    }

    private static func xmlMetadataTable(rows: [(String, String)]) -> String {
        let rowsXML = rows.map { key, val in
            """
            <w:tr>
              <w:trPr><w:cantSplit/></w:trPr>
              <w:tc>
                <w:tcPr><w:tcW w:w="2700" w:type="dxa"/><w:shd w:val="clear" w:color="auto" w:fill="EFF6FF"/></w:tcPr>
                <w:p><w:pPr><w:spacing w:before="20" w:after="20"/></w:pPr>\(xmlRun(key, bold: true, color: "132248", sizeHalfPt: 20))</w:p>
              </w:tc>
              <w:tc>
                <w:tcPr><w:tcW w:w="6938" w:type="dxa"/><w:shd w:val="clear" w:color="auto" w:fill="FFFFFF"/></w:tcPr>
                <w:p><w:pPr><w:spacing w:before="20" w:after="20"/></w:pPr>\(xmlInlineRuns(val, defaultColor: "1E293B", boldColor: "132248", sizeHalfPt: 20))</w:p>
              </w:tc>
            </w:tr>
            """
        }.joined(separator: "\n")

        return """
        <w:tbl>
          <w:tblPr>
            <w:tblW w:w="9638" w:type="dxa"/>
            <w:tblBorders>
              <w:top w:val="single" w:sz="6" w:space="0" w:color="DBEAFE"/>
              <w:left w:val="single" w:sz="6" w:space="0" w:color="DBEAFE"/>
              <w:bottom w:val="single" w:sz="6" w:space="0" w:color="DBEAFE"/>
              <w:right w:val="single" w:sz="6" w:space="0" w:color="DBEAFE"/>
              <w:insideH w:val="single" w:sz="4" w:space="0" w:color="DBEAFE"/>
              <w:insideV w:val="single" w:sz="4" w:space="0" w:color="DBEAFE"/>
            </w:tblBorders>
            <w:tblLayout w:type="fixed"/>
            <w:tblCellMar>
              <w:top w:w="80" w:type="dxa"/><w:bottom w:w="80" w:type="dxa"/>
              <w:left w:w="130" w:type="dxa"/><w:right w:w="130" w:type="dxa"/>
            </w:tblCellMar>
          </w:tblPr>
          <w:tblGrid><w:gridCol w:w="2700"/><w:gridCol w:w="6938"/></w:tblGrid>
          \(rowsXML)
        </w:tbl>
        """
    }

    private static func xmlActionTable(rows: [[String]]) -> String {
        let colCount = max(1, rows.first?.count ?? 1)
        let widths: [Int] = {
            if colCount == 5 { return [650, 4438, 1950, 1450, 1150] }
            if colCount == 4 { return [650, 5038, 2350, 1600] }
            let each = 9638 / colCount
            return Array(repeating: each, count: colCount)
        }()

        let hasHeader = rows.count >= 2 && rows[1].allSatisfy { cell in
            let c = cell.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "").trimmingCharacters(in: .whitespaces)
            return c.isEmpty && cell.contains("-")
        }

        let gridXML = widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        var trList: [String] = []

        if hasHeader {
            let hdrCells = rows[0].enumerated().map { idx, text in
                let w = idx < widths.count ? widths[idx] : 1500
                let align = (idx == 0 || idx == colCount - 1) ? "<w:jc w:val=\"center\"/>" : ""
                return """
                <w:tc>
                  <w:tcPr><w:tcW w:w="\(w)" w:type="dxa"/><w:shd w:val="clear" w:color="auto" w:fill="132248"/><w:vAlign w:val="center"/></w:tcPr>
                  <w:p><w:pPr><w:spacing w:before="30" w:after="30"/>\(align)</w:pPr>\(xmlRun(text, bold: true, color: "FFFFFF", sizeHalfPt: 19))</w:p>
                </w:tc>
                """
            }.joined()
            trList.append("<w:tr><w:trPr><w:cantSplit/><w:tblHeader/></w:trPr>\(hdrCells)</w:tr>")
        }

        let bodyRows = hasHeader ? Array(rows.dropFirst(2)) : rows
        for (rIdx, row) in bodyRows.enumerated() {
            let baseFill = (rIdx % 2 == 1) ? "F8FAFC" : "FFFFFF"
            let cellsXML = (0..<colCount).map { idx in
                let text = idx < row.count ? row[idx].trimmingCharacters(in: .whitespaces) : ""
                let w = idx < widths.count ? widths[idx] : 1500
                let low = text.lowercased()

                var fill = baseFill
                var txtColor = "1E293B"
                var isBold = false
                var align = ""
                if idx == 0 { align = "<w:jc w:val=\"center\"/>" }

                if idx == colCount - 1 {
                    align = "<w:jc w:val=\"center\"/>"
                    if low == "cao" || low == "high" {
                        fill = "FEE2E2"; txtColor = "B91C1C"; isBold = true
                    } else if low == "trung bình" || low == "medium" {
                        fill = "FEF3C7"; txtColor = "92400E"; isBold = true
                    } else if low == "thấp" || low == "low" {
                        fill = "E2E8F0"; txtColor = "334155"; isBold = true
                    }
                }

                let runXML = isBold
                    ? xmlRun(text, bold: true, color: txtColor, sizeHalfPt: 19)
                    : xmlInlineRuns(text, defaultColor: txtColor, boldColor: "132248", sizeHalfPt: 19)

                return """
                <w:tc>
                  <w:tcPr><w:tcW w:w="\(w)" w:type="dxa"/><w:shd w:val="clear" w:color="auto" w:fill="\(fill)"/><w:vAlign w:val="center"/></w:tcPr>
                  <w:p><w:pPr><w:spacing w:before="20" w:after="20" w:line="260" w:lineRule="auto"/>\(align)</w:pPr>\(runXML)</w:p>
                </w:tc>
                """
            }.joined()
            trList.append("<w:tr><w:trPr><w:cantSplit/></w:trPr>\(cellsXML)</w:tr>")
        }

        return """
        <w:tbl>
          <w:tblPr>
            <w:tblW w:w="9638" w:type="dxa"/>
            <w:tblBorders>
              <w:top w:val="single" w:sz="6" w:space="0" w:color="CBD5E1"/>
              <w:left w:val="single" w:sz="6" w:space="0" w:color="CBD5E1"/>
              <w:bottom w:val="single" w:sz="6" w:space="0" w:color="CBD5E1"/>
              <w:right w:val="single" w:sz="6" w:space="0" w:color="CBD5E1"/>
              <w:insideH w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>
              <w:insideV w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>
            </w:tblBorders>
            <w:tblLayout w:type="fixed"/>
            <w:tblCellMar>
              <w:top w:w="90" w:type="dxa"/><w:bottom w:w="90" w:type="dxa"/>
              <w:left w:w="110" w:type="dxa"/><w:right w:w="110" w:type="dxa"/>
            </w:tblCellMar>
          </w:tblPr>
          <w:tblGrid>\(gridXML)</w:tblGrid>
          \(trList.joined(separator: "\n"))
        </w:tbl>
        """
    }

    // MARK: - Vector PDF & HTML Exporters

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
