import AVFoundation
import Foundation
import Speech

struct TranscriptSegment: Identifiable, Hashable {
    let id: UUID
    let speaker: String
    let timestampText: String
    var text: String
    let isLive: Bool
}

@MainActor
final class MeetingRecorder: NSObject, ObservableObject {
    @Published var isRecording: Bool = false
    @Published var isTranscribing: Bool = false
    @Published var elapsedSeconds: Double = 0
    @Published var liveTranscript: String = ""
    @Published var segments: [TranscriptSegment] = []
    @Published var audioLevel: Float = 0
    @Published var statusText: String = "Sẵn sàng ghi âm cuộc họp"
    @Published var lastAudioURL: URL?

    private var timer: Timer?
    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var committedPrefixLength: Int = 0
    private var activeSegmentID: UUID?
    private var usedOnDeviceFallback: Bool = false
    private let recordingsDir: URL

    override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        recordingsDir = appSupport.appendingPathComponent("GODA Chat/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))
        super.init()
    }

    func startRecording(enableLiveSpeech: Bool = true) {
        guard !isRecording else { return }

        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    self.statusText = "Chưa cấp quyền Micro (Cài đặt hệ thống › Quyền riêng tư › Micro)"
                    return
                }
                if enableLiveSpeech {
                    SFSpeechRecognizer.requestAuthorization { [weak self] speechStatus in
                        Task { @MainActor in
                            guard let self else { return }
                            let canSpeech = (speechStatus == .authorized)
                            if !canSpeech {
                                self.statusText = "Đã bật Micro, nhưng chưa có quyền Nhận dạng giọng nói (Cài đặt hệ thống › Quyền riêng tư › Nhận dạng giọng nói)"
                            }
                            self.beginUnifiedEngine(enableLiveSpeech: canSpeech, requireOnDevice: true)
                        }
                    }
                } else {
                    self.beginUnifiedEngine(enableLiveSpeech: false, requireOnDevice: false)
                }
            }
        }
    }

    /// Uses a SINGLE AVAudioEngine input tap for:
    /// 1) Live audio file recording (.caf PCM -> no dual-mic conflict!)
    /// 2) Live waveform RMS meter
    /// 3) Live SFSpeechAudioBufferRecognitionRequest (vi-VN)
    private func beginUnifiedEngine(enableLiveSpeech: Bool, requireOnDevice: Bool) {
        stopInternalEngine()

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let outURL = recordingsDir.appendingPathComponent("hop-\(stamp).caf")

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else {
            statusText = "Không phát hiện được tín hiệu Micro mặc định. Hãy kiểm tra Cài đặt hệ thống › Âm thanh."
            return
        }

        do {
            let file = try AVAudioFile(
                forWriting: outURL,
                settings: inputFormat.settings,
                commonFormat: inputFormat.commonFormat,
                interleaved: inputFormat.isInterleaved
            )
            self.audioFile = file
            self.lastAudioURL = outURL
        } catch {
            statusText = "Không tạo được file ghi âm: \(error.localizedDescription)"
            return
        }

        if enableLiveSpeech, let recognizer = speechRecognizer, recognizer.isAvailable {
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.taskHint = .dictation
            if requireOnDevice && recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
            }
            self.recognitionRequest = req
            self.usedOnDeviceFallback = !requireOnDevice

            self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        let full = result.bestTranscription.formattedString
                        self.liveTranscript = full
                        self.updateRealtimeSegments(from: full, isFinal: result.isFinal)
                        self.statusText = "Đang ghi âm cuộc họp & chép lời trực tiếp (vi-VN)…"
                    }
                    if let err {
                        let nsErr = err as NSError
                        // If on-device offline pack isn't ready yet, auto-retry ONCE with standard Apple Speech!
                        if requireOnDevice && !self.usedOnDeviceFallback && self.isRecording {
                            self.usedOnDeviceFallback = true
                            self.restartRecognitionOnlineOnly()
                        } else if self.isRecording {
                            // Keep recording audio cleanly, and report why live text paused
                            self.statusText = "Đang ghi âm (nhận dạng trực tiếp tạm dừng: \(nsErr.localizedDescription))"
                        }
                    }
                }
            }
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            // 1) Write audio to file
            try? self.audioFile?.write(from: buffer)
            // 2) Feed live speech recognizer
            self.recognitionRequest?.append(buffer)
            // 3) Compute real-time RMS audio meter
            let level = Self.computeRMSLevel(buffer)
            Task { @MainActor in
                self.audioLevel = level
            }
        }

        do {
            engine.prepare()
            try engine.start()
            self.audioEngine = engine
            self.elapsedSeconds = 0
            self.liveTranscript = ""
            self.segments = []
            self.committedPrefixLength = 0
            self.activeSegmentID = nil
            self.isRecording = true

            let micName = AVCaptureDevice.default(for: .audio)?.localizedName ?? "Micro"
            self.statusText = enableLiveSpeech
                ? "Đang ghi âm (\(micName)) — đang lắng nghe tiếng Việt…"
                : "Đang ghi âm (\(micName))…"

            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.elapsedSeconds += 0.25 }
            }
        } catch {
            statusText = "Lỗi khởi động Micro: \(error.localizedDescription)"
            stopInternalEngine()
        }
    }

    private func restartRecognitionOnlineOnly() {
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil

        guard isRecording, let recognizer = speechRecognizer, recognizer.isAvailable else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = false
        req.taskHint = .dictation
        self.recognitionRequest = req
        self.statusText = "Đang ghi âm — chuyển sang Apple Speech (vi-VN)…"

        self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    let full = result.bestTranscription.formattedString
                    self.liveTranscript = full
                    self.updateRealtimeSegments(from: full, isFinal: result.isFinal)
                    self.statusText = "Đang ghi âm cuộc họp & chép lời trực tiếp (vi-VN)…"
                }
                if let err, self.isRecording {
                    self.statusText = "Đang ghi âm file audio (Speech báo: \(err.localizedDescription))"
                }
            }
        }
    }

    private static func computeRMSLevel(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let v = channelData[i]
            sum += v * v
        }
        let rms = sqrt(sum / Float(frameLength))
        let db = 20 * log10(max(rms, 0.00001))
        return max(0, min(1, (db + 55) / 55))
    }

    private func stopInternalEngine() {
        timer?.invalidate()
        timer = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        audioFile = nil
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func updateRealtimeSegments(from fullText: String, isFinal: Bool) {
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let safeOffset = min(committedPrefixLength, trimmed.count)
        let tailStart = trimmed.index(trimmed.startIndex, offsetBy: safeOffset)
        let chunk = String(trimmed[tailStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chunk.isEmpty else { return }

        if let activeID = activeSegmentID, let idx = segments.firstIndex(where: { $0.id == activeID }) {
            segments[idx].text = chunk
        } else {
            let newSeg = TranscriptSegment(
                id: UUID(),
                speaker: "Speaker 1",
                timestampText: formatDuration(elapsedSeconds),
                text: chunk,
                isLive: !isFinal
            )
            segments.append(newSeg)
            activeSegmentID = newSeg.id
        }

        let endsSentence = chunk.hasSuffix(".") || chunk.hasSuffix("?") || chunk.hasSuffix("!")
        if isFinal || chunk.count >= 135 || (endsSentence && chunk.count >= 45) {
            if let activeID = activeSegmentID, let idx = segments.firstIndex(where: { $0.id == activeID }) {
                segments[idx] = TranscriptSegment(
                    id: segments[idx].id,
                    speaker: segments[idx].speaker,
                    timestampText: segments[idx].timestampText,
                    text: segments[idx].text,
                    isLive: false
                )
            }
            committedPrefixLength = trimmed.count
            activeSegmentID = nil
        }
    }

    func formattedTranscript() -> String {
        if !segments.isEmpty {
            return segments.map { "[\($0.timestampText)] \($0.speaker): \($0.text)" }.joined(separator: "\n")
        }
        return liveTranscript
    }

    func stopRecording() -> (audioURL: URL?, duration: Double, liveText: String) {
        let dur = elapsedSeconds
        let savedText = formattedTranscript()
        let savedURL = lastAudioURL
        stopInternalEngine()
        audioLevel = 0
        isRecording = false
        statusText = "Đã dừng & lưu bản ghi (\(formatDuration(dur)))"
        return (savedURL, dur, savedText)
    }

    func transcribeFile(
        url: URL,
        mode: MeetingSTTMode,
        whisperModelPath: String,
        allowCloud: Bool
    ) async -> String? {
        isTranscribing = true
        defer { isTranscribing = false }

        switch mode {
        case .appleSpeechLocal:
            statusText = "Đang chép lời bằng macOS Speech (vi-VN)…"
            return await transcribeWithAppleSpeech(url: url)

        case .whisperLocal:
            statusText = "Đang chép lời bằng whisper-cli (Local)…"
            return await transcribeWithWhisperCLI(audioURL: url, modelPath: whisperModelPath)

        case .groqWhisper:
            guard allowCloud else {
                statusText = "Bị chặn: Hãy bật 'Cloud OK' cho cuộc họp này trước khi gửi audio lên Groq."
                return nil
            }
            let key = KeychainStore.load(.groqAPIKey)
            guard !key.isEmpty else {
                statusText = "Chưa nhập Groq API key trong Cài đặt › GODA AI & Bảo mật."
                return nil
            }
            statusText = "Đang gửi audio tới Groq Whisper…"
            return await transcribeWithGroqWhisper(audioURL: url, apiKey: key)

        case .geminiAudio:
            guard allowCloud else {
                statusText = "Bị chặn: Hãy bật 'Cloud OK' cho cuộc họp này trước khi gửi audio lên Gemini."
                return nil
            }
            let key = KeychainStore.load(.geminiAPIKey)
            guard !key.isEmpty else {
                statusText = "Chưa nhập Gemini API key trong Cài đặt › GODA AI & Bảo mật."
                return nil
            }
            statusText = "Đang chép lời qua Gemini Audio API…"
            return await transcribeWithGeminiAudio(audioURL: url, apiKey: key)
        }
    }

    private func transcribeWithAppleSpeech(url: URL) async -> String? {
        let auth = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard auth == .authorized, let recognizer = speechRecognizer, recognizer.isAvailable else {
            statusText = "Chưa cấp quyền Nhận dạng giọng nói (Cài đặt hệ thống › Quyền riêng tư › Nhận dạng giọng nói)"
            return nil
        }

        // First try on-device, then fall back to standard Apple Speech if offline asset isn't downloaded
        if let local = await runURLRecognition(recognizer: recognizer, url: url, onDevice: true) {
            statusText = "Đã chép lời xong (Local)"
            return local
        }
        if let standard = await runURLRecognition(recognizer: recognizer, url: url, onDevice: false) {
            statusText = "Đã chép lời xong (Apple Speech)"
            return standard
        }
        statusText = "Không nhận dạng được lời thoại từ file này (thử Whisper hoặc Groq Whisper)."
        return nil
    }

    private func runURLRecognition(recognizer: SFSpeechRecognizer, url: URL, onDevice: Bool) async -> String? {
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.requiresOnDeviceRecognition = onDevice && recognizer.supportsOnDeviceRecognition
        req.taskHint = .dictation
        return await withCheckedContinuation { cont in
            var resumed = false
            recognizer.recognitionTask(with: req) { result, error in
                if let result, result.isFinal, !resumed {
                    resumed = true
                    let txt = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    cont.resume(returning: txt.isEmpty ? nil : txt)
                } else if error != nil, !resumed {
                    resumed = true
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private func transcribeWithWhisperCLI(audioURL: URL, modelPath: String) async -> String? {
        let whisperBin = ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"].first {
            FileManager.default.fileExists(atPath: $0)
        }
        guard let bin = whisperBin else {
            statusText = "Không tìm thấy whisper-cli"
            return nil
        }
        guard !modelPath.isEmpty, FileManager.default.fileExists(atPath: modelPath) else {
            statusText = "Chưa chọn file model ggml-*.bin (vd: ggml-base.bin / ggml-small.bin)"
            return nil
        }

        let tempWav = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("goda-mit-\(UUID().uuidString).wav")
        let ffmpegBin = ["/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.fileExists(atPath: $0)
        }
        var inputPath = audioURL.path
        if let ff = ffmpegBin {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = ["-y", "-i", audioURL.path, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", tempWav.path]
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try? p.run()
            p.waitUntilExit()
            if p.terminationStatus == 0 { inputPath = tempWav.path }
        }
        defer { try? FileManager.default.removeItem(at: tempWav) }

        return await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-m", modelPath, "-l", "vi", "-nt", "-f", inputPath]
            let outPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = Pipe()
            do {
                try p.run()
                p.waitUntilExit()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return text.isEmpty ? nil : text
            } catch {
                return nil
            }
        }.value
    }

    private func transcribeWithGroqWhisper(audioURL: URL, apiKey: String) async -> String? {
        guard let audioData = try? Data(contentsOf: audioURL),
              let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return nil }
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField("model", "whisper-large-v3-turbo")
        appendField("language", "vi")
        let mime = audioURL.pathExtension.lowercased() == "caf" ? "audio/x-caf" : "audio/mp4"
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(audioURL.lastPathComponent)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            statusText = "Lỗi gọi Groq Whisper API"
            return nil
        }
        statusText = "Đã chép lời xong (Groq Whisper)"
        return text
    }

    private func transcribeWithGeminiAudio(audioURL: URL, apiKey: String) async -> String? {
        guard let audioData = try? Data(contentsOf: audioURL), audioData.count < 18_000_000,
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=\(apiKey)") else {
            statusText = "File quá lớn (>18MB) hoặc lỗi đọc audio cho Gemini"
            return nil
        }
        let mime: String
        switch audioURL.pathExtension.lowercased() {
        case "mp3": mime = "audio/mp3"
        case "wav": mime = "audio/wav"
        case "caf": mime = "audio/x-caf"
        default: mime = "audio/mp4"
        }
        let payload: [String: Any] = [
            "contents": [[
                "parts": [
                    ["text": "Hãy chép lại chính xác toàn bộ nội dung cuộc họp bằng tiếng Việt, tách đoạn theo người nói nếu nhận ra. Chỉ trả về phần lời thoại."],
                    ["inline_data": ["mime_type": mime, "data": audioData.base64EncodedString()]],
                ]
            ]]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.first?["text"] as? String else {
            statusText = "Lỗi gọi Gemini Audio API"
            return nil
        }
        statusText = "Đã chép lời xong (Gemini Audio)"
        return text
    }

    func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
