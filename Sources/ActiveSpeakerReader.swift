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

    private static let callProcessHints = [
        "zalocall", "zalo", "zoom", "teams", "webex", "messenger", "facetime", "discord", "slack", "fpt chat",
        "chrome", "safari", "edge", "arc", "brave", "firefox", "coccoc"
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

        if let spk = foundSpeaker, !spk.isEmpty {
            currentRemoteSpeaker = spk
            if let elapsed = startElapsedProvider?() {
                if timeline.last?.speakerName != spk || (elapsed - (timeline.last?.elapsedSec ?? -10)) >= 4.0 {
                    timeline.append(SpeakerObservation(elapsedSec: elapsed, speakerName: spk))
                }
            }
        }
    }

    private static func detectMeetingWindowAndPartner() -> (pid: pid_t?, meetingTitle: String?, partnerName: String?) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return (nil, nil, nil)
        }

        for win in list {
            let owner = (win[kCGWindowOwnerName as String] as? String ?? "")
            let ownerLower = owner.lowercased()
            let name = (win[kCGWindowName as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let pid = (win[kCGWindowOwnerPID as String] as? pid_t)
            guard !name.isEmpty, callProcessHints.contains(where: { ownerLower.contains($0) }) else { continue }

            let lower = name.lowercased()

            // Zalo Desktop Call: "Zalo Call - Thùy Dương GODA"
            if ownerLower.contains("zalocall") || lower.hasPrefix("zalo call") {
                let partner = name
                    .replacingOccurrences(of: "Zalo Call - ", with: "")
                    .replacingOccurrences(of: "Zalo Call – ", with: "")
                    .replacingOccurrences(of: "Zalo Call", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (pid, name, partner.isEmpty ? nil : partner)
            }

            // Google Meet
            if lower.contains("meet - ") || lower.contains("google meet") {
                let clean = name.replacingOccurrences(of: " - Google Chrome", with: "")
                    .replacingOccurrences(of: " - Microsoft Edge", with: "")
                    .replacingOccurrences(of: " — Mozilla Firefox", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (pid, clean, nil)
            }

            // Zoom / Teams / Webex
            if lower.contains("zoom meeting") || lower.contains("microsoft teams") || lower.contains("webex") {
                return (pid, name, nil)
            }
        }
        return (nil, nil, nil)
    }

    /// Walks up to ~220 AX nodes in the active meeting window looking for explicit active-speaker cues.
    /// Sets `AXEnhancedUserInterface = true` first so Electron/Chromium apps (Zoom, Teams, Chrome Meet, ZaloCall)
    /// expose their full live accessibility tree (learned from Fireflies AccessibilityReaderMacOS!).
    private static func readActiveSpeakerFromAX(pid: pid_t) -> String? {
        let appEl = AXUIElementCreateApplication(pid)
        // Enable enhanced AX tree on Electron/Chromium apps (ignored harmlessly by native apps)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success ||
              AXUIElementCopyAttributeValue(appEl, kAXMainWindowAttribute as CFString, &winRef) == .success,
              let windowEl = winRef else {
            return nil
        }

        var queue: [(AXUIElement, Int)] = [(windowEl as! AXUIElement, 0)]
        var visited = 0
        let maxNodes = 220
        let speakerMarkers = ["is speaking", "đang nói", "talking", "active speaker", "đang phát biểu"]
        let uiBlacklist = [
            "mute audio", "unmute audio", "computer audio muted", "computer audio unmuted",
            "closed caption", "subtitles", "microphone", "camera", "share screen",
            "leave meeting", "end call", "participants", "reactions", "you"
        ]

        while !queue.isEmpty && visited < maxNodes {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if depth > 8 { continue }

            var titleRef: CFTypeRef?
            var descRef: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(node, kAXTitleAttribute as CFString, &titleRef)
            _ = AXUIElementCopyAttributeValue(node, kAXDescriptionAttribute as CFString, &descRef)
            let candidates = [titleRef as? String, descRef as? String].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }

            for text in candidates where !text.isEmpty && text.count <= 90 {
                let lower = text.lowercased()
                if uiBlacklist.contains(where: { lower == $0 || lower.contains("computer audio") }) { continue }
                if let marker = speakerMarkers.first(where: { lower.contains($0) }) {
                    let stripped = lower
                        .replacingOccurrences(of: marker, with: "")
                        .replacingOccurrences(of: "(", with: "")
                        .replacingOccurrences(of: ")", with: "")
                        .replacingOccurrences(of: ",", with: "")
                        .replacingOccurrences(of: ".", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if stripped.count >= 2 && stripped.count <= 48 && !uiBlacklist.contains(stripped) {
                        if let range = text.range(of: marker, options: .caseInsensitive) {
                            let orig = String(text[..<range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.-()"))
                            if orig.count >= 2 && !uiBlacklist.contains(orig.lowercased()) { return orig }
                        }
                        return stripped.capitalized
                    }
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(18) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }
}
