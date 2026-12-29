import AVFoundation
import Foundation

/// Manages local meeting audio storage (`Recordings/`), cascade deletion on meeting delete,
/// configurable auto-cleanup of expired audio (while preserving transcripts/minutes), and orphan pruning.
enum MeetingAudioStorage {
    static var defaultRecordingsRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport
            .appendingPathComponent("GODA Chat", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Returns the main audio file plus companion `-mic.wav` and `-sys.wav` tracks when present.
    static func allRelatedAudioURLs(for mainPath: String) -> [URL] {
        let trimmed = mainPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let mainURL = URL(fileURLWithPath: trimmed)
        var urls: [URL] = [mainURL]
        if mainURL.pathExtension.lowercased() == "wav" {
            let base = mainURL.deletingPathExtension().path
            // If someone stored `-mic.wav` or `-sys.wav` directly, normalize to stem too
            let stem: String
            if base.hasSuffix("-mic") {
                stem = String(base.dropLast(4))
                urls.append(URL(fileURLWithPath: stem + ".wav"))
            } else if base.hasSuffix("-sys") {
                stem = String(base.dropLast(4))
                urls.append(URL(fileURLWithPath: stem + ".wav"))
            } else {
                stem = base
            }
            urls.append(URL(fileURLWithPath: stem + "-mic.wav"))
            urls.append(URL(fileURLWithPath: stem + "-sys.wav"))
        }
        // Deduplicate by standardized path preserving order
        var seen = Set<String>()
        return urls.filter { u in
            let p = u.standardizedFileURL.path
            return seen.insert(p).inserted
        }
    }

    /// Deletes all audio files (`merged`, `-mic`, `-sys`) belonging to a meeting and returns freed bytes.
    @discardableResult
    static func deleteAudioFiles(forMainPath path: String?) -> (deletedFiles: Int, freedBytes: Int64) {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (0, 0) }
        var deleted = 0
        var freed: Int64 = 0
        for url in allRelatedAudioURLs(for: path) {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let sz = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
            if (try? FileManager.default.removeItem(at: url)) != nil {
                deleted += 1
                freed += max(0, sz)
            }
        }
        return (deleted, freed)
    }

    @discardableResult
    static func deleteAudioFiles(for meeting: MeetingRecord) -> (deletedFiles: Int, freedBytes: Int64) {
        deleteAudioFiles(forMainPath: meeting.audioFilePath)
    }

    /// Purges:
    /// 1) Expired audio files on unpinned meetings (`!keepAudioForever`, older than `retentionDays`) — preserves transcript & minutes!
    /// 2) Orphan `.wav`/`.m4a`/`.caf` files inside `Recordings/` not referenced by any saved meeting (older than 5 minutes so active recordings are safe).
    static func purgeExpiredAndOrphanRecordings(
        in meetings: [MeetingRecord],
        retentionDays: Int,
        now: Date = Date(),
        recordingsRoot: URL? = nil,
        orphanGraceSeconds: TimeInterval = 300
    ) -> (updatedMeetings: [MeetingRecord], changedIDs: [UUID], expiredMeetingsCount: Int, deletedFilesCount: Int, freedBytes: Int64) {
        let root = recordingsRoot ?? defaultRecordingsRoot
        var updated: [MeetingRecord] = []
        var changedIDs: [UUID] = []
        var expiredMeetingsCount = 0
        var deletedFilesCount = 0
        var freedBytes: Int64 = 0
        var referencedFileNames = Set<String>()

        for var m in meetings {
            guard let path = m.audioFilePath, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                updated.append(m)
                continue
            }

            let related = allRelatedAudioURLs(for: path)
            let anyExists = related.contains { FileManager.default.fileExists(atPath: $0.path) }

            if !anyExists {
                m.audioFilePath = nil
                changedIDs.append(m.id)
                updated.append(m)
                continue
            }

            let isExpired: Bool = {
                guard retentionDays > 0, !m.keepAudioForever else { return false }
                guard let cutoff = Calendar.current.date(byAdding: .day, value: retentionDays, to: m.meetingDate) else { return false }
                return cutoff <= now
            }()

            if isExpired {
                let res = deleteAudioFiles(forMainPath: path)
                deletedFilesCount += res.deletedFiles
                freedBytes += res.freedBytes
                expiredMeetingsCount += 1
                m.audioFilePath = nil
                changedIDs.append(m.id)
                updated.append(m)
            } else {
                for u in related {
                    referencedFileNames.insert(u.lastPathComponent)
                }
                updated.append(m)
            }
        }

        // Sweep orphan audio files in Recordings/ directory (leaving active recordings within grace window untouched!)
        let audioExts: Set<String> = ["wav", "m4a", "caf", "mp3"]
        if let items = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in items {
                guard audioExts.contains(url.pathExtension.lowercased()) else { continue }
                guard !referencedFileNames.contains(url.lastPathComponent) else { continue }
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
                guard vals?.isRegularFile == true else { continue }
                if let mod = vals?.contentModificationDate, now.timeIntervalSince(mod) < orphanGraceSeconds {
                    continue
                }
                let sz = Int64(vals?.fileSize ?? 0)
                if (try? FileManager.default.removeItem(at: url)) != nil {
                    deletedFilesCount += 1
                    freedBytes += max(0, sz)
                }
            }
        }

        return (updated, changedIDs, expiredMeetingsCount, deletedFilesCount, freedBytes)
    }

    static func totalRecordingsStorage(recordingsRoot: URL? = nil) -> (fileCount: Int, bytes: Int64) {
        let root = recordingsRoot ?? defaultRecordingsRoot
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }
        var count = 0
        var total: Int64 = 0
        for url in items {
            if let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               vals.isRegularFile == true {
                count += 1
                total += Int64(vals.fileSize ?? 0)
            }
        }
        return (count, total)
    }
}

/// Built-in inline meeting audio player supporting mixed (2-side), Mic-only, and System-only tracks,
/// interactive scrubbing, and variable playback speed (1x / 1.25x / 1.5x / 2x).
@MainActor
final class MeetingAudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    enum Channel: String, CaseIterable, Identifiable {
        case mixed = "Gộp 2 phía"
        case mic = "Mic (Bạn)"
        case sys = "Loa (Đối tác)"

        var id: String { rawValue }
    }

    @Published var loadedMeetingID: UUID?
    @Published var loadedPath: String = ""
    @Published var activeChannel: Channel = .mixed
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Float = 1.0
    @Published var errorMessage: String = ""

    private var player: AVAudioPlayer?
    private var progressTimer: Timer?

    static func urlForChannel(_ channel: Channel, mainPath: String) -> URL? {
        let mainURL = URL(fileURLWithPath: mainPath)
        switch channel {
        case .mixed:
            return FileManager.default.fileExists(atPath: mainURL.path) ? mainURL : nil
        case .mic:
            guard mainURL.pathExtension.lowercased() == "wav" else { return nil }
            let u = URL(fileURLWithPath: mainURL.deletingPathExtension().path + "-mic.wav")
            return FileManager.default.fileExists(atPath: u.path) ? u : nil
        case .sys:
            guard mainURL.pathExtension.lowercased() == "wav" else { return nil }
            let u = URL(fileURLWithPath: mainURL.deletingPathExtension().path + "-sys.wav")
            return FileManager.default.fileExists(atPath: u.path) ? u : nil
        }
    }

    static func availableChannels(for mainPath: String) -> [Channel] {
        Channel.allCases.filter { urlForChannel($0, mainPath: mainPath) != nil }
    }

    func prepareIfNeeded(meetingID: UUID, mainPath: String) {
        if loadedMeetingID == meetingID, !loadedPath.isEmpty, FileManager.default.fileExists(atPath: loadedPath) {
            return
        }
        stop()
        let ch: Channel = Self.urlForChannel(.mixed, mainPath: mainPath) != nil ? .mixed : (Self.availableChannels(for: mainPath).first ?? .mixed)
        _ = load(meetingID: meetingID, mainPath: mainPath, channel: ch, autoPlay: false)
    }

    func togglePlay(meetingID: UUID, mainPath: String) {
        if loadedMeetingID == meetingID, let p = player {
            if p.isPlaying {
                p.pause()
                isPlaying = false
                stopTimer()
            } else {
                if currentTime >= max(0.2, duration - 0.15) {
                    p.currentTime = 0
                    currentTime = 0
                }
                p.enableRate = true
                p.rate = playbackRate
                if p.play() {
                    isPlaying = true
                    startTimer()
                }
            }
            return
        }
        let ch: Channel = Self.urlForChannel(activeChannel, mainPath: mainPath) != nil ? activeChannel : .mixed
        _ = load(meetingID: meetingID, mainPath: mainPath, channel: ch, autoPlay: true)
    }

    func switchChannel(_ channel: Channel, meetingID: UUID, mainPath: String) {
        let wasPlaying = isPlaying
        let savedTime = (loadedMeetingID == meetingID) ? currentTime : 0
        guard load(meetingID: meetingID, mainPath: mainPath, channel: channel, autoPlay: false) else { return }
        if savedTime > 0 && savedTime < duration {
            player?.currentTime = savedTime
            currentTime = savedTime
        }
        if wasPlaying {
            player?.enableRate = true
            player?.rate = playbackRate
            if player?.play() == true {
                isPlaying = true
                startTimer()
            }
        }
    }

    @discardableResult
    private func load(meetingID: UUID, mainPath: String, channel: Channel, autoPlay: Bool) -> Bool {
        stop()
        errorMessage = ""
        guard let url = Self.urlForChannel(channel, mainPath: mainPath) else {
            errorMessage = "Không tìm thấy tệp âm thanh (\(channel.rawValue))."
            return false
        }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.enableRate = true
            p.rate = playbackRate
            p.prepareToPlay()
            player = p
            loadedMeetingID = meetingID
            loadedPath = url.path
            activeChannel = channel
            duration = p.duration
            currentTime = 0
            if autoPlay {
                if p.play() {
                    isPlaying = true
                    startTimer()
                }
            }
            return true
        } catch {
            errorMessage = "Không phát được file ghi âm: \(error.localizedDescription)"
            return false
        }
    }

    func seek(to seconds: Double) {
        guard let p = player else { return }
        let clamped = max(0, min(p.duration, seconds))
        p.currentTime = clamped
        currentTime = clamped
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func cycleRate() {
        let rates: [Float] = [1.0, 1.25, 1.5, 2.0]
        if let idx = rates.firstIndex(where: { abs($0 - playbackRate) < 0.05 }) {
            playbackRate = rates[(idx + 1) % rates.count]
        } else {
            playbackRate = 1.0
        }
        if let p = player {
            p.enableRate = true
            p.rate = playbackRate
        }
    }

    func stop() {
        stopTimer()
        player?.stop()
        player = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        loadedPath = ""
        loadedMeetingID = nil
    }

    private func startTimer() {
        stopTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player else { return }
                self.currentTime = p.currentTime
                self.isPlaying = p.isPlaying
                if !p.isPlaying {
                    self.stopTimer()
                }
            }
        }
    }

    private func stopTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.currentTime = self.duration
            self.stopTimer()
        }
    }

    static func formatTime(_ sec: Double) -> String {
        let total = max(0, Int(sec.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
