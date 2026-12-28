import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct SpeakerObservation {
    let elapsedSec: Double
    let speakerName: String
}

/// Clean-room Accessibility + Window Title Active Speaker Reader
/// (inspired by Fireflies `AccessibilityReaderMacOS` — strictly read-only metadata, zero screen recording needed!).
/// - Always extracts real meeting title / partner name from `Zalo Call - <Tên>`, `Google Meet`, `Zoom`, `Teams`, `Webex`.
/// - When macOS Accessibility permission is granted (`AXIsProcessTrusted()`), walks the call window's AX tree
///   to detect who is actively speaking (`is speaking`, `đang nói`, `active speaker`, etc.) across multi-person calls!
@MainActor
final class ActiveSpeakerReader: ObservableObject {
    static let shared = ActiveSpeakerReader()

    @Published var hasAccessibilityPermission: Bool = AXIsProcessTrusted()
    @Published var currentMeetingTitle: String? = nil
    @Published var currentRemoteSpeaker: String? = nil

    private var timer: Timer?
    private var timeline: [SpeakerObservation] = []
    private var startElapsedProvider: (() -> Double)?
    // Speaking-hold debounce (inspired by Fireflies `speakingHold` / `endedHoldSeconds`):
    // prevents active speaker label flickering during 1–2s pauses or brief coughs.
    private var pendingSpeakerName: String? = nil
    private var pendingSpeakerSince: Date = .distantPast
    private var lastObservedSpeakerAt: Date = .distantPast
    static let speakingHoldSeconds: TimeInterval = 2.0
    static let endedHoldSeconds: TimeInterval = 3.0

    private static let callProcessHints = [
        "zalocall", "zalo", "zoom", "teams", "com.microsoft.teams2", "webex", "messenger", "facetime", "discord", "slack", "fpt chat",
        "chrome", "safari", "edge", "arc", "brave", "firefox", "coccoc"
    ]

    static let uiBlacklist: Set<String> = [
        "mute", "unmute", "mute audio", "unmute audio", "computer audio muted", "computer audio unmuted",
        "closed caption", "closed caption subtitles", "subtitles", "captions", "microphone", "camera",
        "share", "share screen", "leave", "leave meeting", "end call", "participants", "reactions",
        "raise hand", "hand", "chat", "more options", "settings", "you", "bạn", "tôi"
    ]

    private init() {}

    func refreshPermission() {
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refreshPermission()
        }
    }

    func startTracking(elapsedProvider: @escaping () -> Double) {
        stopTracking()
        refreshPermission()
        startElapsedProvider = elapsedProvider
        timeline.removeAll()
        sampleNow()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleNow()
            }
        }
    }

    func stopTracking() {
        timer?.invalidate()
        timer = nil
        startElapsedProvider = nil
    }

    func resetTimeline() {
        timeline.removeAll()
        currentRemoteSpeaker = nil
        currentMeetingTitle = nil
        pendingSpeakerName = nil
        pendingSpeakerSince = .distantPast
        lastObservedSpeakerAt = .distantPast
    }

    /// Returns the best remote speaker name observed around timestamp `t` (in seconds),
    /// or `fallback` if none was detected.
    func remoteSpeaker(at seconds: Double, fallback: String = "Người bên kia") -> String {
        guard !timeline.isEmpty else {
            return currentRemoteSpeaker?.isEmpty == false ? currentRemoteSpeaker! : fallback
        }
        // Pick the latest observation at or before `seconds + 0.8s`
        var best: SpeakerObservation?
        for obs in timeline {
            if obs.elapsedSec <= seconds + 0.8 {
                best = obs
            } else {
                break
            }
        }
        return best?.speakerName ?? timeline.first?.speakerName ?? fallback
    }

    func sampleNow() {
        refreshPermission()
        let detected = Self.detectMeetingWindowAndPartner()
        if let title = detected.meetingTitle, !title.isEmpty {
            currentMeetingTitle = title
        }

        var foundSpeaker: String? = nil
        if hasAccessibilityPermission, let pid = detected.pid {
            foundSpeaker = Self.readActiveSpeakerFromAX(pid: pid)
        }
        if foundSpeaker == nil, let partner = detected.partnerName, !partner.isEmpty {
            foundSpeaker = partner
        }

        let now = Date()
        if let spk = foundSpeaker, !spk.isEmpty {
            lastObservedSpeakerAt = now
            // Debounce speaker flips via speakingHoldSeconds (Fireflies `speakingHold` parity)
            let acceptSpeaker: Bool
            if currentRemoteSpeaker == nil || currentRemoteSpeaker == spk {
                pendingSpeakerName = nil
                acceptSpeaker = true
            } else if pendingSpeakerName == spk {
                acceptSpeaker = now.timeIntervalSince(pendingSpeakerSince) >= Self.speakingHoldSeconds
            } else {
                pendingSpeakerName = spk
                pendingSpeakerSince = now
                // Fast-path when AX explicitly reports a direct Zalo partner title on first switch
                acceptSpeaker = (detected.partnerName == spk && timeline.isEmpty)
            }

            if acceptSpeaker {
                currentRemoteSpeaker = spk
                pendingSpeakerName = nil
                if let elapsed = startElapsedProvider?() {
                    if timeline.last?.speakerName != spk || (elapsed - (timeline.last?.elapsedSec ?? -10)) >= 4.0 {
                        timeline.append(SpeakerObservation(elapsedSec: elapsed, speakerName: spk))
                    }
                }
            }
        } else if now.timeIntervalSince(lastObservedSpeakerAt) > Self.endedHoldSeconds {
            pendingSpeakerName = nil
        }
    }

    static func parseMeetingTitleAndPartner(owner: String, windowTitle: String) -> (meetingTitle: String, partnerName: String?)? {
        let ownerLower = owner.lowercased()
        let name = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, callProcessHints.contains(where: { ownerLower.contains($0) }) else { return nil }

        let lower = name.lowercased()

        // Zalo Desktop Call: "Zalo Call - Thùy Dương GODA"
        if ownerLower.contains("zalocall") || lower.hasPrefix("zalo call") {
            let partner = name
                .replacingOccurrences(of: "Zalo Call - ", with: "")
                .replacingOccurrences(of: "Zalo Call – ", with: "")
                .replacingOccurrences(of: "Zalo Call", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (name, partner.isEmpty ? nil : partner)
        }

        // Google Meet
        if lower.contains("meet - ") || lower.contains("google meet") {
            let clean = name
                .replacingOccurrences(of: " - Google Chrome", with: "")
                .replacingOccurrences(of: " - Microsoft Edge", with: "")
                .replacingOccurrences(of: " — Mozilla Firefox", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (clean, nil)
        }

        // Zoom / Microsoft Teams (v1 & v2) / Webex
        if lower.contains("zoom meeting") || lower.contains("microsoft teams")
            || lower.contains("teams.cloud.microsoft") || lower.contains("teams.live.com")
            || lower.contains("webex") {
            return (name, nil)
        }
        return nil
    }

    /// Parses a speaker name out of AX title/description/value strings from Zoom, Teams, Meet, or ZaloCall.
    static func parseSpeakerName(from raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 96 else { return nil }
        let lower = text.lowercased()
        if uiBlacklist.contains(lower) || lower.contains("computer audio") || lower.contains("closed caption") {
            return nil
        }

        let speakerMarkers = ["is speaking", "đang nói", "talking", "active speaker", "đang phát biểu"]
        if let marker = speakerMarkers.first(where: { lower.contains($0) }) {
            if let range = text.range(of: marker, options: .caseInsensitive) {
                let before = String(text[..<range.lowerBound])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ,.-():•"))
                if before.count >= 2 && before.count <= 48 && !uiBlacklist.contains(before.lowercased()) {
                    return before
                }
            }
            let stripped = lower
                .replacingOccurrences(of: marker, with: "")
                .replacingOccurrences(of: "(", with: "")
                .replacingOccurrences(of: ")", with: "")
                .replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: ".", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if stripped.count >= 2 && stripped.count <= 48 && !uiBlacklist.contains(stripped) {
                return stripped.capitalized
            }
        }
        return nil
    }

    static func hasActiveCallWindow() -> Bool {
        detectMeetingWindowAndPartner().meetingTitle != nil
    }

    private static func detectMeetingWindowAndPartner() -> (pid: pid_t?, meetingTitle: String?, partnerName: String?) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return (nil, nil, nil)
        }

        for win in list {
            let owner = (win[kCGWindowOwnerName as String] as? String ?? "")
            let name = (win[kCGWindowName as String] as? String ?? "")
            let pid = (win[kCGWindowOwnerPID as String] as? pid_t)
            if let parsed = parseMeetingTitleAndPartner(owner: owner, windowTitle: name) {
                return (pid, parsed.meetingTitle, parsed.partnerName)
            }
        }
        return (nil, nil, nil)
    }

    /// Walks up to ~240 AX nodes in the active meeting window looking for explicit active-speaker cues
    /// (title, description, AND value — needed for Google Meet & Teams v2 live captions/badges!).
    /// Sets `AXEnhancedUserInterface = true` first so Electron/Chromium apps expose their full live AX tree.
    private static func readActiveSpeakerFromAX(pid: pid_t) -> String? {
        let appEl = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success ||
              AXUIElementCopyAttributeValue(appEl, kAXMainWindowAttribute as CFString, &winRef) == .success,
              let windowEl = winRef else {
            return nil
        }

        var queue: [(AXUIElement, Int)] = [(windowEl as! AXUIElement, 0)]
        var visited = 0
        let maxNodes = 240

        while !queue.isEmpty && visited < maxNodes {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if depth > 9 { continue }

            var titleRef: CFTypeRef?
            var descRef: CFTypeRef?
            var valueRef: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(node, kAXTitleAttribute as CFString, &titleRef)
            _ = AXUIElementCopyAttributeValue(node, kAXDescriptionAttribute as CFString, &descRef)
            _ = AXUIElementCopyAttributeValue(node, kAXValueAttribute as CFString, &valueRef)
            let candidates = [titleRef as? String, descRef as? String, valueRef as? String].compactMap { $0 }

            for raw in candidates {
                if let name = parseSpeakerName(from: raw) {
                    return name
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(20) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }
}
