# GODA Chat

Ứng dụng macOS native (**Swift + SwiftUI + AppKit + WKWebView + SQLite**) gom nhiều tài khoản chat & email vào một cửa sổ duy nhất — **không giới hạn tài khoản, miễn phí, bảo mật Local-first** kèm **GODA AI tóm tắt nhóm chat & email định kỳ** (hỗ trợ cả **tổng hợp tất cả** lẫn **tách riêng từng tài khoản**).

## Tính năng nổi bật
- **Đa tài khoản tách biệt phiên (`WKWebsiteDataStore`):** Zalo (nhiều acc), Zalo OA, Telegram, Messenger, **FPT Chat** (`https://chat.fpt.com`), Outlook (`https://outlook.office.com/mail/`), Gmail, Slack, Teams, Lark, WhatsApp, Discord, Pancake, Shopee Seller, TikTok Shop, ChatGPT, Claude, Gemini hoặc URL tùy chỉnh.
- **Kéo giãn mượt các khung:** thanh bên (tự chuyển dọc ↔ ngang), bảng GODA AI, Split View (2 tài khoản song song), và hộp thông báo chung.
- **GODA AI Local-first:** ưu tiên Apple Intelligence (`FoundationModels`) → Ollama local (`qwen2.5:7b`) → Offline Rule-Based tiếng Việt → tùy chọn BYOK Cloud API (Gemini / Groq / Claude / OpenAI-compat lưu trong **macOS Keychain**, tự lọc PII cục bộ & khóa theo từng tài khoản).
- **Đồng bộ Google Drive & Sao lưu:** tự nhận thư mục Google Drive trên máy (hoặc đăng nhập Google OAuth 2.0 PKCE) để lưu cài đặt, bản tin & biên bản `GODA MiT` dạng `.docx`.
- **Cập nhật 1 click trong app** qua hệ thống phát hành của **GODA ONE** (https://www.goda.media).

## Build & Phát hành
```bash
# Build & cài vào /Applications
./build.sh --install

# Build .zip + .dmg và phát hành bản cập nhật mới
./release.sh 1.4.0 "Mô tả cập nhật"
```

## Phím tắt
- `⌘K`: Bảng lệnh nhanh & tìm thông báo không dấu
- `⌘1`..`⌘9`: Chuyển nhanh tài khoản
- `⌘⇧B`: Mở GODA AI
- `⌘⇧S`: Tóm tắt riêng tài khoản đang mở
- `⌘⇧I`: Hộp thông báo chung
- `⌘D`: Bật/tắt Split View (2 tài khoản song song)
- `⌘L`: Ẩn/hiện thanh địa chỉ & nút điều hướng
- `⌘R`: Tải lại trang
- `⌘N`: Thêm tài khoản mới
