import AppKit
import SwiftUI

/// Always-on-top compact floating live recorder bar (inspired by Fireflies `recorder_window` + `live_window`).
/// Lets users see timer, active speaker, mini waveform, latest live caption & stop/open controls even when Zalo/Zoom covers GODA Chat!
@MainActor
final class MiniRecorderPanelController {
    static let shared = MiniRecorderPanelController()
    private var panel: NSPanel?

    private init() {}

    func show(
        recorder: MeetingRecorder,
        speakerReader: ActiveSpeakerReader,
        onOpenMiT: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) {
        if let existing = panel {
            existing.orderFrontRegardless()
            return
        }

        let contentView = MiniRecorderBarView(
            recorder: recorder,
            speakerReader: speakerReader,
            onOpenMiT: onOpenMiT,
            onStop: onStop,
            onClose: { [weak self] in self?.hide() }
        )

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 84),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.contentView = NSHostingView(rootView: contentView)

        if let screen = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: screen.maxX - 414, y: screen.maxY - 108))
        }
        p.orderFrontRegardless()
        self.panel = p
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }
}

private struct MiniRecorderBarView: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var speakerReader: ActiveSpeakerReader
    let onOpenMiT: () -> Void
    let onStop: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(recorder.isRecording ? Color.red : Color.secondary)
                    .frame(width: 8, height: 8)

                Text(recorder.formatDuration(recorder.elapsedSeconds))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)

                if let spk = speakerReader.currentRemoteSpeaker, !spk.isEmpty {
                    Text(spk)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(GodaTheme.goldHighlight)
                        .lineLimit(1)
                } else {
                    Text("GODA MiT")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(GodaTheme.goldHighlight)
                }

                Spacer()

                // Mini waveform
                HStack(spacing: 2) {
                    ForEach(0..<8, id: \.self) { i in
                        let active = recorder.isRecording && recorder.audioLevel >= Float(i) / 8.0 * 0.85
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(active ? GodaTheme.goldHighlight : Color.white.opacity(0.22))
                            .frame(width: 3, height: active ? CGFloat(5 + (i % 3) * 4) : 4)
                    }
                }

                Button("Mở") { onOpenMiT() }
                    .font(.system(size: 10.5, weight: .semibold))
                    .buttonStyle(.bordered)
                    .tint(GodaTheme.goldHighlight)
                    .controlSize(.mini)

                if recorder.isRecording {
                    Button {
                        onStop()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(5)
                            .background(Color.red, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Dừng & chuẩn hóa biên bản")
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5))
                        .foregroundColor(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
            }

            let preview = recorder.segments.last?.text ?? (recorder.isRecording ? "Đang lắng nghe 2 kênh…" : "Sẵn sàng")
            Text(preview)
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 390, height: 76)
        .background(
            LinearGradient(
                colors: [GodaTheme.navyDeep.opacity(0.95), GodaTheme.navy.opacity(0.95)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(GodaTheme.gold.opacity(0.45), lineWidth: 1)
        )
    }
}
