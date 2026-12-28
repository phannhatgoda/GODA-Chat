import AppKit
import AVFoundation
import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(GodaTheme.navyGradient)
                        .frame(width: 48, height: 48)
                    Image(systemName: "sparkles")
                        .font(.title2.bold())
                        .foregroundColor(GodaTheme.goldHighlight)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Chào mừng đến với GODA Chat")
                        .font(.title2.bold())
                        .foregroundColor(GodaTheme.navy)
                    Text("Thiết lập nhanh 3 bước để bắt đầu làm việc siêu tốc cùng GODA AI & GODA MiT.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            stepCard(
                number: "1",
                title: "Thêm & đăng nhập các tài khoản chat / email",
                subtitle: "Hỗ trợ đa tài khoản Zalo, FPT Chat, Telegram, Messenger, Outlook — mỗi tài khoản cô lập cookie riêng.",
                done: !app.config.accounts.isEmpty,
                buttonLabel: "Thêm tài khoản"
            ) {
                finish()
                app.showAddAccountSheet = true
            }

            stepCard(
                number: "2",
                title: "Chọn AI Local (Ollama) hoặc dán 1 API Key",
                subtitle: "Mặc định Local-first bảo mật tuyệt đối. Có thể thêm Groq, Gemini hoặc Deepgram (đa người nói).",
                done: !KeychainStore.load(.groqAPIKey).isEmpty || !KeychainStore.load(.geminiAPIKey).isEmpty || !KeychainStore.load(.deepgramAPIKey).isEmpty,
                buttonLabel: "Mở Cài đặt AI"
            ) {
                finish()
                app.activeScreen = .settings
            }

            stepCard(
                number: "3",
                title: "Cấp quyền Micro & Trợ năng (nếu ghi âm họp GODA MiT)",
                subtitle: "Dùng để ghi âm không méo tiếng tai nghe Bluetooth và đọc tên người đang nói trên Zoom/Meet/Teams/Zalo.",
                done: ActiveSpeakerReader.shared.hasAccessibilityPermission,
                buttonLabel: "Cấp quyền AX"
            ) {
                ActiveSpeakerReader.shared.requestAccessibilityPermission()
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            }

            // Quick shortcuts summary
            HStack(spacing: 8) {
                chip("⌘K", "Tìm xuyên suốt")
                chip("⌘J", "Ask GODA")
                chip("⌘⇧U", "Cần xử lý")
                chip("⌘⇧R", "Ghi âm họp")
                chip("⌘⇧F", "Focus Mode")
            }
            .padding(.top, 4)

            Spacer()

            HStack {
                Button("Bỏ qua") { finish() }
                    .buttonStyle(.borderless)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Bắt đầu dùng GODA Chat") { finish() }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
            }
        }
        .padding(22)
        .frame(width: 560, height: 470)
    }

    private func finish() {
        app.config.hasCompletedOnboarding = true
        app.saveConfig()
        dismiss()
    }

    private func stepCard(number: String, title: String, subtitle: String, done: Bool, buttonLabel: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? Color.green.opacity(0.16) : GodaTheme.goldTint)
                    .frame(width: 32, height: 32)
                if done {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundColor(.green)
                } else {
                    Text(number).font(.subheadline.bold()).foregroundColor(GodaTheme.goldText)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.caption2).foregroundColor(.secondary)
            }
            Spacer()
            Button(buttonLabel, action: action)
                .controlSize(.small)
                .buttonStyle(.bordered)
        }
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
    }

    private func chip(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
    }
}
