import AppKit
import Foundation
import IOKit.pwr_mgt
import SwiftUI
import WebKit

// MARK: - macOS System Anti-Sleep Guard (IOKit IOPMAssertion + ProcessInfo Activity)

@MainActor
final class SystemSleepGuard: ObservableObject {
    static let shared = SystemSleepGuard()

    @Published private(set) var isPreventingSleep: Bool = false
    @Published private(set) var activeReasonLabel: String = ""

    private var recordingActive: Bool = false
    private var botMeetingActive: Bool = false
    private var standbyMeetingTitle: String? = nil
    private var standbyMeetingTimeText: String = ""

    private var systemAssertionID: IOPMAssertionID = 0
    private var displayAssertionID: IOPMAssertionID = 0
    private var activityToken: NSObjectProtocol? = nil

    private init() {}

    func setRecordingActive(_ active: Bool) {
        guard recordingActive != active else { return }
        recordingActive = active
        reconcileAssertions()
    }

    func setBotMeetingActive(_ active: Bool) {
        guard botMeetingActive != active else { return }
        botMeetingActive = active
        reconcileAssertions()
    }

    /// Arms or disarms standby anti-sleep whenever an upcoming auto-join / absent-mode meeting is within 16 hours.
    func updateScheduledStandby(meetings: [ScheduledMeeting], enabled: Bool, now: Date = Date()) {
        guard enabled else {
            if standbyMeetingTitle != nil {
                standbyMeetingTitle = nil
                standbyMeetingTimeText = ""
                reconcileAssertions()
            }
            return
        }
        let horizon = now.addingTimeInterval(16 * 3600)
        let armed = meetings
            .filter {
                $0.status == .upcoming
                && ($0.autoOpenAndRecord || $0.attendeeAbsentAutoBrief)
                && !$0.autoStarted
                && $0.startAt >= now.addingTimeInterval(-180)
                && $0.startAt <= horizon
            }
            .sorted { $0.startAt < $1.startAt }
            .first

        if let next = armed {
            let df = DateFormatter()
            df.dateFormat = "HH:mm"
            let timeStr = df.string(from: next.startAt)
            if standbyMeetingTitle != next.title || standbyMeetingTimeText != timeStr {
                standbyMeetingTitle = next.title
                standbyMeetingTimeText = timeStr
                reconcileAssertions()
            }
        } else if standbyMeetingTitle != nil {
            standbyMeetingTitle = nil
            standbyMeetingTimeText = ""
            reconcileAssertions()
        }
    }

    private func reconcileAssertions() {
        let needsActiveMeetingLock = recordingActive || botMeetingActive
        let needsStandbyLock = (standbyMeetingTitle != nil)
        let shouldPreventSystem = needsActiveMeetingLock || needsStandbyLock
        let shouldPreventDisplay = needsActiveMeetingLock

        // 1) System idle sleep assertion (keeps Mac awake & timers firing even if display dims)
        if shouldPreventSystem && systemAssertionID == 0 {
            var id: IOPMAssertionID = 0
            let reason = "GODA MiT đang ghi âm hoặc chờ giờ tự vào họp" as CFString
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &id
            )
            if status == kIOReturnSuccess {
                systemAssertionID = id
            }
        } else if !shouldPreventSystem && systemAssertionID != 0 {
            IOPMAssertionRelease(systemAssertionID)
            systemAssertionID = 0
        }

        // 2) Display idle sleep assertion during active recording / auto-join (keeps WebKit WebRTC audio unthrottled!)
        if shouldPreventDisplay && displayAssertionID == 0 {
            var id: IOPMAssertionID = 0
            let reason = "GODA MiT đang trong phòng họp tự động" as CFString
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &id
            )
            if status == kIOReturnSuccess {
                displayAssertionID = id
            }
        } else if !shouldPreventDisplay && displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }

        // 3) ProcessInfo Activity disables App Nap so 30s scheduler timer fires reliably on time
        if shouldPreventSystem && activityToken == nil {
            let opts: ProcessInfo.ActivityOptions = shouldPreventDisplay
                ? [.idleSystemSleepDisabled, .idleDisplaySleepDisabled, .userInitiated, .suddenTerminationDisabled]
                : [.idleSystemSleepDisabled, .userInitiated]
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: opts,
                reason: "GODA MiT Meeting Auto-Join & Recorder"
            )
        } else if !shouldPreventSystem, let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }

        isPreventingSleep = shouldPreventSystem
        if needsActiveMeetingLock {
            activeReasonLabel = botMeetingActive
                ? "Đang chống ngủ máy (Phòng họp tự động đang chạy)"
                : "Đang chống ngủ máy (Đang ghi âm cuộc họp)"
        } else if let title = standbyMeetingTitle {
            activeReasonLabel = "Đang chống ngủ chờ họp \(standbyMeetingTimeText) • \(String(title.prefix(28)))"
        } else {
            activeReasonLabel = ""
        }
    }

    func releaseAll() {
        recordingActive = false
        botMeetingActive = false
        standbyMeetingTitle = nil
        standbyMeetingTimeText = ""
        reconcileAssertions()
    }
}

// MARK: - Pure Unit-Testable Auto-Join Engine (URL Rewriting, Scheme Guard & JS Builders)

enum BotMeetingPlatform: String, Equatable, Codable {
    case webex = "Webex"
    case googleMeet = "Google Meet"
    case msTeams = "Microsoft Teams"
    case zoom = "Zoom"
    case onMeeting = "OnMeeting / Jitsi"
    case generic = "Trực tuyến"
}

enum AutoJoinBotPhase: String, Equatable {
    case idle = "Chưa chạy"
    case setupLogin = "Chế độ đăng nhập sẵn"
    case loading = "Đang mở trang phòng họp…"
    case dismissing = "Đang chọn vào bằng trình duyệt…"
    case fillingGuest = "Đang điền tên hiển thị…"
    case mutingAV = "Đang tắt Mic & Camera…"
    case joining = "Đang bấm Tham gia phòng họp…"
    case waitingLobby = "Đang chờ chủ trì duyệt vào phòng…"
    case inMeeting = "Đã vào phòng họp & đang nghe"
    case ended = "Cuộc họp đã kết thúc"
    case failed = "Cần thao tác tay"
}

struct AutoJoinStepResult: Decodable, Equatable {
    let phase: String
    let action: String
    let detail: String
    let inMeeting: Bool
    let ended: Bool
    let participantCount: Int?
}

enum MeetingAutoJoinEngine {
    /// Deterministic WKWebsiteDataStore identifier so Webex / Google / Teams SSO cookies persist permanently.
    static let persistentBotStoreUUID = UUID(uuidString: "A070B071-60DA-4C47-9A11-60DA0000B071")!

    /// Custom desktop app launcher schemes that MUST be blocked inside the Auto-Join Bot WebView
    /// so macOS never pops up "Open Cisco Webex?" / "Open Zoom?" and traps unattended joining.
    static let blockedExternalSchemes: Set<String> = [
        "wbx", "webex", "webexcisco", "cisco-webex", "ciscospark",
        "zoommtg", "zoomus", "zoomphonecall",
        "msteams", "ms-teams", "skype", "sfb", "zalo", "zalocall"
    ]

    static func shouldBlockExternalAppScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data" {
            return false
        }
        return blockedExternalSchemes.contains(scheme)
    }

    static func detectPlatform(from url: URL) -> BotMeetingPlatform {
        let host = (url.host ?? "").lowercased()
        let full = url.absoluteString.lowercased()
        if host.contains("webex.com") || full.contains("webex.com/") { return .webex }
        if host.contains("meet.google.com") { return .googleMeet }
        if host.contains("teams.microsoft.com") || host.contains("teams.live.com") { return .msTeams }
        if host.contains("zoom.us") || host.contains("zoom.com") { return .zoom }
        if host.contains("onmeeting") || host.contains("meet.jit.si") || host.contains("meet.fpt") { return .onMeeting }
        return .generic
    }

    /// Rewrites native-app redirect URLs into browser-native web-client URLs where supported.
    /// - Zoom `/j/<id>?pwd=...` -> `/wc/join/<id>?pwd=...` (Zoom Web Client directly!)
    /// - Webex / Google Meet / Teams / OnMeeting preserved cleanly (with custom scheme launch blocked).
    static func normalizeWebClientURL(_ rawURL: String) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = comps.host?.lowercased(), !host.isEmpty else {
            return nil
        }

        // Zoom: rewrite /j/<meetingID> -> /wc/join/<meetingID> to bypass desktop app prompt
        if (host.contains("zoom.us") || host.contains("zoom.com")),
           let rx = try? NSRegularExpression(pattern: #"^/j/([0-9]+)(?:/.*)?$"#),
           let match = rx.firstMatch(in: comps.path, range: NSRange(comps.path.startIndex..<comps.path.endIndex, in: comps.path)),
           let idRange = Range(match.range(at: 1), in: comps.path) {
            let meetingID = String(comps.path[idRange])
            comps.path = "/wc/join/\(meetingID)"
        }

        return comps.url
    }

    /// Escapes a Swift string safely into a JS double-quoted string literal.
    static func jsStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return "\"\(escaped)\""
    }

    /// Injected at `.atDocumentStart` ONLY during Absent Mode (`Họp thay`):
    /// 1) Replaces `getUserMedia` with a silent audio track + 2x2 black video track so:
    ///    - Real webcam LED NEVER turns on while the user is away (100% privacy)
    ///    - Room noise NEVER leaks into the meeting
    ///    - Bluetooth headsets NEVER drop into 16 kHz HFP "dinosaur roar" mode
    ///    - Webex/Meet/Teams NEVER stall on a blocking "Permission Denied" dialog!
    /// 2) Stubs `alert`/`confirm`/`beforeunload` so browser dialogs never freeze unattended automation.
    static func buildAbsentMediaShimJS() -> String {
        return """
        (function() {
          if (window.__GODA_ABSENT_SHIM__) return;
          window.__GODA_ABSENT_SHIM__ = true;

          // Prevent native alert/confirm/beforeunload modals from blocking unattended join/leave
          try {
            window.alert = function() {};
            window.confirm = function() { return true; };
            window.onbeforeunload = null;
          } catch (_) {}

          function makeSilentAudioTrack() {
            try {
              const Ctx = window.AudioContext || window.webkitAudioContext;
              if (!Ctx) return null;
              const ctx = new Ctx();
              const osc = ctx.createOscillator();
              const gain = ctx.createGain();
              gain.gain.value = 0.0;
              const dst = ctx.createMediaStreamDestination();
              osc.connect(gain);
              gain.connect(dst);
              osc.start();
              const track = dst.stream.getAudioTracks()[0];
              if (track) track.enabled = false;
              return track || null;
            } catch (_) {
              return null;
            }
          }

          function makeBlankVideoTrack() {
            try {
              const canvas = document.createElement('canvas');
              canvas.width = 2;
              canvas.height = 2;
              const c2d = canvas.getContext('2d');
              if (c2d) {
                c2d.fillStyle = '#000000';
                c2d.fillRect(0, 0, 2, 2);
              }
              const stream = canvas.captureStream ? canvas.captureStream(1) : null;
              const track = stream ? stream.getVideoTracks()[0] : null;
              if (track) track.enabled = false;
              return track || null;
            } catch (_) {
              return null;
            }
          }

          try {
            if (!navigator.mediaDevices) {
              Object.defineProperty(navigator, 'mediaDevices', { value: {}, configurable: true });
            }
            const origGUM = navigator.mediaDevices.getUserMedia
              ? navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices)
              : null;

            navigator.mediaDevices.getUserMedia = async function(constraints) {
              const wantsAudio = !!(constraints && constraints.audio);
              const wantsVideo = !!(constraints && constraints.video);
              const stream = new MediaStream();
              if (wantsAudio) {
                const at = makeSilentAudioTrack();
                if (at) stream.addTrack(at);
              }
              if (wantsVideo) {
                const vt = makeBlankVideoTrack();
                if (vt) stream.addTrack(vt);
              }
              if (stream.getTracks().length > 0) {
                return stream;
              }
              if (origGUM) return origGUM(constraints);
              return stream;
            };
          } catch (_) {}
        })();
        """
    }

    /// Multi-platform Auto-Join state machine JS (Webex / Google Meet / MS Teams / Zoom / OnMeeting / Jitsi).
    /// Pierces Shadow DOM (`el.shadowRoot`) AND same-origin `<iframe>`s (required for `ftimeeting.webex.com`!).
    static func buildAutoJoinStepJS(
        platform: BotMeetingPlatform,
        displayName: String,
        email: String,
        absentMode: Bool,
        autoMuteAV: Bool
    ) -> String {
        let safeName = jsStringLiteral(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "GODA MiT Assistant" : displayName)
        let safeEmail = jsStringLiteral(email.trimmingCharacters(in: .whitespacesAndNewlines))
        let safePlatform = jsStringLiteral(platform.rawValue)
        let absentFlag = absentMode ? "true" : "false"
        let muteFlag = autoMuteAV ? "true" : "false"

        return """
        (function() {
          const PLATFORM = \(safePlatform);
          const BOT_NAME = \(safeName);
          const BOT_EMAIL = \(safeEmail);
          const ABSENT_MODE = \(absentFlag);
          const AUTO_MUTE_AV = \(muteFlag);

          function collectDocuments(rootDoc, out, depth) {
            if (!rootDoc || depth > 4) return;
            out.push(rootDoc);
            try {
              const iframes = rootDoc.querySelectorAll('iframe');
              for (const fr of iframes) {
                try {
                  if (fr.contentDocument && fr.contentDocument !== rootDoc) {
                    collectDocuments(fr.contentDocument, out, depth + 1);
                  }
                } catch (_) {}
              }
            } catch (_) {}
          }

          function queryAllDeep(selector) {
            const docs = [];
            collectDocuments(document, docs, 0);
            const results = [];
            const seen = new Set();

            function walkRoot(root, depth) {
              if (!root || depth > 8) return;
              try {
                const found = root.querySelectorAll(selector);
                for (const el of found) {
                  if (!seen.has(el)) {
                    seen.add(el);
                    results.push(el);
                  }
                }
                const allEls = root.querySelectorAll('*');
                for (const el of allEls) {
                  if (el.shadowRoot) {
                    walkRoot(el.shadowRoot, depth + 1);
                  }
                }
              } catch (_) {}
            }

            for (const d of docs) {
              walkRoot(d, 0);
            }
            return results;
          }

          function isVisible(el) {
            if (!el) return false;
            try {
              const style = window.getComputedStyle(el);
              if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') < 0.05) {
                return false;
              }
              const r = el.getBoundingClientRect();
              return r.width >= 6 && r.height >= 6;
            } catch (_) {
              return false;
            }
          }

          function labelOf(el) {
            if (!el) return '';
            const visibleTxt = (el.innerText || el.textContent || '').trim();
            const rawParts = [
              el.getAttribute && el.getAttribute('aria-label'),
              el.getAttribute && el.getAttribute('title'),
              el.getAttribute && el.getAttribute('data-test'),
              el.getAttribute && el.getAttribute('data-tid'),
              el.getAttribute && el.getAttribute('data-tooltip'),
              visibleTxt
            ].filter(Boolean).map(s => String(s).replace(/\\s+/g, ' ').trim()).filter(Boolean);
            const deduped = [];
            for (const p of rawParts) {
              if (!deduped.some(d => d.toLowerCase() === p.toLowerCase())) deduped.push(p);
            }
            return deduped.join(' ').trim();
          }

          function isDisabled(el) {
            return !!(el.disabled || (el.getAttribute && el.getAttribute('aria-disabled') === 'true'));
          }

          function safeClick(el) {
            try { el.scrollIntoView({ block: 'center', inline: 'center' }); } catch (_) {}
            try { el.focus(); } catch (_) {}
            try { el.click(); return true; } catch (_) {}
            try {
              el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }));
              return true;
            } catch (_) {
              return false;
            }
          }

          function setNativeValue(input, val) {
            try {
              const proto = input.tagName === 'TEXTAREA'
                ? window.HTMLTextAreaElement.prototype
                : window.HTMLInputElement.prototype;
              const desc = Object.getOwnPropertyDescriptor(proto, 'value');
              if (desc && desc.set) {
                desc.set.call(input, val);
              } else {
                input.value = val;
              }
              input.dispatchEvent(new Event('input', { bubbles: true }));
              input.dispatchEvent(new Event('change', { bubbles: true }));
              input.dispatchEvent(new KeyboardEvent('keyup', { bubbles: true, key: 'a' }));
              return true;
            } catch (_) {
              return false;
            }
          }

          function allBodyTextLower() {
            const docs = [];
            collectDocuments(document, docs, 0);
            let txt = '';
            for (const d of docs) {
              try { txt += ' ' + ((d.body && d.body.innerText) || ''); } catch (_) {}
            }
            return txt.replace(/\\s+/g, ' ').toLowerCase();
          }

          const bodyText = allBodyTextLower();
          const clickables = queryAllDeep('button, a, [role="button"], input[type="submit"], md-button, mdc-button')
            .filter(el => isVisible(el) && !isDisabled(el));

          // 0) Detect meeting ended banners / feedback / post-meeting redirect URLs FIRST
          const endedPhrases = [
            'the meeting has ended',
            'meeting has ended',
            'this meeting has ended',
            'this meeting has been ended',
            'the host has ended',
            'host has ended this meeting',
            'host has ended the meeting',
            'you left the meeting',
            'you have left the meeting',
            "you've left",
            'you have been disconnected',
            "you've been disconnected",
            'removed from the meeting',
            'thank you for attending',
            'rate your meeting',
            'rate the meeting',
            'how was the audio',
            'how was your meeting',
            'join another meeting',
            'return to home',
            'back to home',
            'cuộc họp đã kết thúc',
            'cuộc họp này đã kết thúc',
            'bạn đã rời khỏi cuộc họp',
            'chủ trì đã kết thúc',
            'cuộc gọi đã kết thúc',
            'bạn đã bị xóa khỏi cuộc họp',
            'đánh giá cuộc họp',
            'chất lượng cuộc họp',
            'tham gia cuộc họp khác',
            'quay lại trang chủ'
          ];
          const curHrefLower = (window.location && window.location.href ? window.location.href : '').toLowerCase();
          const hasEndedURL = /\\/(postmeeting|post-meeting|feedback|survey|meeting-ended|call-ended|bye)(\\/|\\?|$)/.test(curHrefLower);
          const hasEndedBanner = hasEndedURL || endedPhrases.some(p => bodyText.includes(p));

          // 1) Detect if already IN MEETING (visible Leave / End / Hang-up control)
          const leaveBtn = clickables.find(el => {
            const l = labelOf(el).toLowerCase();
            if (!l) return false;
            return (
              l.includes('leave call') ||
              l.includes('leave meeting') ||
              l.includes('leave room') ||
              l.includes('call-hangup') ||
              l.includes('hang up') ||
              l.includes('hangup') ||
              l.includes('rời khỏi cuộc gọi') ||
              l.includes('rời khỏi cuộc họp') ||
              l.includes('rời phòng') ||
              l.includes('kết thúc cuộc gọi') ||
              l === 'leave' ||
              l === 'rời khỏi' ||
              (el.getAttribute && (
                (el.getAttribute('data-tid') || '').toLowerCase().includes('hangup') ||
                (el.getAttribute('data-test') || '').toLowerCase().includes('leave') ||
                (el.getAttribute('data-tooltip') || '').toLowerCase().includes('leave call')
              ))
            );
          });

          // 1b) Detect Webex / Meet / Teams in-meeting UI even when the bottom Leave toolbar auto-hides!
          const hasMeetingInfoBtn = clickables.some(el => {
            const l = labelOf(el).toLowerCase();
            return l === 'meeting info' || l.includes('meeting info') || l.includes('thông tin cuộc họp')
              || (el.getAttribute && (el.getAttribute('data-test') || '').toLowerCase().includes('meeting-info'));
          });
          const hasLayoutBtn = clickables.some(el => {
            const l = labelOf(el).toLowerCase();
            return l === 'layout' || l.includes('change layout') || l === 'bố cục'
              || (el.getAttribute && (el.getAttribute('data-test') || '').toLowerCase().includes('layout'));
          });
          const hasSharedContentBanner = bodyText.includes("'s shared content")
            || bodyText.includes('viewing ') && bodyText.includes('shared content')
            || bodyText.includes('đang xem nội dung chia sẻ')
            || bodyText.includes('is presenting')
            || bodyText.includes('đang trình bày');
          const hasInMeetingChrome = !!leaveBtn || (hasMeetingInfoBtn && hasLayoutBtn) || (hasSharedContentBanner && (hasLayoutBtn || hasMeetingInfoBtn));

          // Estimate visible participant count if shown
          let participantCount = null;
          try {
            const pMatch = bodyText.match(/(?:participants?|người tham gia|attendees?|people)\\s*[:\\(]?\\s*(\\d{1,4})/);
            if (pMatch) participantCount = parseInt(pMatch[1], 10);
            if (participantCount === null) {
              const pBtn = clickables.find(el => {
                const l = labelOf(el).toLowerCase();
                return (l.includes('participant') || l.includes('người tham gia') || l.includes('show everyone') || l.includes('hiển thị mọi người'));
              });
              if (pBtn) {
                const m = labelOf(pBtn).match(/\\b(\\d{1,4})\\b/);
                if (m) participantCount = parseInt(m[1], 10);
              }
            }
          } catch (_) {}

          if (hasInMeetingChrome && !hasEndedBanner) {
            // While in meeting in absent mode, ensure mic/cam remain muted if somehow unmuted
            if (ABSENT_MODE && AUTO_MUTE_AV && !window.__GODA_IN_MEETING_MUTED__) {
              window.__GODA_IN_MEETING_MUTED__ = true;
              const liveMute = clickables.find(el => {
                const l = labelOf(el).toLowerCase();
                const isMutedAttr = el.getAttribute && (el.getAttribute('data-is-muted') === 'true' || el.getAttribute('aria-pressed') === 'true');
                if (isMutedAttr) return false;
                return (l.includes('turn off microphone') || l.includes('tắt micrô') || l === 'mute' || l.startsWith('mute ') || l === 'tắt tiếng' || l.startsWith('tắt tiếng '));
              });
              if (liveMute) safeClick(liveMute);
            }
            return JSON.stringify({
              phase: 'in_meeting',
              action: 'monitoring',
              detail: 'Đã vào phòng họp (' + PLATFORM + ')',
              inMeeting: true,
              ended: false,
              participantCount: participantCount
            });
          }

          if (hasEndedBanner) {
            return JSON.stringify({
              phase: 'ended',
              action: 'ended',
              detail: 'Phát hiện thông báo cuộc họp đã kết thúc',
              inMeeting: false,
              ended: true,
              participantCount: 0
            });
          }

          // 2) Detect waiting in lobby / waiting for host to admit
          const lobbyPhrases = [
            'waiting for the host',
            'waiting for host',
            'asking to be let in',
            'someone will let you in',
            'wait in the lobby',
            'đang chờ người tổ chức',
            'đang chờ chủ trì',
            'đang yêu cầu tham gia',
            'sẽ sớm cho bạn vào',
            'phòng chờ'
          ];
          if (lobbyPhrases.some(p => bodyText.includes(p))) {
            return JSON.stringify({
              phase: 'waiting_lobby',
              action: 'wait',
              detail: 'Đang chờ chủ trì mở phòng / duyệt vào',
              inMeeting: false,
              ended: false,
              participantCount: null
            });
          }

          // 3) Dismiss "Open Desktop App" / "Join from your browser" / cookie banners
          const browserLaunchPatterns = [
            'join from your browser',
            'join from this browser',
            'join from browser',
            'use web app',
            'launch web app',
            'continue on this browser',
            'continue in browser',
            'stay on web',
            'tham gia từ trình duyệt',
            'tiếp tục trên trình duyệt',
            'mở trên trình duyệt',
            'dùng bản web',
            'tiếp tục mà không cần tải',
            'join without downloading'
          ];
          const browserLaunchBtn = clickables.find(el => {
            const l = labelOf(el).toLowerCase();
            return browserLaunchPatterns.some(p => l.includes(p));
          });
          if (browserLaunchBtn) {
            safeClick(browserLaunchBtn);
            return JSON.stringify({
              phase: 'dismissing',
              action: 'click_browser_launch',
              detail: labelOf(browserLaunchBtn).slice(0, 60),
              inMeeting: false,
              ended: false,
              participantCount: null
            });
          }

          const cookieOrDismissPatterns = [
            'accept all', 'accept cookies', 'chấp nhận tất cả', 'chấp nhận',
            'got it', 'đã hiểu', 'continue without audio and video',
            'tiếp tục mà không cần micrô', 'allow microphone', 'skip', 'bỏ qua'
          ];
          const dismissBtn = clickables.find(el => {
            const l = labelOf(el).toLowerCase();
            return cookieOrDismissPatterns.some(p => l === p || (l.length < 48 && l.includes(p)));
          });
          if (dismissBtn) {
            safeClick(dismissBtn);
            return JSON.stringify({
              phase: 'dismissing',
              action: 'click_dismiss',
              detail: labelOf(dismissBtn).slice(0, 60),
              inMeeting: false,
              ended: false,
              participantCount: null
            });
          }

          // 4) Fill Guest Name & optional Email inputs on pre-join lobby if empty
          const inputs = queryAllDeep('input[type="text"], input[type="email"], input:not([type])')
            .filter(el => isVisible(el) && !el.disabled && !el.readOnly);
          let filledAny = false;
          for (const inp of inputs) {
            const hint = [
              inp.getAttribute('placeholder'),
              inp.getAttribute('aria-label'),
              inp.getAttribute('name'),
              inp.id
            ].filter(Boolean).join(' ').toLowerCase();
            const curVal = (inp.value || '').trim();
            if (!curVal && (hint.includes('name') || hint.includes('tên') || hint.includes('display') || hint.includes('guest'))) {
              if (setNativeValue(inp, BOT_NAME)) filledAny = true;
            } else if (!curVal && BOT_EMAIL && (inp.type === 'email' || hint.includes('email') || hint.includes('mail'))) {
              if (setNativeValue(inp, BOT_EMAIL)) filledAny = true;
            }
          }
          if (filledAny) {
            return JSON.stringify({
              phase: 'filling_guest',
              action: 'filled_name',
              detail: 'Đã điền tên: ' + BOT_NAME,
              inMeeting: false,
              ended: false,
              participantCount: null
            });
          }

          // 5) Mute Mic & Turn Off Camera on lobby screen (ONLY when currently unmuted!)
          if (AUTO_MUTE_AV) {
            const unmutedControl = clickables.find(el => {
              if (el.dataset && el.dataset.godaMutedOnce) return false;
              const l = labelOf(el).toLowerCase();
              if (!l || l.length > 80) return false;
              // Never click if already muted / stopped
              if (l.includes('unmute') || l.includes('bật tiếng') || l.includes('turn on') || l.includes('bật mic') || l.includes('bật máy ảnh') || l.includes('bật camera') || l.includes('start video') || l.includes('start my video')) {
                return false;
              }
              const dataMuted = el.getAttribute && el.getAttribute('data-is-muted');
              if (dataMuted === 'true') return false;
              const ariaPressed = el.getAttribute && el.getAttribute('aria-pressed');
              if (ariaPressed === 'true' && (l.includes('mute') || l.includes('tắt'))) return false;

              return (
                l.includes('turn off microphone') ||
                l.includes('turn off camera') ||
                l.includes('tắt micrô') ||
                l.includes('tắt máy ảnh') ||
                l.includes('tắt camera') ||
                l.includes('stop video') ||
                l.includes('stop my video') ||
                l.includes('dừng video') ||
                l === 'mute' ||
                l === 'mute my microphone' ||
                l.startsWith('mute ') ||
                l === 'tắt tiếng' ||
                l.startsWith('tắt tiếng ')
              );
            });
            if (unmutedControl) {
              if (unmutedControl.dataset) unmutedControl.dataset.godaMutedOnce = '1';
              safeClick(unmutedControl);
              return JSON.stringify({
                phase: 'muting_av',
                action: 'muted_control',
                detail: labelOf(unmutedControl).slice(0, 60),
                inMeeting: false,
                ended: false,
                participantCount: null
              });
            }
          }

          // 6) Click primary Join / Next button
          const joinExclude = ['download', 'install', 'tải xuống', 'cài đặt', 'cancel', 'hủy', 'sign up', 'đăng ký', 'browser', 'trình duyệt', 'app'];
          const joinSelectors = [
            'button[data-test="join-button"]',
            'button[data-tid="prejoin-join-button"]',
            '#interstitial_join_btn',
            'button#joinBtn',
            '.join-meeting-btn'
          ];
          let joinBtn = null;
          for (const sel of joinSelectors) {
            const match = queryAllDeep(sel).find(el => isVisible(el) && !isDisabled(el));
            if (match) { joinBtn = match; break; }
          }
          if (!joinBtn) {
            const joinPhrases = [
              'join meeting', 'tham gia cuộc họp', 'join now', 'tham gia ngay',
              'ask to join', 'yêu cầu tham gia', 'start meeting', 'bắt đầu cuộc họp',
              'join as a guest', 'tham gia với tư cách khách', 'vào phòng họp',
              'join', 'tham gia', 'next', 'tiếp theo'
            ];
            for (const phrase of joinPhrases) {
              joinBtn = clickables.find(el => {
                const l = labelOf(el).toLowerCase();
                if (!l || l.length > 52) return false;
                if (joinExclude.some(ex => l.includes(ex))) return false;
                return l === phrase || l.startsWith(phrase + ' ') || (phrase.length >= 6 && l.includes(phrase));
              });
              if (joinBtn) break;
            }
          }

          if (joinBtn) {
            const nowMs = Date.now();
            if (!window.__GODA_LAST_JOIN_CLICK_MS__ || (nowMs - window.__GODA_LAST_JOIN_CLICK_MS__) >= 4000) {
              window.__GODA_LAST_JOIN_CLICK_MS__ = nowMs;
              safeClick(joinBtn);
            }
            return JSON.stringify({
              phase: 'joining',
              action: 'click_join',
              detail: labelOf(joinBtn).slice(0, 60),
              inMeeting: false,
              ended: false,
              participantCount: null
            });
          }

          return JSON.stringify({
            phase: 'loading',
            action: 'scanning',
            detail: 'Đang chờ giao diện phòng họp tải xong…',
            inMeeting: false,
            ended: false,
            participantCount: null
          });
        })();
        """
    }

    /// Gracefully clicks Leave / Hang-up button (piercing Shadow DOM + same-origin iframes) and confirms exit dialog.
    static func buildLeaveMeetingJS() -> String {
        return """
        (function() {
          function collectDocs(doc, out, d) {
            if (!doc || d > 4) return;
            out.push(doc);
            try {
              for (const fr of doc.querySelectorAll('iframe')) {
                try { if (fr.contentDocument && fr.contentDocument !== doc) collectDocs(fr.contentDocument, out, d + 1); } catch (_) {}
              }
            } catch (_) {}
          }
          function queryDeep(sel) {
            const docs = [];
            collectDocs(document, docs, 0);
            const res = [];
            function walk(root, d) {
              if (!root || d > 8) return;
              try {
                for (const el of root.querySelectorAll(sel)) res.push(el);
                for (const el of root.querySelectorAll('*')) if (el.shadowRoot) walk(el.shadowRoot, d + 1);
              } catch (_) {}
            }
            for (const d of docs) walk(d, 0);
            return res;
          }
          function labelOf(el) {
            return [
              el.getAttribute && el.getAttribute('aria-label'),
              el.getAttribute && el.getAttribute('title'),
              el.getAttribute && el.getAttribute('data-tid'),
              el.getAttribute && el.getAttribute('data-test'),
              el.innerText
            ].filter(Boolean).join(' ').replace(/\\s+/g, ' ').trim().toLowerCase();
          }
          const btns = queryDeep('button, [role="button"]');
          const leaveBtn = btns.find(el => {
            const l = labelOf(el);
            return l.includes('leave call') || l.includes('leave meeting') || l.includes('call-hangup') || l.includes('rời khỏi cuộc gọi') || l.includes('rời khỏi cuộc họp') || l === 'leave' || l === 'rời khỏi';
          });
          if (leaveBtn) {
            try { leaveBtn.click(); } catch (_) {}
            setTimeout(() => {
              const confirmBtns = queryDeep('button, [role="button"]');
              const confirmBtn = confirmBtns.find(el => {
                const l = labelOf(el);
                return l === 'leave meeting' || l === 'leave' || l === 'rời khỏi cuộc họp' || l === 'rời khỏi' || l === 'confirm';
              });
              if (confirmBtn) { try { confirmBtn.click(); } catch (_) {} }
            }, 450);
            return 'clicked_leave';
          }
          return 'no_leave_button';
        })();
        """
    }

    /// Ultra-lightweight (<0.2ms) in-meeting heartbeat check used AFTER the meeting has already been joined.
    /// Avoids `querySelectorAll('*')`, `getComputedStyle()`, and `getBoundingClientRect()` completely so
    /// WebKit WebRTC video calls (Webex/Meet/Teams) stay cool without layout/repaint thrashing!
    static func buildLightweightInMeetingCheckJS(platform: BotMeetingPlatform) -> String {
        let safePlatform = jsStringLiteral(platform.rawValue)
        return """
        (function() {
          const PLATFORM = \(safePlatform);
          const LEAVE_SEL = [
            'button[aria-label*="Leave" i]',
            'button[aria-label*="End" i]',
            'button[aria-label*="Hang up" i]',
            'button[aria-label*="Rời" i]',
            'button[aria-label*="Kết thúc" i]',
            '[data-test*="leave" i]',
            '[data-tid*="hangup" i]',
            '[data-tooltip*="Leave" i]',
            'button[aria-label*="Mute" i]',
            'button[aria-label*="Unmute" i]',
            'button[aria-label*="Tắt tiếng" i]',
            'button[aria-label*="Bật tiếng" i]',
            '[data-test*="mute" i]'
          ].join(', ');

          function hasMeetingControls(doc, depth) {
            if (!doc || depth > 2) return false;
            try {
              if (doc.querySelector(LEAVE_SEL)) return true;
              const frames = doc.querySelectorAll('iframe');
              for (let i = 0; i < frames.length; i++) {
                try {
                  if (frames[i].contentDocument && hasMeetingControls(frames[i].contentDocument, depth + 1)) {
                    return true;
                  }
                } catch (_) {}
              }
            } catch (_) {}
            return false;
          }

          if (hasMeetingControls(document, 0)) {
            return JSON.stringify({
              phase: 'in_meeting',
              inMeeting: true,
              ended: false,
              participantCount: null,
              detail: 'Đã vào phòng họp (' + PLATFORM + ')'
            });
          }

          // Only check ended-meeting markers when controls disappear
          const txt = ((document.body && document.body.textContent) || '').slice(0, 3000).toLowerCase();
          const endedPhrases = [
            'meeting has ended', 'the meeting ended', 'you left the meeting', 'you have left',
            'call ended', 'cuộc họp đã kết thúc', 'bạn đã rời khỏi cuộc họp', 'đã kết thúc cuộc họp',
            'host ended the meeting', 'chủ trì đã kết thúc'
          ];
          const isEnded = endedPhrases.some(p => txt.includes(p));
          return JSON.stringify({
            phase: isEnded ? 'ended' : 'loading',
            inMeeting: false,
            ended: isEnded,
            participantCount: null,
            detail: isEnded ? 'Cuộc họp đã kết thúc' : 'Đang kiểm tra trạng thái phòng họp…'
          });
        })();
        """
    }

    /// Injected into ALL frames (`forMainFrameOnly: false`) so cross-origin Webex iframes
    /// (e.g. `web.webex.com` embedded inside `ftimeeting.webex.com`) run the exact same state machine
    /// and leave handler, reporting directly to Swift via `window.webkit.messageHandlers.godaBotFrame`.
    /// Automatically throttles from 2.5s full-join scan -> 10s ultra-lightweight heartbeat once inside the meeting
    /// to prevent WebKit CPU/GPU heat during long Webex/Meet video calls!
    static func buildCrossOriginFrameAgentJS(
        platform: BotMeetingPlatform,
        displayName: String,
        email: String,
        absentMode: Bool,
        autoMuteAV: Bool
    ) -> String {
        let stepBody = buildAutoJoinStepJS(
            platform: platform,
            displayName: displayName,
            email: email,
            absentMode: absentMode,
            autoMuteAV: autoMuteAV
        ).trimmingCharacters(in: CharacterSet(charactersIn: " \n\r\t;"))
        let lightBody = buildLightweightInMeetingCheckJS(platform: platform)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \n\r\t;"))
        let leaveBody = buildLeaveMeetingJS()
            .trimmingCharacters(in: CharacterSet(charactersIn: " \n\r\t;"))
        return """
        (function() {
          if (window === window.top) return;
          if (window.__GODA_SUBFRAME_AGENT__) return;
          window.__GODA_SUBFRAME_AGENT__ = true;

          let settledInMeetingAt = 0;
          let timerId = null;

          function scheduleNext(ms) {
            if (timerId) clearTimeout(timerId);
            timerId = setTimeout(runSubframeStep, ms);
          }

          function runSubframeStep(forceFull) {
            let nextMs = 2500;
            try {
              const useLight = !forceFull && settledInMeetingAt > 0 && (Date.now() - settledInMeetingAt) >= 12000;
              const raw = useLight ? (\(lightBody)) : (\(stepBody));
              if (raw) {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.godaBotFrame) {
                  window.webkit.messageHandlers.godaBotFrame.postMessage(String(raw));
                }
                try {
                  const parsed = JSON.parse(String(raw));
                  if (parsed && parsed.inMeeting) {
                    if (!settledInMeetingAt) settledInMeetingAt = Date.now();
                    if ((Date.now() - settledInMeetingAt) >= 12000) nextMs = 10000;
                  } else if (parsed && parsed.ended) {
                    settledInMeetingAt = 0;
                    nextMs = 4000;
                  } else if (useLight) {
                    // Controls disappeared — confirm on next fast tick
                    settledInMeetingAt = 0;
                    nextMs = 2500;
                  }
                } catch (_) {}
              }
            } catch (_) {}
            scheduleNext(nextMs);
          }

          window.addEventListener('message', function(ev) {
            if (ev && ev.data && ev.data.__godaBotCmd === 'leave') {
              if (timerId) clearTimeout(timerId);
              try { \(leaveBody); } catch (_) {}
            } else if (ev && ev.data && ev.data.__godaBotCmd === 'step') {
              runSubframeStep(true);
            }
          });

          scheduleNext(1200);
        })();
        """
    }
}

/// Breaks `WKUserContentController` -> `WKScriptMessageHandler` strong retain cycle cleanly.
private final class WeakBotMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: MeetingAutoJoinController?
    init(target: MeetingAutoJoinController) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let bodyStr = message.body as? String ?? ""
        Task { @MainActor [weak self] in
            self?.target?.handleSubframeStatusJSON(bodyStr)
        }
    }
}

// MARK: - Native Auto-Join Meeting Browser Window & Controller

@MainActor
final class MeetingAutoJoinController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    @Published var isActive: Bool = false
    @Published var isSetupLoginMode: Bool = false
    @Published var currentMeetingTitle: String = ""
    @Published var currentPlatform: BotMeetingPlatform = .generic
    @Published var phase: AutoJoinBotPhase = .idle
    @Published var statusDetail: String = ""
    @Published var isAbsentMode: Bool = false
    @Published var participantCount: Int? = nil
    @Published var currentURLString: String = ""

    /// Fires once when the bot confirms it has entered the live meeting room.
    var onEnteredMeeting: ((String) -> Void)?
    /// Fires when the bot detects that the meeting ended, room disappeared, or room became empty.
    var onAutoLeaveTriggered: ((String) -> Void)?
    /// Fires when the user manually clicks "Rời phòng & Dừng ghi" inside the Bot window toolbar.
    var onManualLeaveAndStop: (() -> Void)?
    /// Fires when the user closes the Bot meeting window via the red close button.
    var onWindowClosedByUser: (() -> Void)?

    private var window: NSWindow?
    private var webView: WKWebView?
    private var stepTimer: Timer?
    private var activeBotDisplayName: String = "GODA MiT Assistant"
    private var activeBotEmail: String = ""
    private var activeURL: URL?
    private var enteredMeetingAt: Date? = nil
    private var lastInMeetingSeenAt: Date? = nil
    private var notifiedEntered: Bool = false
    private var aloneSince: Date? = nil
    private var endedConfirmCount: Int = 0
    private var inMeetingPollCounter: Int = 0
    private var stepRunning: Bool = false
    private var isClosingProgrammatically: Bool = false

    private let dataStore: WKWebsiteDataStore

    override init() {
        self.dataStore = WKWebsiteDataStore(forIdentifier: MeetingAutoJoinEngine.persistentBotStoreUUID)
        super.init()
    }

    /// Opens the persistent Bot Browser in manual Pre-Login mode so the user can sign in ONCE
    /// to corporate Webex (`ftimeeting.webex.com`), Google Meet, or MS Teams before a scheduled meeting.
    func openSetupBrowser(urlString: String, title: String) {
        guard let url = MeetingAutoJoinEngine.normalizeWebClientURL(urlString) else { return }
        stopStepTimer()
        isSetupLoginMode = true
        isActive = true
        isAbsentMode = false
        currentMeetingTitle = title
        currentPlatform = MeetingAutoJoinEngine.detectPlatform(from: url)
        currentURLString = url.absoluteString
        phase = .setupLogin
        statusDetail = "Đăng nhập 1 lần tại đây — phiên đăng nhập sẽ được giữ vĩnh viễn cho Bot tự vào họp."
        activeURL = url

        createOrShowWindow(url: url, absentMode: false, windowTitle: "Đăng nhập sẵn — \(title)")
    }

    /// Launches the Auto-Join Bot for a scheduled meeting, loads the normalized web-client URL,
    /// blocks desktop app popups, optionally injects silent virtual media (absent mode), and starts
    /// the 2.5-second multi-platform auto-join state machine.
    func startAutoJoin(
        meeting: ScheduledMeeting,
        absentMode: Bool,
        displayName: String,
        email: String
    ) -> Bool {
        guard let rawURL = meeting.meetingURL,
              let url = MeetingAutoJoinEngine.normalizeWebClientURL(rawURL) else {
            return false
        }

        stopStepTimer()
        isSetupLoginMode = false
        isActive = true
        isAbsentMode = absentMode
        currentMeetingTitle = meeting.title
        currentPlatform = MeetingAutoJoinEngine.detectPlatform(from: url)
        currentURLString = url.absoluteString
        activeBotDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "GODA MiT Assistant" : displayName
        activeBotEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        activeURL = url
        enteredMeetingAt = nil
        lastInMeetingSeenAt = nil
        notifiedEntered = false
        aloneSince = nil
        endedConfirmCount = 0
        isClosingProgrammatically = false
        phase = .loading
        statusDetail = absentMode
            ? "Chế độ họp thay: tắt Mic/Cam ảo & đang tự bấm Tham gia…"
            : "Đang mở phòng họp & tự bấm Tham gia…"

        SystemSleepGuard.shared.setBotMeetingActive(true)
        createOrShowWindow(
            url: url,
            absentMode: absentMode,
            windowTitle: absentMode
                ? "GODA MiT Họp thay — \(meeting.title)"
                : "GODA MiT Phòng họp — \(meeting.title)"
        )

        // Kick off auto-join state machine every 2.5s
        stepTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.runAutoJoinTick()
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            await self?.runAutoJoinTick()
        }
        return true
    }

    func focusWindow() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openCurrentInExternalBrowser() {
        guard let url = webView?.url ?? activeURL else { return }
        NSWorkspace.shared.open(url)
    }

    func triggerRetryJoinNow() {
        guard isActive, !isSetupLoginMode else { return }
        Task { @MainActor in
            await runAutoJoinTick(forceFull: true)
        }
    }

    /// Gracefully leaves the meeting room, tears down WebRTC streams, closes the window, and releases anti-sleep.
    /// Reloads the active meeting inside the same in-app window with real Mic & Camera enabled
    /// (leaves Absent Mode without forcing the user to open an external browser).
    func switchToInteractiveAudioMode() {
        guard isAbsentMode, !isSetupLoginMode else { return }
        let targetURL = webView?.url ?? activeURL ?? URL(string: currentURLString)
        guard let url = targetURL else { return }
        isAbsentMode = false
        phase = .loading
        statusDetail = "Đang chuyển sang họp trực tiếp (đã bật Mic & Camera thật)…"
        createOrShowWindow(url: url, absentMode: false, windowTitle: "GODA MiT Họp trực tiếp — \(currentMeetingTitle)")
    }

    func leaveAndClose(silent: Bool = false) {
        stopStepTimer()
        let wv = webView
        let win = window

        isActive = false
        isSetupLoginMode = false
        phase = .idle
        statusDetail = ""
        participantCount = nil
        enteredMeetingAt = nil
        lastInMeetingSeenAt = nil
        aloneSince = nil
        endedConfirmCount = 0
        isClosingProgrammatically = true
        SystemSleepGuard.shared.setBotMeetingActive(false)

        if let wv, !silent {
            let leaveJS = MeetingAutoJoinEngine.buildLeaveMeetingJS()
            wv.evaluateJavaScript(leaveJS) { _, _ in }
            // Also broadcast leave command to any cross-origin Webex/Teams iframes
            wv.evaluateJavaScript("""
            (function(){
              try {
                document.querySelectorAll('iframe').forEach(fr => {
                  try { fr.contentWindow && fr.contentWindow.postMessage({ __godaBotCmd: 'leave' }, '*'); } catch (_) {}
                });
              } catch (_) {}
            })();
            """) { _, _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                wv.stopLoading()
                wv.loadHTMLString("", baseURL: nil)
                win?.close()
                if self?.webView === wv { self?.webView = nil }
                if self?.window === win { self?.window = nil }
            }
        } else {
            wv?.stopLoading()
            wv?.loadHTMLString("", baseURL: nil)
            win?.close()
            self.webView = nil
            self.window = nil
        }
    }

    private func stopStepTimer() {
        stepTimer?.invalidate()
        stepTimer = nil
        stepRunning = false
    }

    private func createOrShowWindow(url: URL, absentMode: Bool, windowTitle: String) {
        // Recreate WKWebView so `.atDocumentStart` absent-mode media shim matches the current session cleanly
        if let oldWV = webView {
            oldWV.stopLoading()
            oldWV.loadHTMLString("", baseURL: nil)
        }

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        if absentMode {
            ucc.addUserScript(WKUserScript(
                source: MeetingAutoJoinEngine.buildAbsentMediaShimJS(),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }
        if !isSetupLoginMode {
            ucc.add(WeakBotMessageProxy(target: self), name: "godaBotFrame")
            ucc.addUserScript(WKUserScript(
                source: MeetingAutoJoinEngine.buildCrossOriginFrameAgentJS(
                    platform: currentPlatform,
                    displayName: activeBotDisplayName,
                    email: activeBotEmail,
                    absentMode: absentMode,
                    autoMuteAV: absentMode
                ),
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false
            ))
        }
        cfg.userContentController = ucc

        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1080, height: 700), configuration: cfg)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        // Safari desktop UA ensures Webex / Meet / Teams / Zoom web clients run smoothly in WKWebView
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"
        self.webView = wv

        let hostView = NSHostingView(rootView: AutoJoinBotWindowContent(controller: self, webView: wv))
        if let existing = window {
            existing.title = windowTitle
            existing.contentView = hostView
            existing.makeKeyAndOrderFront(nil)
        } else {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1100, height: 740),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.title = windowTitle
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            win.contentView = hostView
            win.makeKeyAndOrderFront(nil)
            self.window = win
        }

        wv.load(URLRequest(url: url))
    }

    func handleSubframeStatusJSON(_ raw: String) {
        guard isActive, !isSetupLoginMode,
              let data = raw.data(using: .utf8),
              let res = try? JSONDecoder().decode(AutoJoinStepResult.self, from: data) else {
            return
        }
        applyStepResult(res, fromSubframe: true)
    }

    private func runAutoJoinTick(forceFull: Bool = false) async {
        guard isActive, !isSetupLoginMode, !stepRunning, let wv = webView else { return }

        // CPU-Cooling Optimization: once settled inside the meeting for >= 15s, throttle from 2.5s -> 10s
        // and run the <0.2ms lightweight check (ZERO querySelectorAll('*') / getBoundingClientRect() layout thrashing!).
        let isSettledInMeeting: Bool = {
            guard !forceFull, phase == .inMeeting, let entered = enteredMeetingAt else { return false }
            return Date().timeIntervalSince(entered) >= 15.0
        }()
        if isSettledInMeeting {
            inMeetingPollCounter += 1
            if inMeetingPollCounter % 4 != 0 { return } // 4 * 2.5s = 10s heartbeat
        } else {
            inMeetingPollCounter = 0
        }

        stepRunning = true
        defer { stepRunning = false }

        let js: String = isSettledInMeeting
            ? MeetingAutoJoinEngine.buildLightweightInMeetingCheckJS(platform: currentPlatform)
            : MeetingAutoJoinEngine.buildAutoJoinStepJS(
                platform: currentPlatform,
                displayName: activeBotDisplayName,
                email: activeBotEmail,
                absentMode: isAbsentMode,
                autoMuteAV: isAbsentMode
            )

        guard let raw = try? await wv.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let res = try? JSONDecoder().decode(AutoJoinStepResult.self, from: data) else {
            return
        }
        applyStepResult(res, fromSubframe: false)
    }

    private func applyStepResult(_ res: AutoJoinStepResult, fromSubframe: Bool) {
        let now = Date()

        // If we WERE inside the meeting room for >=30s and NO frame (main or subframe) has seen in-meeting UI
        // for >=20 consecutive seconds (and we're not in waiting lobby), the room has closed/redirected away!
        if !res.inMeeting,
           !res.ended,
           res.phase != "waiting_lobby",
           let entered = enteredMeetingAt,
           let lastSeen = lastInMeetingSeenAt,
           now.timeIntervalSince(entered) >= 30,
           now.timeIntervalSince(lastSeen) >= 20 {
            let reason = "Phòng họp \(currentPlatform.rawValue) đã đóng — đã tự dừng ghi âm!"
            leaveAndClose(silent: true)
            onAutoLeaveTriggered?(reason)
            return
        }

        // Never let an empty outer/wrapper frame's generic `loading` result overwrite an active `inMeeting` or `joining` state!
        if res.phase == "loading" && (phase == .inMeeting || phase == .waitingLobby || (fromSubframe && phase != .loading)) {
            return
        }

        if let pCount = res.participantCount {
            participantCount = pCount
        }
        statusDetail = res.detail

        if res.ended {
            phase = .ended
            endedConfirmCount += 1
            // Confirm 2 consecutive ticks (~5s) to avoid transient page transitions — fires for BOTH normal & absent mode!
            if endedConfirmCount >= 2 {
                let reason = "Cuộc họp đã kết thúc trên \(currentPlatform.rawValue) — đã tự dừng ghi âm!"
                leaveAndClose(silent: true)
                onAutoLeaveTriggered?(reason)
            }
            return
        }
        endedConfirmCount = 0

        if res.inMeeting {
            phase = .inMeeting
            lastInMeetingSeenAt = now
            if enteredMeetingAt == nil {
                enteredMeetingAt = now
            }
            if !notifiedEntered {
                notifiedEntered = true
                onEnteredMeeting?(currentMeetingTitle)
            }
            // Empty-room guard: after being in meeting >= 90s, if <= 1 participant for 3 full minutes -> auto-leave & stop!
            if let entered = enteredMeetingAt,
               now.timeIntervalSince(entered) >= 90,
               let count = res.participantCount, count <= 1 {
                if aloneSince == nil {
                    aloneSince = now
                } else if let since = aloneSince, now.timeIntervalSince(since) >= 180 {
                    let reason = "Phòng họp đã trống quá 3 phút — tự rời phòng & dừng ghi âm"
                    leaveAndClose(silent: false)
                    onAutoLeaveTriggered?(reason)
                }
            } else {
                aloneSince = nil
            }
            return
        }

        switch res.phase {
        case "dismissing": phase = .dismissing
        case "filling_guest": phase = .fillingGuest
        case "muting_av": phase = .mutingAV
        case "joining": phase = .joining
        case "waiting_lobby": phase = .waitingLobby
        default: phase = .loading
        }
    }

    // MARK: - WKNavigationDelegate (Block external app launchers like wbx://, zoommtg://, msteams://)

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        // In Bot mode, block desktop app protocol redirects so Webex/Zoom/Teams stays in browser!
        if MeetingAutoJoinEngine.shouldBlockExternalAppScheme(url) {
            statusDetail = "Đã chặn popup mở app ngoài (\(url.scheme ?? "")) — tiếp tục vào bằng trình duyệt…"
            decisionHandler(.cancel)
            return
        }
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            currentURLString = url.absoluteString
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url {
            currentURLString = url.absoluteString
            currentPlatform = MeetingAutoJoinEngine.detectPlatform(from: url)
        }
        if isActive && !isSetupLoginMode {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 900_000_000)
                await self?.runAutoJoinTick()
            }
        }
    }

    // MARK: - WKUIDelegate (Seamless WebRTC media permissions & SSO popups)

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        // In absent mode, JS shim already supplies silent audio + black 2x2 video, and granting prevents permission modals.
        decisionHandler(.grant)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Keep SSO / OAuth popups or "Join in new tab" links inside the same Bot WebView!
        if let url = navigationAction.request.url {
            if MeetingAutoJoinEngine.shouldBlockExternalAppScheme(url) {
                return nil
            }
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        let wasManualMeetingClose = isActive && !isSetupLoginMode && !isClosingProgrammatically
        isClosingProgrammatically = false
        stopStepTimer()
        webView?.stopLoading()
        webView?.loadHTMLString("", baseURL: nil)
        webView = nil
        isActive = false
        isSetupLoginMode = false
        phase = .idle
        statusDetail = ""
        enteredMeetingAt = nil
        lastInMeetingSeenAt = nil
        SystemSleepGuard.shared.setBotMeetingActive(false)
        if wasManualMeetingClose {
            onWindowClosedByUser?()
        }
    }
}

// MARK: - SwiftUI Wrapper for the Auto-Join Bot Window

private struct BotWebViewRepresentable: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private struct AutoJoinBotWindowContent: View {
    @ObservedObject var controller: MeetingAutoJoinController
    let webView: WKWebView

    private var phaseColor: Color {
        switch controller.phase {
        case .inMeeting: return .green
        case .ended: return .orange
        case .waitingLobby: return Color(hex: "#C9853E")
        case .setupLogin: return Color(hex: "#1E40AF")
        default: return Color(hex: "#2563EB")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle()
                    .fill(phaseColor)
                    .frame(width: 9, height: 9)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(controller.isSetupLoginMode ? "Đăng nhập sẵn tài khoản họp" : controller.currentMeetingTitle)
                            .font(.caption.bold())
                            .lineLimit(1)
                        Text(controller.currentPlatform.rawValue)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(Color(hex: "#1E40AF"))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(hex: "#EFF6FF"), in: Capsule())
                        if controller.isAbsentMode {
                            Text("HỌP THAY • MIC/CAM ẢO TẮT")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: "#C9853E"), in: Capsule())
                        }
                    }
                    HStack(spacing: 8) {
                        Text(controller.phase.rawValue)
                            .font(.caption2.bold())
                            .foregroundColor(phaseColor)
                        if !controller.statusDetail.isEmpty {
                            Text("• \(controller.statusDetail)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        if let pCount = controller.participantCount {
                            Text("• \(pCount) người")
                                .font(.caption2.bold())
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()

                if !controller.isSetupLoginMode {
                    if controller.isAbsentMode {
                        Button {
                            controller.switchToInteractiveAudioMode()
                        } label: {
                            Label("Bật Mic/Cam họp trực tiếp", systemImage: "mic.fill")
                                .font(.caption2.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: "#0F766E"))
                        .controlSize(.small)
                        .help("Tắt chế độ Mic/Cam ảo và tải lại phòng họp ngay tại đây với Mic/Cam thật để bạn phát biểu trực tiếp")
                    }

                    Button {
                        controller.triggerRetryJoinNow()
                    } label: {
                        Label("Thử bấm Join", systemImage: "arrow.clockwise")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    controller.openCurrentInExternalBrowser()
                } label: {
                    Label("Mở trình duyệt ngoài", systemImage: "safari")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if controller.isSetupLoginMode {
                    Button("Xong (Lưu phiên)") {
                        controller.leaveAndClose(silent: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1E40AF"))
                    .controlSize(.small)
                } else {
                    Button(role: .destructive) {
                        controller.onManualLeaveAndStop?()
                    } label: {
                        Label("Rời phòng & Dừng ghi", systemImage: "phone.down.fill")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            BotWebViewRepresentable(webView: webView)
        }
    }
}
