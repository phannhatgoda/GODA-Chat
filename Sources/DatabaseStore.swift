import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class DatabaseStore {
    static let shared = DatabaseStore()

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.goda.chat.sqlite", qos: .utility)
    let dbURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("GODA Chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dbURL = dir.appendingPathComponent("goda_chat.sqlite")
        openAndMigrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func openAndMigrate() {
        queue.sync {
            if sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
                return
            }
            exec("PRAGMA journal_mode = WAL;")
            exec("PRAGMA synchronous = NORMAL;")
            exec("""
                CREATE TABLE IF NOT EXISTS captured_messages (
                    id TEXT PRIMARY KEY,
                    account_id TEXT NOT NULL,
                    account_name TEXT NOT NULL,
                    adapter TEXT NOT NULL,
                    thread_id TEXT NOT NULL,
                    thread_title TEXT NOT NULL,
                    sender TEXT NOT NULL,
                    is_me INTEGER NOT NULL DEFAULT 0,
                    content TEXT NOT NULL,
                    links_json TEXT NOT NULL DEFAULT '[]',
                    captured_at REAL NOT NULL,
                    source TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_msg_acc_time ON captured_messages(account_id, captured_at DESC);
                CREATE INDEX IF NOT EXISTS idx_msg_thread_time ON captured_messages(account_id, thread_id, captured_at DESC);

                CREATE TABLE IF NOT EXISTS notifications (
                    id TEXT PRIMARY KEY,
                    account_id TEXT NOT NULL,
                    account_name TEXT NOT NULL,
                    thread_id TEXT,
                    title TEXT NOT NULL,
                    body TEXT NOT NULL,
                    received_at REAL NOT NULL,
                    is_read INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS idx_notif_time ON notifications(received_at DESC);

                CREATE TABLE IF NOT EXISTS digest_reports (
                    id TEXT PRIMARY KEY,
                    generated_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_digest_time ON digest_reports(generated_at DESC);

                CREATE TABLE IF NOT EXISTS cloud_audit (
                    id TEXT PRIMARY KEY,
                    timestamp REAL NOT NULL,
                    provider TEXT NOT NULL,
                    model TEXT NOT NULL,
                    account_scope TEXT NOT NULL,
                    char_count INTEGER NOT NULL,
                    was_redacted INTEGER NOT NULL,
                    status TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_audit_time ON cloud_audit(timestamp DESC);

                CREATE TABLE IF NOT EXISTS meetings (
                    id TEXT PRIMARY KEY,
                    updated_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_meetings_updated ON meetings(updated_at DESC);

                CREATE TABLE IF NOT EXISTS follow_ups (
                    id TEXT PRIMARY KEY,
                    due_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_followups_due ON follow_ups(due_at ASC);

                CREATE TABLE IF NOT EXISTS work_memory (
                    key TEXT PRIMARY KEY,
                    updated_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS scheduled_meetings (
                    id TEXT PRIMARY KEY,
                    start_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_scheduled_meetings_start ON scheduled_meetings(start_at ASC);
            """)
        }
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    func saveMessages(_ messages: [CapturedMessage]) {
        guard !messages.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            let sql = """
                INSERT OR IGNORE INTO captured_messages
                (id, account_id, account_name, adapter, thread_id, thread_title, sender, is_me, content, links_json, captured_at, source)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }

            self.exec("BEGIN TRANSACTION;")
            for m in messages {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                let linksData = (try? JSONEncoder().encode(m.links)) ?? Data("[]".utf8)
                let linksStr = String(data: linksData, encoding: .utf8) ?? "[]"

                sqlite3_bind_text(stmt, 1, m.id, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 2, m.accountID.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 3, m.accountName, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 4, m.adapter, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 5, m.threadID, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 6, m.threadTitle, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 7, m.sender, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int(stmt, 8, m.isMe ? 1 : 0)
                sqlite3_bind_text(stmt, 9, String(m.content.prefix(4000)), -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 10, linksStr, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 11, m.capturedAt.timeIntervalSince1970)
                sqlite3_bind_text(stmt, 12, m.source, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt)
            }
            self.exec("COMMIT;")
        }
    }

    func fetchMessages(accountIDs: [UUID]? = nil, since: Date? = nil, limit: Int = 500) -> [CapturedMessage] {
        queue.sync {
            guard let db else { return [] }
            var clauses: [String] = []
            if let ids = accountIDs, !ids.isEmpty {
                let list = ids.map { "'\($0.uuidString)'" }.joined(separator: ",")
                clauses.append("account_id IN (\(list))")
            }
            if let since {
                clauses.append("captured_at >= \(since.timeIntervalSince1970)")
            }
            let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
                SELECT id, account_id, account_name, adapter, thread_id, thread_title, sender, is_me, content, links_json, captured_at, source
                FROM captured_messages
                \(whereSQL)
                ORDER BY captured_at DESC
                LIMIT \(limit);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            var results: [CapturedMessage] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard
                    let id = colString(stmt, 0),
                    let accStr = colString(stmt, 1),
                    let accID = UUID(uuidString: accStr),
                    let accName = colString(stmt, 2),
                    let adapter = colString(stmt, 3),
                    let threadID = colString(stmt, 4),
                    let threadTitle = colString(stmt, 5),
                    let sender = colString(stmt, 6),
                    let content = colString(stmt, 8),
                    let linksJSON = colString(stmt, 9),
                    let source = colString(stmt, 11)
                else { continue }
                let isMe = sqlite3_column_int(stmt, 7) == 1
                let ts = sqlite3_column_double(stmt, 10)
                let links = (try? JSONDecoder().decode([String].self, from: Data(linksJSON.utf8))) ?? []
                results.append(CapturedMessage(
                    id: id,
                    accountID: accID,
                    accountName: accName,
                    adapter: adapter,
                    threadID: threadID,
                    threadTitle: threadTitle,
                    sender: sender,
                    isMe: isMe,
                    content: content,
                    links: links,
                    capturedAt: Date(timeIntervalSince1970: ts),
                    source: source
                ))
            }
            return results.reversed()
        }
    }

    func messageCount() -> Int {
        queue.sync {
            guard let db else { return 0 }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM captured_messages;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int64(stmt, 0))
            }
            return 0
        }
    }

    func saveNotification(_ item: NotificationItem) {
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            let sql = """
                INSERT OR REPLACE INTO notifications
                (id, account_id, account_name, thread_id, title, body, received_at, is_read)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, item.accountID.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, item.accountName, -1, SQLITE_TRANSIENT)
            if let t = item.threadID {
                sqlite3_bind_text(stmt, 4, t, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            sqlite3_bind_text(stmt, 5, item.title, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 6, item.body, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 7, item.receivedAt.timeIntervalSince1970)
            sqlite3_bind_int(stmt, 8, item.isRead ? 1 : 0)
            sqlite3_step(stmt)
        }
    }

    func fetchNotifications(limit: Int = 150) -> [NotificationItem] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT id, account_id, account_name, thread_id, title, body, received_at, is_read FROM notifications ORDER BY received_at DESC LIMIT \(limit);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            var out: [NotificationItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard
                    let idStr = colString(stmt, 0), let id = UUID(uuidString: idStr),
                    let accStr = colString(stmt, 1), let accID = UUID(uuidString: accStr),
                    let accName = colString(stmt, 2),
                    let title = colString(stmt, 4),
                    let body = colString(stmt, 5)
                else { continue }
                let threadID = colString(stmt, 3)
                let ts = sqlite3_column_double(stmt, 6)
                let isRead = sqlite3_column_int(stmt, 7) == 1
                out.append(NotificationItem(id: id, accountID: accID, accountName: accName, threadID: threadID, title: title, body: body, receivedAt: Date(timeIntervalSince1970: ts), isRead: isRead))
            }
            return out
        }
    }

    func markAllNotificationsRead() {
        queue.sync {
            exec("UPDATE notifications SET is_read = 1;")
        }
    }

    func markNotificationsRead(accountID: UUID) {
        queue.sync {
            exec("UPDATE notifications SET is_read = 1 WHERE account_id = '\(accountID.uuidString)';")
        }
    }

    func clearAllNotifications() {
        queue.sync {
            exec("DELETE FROM notifications;")
        }
    }

    func clearNotifications(accountID: UUID) {
        queue.sync {
            exec("DELETE FROM notifications WHERE account_id = '\(accountID.uuidString)';")
        }
    }

    func saveDigestReport(_ report: DigestReport) {
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            guard let data = try? JSONEncoder().encode(report), let json = String(data: data, encoding: .utf8) else { return }
            let sql = "INSERT OR REPLACE INTO digest_reports (id, generated_at, payload_json) VALUES (?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, report.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, report.generatedAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func fetchDigestReports(limit: Int = 50) -> [DigestReport] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT payload_json FROM digest_reports ORDER BY generated_at DESC LIMIT \(limit);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            var out: [DigestReport] = []
            let decoder = JSONDecoder()
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let json = colString(stmt, 0), let report = try? decoder.decode(DigestReport.self, from: Data(json.utf8)) else { continue }
                out.append(report)
            }
            return out
        }
    }

    func deleteDigestReport(id: UUID) {
        queue.sync {
            exec("DELETE FROM digest_reports WHERE id = '\(id.uuidString)';")
        }
    }

    // MARK: - Meetings CRUD
    func saveMeeting(_ meeting: MeetingRecord) {
        queue.sync {
            guard let db else { return }
            guard let data = try? JSONEncoder().encode(meeting),
                  let json = String(data: data, encoding: .utf8) else { return }
            let sql = "INSERT OR REPLACE INTO meetings (id, updated_at, payload_json) VALUES (?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, meeting.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, meeting.updatedAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func fetchMeetings(limit: Int = 100) -> [MeetingRecord] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT payload_json FROM meetings ORDER BY updated_at DESC LIMIT \(limit);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [MeetingRecord] = []
            let decoder = JSONDecoder()
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let json = colString(stmt, 0),
                      let m = try? decoder.decode(MeetingRecord.self, from: Data(json.utf8)) else { continue }
                out.append(m)
            }
            return out
        }
    }

    func deleteMeeting(id: UUID) {
        queue.sync {
            exec("DELETE FROM meetings WHERE id = '\(id.uuidString)';")
        }
    }

    // MARK: - Follow-ups / Snooze Tracker (Package B)
    func saveFollowUp(_ item: FollowUpItem) {
        queue.sync {
            guard let db else { return }
            guard let data = try? JSONEncoder().encode(item),
                  let json = String(data: data, encoding: .utf8) else { return }
            let sql = "INSERT OR REPLACE INTO follow_ups (id, due_at, payload_json) VALUES (?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, item.dueAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func fetchFollowUps(limit: Int = 150) -> [FollowUpItem] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT payload_json FROM follow_ups ORDER BY due_at ASC LIMIT \(limit);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [FollowUpItem] = []
            let decoder = JSONDecoder()
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let json = colString(stmt, 0),
                      let item = try? decoder.decode(FollowUpItem.self, from: Data(json.utf8)) else { continue }
                out.append(item)
            }
            return out
        }
    }

    func deleteFollowUp(id: UUID) {
        queue.sync {
            exec("DELETE FROM follow_ups WHERE id = '\(id.uuidString)';")
        }
    }

    func fetchRecentMessages(limit: Int = 400) -> [CapturedMessage] {
        queue.sync {
            guard let db else { return [] }
            let sql = """
                SELECT id, account_id, account_name, adapter, thread_id, thread_title, sender, is_me, content, links_json, captured_at, source
                FROM captured_messages
                ORDER BY captured_at DESC
                LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))
            var out: [CapturedMessage] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let m = decodeMessageRow(stmt) { out.append(m) }
            }
            return out
        }
    }

    // MARK: - Unified Global Search (Command Palette ⌘K)

    static func normalizeForSearch(_ text: String) -> String {
        text.replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func searchMessages(query: String, limit: Int = 12) -> [CapturedMessage] {
        let q = Self.normalizeForSearch(query)
        guard q.count >= 2 else { return [] }
        let rawTrim = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return queue.sync {
            guard let db else { return [] }
            // Fetch recent pool + exact SQL LIKE matches so Vietnamese diacritic-insensitive search works fast!
            let sql = """
                SELECT id, account_id, account_name, adapter, thread_id, thread_title, sender, is_me, content, links_json, captured_at, source
                FROM captured_messages
                WHERE content LIKE ? OR thread_title LIKE ? OR sender LIKE ?
                ORDER BY captured_at DESC
                LIMIT ?;
            """
            var stmt: OpaquePointer?
            var matched: [CapturedMessage] = []
            var seen: Set<String> = []
            let pattern = "%\(rawTrim)%"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, pattern, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 2, pattern, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 3, pattern, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int(stmt, 4, Int32(limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let msg = decodeMessageRow(stmt), !seen.contains(msg.id) {
                        seen.insert(msg.id)
                        matched.append(msg)
                    }
                }
            }
            if matched.count < limit {
                // Diacritic-insensitive sweep over recent 400 rows (covers e.g. "bao cao" matching "báo cáo")
                let recentSQL = """
                    SELECT id, account_id, account_name, adapter, thread_id, thread_title, sender, is_me, content, links_json, captured_at, source
                    FROM captured_messages
                    ORDER BY captured_at DESC
                    LIMIT 400;
                """
                var rStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, recentSQL, -1, &rStmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(rStmt) }
                    while sqlite3_step(rStmt) == SQLITE_ROW && matched.count < limit {
                        guard let msg = decodeMessageRow(rStmt), !seen.contains(msg.id) else { continue }
                        let hay = Self.normalizeForSearch("\(msg.threadTitle) \(msg.sender) \(msg.content)")
                        if hay.contains(q) {
                            seen.insert(msg.id)
                            matched.append(msg)
                        }
                    }
                }
            }
            return matched
        }
    }

    func searchMeetings(query: String, limit: Int = 8) -> [MeetingRecord] {
        let q = Self.normalizeForSearch(query)
        guard q.count >= 2 else { return [] }
        return fetchMeetings(limit: 120).filter { m in
            let hay = Self.normalizeForSearch("\(m.title) \(m.attendees) \(m.userNotes) \(m.transcript) \(m.minutesMarkdown)")
            return hay.contains(q)
        }.prefix(limit).map { $0 }
    }

    private func decodeMessageRow(_ stmt: OpaquePointer?) -> CapturedMessage? {
        guard
            let id = colString(stmt, 0),
            let accStr = colString(stmt, 1), let accID = UUID(uuidString: accStr),
            let accName = colString(stmt, 2),
            let adapter = colString(stmt, 3),
            let threadID = colString(stmt, 4),
            let threadTitle = colString(stmt, 5),
            let sender = colString(stmt, 6),
            let content = colString(stmt, 8),
            let source = colString(stmt, 11)
        else { return nil }
        let isMe = sqlite3_column_int(stmt, 7) == 1
        let linksStr = colString(stmt, 9) ?? "[]"
        let links = (try? JSONDecoder().decode([String].self, from: Data(linksStr.utf8))) ?? []
        let ts = sqlite3_column_double(stmt, 10)
        return CapturedMessage(
            id: id,
            accountID: accID,
            accountName: accName,
            adapter: adapter,
            threadID: threadID,
            threadTitle: threadTitle,
            sender: sender,
            isMe: isMe,
            content: content,
            links: links,
            capturedAt: Date(timeIntervalSince1970: ts),
            source: source
        )
    }

    func logCloudAudit(_ entry: CloudAuditEntry) {
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            let sql = """
                INSERT INTO cloud_audit (id, timestamp, provider, model, account_scope, char_count, was_redacted, status)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, entry.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, entry.timestamp.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 3, entry.provider, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 4, entry.model, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 5, entry.accountScope, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 6, Int32(entry.charCount))
            sqlite3_bind_int(stmt, 7, entry.wasRedacted ? 1 : 0)
            sqlite3_bind_text(stmt, 8, entry.status, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func fetchCloudAudit(limit: Int = 100) -> [CloudAuditEntry] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT id, timestamp, provider, model, account_scope, char_count, was_redacted, status FROM cloud_audit ORDER BY timestamp DESC LIMIT \(limit);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [CloudAuditEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard
                    let idStr = colString(stmt, 0), let id = UUID(uuidString: idStr),
                    let provider = colString(stmt, 2),
                    let model = colString(stmt, 3),
                    let scope = colString(stmt, 4),
                    let status = colString(stmt, 7)
                else { continue }
                out.append(CloudAuditEntry(
                    id: id,
                    timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    provider: provider,
                    model: model,
                    accountScope: scope,
                    charCount: Int(sqlite3_column_int64(stmt, 5)),
                    wasRedacted: sqlite3_column_int(stmt, 6) == 1,
                    status: status
                ))
            }
            return out
        }
    }

    func pruneOlderThan(days: Int) {
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970
        queue.async { [weak self] in
            self?.exec("DELETE FROM captured_messages WHERE captured_at < \(cutoff);")
            self?.exec("DELETE FROM notifications WHERE received_at < \(cutoff);")
            self?.exec("DELETE FROM cloud_audit WHERE timestamp < \(cutoff);")
        }
    }

    func saveWorkMemory(_ profile: WorkMemoryProfile) {
        queue.sync {
            guard let db else { return }
            guard let data = try? JSONEncoder().encode(profile),
                  let json = String(data: data, encoding: .utf8) else { return }
            let sql = "INSERT OR REPLACE INTO work_memory (key, updated_at, payload_json) VALUES ('primary', ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, json, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func loadWorkMemory() -> WorkMemoryProfile {
        queue.sync {
            guard let db else { return WorkMemoryProfile() }
            let sql = "SELECT payload_json FROM work_memory WHERE key = 'primary' LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return WorkMemoryProfile() }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW, let json = colString(stmt, 0),
               let decoded = try? JSONDecoder().decode(WorkMemoryProfile.self, from: Data(json.utf8)) {
                return decoded
            }
            return WorkMemoryProfile()
        }
    }

    // MARK: - GODA MiT Scheduled Meetings

    func saveScheduledMeeting(_ item: ScheduledMeeting) {
        saveScheduledMeetings([item])
    }

    func saveScheduledMeetings(_ items: [ScheduledMeeting]) {
        guard !items.isEmpty else { return }
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO scheduled_meetings (id, start_at, payload_json) VALUES (?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            exec("BEGIN TRANSACTION;")
            for item in items {
                guard let data = try? JSONEncoder().encode(item),
                      let json = String(data: data, encoding: .utf8) else { continue }
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 2, item.startAt.timeIntervalSince1970)
                sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt)
            }
            exec("COMMIT;")
        }
    }

    func fetchScheduledMeetings(limit: Int = 200) -> [ScheduledMeeting] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT payload_json FROM scheduled_meetings ORDER BY start_at ASC LIMIT ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))
            var out: [ScheduledMeeting] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let json = colString(stmt, 0),
                   let decoded = try? JSONDecoder().decode(ScheduledMeeting.self, from: Data(json.utf8)) {
                    out.append(decoded)
                }
            }
            return out
        }
    }

    func deleteScheduledMeeting(id: UUID) {
        queue.sync {
            guard let db else { return }
            let sql = "DELETE FROM scheduled_meetings WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func wipeAllLocalData() {
        queue.sync {
            exec("DELETE FROM captured_messages;")
            exec("DELETE FROM notifications;")
            exec("DELETE FROM digest_reports;")
            exec("DELETE FROM cloud_audit;")
            exec("DELETE FROM work_memory;")
            exec("VACUUM;")
        }
    }

    private func colString(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: cStr)
    }
}
