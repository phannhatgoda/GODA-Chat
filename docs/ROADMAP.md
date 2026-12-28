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

## 📌 Còn lại trong Gói B (làm kèm Gói C khi cần)
1. **Tạo nháp trả lời học theo giọng văn riêng** & chèn thẳng tin nhắc việc vào đúng cuộc chat Zalo/FPT Chat.
2. **Quy tắc tự động "Nếu → Thì" bằng AI (Personal AI Automations)** (vd: cuối ngày tự quét tin `"gấp/báo giá"` chưa rep; họp xong tự tạo nháp email recap).

---

## 📌 Gói C — Hệ sinh thái Agent 2026 & Kiến trúc
1. **Local MCP Server (`GODA Context Bridge`)**
   - Endpoint MCP chỉ đọc cục bộ (bật/tắt trong Settings, bảo vệ bằng token).
   - Cho phép **Claude Desktop, Cursor, Antigravity** truy vấn an toàn dữ liệu Zalo / Outlook / GODA MiT trên máy mà không đưa dữ liệu lên server bên thứ 3.
2. **Tách tab & ô tìm kiếm cho `SettingsView`**
   - Chia gọn thành: `Tài khoản`, `GODA AI & Key`, `GODA MiT`, `Tự động hóa`, `Bảo mật & Bản quyền` + thanh search.
3. **Onboarding 3 bước cho người dùng mới**
   - Checklist gọn khi mở lần đầu: (1) Thêm tài khoản chat, (2) Bật Local AI hoặc dán 1 Key, (3) Cấp quyền Micro / AX nếu dùng họp.
4. **Refactor kiến trúc file lớn**
   - Tách `MeetingRecorder.swift` (~2.300+ dòng) thành: `MeetingWavMixer.swift`, `LiveSpeechController.swift`, `DiarizationAPI.swift`, `SpeakerTools.swift`.
5. **Focus Profile / Workspaces 1 chạm**
   - Chuyển nhanh giữa `Làm việc` / `Khách hàng` / `Cá nhân`, ẩn badge cá nhân và tạm ngủ app không liên quan.

---

## 📌 Giai đoạn 2 & 3 — GODA MiT nâng cao
1. **Đồng bộ Google Calendar**
   - Đọc lịch họp sắp tới → nhắc đúng giờ, tự điền tiêu đề & danh sách người tham dự trong `GODA MiT`.
2. **Voiceprint cục bộ (Đăng ký giọng mẫu 10–15s)**
   - Nhớ mặt gọi tên chính xác thành viên team trong các buổi họp **offline 1 mic** (sidecar `pyannote`/`ECAPA-TDNN`).
3. **Cấp Bot vào họp thay (Google Meet / Zoom / Teams)**
   - Backend nhỏ nối Google Calendar + **Recall.ai** hoặc **MeetingBaas** (chỉ gọi bot khi vắng mặt/trùng lịch — ưu tiên Local 0đ khi có mặt).
   - *Lưu ý:* Zalo Call & FPT Chat không mở API cho bot vào phòng.
