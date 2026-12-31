import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class OnboardingSurveyViewModel: ObservableObject {
    @Published var step: Int = 0 // 0..3 + 4 = Sandbox Preview Result
    @Published var honorific: String = "Anh"
    @Published var displayName: String = ""
    @Published var selectedRoleCategory: String = UserProfileSurveyEngine.roleCategories[1].title
    @Published var roleDetail: String = ""
    @Published var selectedGoals: Set<String> = [
        UserProfileSurveyEngine.goalOptions[0].title,
        UserProfileSurveyEngine.goalOptions[1].title,
        UserProfileSurveyEngine.goalOptions[2].title
    ]
    @Published var assistantStyle: String = UserProfileSurveyEngine.assistantStyles[0].title
    @Published var preferredAIMode: AIProviderMode = .localFirst
    @Published var groqKeyDraft: String = ""
    @Published var geminiKeyDraft: String = ""
    @Published var openAIKeyDraft: String = ""
    @Published var claudeKeyDraft: String = ""
    @Published var keyTestStatus: String = ""
    @Published var isTestingKey: Bool = false
    @Published var peakFocusWindow: String = UserProfileSurveyEngine.focusWindows[0]
    @Published var selectedNoiseFilters: Set<String> = Set(UserProfileSurveyEngine.noiseFilterOptions)
    @Published var quarterlyFocus: String = ""

    // Sandbox preview outcome (shown at step == 4 without modifying real config/DB)
    @Published var previewGreeting: String = ""
    @Published var previewRoleSummary: String = ""
    @Published var previewRules: [LearnedWorkRule] = []
    @Published var previewVoiceField: String = ""

    func hydrate(from app: AppState, sandbox: Bool) {
        if sandbox {
            // Start cleanly like a brand-new install!
            honorific = "Anh"
            displayName = ""
            selectedRoleCategory = UserProfileSurveyEngine.roleCategories[1].title
            roleDetail = ""
            quarterlyFocus = ""
            preferredAIMode = .localFirst
            groqKeyDraft = ""
            geminiKeyDraft = ""
            openAIKeyDraft = ""
            claudeKeyDraft = ""
            return
        }
        if !app.config.userHonorific.isEmpty { honorific = app.config.userHonorific }
        if !app.config.userDisplayName.isEmpty { displayName = app.config.userDisplayName }
        preferredAIMode = app.config.aiSettings.preferredMode
        let mem = DatabaseStore.shared.loadWorkMemory()
        if !mem.persona.roleCategory.isEmpty { selectedRoleCategory = mem.persona.roleCategory }
        if !mem.persona.roleDetail.isEmpty { roleDetail = mem.persona.roleDetail }
        if !mem.persona.primaryGoals.isEmpty { selectedGoals = Set(mem.persona.primaryGoals) }
        if !mem.persona.assistantStyle.isEmpty { assistantStyle = mem.persona.assistantStyle }
        if !mem.persona.peakFocusWindow.isEmpty { peakFocusWindow = mem.persona.peakFocusWindow }
        if !mem.persona.noiseFilters.isEmpty { selectedNoiseFilters = Set(mem.persona.noiseFilters) }
        if !mem.persona.quarterlyFocus.isEmpty { quarterlyFocus = mem.persona.quarterlyFocus }
    }

    func makeSubmission() -> OnboardingSurveySubmission {
        OnboardingSurveySubmission(
            honorific: honorific,
            displayName: displayName,
            roleCategory: selectedRoleCategory,
            roleDetail: roleDetail,
            primaryGoals: Array(selectedGoals).sorted(),
            assistantStyle: assistantStyle,
            peakFocusWindow: peakFocusWindow,
            noiseFilters: Array(selectedNoiseFilters).sorted(),
            quarterlyFocus: quarterlyFocus
        )
    }
}

struct OnboardingView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let isSandboxPreview: Bool
    @StateObject private var vm = OnboardingSurveyViewModel()
    @StateObject private var voice = QuickVoiceDictationController()

    init(isSandboxPreview: Bool = false) {
        self.isSandboxPreview = isSandboxPreview
    }

    private let stepTitles = [
        "1. Xưng hô & Vai trò",
        "2. Mục tiêu & Gu trợ lý",
        "3. Kết nối AI & Quyền",
        "4. Nhịp làm việc & Trọng tâm"
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Sandbox Test Banner when previewing as New User
            if isSandboxPreview {
                HStack(spacing: 8) {
                    Image(systemName: "flask.fill")
                        .font(.caption.bold())
                    Text("CHẾ ĐỘ XEM THỬ NGƯỜI DÙNG MỚI — Toàn bộ thao tác ở đây chỉ mô phỏng, KHÔNG ghi đè dữ liệu hay API Key thật của bạn.")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                }
                .foregroundColor(Color(hex: "#8F5810"))
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(GodaTheme.goldTint)
                Divider()
            }

            // Header + Progress Stepper
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(GodaTheme.navyGradient)
                            .frame(width: 44, height: 44)
                        Image(systemName: "sparkles")
                            .font(.title3.bold())
                            .foregroundColor(GodaTheme.goldHighlight)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.step == 4 ? "Hồ sơ Trợ lý AI đã sẵn sàng (Bản Xem thử)" : "Chào mừng đến với GODA Chat")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(GodaTheme.navy)
                        Text(vm.step == 4
                             ? "Đây là cấu hình trí nhớ AI ban đầu mà người dùng mới sẽ nhận được ngay từ phút đầu."
                             : "Trả lời nhanh 4 bước lựa chọn để GODA AI hiểu đúng vai trò, xưng hô và phong cách làm việc của bạn.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if vm.step < 4 {
                        Text("Bước \(vm.step + 1)/4")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(GodaTheme.royalBlue)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color(hex: "#EFF6FF"), in: Capsule())
                    }
                }

                if vm.step < 4 {
                    HStack(spacing: 6) {
                        ForEach(0..<4, id: \.self) { i in
                            Button {
                                voice.stop()
                                withAnimation(.easeInOut(duration: 0.16)) { vm.step = i }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Capsule()
                                        .fill(i <= vm.step ? GodaTheme.royalBlue : Color.secondary.opacity(0.18))
                                        .frame(height: 4)
                                    Text(stepTitles[i])
                                        .font(.system(size: 10.5, weight: i == vm.step ? .bold : .medium))
                                        .foregroundColor(i == vm.step ? GodaTheme.navy : .secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.5))

            Divider()

            // Main Step Content
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch vm.step {
                    case 0: step1IdentityAndRole
                    case 1: step2GoalsAndAssistantStyle
                    case 2: step3AIAndPermissions
                    case 3: step4CadenceAndVoiceFocus
                    default: sandboxPreviewSummaryStep
                    }
                }
                .padding(22)
            }

            Divider()

            // Footer Navigation
            HStack(spacing: 10) {
                if vm.step == 0 {
                    Button(isSandboxPreview ? "Đóng xem thử" : "Để sau, vào app ngay") {
                        voice.stop()
                        if !isSandboxPreview {
                            app.config.hasCompletedOnboarding = true
                            app.saveConfig()
                        }
                        app.onboardingPreviewSandbox = false
                        dismiss()
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.secondary)
                } else if vm.step < 4 {
                    Button {
                        voice.stop()
                        withAnimation(.easeInOut(duration: 0.16)) { vm.step -= 1 }
                    } label: {
                        Label("Quay lại", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { vm.step = 0 }
                    } label: {
                        Label("Thử lại từ Bước 1", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if !voice.statusNote.isEmpty && vm.step < 4 {
                    HStack(spacing: 5) {
                        if voice.isListening {
                            Circle().fill(Color.red).frame(width: 7, height: 7)
                        }
                        Text(voice.statusNote)
                            .font(.caption2)
                            .foregroundColor(voice.isListening ? .red : .secondary)
                            .lineLimit(1)
                    }
                }

                if vm.step < 3 {
                    Button {
                        voice.stop()
                        withAnimation(.easeInOut(duration: 0.16)) { vm.step += 1 }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Tiếp tục")
                            Image(systemName: "chevron.right")
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                } else if vm.step == 3 {
                    Button {
                        voice.stop()
                        completeSurvey()
                    } label: {
                        Label(isSandboxPreview ? "Xem kết quả hồ sơ AI (Test)" : "Hoàn tất & Bắt đầu cùng GODA AI", systemImage: "sparkles")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                } else {
                    Button("Đóng bản xem thử") {
                        app.onboardingPreviewSandbox = false
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 13)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45))
        }
        .frame(width: 760, height: 630)
        .onAppear {
            vm.hydrate(from: app, sandbox: isSandboxPreview)
        }
        .onDisappear {
            voice.stop()
            app.onboardingPreviewSandbox = false
        }
    }

    // MARK: - Step 1: Honorific, Name & Work Role

    private var step1IdentityAndRole: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("GODA AI nên xưng hô với bạn thế nào?")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(GodaTheme.navy)

                HStack(spacing: 8) {
                    ForEach(["Anh", "Chị", "Sếp", "Bạn", ""], id: \.self) { h in
                        let label = h.isEmpty ? "Chỉ gọi tên" : h
                        let selected = vm.honorific == h
                        Button {
                            vm.honorific = h
                        } label: {
                            Text(label)
                                .font(.system(size: 12, weight: selected ? .bold : .medium))
                                .foregroundColor(selected ? .white : .primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(selected ? GodaTheme.royalBlue : Color(NSColor.controlBackgroundColor), in: Capsule())
                                .overlay(Capsule().stroke(selected ? GodaTheme.royalBlue : Color.secondary.opacity(0.2)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 8) {
                    TextField("Nhập tên của bạn (vd: Phan Nhật, Minh Anh…)", text: $vm.displayName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                    voiceButton(fieldTag: "name", existing: vm.displayName) { spoken in
                        vm.displayName = spoken
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Vai trò công việc chính của bạn là gì?")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(GodaTheme.navy)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(UserProfileSurveyEngine.roleCategories, id: \.id) { role in
                        let selected = vm.selectedRoleCategory == role.title
                        Button {
                            vm.selectedRoleCategory = role.title
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: role.icon)
                                    .font(.system(size: 16))
                                    .foregroundColor(selected ? GodaTheme.royalBlue : GodaTheme.goldBronze)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(role.title)
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundColor(GodaTheme.navy)
                                    Text(role.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(GodaTheme.royalBlue)
                                }
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Color(hex: "#EFF6FF") : Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? GodaTheme.royalBlue : Color.secondary.opacity(0.18), lineWidth: selected ? 1.5 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Mô tả thêm lĩnh vực / phòng ban (tùy chọn — bấm Micro nói cho nhanh)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                HStack(spacing: 8) {
                    TextField("vd: Phụ trách Khối Kinh doanh & Đào tạo, quản lý Agency GODA Media…", text: $vm.roleDetail)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                    voiceButton(fieldTag: "role", existing: vm.roleDetail) { spoken in
                        vm.roleDetail = spoken
                    }
                }
            }
        }
    }

    // MARK: - Step 2: Goals & Assistant Style

    private var step2GoalsAndAssistantStyle: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Bạn muốn GODA Chat giúp giải phóng những việc nào trước tiên? (chọn nhiều)")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(GodaTheme.navy)

                VStack(spacing: 8) {
                    ForEach(UserProfileSurveyEngine.goalOptions, id: \.id) { g in
                        let selected = vm.selectedGoals.contains(g.title)
                        Button {
                            if selected { vm.selectedGoals.remove(g.title) }
                            else { vm.selectedGoals.insert(g.title) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: g.icon)
                                    .font(.system(size: 14))
                                    .foregroundColor(selected ? GodaTheme.royalBlue : .secondary)
                                    .frame(width: 22)
                                Text(g.title)
                                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                    .foregroundColor(.primary)
                                Spacer()
                                Image(systemName: selected ? "checkmark.square.fill" : "square")
                                    .foregroundColor(selected ? GodaTheme.royalBlue : .secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(selected ? Color(hex: "#EFF6FF") : Color(NSColor.controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? GodaTheme.royalBlue.opacity(0.7) : Color.secondary.opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Bạn thích phong cách trợ lý AI như thế nào?")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(GodaTheme.navy)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(UserProfileSurveyEngine.assistantStyles, id: \.id) { st in
                        let selected = vm.assistantStyle == st.title
                        Button {
                            vm.assistantStyle = st.title
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: st.icon)
                                        .foregroundColor(selected ? GodaTheme.royalBlue : GodaTheme.goldBronze)
                                    Text(st.title)
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundColor(GodaTheme.navy)
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill").foregroundColor(GodaTheme.royalBlue)
                                    }
                                }
                                Text(st.desc)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Color(hex: "#EFF6FF") : Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? GodaTheme.royalBlue : Color.secondary.opacity(0.18), lineWidth: selected ? 1.5 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Step 3: AI Engine, API Key & macOS Permissions

    private var step3AIAndPermissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Chọn bộ não AI ưu tiên & gắn API Key (có thể bỏ qua để dùng Local)")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                Text("API Key được mã hóa lưu an toàn 100% trong macOS Keychain trên máy bạn — không gửi về máy chủ trung gian.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Picker("Chế độ AI ưu tiên", selection: $vm.preferredAIMode) {
                    Text("Tự động Local trước (Bảo mật tối đa)").tag(AIProviderMode.localFirst)
                    Text("Groq Cloud (Siêu nhanh, biên bản & Whisper chuẩn)").tag(AIProviderMode.groq)
                    Text("Google Gemini").tag(AIProviderMode.gemini)
                    Text("OpenAI / Tương thích").tag(AIProviderMode.openAICompat)
                    Text("Anthropic Claude").tag(AIProviderMode.anthropic)
                    Text("Chỉ Ollama Local trên máy").tag(AIProviderMode.ollama)
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 420)
            }

            VStack(alignment: .leading, spacing: 10) {
                apiKeyRow(label: "Groq API Key (Khuyên dùng cho GODA MiT)", placeholder: "gsk_...", text: $vm.groqKeyDraft, keyType: .groqAPIKey)
                apiKeyRow(label: "Gemini API Key (tùy chọn)", placeholder: "AIza...", text: $vm.geminiKeyDraft, keyType: .geminiAPIKey)
                apiKeyRow(label: "OpenAI API Key (tùy chọn)", placeholder: "sk-...", text: $vm.openAIKeyDraft, keyType: .openAIAPIKey)
                apiKeyRow(label: "Claude API Key (tùy chọn)", placeholder: "sk-ant-...", text: $vm.claudeKeyDraft, keyType: .anthropicAPIKey)

                if !vm.keyTestStatus.isEmpty {
                    Text(vm.keyTestStatus)
                        .font(.caption)
                        .foregroundColor(vm.keyTestStatus.contains("hợp lệ") || vm.keyTestStatus.contains("OK") ? .green : .orange)
                }
            }
            .padding(12)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 8) {
                Text("Quyền hệ thống cho GODA MiT (ghi âm & tách tên người nói)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                HStack(spacing: 10) {
                    Button {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    } label: {
                        Label("Cấp quyền Micro", systemImage: "mic.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        ActiveSpeakerReader.shared.requestAccessibilityPermission()
                    } label: {
                        Label(
                            ActiveSpeakerReader.shared.hasAccessibilityPermission ? "Đã có quyền Trợ năng (AX)" : "Cấp quyền Trợ năng (AX)",
                            systemImage: ActiveSpeakerReader.shared.hasAccessibilityPermission ? "checkmark.circle.fill" : "accessibility"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func apiKeyRow(label: String, placeholder: String, text: Binding<String>, keyType: KeychainKey) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption.bold())
                SecureField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            Button {
                Task {
                    let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else {
                        vm.keyTestStatus = "Hãy dán API Key trước khi kiểm tra."
                        return
                    }
                    if isSandboxPreview {
                        vm.keyTestStatus = "Chế độ Xem thử OK: định dạng key hợp lệ (\(trimmed.prefix(6))… — không ghi vào Keychain thật)."
                        return
                    }
                    vm.isTestingKey = true
                    defer { vm.isTestingKey = false }
                    _ = KeychainStore.save(trimmed, for: keyType)
                    let res = await AIEngine.testAPIKeyAndListModels(keyType: keyType, openAIBaseURL: app.config.aiSettings.openAIBaseURL)
                    vm.keyTestStatus = res.message
                }
            } label: {
                Text(vm.isTestingKey ? "Đang thử…" : "Kiểm tra")
                    .font(.caption2.bold())
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, 14)
            .disabled(vm.isTestingKey || text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    // MARK: - Step 4: Focus Rhythm, Noise Filter & Voice Quarterly Goal

    private var step4CadenceAndVoiceFocus: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Khung giờ bạn làm việc tập trung / năng suất nhất?")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(UserProfileSurveyEngine.focusWindows, id: \.self) { w in
                        let selected = vm.peakFocusWindow == w
                        Button {
                            vm.peakFocusWindow = w
                        } label: {
                            HStack {
                                Image(systemName: selected ? "checkmark.circle.fill" : "clock")
                                    .foregroundColor(selected ? GodaTheme.royalBlue : .secondary)
                                Text(w)
                                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                    .foregroundColor(.primary)
                                Spacer()
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(selected ? Color(hex: "#EFF6FF") : Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? GodaTheme.royalBlue : Color.secondary.opacity(0.18)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Những loại nhiễu nào bạn muốn AI tự lọc khỏi báo cáo công việc?")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(GodaTheme.navy)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(UserProfileSurveyEngine.noiseFilterOptions, id: \.self) { nf in
                        let selected = vm.selectedNoiseFilters.contains(nf)
                        Button {
                            if selected { vm.selectedNoiseFilters.remove(nf) }
                            else { vm.selectedNoiseFilters.insert(nf) }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: selected ? "checkmark.square.fill" : "square")
                                    .foregroundColor(selected ? GodaTheme.royalBlue : .secondary)
                                Text(nf)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                    .foregroundColor(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(selected ? Color(hex: "#EFF6FF") : Color(NSColor.controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? GodaTheme.royalBlue.opacity(0.7) : Color.secondary.opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Trọng tâm công việc lớn nhất của bạn trong quý này là gì?")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Spacer()
                    voiceButton(fieldTag: "focus", existing: vm.quarterlyFocus) { spoken in
                        vm.quarterlyFocus = spoken
                    }
                }
                TextEditor(text: $vm.quarterlyFocus)
                    .font(.system(size: 13))
                    .frame(height: 82)
                    .padding(6)
                    .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.24)))
                Text("Mẹo: Bấm nút 🎙 Nói tiếng Việt ở góc phải rồi nói tự nhiên 1–2 câu — AI sẽ dùng câu này làm kim chỉ nam xếp ưu tiên việc mỗi ngày.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Step 5 (Sandbox Preview Summary)

    private var sandboxPreviewSummaryStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundColor(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mô phỏng thành công — dữ liệu thật của bạn vẫn nguyên vẹn 100%!")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Text("Với người dùng mới cài đặt, GODA Chat sẽ tự tạo hồ sơ Trí nhớ AI ban đầu như sau:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(12)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 8) {
                Text("Lời chào cá nhân hóa:")
                    .font(.caption.bold()).foregroundColor(.secondary)
                Text("Chào buổi sáng, \(vm.previewGreeting.isEmpty ? "Bạn" : vm.previewGreeting)")
                    .font(.title3.bold()).foregroundColor(GodaTheme.navy)

                Divider()

                Text("Tóm tắt vai trò & ngữ cảnh AI khởi tạo:")
                    .font(.caption.bold()).foregroundColor(.secondary)
                Text(vm.previewRoleSummary.isEmpty ? "(Chưa mô tả vai trò)" : vm.previewRoleSummary)
                    .font(.system(size: 12.5))

                Divider()

                Text("Các quy tắc ưu tiên & lọc nhiễu tự động sinh ra (\(vm.previewRules.count)):")
                    .font(.caption.bold()).foregroundColor(.secondary)
                ForEach(vm.previewRules) { r in
                    HStack(spacing: 6) {
                        Text(r.kind.rawValue)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(GodaTheme.royalBlue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(hex: "#EFF6FF"), in: Capsule())
                        Text(r.text)
                            .font(.system(size: 12))
                    }
                }
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: - Helpers

    private func voiceButton(fieldTag: String, existing: String, onUpdate: @escaping (String) -> Void) -> some View {
        let activeHere = voice.isListening && vm.previewVoiceField == fieldTag
        return Button {
            vm.previewVoiceField = fieldTag
            voice.toggle(existingText: existing, isMeetingRecording: app.meetingRecorder.isRecording, onUpdate: onUpdate)
        } label: {
            Label(activeHere ? "Dừng nói" : "Nói", systemImage: activeHere ? "stop.circle.fill" : "mic.fill")
                .font(.caption2.bold())
        }
        .buttonStyle(.borderedProminent)
        .tint(activeHere ? .red : GodaTheme.goldBronze)
        .controlSize(.small)
        .help("Nhập nhanh bằng giọng nói tiếng Việt")
    }

    private func completeSurvey() {
        let submission = vm.makeSubmission()
        if isSandboxPreview {
            var sandboxMem = WorkMemoryProfile()
            let res = UserProfileSurveyEngine.applyOnboardingSurvey(submission, to: &sandboxMem)
            vm.previewGreeting = res.fullGreetingName
            vm.previewRoleSummary = res.roleSummary
            vm.previewRules = sandboxMem.learnedRules
            withAnimation(.easeInOut(duration: 0.18)) { vm.step = 4 }
            return
        }

        // Persist real settings & Keychain API keys
        app.config.userHonorific = submission.honorific.trimmingCharacters(in: .whitespacesAndNewlines)
        app.config.userDisplayName = submission.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        app.config.aiSettings.preferredMode = vm.preferredAIMode
        if !vm.groqKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = KeychainStore.save(vm.groqKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: .groqAPIKey)
        }
        if !vm.geminiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = KeychainStore.save(vm.geminiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: .geminiAPIKey)
        }
        if !vm.openAIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = KeychainStore.save(vm.openAIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: .openAIAPIKey)
        }
        if !vm.claudeKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = KeychainStore.save(vm.claudeKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: .anthropicAPIKey)
        }
        app.config.hasCompletedOnboarding = true
        app.saveConfig()

        // Seed WorkMemoryProfile cleanly
        var mem = DatabaseStore.shared.loadWorkMemory()
        let res = UserProfileSurveyEngine.applyOnboardingSurvey(submission, to: &mem)
        if !res.fullGreetingName.isEmpty {
            WorkIntelligenceEngine.personalizeMemory(&mem, userGreetingName: res.fullGreetingName)
        }
        DatabaseStore.shared.saveWorkMemory(mem)
        app.showToast("Đã thiết lập hồ sơ trợ lý AI (\(res.addedRulesCount) quy tắc mới)!")
        dismiss()
    }
}
