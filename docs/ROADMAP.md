# GODA Chat — Roadmap & Backlog

Danh sách các tính năng chưa triển khai, được lưu lại theo thứ tự ưu tiên sau khi hoàn thành **Gói A (`v1.13.0`)**.

---

## ✅ Đã hoàn thành — Gói A (`v1.13.0`)
- **Hybrid Notes (Granola-style)** trong `GODA MiT`: gõ ghi chú tay nhanh khi đang họp, AI tự lấy làm khung ưu tiên và bổ sung chi tiết từ transcript.
- **Dọn gọn thanh công cụ `GODA MiT`**: gom copy/xuất file vào menu `⋯`, biến metadata + cấu hình AI thành dải chip thu/mở (`Thông tin & AI`) để thoáng mắt trên MacBook 13–14".
- **Tìm kiếm xuyên suốt `⌘K` (Unified Global Search)**: tìm toàn văn qua **Tài khoản + Lệnh nhanh + Tin nhắn/Email (SQLite) + Biên bản họp (GODA MiT)** và nhảy thẳng tới đúng cuộc họp / tài khoản.
- **Phím tắt tốc độ cao**: bổ sung `⌘⇧R` (Bắt đầu/Dừng ghi âm GODA MiT ngay), `⌘⇧A` (Mở GODA AI), `⌘/` (mở danh sách phím tắt) cùng `⌘1..9`, `⌘K`, `⌘⇧M`, `⌘D`, `⌘L`, `⌘R`.

---

## 📌 Gói B — Đột phá AI Agent (làm tiếp đợt sau)
1. **Ask GODA (`⌘J` — Local RAG)**
   - Ô chat hỏi đáp xuyên suốt toàn bộ dữ liệu local trên SQLite (`Zalo + FPT Chat + Messenger + Telegram + Outlook + Biên bản họp GODA MiT`).
   - Trích dẫn nguồn có nút bấm mở đúng cuộc chat / biên bản gốc.
2. **Follow-up / Snooze Tracker ("Chờ họ rep")**
   - Đánh dấu tin nhắn/email/đầu việc *"Nhắc nếu 24h khách chưa trả lời"*.
   - Tự đẩy thông báo macOS + hiện vào mục riêng trên `GODA AI`.
3. **Action-to-Execution Loop (1 chạm có xác nhận)**
   - Tạo nháp trả lời học theo **giọng văn riêng** của người dùng.
   - Chèn trực tiếp tin nhắn follow-up vào đúng cuộc chat Zalo/FPT Chat.
   - Đẩy Action Items từ `GODA MiT` & `GODA AI` sang **Apple Reminders / Apple Calendar** (hoặc Notion / Linear).
4. **Hộp thư cần xử lý (`⌘⇧U` — Unified Triage Feed)**
   - Gom tất cả tin **chưa đọc / được tag tên / có câu hỏi / email không phải CC** từ mọi tài khoản vào 1 màn hình duy nhất (*Cần rep ngay · Chờ họ rep · Chỉ xem*).
5. **Quy tắc tự động "Nếu → Thì" bằng AI (Personal AI Automations)**
   - Vd: cuối ngày quét tin chưa rep có từ *"gấp / báo giá / duyệt"*; họp xong tự soạn sẵn nháp email recap.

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
