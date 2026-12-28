import Foundation

// MARK: - Thread-safe 16 kHz 16-bit Mono WAV Dual-Source Mixer (Mic + System Audio + Speaker Energy Gate)

final class MeetingWavMixer: @unchecked Sendable {
    private let lock = NSLock()
    private let targetRate: Double = 16_000
    private var fileHandle: FileHandle?
    private var dataBytes: UInt32 = 0
    // Dual-track Fireflies-style isolated WAVs (Track A = Mic / Bạn, Track B = System / Người bên kia)
    private var micTrackHandle: FileHandle?
    private var micTrackBytes: UInt32 = 0
    private var sysTrackHandle: FileHandle?
    private var sysTrackBytes: UInt32 = 0

    // Rolling in-memory 16kHz Int16 ring buffers for live dual-track Groq Whisper streaming (max 30s = ~1.9MB)
    private var liveMicRing: [Int16] = []
    private var liveSysRing: [Int16] = []
    private var liveRingStartSample: Int = 0
    private let maxLiveRingSamples: Int = 16_000 * 30

    private var micFracPos: Double = 0
    private var sysFracPos: Double = 0
    private var micFIFO: [Float] = []
    private var sysFIFO: [Float] = []
    private var sysEnabled: Bool = false
    private var hasSeenSystemAudio: Bool = false

    private var lastMicLevel: Float = 0
    private var lastSysLevel: Float = 0
    private var micEMA: Float = 0
    private var sysEMA: Float = 0
    private var micNoiseFloor: Float = 0.012
    private var sysNoiseFloor: Float = 0.003
    private var micSpeechEMA: Float = 0
    private var sysSpeechEMA: Float = 0
    private var micVoiceTicks: Int = 0
    private var sysVoiceTicks: Int = 0
    private var lastSpeaker: String = "Bạn"
    private var micBoostGain: Float = 1.0

    /// Called OUTSIDE `lock` with clean mixed 16 kHz mono Float32 samples + dominant speaker ("Bạn" / "Người bên kia").
    var onMixed16k: (([Float], String) -> Void)?

    func startFile(at url: URL, micURL: URL? = nil, sysURL: URL? = nil, mixSystemAudio: Bool, micGain: Float = 1.0) throws {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        let emptyHdr = Self.makeWavHeader(sampleRate: UInt32(targetRate), channels: 1, bitsPerSample: 16, dataSize: 0)
        fh.write(emptyHdr)
        fileHandle = fh
        dataBytes = 0

        if let micURL {
            FileManager.default.createFile(atPath: micURL.path, contents: nil)
            if let mfh = try? FileHandle(forWritingTo: micURL) {
                mfh.write(emptyHdr)
                micTrackHandle = mfh
                micTrackBytes = 0
            }
        }
        if let sysURL, mixSystemAudio {
            FileManager.default.createFile(atPath: sysURL.path, contents: nil)
            if let sfh = try? FileHandle(forWritingTo: sysURL) {
                sfh.write(emptyHdr)
                sysTrackHandle = sfh
                sysTrackBytes = 0
            }
        }

        micFracPos = 0
        sysFracPos = 0
        micFIFO.removeAll(keepingCapacity: true)
        sysFIFO.removeAll(keepingCapacity: true)
        sysEnabled = mixSystemAudio
        hasSeenSystemAudio = false
        micBoostGain = max(1.0, min(3.0, micGain))
        lastMicLevel = 0
        lastSysLevel = 0
        micEMA = 0
        sysEMA = 0
        micNoiseFloor = 0.012
        sysNoiseFloor = 0.003
        micSpeechEMA = 0
        sysSpeechEMA = 0
        micVoiceTicks = 0
        sysVoiceTicks = 0
        lastSpeaker = "Bạn"
        liveMicRing.removeAll(keepingCapacity: true)
        liveSysRing.removeAll(keepingCapacity: true)
        liveRingStartSample = 0
    }

    struct LiveDualChunk {
        let micWav: Data
        let sysWav: Data
        let micRMS: Float
        let sysRMS: Float
        let startSample: Int
        let endSample: Int
    }

    /// Snapshots [fromSample ..< endSample] of both tracks into standalone 16kHz mono WAV blobs
    /// without touching FileHandles on disk (zero I/O contention during live recording!).
    func extractLiveDualChunk(fromSample: Int, minSamples: Int = 16_000 * 5) -> LiveDualChunk? {
        lock.lock()
        defer { lock.unlock() }
        let totalEnd = liveRingStartSample + min(liveMicRing.count, liveSysRing.count)
        let effectiveStart = max(fromSample, liveRingStartSample)
        let available = totalEnd - effectiveStart
        guard available >= minSamples else { return nil }
        let startOffset = effectiveStart - liveRingStartSample
        let endOffset = startOffset + available
        let micSlice = Array(liveMicRing[startOffset..<endOffset])
        let sysSlice = Array(liveSysRing[startOffset..<endOffset])

        func rmsInt16(_ arr: [Int16]) -> Float {
            guard !arr.isEmpty else { return 0 }
            var sum: Double = 0
            for v in arr {
                let f = Double(v) / 32768.0
                sum += f * f
            }
            return Float(sqrt(sum / Double(arr.count)))
        }
        func wrapWav(_ arr: [Int16]) -> Data {
            let byteCount = UInt32(arr.count * 2)
            var data = Self.makeWavHeader(sampleRate: UInt32(targetRate), channels: 1, bitsPerSample: 16, dataSize: byteCount)
            arr.withUnsafeBytes { raw in data.append(contentsOf: raw) }
            return data
        }

        return LiveDualChunk(
            micWav: wrapWav(micSlice),
            sysWav: wrapWav(sysSlice),
            micRMS: rmsInt16(micSlice),
            sysRMS: rmsInt16(sysSlice),
            startSample: effectiveStart,
            endSample: totalEnd
        )
    }

    private func appendLiveRingLocked(mic: [Float]?, sys: [Float]?, count: Int) {
        guard count > 0 else { return }
        liveMicRing.reserveCapacity(liveMicRing.count + count)
        liveSysRing.reserveCapacity(liveSysRing.count + count)
        for i in 0..<count {
            let mv = (mic != nil && i < mic!.count && mic![i].isFinite) ? max(-1.0, min(1.0, mic![i])) : 0
            let sv = (sys != nil && i < sys!.count && sys![i].isFinite) ? max(-1.0, min(1.0, sys![i])) : 0
            liveMicRing.append(Int16(mv * 32767.0))
            liveSysRing.append(Int16(sv * 32767.0))
        }
        let excess = liveMicRing.count - maxLiveRingSamples
        if excess > 0 {
            liveMicRing.removeFirst(excess)
            liveSysRing.removeFirst(excess)
            liveRingStartSample += excess
        }
    }

    /// Consumes accumulated voice-activity ticks over the current utterance window and resets for the next bubble.
    /// Uses SNR voice-tick voting instead of raw `rms^2` so loud digital PCM on System Audio NEVER drowns out a quieter room mic!
    func consumeUtteranceSpeaker() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard sysEnabled else { return "Bạn" }
        let mTicks = micVoiceTicks
        let sTicks = sysVoiceTicks
        micVoiceTicks = 0
        sysVoiceTicks = 0

        if mTicks > 0 || sTicks > 0 {
            if mTicks >= sTicks {
                lastSpeaker = "Bạn"
            } else {
                lastSpeaker = "Người bên kia"
            }
        } else {
            lastSpeaker = dominantSpeakerLocked()
        }
        return lastSpeaker
    }

    func peekUtteranceSpeaker() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard sysEnabled else { return "Bạn" }
        // Real-time silence gate: if remote side is silent right now and user is speaking -> 100% "Bạn"!
        let micActive = micSpeechEMA > 0.0055
        let sysActive = sysSpeechEMA > 0.010
        if micActive && !sysActive {
            lastSpeaker = "Bạn"
            return "Bạn"
        }
        if sysActive && !micActive {
            lastSpeaker = "Người bên kia"
            return "Người bên kia"
        }
        if micVoiceTicks > 0 || sysVoiceTicks > 0 {
            let winner = micVoiceTicks >= sysVoiceTicks ? "Bạn" : "Người bên kia"
            lastSpeaker = winner
            return winner
        }
        return dominantSpeakerLocked()
    }

    func disableSystemAudioMixing() {
        var emitted: [([Float], String)] = []
        var cb: (([Float], String) -> Void)?
        lock.lock()
        sysEnabled = false
        sysEMA = 0
        sysSpeechEMA = 0
        sysVoiceTicks = 0
        lastSpeaker = "Bạn"
        emitted = flushAvailableLocked()
        cb = onMixed16k
        lock.unlock()
        if let cb {
            for (chunk, spk) in emitted { cb(chunk, spk) }
        }
    }

    func consumePeakLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        let level = max(lastMicLevel, lastSysLevel)
        lastMicLevel = 0
        lastSysLevel = 0
        return level
    }

    func currentSpeaker() -> String {
        lock.lock()
        defer { lock.unlock() }
        return dominantSpeakerLocked()
    }

    private func dominantSpeakerLocked() -> String {
        guard sysEnabled else { return "Bạn" }
        // Room mic speech is ~3x quieter in raw amplitude than digital PCM on system audio
        let micNorm = micSpeechEMA * 3.0
        let sysNorm = sysSpeechEMA
        if micNorm > 0.016 && micNorm >= sysNorm * 0.85 {
            lastSpeaker = "Bạn"
        } else if sysNorm > 0.012 && sysNorm > micNorm * 1.15 {
            lastSpeaker = "Người bên kia"
        }
        return lastSpeaker
    }

    func appendMic(_ samples: UnsafePointer<Float>, count: Int, inputSampleRate: Double) {
        guard count > 0, inputSampleRate > 0 else { return }
        var emitted: [([Float], String)] = []
        var cb: (([Float], String) -> Void)?

        lock.lock()
        guard fileHandle != nil else {
            lock.unlock()
            return
        }
        var resampled = resample(samples, count: count, inputRate: inputSampleRate, fracPos: &micFracPos)
        let rawRMS = Self.computeRMS(resampled)
        // Adaptive noise floor (adapts quickly downward to quiet room, slowly upward on sustained hum)
        if rawRMS < micNoiseFloor {
            micNoiseFloor = micNoiseFloor * 0.80 + rawRMS * 0.20
        } else if rawRMS < micNoiseFloor * 1.45 {
            micNoiseFloor = micNoiseFloor * 0.97 + rawRMS * 0.03
        }
        micNoiseFloor = max(0.002, min(0.035, micNoiseFloor))
        let micExcess = max(0, rawRMS - micNoiseFloor * 1.35)
        micEMA = micEMA * 0.68 + rawRMS * 0.32
        micSpeechEMA = micSpeechEMA * 0.62 + micExcess * 0.38
        if micExcess > 0.006 {
            micVoiceTicks += 1
        }
        if micBoostGain > 1.01 {
            let g = micBoostGain
            for i in 0..<resampled.count {
                resampled[i] = max(-0.98, min(0.98, resampled[i] * g))
            }
        }
        lastMicLevel = max(lastMicLevel, Self.rmsToBar(rawRMS * micBoostGain))
        micFIFO.append(contentsOf: resampled)
        emitted = flushAvailableLocked()
        cb = onMixed16k
        lock.unlock()

        if let cb {
            for (chunk, spk) in emitted { cb(chunk, spk) }
        }
    }

    func appendSystem(_ samples: UnsafePointer<Float>, count: Int, inputSampleRate: Double) {
        guard count > 0, inputSampleRate > 0 else { return }
        var emitted: [([Float], String)] = []
        var cb: (([Float], String) -> Void)?

        lock.lock()
        guard fileHandle != nil else {
            lock.unlock()
            return
        }
        sysEnabled = true
        hasSeenSystemAudio = true
        let resampled = resample(samples, count: count, inputRate: inputSampleRate, fracPos: &sysFracPos)
        let rms = Self.computeRMS(resampled)
        // Track remote office ambient noise floor up to 0.065 so noisy caller rooms NEVER falsely lock speaker to "Người bên kia"!
        if rms < sysNoiseFloor {
            sysNoiseFloor = sysNoiseFloor * 0.80 + rms * 0.20
        } else if rms < sysNoiseFloor * 2.2 {
            sysNoiseFloor = sysNoiseFloor * 0.94 + rms * 0.06
        }
        sysNoiseFloor = max(0.001, min(0.065, sysNoiseFloor))
        let sysThreshold = max(0.012, sysNoiseFloor * 1.65)
        let sysExcess = max(0, rms - sysThreshold)
        sysEMA = sysEMA * 0.68 + rms * 0.32
        sysSpeechEMA = sysSpeechEMA * 0.62 + sysExcess * 0.38
        if sysExcess > max(0.012, sysNoiseFloor * 0.55) {
            sysVoiceTicks += 1
        }
        lastSysLevel = max(lastSysLevel, Self.rmsToBar(rms))
        sysFIFO.append(contentsOf: resampled)
        emitted = flushAvailableLocked()
        cb = onMixed16k
        lock.unlock()

        if let cb {
            for (chunk, spk) in emitted { cb(chunk, spk) }
        }
    }

    private func flushAvailableLocked() -> [([Float], String)] {
        var out: [([Float], String)] = []
        let spk = dominantSpeakerLocked()

        if !sysEnabled {
            if !micFIFO.isEmpty {
                let chunk = micFIFO
                micFIFO.removeAll(keepingCapacity: true)
                writeChunkLocked(chunk)
                writeTrackLocked(chunk, to: micTrackHandle, bytes: &micTrackBytes)
                // Keep sys.wav sample-aligned if BT HFP guard pauses and later auto-resumes system capture!
                writeSilenceLocked(count: chunk.count, to: sysTrackHandle, bytes: &sysTrackBytes)
                appendLiveRingLocked(mic: chunk, sys: nil, count: chunk.count)
                out.append((chunk, "Bạn"))
            }
            return out
        }

        let common = min(micFIFO.count, sysFIFO.count)
        if common > 0 {
            let mSlice = Array(micFIFO.prefix(common))
            let sSlice = Array(sysFIFO.prefix(common))
            var mixed = [Float](repeating: 0, count: common)
            // Keep mic prominent (0.95) & gently tame digital PCM sys (0.65) in the mixed live-STT feed
            // so loud remote voices never drown out the user's mic in Apple Speech!
            for i in 0..<common {
                mixed[i] = max(-1.0, min(1.0, mSlice[i] * 0.95 + sSlice[i] * 0.65))
            }
            micFIFO.removeFirst(common)
            sysFIFO.removeFirst(common)
            writeChunkLocked(mixed)
            // Exact sample-aligned dual tracks for pinpoint timestamp diarization!
            writeTrackLocked(mSlice, to: micTrackHandle, bytes: &micTrackBytes)
            writeTrackLocked(sSlice, to: sysTrackHandle, bytes: &sysTrackBytes)
            appendLiveRingLocked(mic: mSlice, sys: sSlice, count: common)
            out.append((mixed, spk))
        }

        // Keep latency tight (<200ms) once system audio is streaming, while allowing a 1.5s startup
        // grace window so SCStream initialization never shifts track B (-sys.wav) out of sync!
        let maxLag = hasSeenSystemAudio ? 3200 : 24_000
        if micFIFO.count > maxLag {
            let drainCount = micFIFO.count - (hasSeenSystemAudio ? 1200 : 8000)
            let chunk = Array(micFIFO.prefix(drainCount))
            micFIFO.removeFirst(drainCount)
            writeChunkLocked(chunk)
            writeTrackLocked(chunk, to: micTrackHandle, bytes: &micTrackBytes)
            writeSilenceLocked(count: drainCount, to: sysTrackHandle, bytes: &sysTrackBytes)
            appendLiveRingLocked(mic: chunk, sys: nil, count: drainCount)
            out.append((chunk, "Bạn"))
        }
        if sysFIFO.count > 3200 {
            let drainCount = sysFIFO.count - 1200
            let chunk = Array(sysFIFO.prefix(drainCount))
            sysFIFO.removeFirst(drainCount)
            writeChunkLocked(chunk)
            writeTrackLocked(chunk, to: sysTrackHandle, bytes: &sysTrackBytes)
            writeSilenceLocked(count: drainCount, to: micTrackHandle, bytes: &micTrackBytes)
            appendLiveRingLocked(mic: nil, sys: chunk, count: drainCount)
            out.append((chunk, "Người bên kia"))
        }
        return out
    }

    private func writeTrackLocked(_ samples: [Float], to fh: FileHandle?, bytes: inout UInt32) {
        guard let fh, !samples.isEmpty else { return }
        var int16Samples = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let v = samples[i].isFinite ? samples[i] : 0
            let clamped = max(-1.0, min(1.0, v))
            int16Samples[i] = Int16(clamped * 32767.0)
        }
        int16Samples.withUnsafeBytes { raw in
            fh.write(Data(raw))
            bytes = bytes &+ UInt32(raw.count)
        }
    }

    private func writeSilenceLocked(count: Int, to fh: FileHandle?, bytes: inout UInt32) {
        guard let fh, count > 0 else { return }
        let zeros = Data(count: count * 2)
        fh.write(zeros)
        bytes = bytes &+ UInt32(zeros.count)
    }

    private func writeChunkLocked(_ samples: [Float]) {
        guard let fh = fileHandle, !samples.isEmpty else { return }
        var int16Samples = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let v = samples[i].isFinite ? samples[i] : 0
            let clamped = max(-1.0, min(1.0, v))
            int16Samples[i] = Int16(clamped * 32767.0)
        }
        int16Samples.withUnsafeBytes { raw in
            fh.write(Data(raw))
            dataBytes = dataBytes &+ UInt32(raw.count)
        }
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        if !micFIFO.isEmpty || !sysFIFO.isEmpty {
            let total = max(micFIFO.count, sysFIFO.count)
            var mTail = [Float](repeating: 0, count: total)
            var sTail = [Float](repeating: 0, count: total)
            var tail = [Float](repeating: 0, count: total)
            for i in 0..<total {
                let m = i < micFIFO.count ? micFIFO[i] : 0
                let s = i < sysFIFO.count ? sysFIFO[i] : 0
                mTail[i] = m
                sTail[i] = s
                tail[i] = max(-1.0, min(1.0, m * 0.90 + s * 0.90))
            }
            micFIFO.removeAll()
            sysFIFO.removeAll()
            writeChunkLocked(tail)
            writeTrackLocked(mTail, to: micTrackHandle, bytes: &micTrackBytes)
            writeTrackLocked(sTail, to: sysTrackHandle, bytes: &sysTrackBytes)
        }
        closeLocked()
    }

    private func closeLocked() {
        func finalize(_ fh: FileHandle?, bytes: UInt32) {
            guard let fh else { return }
            do {
                try fh.seek(toOffset: 0)
                fh.write(Self.makeWavHeader(sampleRate: UInt32(targetRate), channels: 1, bitsPerSample: 16, dataSize: bytes))
                try fh.close()
            } catch {}
        }
        finalize(fileHandle, bytes: dataBytes)
        finalize(micTrackHandle, bytes: micTrackBytes)
        finalize(sysTrackHandle, bytes: sysTrackBytes)
        fileHandle = nil
        micTrackHandle = nil
        sysTrackHandle = nil
        dataBytes = 0
        micTrackBytes = 0
        sysTrackBytes = 0
    }

    private func resample(_ samples: UnsafePointer<Float>, count: Int, inputRate: Double, fracPos: inout Double) -> [Float] {
        let ratio = inputRate / targetRate
        var out: [Float] = []
        out.reserveCapacity(Int(Double(count) / max(ratio, 0.1)) + 4)
        var pos = fracPos
        while pos < Double(count) {
            let idx = Int(pos)
            let s: Float
            if idx + 1 < count {
                let frac = Float(pos - Double(idx))
                s = samples[idx] * (1.0 - frac) + samples[idx + 1] * frac
            } else {
                s = samples[idx]
            }
            out.append(s)
            pos += ratio
        }
        fracPos = pos - Double(count)
        return out
    }

    private static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return sqrt(sum / Float(samples.count))
    }

    private static func rmsToBar(_ rms: Float) -> Float {
        let db = 20 * log10(max(rms, 0.00001))
        return max(0, min(1, (db + 60) / 52))
    }

    private static func makeWavHeader(sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16, dataSize: UInt32) -> Data {
        var header = Data()
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let chunkSize: UInt32 = 36 &+ dataSize
        func appendLE<T: FixedWidthInteger>(_ val: T) {
            var le = val.littleEndian
            header.append(Data(bytes: &le, count: MemoryLayout<T>.size))
        }
        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        appendLE(chunkSize)
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45])
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        appendLE(dataSize)
        return header
    }
}
