import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class MeetingsViewModel: ObservableObject {
    @Published var meetings: [MeetingRecord] = []
    @Published var selectedMeetingID: UUID?
    @Published var draft: MeetingRecord?
    @Published var activeTab: Int = 0 // 0 = Biên bản (Docs), 1 = Transcript gốc, 2 = Ghi âm / Audio
    @Published var sttMode: MeetingSTTMode = .appleSpeechLocal
    @Published var whisperModelPath: String = ""
    @Published var isGenerating: Bool = false
    @Published var deleteCandidate: MeetingRecord?
    @Published var showSendPicker: Bool = false

    func reload() {
        meetings = DatabaseStore.shared.fetchMeetings()
        if let sid = selectedMeetingID, let found = meetings.first(where: { $0.id == sid }) {
            draft = found
        } else if let first = meetings.first {
            selectedMeetingID = first.id
            draft = first
        } else {
            draft = nil
        }
    }

    func createNew() {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM HH:mm"
        let m = MeetingRecord(title: "Cuộc họp \(fmt.string(from: Date()))")
        DatabaseStore.shared.saveMeeting(m)
        selectedMeetingID = m.id
        reload()
    }

    func saveDraft() {
        guard var d = draft else { return }
        d.updatedAt = Date()
        draft = d
        DatabaseStore.shared.saveMeeting(d)
        if let idx = meetings.firstIndex(where: { $0.id == d.id }) {
            meetings[idx] = d
        } else {
            meetings.insert(d, at: 0)
        }
    }

    func confirmDelete(_ m: MeetingRecord) {
        DatabaseStore.shared.deleteMeeting(id: m.id)
        if selectedMeetingID == m.id { selectedMeetingID = nil }
        deleteCandidate = nil
        reload()
    }
}

struct MeetingsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm = MeetingsViewModel()
    @StateObject private var recorder = MeetingRecorder()

    var body: some View {
        HStack(spacing: 0) {
            // Left list of saved meetings
            VStack(spacing: 0) {
                HStack {
                    Label("GODA MiT", systemImage: "waveform.and.mic")
                        .font(.headline)
                        .foregroundColor(Color(hex: "#0F766E"))
                    Spacer()
                    Button {
                        vm.createNew()
                    } label: {
                        Label("Mới", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1D4ED8"))
                    .controlSize(.small)
                }
                .padding(12)

                Divider()

                ScrollView {
                    LazyVStack(spacing: 6) {
                        if vm.meetings.isEmpty {
                            Text("Chưa có biên bản cuộc họp nào.\nBấm \"+ Mới\" để ghi âm hoặc dán transcript.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(20)
                        } else {
                            ForEach(vm.meetings) { m in
                                HStack(spacing: 6) {
                                    Button {
                                        vm.selectedMeetingID = m.id
                                        vm.draft = m
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(m.title)
                                                .font(.system(size: 12.5, weight: vm.selectedMeetingID == m.id ? .semibold : .medium))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            HStack(spacing: 6) {
                                                Text(shortDate(m.meetingDate))
                                                Text("• \(m.template.rawValue)")
                                                Image(systemName: m.allowCloudAI ? "cloud" : "lock.fill")
                                                    .foregroundColor(m.allowCloudAI ? .orange : .green)
                                            }
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        vm.deleteCandidate = m
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                            .padding(5)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Xóa biên bản này")
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    vm.selectedMeetingID == m.id ? Color(hex: "#1D4ED8").opacity(0.12) : Color.secondary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                            }
                        }
                    }
                    .padding(10)
                }
            }
            .frame(width: 265)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45))

            Divider()

            // Right workspace: Metadata + Record/Transcript/Docs Editor + Export/Send
            if vm.draft != nil {
                meetingWorkspace
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "waveform.and.doc")
                        .font(.system(size: 46))
                        .foregroundColor(Color(hex: "#1D4ED8").opacity(0.75))
                    Text("GODA MiT — AI Ghi biên bản cuộc họp")
                        .font(.title3.bold())
                    Text("Ghi âm trực tiếp hoặc tải file âm thanh, chép lời tiếng Việt Local (macOS Speech / Whisper CLI) hoặc Cloud, sinh biên bản bằng GODA AI, sửa như Docs, xuất file .docx chuẩn và gửi thẳng qua Zalo / FPT Chat / Outlook.")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: 460)
                    Button("+ Tạo cuộc họp đầu tiên") {
                        vm.createNew()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1D4ED8"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { vm.reload() }
        .alert("Xóa biên bản cuộc họp?", isPresented: Binding(
            get: { vm.deleteCandidate != nil },
            set: { if !$0 { vm.deleteCandidate = nil } }
        )) {
            Button("Hủy", role: .cancel) { vm.deleteCandidate = nil }
            Button("Xóa", role: .destructive) {
                if let c = vm.deleteCandidate {
                    let name = c.title
                    vm.confirmDelete(c)
                    app.showToast("Đã xóa biên bản \"\(name)\"")
                }
            }
        } message: {
            Text("Biên bản \"\(vm.deleteCandidate?.title ?? "")\" sẽ bị xóa khỏi máy.")
        }
    }

    private var meetingWorkspace: some View {
        VStack(spacing: 0) {
            // Top bar: Title + Actions
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    TextField("Tiêu đề cuộc họp", text: binding(\.title))
                        .font(.title3.bold())
                        .textFieldStyle(.plain)
                    Spacer()

                    // Quick privacy switch
                    Toggle(isOn: binding(\.allowCloudAI)) {
                        Label(vm.draft?.allowCloudAI == true ? "Cloud OK" : "Chỉ Local", systemImage: vm.draft?.allowCloudAI == true ? "cloud" : "lock.fill")
                            .font(.caption.bold())
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .onChange(of: vm.draft?.allowCloudAI) { _, _ in vm.saveDraft() }

                    // Generate AI minutes button
                    Button {
                        Task { await runGenerateMinutes() }
                    } label: {
                        HStack(spacing: 5) {
                            if vm.isGenerating {
                                ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(vm.isGenerating ? "Đang viết biên bản…" : "AI Viết biên bản")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1D4ED8"))
                    .controlSize(.small)
                    .disabled(vm.isGenerating)
                }

                // Compact metadata row + explicit AI Engine selector for GODA MiT
                HStack(spacing: 10) {
                    Picker("", selection: binding(\.template)) {
                        ForEach(MeetingTemplate.allCases) { t in Text(t.rawValue).tag(t) }
                    }
                    .labelsHidden()
                    .frame(width: 155)
                    .controlSize(.small)

                    TextField("Địa điểm / Kênh", text: binding(\.location))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                        .controlSize(.small)

                    TextField("Người tham dự (vd: Anh A, Chị Hạnh…)", text: binding(\.attendees))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }

                // Explicit AI & STT engine configuration bar right inside GODA MiT
                HStack(spacing: 8) {
                    Image(systemName: vm.draft?.aiMode.isCloud == true ? "cloud.fill" : "desktopcomputer")
                        .font(.caption)
                        .foregroundColor(vm.draft?.aiMode.isCloud == true ? .orange : .green)
                    Text("AI viết biên bản:")
                        .font(.caption.bold())
                    Picker("", selection: binding(\.aiMode)) {
                        ForEach(AIProviderMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 205)
                    .controlSize(.small)
                    .onChange(of: vm.draft?.aiMode) { _, newMode in
                        if let mode = newMode, mode.isCloud, vm.draft?.allowCloudAI == false {
                            vm.draft?.allowCloudAI = true
                            app.showToast("Đã bật Cloud OK cho cuộc họp này (\(mode.rawValue))")
                        }
                        vm.saveDraft()
                    }

                    if let mode = vm.draft?.aiMode, mode.isCloud {
                        let hasKey: Bool = {
                            switch mode {
                            case .gemini: return !KeychainStore.load(.geminiAPIKey).isEmpty
                            case .groq: return !KeychainStore.load(.groqAPIKey).isEmpty
                            case .anthropic: return !KeychainStore.load(.anthropicAPIKey).isEmpty
                            case .openAICompat: return !KeychainStore.load(.openAIAPIKey).isEmpty
                            default: return true
                            }
                        }()
                        if !hasKey {
                            Button("Nhập API key…") {
                                app.activeScreen = .settings
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)
                            .tint(.orange)
                            .controlSize(.mini)
                        } else {
                            Text("Đã có key (Keychain)")
                                .font(.caption2)
                                .foregroundColor(.green)
                        }
                    } else if vm.draft?.aiMode == .ollama {
                        Text("Model: \(app.config.aiSettings.ollamaModel)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    Spacer()
                    Button("Cài đặt AI") {
                        app.activeScreen = .settings
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                    .foregroundColor(Color(hex: "#1D4ED8"))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                // Tabs + Copy / Export / Send toolbar
                HStack(spacing: 8) {
                    Picker("", selection: $vm.activeTab) {
                        Text("Biên bản (Sửa như Docs)").tag(0)
                        Text("Transcript gốc").tag(1)
                        Text("Ghi âm & Audio").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 390)

                    Spacer()

                    Button("Copy Transcript") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(vm.draft?.transcript ?? "", forType: .string)
                        app.showToast("Đã copy transcript cuộc họp")
                    }
                    .controlSize(.small)

                    Button("Copy Biên bản") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(vm.draft?.minutesMarkdown ?? "", forType: .string)
                        app.showToast("Đã copy biên bản cuộc họp")
                    }
                    .controlSize(.small)

                    Menu("Xuất file") {
                        Button("Tải về Word (.docx đã định dạng)…") { exportDocx() }
                        Button("Tải về Web (.html đã định dạng)…") { exportHTML() }
                        Button("Tải về Markdown (.md)…") { exportMarkdown() }
                    }
                    .controlSize(.small)

                    Button {
                        vm.showSendPicker = true
                    } label: {
                        Label("Gửi nhanh…", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#0F766E"))
                    .controlSize(.small)
                    .popover(isPresented: $vm.showSendPicker) {
                        sendToAccountPopover
                    }
                }
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.35))

            Divider()

            // Tab Body
            switch vm.activeTab {
            case 0:
                docsEditorTab
            case 1:
                transcriptTab
            default:
                audioRecorderTab
            }
        }
    }

    // MARK: - Tab 0: Docs-style Editor
    private var docsEditorTab: some View {
        VStack(spacing: 0) {
            // Simple Docs Formatting Toolbar
            HStack(spacing: 6) {
                fmtButton("H2") { appendSnippet("\n## Tiêu đề mục\n") }
                fmtButton("B") { appendSnippet("**chữ đậm**") }
                fmtButton("I") { appendSnippet("_chữ nghiêng_") }
                fmtButton("• List") { appendSnippet("\n- Nội dung") }
                fmtButton("☐ Việc") { appendSnippet("\n- [ ] Đầu việc — **Phụ trách:** ") }
                fmtButton("—") { appendSnippet("\n---\n") }
                Spacer()
                if let eng = vm.draft?.engineUsed, !eng.isEmpty {
                    Text("Engine: \(eng)").font(.caption2).foregroundColor(.secondary)
                }
                Button("Lưu") {
                    vm.saveDraft()
                    app.showToast("Đã lưu biên bản trong app")
                }
                .controlSize(.mini)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.5))

            Divider()

            TextEditor(text: binding(\.minutesMarkdown))
                .font(.system(size: 13.5, design: .default))
                .padding(14)
                .onChange(of: vm.draft?.minutesMarkdown) { _, _ in
                    vm.saveDraft()
                }
        }
    }

    // MARK: - Tab 1: Raw Transcript
    private var transcriptTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Transcript gốc (có thể dán trực tiếp từ Zoom/Meet/Teams hoặc chỉnh sửa trước khi bấm AI Viết biên bản)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(vm.draft?.transcript.count ?? 0) ký tự")
                    .font(.caption2).foregroundColor(.secondary)
            }
            TextEditor(text: binding(\.transcript))
                .font(.system(size: 13))
                .padding(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                .onChange(of: vm.draft?.transcript) { _, _ in
                    vm.saveDraft()
                }
        }
        .padding(14)
    }

    // MARK: - Tab 2: Recorder & File Import
    private var audioRecorderTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Ghi âm trực tiếp từ Micro") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Button {
                                if recorder.isRecording {
                                    let res = recorder.stopRecording()
                                    vm.draft?.audioFilePath = res.audioURL?.path
                                    vm.draft?.durationSeconds = res.duration
                                    if !res.liveText.isEmpty {
                                        let existing = vm.draft?.transcript ?? ""
                                        vm.draft?.transcript = existing.isEmpty ? res.liveText : (existing + "\n" + res.liveText)
                                    }
                                    vm.saveDraft()
                                    app.showToast("Đã dừng ghi âm & lưu transcript")
                                } else {
                                    recorder.startRecording(enableLiveSpeech: true)
                                }
                            } label: {
                                Label(recorder.isRecording ? "Dừng ghi âm" : "Bắt đầu ghi âm", systemImage: recorder.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                                    .font(.headline)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(recorder.isRecording ? .red : Color(hex: "#1D4ED8"))

                            Text(recorder.formatDuration(recorder.elapsedSeconds))
                                .font(.system(size: 20, weight: .bold, design: .monospaced))
                                .foregroundColor(recorder.isRecording ? .red : .primary)

                            Spacer()
                        }

                        Text(recorder.statusText)
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if recorder.isRecording && !recorder.liveTranscript.isEmpty {
                            Text(recorder.liveTranscript)
                                .font(.callout)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(8)
                }

                GroupBox("Chép lời từ file ghi âm (STT)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Engine nhận dạng giọng nói", selection: $vm.sttMode) {
                            ForEach(MeetingSTTMode.allCases) { m in Text(m.rawValue).tag(m) }
                        }

                        if vm.sttMode == .whisperLocal {
                            HStack {
                                TextField("Đường dẫn model ggml-*.bin", text: $vm.whisperModelPath)
                                    .textFieldStyle(.roundedBorder)
                                Button("Chọn file…") {
                                    let panel = NSOpenPanel()
                                    panel.allowedContentTypes = [.data]
                                    panel.begin { resp in
                                        if resp == .OK, let u = panel.url { vm.whisperModelPath = u.path }
                                    }
                                }
                                .controlSize(.small)
                            }
                            Text("Máy bạn đã có sẵn `/opt/homebrew/bin/whisper-cli` và `ffmpeg` — chỉ cần chọn model `ggml-base.bin` hoặc `ggml-small.bin`.")
                                .font(.caption2).foregroundColor(.secondary)
                        }

                        HStack {
                            Button("Nhập file audio/video & chép lời…") {
                                importAndTranscribeAudio()
                            }
                            .disabled(recorder.isTranscribing)

                            if let path = vm.draft?.audioFilePath, FileManager.default.fileExists(atPath: path) {
                                Button("Chép lời lại file vừa ghi") {
                                    Task { await runTranscribe(url: URL(fileURLWithPath: path)) }
                                }
                                .disabled(recorder.isTranscribing)
                            }

                            if recorder.isTranscribing {
                                ProgressView().scaleEffect(0.7)
                            }
                        }
                    }
                    .padding(8)
                }
            }
            .padding(16)
        }
    }

    private var sendToAccountPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Gửi nhanh biên bản qua app đã login").font(.headline)
            Text("Chọn tài khoản — GODA Chat sẽ tự copy & chèn biên bản vào khung soạn tin/email.")
                .font(.caption).foregroundColor(.secondary)
            Divider()
            ForEach(app.config.accounts) { acc in
                Button {
                    let text = vm.draft?.minutesMarkdown ?? ""
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    app.selectAccount(acc.id)
                    app.pool.session(for: acc).insertQuickReply(text)
                    vm.showSendPicker = false
                    app.showToast("Đã copy & chèn biên bản vào \(acc.name) — kiểm tra rồi bấm Gửi!")
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(Color(hex: acc.colorHex)).frame(width: 12, height: 12)
                        Text(acc.name).font(.system(size: 13))
                        Spacer()
                        Image(systemName: "arrow.right.circle").foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    // MARK: - Helpers
    private func fmtButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.bordered)
            .controlSize(.mini)
    }

    private func appendSnippet(_ s: String) {
        vm.draft?.minutesMarkdown.append(s)
        vm.saveDraft()
    }

    private func binding<T>(_ keyPath: WritableKeyPath<MeetingRecord, T>) -> Binding<T> {
        Binding(
            get: { vm.draft![keyPath: keyPath] },
            set: { vm.draft?[keyPath: keyPath] = $0 }
        )
    }

    private func runGenerateMinutes() async {
        guard var d = vm.draft else { return }
        guard !d.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            app.showToast("Chưa có transcript — hãy ghi âm hoặc dán nội dung họp trước")
            return
        }
        vm.isGenerating = true
        defer { vm.isGenerating = false }
        let res = await AIEngine.generateMeetingMinutes(meeting: d, settings: app.config.aiSettings)
        d.minutesMarkdown = res.markdown
        d.actionItems = res.actionItems
        d.engineUsed = res.engineUsed
        d.updatedAt = Date()
        vm.draft = d
        vm.saveDraft()
        vm.activeTab = 0
        app.showToast("Đã soạn biên bản xong (\(res.engineUsed))")
    }

    private func importAndTranscribeAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Audio, .wav, .mp3]
        panel.allowsMultipleSelection = false
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            vm.draft?.audioFilePath = url.path
            vm.saveDraft()
            Task { await runTranscribe(url: url) }
        }
    }

    private func runTranscribe(url: URL) async {
        if let text = await recorder.transcribeFile(
            url: url,
            mode: vm.sttMode,
            whisperModelPath: vm.whisperModelPath,
            allowCloud: vm.draft?.allowCloudAI ?? false
        ) {
            vm.draft?.transcript = text
            vm.saveDraft()
            vm.activeTab = 1
            app.showToast("Đã chép lời xong — bấm 'AI Viết biên bản' để tổng hợp")
        } else {
            app.showToast(recorder.statusText)
        }
    }

    private func safeFileName(_ ext: String) -> String {
        let raw = (vm.draft?.title ?? "bien-ban-hop")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(raw).\(ext)"
    }

    private func exportDocx() {
        guard let d = vm.draft else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFileName("docx")
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try DocxExporter.exportDOCX(meeting: d, bodyMarkdown: d.minutesMarkdown, to: url)
                app.showToast("Đã xuất file Word (.docx): \(url.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                app.showToast("Lỗi xuất .docx: \(error.localizedDescription)")
            }
        }
    }

    private func exportHTML() {
        guard let d = vm.draft else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFileName("html")
        panel.allowedContentTypes = [.html]
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            try? DocxExporter.exportHTML(meeting: d, bodyMarkdown: d.minutesMarkdown, to: url)
            app.showToast("Đã xuất file HTML: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func exportMarkdown() {
        guard let d = vm.draft else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFileName("md")
        panel.allowedContentTypes = [.plainText]
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            try? d.minutesMarkdown.write(to: url, atomically: true, encoding: .utf8)
            app.showToast("Đã xuất file Markdown: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm"
        return f.string(from: d)
    }
}
