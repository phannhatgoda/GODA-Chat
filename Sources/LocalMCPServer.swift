import Foundation
import Network
import Security

/// Read-only Loopback HTTP JSON-RPC 2.0 MCP Server (`GODA Context Bridge`).
/// - Strictly binds to `127.0.0.1` ONLY (never exposed to LAN/internet!).
/// - Disabled by default; protected by a random Bearer token stored in macOS Keychain.
/// - Lets Claude Desktop, Cursor, Antigravity query local Zalo/FPT Chat/Outlook & GODA MiT data safely.
@MainActor
final class LocalMCPServer: ObservableObject {
    static let shared = LocalMCPServer()

    @Published private(set) var isRunning: Bool = false
    @Published private(set) var activePort: Int = 48123
    @Published private(set) var statusText: String = "Đang tắt"

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.goda.chat.mcp", qos: .utility)

    private init() {}

    static func ensureToken() -> String {
        let existing = KeychainStore.load(.localMCPToken).trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.count >= 24 { return existing }
        return rotateToken()
    }

    @discardableResult
    static func rotateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = "goda_mcp_" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "")
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "=", with: "")
        _ = KeychainStore.save(token, for: .localMCPToken)
        return token
    }

    static func clientConfigSnippet(port: Int, token: String) -> String {
        """
        {
          "mcpServers": {
            "goda-chat": {
              "url": "http://127.0.0.1:\(port)/mcp",
              "headers": {
                "Authorization": "Bearer \(token)"
              }
            }
          }
        }
        """
    }

    func start(port: Int = 48123) {
        stop()
        let clamped = max(1024, min(65535, port))
        _ = Self.ensureToken()

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamped)) else {
            statusText = "Port không hợp lệ (\(port))"
            return
        }

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        params.allowLocalEndpointReuse = true

        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.activePort = clamped
                        self.statusText = "Đang chạy tại http://127.0.0.1:\(clamped)/mcp (chỉ đọc)"
                    case .failed(let err):
                        self.isRunning = false
                        self.statusText = "Lỗi khởi động MCP: \(err.localizedDescription)"
                    case .cancelled:
                        self.isRunning = false
                        self.statusText = "Đang tắt"
                    default:
                        break
                    }
                }
            }
            let q = queue
            l.newConnectionHandler = { conn in
                Self.handleConnection(conn, queue: q)
            }
            self.listener = l
            l.start(queue: queue)
        } catch {
            isRunning = false
            statusText = "Không mở được port \(clamped): \(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        statusText = "Đang tắt"
    }

    nonisolated private static func handleConnection(_ conn: NWConnection, queue: DispatchQueue) {
        conn.start(queue: queue)
        var buffer = Data()

        func receiveLoop() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, err in
                if let data, !data.isEmpty {
                    buffer.append(data)
                }
                if let (status, body) = Self.tryProcessHTTPRequest(buffer) {
                    let resp = Self.makeHTTPResponse(status: status, body: body)
                    conn.send(content: resp, completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                    return
                }
                if isComplete || err != nil || buffer.count > 262_144 {
                    conn.cancel()
                    return
                }
                receiveLoop()
            }
        }
        receiveLoop()
    }

    nonisolated private static func tryProcessHTTPRequest(_ buffer: Data) -> (String, Data)? {
        guard let raw = String(data: buffer, encoding: .utf8),
              let headerEnd = raw.range(of: "\r\n\r\n") else {
            return nil
        }
        let headerBlock = String(raw[..<headerEnd.lowerBound])
        let lines = headerBlock.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else {
            return ("400 Bad Request", Data("{\"error\":\"invalid request\"}".utf8))
        }
        let parts = reqLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? ""
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStartOffset = headerBlock.utf8.count + 4
        if buffer.count < bodyStartOffset + contentLength {
            return nil // Wait for remaining body bytes
        }

        // Health ping (no secret leaked)
        if method == "GET" && path == "/health" {
            return ("200 OK", Data("{\"ok\":true,\"service\":\"goda-chat-mcp\"}".utf8))
        }

        // Require exact Bearer token stored in Keychain for ALL /mcp requests!
        let expected = KeychainStore.load(.localMCPToken).trimmingCharacters(in: .whitespacesAndNewlines)
        let authHeader = headers["authorization"] ?? ""
        guard !expected.isEmpty, authHeader == "Bearer \(expected)" else {
            return ("401 Unauthorized", Data("{\"error\":\"Unauthorized: invalid MCP Bearer token\"}".utf8))
        }

        guard method == "POST", path.hasPrefix("/mcp") else {
            return ("404 Not Found", Data("{\"error\":\"Use POST /mcp\"}".utf8))
        }

        let bodyData = buffer.subdata(in: bodyStartOffset..<(bodyStartOffset + contentLength))
        let out = handleJSONRPC(bodyData)
        return ("200 OK", out)
    }

    /// Pure JSON-RPC 2.0 MCP router — directly unit-testable!
    nonisolated static func handleJSONRPC(_ body: Data) -> Data {
        func jsonResp(_ obj: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{}".utf8)
        }
        guard let req = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = req["method"] as? String else {
            return jsonResp(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        let id: Any = req["id"] ?? NSNull()
        let params = req["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return jsonResp([
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "protocolVersion": "2024-11-05",
                    "serverInfo": ["name": "goda-chat-local", "version": "1.15.0"],
                    "capabilities": ["tools": ["listChanged": false]]
                ]
            ])

        case "tools/list":
            let tools: [[String: Any]] = [
                [
                    "name": "search_messages",
                    "description": "Tìm toàn văn tin nhắn/email cục bộ (Zalo, FPT Chat, Messenger, Outlook), không phân biệt dấu.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "query": ["type": "string", "description": "Từ khóa cần tìm"],
                            "limit": ["type": "integer", "description": "Số kết quả tối đa (mặc định 10)"]
                        ],
                        "required": ["query"]
                    ]
                ],
                [
                    "name": "search_meetings",
                    "description": "Tìm kiếm biên bản họp, ghi chú tay và transcript trong GODA MiT.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "query": ["type": "string", "description": "Từ khóa cuộc họp"],
                            "limit": ["type": "integer", "description": "Số kết quả tối đa (mặc định 6)"]
                        ],
                        "required": ["query"]
                    ]
                ],
                [
                    "name": "list_followups",
                    "description": "Liệt kê các mục 'Chờ họ rep' đang mở hoặc quá hạn.",
                    "inputSchema": ["type": "object", "properties": [:]]
                ],
                [
                    "name": "get_recent_triage",
                    "description": "Lấy các tin nhắn gần đây có dấu hiệu cần phản hồi (câu hỏi, gấp, deadline, báo giá).",
                    "inputSchema": [
                        "type": "object",
                        "properties": ["limit": ["type": "integer"]]
                    ]
                ]
            ]
            return jsonResp(["jsonrpc": "2.0", "id": id, "result": ["tools": tools]])

        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let text = executeReadOnlyTool(name: name, args: args)
            return jsonResp([
                "jsonrpc": "2.0",
                "id": id,
                "result": ["content": [["type": "text", "text": text]]]
            ])

        default:
            return jsonResp(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    private nonisolated static func executeReadOnlyTool(name: String, args: [String: Any]) -> String {
        let df = DateFormatter()
        df.dateFormat = "dd/MM/yyyy HH:mm"

        switch name {
        case "search_messages":
            let q = args["query"] as? String ?? ""
            let limit = max(1, min(30, args["limit"] as? Int ?? 10))
            let rows = DatabaseStore.shared.searchMessages(query: q, limit: limit)
            if rows.isEmpty { return "Không tìm thấy tin nhắn/email nào khớp \"\(q)\"." }
            return rows.map {
                "[\(df.string(from: $0.capturedAt))] \($0.accountName) • \($0.threadTitle) — \($0.sender): \($0.content)"
            }.joined(separator: "\n")

        case "search_meetings":
            let q = args["query"] as? String ?? ""
            let limit = max(1, min(20, args["limit"] as? Int ?? 6))
            let rows = DatabaseStore.shared.searchMeetings(query: q, limit: limit)
            if rows.isEmpty { return "Không tìm thấy biên bản họp nào khớp \"\(q)\"." }
            return rows.map {
                let body = !$0.minutesMarkdown.isEmpty ? $0.minutesMarkdown : (!$0.userNotes.isEmpty ? $0.userNotes : String($0.transcript.prefix(400)))
                return "## \($0.title) (\(df.string(from: $0.meetingDate)))\n\(body)"
            }.joined(separator: "\n\n---\n\n")

        case "list_followups":
            let rows = DatabaseStore.shared.fetchFollowUps().filter { $0.status == .waiting }
            if rows.isEmpty { return "Không có mục 'Chờ họ rep' nào đang mở." }
            return rows.map {
                let tag = $0.isOverdue ? "[ĐẾN HẠN] " : ""
                return "\(tag)\($0.title) — \($0.accountName) • \($0.threadTitle) (hạn \(df.string(from: $0.dueAt)))"
            }.joined(separator: "\n")

        case "get_recent_triage":
            let limit = max(1, min(30, args["limit"] as? Int ?? 12))
            let rows = DatabaseStore.shared.fetchRecentMessages(limit: 120).compactMap { m -> String? in
                let cls = AIEngine.classifyNeedsReply(content: m.content, title: m.threadTitle, isMe: m.isMe)
                guard cls.needsReply else { return nil }
                return "[\(cls.reason)] \(m.accountName) • \(m.threadTitle) — \(m.sender): \(m.content)"
            }.prefix(limit)
            return rows.isEmpty ? "Chưa có tin nhắn cần phản hồi gấp." : rows.joined(separator: "\n")

        default:
            return "Unknown read-only tool: \(name)"
        }
    }

    nonisolated private static func makeHTTPResponse(status: String, body: Data) -> Data {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: application/json; charset=utf-8\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(body)
        return out
    }
}
