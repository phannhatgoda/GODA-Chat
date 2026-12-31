import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
final class DocsWebEditorBridge {
    weak var webView: WKWebView?

    func execFormat(_ cmd: String, value: String? = nil) {
        guard let webView else { return }
        let escapedCmd = cmd.replacingOccurrences(of: "'", with: "\\'")
        let jsArg: String
        if let v = value {
            let ev = v.replacingOccurrences(of: "'", with: "\\'")
            jsArg = "'\(ev)'"
        } else {
            jsArg = "null"
        }
        webView.evaluateJavaScript("window.godaDocsEditor && window.godaDocsEditor.execFormat('\(escapedCmd)', \(jsArg));", completionHandler: nil)
    }

    func flushLatest() async -> (title: String, markdown: String)? {
        guard let webView else { return nil }
        return await withCheckedContinuation { cont in
            webView.evaluateJavaScript("window.godaDocsEditor ? window.godaDocsEditor.flushNow() : null;") { result, _ in
                if let dict = result as? [String: Any],
                   let md = dict["markdown"] as? String {
                    let title = (dict["title"] as? String) ?? ""
                    cont.resume(returning: (title, md))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }
}

final class MeetingsViewModel: ObservableObject {
    enum DocsDisplayMode: String, CaseIterable, Identifiable {
        case docs = "Soạn trên Docs"
        case markdown = "Mã Markdown"
        var id: String { rawValue }
    }

    @Published var meetings: [MeetingRecord] = []
    @Published var selectedMeetingID: UUID?
    @Published var recordingMeetingID: UUID?
    @Published var lastSegmentsMeetingID: UUID?
    @Published var draft: MeetingRecord?
    @Published var activeTab: Int = 0 // 0 = Ghi âm & Audio (FIRST!), 1 = Transcript gốc, 2 = Biên bản (Docs)
    @Published var docsMode: DocsDisplayMode = .docs
    @Published var sttMode: MeetingSTTMode = .appleSpeechLocal
    @Published var whisperModelPath: String = ""
    @Published var isGenerating: Bool = false
    @Published var generatingMeetingID: UUID? = nil
    @Published var generationStartedAt: Date? = nil
    @Published var freshlyGeneratedMeetingID: UUID? = nil
    @Published var showRevisionsPopover: Bool = false
    @Published var showMinutesChat: Bool = false
    @Published var minutesChatByMeeting: [UUID: [AIEngine.MinutesChatTurn]] = [:]
    @Published var minutesChatInput: String = ""
    @Published var isRefiningMinutes: Bool = false
    @Published var docsReloadToken: UUID = UUID()
    @Published var isExportingPDF: Bool = false
    @MainActor let docsBridge = DocsWebEditorBridge()
    @Published var deleteCandidate: MeetingRecord?
    @Published var showSendPicker: Bool = false
    @Published var transcriptFilter: String = ""
    @Published var editingSegmentKey: String? = nil
    @Published var editingSegmentText: String = ""
    @Published var editingSegmentSpeaker: String = ""
    @Published var showCorrectionsPopover: Bool = false
    @Published var newCorrectionWrong: String = ""
    @Published var newCorrectionRight: String = ""
    @Published var showSpeakerRenamePopover: Bool = false
    @Published var speakerRenameDraft: [String: String] = [:]
    @Published var syncAttendeesOnRename: Bool = true
    @Published var syncMinutesOnRename: Bool = false
    @Published var isSuggestingSpeakers: Bool = false
    @Published var speakerSuggestions: [String: AIEngine.SpeakerNameSuggestion] = [:]
    @Published var speakerSuggestStatus: String = ""
    @Published var showMetaAndAIConfig: Bool = false
    @Published var showHybridNotes: Bool = true
    @Published var showAttachmentsBar: Bool = true
    @Published var isDropTargeted: Bool = false
    @Published var isImportingAttachment: Bool = false
    @Published var showAddLinkPopover: Bool = false
    @Published var linkURLInput: String = ""
    @Published var previewAttachment: MeetingAttachment? = nil
    @Published var showStoragePopover: Bool = false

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

    func createNew(titlePrefix: String? = nil, defaultAIMode: AIProviderMode = .localFirst) {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd/MM HH:mm"
        let baseTitle = titlePrefix.map { "\($0) — \(fmt.string(from: Date()))" } ?? "Cuộc họp \(fmt.string(from: Date()))"
        let m = MeetingRecord(title: baseTitle, aiMode: defaultAIMode, allowCloudAI: defaultAIMode.isCloud)
        DatabaseStore.shared.saveMeeting(m)
        selectedMeetingID = m.id
        activeTab = 0 // Always land on Ghi âm & Audio first!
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

    func updateMeeting(id: UUID, mutate: (inout MeetingRecord) -> Void) -> MeetingRecord? {
        if var d = draft, d.id == id {
            mutate(&d)
            d.updatedAt = Date()
            draft = d
            DatabaseStore.shared.saveMeeting(d)
            if let idx = meetings.firstIndex(where: { $0.id == id }) {
                meetings[idx] = d
            } else {
                meetings.insert(d, at: 0)
            }
            return d
        }
        let all = DatabaseStore.shared.fetchMeetings()
        guard var target = all.first(where: { $0.id == id }) else { return nil }
        mutate(&target)
        target.updatedAt = Date()
        DatabaseStore.shared.saveMeeting(target)
        if let idx = meetings.firstIndex(where: { $0.id == id }) {
            meetings[idx] = target
        }
        return target
    }

    @discardableResult
    func confirmDelete(_ m: MeetingRecord) -> (deletedAudioFiles: Int, freedBytes: Int64) {
        let audioRes = MeetingAudioStorage.deleteAudioFiles(for: m)
        MeetingAttachmentManager.deleteAllFiles(for: m.id)
        DatabaseStore.shared.deleteMeeting(id: m.id)
        if selectedMeetingID == m.id { selectedMeetingID = nil }
        if recordingMeetingID == m.id { recordingMeetingID = nil }
        deleteCandidate = nil
        reload()
        return (audioRes.deletedFiles, audioRes.freedBytes)
    }
}

struct MeetingsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm = MeetingsViewModel()
    @StateObject private var audioPlayer = MeetingAudioPlayer()
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        HStack(spacing: 0) {
            // Left list of saved meetings (Refined Executive Sidebar)
            let mitScale = CGFloat(min(1.30, max(0.88, app.config.mitFontScale)))
            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Label("GODA MiT", systemImage: "waveform.and.mic")
                            .font(.system(size: round(15 * mitScale), weight: .bold))
                            .foregroundColor(GodaTheme.navy)
                        Text("Trợ lý cuộc họp AI")
                            .font(.system(size: round(10.5 * mitScale)))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button {
                        app.openMeetingsScheduleTab = false
                        vm.createNew(defaultAIMode: app.config.aiSettings.godaMitDefaultAIMode)
                    } label: {
                        Label("Mới", systemImage: "plus")
                            .font(.system(size: round(11.5 * mitScale), weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.goldBronze)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

                // Clean Segmented Switcher: Biên bản vs Lịch họp
                HStack(spacing: 3) {
                    Button {
                        app.openMeetingsScheduleTab = false
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.text.fill").font(.system(size: round(10.5 * mitScale)))
                            Text("Biên bản (\(vm.meetings.count))").font(.system(size: round(11.5 * mitScale), weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(!app.openMeetingsScheduleTab ? GodaTheme.navy : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundColor(!app.openMeetingsScheduleTab ? .white : .primary)
                    }
                    .buttonStyle(.plain)

                    let upCount = app.upcomingScheduledMeetingsCount
                    let hasConf = !app.scheduledConflictsMap.isEmpty
                    Button {
                        app.openMeetingsScheduleTab = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar.badge.clock").font(.system(size: round(10.5 * mitScale)))
                            Text("Lịch họp\(upCount > 0 ? " (\(upCount))" : "")").font(.system(size: round(11.5 * mitScale), weight: .semibold))
                            if hasConf {
                                Circle().fill(Color.red).frame(width: 6, height: 6)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(app.openMeetingsScheduleTab ? GodaTheme.royalBlue : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundColor(app.openMeetingsScheduleTab ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(3)
                .background(Color.secondary.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 12)
                .padding(.bottom, 12)

                Divider()

                ScrollView {
                    LazyVStack(spacing: 7) {
                        if vm.meetings.isEmpty {
                            Text("Chưa có biên bản cuộc họp nào.\nBấm \"+ Mới\" để ghi âm hoặc dán transcript.")
                                .font(.system(size: round(12 * mitScale)))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(20)
                        } else {
                            ForEach(vm.meetings) { m in
                                let isSelected = (!app.openMeetingsScheduleTab && vm.selectedMeetingID == m.id)
                                HStack(spacing: 6) {
                                    Button {
                                        app.openMeetingsScheduleTab = false
                                        vm.selectedMeetingID = m.id
                                        vm.draft = m
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
                                                if vm.recordingMeetingID == m.id && recorder.isRecording {
                                                    Circle().fill(Color.red).frame(width: 7, height: 7)
                                                }
                                                Text(m.title)
                                                    .font(.system(size: round(13 * mitScale), weight: isSelected ? .bold : .semibold))
                                                    .foregroundColor(isSelected ? GodaTheme.navy : .primary)
                                                    .lineLimit(2)
                                            }
                                            HStack(spacing: 6) {
                                                Text(shortDate(m.meetingDate))
                                                Text("• \(m.template.rawValue)")
                                                Image(systemName: m.allowCloudAI ? "cloud" : "lock.fill")
                                                    .foregroundColor(m.allowCloudAI ? .orange : .green)
                                            }
                                            .font(.system(size: round(10.5 * mitScale)))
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
                                            .font(.system(size: 11.5))
                                            .foregroundColor(.secondary.opacity(0.8))
                                            .padding(5)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Xóa biên bản này")
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    isSelected ? GodaTheme.goldTint : Color(NSColor.windowBackgroundColor).opacity(0.85),
                                    in: RoundedRectangle(cornerRadius: 11)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11)
                                        .stroke(isSelected ? GodaTheme.gold.opacity(0.65) : Color.secondary.opacity(0.12), lineWidth: isSelected ? 1.3 : 0.8)
                                )
                            }
                        }
                    }
                    .padding(12)
                }
            }
            .frame(width: CGFloat(app.config.mitSidebarWidth))
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45))

            VerticalDragDivider(
                value: $app.config.mitSidebarWidth,
                range: 210...390,
                resetValue: 260,
                onEnded: { app.saveConfig() }
            )

            if app.openMeetingsScheduleTab {
                MeetingScheduleView()
            } else if vm.draft != nil {
                meetingWorkspace
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "waveform.and.doc")
                        .font(.system(size: 46))
                        .foregroundColor(Color(hex: "#C9853E").opacity(0.78))
                    Text("GODA MiT — AI Ghi biên bản cuộc họp")
                        .font(.title3.bold())
                    Text("Ghi âm cuộc họp với transcript nhảy realtime, sinh biên bản bằng AI Local (Ollama/macOS Speech) hoặc Cloud API, sửa như Docs, xuất file .docx chuẩn và gửi nhanh qua Zalo / FPT Chat / Outlook.")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: 480)
                    Button("+ Tạo cuộc họp đầu tiên") {
                        vm.createNew(defaultAIMode: app.config.aiSettings.godaMitDefaultAIMode)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#C9853E"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            vm.reload()
            vm.sttMode = app.config.aiSettings.godaMitDefaultSTTMode
            vm.recordingMeetingID = app.activeRecordingMeetingID
            vm.lastSegmentsMeetingID = app.lastSegmentsMeetingID
            if let openID = app.pendingOpenMeetingID {
                app.pendingOpenMeetingID = nil
                if let found = vm.meetings.first(where: { $0.id == openID }) {
                    vm.selectedMeetingID = found.id
                    vm.draft = found
                }
            }
            if app.pendingToggleMeetingRecord {
                app.pendingToggleMeetingRecord = false
                toggleMeetingRecordingFromShortcut()
            }
            if let detected = app.pendingAutoStartMeetingLabel {
                app.pendingAutoStartMeetingLabel = nil
                if !recorder.isRecording {
                    vm.createNew(titlePrefix: detected, defaultAIMode: app.config.aiSettings.godaMitDefaultAIMode)
                    startMeetingRecording(fromCall: true)
                }
            }
        }
        .onChange(of: app.meetingsRevision) { _, _ in
            vm.recordingMeetingID = app.activeRecordingMeetingID
            vm.lastSegmentsMeetingID = app.lastSegmentsMeetingID
            vm.reload()
            vm.docsReloadToken = UUID()
        }
        .onChange(of: app.pendingOpenMeetingID) { _, newID in
            guard let openID = newID else { return }
            app.pendingOpenMeetingID = nil
            vm.reload()
            if let found = vm.meetings.first(where: { $0.id == openID }) {
                vm.selectedMeetingID = found.id
                vm.draft = found
                vm.docsReloadToken = UUID()
            }
        }
        .onChange(of: app.pendingToggleMeetingRecord) { _, shouldToggle in
            guard shouldToggle else { return }
            app.pendingToggleMeetingRecord = false
            toggleMeetingRecordingFromShortcut()
        }
        .onChange(of: app.pendingAutoStartMeetingLabel) { _, newValue in
            guard let detected = newValue, !detected.isEmpty else { return }
            app.pendingAutoStartMeetingLabel = nil
            if !recorder.isRecording {
                vm.createNew(titlePrefix: detected, defaultAIMode: app.config.aiSettings.godaMitDefaultAIMode)
                startMeetingRecording(fromCall: true)
            }
        }
        .onChange(of: recorder.isRecording) { _, recording in
            if recording {
                audioPlayer.stop()
                app.meetingDetector.dismissBanner()
            }
        }
        .onChange(of: vm.selectedMeetingID) { _, newID in
            if audioPlayer.loadedMeetingID != newID {
                audioPlayer.stop()
            }
            vm.docsReloadToken = UUID()
        }
        .onDisappear {
            audioPlayer.stop()
        }
        .alert("Xóa biên bản cuộc họp?", isPresented: Binding(
            get: { vm.deleteCandidate != nil },
            set: { if !$0 { vm.deleteCandidate = nil } }
        )) {
            Button("Hủy", role: .cancel) { vm.deleteCandidate = nil }
            Button("Xóa", role: .destructive) {
                if let c = vm.deleteCandidate {
                    let name = c.title
                    if audioPlayer.loadedMeetingID == c.id {
                        audioPlayer.stop()
                    }
                    if (vm.recordingMeetingID == c.id || app.activeRecordingMeetingID == c.id) && recorder.isRecording {
                        _ = recorder.stopRecording()
                        app.meetingDetector.notifyRecordingStopped()
                        MiniRecorderPanelController.shared.hide()
                        app.activeRecordingMeetingID = nil
                        vm.recordingMeetingID = nil
                    }
                    let audioRes = vm.confirmDelete(c)
                    if audioRes.deletedAudioFiles > 0 {
                        app.showToast("Đã xóa \"\(name)\" cùng \(audioRes.deletedAudioFiles) file ghi âm (\(MeetingAttachmentManager.formattedByteSize(audioRes.freedBytes)))")
                    } else {
                        app.showToast("Đã xóa biên bản \"\(name)\"")
                    }
                }
            }
        } message: {
            Text("Biên bản, file ghi âm (.wav) và tài liệu đính kèm của \"\(vm.deleteCandidate?.title ?? "")\" sẽ bị xóa hoàn toàn khỏi máy.")
        }
    }

    private var meetingWorkspace: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                // Compact primary toolbar (clean on 13-14" MacBook Air!)
                HStack(spacing: 8) {
                    TextField("Tiêu đề cuộc họp", text: binding(\.title))
                        .font(.title3.bold())
                        .textFieldStyle(.plain)
                        .lineLimit(1)
                    Spacer(minLength: 8)

                    Button {
                        vm.showStoragePopover.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "internaldrive")
                                .font(.caption2)
                                .foregroundColor(Color(hex: "#C9853E"))
                            Text("Lưu trữ")
                                .font(.caption2.bold())
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Cấu hình tự dọn file ghi âm (.wav) & tài liệu đính kèm")
                    .popover(isPresented: $vm.showStoragePopover) {
                        meetingStoragePopover
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            vm.showMetaAndAIConfig.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: vm.draft?.aiMode.isCloud == true ? "cloud.fill" : "desktopcomputer")
                                .font(.caption2)
                                .foregroundColor(vm.draft?.aiMode.isCloud == true ? .orange : .green)
                            Text(vm.showMetaAndAIConfig ? "Ẩn thông tin" : "Thông tin & AI")
                                .font(.caption2.bold())
                            Image(systemName: vm.showMetaAndAIConfig ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Toggle(isOn: binding(\.allowCloudAI)) {
                        Text(vm.draft?.allowCloudAI == true ? "Cloud OK" : "Local")
                            .font(.caption2.bold())
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .onChange(of: vm.draft?.allowCloudAI) { _, _ in vm.saveDraft() }

                    let isAutoWritingCurrent = (vm.draft?.id != nil && app.autoGeneratingMinutesMeetingID == vm.draft?.id)
                    let isWritingNow = vm.isGenerating || isAutoWritingCurrent
                    Button {
                        Task { await runGenerateMinutes() }
                    } label: {
                        HStack(spacing: 4) {
                            if isWritingNow {
                                ProgressView().scaleEffect(0.55).frame(width: 12, height: 12)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(isAutoWritingCurrent ? "Đang tự viết…" : (vm.isGenerating ? "Đang viết…" : "AI Viết biên bản"))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1E40AF"))
                    .controlSize(.small)
                    .disabled(isWritingNow)

                    Button {
                        Task {
                            await syncPendingWysiwygEdits()
                            vm.showSendPicker = true
                        }
                    } label: {
                        Label("Gửi", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#C9853E"))
                    .controlSize(.small)
                    .popover(isPresented: $vm.showSendPicker) {
                        sendToAccountPopover
                    }

                    Menu {
                        Button("Copy Transcript") {
                            let txt = recorder.isRecording ? recorder.formattedTranscript() : (vm.draft?.transcript ?? "")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(txt, forType: .string)
                            app.showToast("Đã copy transcript cuộc họp")
                        }
                        Button("Copy Biên bản") {
                            Task {
                                await syncPendingWysiwygEdits()
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(vm.draft?.minutesMarkdown ?? "", forType: .string)
                                app.showToast("Đã copy biên bản cuộc họp")
                            }
                        }
                        Divider()
                        Button("Xuất Word (.docx đã định dạng)…") { Task { await exportDocx() } }
                        Button("Xuất PDF (.pdf chuẩn in ấn)…") { Task { await exportPDF() } }
                        Button("Xuất Web (.html đã định dạng)…") { Task { await exportHTML() } }
                        Button("Xuất Markdown (.md)…") { Task { await exportMarkdown() } }
                        Divider()
                        Button("Cài đặt AI & Từ điển tên riêng…") { app.activeScreen = .settings }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16))
                            .foregroundColor(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 24)
                    .help("Copy, xuất file & cài đặt")
                }

                // Collapsible metadata & AI configuration strip
                if vm.showMetaAndAIConfig {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Picker("", selection: binding(\.template)) {
                                ForEach(MeetingTemplate.allCases) { t in Text(t.rawValue).tag(t) }
                            }
                            .labelsHidden()
                            .frame(width: 155)
                            .controlSize(.small)

                            TextField("Địa điểm / Kênh", text: binding(\.location))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 130)
                                .controlSize(.small)

                            TextField("Người tham dự (vd: Anh A, Chị Hạnh…)", text: binding(\.attendees))
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }

                        HStack(spacing: 8) {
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
                                Text(hasKey ? "Đã có key ✓" : "Chưa có key")
                                    .font(.caption2)
                                    .foregroundColor(hasKey ? .green : .orange)
                            } else if vm.draft?.aiMode == .ollama {
                                Text("Model: \(app.config.aiSettings.ollamaModel)")
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                }

                // Clean tab bar + desktop typography & layout controls
                HStack(spacing: 10) {
                    Picker("", selection: $vm.activeTab) {
                        Text("Ghi âm & Ghi chú").tag(0)
                        Text("Transcript gốc").tag(1)
                        Text("Biên bản (Docs)").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 390)

                    Spacer()

                    if !(vm.draft?.userNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Label("Có ghi chú tay", systemImage: "note.text")
                            .font(.caption2.bold())
                            .foregroundColor(Color(hex: "#8F5810"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(GodaTheme.goldTint, in: Capsule())
                    }

                    if vm.activeTab == 0 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                app.config.mitSwapRecorderSide.toggle()
                                app.saveConfig()
                            }
                        } label: {
                            Label("Đổi bên", systemImage: "arrow.left.arrow.right")
                                .font(.caption2.bold())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Đổi vị trí cột Ghi âm & cột Transcript (kéo vách ngăn giữa để co giãn độ rộng)")
                    }

                    // GODA MiT Desktop Font Size Stepper (A- | 100% | A+)
                    HStack(spacing: 2) {
                        Button {
                            app.config.mitFontScale = max(0.88, round((app.config.mitFontScale - 0.08) * 100) / 100)
                            app.saveConfig()
                        } label: {
                            Text("A-").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("Thu nhỏ cỡ chữ GODA MiT")

                        Button {
                            app.config.mitFontScale = 1.0
                            app.saveConfig()
                        } label: {
                            Text("\(Int(round(app.config.mitFontScale * 100)))%")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(GodaTheme.navy)
                                .frame(minWidth: 32)
                        }
                        .buttonStyle(.plain)
                        .help("Đưa cỡ chữ GODA MiT về 100%")

                        Button {
                            app.config.mitFontScale = min(1.30, round((app.config.mitFontScale + 0.08) * 100) / 100)
                            app.saveConfig()
                        } label: {
                            Text("A+").font(.system(size: 10.5, weight: .bold)).frame(width: 22, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("Phóng to cỡ chữ GODA MiT (Transcript, Ghi chú & Biên bản Docs)")
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.18)))

                    Text("⌘⇧R: Ghi/Dừng")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.35))

            Divider()

            switch vm.activeTab {
            case 0:
                audioRecorderAndRealtimeTab
            case 1:
                transcriptTab
            default:
                docsEditorTab
            }
        }
        .overlay {
            if vm.isDropTargeted {
                ZStack {
                    Color(hex: "#1E40AF").opacity(0.08)
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundColor(Color(hex: "#1E40AF"))
                        Text("Thả Slide, Docs, PDF, Sheet, Ảnh hoặc Link vào đây")
                            .font(.headline)
                            .foregroundColor(GodaTheme.navy)
                        Text("AI sẽ đọc nội dung & đối chiếu với transcript khi viết biên bản (tự dọn sau \(app.config.meetingAttachmentRetentionDays) ngày nếu không bấm Giữ lại)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                            .foregroundColor(Color(hex: "#C9853E"))
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $vm.isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .sheet(item: $vm.previewAttachment) { att in
            attachmentPreviewSheet(att)
        }
    }

    // MARK: - Tab 0 (FIRST): Big Tactile Recorder + Realtime Fireflies-style Transcript (Resizable & Swappable!)
    private var audioRecorderAndRealtimeTab: some View {
        HStack(spacing: 0) {
            if app.config.mitSwapRecorderSide {
                liveTranscriptColumn
                VerticalDragDivider(
                    value: $app.config.mitRecorderPanelWidth,
                    range: 290...520,
                    resetValue: 360,
                    onEnded: { app.saveConfig() }
                )
                recorderControlColumn
            } else {
                recorderControlColumn
                VerticalDragDivider(
                    value: $app.config.mitRecorderPanelWidth,
                    range: 290...520,
                    resetValue: 360,
                    onEnded: { app.saveConfig() }
                )
                liveTranscriptColumn
            }
        }
    }

    private var recorderControlColumn: some View {
        // Recorder control column
        ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Hero Recorder Card
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            if recorder.isRecording {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 9, height: 9)
                                Text("ĐANG GHI ÂM")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.red)
                            } else {
                                Text("Ghi âm trực tiếp từ Micro")
                                    .font(.subheadline.bold())
                            }
                            Spacer()
                            Text(recorder.formatDuration(recorder.elapsedSeconds))
                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                .foregroundColor(recorder.isRecording ? .red : .primary)
                        }

                        // Big, gorgeous, effortless-to-click button!
                        Button {
                            if recorder.isRecording {
                                stopAndSaveActiveRecording()
                            } else {
                                startMeetingRecording()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(Color.white.opacity(0.24))
                                        .frame(width: 34, height: 34)
                                    Image(systemName: recorder.isRecording ? "stop.fill" : "mic.fill")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.white)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(recorder.isRecording ? "Đang ghi âm cuộc họp" : "Ghi âm cuộc họp")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.white)
                                    Text(recorder.isRecording ? "Bấm để dừng & lưu bản ghi" : "Tự chép lời tiếng Việt realtime")
                                        .font(.system(size: 11))
                                        .foregroundColor(.white.opacity(0.85))
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                            .background(
                                LinearGradient(
                                    colors: recorder.isRecording
                                        ? [Color(hex: "#DC2626"), Color(hex: "#EF4444")]
                                        : [Color(hex: "#1E40AF"), Color(hex: "#C9853E")],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .shadow(color: (recorder.isRecording ? Color.red : Color(hex: "#1E40AF")).opacity(0.28), radius: 8, y: 3)
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        // Simple live waveform level bar
                        HStack(spacing: 3) {
                            ForEach(0..<22, id: \.self) { i in
                                let threshold = Float(i) / 22.0
                                let active = recorder.isRecording && recorder.audioLevel >= threshold * 0.85
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(active ? (i > 16 ? Color.red : Color(hex: "#C9853E")) : Color.secondary.opacity(0.18))
                                    .frame(height: active ? CGFloat(8 + (i % 4) * 5) : 5)
                                    .animation(.easeOut(duration: 0.14), value: recorder.audioLevel)
                            }
                        }
                        .frame(height: 24)

                        Text(recorder.statusText)
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if !recorder.speechStatusLine.isEmpty && (recorder.isRecording || recorder.speechStatusLine.contains("Lỗi")) {
                            Text(recorder.speechStatusLine)
                                .font(.caption2)
                                .foregroundColor(recorder.speechStatusLine.contains("Lỗi") ? .red : GodaTheme.royalBlue)
                        }

                        Divider()

                        // Audio Source Controls (fixes Bluetooth HFP dinosaur distortion!)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("Micro:")
                                    .font(.caption.bold())
                                    .foregroundColor(.secondary)
                                Picker("", selection: $recorder.selectedInputUID) {
                                    ForEach(recorder.availableInputs) { opt in
                                        Text(opt.isBluetooth ? "\(opt.name) (BT)" : opt.name)
                                            .tag(opt.id)
                                    }
                                }
                                .labelsHidden()
                                .controlSize(.small)
                                .disabled(recorder.isRecording)
                                Button {
                                    recorder.refreshInputDevices()
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .help("Làm mới danh sách Micro")
                                .disabled(recorder.isRecording)
                            }

                            Toggle("Tự tránh Micro Bluetooth (chuyển sang Mic MacBook)", isOn: $recorder.autoAvoidBluetoothMic)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .disabled(recorder.isRecording)
                                .help("Mặc định tắt để dùng chung Micro tai nghe Bluetooth (đi xa máy tính vẫn thu rõ giọng bạn). Bật nếu muốn ép dùng Micrô MacBook Air.")

                            Toggle("Thu cả tiếng người bên kia (System Audio)", isOn: $recorder.captureSystemAudio)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .disabled(recorder.isRecording)

                            Toggle("Tạm tắt thu loa khi BT HFP (chế độ dự phòng)", isOn: $recorder.protectBluetoothHFP)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .help("Mặc định tắt để thu đủ cả 2 phía cùng tai nghe Bluetooth (16kHz Mono). Chỉ bật nếu bạn gặp kẹt âm thanh Bluetooth trên macOS.")

                            Toggle("Chỉ thu âm thanh hệ thống (CoreAudio Tap — không quay màn hình)", isOn: $recorder.preferCoreAudioTap)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .disabled(recorder.isRecording)
                                .help("Mặc định bật (giống Fireflies): chỉ xin quyền 'Chỉ bản ghi âm thanh hệ thống', KHÔNG cần quyền Ghi màn hình và tách riêng tiếng ZaloCall/Zoom/Teams.")

                            Toggle("Tinh chỉnh trực tiếp 2 kênh bằng Groq (~15s/lần)", isOn: $recorder.liveGroqRefine)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .help("Tùy chọn: tự vá tinh chỉnh từng đoạn ~15 giây ngay trong lúc gọi (không bao giờ xóa chữ Apple Speech, tự tạm nghỉ khi gặp giới hạn Groq). Mặc định tắt để tiết kiệm hạn mức Groq cho bước chuẩn hóa 2 kênh sau khi dừng họp.")

                            Toggle("Tự chuẩn hóa 2 kênh sau khi dừng (Groq Whisper)", isOn: $recorder.autoRefineDualTrack)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .help("Ghi tách riêng file Mic & Loa, xong cuộc gọi tự ghép timestamp từng câu chính xác như Fireflies (cần bật Cloud OK & Groq key).")

                            Toggle("Tự dừng ghi khi kết thúc cuộc gọi (~8s)", isOn: $recorder.autoStopWhenCallEnds)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .help("Tự động dừng & lưu biên bản sau 8 giây khi bạn tắt cuộc gọi Zalo/Zoom/Teams/Meet (không ảnh hưởng họp trực tiếp).")

                            Toggle("Tự động viết biên bản bằng AI khi dừng họp", isOn: $app.config.aiSettings.godaMitAutoWriteMinutesOnStop)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .onChange(of: app.config.aiSettings.godaMitAutoWriteMinutesOnStop) { _, _ in app.saveConfig() }
                                .help("Ngay khi cuộc họp kết thúc (hoặc bấm dừng ghi), AI sẽ tự tinh chỉnh transcript và soạn xong biên bản mà không cần bấm nút.")

                            Toggle("Hiện thanh ghi âm nổi trên cùng (Floating Bar)", isOn: $recorder.showFloatingMiniBar)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.mini)

                            if !recorder.activeSystemAudioEngine.isEmpty && recorder.isRecording {
                                Text("Nguồn Loa: \(recorder.activeSystemAudioEngine)")
                                    .font(.caption2)
                                    .foregroundColor(GodaTheme.royalBlue)
                            }

                            // Accessibility Active Speaker + Consent snippet (inspired by Fireflies!)
                            HStack(spacing: 6) {
                                let axOK = ActiveSpeakerReader.shared.hasAccessibilityPermission
                                Button {
                                    if axOK {
                                        ActiveSpeakerReader.shared.sampleNow()
                                        app.showToast(ActiveSpeakerReader.shared.currentRemoteSpeaker.map { "Người đang nói: \($0)" } ?? "Chưa thấy tên người nói trong cửa sổ họp")
                                    } else {
                                        ActiveSpeakerReader.shared.requestAccessibilityPermission()
                                    }
                                } label: {
                                    Label(axOK ? "Đọc tên người nói (AX ✓)" : "Cấp quyền AX đọc tên", systemImage: axOK ? "person.text.rectangle.fill" : "person.badge.shield.checkmark")
                                        .font(.caption2)
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)

                                Button {
                                    let msg = "Xin chào mọi người, cuộc họp này đang được ghi âm & tóm tắt bằng GODA MiT để lưu biên bản công việc nhé."
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(msg, forType: .string)
                                    app.showToast("Đã copy câu thông báo ghi âm lịch sự")
                                } label: {
                                    Label("Copy thông báo", systemImage: "hand.raised.fill")
                                        .font(.caption2)
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)

                                Button {
                                    if MiniRecorderPanelController.shared.isVisible {
                                        MiniRecorderPanelController.shared.hide()
                                    } else {
                                        showMiniBar()
                                    }
                                } label: {
                                    Label("Thanh nổi", systemImage: "pip")
                                        .font(.caption2)
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)
                            }

                            // Quick Rename Speakers
                            HStack(spacing: 6) {
                                TextField("Tên bạn", text: $recorder.mySpeakerName)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.mini)
                                TextField("Tên đối tác", text: $recorder.remoteSpeakerName)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.mini)
                                Button("Áp dụng") {
                                    recorder.applySpeakerNames()
                                    if !recorder.segments.isEmpty {
                                        let targetID = vm.recordingMeetingID ?? vm.draft?.id
                                        if let targetID {
                                            _ = vm.updateMeeting(id: targetID) { rec in
                                                rec.transcript = recorder.formattedTranscript()
                                            }
                                        }
                                    }
                                    app.showToast("Đã cập nhật tên người nói")
                                }
                                .controlSize(.mini)
                            }

                            if let hfpMsg = recorder.bluetoothHFPBlockedNotice {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "headphones.circle.fill")
                                        .foregroundColor(.orange)
                                        .font(.callout)
                                    Text(hfpMsg)
                                        .font(.caption2)
                                        .foregroundColor(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(8)
                                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.45), lineWidth: 1))
                            }

                            if recorder.didAutoBypassBluetooth, let btName = recorder.systemDefaultBluetoothName {
                                HStack(spacing: 6) {
                                    Image(systemName: "shield.checkmark.fill")
                                        .foregroundColor(.green)
                                        .font(.caption)
                                    Text("Đã chuyển sang **\(recorder.activeMicLabel)** (tránh Micro BT **\(btName)**).")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                .padding(7)
                                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            } else if recorder.isSelectedInputBluetooth, let btName = recorder.systemDefaultBluetoothName {
                                HStack(spacing: 6) {
                                    Image(systemName: "headphones")
                                        .foregroundColor(GodaTheme.royalBlue)
                                        .font(.caption)
                                    Text("Dùng chung Micro tai nghe **\(btName)** (16 kHz HFP + tự hồi phục — đứng xa máy vẫn thu rõ cả 2 phía).")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                .padding(7)
                                .background(GodaTheme.royalBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            }

                            HStack(spacing: 6) {
                                Circle()
                                    .fill(app.meetingDetector.detectedLabel != nil ? Color.green : Color.secondary.opacity(0.45))
                                    .frame(width: 7, height: 7)
                                Text(app.meetingDetector.statusSummary)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Button("Dò ngay") {
                                    app.meetingDetector.checkNow()
                                }
                                .font(.caption2)
                                .controlSize(.mini)
                            }
                        }
                    }
                    .padding(16)
                    .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(recorder.isRecording ? Color.red.opacity(0.35) : Color.secondary.opacity(0.16)))

                    // Built-in Mixed Audio Player (listen directly to mixed / mic / speaker recording!)
                    if !recorder.isRecording,
                       let draft = vm.draft,
                       let audioPath = draft.audioFilePath,
                       FileManager.default.fileExists(atPath: audioPath) {
                        meetingAudioPlayerCard(meeting: draft, mainPath: audioPath)
                    }

                    // Import Audio & STT Card
                    GroupBox("Chép lời từ file ghi âm (STT)") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Engine STT", selection: $vm.sttMode) {
                                ForEach(MeetingSTTMode.allCases) { m in Text(m.rawValue).tag(m) }
                            }

                            if vm.sttMode == .deepgramDiarize {
                                let hasDG = !KeychainStore.load(.deepgramAPIKey).isEmpty
                                HStack(spacing: 6) {
                                    Image(systemName: hasDG ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                        .foregroundColor(hasDG ? .green : .orange)
                                    Text(hasDG
                                         ? "Deepgram \(app.config.aiSettings.deepgramModel) sẵn sàng — tách 2–10+ người (cả online & offline)."
                                         : "Chưa nhập Deepgram key (vào Cài đặt AI › Deepgram).")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    if !hasDG {
                                        Spacer()
                                        Button("Nhập key…") { app.activeScreen = .settings }
                                            .font(.caption2)
                                            .controlSize(.mini)
                                    }
                                }
                            } else if vm.sttMode == .geminiAudio {
                                let hasGem = !KeychainStore.load(.geminiAPIKey).isEmpty
                                Text(hasGem
                                     ? "Gemini \(app.config.aiSettings.geminiModel) sẵn sàng — tự tách người nói (<18MB audio)."
                                     : "Chưa nhập Gemini key (vào Cài đặt AI › Google Gemini).")
                                    .font(.caption2)
                                    .foregroundColor(hasGem ? .green : .orange)
                            }

                            if vm.sttMode == .whisperLocal {
                                HStack {
                                    TextField("Đường dẫn model ggml-*.bin", text: $vm.whisperModelPath)
                                        .textFieldStyle(.roundedBorder)
                                    Button("Chọn…") {
                                        let panel = NSOpenPanel()
                                        panel.allowedContentTypes = [.data]
                                        panel.begin { resp in
                                            if resp == .OK, let u = panel.url { vm.whisperModelPath = u.path }
                                        }
                                    }
                                    .controlSize(.small)
                                }
                                Text("Máy có sẵn `/opt/homebrew/bin/whisper-cli` và `ffmpeg`.")
                                    .font(.caption2).foregroundColor(.secondary)
                            }

                            HStack {
                                Button("Nhập file audio/video & chép lời…") {
                                    importAndTranscribeAudio()
                                }
                                .disabled(recorder.isTranscribing)

                                if let path = vm.draft?.audioFilePath, FileManager.default.fileExists(atPath: path) {
                                    let audioURL = URL(fileURLWithPath: path)
                                    if let pair = MeetingRecorder.dualTrackURLs(for: audioURL) {
                                        let isOffline = MeetingRecorder.isSilentAudioTrack(url: pair.sys)
                                        Button(isOffline ? "Tách người nói (Offline)" : "Chép 2 kênh (Groq)") {
                                            Task { await runDualTrackRefine(url: audioURL) }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(isOffline ? Color(hex: "#C9853E") : GodaTheme.royalBlue)
                                        .controlSize(.small)
                                        .disabled(recorder.isTranscribing)
                                    }
                                    if !KeychainStore.load(.deepgramAPIKey).isEmpty {
                                        Button("Tách đa người nói") {
                                            Task { await runMultiSpeakerRefine(url: audioURL) }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Color(hex: "#C9853E"))
                                        .controlSize(.small)
                                        .disabled(recorder.isTranscribing)
                                    }
                                    Button("Chép lại file vừa ghi") {
                                        Task { await runTranscribe(url: audioURL) }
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

                    // Quick AI filter legend (inspired by Fireflies UI)
                    GroupBox("Gợi ý lọc nhanh trong Transcript") {
                        HStack(spacing: 6) {
                            filterChip("Tất cả", value: "", tint: .secondary)
                            filterChip("Việc cần làm", value: "cần", tint: Color(hex: "#1E40AF"))
                            filterChip("Câu hỏi", value: "?", tint: .orange)
                            filterChip("Chốt / Quyết định", value: "chốt", tint: Color(hex: "#C9853E"))
                        }
                        .padding(6)
                    }
                }
                .padding(16)
            }
            .frame(width: CGFloat(app.config.mitRecorderPanelWidth))
            .background(Color(NSColor.controlBackgroundColor).opacity(0.4))
    }

    private var liveTranscriptColumn: some View {
            // Realtime Speaker Transcript Feed (inspired by Fireflies screenshot!)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("Transcript trực tiếp", systemImage: "text.bubble.fill")
                        .font(.subheadline.bold())
                        .foregroundColor(Color(hex: "#C9853E"))
                    if recorder.isRecording {
                        Text("• LIVE")
                            .font(.caption.bold())
                            .foregroundColor(.red)
                    }
                    Spacer()
                    let detectedSpeakers = currentDetectedSpeakers()
                    if !detectedSpeakers.isEmpty {
                        Button {
                            prepareSpeakerRenamePopover(detectedSpeakers)
                        } label: {
                            Label("Gán tên (\(detectedSpeakers.count))", systemImage: "person.2.badge.gearshape")
                                .font(.caption2.bold())
                        }
                        .buttonStyle(.bordered)
                        .tint(Color(hex: "#C9853E"))
                        .controlSize(.small)
                        .popover(isPresented: $vm.showSpeakerRenamePopover) {
                            speakerRenamePopover(detectedSpeakers)
                        }
                    }
                    Button {
                        vm.showCorrectionsPopover.toggle()
                    } label: {
                        let cCount = app.config.aiSettings.transcriptCorrections.count
                        Label(cCount > 0 ? "Đã học (\(cCount))" : "Từ điển sửa", systemImage: "text.badge.checkmark")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .tint(Color(hex: "#1E40AF"))
                    .controlSize(.small)
                    .popover(isPresented: $vm.showCorrectionsPopover) {
                        correctionsLogPopover
                    }
                    .help("Bấm trực tiếp vào bất kỳ dòng chữ nào bên dưới để sửa — app tự lưu nhật ký Trước → Sau và suy luận sửa cho biên bản!")
                    TextField("Tìm trong transcript…", text: $vm.transcriptFilter)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(NSColor.windowBackgroundColor))

                Divider()

                // Granola-style Hybrid Notes: jot rough bullets while listening, AI prioritizes them in minutes!
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            vm.showHybridNotes.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "note.text")
                                .font(.caption.bold())
                                .foregroundColor(Color(hex: "#C9853E"))
                            Text("Ghi chú tay nhanh (AI sẽ ưu tiên ý này khi viết biên bản)")
                                .font(.caption.bold())
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: vm.showHybridNotes ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if vm.showHybridNotes {
                        TextEditor(text: binding(\.userNotes))
                            .font(.system(size: 12.5))
                            .frame(height: 76)
                            .padding(4)
                            .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(GodaTheme.gold.opacity(0.45), lineWidth: 1))
                            .onChange(of: vm.draft?.userNotes) { _, _ in
                                vm.saveDraft()
                            }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(GodaTheme.goldTint.opacity(0.55))

                Divider()

                // Meeting Context Attachments Strip (Slides, Docs, PDF, Sheet, Image OCR, Web/Google Links)
                meetingAttachmentsBar

                Divider()

                let displaySegments = buildDisplaySegments()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if displaySegments.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "waveform")
                                        .font(.system(size: 32))
                                        .foregroundColor(.secondary.opacity(0.5))
                                    Text(recorder.isRecording
                                         ? "Đang lắng nghe… hãy nói để chữ hiện ra ngay tại đây!"
                                         : "Bấm \"Ghi âm cuộc họp\" bên trái để xem chữ nhảy theo thời gian thực.")
                                        .font(.callout)
                                        .foregroundColor(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.top, 70)
                            } else {
                                ForEach(Array(displaySegments.enumerated()), id: \.element.id) { idx, seg in
                                    transcriptBubbleCard(seg, index: idx)
                                        .id(seg.id)
                                }
                            }
                        }
                        .padding(16)
                    }
                    .onChange(of: recorder.segments.count) { _, _ in
                        if let last = recorder.segments.last {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(Color(NSColor.windowBackgroundColor))
    }

    private func segmentEditKey(for seg: TranscriptSegment, index: Int) -> String {
        "\(index)|\(seg.timestampText)|\(seg.speaker)"
    }

    private func transcriptBubbleCard(_ seg: TranscriptSegment, index: Int) -> some View {
        let isRemote = (seg.speaker != "Bạn" && seg.speaker != recorder.mySpeakerName)
        let speakerAccent = isRemote ? Color(hex: "#C9853E") : Color(hex: "#1E40AF")
        let key = segmentEditKey(for: seg, index: index)
        let isEditing = (vm.editingSegmentKey == key)

        return HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(seg.isLive ? speakerAccent.opacity(0.22) : speakerAccent.opacity(0.14))
                .frame(width: 30, height: 30)
                .overlay(
                    Image(systemName: isRemote ? "person.wave.2.fill" : "person.fill")
                        .font(.system(size: 13))
                        .foregroundColor(speakerAccent)
                )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if isEditing {
                        TextField("Người nói", text: $vm.editingSegmentSpeaker)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.bold())
                            .frame(width: 150)
                    } else {
                        Text(seg.speaker)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(speakerAccent)
                    }
                    Text(seg.timestampText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                    if seg.isLive {
                        Text("đang nói…")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(isRemote ? Color(hex: "#C9853E") : .red)
                    }
                    Spacer()
                    if !isEditing && !seg.isLive {
                        Button {
                            vm.editingSegmentKey = key
                            vm.editingSegmentSpeaker = seg.speaker
                            vm.editingSegmentText = seg.text
                        } label: {
                            Label("Sửa", systemImage: "pencil")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Bấm để sửa lỗi chính tả / tên riêng — app sẽ tự lưu quy luật sửa & áp dụng khi viết biên bản")
                    }
                }

                if isEditing {
                    TextEditor(text: $vm.editingSegmentText)
                        .font(.system(size: 13))
                        .frame(minHeight: 54, maxHeight: 110)
                        .padding(4)
                        .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(hex: "#1E40AF").opacity(0.6), lineWidth: 1.2))

                    HStack(spacing: 8) {
                        Button {
                            commitTranscriptBubbleEdit(original: seg, index: index)
                        } label: {
                            Label("Lưu & Dạy AI", systemImage: "checkmark.circle.fill")
                                .font(.caption2.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: "#1E40AF"))
                        .controlSize(.small)

                        Button("Hủy") {
                            vm.editingSegmentKey = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Text("Tự học từ Trước → Sau để sửa cả các chỗ tương tự")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(seg.text)
                        .font(.system(size: round(13.0 * CGFloat(app.config.mitFontScale) * 10) / 10))
                        .foregroundColor(.primary.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(seg.isLive ? 8 : 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !seg.isLive else { return }
                            vm.editingSegmentKey = key
                            vm.editingSegmentSpeaker = seg.speaker
                            vm.editingSegmentText = seg.text
                        }
                        .background(
                            seg.isLive
                                ? (isRemote ? GodaTheme.goldTint : Color(hex: "#EFF6FF"))
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            isEditing
                ? Color(hex: "#EFF6FF").opacity(0.55)
                : (seg.isLive ? Color(NSColor.windowBackgroundColor) : Color(NSColor.controlBackgroundColor).opacity(0.55)),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    isEditing ? Color(hex: "#1E40AF").opacity(0.65) : (seg.isLive ? speakerAccent.opacity(0.45) : Color.secondary.opacity(0.12)),
                    lineWidth: (isEditing || seg.isLive) ? 1.5 : 1
                )
        )
        .shadow(color: seg.isLive ? .black.opacity(0.06) : .clear, radius: 6, y: 2)
    }

    private func commitTranscriptBubbleEdit(original: TranscriptSegment, index: Int) {
        let newText = vm.editingSegmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSpeaker = vm.editingSegmentSpeaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? original.speaker
            : vm.editingSegmentSpeaker.trimmingCharacters(in: .whitespacesAndNewlines)
        vm.editingSegmentKey = nil
        guard !newText.isEmpty else { return }

        // 1) Extract & persist learned `(wrong -> right)` word/phrase pairs!
        var learnedPairs = AIEngine.extractTranscriptCorrections(before: original.text, after: newText)
        if newSpeaker != original.speaker && original.speaker != "Bạn" && original.speaker != "Người bên kia" && !original.speaker.hasPrefix("Speaker") {
            learnedPairs.append((original.speaker, newSpeaker))
        }
        var appliedExtra = 0
        if !learnedPairs.isEmpty {
            app.config.aiSettings.transcriptCorrections = AIEngine.mergeTranscriptCorrections(
                learnedPairs,
                into: app.config.aiSettings.transcriptCorrections
            )
            app.saveConfig()
        }

        // 2) Update live segments (when viewing active or just-recorded segments)
        let isViewingLiveOrOwned = !recorder.segments.isEmpty && (
            (recorder.isRecording && vm.recordingMeetingID == vm.draft?.id)
            || (!recorder.isRecording && vm.lastSegmentsMeetingID == vm.draft?.id)
        )
        let newEntries = learnedPairs.map { TranscriptCorrectionEntry(wrongText: $0.wrong, rightText: $0.right) }

        if isViewingLiveOrOwned {
            if let liveIdx = recorder.segments.firstIndex(where: { $0.id == original.id }) {
                let cur = recorder.segments[liveIdx]
                recorder.segments[liveIdx] = TranscriptSegment(
                    id: cur.id,
                    speaker: newSpeaker,
                    timestampText: cur.timestampText,
                    text: newText,
                    isLive: cur.isLive
                )
            }
            // Auto-propagate newly learned corrections to other segments in this meeting!
            if !newEntries.isEmpty {
                for i in recorder.segments.indices where recorder.segments[i].id != original.id && !recorder.segments[i].isLive {
                    let res = AIEngine.applyLearnedCorrections(to: recorder.segments[i].text, entries: newEntries)
                    if res.appliedCount > 0 {
                        appliedExtra += res.appliedCount
                        let s = recorder.segments[i]
                        recorder.segments[i] = TranscriptSegment(id: s.id, speaker: s.speaker, timestampText: s.timestampText, text: res.text, isLive: false)
                    }
                }
            }
            let updatedFormatted = recorder.formattedTranscript()
            recorder.liveTranscript = updatedFormatted
            if var d = vm.draft {
                d.transcript = updatedFormatted
                vm.draft = d
                vm.saveDraft()
            }
        } else if var d = vm.draft {
            // Update the matching line inside saved `d.transcript`
            var lines = d.transcript.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let replacementLine = "[\(original.timestampText)] \(newSpeaker): \(newText)"
            if let exactIdx = lines.firstIndex(where: { $0.contains(original.text) && ($0.hasPrefix("[\(original.timestampText)]") || original.timestampText.isEmpty) }) {
                lines[exactIdx] = replacementLine
            } else if index < lines.count {
                lines[index] = replacementLine
            }
            var joined = lines.joined(separator: "\n")
            if !newEntries.isEmpty {
                let res = AIEngine.applyLearnedCorrections(to: joined, entries: newEntries)
                joined = res.text
                appliedExtra = res.appliedCount
            }
            d.transcript = joined
            vm.draft = d
            vm.saveDraft()
        }

        if let first = learnedPairs.first {
            let extraHint = appliedExtra > 0 ? " (tự sửa thêm \(appliedExtra) chỗ trong cuộc họp)" : ""
            app.showToast("Đã sửa & học: \"\(first.wrong)\" → \"\(first.right)\"\(extraHint)")
        } else {
            app.showToast("Đã lưu đoạn transcript vừa sửa")
        }
    }

    private var correctionsLogPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Nhật ký học sửa từ (ASR)", systemImage: "text.badge.checkmark")
                    .font(.headline)
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                if !app.config.aiSettings.transcriptCorrections.isEmpty {
                    Button("Áp dụng cho họp này") {
                        applyAllLearnedCorrectionsToCurrentMeeting()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            Text("Mỗi lần bạn bấm vào dòng transcript để sửa chữ, app tự lưu cặp Trước → Sau để tự sửa các chỗ giống nhau và dạy AI suy luận đúng tên riêng/thuật ngữ khi viết biên bản.")
                .font(.caption2)
                .foregroundColor(.secondary)

            HStack(spacing: 6) {
                TextField("Từ nghe nhầm (vd: Vị Thanh)", text: $vm.newCorrectionWrong)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Image(systemName: "arrow.right").font(.caption2).foregroundColor(.secondary)
                TextField("Từ đúng (vd: Chị Thanh)", text: $vm.newCorrectionRight)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("Thêm") {
                    let w = vm.newCorrectionWrong.trimmingCharacters(in: .whitespacesAndNewlines)
                    let r = vm.newCorrectionRight.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard w.count >= 2, r.count >= 2, w.lowercased() != r.lowercased() else { return }
                    app.config.aiSettings.transcriptCorrections = AIEngine.mergeTranscriptCorrections(
                        [(w, r)],
                        into: app.config.aiSettings.transcriptCorrections
                    )
                    app.saveConfig()
                    vm.newCorrectionWrong = ""
                    vm.newCorrectionRight = ""
                    app.showToast("Đã thêm quy luật: \"\(w)\" → \"\(r)\"")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
                .controlSize(.small)
            }

            Divider()

            if app.config.aiSettings.transcriptCorrections.isEmpty {
                Text("Chưa có từ nào trong nhật ký. Hãy bấm trực tiếp vào bất kỳ dòng transcript nào để sửa hoặc thêm ở trên.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(app.config.aiSettings.transcriptCorrections) { entry in
                            HStack(spacing: 6) {
                                Text(entry.wrongText)
                                    .font(.caption)
                                    .strikethrough()
                                    .foregroundColor(.secondary)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9))
                                    .foregroundColor(Color(hex: "#C9853E"))
                                Text(entry.rightText)
                                    .font(.caption.bold())
                                    .foregroundColor(GodaTheme.navy)
                                Spacer()
                                Text("×\(entry.count)")
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                                Button {
                                    app.config.aiSettings.transcriptCorrections.removeAll { $0.id == entry.id }
                                    app.saveConfig()
                                } label: {
                                    Image(systemName: "trash").font(.caption2).foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
        .padding(14)
        .frame(width: 440)
    }

    private func applyAllLearnedCorrectionsToCurrentMeeting() {
        let entries = app.config.aiSettings.transcriptCorrections
        guard !entries.isEmpty else { return }
        var total = 0
        let isViewingLiveOrOwned = !recorder.segments.isEmpty && (
            (recorder.isRecording && vm.recordingMeetingID == vm.draft?.id)
            || (!recorder.isRecording && vm.lastSegmentsMeetingID == vm.draft?.id)
        )
        if isViewingLiveOrOwned {
            for i in recorder.segments.indices where !recorder.segments[i].isLive {
                let res = AIEngine.applyLearnedCorrections(to: recorder.segments[i].text, entries: entries)
                if res.appliedCount > 0 {
                    total += res.appliedCount
                    let s = recorder.segments[i]
                    recorder.segments[i] = TranscriptSegment(id: s.id, speaker: s.speaker, timestampText: s.timestampText, text: res.text, isLive: false)
                }
            }
            let updated = recorder.formattedTranscript()
            recorder.liveTranscript = updated
            if var d = vm.draft {
                d.transcript = updated
                vm.draft = d
                vm.saveDraft()
            }
        } else if var d = vm.draft {
            let res = AIEngine.applyLearnedCorrections(to: d.transcript, entries: entries)
            total = res.appliedCount
            if total > 0 {
                d.transcript = res.text
                vm.draft = d
                vm.saveDraft()
            }
        }
        app.showToast(total > 0 ? "Đã tự động sửa \(total) chỗ trong transcript cuộc họp này!" : "Transcript hiện không còn từ nào khớp nhật ký lỗi")
    }

    private func filterChip(_ title: String, value: String, tint: Color) -> some View {
        let selected = vm.transcriptFilter == value
        return Button {
            vm.transcriptFilter = value
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(selected ? .white : tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(selected ? tint : tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func buildDisplaySegments() -> [TranscriptSegment] {
        let base: [TranscriptSegment]
        let isViewingLiveOrOwnedSegments = !recorder.segments.isEmpty && (
            (recorder.isRecording && vm.recordingMeetingID == vm.draft?.id)
            || (!recorder.isRecording && vm.lastSegmentsMeetingID == vm.draft?.id)
        )
        if isViewingLiveOrOwnedSegments {
            base = recorder.segments
        } else {
            let saved = (vm.draft?.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !saved.isEmpty else { return [] }
            let lines = saved.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            base = lines.enumerated().map { idx, line in
                // Parse `[MM:SS] Speaker: Text` when present
                if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                    let ts = String(line[line.index(after: line.startIndex)..<close])
                    let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                    if let colon = rest.firstIndex(of: ":") {
                        return TranscriptSegment(
                            id: UUID(),
                            speaker: String(rest[..<colon]).trimmingCharacters(in: .whitespaces),
                            timestampText: ts,
                            text: String(rest[rest.index(after: colon)...]).trimmingCharacters(in: .whitespaces),
                            isLive: false
                        )
                    }
                    return TranscriptSegment(id: UUID(), speaker: "Speaker 1", timestampText: ts, text: rest, isLive: false)
                }
                return TranscriptSegment(
                    id: UUID(),
                    speaker: "Speaker \((idx % 2) + 1)",
                    timestampText: String(format: "%02d:%02d", (idx * 25) / 60, (idx * 25) % 60),
                    text: line,
                    isLive: false
                )
            }
        }
        let q = vm.transcriptFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.text.lowercased().contains(q) || $0.speaker.lowercased().contains(q) }
    }

    // MARK: - Tab 1: Raw Transcript Editor
    private var transcriptTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Transcript gốc (có thể dán trực tiếp từ Zoom/Meet/Teams hoặc sửa lại trước khi bấm AI Viết biên bản)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(vm.draft?.transcript.count ?? 0) ký tự")
                    .font(.caption2).foregroundColor(.secondary)
            }
            TextEditor(text: binding(\.transcript))
                .font(.system(size: round(13.0 * CGFloat(app.config.mitFontScale) * 10) / 10))
                .padding(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                .onChange(of: vm.draft?.transcript) { _, _ in
                    vm.saveDraft()
                }
        }
        .padding(14)
    }

    // MARK: - Tab 2: Rich Executive Docs WYSIWYG Editor & Version History
    private var docsEditorTab: some View {
        let currentMeeting = vm.draft ?? MeetingRecord(title: "Biên bản cuộc họp")
        let mdBody = currentMeeting.minutesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGeneratingThis = (vm.isGenerating && (vm.generatingMeetingID == nil || vm.generatingMeetingID == currentMeeting.id))
            || (app.autoGeneratingMinutesMeetingID == currentMeeting.id)
        let isFresh = (vm.freshlyGeneratedMeetingID == currentMeeting.id)
        let verNum = currentMeeting.effectiveMinutesVersion
        let updatedStamp = currentMeeting.minutesUpdatedAt ?? (mdBody.isEmpty ? nil : currentMeeting.updatedAt)

        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                // Mode Switcher: Soạn trên Docs (default WYSIWYG) | Mã Markdown
                HStack(spacing: 2) {
                    ForEach(MeetingsViewModel.DocsDisplayMode.allCases) { mode in
                        let selected = vm.docsMode == mode
                        Button {
                            guard vm.docsMode != mode else { return }
                            Task {
                                if vm.docsMode == .docs {
                                    await syncPendingWysiwygEdits()
                                }
                                await MainActor.run {
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        vm.docsMode = mode
                                        if mode == .docs {
                                            vm.docsReloadToken = UUID()
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode == .docs ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                                    .font(.caption2)
                                Text(mode.rawValue)
                                    .font(.caption2.bold())
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(selected ? Color(hex: "#1E40AF") : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundColor(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                // Direct WYSIWYG formatting toolbar (works right on the formatted Docs sheet!)
                if !isGeneratingThis && !mdBody.isEmpty {
                    Divider().frame(height: 16)
                    if vm.docsMode == .docs {
                        fmtButton("B") { vm.docsBridge.execFormat("bold") }
                            .help("In đậm đoạn chữ đang bôi đen (⌘B)")
                        fmtButton("I") { vm.docsBridge.execFormat("italic") }
                            .help("In nghiêng đoạn chữ đang bôi đen (⌘I)")
                        fmtButton("H2") { vm.docsBridge.execFormat("formatBlock", value: "h2") }
                            .help("Chuyển dòng hiện tại thành Tiêu đề mục lớn")
                        fmtButton("H3") { vm.docsBridge.execFormat("formatBlock", value: "h3") }
                            .help("Chuyển dòng hiện tại thành Tiểu mục")
                        fmtButton("•") { vm.docsBridge.execFormat("insertUnorderedList") }
                            .help("Tạo danh sách gạch đầu dòng")
                        fmtButton("+ Dòng") { vm.docsBridge.execFormat("addTableRow") }
                            .help("Thêm một dòng mới vào bảng Kế hoạch hành động")
                        fmtButton("↶") { vm.docsBridge.execFormat("undo") }
                            .help("Hoàn tác (⌘Z)")
                    } else {
                        fmtButton("H2") { appendSnippet("\n## Tiêu đề mục\n") }
                        fmtButton("B") { appendSnippet("**chữ đậm**") }
                        fmtButton("I") { appendSnippet("_chữ nghiêng_") }
                        fmtButton("• List") { appendSnippet("\n- Nội dung") }
                        fmtButton("Bảng") { appendSnippet("\n| STT | Hạng mục | Phụ trách | Thời hạn | Mức độ |\n| --- | --- | --- | --- | --- |\n| 1 |  |  |  | Trung bình |\n") }
                    }
                }

                Spacer()

                // Live Version + Last-Written Timestamp Pill (click to inspect/restore older versions!)
                if !isGeneratingThis, let ts = updatedStamp, verNum > 0 {
                    Button {
                        vm.showRevisionsPopover = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isFresh ? "sparkles" : "clock.arrow.circlepath")
                                .font(.system(size: 10, weight: .bold))
                            Text(isFresh ? "Mới tạo • v\(verNum) • \(shortTimeDate(ts))" : "Bản v\(verNum) • \(shortTimeDate(ts))")
                                .font(.system(size: 10.5, weight: .semibold))
                            if !currentMeeting.minutesRevisions.isEmpty {
                                Text("(\(currentMeeting.minutesRevisions.count) cũ)")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .opacity(0.8)
                            }
                        }
                        .foregroundColor(isFresh ? Color(hex: "#0F766E") : Color(hex: "#8F5810"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            isFresh ? Color.green.opacity(0.14) : GodaTheme.goldTint,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(isFresh ? Color.green.opacity(0.35) : Color(hex: "#C9853E").opacity(0.28), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Xem lịch sử các phiên bản biên bản cũ / mới theo thời gian viết")
                    .popover(isPresented: $vm.showRevisionsPopover) {
                        minutesRevisionsPopover(currentMeeting)
                    }
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        vm.showMinutesChat.toggle()
                    }
                } label: {
                    Label(vm.showMinutesChat ? "Đóng Chat AI" : "Chat sửa biên bản", systemImage: "bubble.left.and.text.bubble.right.fill")
                        .font(.caption2.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.showMinutesChat ? Color(hex: "#0F766E") : Color(hex: "#1E40AF"))
                .controlSize(.small)
                .disabled(isGeneratingThis || mdBody.isEmpty)
                .help("Trò chuyện với AI để chỉnh sửa/bổ sung đúng các điểm bạn muốn vào biên bản hiện tại mà không cần viết lại toàn bộ")

                Button {
                    Task { await exportDocx() }
                } label: {
                    Label("Tải .docx", systemImage: "doc.fill")
                        .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .tint(Color(hex: "#1E40AF"))
                .controlSize(.small)
                .disabled(isGeneratingThis || mdBody.isEmpty)

                Button {
                    Task { await exportPDF() }
                } label: {
                    HStack(spacing: 4) {
                        if vm.isExportingPDF {
                            ProgressView().scaleEffect(0.5).frame(width: 11, height: 11)
                        } else {
                            Image(systemName: "doc.text.fill")
                        }
                        Text(vm.isExportingPDF ? "Đang tạo PDF…" : "Tải .pdf")
                    }
                    .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .tint(Color(hex: "#C9853E"))
                .controlSize(.small)
                .disabled(isGeneratingThis || vm.isExportingPDF || mdBody.isEmpty)

                Button {
                    Task {
                        await syncPendingWysiwygEdits()
                        vm.showSendPicker = true
                    }
                } label: {
                    Label("Gửi Mail / Chat", systemImage: "paperplane.fill")
                        .font(.caption2.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#132248"))
                .controlSize(.small)
                .disabled(isGeneratingThis || mdBody.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.6))

            Divider()

            if isGeneratingThis {
                // Close/hide old minutes cleanly while AI is writing the new version!
                generatingMinutesStateView(existingVersion: verNum)
            } else if mdBody.isEmpty && vm.docsMode == .docs {
                VStack(spacing: 12) {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 40))
                        .foregroundColor(Color(hex: "#1E40AF").opacity(0.45))
                    Text("Chưa có biên bản cho cuộc họp này")
                        .font(.headline)
                        .foregroundColor(GodaTheme.navy)
                    Text("Bấm \"AI Viết biên bản\" ở góc trên phải để AI tạo biên bản định dạng chuẩn Ban Điều Hành — sau đó bấm trực tiếp vào bất kỳ đoạn chữ hay ô bảng nào để chỉnh sửa ngay.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    Button("Tạo khung biên bản trống để tự soạn") {
                        var starter = currentMeeting
                        let fmt = DateFormatter()
                        fmt.dateFormat = "dd/MM/yyyy HH:mm"
                        starter.minutesMarkdown = """
                        # BIÊN BẢN CUỘC HỌP: \(starter.title)

                        ## I. Thông tin chung
                        - **Thời gian:** \(fmt.string(from: starter.meetingDate))
                        - **Địa điểm / Kênh:** \(starter.location)
                        - **Thành phần tham dự:** \(starter.attendees.isEmpty ? "Cần bổ sung" : starter.attendees)

                        ## II. Tóm tắt điều hành
                        Nhập tóm tắt nhanh nội dung cuộc họp tại đây.

                        ## III. Nội dung thảo luận
                        - **Hạng mục 1:** Chi tiết trao đổi…

                        ## V. Kế hoạch hành động (Action Items)
                        | STT | Hạng mục công việc | Người / Đơn vị phụ trách | Thời hạn | Mức độ |
                        | --- | --- | --- | --- | --- |
                        | 1 | Nhập đầu việc… | Phụ trách | Cần thống nhất | Trung bình |
                        """
                        starter.minutesVersion = max(1, starter.minutesVersion)
                        starter.minutesUpdatedAt = Date()
                        vm.draft = starter
                        vm.saveDraft()
                        vm.docsReloadToken = UUID()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(hex: "#F3F4F6"))
            } else {
                HStack(spacing: 0) {
                    Group {
                        switch vm.docsMode {
                        case .docs:
                            MinutesDocsPreviewWebView(
                                html: DocxExporter.buildStyledHTML(
                                    meeting: currentMeeting,
                                    bodyMarkdown: currentMeeting.minutesMarkdown,
                                    forInAppPreview: true,
                                    interactiveEditor: true
                                ),
                                reloadToken: vm.docsReloadToken,
                                zoomScale: app.config.mitFontScale,
                                bridge: vm.docsBridge,
                                onDirectEdit: { newTitle, newMarkdown in
                                    applyDirectDocsEdit(title: newTitle, markdown: newMarkdown)
                                }
                            )
                        case .markdown:
                            TextEditor(text: binding(\.minutesMarkdown))
                                .font(.system(size: round(13.5 * CGFloat(app.config.mitFontScale) * 10) / 10, design: .monospaced))
                                .padding(14)
                                .onChange(of: vm.draft?.minutesMarkdown) { _, _ in
                                    vm.draft?.minutesUpdatedAt = Date()
                                    vm.saveDraft()
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if vm.showMinutesChat {
                        Divider()
                        minutesChatRefinerPanel(currentMeeting)
                            .frame(width: 360)
                            .frame(maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private func minutesChatRefinerPanel(_ meeting: MeetingRecord) -> some View {
        let turns = vm.minutesChatByMeeting[meeting.id] ?? []
        let quickEdits = [
            "Súc tích gọn hơn 30% nhưng giữ đủ số liệu",
            "Rà lại tên riêng & con số khớp transcript",
            "Bổ sung cột phụ trách & hạn rõ cho Action Items",
            "Chuyển giọng văn trang trọng hơn để gửi Ban Giám đốc"
        ]
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(hex: "#1E40AF"))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Chat sửa biên bản với AI")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                    Text("Chỉ chỉnh đúng chỗ bạn nêu • bản cũ tự lưu lịch sử")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                Spacer()
                if !turns.isEmpty {
                    Button {
                        vm.minutesChatByMeeting[meeting.id] = []
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Xóa lịch sử chat chỉnh sửa này (không ảnh hưởng biên bản)")
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.showMinutesChat = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.75))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if turns.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Nêu ngắn gọn chỗ cần sửa hoặc bổ sung — AI sẽ đối chiếu thêm từ transcript và cập nhật thẳng vào bản Docs bên trái:")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("Ví dụ: \"Đổi tên chị Dung thành Chị Thùy Dung (FTC)\", \"Thêm đầu việc cho Anh Huy gửi báo giá pin trước 05/01\", \"Sửa thù lao giảng viên thành 2 triệu/buổi sáng\"…")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color(hex: "#475569"))
                                    .padding(9)
                                    .background(Color(hex: "#F8FAFC"), in: RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15)))

                                Text("Gợi ý sửa nhanh:")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(.secondary)
                                    .padding(.top, 2)

                                ForEach(quickEdits, id: \.self) { chip in
                                    Button {
                                        Task { await sendMinutesChatEdit(customPrompt: chip) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "wand.and.stars")
                                                .font(.system(size: 10))
                                                .foregroundColor(Color(hex: "#1E40AF"))
                                            Text(chip)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(GodaTheme.navy)
                                                .multilineTextAlignment(.leading)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6)
                                        .background(Color(hex: "#EFF6FF"), in: RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(hex: "#BFDBFE"), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(vm.isRefiningMinutes)
                                }
                            }
                            .padding(12)
                        } else {
                            ForEach(turns) { turn in
                                VStack(alignment: turn.isUser ? .trailing : .leading, spacing: 4) {
                                    Text(turn.text)
                                        .font(.system(size: 12))
                                        .foregroundColor(turn.isUser ? .white : .primary)
                                        .textSelection(.enabled)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(
                                            turn.isUser ? Color(hex: "#1E40AF") : Color(NSColor.controlBackgroundColor),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(turn.isUser ? Color.clear : Color.secondary.opacity(0.18), lineWidth: 1)
                                        )
                                        .frame(maxWidth: 300, alignment: turn.isUser ? .trailing : .leading)

                                    if !turn.isUser {
                                        HStack(spacing: 8) {
                                            if let eng = turn.engineUsed, !eng.isEmpty {
                                                Text(eng)
                                                    .font(.system(size: 9.5))
                                                    .foregroundColor(.secondary)
                                            }
                                            if let prevMD = turn.previousMarkdownSnapshot {
                                                Button {
                                                    restoreMinutesFromChatSnapshot(prevMD)
                                                } label: {
                                                    Label("Hoàn tác sửa này", systemImage: "arrow.uturn.backward")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .foregroundColor(Color(hex: "#8F5810"))
                                                }
                                                .buttonStyle(.plain)
                                                .help("Khôi phục lại biên bản ngay trước khi AI áp dụng lần chỉnh sửa này")
                                            }
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: turn.isUser ? .trailing : .leading)
                                .id(turn.id)
                            }
                        }

                        if vm.isRefiningMinutes {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.65).frame(width: 14, height: 14)
                                Text("AI đang chỉnh sửa đúng các điểm bạn nêu…")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                            }
                            .padding(10)
                            .background(GodaTheme.goldTint.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
                            .id("chat-loading")
                        }
                    }
                    .padding(12)
                }
                .onChange(of: turns.count) { _, _ in
                    if let lastID = turns.last?.id {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: vm.isRefiningMinutes) { _, refining in
                    if refining {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("chat-loading", anchor: .bottom)
                        }
                    }
                }
            }

            Divider()

            VStack(spacing: 6) {
                TextField("Nhập chỗ muốn AI sửa/thêm vào biên bản…", text: $vm.minutesChatInput, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(8)
                    .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.24)))
                    .disabled(vm.isRefiningMinutes)
                    .onSubmit {
                        Task { await sendMinutesChatEdit() }
                    }

                HStack {
                    Text("Enter để gửi • \(meeting.allowCloudAI ? meeting.aiMode.rawValue : "Local")")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        Task { await sendMinutesChatEdit() }
                    } label: {
                        Label(vm.isRefiningMinutes ? "Đang sửa…" : "Áp dụng sửa", systemImage: "paperplane.fill")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1E40AF"))
                    .controlSize(.small)
                    .disabled(vm.isRefiningMinutes || vm.minutesChatInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(10)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.55))
        }
        .background(Color(NSColor.windowBackgroundColor))
    }

    private func sendMinutesChatEdit(customPrompt: String? = nil) async {
        guard !vm.isRefiningMinutes else { return }
        await syncPendingWysiwygEdits()
        guard var current = vm.draft else { return }
        let prompt = (customPrompt ?? vm.minutesChatInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if customPrompt == nil { vm.minutesChatInput = "" }

        let mid = current.id
        var history = vm.minutesChatByMeeting[mid] ?? []
        history.append(AIEngine.MinutesChatTurn(
            isUser: true,
            text: prompt,
            engineUsed: nil,
            previousMarkdownSnapshot: nil
        ))
        vm.minutesChatByMeeting[mid] = history
        vm.isRefiningMinutes = true
        defer { vm.isRefiningMinutes = false }

        let previousMD = current.minutesMarkdown
        let res = await AIEngine.refineMeetingMinutesWithChat(
            meeting: current,
            instruction: prompt,
            chatHistory: history,
            settings: app.config.aiSettings
        )

        var appliedSnapshot: String? = nil
        if let updated = res.updatedMarkdown, !updated.isEmpty, updated != previousMD {
            // Save pre-edit version cleanly into minutesRevisions so user can always restore!
            if !previousMD.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let prevVer = max(1, current.minutesVersion)
                let rev = MeetingMinutesRevision(
                    versionNumber: prevVer,
                    createdAt: current.minutesUpdatedAt ?? current.updatedAt,
                    sourceLabel: "Trước khi Chat AI sửa",
                    minutesMarkdown: previousMD
                )
                current.minutesRevisions.insert(rev, at: 0)
                if current.minutesRevisions.count > 12 {
                    current.minutesRevisions = Array(current.minutesRevisions.prefix(12))
                }
            }
            current.minutesMarkdown = updated
            current.minutesVersion = max(1, current.minutesVersion) + 1
            current.minutesUpdatedAt = Date()
            current.updatedAt = Date()
            vm.draft = current
            vm.saveDraft()
            vm.docsReloadToken = UUID()
            appliedSnapshot = previousMD
            app.showToast("AI đã sửa biên bản (bản v\(current.minutesVersion))")
        }

        var updatedHistory = vm.minutesChatByMeeting[mid] ?? history
        updatedHistory.append(AIEngine.MinutesChatTurn(
            isUser: false,
            text: res.reply,
            engineUsed: res.engineUsed,
            previousMarkdownSnapshot: appliedSnapshot
        ))
        vm.minutesChatByMeeting[mid] = updatedHistory
    }

    private func restoreMinutesFromChatSnapshot(_ snapshot: String) {
        guard var current = vm.draft else { return }
        current.minutesMarkdown = snapshot
        current.minutesUpdatedAt = Date()
        current.updatedAt = Date()
        vm.draft = current
        vm.saveDraft()
        vm.docsReloadToken = UUID()
        app.showToast("Đã hoàn tác về phiên bản biên bản trước đó")
    }

    private func generatingMinutesStateView(existingVersion: Int) -> some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(vm.generationStartedAt ?? context.date)))
            let mm = elapsed / 60
            let ss = elapsed % 60
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color(hex: "#EFF6FF"))
                        .frame(width: 68, height: 68)
                    ProgressView()
                        .scaleEffect(1.25)
                        .tint(Color(hex: "#1E40AF"))
                }

                Text(existingVersion > 0 ? "Đã đóng bản cũ (v\(existingVersion)) — AI đang soạn biên bản mới…" : "AI đang soạn biên bản mới…")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(GodaTheme.navy)

                Text(existingVersion > 0
                     ? "Bản cũ v\(existingVersion) đã được tự động lưu vào Lịch sử phiên bản. Khi viết xong, biên bản v\(existingVersion + 1) sẽ tự mở ra kèm dấu thời gian mới nhất."
                     : "Đang tổng hợp transcript, ghi chú tay & tài liệu đính kèm thành biên bản chuẩn Ban Điều Hành…")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)

                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.caption)
                        .foregroundColor(Color(hex: "#C9853E"))
                    Text(String(format: "Thời gian xử lý: %02d:%02d", mm, ss))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(hex: "#8F5810"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(GodaTheme.goldTint, in: Capsule())
            }
            .padding(32)
            .frame(maxWidth: 540)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(hex: "#DBEAFE"), lineWidth: 1.5)
            )
            .shadow(color: Color(hex: "#132248").opacity(0.06), radius: 14, y: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: "#F3F4F6"))
        }
    }

    private func minutesRevisionsPopover(_ meeting: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Phiên bản biên bản theo thời gian", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                if !meeting.minutesRevisions.isEmpty {
                    Button("Xóa bản cũ") {
                        vm.draft?.minutesRevisions.removeAll()
                        vm.saveDraft()
                        app.showToast("Đã dọn lịch sử các bản cũ, chỉ giữ bản mới nhất")
                    }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            // Current active version
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Bản v\(meeting.effectiveMinutesVersion) — Đang hiển thị (Mới nhất)")
                        .font(.caption.bold())
                        .foregroundColor(Color(hex: "#0F766E"))
                    Spacer()
                    Text(shortTimeDate(meeting.minutesUpdatedAt ?? meeting.updatedAt))
                        .font(.caption2.monospaced())
                        .foregroundColor(.secondary)
                }
                Text("\(meeting.minutesMarkdown.count) ký tự • Có thể bấm trực tiếp trên trang Docs để sửa")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(9)
            .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.green.opacity(0.28), lineWidth: 1))

            if meeting.minutesRevisions.isEmpty {
                Text("Chưa có phiên bản cũ nào được lưu. Mỗi khi bạn bấm \"AI Viết biên bản\" lại, bản cũ sẽ tự động được cất vào đây kèm thời gian viết.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(meeting.minutesRevisions) { rev in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("Bản v\(rev.versionNumber)")
                                        .font(.caption.bold())
                                        .foregroundColor(GodaTheme.navy)
                                    Text("• \(shortTimeDate(rev.createdAt))")
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Button("Khôi phục") {
                                        guard var d = vm.draft else { return }
                                        d.restoreMinutesRevision(rev)
                                        vm.draft = d
                                        vm.saveDraft()
                                        vm.docsReloadToken = UUID()
                                        vm.showRevisionsPopover = false
                                        app.showToast("Đã khôi phục Bản v\(rev.versionNumber) thành Bản v\(d.effectiveMinutesVersion)")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                let snippet = rev.minutesMarkdown
                                    .replacingOccurrences(of: "#", with: "")
                                    .replacingOccurrences(of: "\n", with: " ")
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                Text(String(snippet.prefix(120)))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                            .padding(8)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    private func applyDirectDocsEdit(title: String, markdown: String) {
        guard var d = vm.draft else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleChanged = !trimmedTitle.isEmpty && trimmedTitle != d.title
        let mdChanged = !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && markdown != d.minutesMarkdown
        guard titleChanged || mdChanged else { return }
        if titleChanged { d.title = trimmedTitle }
        if mdChanged {
            d.minutesMarkdown = markdown
            d.minutesUpdatedAt = Date()
            if d.minutesVersion == 0 { d.minutesVersion = 1 }
        }
        vm.draft = d
        vm.saveDraft()
    }

    private func syncPendingWysiwygEdits() async {
        guard vm.activeTab == 2, vm.docsMode == .docs else { return }
        if let latest = await vm.docsBridge.flushLatest() {
            applyDirectDocsEdit(title: latest.title, markdown: latest.markdown)
        }
    }

    private func shortTimeDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm dd/MM"
        return f.string(from: d)
    }

    private func currentDetectedSpeakers() -> [MeetingRecorder.DetectedSpeaker] {
        let source = (recorder.isRecording && vm.recordingMeetingID == vm.draft?.id && !recorder.segments.isEmpty)
            ? recorder.formattedTranscript()
            : (vm.draft?.transcript ?? "")
        return MeetingRecorder.extractSpeakers(from: source)
    }

    private func prepareSpeakerRenamePopover(_ speakers: [MeetingRecorder.DetectedSpeaker]) {
        var map: [String: String] = [:]
        for spk in speakers {
            map[spk.name] = spk.name
        }
        vm.speakerRenameDraft = map
        vm.speakerSuggestions = [:]
        vm.speakerSuggestStatus = ""
        vm.showSpeakerRenamePopover = true
    }

    private func runAutoIdentifySpeakers(_ speakers: [MeetingRecorder.DetectedSpeaker]) async {
        guard var d = vm.draft else { return }
        if recorder.isRecording && vm.recordingMeetingID == d.id && !recorder.segments.isEmpty {
            d.transcript = recorder.formattedTranscript()
        }
        vm.isSuggestingSpeakers = true
        vm.speakerSuggestStatus = "Đang đọc lời giới thiệu & ngữ cảnh để đoán tên…"
        defer { vm.isSuggestingSpeakers = false }

        let res = await AIEngine.suggestSpeakerNames(
            meeting: d,
            speakerLabels: speakers.map(\.name),
            settings: app.config.aiSettings
        )
        var byLabel: [String: AIEngine.SpeakerNameSuggestion] = [:]
        var autoFilled = 0
        for s in res.suggestions {
            byLabel[s.speakerLabel] = s
            let currentVal = (vm.speakerRenameDraft[s.speakerLabel] ?? s.speakerLabel).trimmingCharacters(in: .whitespacesAndNewlines)
            if (s.confidence == "high" || s.confidence == "medium"), currentVal == s.speakerLabel {
                vm.speakerRenameDraft[s.speakerLabel] = s.suggestedName
                autoFilled += 1
            }
        }
        vm.speakerSuggestions = byLabel
        if res.suggestions.isEmpty {
            vm.speakerSuggestStatus = res.note ?? "Chưa tìm thấy tên rõ ràng — bạn có thể tự nhập bên dưới."
        } else {
            vm.speakerSuggestStatus = "Gợi ý \(res.suggestions.count)/\(speakers.count) người (\(res.engineUsed)) — đã điền sẵn \(autoFilled) tên. Kiểm tra rồi bấm 'Áp dụng tất cả'."
        }
    }

    private func speakerRenamePopover(_ speakers: [MeetingRecorder.DetectedSpeaker]) -> some View {
        let draftCounts: [String: Int] = speakers.reduce(into: [:]) { acc, spk in
            let v = (vm.speakerRenameDraft[spk.name] ?? spk.name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !v.isEmpty { acc[v, default: 0] += 1 }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Gán tên nhanh từng người nói", systemImage: "person.2.fill")
                    .font(.headline)
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Button {
                    Task { await runAutoIdentifySpeakers(speakers) }
                } label: {
                    HStack(spacing: 4) {
                        if vm.isSuggestingSpeakers {
                            ProgressView().scaleEffect(0.55).frame(width: 12, height: 12)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(vm.isSuggestingSpeakers ? "Đang đoán…" : "AI tự đoán tên")
                    }
                    .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(GodaTheme.royalBlue)
                .controlSize(.small)
                .disabled(vm.isSuggestingSpeakers)
            }
            Text("Đổi nhãn `Speaker 1/2/3...` thành tên thật — hoặc bấm **AI tự đoán tên** để đọc lời giới thiệu & gợi ý kèm bằng chứng.")
                .font(.caption)
                .foregroundColor(.secondary)
            if !vm.speakerSuggestStatus.isEmpty {
                Text(vm.speakerSuggestStatus)
                    .font(.caption2)
                    .foregroundColor(vm.speakerSuggestions.isEmpty ? .orange : Color(hex: "#1E40AF"))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: "#EFF6FF"), in: RoundedRectangle(cornerRadius: 6))
            }
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(speakers) { spk in
                        let currentName = (vm.speakerRenameDraft[spk.name] ?? spk.name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let isDup = (draftCounts[currentName] ?? 0) > 1
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(spk.name)
                                    .font(.caption.bold())
                                    .foregroundColor(Color(hex: "#1E40AF"))
                                    .frame(width: 96, alignment: .leading)
                                    .lineLimit(1)
                                TextField("Tên thật…", text: Binding(
                                    get: { vm.speakerRenameDraft[spk.name] ?? spk.name },
                                    set: { vm.speakerRenameDraft[spk.name] = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                Text("\(spk.turnCount) lượt")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                            }
                            if let sug = vm.speakerSuggestions[spk.name] {
                                let badgeColor: Color = sug.confidence == "high" ? .green : (sug.confidence == "medium" ? .orange : .secondary)
                                let badgeLabel = sug.confidence == "high" ? "Cao" : (sug.confidence == "medium" ? "TB" : "Thấp")
                                HStack(spacing: 6) {
                                    Text("Gợi ý: \(sug.suggestedName) (\(badgeLabel))")
                                        .font(.caption2.bold())
                                        .foregroundColor(badgeColor)
                                    if !sug.evidence.isEmpty {
                                        Text(sug.evidence)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.leading, 104)
                            } else if !spk.sampleText.isEmpty {
                                Text("“\(spk.sampleText)”")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .padding(.leading, 104)
                            }
                            if isDup {
                                Text("⚠ Trùng tên với người nói khác — nên thêm họ/vai trò để dễ phân biệt.")
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                                    .padding(.leading, 104)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)

            Divider()
            Toggle("Tự điền danh sách vào mục 'Người tham dự'", isOn: $vm.syncAttendeesOnRename)
                .font(.caption)
            Toggle("Thay tên tương ứng trong Biên bản đã soạn", isOn: $vm.syncMinutesOnRename)
                .font(.caption)

            HStack {
                Spacer()
                Button("Đóng") { vm.showSpeakerRenamePopover = false }
                    .controlSize(.small)
                Button("Áp dụng tất cả") {
                    applyQuickSpeakerRename(speakers)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#C9853E"))
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 450)
    }

    private func applyQuickSpeakerRename(_ speakers: [MeetingRecorder.DetectedSpeaker]) {
        let mapping = vm.speakerRenameDraft
        let targetID = vm.recordingMeetingID ?? vm.draft?.id
        recorder.applySpeakerMapping(mapping)
        if let targetID {
            _ = vm.updateMeeting(id: targetID) { rec in
                rec.transcript = MeetingRecorder.renameSpeakersInText(rec.transcript, mapping: mapping)
                if vm.syncAttendeesOnRename {
                    let finalNames = speakers.map { spk -> String in
                        let candidate = (mapping[spk.name] ?? spk.name).trimmingCharacters(in: .whitespacesAndNewlines)
                        return candidate.isEmpty ? spk.name : candidate
                    }
                    let unique = finalNames.reduce(into: [String]()) { acc, n in
                        if !acc.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) { acc.append(n) }
                    }
                    rec.attendees = unique.joined(separator: ", ")
                }
                if vm.syncMinutesOnRename {
                    rec.minutesMarkdown = MeetingRecorder.replaceSpeakerNamesSinglePass(rec.minutesMarkdown, mapping: mapping)
                }
            }
        }
        vm.showSpeakerRenamePopover = false
        app.showToast("Đã cập nhật tên người nói trong transcript")
    }

    private var sendToAccountPopover: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Gửi biên bản qua Email / Chat").font(.headline).foregroundColor(GodaTheme.navy)

            VStack(alignment: .leading, spacing: 5) {
                Text("1. Gửi kèm file hoàn chỉnh (.pdf / .docx)")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                HStack(spacing: 6) {
                    Button {
                        vm.showSendPicker = false
                        Task { await composeEmailWithAttachment(format: .pdf) }
                    } label: {
                        Label("Mail + .pdf", systemImage: "envelope.fill").font(.caption2.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1E40AF"))
                    .controlSize(.small)

                    Button {
                        vm.showSendPicker = false
                        Task { await composeEmailWithAttachment(format: .docx) }
                    } label: {
                        Label("Mail + .docx", systemImage: "envelope.badge.fill").font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                HStack(spacing: 6) {
                    Button {
                        vm.showSendPicker = false
                        Task { await copyExportFileToClipboard(format: .pdf) }
                    } label: {
                        Label("Copy file .pdf (⌘V gửi Zalo/Chat)", systemImage: "doc.on.clipboard").font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        vm.showSendPicker = false
                        Task { await copyExportFileToClipboard(format: .docx) }
                    } label: {
                        Label("Copy .docx", systemImage: "doc.on.clipboard").font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            Divider()

            Text("2. Chèn nhanh nội dung vào app đã login trong GODA Chat")
                .font(.caption2.bold())
                .foregroundColor(.secondary)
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
        .frame(width: 345)
    }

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
        let fallback = MeetingRecord(title: "")
        return Binding(
            get: { (vm.draft ?? fallback)[keyPath: keyPath] },
            set: { newValue in
                guard var current = vm.draft else { return }
                current[keyPath: keyPath] = newValue
                vm.draft = current
            }
        )
    }

    private func runGenerateMinutes() async {
        guard var d = vm.draft else { return }
        if recorder.isRecording {
            d.transcript = recorder.formattedTranscript()
        }
        let hasTranscript = !d.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasNotes = !d.userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAttachments = !d.attachments.isEmpty
        guard hasTranscript || hasNotes || hasAttachments else {
            app.showToast("Chưa có transcript hoặc tài liệu — hãy ghi âm, dán nội dung hoặc kéo thả slide/docs trước")
            return
        }

        // Flush any direct edits first, then jump immediately to Docs tab & close the old document view!
        await syncPendingWysiwygEdits()
        if let updatedDraft = vm.draft, updatedDraft.id == d.id {
            d = updatedDraft
        }
        let targetID = d.id
        vm.activeTab = 2
        vm.docsMode = .docs
        vm.isGenerating = true
        vm.generatingMeetingID = targetID
        vm.generationStartedAt = Date()
        vm.freshlyGeneratedMeetingID = nil
        defer {
            vm.isGenerating = false
            vm.generatingMeetingID = nil
            vm.generationStartedAt = nil
        }

        let res = await AIEngine.generateMeetingMinutes(meeting: d, settings: app.config.aiSettings)
        let now = Date()
        if let saved = vm.updateMeeting(id: targetID, mutate: { rec in
            rec.applyNewGeneratedMinutes(
                markdown: res.markdown,
                actionItems: res.actionItems,
                engineUsed: res.engineUsed,
                sourceLabel: "AI viết biên bản",
                at: now
            )
        }) {
            vm.docsReloadToken = UUID()
            vm.freshlyGeneratedMeetingID = saved.id
            let attSuffix = saved.attachments.isEmpty ? "" : " • đối chiếu \(saved.attachments.count) tài liệu"
            app.showToast("Đã viết xong Bản v\(saved.effectiveMinutesVersion) lúc \(shortTimeDate(now)) (\(res.engineUsed)\(attSuffix))")

            // Gently clear the "Mới tạo" highlight pill after 25 seconds while keeping version & timestamp visible
            let highlightID = saved.id
            Task {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                if vm.freshlyGeneratedMeetingID == highlightID {
                    vm.freshlyGeneratedMeetingID = nil
                }
            }
        }
    }

    // MARK: - Meeting Context Attachments UI & Drag-and-Drop Handlers

    private var meetingAttachmentsBar: some View {
        let items = vm.draft?.attachments ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        vm.showAttachmentsBar.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "paperclip.circle.fill")
                            .font(.caption.bold())
                            .foregroundColor(Color(hex: "#1E40AF"))
                        Text("Tài liệu & Link ngữ cảnh\(items.isEmpty ? "" : " (\(items.count))")")
                            .font(.caption.bold())
                            .foregroundColor(.primary)
                        if vm.isImportingAttachment {
                            ProgressView().scaleEffect(0.5).frame(width: 12, height: 12)
                        }
                        Image(systemName: vm.showAttachmentsBar ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    pickAttachmentFiles()
                } label: {
                    Label("Thêm file", systemImage: "doc.badge.plus")
                        .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(vm.isImportingAttachment)

                Button {
                    vm.linkURLInput = ""
                    vm.showAddLinkPopover = true
                } label: {
                    Label("Thêm link", systemImage: "link.badge.plus")
                        .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(vm.isImportingAttachment)
                .popover(isPresented: $vm.showAddLinkPopover) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Thêm link tài liệu / slide / web").font(.headline)
                        Text("Hỗ trợ Google Docs, Google Slides, Google Sheets công khai và trang web — AI sẽ tự đọc văn bản để đối chiếu.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("https://docs.google.com/... hoặc link web", text: $vm.linkURLInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                let raw = vm.linkURLInput
                                vm.showAddLinkPopover = false
                                Task { await addLinkAttachment(raw) }
                            }
                        HStack {
                            Spacer()
                            Button("Hủy") { vm.showAddLinkPopover = false }
                                .controlSize(.small)
                            Button("Thêm & đọc") {
                                let raw = vm.linkURLInput
                                vm.showAddLinkPopover = false
                                Task { await addLinkAttachment(raw) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(hex: "#1E40AF"))
                            .controlSize(.small)
                            .disabled(vm.linkURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(14)
                    .frame(width: 360)
                }
            }

            if vm.showAttachmentsBar {
                if items.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.down.on.square")
                            .font(.caption)
                            .foregroundColor(Color(hex: "#1E40AF").opacity(0.75))
                        Text("Kéo thả Slide (.pptx, .pdf), Docs (.docx, .txt), Bảng tính (.xlsx), Ảnh hoặc Link vào đây để AI đối chiếu thuật ngữ & số liệu (tự xóa sau \(app.config.meetingAttachmentRetentionDays) ngày nếu không bấm Giữ lại).")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: "#EFF6FF").opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundColor(Color(hex: "#1E40AF").opacity(0.32))
                    )
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(items) { att in
                                attachmentChipCard(att)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(hex: "#EFF6FF").opacity(0.35))
    }

    private func attachmentChipCard(_ att: MeetingAttachment) -> some View {
        let daysLeft = att.daysRemaining()
        let tint: Color = {
            switch att.kind {
            case .slide: return Color(hex: "#C9853E")
            case .document: return Color(hex: "#1E40AF")
            case .sheet: return Color(hex: "#0F766E")
            case .image: return Color(hex: "#7C3AED")
            case .link: return Color(hex: "#0284C7")
            case .other: return .secondary
            }
        }()

        return HStack(spacing: 7) {
            Image(systemName: att.kind.symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 22, height: 22)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(att.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 170, alignment: .leading)
                HStack(spacing: 5) {
                    if !att.extractionNote.isEmpty {
                        Text(att.extractionNote)
                            .font(.system(size: 9.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    if att.keepForever {
                        Label("Đã giữ", systemImage: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.green)
                    } else if let d = daysLeft {
                        Text(d == 0 ? "Sắp xóa" : "Còn \(d) ngày")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(d <= 2 ? .orange : .secondary)
                    }
                }
            }

            HStack(spacing: 4) {
                Button {
                    togglePinAttachment(att.id)
                } label: {
                    Image(systemName: att.keepForever ? "pin.slash.fill" : "pin")
                        .font(.system(size: 10.5))
                        .foregroundColor(att.keepForever ? .green : .secondary)
                }
                .buttonStyle(.plain)
                .help(att.keepForever ? "Bỏ giữ (tự xóa sau \(app.config.meetingAttachmentRetentionDays) ngày)" : "Giữ lại vĩnh viễn (không tự xóa sau \(app.config.meetingAttachmentRetentionDays) ngày)")

                Button {
                    vm.previewAttachment = att
                } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(hex: "#1E40AF"))
                }
                .buttonStyle(.plain)
                .help("Xem nội dung AI đã đọc & mở tệp/link gốc")

                Button {
                    removeAttachment(att)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary.opacity(0.75))
                }
                .buttonStyle(.plain)
                .help("Xóa tài liệu này khỏi cuộc họp")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(att.keepForever ? Color.green.opacity(0.45) : tint.opacity(0.24), lineWidth: 1)
        )
    }

    private func attachmentPreviewSheet(_ att: MeetingAttachment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: att.kind.symbolName)
                    .font(.title3)
                    .foregroundColor(Color(hex: "#1E40AF"))
                VStack(alignment: .leading, spacing: 2) {
                    Text(att.name).font(.headline).lineLimit(1)
                    HStack(spacing: 8) {
                        Text(att.kind.rawValue).font(.caption2.bold()).foregroundColor(Color(hex: "#1E40AF"))
                        if att.fileSizeBytes > 0 {
                            Text(MeetingAttachmentManager.formattedByteSize(att.fileSizeBytes)).font(.caption2).foregroundColor(.secondary)
                        }
                        if !att.extractionNote.isEmpty {
                            Text(att.extractionNote).font(.caption2).foregroundColor(.secondary)
                        }
                        if att.keepForever {
                            Label("Giữ vĩnh viễn", systemImage: "pin.fill").font(.caption2.bold()).foregroundColor(.green)
                        } else if let d = att.daysRemaining() {
                            Text("Tự xóa sau \(d) ngày").font(.caption2).foregroundColor(d <= 2 ? .orange : .secondary)
                        }
                    }
                }
                Spacer()
                Button(att.keepForever ? "Bỏ giữ" : "Giữ lại") {
                    togglePinAttachment(att.id)
                    if let updated = vm.draft?.attachments.first(where: { $0.id == att.id }) {
                        vm.previewAttachment = updated
                    }
                }
                .controlSize(.small)

                if let localPath = att.localFilePath, FileManager.default.fileExists(atPath: localPath) {
                    Button("Mở tệp") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: localPath))
                    }
                    .controlSize(.small)
                } else if let src = att.sourceURL, let url = URL(string: src), src.lowercased().hasPrefix("http") {
                    Button("Mở link") {
                        NSWorkspace.shared.open(url)
                    }
                    .controlSize(.small)
                }
            }

            Divider()

            Text("Nội dung văn bản AI đã trích xuất để đối chiếu khi viết biên bản:")
                .font(.caption.bold())
                .foregroundColor(.secondary)

            ScrollView {
                Text(att.extractedText.isEmpty ? "(Chưa có văn bản trích xuất — AI vẫn tham chiếu tiêu đề & đường dẫn của tài liệu này.)" : att.extractedText)
                    .font(.system(size: 12.5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))

            HStack {
                Spacer()
                Button("Đóng") { vm.previewAttachment = nil }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1E40AF"))
                    .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 620, height: 460)
    }

    private func pickAttachmentFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            .pdf, .plainText, .rtf, .image, .spreadsheet, .presentation, .data,
            UTType(filenameExtension: "pptx") ?? .data,
            UTType(filenameExtension: "docx") ?? .data,
            UTType(filenameExtension: "xlsx") ?? .data,
            UTType(filenameExtension: "md") ?? .plainText,
            UTType(filenameExtension: "csv") ?? .commaSeparatedText,
        ]
        panel.begin { resp in
            guard resp == .OK, !panel.urls.isEmpty else { return }
            Task { await addFileAttachments(panel.urls) }
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = {
                        if let u = item as? URL { return u }
                        if let d = item as? Data { return URL(dataRepresentation: d, relativeTo: nil) }
                        if let s = item as? String { return URL(string: s) }
                        return nil
                    }()
                    guard let fileURL = url, fileURL.isFileURL else { return }
                    Task { @MainActor in
                        await self.addFileAttachments([fileURL])
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let urlStr: String? = {
                        if let u = item as? URL { return u.absoluteString }
                        if let d = item as? Data { return String(data: d, encoding: .utf8) }
                        if let s = item as? String { return s }
                        return nil
                    }()
                    guard let urlStr, !urlStr.isEmpty else { return }
                    Task { @MainActor in
                        if let u = URL(string: urlStr), u.isFileURL {
                            await self.addFileAttachments([u])
                        } else {
                            await self.addLinkAttachment(urlStr)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let raw: String? = {
                        if let s = item as? String { return s }
                        if let d = item as? Data { return String(data: d, encoding: .utf8) }
                        return nil
                    }()
                    guard let txt = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                          txt.lowercased().hasPrefix("http://") || txt.lowercased().hasPrefix("https://") else { return }
                    Task { @MainActor in
                        await self.addLinkAttachment(txt)
                    }
                }
            }
        }
        return handled
    }

    private func addFileAttachments(_ urls: [URL]) async {
        guard let meetingID = vm.draft?.id else { return }
        vm.isImportingAttachment = true
        defer { vm.isImportingAttachment = false }
        let days = app.config.meetingAttachmentRetentionDays
        var added = 0
        for url in urls {
            let att = await MeetingAttachmentManager.importFile(from: url, for: meetingID, retentionDays: days)
            _ = vm.updateMeeting(id: meetingID) { rec in
                rec.attachments.append(att)
            }
            added += 1
        }
        if added > 0 {
            vm.showAttachmentsBar = true
            app.showToast("Đã thêm \(added) tài liệu ngữ cảnh (tự dọn sau \(days) ngày nếu không bấm Giữ lại)")
        }
    }

    private func addLinkAttachment(_ rawURL: String) async {
        guard let meetingID = vm.draft?.id else { return }
        vm.isImportingAttachment = true
        defer { vm.isImportingAttachment = false }
        let days = app.config.meetingAttachmentRetentionDays
        guard let att = await MeetingAttachmentManager.importLink(rawURL, retentionDays: days) else {
            app.showToast("Đường dẫn không hợp lệ — hãy nhập link bắt đầu bằng https://")
            return
        }
        _ = vm.updateMeeting(id: meetingID) { rec in
            rec.attachments.append(att)
        }
        vm.showAttachmentsBar = true
        app.showToast("Đã thêm link \"\(att.name)\" để AI đối chiếu")
    }

    private func togglePinAttachment(_ attachmentID: UUID) {
        guard let meetingID = vm.draft?.id else { return }
        let days = app.config.meetingAttachmentRetentionDays
        var pinnedNow = false
        _ = vm.updateMeeting(id: meetingID) { rec in
            if let idx = rec.attachments.firstIndex(where: { $0.id == attachmentID }) {
                rec.attachments[idx] = MeetingAttachmentManager.toggleKeepForever(rec.attachments[idx], retentionDays: days)
                pinnedNow = rec.attachments[idx].keepForever
            }
        }
        app.showToast(pinnedNow ? "Đã ghim giữ lại vĩnh viễn (không tự xóa)" : "Đã bỏ giữ — tự xóa sau \(days) ngày")
    }

    private func removeAttachment(_ att: MeetingAttachment) {
        guard let meetingID = vm.draft?.id else { return }
        MeetingAttachmentManager.deleteAttachmentFiles(att)
        _ = vm.updateMeeting(id: meetingID) { rec in
            rec.attachments.removeAll(where: { $0.id == att.id })
        }
        app.showToast("Đã xóa tài liệu \"\(att.name)\"")
    }

    // MARK: - Built-in Mixed Audio Player & Meet Storage Retention Popover

    private func meetingAudioPlayerCard(meeting: MeetingRecord, mainPath: String) -> some View {
        let channels = MeetingAudioPlayer.availableChannels(for: mainPath)
        let isLoadedForThis = audioPlayer.loadedMeetingID == meeting.id
        let shownDuration = isLoadedForThis && audioPlayer.duration > 0 ? audioPlayer.duration : max(0, meeting.durationSeconds)
        let shownCurrent = isLoadedForThis ? audioPlayer.currentTime : 0
        let daysLeft = meeting.audioDaysRemaining(retentionDays: app.config.meetingAudioRetentionDays)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Nghe lại bản ghi âm", systemImage: "headphones.circle.fill")
                    .font(.caption.bold())
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                if meeting.keepAudioForever {
                    Label("Đã giữ audio", systemImage: "pin.fill")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.green)
                } else if let d = daysLeft {
                    Text(d == 0 ? "Audio sắp xóa" : "Audio còn \(d) ngày")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(d <= 2 ? .orange : .secondary)
                } else if app.config.meetingAudioRetentionDays == 0 {
                    Text("Lưu không giới hạn")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    audioPlayer.togglePlay(meetingID: meeting.id, mainPath: mainPath)
                } label: {
                    Image(systemName: (isLoadedForThis && audioPlayer.isPlaying) ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            LinearGradient(colors: [Color(hex: "#1E40AF"), Color(hex: "#C9853E")], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .help((isLoadedForThis && audioPlayer.isPlaying) ? "Tạm dừng" : "Phát bản ghi đã mix")

                Button {
                    if !isLoadedForThis {
                        audioPlayer.prepareIfNeeded(meetingID: meeting.id, mainPath: mainPath)
                    }
                    audioPlayer.skip(by: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Lùi 10 giây")

                VStack(spacing: 2) {
                    Slider(
                        value: Binding(
                            get: { shownCurrent },
                            set: { newVal in
                                if !isLoadedForThis {
                                    audioPlayer.prepareIfNeeded(meetingID: meeting.id, mainPath: mainPath)
                                }
                                audioPlayer.seek(to: newVal)
                            }
                        ),
                        in: 0...max(1, shownDuration)
                    )
                    .controlSize(.mini)
                    HStack {
                        Text(MeetingAudioPlayer.formatTime(shownCurrent))
                        Spacer()
                        Text(MeetingAudioPlayer.formatTime(shownDuration))
                    }
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(.secondary)
                }

                Button {
                    if !isLoadedForThis {
                        audioPlayer.prepareIfNeeded(meetingID: meeting.id, mainPath: mainPath)
                    }
                    audioPlayer.skip(by: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Tua tới 10 giây")

                Button {
                    audioPlayer.cycleRate()
                } label: {
                    Text(String(format: "%.2gx", audioPlayer.playbackRate))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Đổi tốc độ phát (1x / 1.25x / 1.5x / 2x)")
            }

            if channels.count > 1 {
                HStack(spacing: 6) {
                    Text("Kênh:")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    ForEach(channels) { ch in
                        let selected = isLoadedForThis ? (audioPlayer.activeChannel == ch) : (ch == .mixed)
                        Button {
                            audioPlayer.switchChannel(ch, meetingID: meeting.id, mainPath: mainPath)
                        } label: {
                            Text(ch.rawValue)
                                .font(.system(size: 10, weight: selected ? .bold : .medium))
                                .foregroundColor(selected ? .white : .primary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(selected ? Color(hex: "#1E40AF") : Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !audioPlayer.errorMessage.isEmpty && isLoadedForThis {
                Text(audioPlayer.errorMessage)
                    .font(.caption2)
                    .foregroundColor(.red)
            }

            HStack(spacing: 8) {
                Button {
                    toggleKeepAudio(meetingID: meeting.id)
                } label: {
                    Label(meeting.keepAudioForever ? "Bỏ giữ audio" : "Giữ audio", systemImage: meeting.keepAudioForever ? "pin.slash.fill" : "pin")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: mainPath)])
                } label: {
                    Label("Finder", systemImage: "folder")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Spacer()

                Button(role: .destructive) {
                    deleteAudioOnly(meeting: meeting)
                } label: {
                    Label("Xóa audio", systemImage: "trash")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Xóa các file .wav để giải phóng ổ đĩa — vẫn giữ nguyên Transcript & Biên bản")
            }
        }
        .padding(12)
        .background(Color(hex: "#EFF6FF").opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: "#1E40AF").opacity(0.22), lineWidth: 1))
    }

    private func toggleKeepAudio(meetingID: UUID) {
        var pinned = false
        _ = vm.updateMeeting(id: meetingID) { rec in
            rec.keepAudioForever.toggle()
            pinned = rec.keepAudioForever
        }
        let d = app.config.meetingAudioRetentionDays
        app.showToast(pinned ? "Đã ghim giữ file ghi âm vĩnh viễn" : (d > 0 ? "Đã bỏ giữ — file ghi âm tự xóa sau \(d) ngày" : "Đã bỏ giữ audio"))
    }

    private func deleteAudioOnly(meeting: MeetingRecord) {
        if audioPlayer.loadedMeetingID == meeting.id {
            audioPlayer.stop()
        }
        let res = MeetingAudioStorage.deleteAudioFiles(for: meeting)
        _ = vm.updateMeeting(id: meeting.id) { rec in
            rec.audioFilePath = nil
            rec.keepAudioForever = false
        }
        app.showToast("Đã xóa \(res.deletedFiles) file ghi âm (\(MeetingAttachmentManager.formattedByteSize(res.freedBytes))) — vẫn giữ nguyên Transcript & Biên bản")
    }

    private var meetingStoragePopover: some View {
        let recStats = MeetingAudioStorage.totalRecordingsStorage()
        let attBytes = MeetingAttachmentManager.totalManagedStorageBytes()
        return VStack(alignment: .leading, spacing: 12) {
            Label("Lưu trữ & Tự động dọn file GODA MiT", systemImage: "internaldrive.fill")
                .font(.headline)
                .foregroundColor(GodaTheme.navy)

            Text("Tự động dọn các file ghi âm (.wav) và tài liệu đính kèm quá hạn để máy luôn nhẹ — luôn giữ nguyên Transcript & Biên bản và KHÔNG xóa các mục bạn đã bấm \"Giữ lại\".")
                .font(.caption)
                .foregroundColor(.secondary)

            Divider()

            HStack {
                Text("Tự dọn file ghi âm (.wav) sau:")
                    .font(.caption.bold())
                Spacer()
                Picker("", selection: $app.config.meetingAudioRetentionDays) {
                    Text("3 ngày").tag(3)
                    Text("7 ngày (Mặc định)").tag(7)
                    Text("14 ngày").tag(14)
                    Text("30 ngày").tag(30)
                    Text("Không tự xóa").tag(0)
                }
                .labelsHidden()
                .frame(width: 145)
                .controlSize(.small)
                .onChange(of: app.config.meetingAudioRetentionDays) { _, _ in app.saveConfig() }
            }

            HStack {
                Text("Tự dọn slide/tài liệu đính kèm sau:")
                    .font(.caption.bold())
                Spacer()
                Picker("", selection: $app.config.meetingAttachmentRetentionDays) {
                    Text("3 ngày").tag(3)
                    Text("7 ngày (Mặc định)").tag(7)
                    Text("14 ngày").tag(14)
                    Text("30 ngày").tag(30)
                }
                .labelsHidden()
                .frame(width: 145)
                .controlSize(.small)
                .onChange(of: app.config.meetingAttachmentRetentionDays) { _, _ in app.saveConfig() }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("• Thư mục Ghi âm (Recordings):")
                    Spacer()
                    Text("\(recStats.fileCount) file • \(MeetingAttachmentManager.formattedByteSize(recStats.bytes))")
                        .bold()
                }
                HStack {
                    Text("• Thư mục Tài liệu đính kèm:")
                    Spacer()
                    Text(MeetingAttachmentManager.formattedByteSize(attBytes))
                        .bold()
                }
            }
            .font(.caption2)
            .padding(8)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
                Button("Mở thư mục Recordings") {
                    NSWorkspace.shared.open(MeetingAudioStorage.defaultRecordingsRoot)
                }
                .controlSize(.small)

                Spacer()

                Button("Dọn file quá hạn & thừa ngay") {
                    let res = app.purgeAllExpiredMeetingStorage()
                    vm.reload()
                    if res.deletedFiles > 0 {
                        app.showToast("Đã dọn gọn \(res.deletedFiles) file (\(MeetingAttachmentManager.formattedByteSize(res.freedBytes)))!")
                    } else {
                        app.showToast("Thư mục lưu trữ đã sạch — không có file thừa/quá hạn")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#C9853E"))
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 410)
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

    private func toggleMeetingRecordingFromShortcut() {
        if recorder.isRecording {
            stopAndSaveActiveRecording()
        } else {
            if vm.draft == nil {
                vm.createNew(defaultAIMode: app.config.aiSettings.godaMitDefaultAIMode)
            }
            vm.activeTab = 0
            startMeetingRecording()
        }
    }

    private func startMeetingRecording(fromCall: Bool = false) {
        if !fromCall && (vm.draft == nil || vm.draft?.shouldCreateFreshMeetingBeforeRecording == true) {
            let hadPrevious = vm.draft != nil
            vm.createNew(titlePrefix: "Họp trực tiếp", defaultAIMode: app.config.aiSettings.godaMitDefaultAIMode)
            vm.draft?.location = "Trực tiếp"
            vm.saveDraft()
            if hadPrevious {
                app.showToast("Đã tự tạo cuộc họp mới để không ghi đè bản ghi cũ")
            }
        }
        vm.recordingMeetingID = vm.draft?.id
        vm.lastSegmentsMeetingID = vm.draft?.id
        app.activeRecordingMeetingID = vm.draft?.id
        app.lastSegmentsMeetingID = vm.draft?.id
        recorder.startRecording(enableLiveSpeech: true, allowCloud: vm.draft?.allowCloudAI ?? false)
        app.meetingDetector.notifyRecordingStarted(fromCall: fromCall)
        if recorder.showFloatingMiniBar {
            showMiniBar()
        }
    }

    private func stopAndSaveActiveRecording(autoStopped: Bool = false) {
        app.stopActiveMeetingRecording(autoStopped: autoStopped)
        vm.recordingMeetingID = app.activeRecordingMeetingID
        vm.lastSegmentsMeetingID = app.lastSegmentsMeetingID
        vm.reload()
    }

    private func showMiniBar() {
        MiniRecorderPanelController.shared.show(
            recorder: recorder,
            speakerReader: ActiveSpeakerReader.shared,
            onOpenMiT: {
                NSApp.activate(ignoringOtherApps: true)
                app.activeScreen = .meetings
                if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    win.makeKeyAndOrderFront(nil)
                }
            },
            onStop: {
                stopAndSaveActiveRecording()
            }
        )
    }

    private func runDualTrackRefine(url: URL, meetingID: UUID? = nil) async {
        let targetID = meetingID ?? vm.draft?.id
        let allowCloud = targetID.flatMap { id in
            DatabaseStore.shared.fetchMeetings().first(where: { $0.id == id })?.allowCloudAI
        } ?? (vm.draft?.allowCloudAI ?? false)
        if let text = await recorder.transcribeDualTrackGroq(
            mergedURL: url,
            allowCloud: allowCloud,
            settings: app.config.aiSettings
        ) {
            if let targetID {
                vm.lastSegmentsMeetingID = targetID
                _ = vm.updateMeeting(id: targetID) { rec in
                    rec.transcript = text
                }
            }
            app.showToast(recorder.statusText.isEmpty ? "Đã tinh chỉnh transcript thành công!" : recorder.statusText)
        } else {
            app.showToast(recorder.statusText)
        }
    }

    private func runMultiSpeakerRefine(url: URL, meetingID: UUID? = nil) async {
        let targetID = meetingID ?? vm.draft?.id
        let allowCloud = targetID.flatMap { id in
            DatabaseStore.shared.fetchMeetings().first(where: { $0.id == id })?.allowCloudAI
        } ?? (vm.draft?.allowCloudAI ?? false)
        if let text = await recorder.transcribeDualTrackHybridDeepgram(
            mergedURL: url,
            allowCloud: allowCloud,
            model: app.config.aiSettings.deepgramModel,
            glossary: app.config.aiSettings.godaMitGlossary
        ) {
            if let targetID {
                vm.lastSegmentsMeetingID = targetID
                _ = vm.updateMeeting(id: targetID) { rec in
                    rec.transcript = text
                }
            }
            app.showToast("Đã tách đa người nói — bấm 'Gán tên' để đặt tên thật!")
        } else {
            app.showToast(recorder.statusText)
        }
    }

    private func runTranscribe(url: URL) async {
        let targetID = vm.draft?.id
        if let text = await recorder.transcribeFile(
            url: url,
            mode: vm.sttMode,
            whisperModelPath: vm.whisperModelPath,
            allowCloud: vm.draft?.allowCloudAI ?? false,
            deepgramModel: app.config.aiSettings.deepgramModel,
            geminiModel: app.config.aiSettings.geminiModel,
            glossary: app.config.aiSettings.godaMitGlossary
        ) {
            if let targetID {
                if !recorder.segments.isEmpty { vm.lastSegmentsMeetingID = targetID }
                _ = vm.updateMeeting(id: targetID) { rec in
                    rec.transcript = text
                }
            }
            app.showToast("Đã chép lời xong — bấm 'Gán tên' hoặc 'AI Viết biên bản'")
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

    private func exportDocx() async {
        await syncPendingWysiwygEdits()
        guard let d = vm.draft else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFileName("docx")
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        let resp = await panel.begin()
        guard resp == .OK, let url = panel.url else { return }
        do {
            try DocxExporter.exportDOCX(meeting: d, bodyMarkdown: d.minutesMarkdown, to: url)
            app.showToast("Đã xuất file Word (.docx): \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            app.showToast("Lỗi xuất .docx: \(error.localizedDescription)")
        }
    }

    private func exportPDF() async {
        await syncPendingWysiwygEdits()
        guard let d = vm.draft else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFileName("pdf")
        panel.allowedContentTypes = [.pdf]
        let resp = await panel.begin()
        guard resp == .OK, let url = panel.url else { return }
        vm.isExportingPDF = true
        defer { vm.isExportingPDF = false }
        do {
            try await DocxExporter.exportPDF(meeting: d, bodyMarkdown: d.minutesMarkdown, to: url)
            app.showToast("Đã xuất file PDF chuẩn in ấn: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            app.showToast("Lỗi xuất PDF: \(error.localizedDescription)")
        }
    }

    private func composeEmailWithAttachment(format: DocxExporter.ExportFormat) async {
        await syncPendingWysiwygEdits()
        guard let d = vm.draft else { return }
        do {
            let fileURL = try await DocxExporter.writeTempExportFile(meeting: d, bodyMarkdown: d.minutesMarkdown, format: format)
            if let mailService = NSSharingService(named: .composeEmail) {
                mailService.subject = "Biên bản cuộc họp: \(d.title)"
                mailService.perform(withItems: ["Kính gửi Anh/Chị,\n\nEm xin gửi đính kèm Biên bản cuộc họp \"\(d.title)\".\n\nTrân trọng,", fileURL])
                app.showToast("Đã mở soạn Email kèm file \(fileURL.lastPathComponent)")
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([fileURL as NSURL])
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                app.showToast("Đã tạo & copy file \(fileURL.lastPathComponent) — dán (⌘V) vào Email/Outlook để đính kèm!")
            }
        } catch {
            app.showToast("Không tạo được file đính kèm: \(error.localizedDescription)")
        }
    }

    private func copyExportFileToClipboard(format: DocxExporter.ExportFormat) async {
        await syncPendingWysiwygEdits()
        guard let d = vm.draft else { return }
        do {
            let fileURL = try await DocxExporter.writeTempExportFile(meeting: d, bodyMarkdown: d.minutesMarkdown, format: format)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([fileURL as NSURL])
            app.showToast("Đã copy file \(fileURL.lastPathComponent) — sang Zalo / FPT Chat / Outlook bấm ⌘V để gửi ngay!")
        } catch {
            app.showToast("Lỗi tạo file: \(error.localizedDescription)")
        }
    }

    private func exportHTML() async {
        await syncPendingWysiwygEdits()
        guard let d = vm.draft else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFileName("html")
        panel.allowedContentTypes = [.html]
        let resp = await panel.begin()
        guard resp == .OK, let url = panel.url else { return }
        try? DocxExporter.exportHTML(meeting: d, bodyMarkdown: d.minutesMarkdown, to: url)
        app.showToast("Đã xuất file HTML: \(url.lastPathComponent)")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func exportMarkdown() async {
        await syncPendingWysiwygEdits()
        guard let d = vm.draft else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeFileName("md")
        panel.allowedContentTypes = [.plainText]
        let resp = await panel.begin()
        guard resp == .OK, let url = panel.url else { return }
        try? d.minutesMarkdown.write(to: url, atomically: true, encoding: .utf8)
        app.showToast("Đã xuất file Markdown: \(url.lastPathComponent)")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm"
        return f.string(from: d)
    }
}

// MARK: - Rich In-App Executive Docs WYSIWYG Editor (WKWebView)

private final class WeakDocsScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private struct MinutesDocsPreviewWebView: NSViewRepresentable {
    let html: String
    let reloadToken: UUID
    let zoomScale: Double
    let bridge: DocsWebEditorBridge
    let onDirectEdit: (String, String) -> Void

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var lastReloadToken: UUID?
        var onDirectEdit: (String, String) -> Void

        init(onDirectEdit: @escaping (String, String) -> Void) {
            self.onDirectEdit = onDirectEdit
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "godaDocsEditor",
                  let dict = message.body as? [String: Any],
                  (dict["type"] as? String) == "contentChanged",
                  let md = dict["markdown"] as? String else { return }
            let title = (dict["title"] as? String) ?? ""
            DispatchQueue.main.async {
                self.onDirectEdit(title, md)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onDirectEdit: onDirectEdit)
    }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(WeakDocsScriptHandler(context.coordinator), name: "godaDocsEditor")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")
        wv.pageZoom = max(0.85, min(1.35, zoomScale))
        bridge.webView = wv
        context.coordinator.lastReloadToken = reloadToken
        wv.loadHTMLString(html, baseURL: nil)
        return wv
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onDirectEdit = onDirectEdit
        bridge.webView = webView
        let targetZoom = max(0.85, min(1.35, zoomScale))
        if abs(webView.pageZoom - targetZoom) > 0.005 {
            webView.pageZoom = targetZoom
        }
        guard context.coordinator.lastReloadToken != reloadToken else { return }
        context.coordinator.lastReloadToken = reloadToken
        webView.loadHTMLString(html, baseURL: nil)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "godaDocsEditor")
    }
}
