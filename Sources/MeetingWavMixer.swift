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
    private var micWindowEnergy: Double = 0
    private var sysWindowEnergy: Double = 0
    private var lastSpeaker: String = "Bạn"

    /// Called OUTSIDE `lock` with clean mixed 16 kHz mono Float32 samples + dominant speaker ("Bạn" / "Người bên kia").
    var onMixed16k: (([Float], String) -> Void)?

    func startFile(at url: URL, micURL: URL? = nil, sysURL: URL? = nil, mixSystemAudio: Bool) throws {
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
        lastMicLevel = 0
        lastSysLevel = 0
        micEMA = 0
        sysEMA = 0
        micWindowEnergy = 0
        sysWindowEnergy = 0
        lastSpeaker = "Bạn"
    }

    /// Consumes accumulated Mic vs System energy over the current utterance window and resets for the next bubble.
    /// Much more accurate than instant RMS — immune to short breaths, pauses, or tiny line echoes!
    func consumeUtteranceSpeaker() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard sysEnabled else { return "Bạn" }
        let m = micWindowEnergy
        let s = sysWindowEnergy
        micWindowEnergy = 0
        sysWindowEnergy = 0

        // System audio (digital PCM) tends to be ~20-35% louder than room mic acoustics
        if s > 0.0005 || m > 0.0005 {
            if s > m * 1.35 {
                lastSpeaker = "Người bên kia"
            } else if m > s * 0.90 {
                lastSpeaker = "Bạn"
            }
        }
        return lastSpeaker
    }

    func peekUtteranceSpeaker() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard sysEnabled else { return "Bạn" }
        if sysWindowEnergy > micWindowEnergy * 1.40 && sysWindowEnergy > 0.0008 {
            return "Người bên kia"
        }
        if micWindowEnergy > sysWindowEnergy * 0.95 && micWindowEnergy > 0.0008 {
            return "Bạn"
        }
        return lastSpeaker
    }

    func disableSystemAudioMixing() {
        var emitted: [([Float], String)] = []
        var cb: (([Float], String) -> Void)?
        lock.lock()
        sysEnabled = false
        sysEMA = 0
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
        if sysEMA > micEMA * 1.35 && sysEMA > 0.018 {
            lastSpeaker = "Người bên kia"
        } else if micEMA > 0.014 {
            lastSpeaker = "Bạn"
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
        let resampled = resample(samples, count: count, inputRate: inputSampleRate, fracPos: &micFracPos)
        let rms = Self.computeRMS(resampled)
        micEMA = micEMA * 0.72 + rms * 0.28
        if rms > 0.012 {
            micWindowEnergy += Double(rms * rms) * Double(resampled.count)
        }
        lastMicLevel = max(lastMicLevel, Self.rmsToBar(rms))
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
        sysEMA = sysEMA * 0.72 + rms * 0.28
        if rms > 0.018 {
            sysWindowEnergy += Double(rms * rms) * Double(resampled.count)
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
                out.append((chunk, "Bạn"))
            }
            return out
        }

        let common = min(micFIFO.count, sysFIFO.count)
        if common > 0 {
            let mSlice = Array(micFIFO.prefix(common))
            let sSlice = Array(sysFIFO.prefix(common))
            var mixed = [Float](repeating: 0, count: common)
            for i in 0..<common {
                mixed[i] = max(-1.0, min(1.0, mSlice[i] * 0.90 + sSlice[i] * 0.90))
            }
            micFIFO.removeFirst(common)
            sysFIFO.removeFirst(common)
            writeChunkLocked(mixed)
            // Exact sample-aligned dual tracks for pinpoint timestamp diarization!
            writeTrackLocked(mSlice, to: micTrackHandle, bytes: &micTrackBytes)
            writeTrackLocked(sSlice, to: sysTrackHandle, bytes: &sysTrackBytes)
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
            out.append((chunk, "Bạn"))
        }
        if sysFIFO.count > 3200 {
            let drainCount = sysFIFO.count - 1200
            let chunk = Array(sysFIFO.prefix(drainCount))
            sysFIFO.removeFirst(drainCount)
            writeChunkLocked(chunk)
            writeTrackLocked(chunk, to: sysTrackHandle, bytes: &sysTrackBytes)
            writeSilenceLocked(count: drainCount, to: micTrackHandle, bytes: &micTrackBytes)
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
