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

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var audioEngine: AVAudioEngine?
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var committedPrefixLength: Int = 0
    private var activeSegmentID: UUID?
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
                    self.statusText = "Chưa có quyền Micro (mở Cài đặt hệ thống › Quyền riêng tư › Micro)"
                    return
                }
                self.beginCapture(enableLiveSpeech: enableLiveSpeech)
            }
        }
    }

    private func beginCapture(enableLiveSpeech: Bool) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let outURL = recordingsDir.appendingPathComponent("hop-\(stamp).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let rec = try AVAudioRecorder(url: outURL, settings: settings)
            rec.prepareToRecord()
            rec.record()
            recorder = rec
            recorder?.isMeteringEnabled = true
            lastAudioURL = outURL
            elapsedSeconds = 0
            liveTranscript = ""
            segments = []
            committedPrefixLength = 0
            activeSegmentID = nil
            isRecording = true
            statusText = "Đang ghi âm cuộc họp…"

            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.elapsedSeconds += 0.25
                    self.recorder?.updateMeters()
                    let db = self.recorder?.averagePower(forChannel: 0) ?? -60
                    let norm = max(0, min(1, (db + 52) / 52))
                    self.audioLevel = norm
                }
            }

            if enableLiveSpeech {
                startLiveSpeech()
            }
        } catch {
            statusText = "Không khởi động được ghi âm: \(error.localizedDescription)"
        }
    }

    private func startLiveSpeech() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self, status == .authorized, let recognizer = self.speechRecognizer, recognizer.isAvailable else { return }
                do {
                    let engine = AVAudioEngine()
                    let req = SFSpeechAudioBufferRecognitionRequest()
                    req.shouldReportPartialResults = true
                    if recognizer.supportsOnDeviceRecognition {
                        req.requiresOnDeviceRecognition = true
                    }
                    let inputNode = engine.inputNode
                    let fmt = inputNode.outputFormat(forBus: 0)
                    inputNode.removeTap(onBus: 0)
                    inputNode.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buffer, _ in
                        req.append(buffer)
                    }
                    engine.prepare()
                    try engine.start()
                    self.audioEngine = engine
                    self.recognitionRequest = req
                    self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
                        Task { @MainActor in
                            guard let self else { return }
                            if let result {
                                let full = result.bestTranscription.formattedString
                                self.liveTranscript = full
                                self.updateRealtimeSegments(from: full, isFinal: result.isFinal)
                            }
                            if err != nil {
                                self.stopLiveSpeech()
                            }
                        }
                    }
                    self.statusText = "Đang ghi âm cuộc họp & chép lời trực tiếp…"
                } catch {
                    // Recording .m4a still continues smoothly even if live speech fails
                }
            }
        }
    }

    private func stopLiveSpeech() {
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func updateRealtimeSegments(from fullText: String, isFinal: Bool) {
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Split into readable speaker-style chunks (~140 chars or sentence endings)
        let tailStart = trimmed.index(trimmed.startIndex, offsetBy: min(committedPrefixLength, trimmed.count))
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

        // Rotate to a new timestamped bubble when chunk grows past ~135 chars or ends a sentence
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
        timer?.invalidate()
        timer = nil
        stopLiveSpeech()
        audioLevel = 0
        let dur = elapsedSeconds
        recorder?.stop()
        recorder = nil
        isRecording = false
        statusText = "Đã dừng & lưu bản ghi (\(formatDuration(dur)))"
        return (lastAudioURL, dur, formattedTranscript())
    }

    /// Transcribe an audio file via selected STT engine (Local macOS Speech, Local whisper-cli, Groq Whisper, or Gemini).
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
            statusText = "Đang chép lời bằng macOS Speech (Local)…"
            return await transcribeWithAppleSpeech(url: url)

        case .whisperLocal:
            statusText = "Đang chép lời bằng whisper-cli (Local)…"
            return await transcribeWithWhisperCLI(audioURL: url, modelPath: whisperModelPath)

        case .groqWhisper:
            guard allowCloud else {
                statusText = "Bị chặn: Hãy bật 'Cho phép AI Cloud' cho cuộc họp này trước khi gửi audio lên Groq."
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
                statusText = "Bị chặn: Hãy bật 'Cho phép AI Cloud' cho cuộc họp này trước khi gửi audio lên Gemini."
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
            statusText = "Chưa cấp quyền Nhận dạng giọng nói (Speech Recognition)"
            return nil
        }
        let req = SFSpeechURLRecognitionRequest(url: url)
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        return await withCheckedContinuation { cont in
            var resumed = false
            recognizer.recognitionTask(with: req) { result, error in
                if let result, result.isFinal, !resumed {
                    resumed = true
                    Task { @MainActor in self.statusText = "Đã chép lời xong (Local)" }
                    cont.resume(returning: result.bestTranscription.formattedString)
                } else if error != nil, !resumed {
                    resumed = true
                    Task { @MainActor in self.statusText = "Không nhận dạng được giọng nói từ file này." }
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

        // Convert audio to 16kHz mono wav via ffmpeg for whisper-cli
        let tempWav = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("goda-hop-\(UUID().uuidString).wav")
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
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(audioURL.lastPathComponent)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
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
