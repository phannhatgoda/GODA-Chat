import AppKit
import CoreAudio
import Foundation

enum CallDetectMode: String, Codable, CaseIterable, Identifiable {
    case off = "Tắt"
    case suggest = "Gợi ý ghi âm"
    case autoRecord = "Tự động ghi âm"

    var id: String { rawValue }
}

/// Detects active calls / meetings via CoreAudio (both default mic & speaker running)
/// and running call apps — adapted cleanly from GODA Recorder.
@MainActor
final class MeetingDetector: ObservableObject {
    static let shared = MeetingDetector()

    @Published var detectedLabel: String? = nil
    @Published var showSuggestionBanner: Bool = false

    private var timer: Timer?
    private var lastSuggestedAt: Date = .distantPast
    var isCurrentlyRecording: (() -> Bool)?
    var detectModeProvider: (() -> CallDetectMode)?
    var onAutoStartMeeting: ((String) -> Void)?

    private static let callAppHints: [(needle: String, label: String)] = [
        ("us.zoom.xos", "Zoom"),
        ("zoom.us", "Zoom"),
        ("com.microsoft.teams", "Microsoft Teams"),
        ("cisco-systems.spark", "Webex"),
        ("com.vng.zalo", "Zalo Call"),
        ("com.facebook.archon", "Messenger Call"),
        ("com.apple.facetime", "FaceTime"),
        ("com.hnc.discord", "Discord"),
        ("com.tinyspeck.slackmacgap", "Slack Huddle"),
    ]

    private init() {}

    func startMonitoring() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkNow()
            }
        }
    }

    func dismissBanner() {
        showSuggestionBanner = false
        lastSuggestedAt = Date()
    }

    private func checkNow() {
        let mode = detectModeProvider?() ?? .suggest
        guard mode != .off else {
            showSuggestionBanner = false
            detectedLabel = nil
            return
        }
        // Ignore our own microphone usage when GODA MiT is already recording!
        if isCurrentlyRecording?() == true {
            showSuggestionBanner = false
            return
        }

        let micRunning = Self.isDefaultDeviceRunning(input: true)
        let spkRunning = Self.isDefaultDeviceRunning(input: false)

        guard micRunning && spkRunning else {
            detectedLabel = nil
            showSuggestionBanner = false
            return
        }

        let label = Self.guessActiveMeetingApp() ?? "Cuộc họp / Cuộc gọi"
        detectedLabel = label

        // Cooldown 2 minutes so banner doesn't spam after user dismisses it
        guard Date().timeIntervalSince(lastSuggestedAt) > 120 else { return }

        if mode == .autoRecord {
            lastSuggestedAt = Date()
            onAutoStartMeeting?(label)
        } else if mode == .suggest && !showSuggestionBanner {
            showSuggestionBanner = true
            lastSuggestedAt = Date()
            NotificationManager.shared.postBriefingNotification(
                title: "Phát hiện \(label) đang hoạt động",
                body: "Cả Micro & Loa đang bật — mở GODA Chat › GODA MiT để ghi biên bản tự động."
            )
        }
    }

    private static func guessActiveMeetingApp() -> String? {
        let running = NSWorkspace.shared.runningApplications
        for app in running {
            let bid = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            for (needle, label) in callAppHints {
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
