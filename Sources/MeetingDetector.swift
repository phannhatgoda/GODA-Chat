import AppKit
import CoreAudio
import CoreGraphics
import Foundation

enum CallDetectMode: String, Codable, CaseIterable, Identifiable {
    case off = "Tắt"
    case suggest = "Gợi ý ghi âm"
    case autoRecord = "Tự động ghi âm"

    var id: String { rawValue }
}

/// 3-layer CoreAudio Call / Meeting Detector (adapted cleanly from GODA Recorder):
/// 1) Reads active CoreAudio processes (`kAudioHardwarePropertyProcessObjectList`, macOS 14.2+)
///    so separate helper processes like `ZaloCall` (`com.vng.zalo.zalocall`) are detected reliably
///    even when mic and speaker are different devices.
/// 2) Matches native call apps (Zalo, Zoom, Teams, Webex, Messenger, FaceTime, FPT Chat, Slack, Discord, Telegram...).
/// 3) For browsers, checks visible window titles for meeting keywords and strictly blocks media apps (YouTube, Netflix, Spotify...).
/// Thread-safe serial debouncer for CoreAudio HAL property callbacks.
/// Guarantees `pendingWork` is NEVER read/mutated concurrently across background threads
/// (eliminating `EXC_BAD_ACCESS` / `swift_deallocClassInstance` double-free races when CoreAudio fires bursts).
final class SerialAudioDebouncer: @unchecked Sendable {
    let queue: DispatchQueue
    private var pendingWork: DispatchWorkItem?

    init(label: String, qos: DispatchQoS = .utility) {
        self.queue = DispatchQueue(label: label, qos: qos)
    }

    func schedule(delay: TimeInterval, action: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingWork?.cancel()
            let work = DispatchWorkItem(block: action)
            self.pendingWork = work
            self.queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.pendingWork?.cancel()
            self?.pendingWork = nil
        }
    }
}

@MainActor
final class MeetingDetector: ObservableObject {
    static let shared = MeetingDetector()

    @Published var detectedLabel: String? = nil
    @Published var showSuggestionBanner: Bool = false
    @Published var statusSummary: String = "Đang chờ cuộc gọi…"
    @Published var activeAudioApps: [String] = []

    private var timer: Timer?
    private var recordingWatchTimer: Timer?
    private let audioDebouncer = SerialAudioDebouncer(label: "com.goda.chat.meetingdetector.audio", qos: .utility)
    private var processListenerBlock: AudioObjectPropertyListenerBlock?
    private var perProcessListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var lastSuggestedAt: Date = .distantPast
    private var missedPollStreak: Int = 0
    private var sawCallDuringRecording: Bool = false
    private var recordingNoCallStreak: Int = 0
    nonisolated static let endCallConfirmChecks: Int = 4 // 4 x 2s = 8s of no call audio & no call window before auto-stop

    var isCurrentlyRecording: (() -> Bool)?
    var detectModeProvider: (() -> CallDetectMode)?
    var autoStopEnabledProvider: (() -> Bool)?
    var onAutoStartMeeting: ((String) -> Void)?
    var onAutoStopMeeting: (() -> Void)?

    private struct AudioProc {
        let pid: pid_t
        let bundleID: String
        let appName: String
        let isInput: Bool
        let isOutput: Bool
    }

    private static let nativeCallHints: [(needle: String, label: String)] = [
        ("com.vng.zalo.zalocall", "Zalo Call"),
        ("zalocall", "Zalo Call"),
        ("zalocap", "Zalo Call"),
        ("com.vng.zalo", "Zalo Call"),
        ("zalo", "Zalo Call"),
        ("us.zoom.xos", "Zoom"),
        ("zoom.us", "Zoom"),
        ("cisco-systems.spark", "Webex"),
        ("webex", "Webex"),
        ("com.microsoft.teams", "Microsoft Teams"),
        ("teams", "Microsoft Teams"),
        ("com.facebook.archon", "Messenger Call"),
        ("messenger", "Messenger Call"),
        ("com.apple.facetime", "FaceTime"),
        ("com.apple.avconferenced", "FaceTime"),
        ("fptchat", "FPT Chat"),
        ("fpt chat", "FPT Chat"),
        ("com.fpt", "FPT Chat"),
        ("com.tinyspeck.slackmacgap", "Slack Huddle"),
        ("slack", "Slack Huddle"),
        ("com.hnc.discord", "Discord"),
        ("discord", "Discord"),
        ("telegram", "Telegram Call"),
        ("whatsapp", "WhatsApp Call"),
        ("viber", "Viber Call"),
        ("skype", "Skype"),
        ("lark", "Lark"),
        ("feishu", "Feishu"),
        ("jp.naver.line", "LINE"),
    ]

    private static let browserHints: [String] = [
        "com.google.chrome",
        "com.apple.safari",
        "com.apple.webkit",
        "org.mozilla.firefox",
        "com.microsoft.edgemac",
        "com.brave.browser",
        "company.thebrowser.browser",
        "com.operasoftware.opera",
        "com.vivaldi.vivaldi",
        "com.coccoc",
        "chrome",
        "safari",
        "firefox",
        "edge",
        "brave",
        "arc",
        "coccoc",
    ]

    private static let browserCallKeywords: [(needle: String, label: String)] = [
        ("google meet", "Google Meet"),
        ("meet - ", "Google Meet"),
        ("meet.google.com", "Google Meet"),
        ("zoom meeting", "Zoom Web"),
        ("zoom.us", "Zoom Web"),
        ("webex", "Webex"),
        ("microsoft teams", "Microsoft Teams"),
        ("teams.microsoft.com", "Microsoft Teams"),
        ("messenger", "Messenger Call"),
        ("zalo", "Zalo Web"),
        ("fpt chat", "FPT Chat"),
        ("huddle", "Slack Huddle"),
        ("discord", "Discord"),
        ("jitsi", "Jitsi Meet"),
        ("whereby", "Whereby"),
        ("gather", "Gather"),
        ("cuộc gọi", "Cuộc gọi trình duyệt"),
        ("cuộc họp", "Cuộc họp trình duyệt"),
        ("calling", "Cuộc gọi trình duyệt"),
    ]

    private static let mediaBlockKeywords: [String] = [
        "youtube",
        "netflix",
        "spotify",
        "tiktok",
        "twitch",
        "vimeo",
        "soundcloud",
        "apple music",
        "apple tv",
        "zing mp3",
        "nhaccuatui",
        "bilibili",
        "dailymotion",
        "facebook watch",
    ]

    private init() {}

    func startMonitoring() {
        stopMonitoring()
        installCoreAudioProcessListener()
        checkNow()
        // Lightweight fallback poll only for browser tab title transitions (event listener handles native calls in <0.2s!)
        timer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkNow()
            }
        }
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        recordingWatchTimer?.invalidate()
        recordingWatchTimer = nil
        audioDebouncer.cancel()
        if let block = processListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, audioDebouncer.queue, block)
            processListenerBlock = nil
        }
        for (objID, block) in perProcessListeners {
            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(objID, &inAddr, audioDebouncer.queue, block)
        }
        perProcessListeners.removeAll()
    }

    /// Event-driven CoreAudio listener (inspired by Fireflies AudioMonitorMacOS):
    /// reacts instantly whenever ZaloCall / Zoom / Teams / Meet starts or stops using audio.
    /// Runs strictly on a SERIAL queue (`audioDebouncer.queue`) so rapid CoreAudio bursts can NEVER race.
    private func installCoreAudioProcessListener() {
        guard processListenerBlock == nil else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let debouncer = audioDebouncer
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            debouncer.schedule(delay: 0.35) { [weak self] in
                Task { @MainActor in
                    self?.syncPerProcessInputListeners()
                    self?.checkNow()
                }
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            audioDebouncer.queue,
            block
        )
        if status == noErr {
            processListenerBlock = block
        }
        syncPerProcessInputListeners()
    }

    /// Fireflies AudioMonitorMacOS parity: attaches `kAudioProcessPropertyIsRunningInput` & `Output` listeners
    /// directly onto each audio process (critical because `ZaloCall` stays running with `in=0 out=0` when idle!).
    private func syncPerProcessInputListeners() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return }
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(dataSize) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize, &ids) == noErr else { return }

        let myPid = ProcessInfo.processInfo.processIdentifier
        let currentSet = Set(ids.filter { $0 != kAudioObjectUnknown })

        // Remove listeners for exited processes
        for (objID, block) in perProcessListeners where !currentSet.contains(objID) {
            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(objID, &inAddr, audioDebouncer.queue, block)
            perProcessListeners.removeValue(forKey: objID)
        }

        // Attach listener to new audio processes (skip our own PID so self-recording never triggers loops)
        let debouncer = audioDebouncer
        for objID in currentSet where perProcessListeners[objID] == nil {
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSz = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(objID, &pidAddr, 0, nil, &pidSz, &pid) == noErr, pid == myPid {
                continue
            }
            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                debouncer.schedule(delay: 0.15) { [weak self] in
                    Task { @MainActor in
                        self?.syncPerProcessInputListeners()
                        self?.checkNow()
                    }
                }
            }
            if AudioObjectAddPropertyListenerBlock(objID, &inAddr, audioDebouncer.queue, block) == noErr {
                perProcessListeners[objID] = block
            }
        }
    }

    func dismissBanner() {
        showSuggestionBanner = false
        lastSuggestedAt = Date()
    }

    func notifyRecordingStarted(fromCall: Bool) {
        sawCallDuringRecording = fromCall || (Self.detectCallContext().callLabel != nil) || ActiveSpeakerReader.hasActiveCallWindow()
        recordingNoCallStreak = 0
        recordingWatchTimer?.invalidate()
        // Poll every 2.0s while recording to detect call end cleanly within ~8s
        recordingWatchTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkNow()
            }
        }
    }

    func notifyRecordingStopped() {
        recordingWatchTimer?.invalidate()
        recordingWatchTimer = nil
        sawCallDuringRecording = false
        recordingNoCallStreak = 0
    }

    /// Pure unit-testable state step for call-end auto-stop decision.
    nonisolated static func nextAutoStopState(
        callStillActive: Bool,
        sawCall: Bool,
        currentMissStreak: Int,
        autoStopEnabled: Bool,
        threshold: Int = endCallConfirmChecks
    ) -> (sawCall: Bool, missStreak: Int, shouldStop: Bool) {
        if callStillActive {
            return (true, 0, false)
        }
        guard sawCall && autoStopEnabled else {
            return (sawCall, 0, false)
        }
        let next = currentMissStreak + 1
        return (true, next, next >= threshold)
    }

    func checkNow() {
        if isCurrentlyRecording?() == true {
            showSuggestionBanner = false
            let detection = Self.detectCallContext()
            let hasCallWindow = ActiveSpeakerReader.hasActiveCallWindow()
            let callStillActive = (detection.callLabel != nil) || hasCallWindow
            let autoStopOn = autoStopEnabledProvider?() ?? true
            let step = Self.nextAutoStopState(
                callStillActive: callStillActive,
                sawCall: sawCallDuringRecording,
                currentMissStreak: recordingNoCallStreak,
                autoStopEnabled: autoStopOn
            )
            sawCallDuringRecording = step.sawCall
            recordingNoCallStreak = step.missStreak

            if step.shouldStop {
                notifyRecordingStopped()
                statusSummary = "Cuộc gọi đã kết thúc — đã tự dừng ghi âm"
                onAutoStopMeeting?()
                return
            }
            if callStillActive {
                let lbl = detection.callLabel ?? "Cuộc gọi"
                statusSummary = autoStopOn
                    ? "Đang ghi \(lbl) (tự dừng khi tắt cuộc gọi)"
                    : "Đang ghi \(lbl)"
            } else if sawCallDuringRecording && autoStopOn {
                let rem = max(1, (Self.endCallConfirmChecks - recordingNoCallStreak) * 2)
                statusSummary = "Cuộc gọi vừa tắt — tự dừng ghi sau ~\(rem)s…"
            } else {
                statusSummary = "Đang ghi âm thủ công (họp trực tiếp)"
            }
            return
        }

        let mode = detectModeProvider?() ?? .suggest
        guard mode != .off else {
            showSuggestionBanner = false
            detectedLabel = nil
            activeAudioApps = []
            statusSummary = "Đang tắt tự phát hiện cuộc gọi"
            return
        }

        let detection = Self.detectCallContext()
        activeAudioApps = detection.activeSummary

        guard let label = detection.callLabel else {
            missedPollStreak += 1
            if missedPollStreak >= 2 {
                detectedLabel = nil
                showSuggestionBanner = false
                // Reset cooldown immediately once a call ends so the next call triggers right away!
                lastSuggestedAt = .distantPast
            }
            if detection.activeSummary.isEmpty {
                statusSummary = "Đang chờ cuộc gọi (Zalo, Zoom, Teams, Meet, FPT Chat…)"
            } else {
                statusSummary = "Đang chờ cuộc gọi • Audio: \(detection.activeSummary.prefix(2).joined(separator: ", "))"
            }
            return
        }

        missedPollStreak = 0
        detectedLabel = label
        statusSummary = "Phát hiện: \(label) (đang bật Micro & Loa)"

        // Prevent repeated auto-starts/banners while the same call is ongoing
        guard Date().timeIntervalSince(lastSuggestedAt) > 45 else { return }

        if mode == .autoRecord {
            lastSuggestedAt = Date()
            showSuggestionBanner = false
            onAutoStartMeeting?(label)
        } else if mode == .suggest && !showSuggestionBanner {
            showSuggestionBanner = true
            lastSuggestedAt = Date()
            NotificationManager.shared.postBriefingNotification(
                title: "Phát hiện \(label) đang hoạt động",
                body: "Bấm để mở GODA Chat › GODA MiT và ghi biên bản cuộc họp."
            )
        }
    }

    // MARK: - 3-Layer Detection Core

    private static func detectCallContext() -> (callLabel: String?, activeSummary: [String]) {
        let procs = listAudioProcesses()
        let hwMicRunning = isDefaultDeviceRunning(input: true)
        let hwSpkRunning = isDefaultDeviceRunning(input: false)

        let summary: [String] = procs.map { p in
            let flags = [p.isInput ? "Mic" : nil, p.isOutput ? "Loa" : nil].compactMap { $0 }.joined(separator: "+")
            let display = p.appName.isEmpty ? p.bundleID : p.appName
            return "\(display) (\(flags))"
        }

        let inputProcs = procs.filter { $0.isInput }
        let anyOutputActive = hwSpkRunning || procs.contains(where: { $0.isOutput })

        // Layer 1 & 2A: Exact CoreAudio process inspection — catches ZaloCall even across mismatched devices!
        if !inputProcs.isEmpty && anyOutputActive {
            for proc in inputProcs {
                if let label = matchNativeCallApp(proc) {
                    return (label, summary)
                }
            }
            // Some macOS call helpers open output in ZaloCall while input is on a parent/child or AVConference daemon
            for proc in procs where proc.isOutput {
                if let label = matchNativeCallApp(proc), hwMicRunning {
                    return (label, summary)
                }
            }

            // Layer 2B: Browser using Mic + Output → inspect visible window titles to distinguish Meet/Zoom vs YouTube
            let browserInputs = inputProcs.filter { isBrowserProcess($0) }
            if !browserInputs.isEmpty {
                let titles = visibleBrowserWindowTitles()
                if !titles.isEmpty {
                    for title in titles {
                        let lower = title.lowercased()
                        if mediaBlockKeywords.contains(where: { lower.contains($0) }) { continue }
                        if let hit = browserCallKeywords.first(where: { lower.contains($0.needle) }) {
                            return (hit.label, summary)
                        }
                    }
                    return (nil, summary)
                }
                if procs.contains(where: { $0.isOutput && isBrowserProcess($0) }) {
                    return ("Cuộc gọi trình duyệt", summary)
                }
            }
        }

        // Layer 3: Fallback when process list is empty or mic/spk reported only at device level
        if procs.isEmpty && hwMicRunning && hwSpkRunning {
            let titles = visibleBrowserWindowTitles()
            for title in titles {
                let lower = title.lowercased()
                if mediaBlockKeywords.contains(where: { lower.contains($0) }) { continue }
                if let hit = browserCallKeywords.first(where: { lower.contains($0.needle) }) {
                    return (hit.label, summary)
                }
            }
            if let running = guessRunningNativeCallApp() {
                return (running, summary)
            }
            return ("Cuộc họp / Cuộc gọi", summary)
        }

        return (nil, summary)
    }

    static func snapshotActiveAudioSummary() -> [String] {
        listAudioProcesses().map { p in
            let flags = [p.isInput ? "Mic" : nil, p.isOutput ? "Loa" : nil].compactMap { $0 }.joined(separator: "+")
            let display = p.appName.isEmpty ? p.bundleID : p.appName
            return "\(display) (\(flags))"
        }
    }

    private static func listAudioProcesses() -> [AudioProc] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }

        let myPid = ProcessInfo.processInfo.processIdentifier
        var result: [AudioProc] = []
        for objID in ids where objID != kAudioObjectUnknown {
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(objID, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
                  pid > 0, pid != myPid else { continue }

            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var inVal: UInt32 = 0
            var u32Size = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(objID, &inAddr, 0, nil, &u32Size, &inVal)

            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var outVal: UInt32 = 0
            u32Size = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(objID, &outAddr, 0, nil, &u32Size, &outVal)

            guard inVal != 0 || outVal != 0 else { continue }

            var bundleStr = ""
            var bidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfStr: Unmanaged<CFString>?
            var cfSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(objID, &bidAddr, 0, nil, &cfSize, &cfStr) == noErr,
               let s = cfStr?.takeRetainedValue() as String? {
                bundleStr = s
            }
            let runningApp = NSRunningApplication(processIdentifier: pid)
            if bundleStr.isEmpty {
                bundleStr = runningApp?.bundleIdentifier ?? ""
            }
            let appName = runningApp?.localizedName ?? bundleStr
            result.append(AudioProc(
                pid: pid,
                bundleID: bundleStr.lowercased(),
                appName: appName,
                isInput: inVal != 0,
                isOutput: outVal != 0
            ))
        }
        return result
    }

    private static func visibleBrowserWindowTitles() -> [String] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var titles: [String] = []
        for win in list {
            let owner = (win[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            guard browserHints.contains(where: { owner.contains($0) }) else { continue }
            if let name = win[kCGWindowName as String] as? String,
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                titles.append(name)
            }
        }
        return titles
    }

    private static func matchNativeCallApp(_ proc: AudioProc) -> String? {
        let hay = "\(proc.bundleID) \(proc.appName.lowercased())"
        for item in nativeCallHints where hay.contains(item.needle) {
            return item.label
        }
        return nil
    }

    private static func isBrowserProcess(_ proc: AudioProc) -> Bool {
        let hay = "\(proc.bundleID) \(proc.appName.lowercased())"
        return browserHints.contains(where: { hay.contains($0) })
    }

    private static func guessRunningNativeCallApp() -> String? {
        let running = NSWorkspace.shared.runningApplications
        for app in running {
            let bid = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            for (needle, label) in nativeCallHints {
                if bid.contains(needle) || name.contains(needle) {
                    return label
                }
            }
        }
        return nil
    }

    private static func defaultDeviceID(input: Bool) -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
        return status == noErr ? dev : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func isDefaultDeviceRunning(input: Bool) -> Bool {
        let dev = defaultDeviceID(input: input)
        guard dev != AudioDeviceID(kAudioObjectUnknown) else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running)
        return status == noErr && running != 0
    }
}
