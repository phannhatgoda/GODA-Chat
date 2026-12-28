# GODA Chat — Roadmap & Backlog

Danh sách các tính năng chưa triển khai, được lưu lại theo thứ tự ưu tiên sau khi hoàn thành **Gói A (`v1.13.0`)**.

---

## ✅ Đã hoàn thành — Gói A (`v1.13.0`)
- **Hybrid Notes (Granola-style)** trong `GODA MiT`: gõ ghi chú tay nhanh khi đang họp, AI tự lấy làm khung ưu tiên và bổ sung chi tiết từ transcript.
- **Dọn gọn thanh công cụ `GODA MiT`**: gom copy/xuất file vào menu `⋯`, biến metadata + cấu hình AI thành dải chip thu/mở (`Thông tin & AI`) để thoáng mắt trên MacBook 13–14".
- **Tìm kiếm xuyên suốt `⌘K` (Unified Global Search)**: tìm toàn văn qua **Tài khoản + Lệnh nhanh + Tin nhắn/Email (SQLite) + Biên bản họp (GODA MiT)** và nhảy thẳng tới đúng cuộc họp / tài khoản.
- **Phím tắt tốc độ cao**: bổ sung `⌘⇧R` (Bắt đầu/Dừng ghi âm GODA MiT ngay), `⌘⇧A` (Mở GODA AI), `⌘/` (mở danh sách phím tắt) cùng `⌘1..9`, `⌘K`, `⌘⇧M`, `⌘D`, `⌘L`, `⌘R`.

---

## ✅ Đã hoàn thành — Gói B (`v1.14.0`)
- **Ask GODA (`⌘J` — Local RAG):** chat hỏi đáp xuyên suốt Zalo, FPT Chat, Messenger, Outlook & GODA MiT trên SQLite (ưu tiên Ollama Local, tùy chọn Cloud OK + ẩn PII), kèm trích dẫn nguồn bấm mở đúng cuộc chat / biên bản gốc.
- **Follow-up / Snooze Tracker ("Chờ họ rep"):** lưu SQLite `follow_ups`, bắn thông báo macOS tự động đúng hạn, có `+24h`, `Xong`, `Xóa` và form thêm nhắc nhanh.
- **Hộp thư cần xử lý (`⌘⇧U` — Unified Triage Feed):** bộ phân loại thông minh ưu tiên câu hỏi, `gấp`, `deadline`, `báo giá`, `duyệt`, `xác nhận` và lọc nhiễu email `CC / auto-reply / Inform (Closed)`.
- **Đẩy sang Apple Reminders (1 chạm):** tích hợp native `EventKit` (`RemindersBridge.swift`), tự parse hạn `YYYY-MM-DD` ngay từ `Việc cần xử lý` của `GODA AI` và `Unified Triage`.

---

## ✅ Đã hoàn thành — Gói C (`v1.15.0`)
- **Local MCP Server (`LocalMCPServer.swift` — `GODA Context Bridge`):** máy chủ HTTP/1.1 JSON-RPC 2.0 chỉ đọc trên loopback `127.0.0.1` (tắt mặc định, bảo vệ bằng Bearer token trong macOS Keychain), mở 4 công cụ: `search_messages`, `search_meetings`, `list_followups`, `get_recent_triage` + nút copy JSON cấu hình cho Claude Desktop / Cursor / Antigravity.
- **Settings có ô Tìm kiếm tiếng Việt & tab `MCP & Tự động`:** lọc tức thì các mục cài đặt không phân biệt dấu (`đ/Đ → d`).
- **Onboarding 3 bước (`OnboardingView.swift`):** checklist thiết lập nhanh tài khoản, AI Local/Key và quyền Micro/AX.
- **Chế độ tập trung 1 chạm (`⌘⇧F`):** tắt thông báo + cho ngủ toàn bộ tab nền giải phóng RAM.
- **Soạn nháp nhắc đúng giọng văn (`draftFollowUpInUserTone`):** học cách xưng hô & độ ngắn gọn từ các tin `isMe == true` đã gửi trong SQLite.
- **Refactor gọn gàng:** tách `MeetingWavMixer.swift` khỏi `MeetingRecorder.swift` (giảm ~400 dòng).

---

## 📌 Hạng mục cần hạ tầng ngoài / sidecar nặng (để mở rộng sau)
1. **Voiceprint cục bộ (Đăng ký giọng mẫu 10–15s)**
   - Cần cài sidecar Python / ONNX (~1–2 GB model `pyannote`/`ECAPA-TDNN`) để tự gọi tên thành viên khi họp **offline 1 mic** — không phù hợp nhúng trực tiếp vào app macOS ~3 MB.
2. **Đồng bộ Google Calendar (OAuth)**
   - Cần đăng ký Google Cloud OAuth Client ID riêng để đọc lịch họp tự động.
3. **Cấp Bot vào họp thay (Google Meet / Zoom / Teams)**
   - Cần backend webhook + dịch vụ trả phí theo giờ họp (**Recall.ai** hoặc **MeetingBaas**). Zalo Call & FPT Chat không mở API cho bot vào phòng.
4. **Quy tắc tự động "Nếu → Thì" nâng cao**
   - Engine workflow tùy biến theo điều kiện từ khóa/lịch biểu.
