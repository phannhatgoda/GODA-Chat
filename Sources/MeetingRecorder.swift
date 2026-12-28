import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import ScreenCaptureKit
import Speech

struct TranscriptSegment: Identifiable, Hashable {
    let id: UUID
    let speaker: String
    let timestampText: String
    var text: String
    let isLive: Bool
}

struct AudioInputOption: Identifiable, Hashable {
    let id: String // uniqueID ("" = system default)
    let name: String
    let isBluetooth: Bool
    let isBuiltIn: Bool
}

// MARK: - Thread-safe 16 kHz 16-bit Mono WAV Dual-Source Mixer (Mic + System Audio)

private final class MeetingWavMixer: @unchecked Sendable {
    private let lock = NSLock()
    private let targetRate: Double = 16_000
    private var fileHandle: FileHandle?
    private var currentURL: URL?
    private var dataBytes: UInt32 = 0

    private var micFracPos: Double = 0
    private var sysFracPos: Double = 0
    private var micFIFO: [Float] = []
    private var sysFIFO: [Float] = []
    private var sysEnabled: Bool = false

    private var lastMicLevel: Float = 0
    private var lastSysLevel: Float = 0

    /// Called OUTSIDE `lock` with clean 16 kHz mono Float32 Mic samples (instant, zero mixer delay!)
    var onMic16k: (([Float]) -> Void)?

    func startFile(at url: URL, mixSystemAudio: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        fh.write(Self.makeWavHeader(sampleRate: UInt32(targetRate), channels: 1, bitsPerSample: 16, dataSize: 0))
        fileHandle = fh
        currentURL = url
        dataBytes = 0
        micFracPos = 0
        sysFracPos = 0
        micFIFO.removeAll(keepingCapacity: true)
        sysFIFO.removeAll(keepingCapacity: true)
        sysEnabled = mixSystemAudio
        lastMicLevel = 0
        lastSysLevel = 0
    }

    func disableSystemAudioMixing() {
        lock.lock()
        sysEnabled = false
        flushAvailableLocked()
        lock.unlock()
    }

    func consumePeakLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        let level = max(lastMicLevel, lastSysLevel)
        lastMicLevel = 0
        lastSysLevel = 0
        return level
    }

    func appendMic(_ samples: UnsafePointer<Float>, count: Int, inputSampleRate: Double) {
        guard count > 0, inputSampleRate > 0 else { return }
        var resampledCopy: [Float] = []
        var callback: (([Float]) -> Void)?

        lock.lock()
        guard fileHandle != nil else {
            lock.unlock()
            return
        }
        let resampled = resample(samples, count: count, inputRate: inputSampleRate, fracPos: &micFracPos)
        lastMicLevel = max(lastMicLevel, Self.computeLevel(resampled))
        micFIFO.append(contentsOf: resampled)
        flushAvailableLocked()
        resampledCopy = resampled
        callback = onMic16k
        lock.unlock()

        // Fire Speech feed OUTSIDE lock so audio writer never blocks Speech and vice versa!
        if !resampledCopy.isEmpty {
            callback?(resampledCopy)
        }
    }

    func appendSystem(_ samples: UnsafePointer<Float>, count: Int, inputSampleRate: Double) {
        guard count > 0, inputSampleRate > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard fileHandle != nil else { return }
        sysEnabled = true
        let resampled = resample(samples, count: count, inputRate: inputSampleRate, fracPos: &sysFracPos)
        lastSysLevel = max(lastSysLevel, Self.computeLevel(resampled))
        sysFIFO.append(contentsOf: resampled)
        flushAvailableLocked()
    }

    private func flushAvailableLocked() {
        if !sysEnabled {
            if !micFIFO.isEmpty {
                writeChunkLocked(micFIFO)
                micFIFO.removeAll(keepingCapacity: true)
            }
            return
        }

        let common = min(micFIFO.count, sysFIFO.count)
        if common > 0 {
            var mixed = [Float](repeating: 0, count: common)
            for i in 0..<common {
                mixed[i] = max(-1.0, min(1.0, micFIFO[i] * 0.90 + sysFIFO[i] * 0.90))
            }
            micFIFO.removeFirst(common)
            sysFIFO.removeFirst(common)
            writeChunkLocked(mixed)
        }

        let maxLag = 4000 // 0.25s at 16 kHz
        if micFIFO.count > maxLag {
            let drainCount = micFIFO.count - 1600
            let chunk = Array(micFIFO.prefix(drainCount))
            micFIFO.removeFirst(drainCount)
            writeChunkLocked(chunk)
        }
        if sysFIFO.count > maxLag {
            let drainCount = sysFIFO.count - 1600
            let chunk = Array(sysFIFO.prefix(drainCount))
            sysFIFO.removeFirst(drainCount)
            writeChunkLocked(chunk)
        }
    }

    private func writeChunkLocked(_ samples: [Float]) {
        guard let fh = fileHandle, !samples.isEmpty else { return }
        var int16Samples = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let clamped = max(-1.0, min(1.0, samples[i]))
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
            var tail = [Float](repeating: 0, count: total)
            for i in 0..<total {
                let m = i < micFIFO.count ? micFIFO[i] : 0
                let s = i < sysFIFO.count ? sysFIFO[i] : 0
                tail[i] = max(-1.0, min(1.0, m * 0.90 + s * 0.90))
            }
            micFIFO.removeAll()
            sysFIFO.removeAll()
            writeChunkLocked(tail)
        }
        closeLocked()
    }

    private func closeLocked() {
        guard let fh = fileHandle else { return }
        let total = dataBytes
        do {
            try fh.seek(toOffset: 0)
            fh.write(Self.makeWavHeader(sampleRate: UInt32(targetRate), channels: 1, bitsPerSample: 16, dataSize: total))
            try fh.close()
        } catch {}
        fileHandle = nil
        currentURL = nil
        dataBytes = 0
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

    private static func computeLevel(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        let rms = sqrt(sum / Float(samples.count))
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

// MARK: - Thread-safe Live Speech SampleBuffer Forwarder (direct CMSampleBuffer → Apple Speech!)

private final class LiveSpeechBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var bufferCount: Int = 0

    func setRequest(_ req: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = req
        self.bufferCount = 0
        lock.unlock()
    }

    func appendSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        let req = request
        if req != nil { bufferCount += 1 }
        lock.unlock()
        req?.appendAudioSampleBuffer(sampleBuffer)
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return bufferCount
    }

    func endAndClear() {
        lock.lock()
        let req = request
        request = nil
        bufferCount = 0
        lock.unlock()
        req?.endAudio()
    }
}

// MARK: - System Audio Capture via ScreenCaptureKit

private final class SystemAudioGrabber: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let mixer: MeetingWavMixer
    private let speechBox: LiveSpeechBox
    private let queue = DispatchQueue(label: "com.goda.chat.sysaudio")
    var onError: ((String) -> Void)?

    init(mixer: MeetingWavMixer, speechBox: LiveSpeechBox) {
        self.mixer = mixer
        self.speechBox = speechBox
        super.init()
    }

    private static func bestStreamSampleRate() -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &dev) == noErr,
              dev != AudioDeviceID(kAudioObjectUnknown) else {
            return 48_000
        }
        var srAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var sr: Double = 0
        var srSz = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(dev, &srAddr, 0, nil, &srSz, &sr) == noErr, sr > 0 else {
            return 48_000
        }
        // ScreenCaptureKit officially supports 8k, 16k, 24k, 48k — match Bluetooth HFP (16k) when active!
        if sr <= 16_000 { return 16_000 }
        if sr <= 24_000 { return 24_000 }
        return 48_000
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "GODAMiT", code: 1, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy màn hình để thu âm thanh hệ thống."])
        }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = Self.bestStreamSampleRate()
        cfg.channelCount = 1
        cfg.width = 64
        cfg.height = 64
        cfg.showsCursor = false
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        cfg.queueDepth = 3

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try? s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        self.stream = s
    }

    func stop() async {
        if let s = stream {
            try? await s.stopCapture()
        }
        stream = nil
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?(error.localizedDescription)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        // Feed remote caller's voice straight to its own Speech recognizer (Speaker 2: Người bên kia)!
        speechBox.appendSampleBuffer(sampleBuffer)
        guard let fmtDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmtDesc) else { return }
        let asbd = asbdPtr.pointee
        let sampleRate = asbd.mSampleRate
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        guard isFloat, sampleRate > 0 else { return }

        var blockBuffer: CMBlockBuffer?
        var neededSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard neededSize > 0 else { return }

        let rawMem = UnsafeMutableRawPointer.allocate(byteCount: neededSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawMem.deallocate() }
        let ablPtr = rawMem.bindMemory(to: AudioBufferList.self, capacity: 1)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: neededSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        if isNonInterleaved {
            guard let first = buffers.first, let d0 = first.mData else { return }
            let frameCount = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            guard frameCount > 0 else { return }
            if buffers.count == 1 {
                mixer.appendSystem(d0.assumingMemoryBound(to: Float.self), count: frameCount, inputSampleRate: sampleRate)
            } else {
                var mono = [Float](repeating: 0, count: frameCount)
                let scale = 1.0 / Float(buffers.count)
                for b in buffers {
                    guard let ptr = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let n = min(frameCount, Int(b.mDataByteSize) / MemoryLayout<Float>.size)
                    for i in 0..<n { mono[i] += ptr[i] * scale }
                }
                mono.withUnsafeBufferPointer { bp in
                    if let base = bp.baseAddress {
                        mixer.appendSystem(base, count: frameCount, inputSampleRate: sampleRate)
                    }
                }
            }
        } else {
            guard let first = buffers.first, let dataPtr = first.mData else { return }
            let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let frameCount = totalFloats / channels
            guard frameCount > 0 else { return }
            let floats = dataPtr.assumingMemoryBound(to: Float.self)
            if channels == 1 {
                mixer.appendSystem(floats, count: frameCount, inputSampleRate: sampleRate)
            } else {
                var mono = [Float](repeating: 0, count: frameCount)
                let scale = 1.0 / Float(channels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    for c in 0..<channels { sum += floats[i * channels + c] }
                    mono[i] = sum * scale
                }
                mono.withUnsafeBufferPointer { bp in
                    if let base = bp.baseAddress {
                        mixer.appendSystem(base, count: frameCount, inputSampleRate: sampleRate)
                    }
                }
            }
        }
    }
}

// MARK: - Input-only Mic Capture via AVCaptureSession

private final class MicCaptureDelegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let mixer: MeetingWavMixer
    private let speechBox: LiveSpeechBox
    init(mixer: MeetingWavMixer, speechBox: LiveSpeechBox) {
        self.mixer = mixer
        self.speechBox = speechBox
        super.init()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        // Feed Apple Speech directly with the native CMSampleBuffer (zero format mismatch!)
        speechBox.appendSampleBuffer(sampleBuffer)
        guard let fmtDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmtDesc) else { return }
        let asbd = asbdPtr.pointee
        let sr = asbd.mSampleRate
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bits = Int(asbd.mBitsPerChannel)
        guard sr > 0 else { return }

        var blockBuffer: CMBlockBuffer?
        var neededSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard neededSize > 0 else { return }

        let rawMem = UnsafeMutableRawPointer.allocate(byteCount: neededSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawMem.deallocate() }
        let ablPtr = rawMem.bindMemory(to: AudioBufferList.self, capacity: 1)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: neededSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        if isFloat {
            if isNonInterleaved {
                guard let first = buffers.first, let d0 = first.mData else { return }
                let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                guard frames > 0 else { return }
                if buffers.count == 1 {
                    mixer.appendMic(d0.assumingMemoryBound(to: Float.self), count: frames, inputSampleRate: sr)
                } else {
                    var mono = [Float](repeating: 0, count: frames)
                    let scale = 1.0 / Float(buffers.count)
                    for b in buffers {
                        guard let ptr = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                        let n = min(frames, Int(b.mDataByteSize) / MemoryLayout<Float>.size)
                        for i in 0..<n { mono[i] += ptr[i] * scale }
                    }
                    mono.withUnsafeBufferPointer { if let base = $0.baseAddress { mixer.appendMic(base, count: frames, inputSampleRate: sr) } }
                }
            } else {
                guard let first = buffers.first, let d0 = first.mData else { return }
                let frames = (Int(first.mDataByteSize) / MemoryLayout<Float>.size) / channels
                guard frames > 0 else { return }
                let floats = d0.assumingMemoryBound(to: Float.self)
                if channels == 1 {
                    mixer.appendMic(floats, count: frames, inputSampleRate: sr)
                } else {
                    var mono = [Float](repeating: 0, count: frames)
                    let scale = 1.0 / Float(channels)
                    for i in 0..<frames {
                        var sum: Float = 0
                        for c in 0..<channels { sum += floats[i * channels + c] }
                        mono[i] = sum * scale
                    }
                    mono.withUnsafeBufferPointer { if let base = $0.baseAddress { mixer.appendMic(base, count: frames, inputSampleRate: sr) } }
                }
            }
        } else if bits == 16 {
            guard let first = buffers.first, let d0 = first.mData else { return }
            let i16 = d0.assumingMemoryBound(to: Int16.self)
            let frames = isNonInterleaved
                ? (Int(first.mDataByteSize) / MemoryLayout<Int16>.size)
                : ((Int(first.mDataByteSize) / MemoryLayout<Int16>.size) / channels)
            guard frames > 0 else { return }
            var mono = [Float](repeating: 0, count: frames)
            if isNonInterleaved {
                let scale = 1.0 / (32768.0 * Float(buffers.count))
                for b in buffers {
                    guard let ptr = b.mData?.assumingMemoryBound(to: Int16.self) else { continue }
                    let n = min(frames, Int(b.mDataByteSize) / MemoryLayout<Int16>.size)
                    for i in 0..<n { mono[i] += Float(ptr[i]) * scale }
                }
            } else {
                let scale = 1.0 / (32768.0 * Float(channels))
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels { sum += Float(i16[i * channels + c]) }
                    mono[i] = sum * scale
                }
            }
            mono.withUnsafeBufferPointer { if let base = $0.baseAddress { mixer.appendMic(base, count: frames, inputSampleRate: sr) } }
        } else if bits == 32 {
            guard let first = buffers.first, let d0 = first.mData else { return }
            let i32 = d0.assumingMemoryBound(to: Int32.self)
            let frames = (Int(first.mDataByteSize) / MemoryLayout<Int32>.size) / (isNonInterleaved ? 1 : channels)
            guard frames > 0 else { return }
            var mono = [Float](repeating: 0, count: frames)
            let scale = 1.0 / (2147483648.0 * Float(isNonInterleaved ? max(1, buffers.count) : channels))
            if isNonInterleaved {
                for b in buffers {
                    guard let ptr = b.mData?.assumingMemoryBound(to: Int32.self) else { continue }
                    let n = min(frames, Int(b.mDataByteSize) / MemoryLayout<Int32>.size)
                    for i in 0..<n { mono[i] += Float(ptr[i]) * scale }
                }
            } else {
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels { sum += Float(i32[i * channels + c]) }
                    mono[i] = sum * scale
                }
            }
            mono.withUnsafeBufferPointer { if let base = $0.baseAddress { mixer.appendMic(base, count: frames, inputSampleRate: sr) } }
        }
    }
}

// MARK: - Main Recorder Controller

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

    // Audio source controls (fixes Bluetooth HFP dinosaur distortion!)
    @Published var availableInputs: [AudioInputOption] = []
    @Published var selectedInputUID: String = "" // "" = Tự động (ưu tiên tránh Bluetooth)
    @Published var autoAvoidBluetoothMic: Bool = true
    @Published var activeMicLabel: String = ""
    @Published var didAutoBypassBluetooth: Bool = false
    @Published var captureSystemAudio: Bool = true
    @Published var isSystemAudioActive: Bool = false
    @Published var speechStatusLine: String = ""

    private var timer: Timer?
    private let wavMixer = MeetingWavMixer()
    private let micSpeechBox = LiveSpeechBox()
    private let sysSpeechBox = LiveSpeechBox()
    private var captureSession: AVCaptureSession?
    private var micDelegate: MicCaptureDelegate?
    private let micQueue = DispatchQueue(label: "com.goda.chat.miccapture")
    private var systemGrabber: SystemAudioGrabber?

    private var micSpeechRecognizer: SFSpeechRecognizer?
    private var sysSpeechRecognizer: SFSpeechRecognizer?
    private var micRecognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var micRecognitionTask: SFSpeechRecognitionTask?
    private var sysRecognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var sysRecognitionTask: SFSpeechRecognitionTask?

    private var micCommittedLength: Int = 0
    private var micActiveSegmentID: UUID?
    private var sysCommittedLength: Int = 0
    private var sysActiveSegmentID: UUID?
    private var micChannelToken: UUID = UUID()
    private var sysChannelToken: UUID = UUID()
    private var micLastUpdateAt: Date = .distantPast
    private var sysLastUpdateAt: Date = .distantPast
    private var micRetryCount: Int = 0
    private var sysRetryCount: Int = 0

    private var micSpeechStateText: String = ""
    private var sysSpeechStateText: String = ""
    private var micGotResult: Bool = false
    private var sysGotResult: Bool = false
    private var preferOfflineSpeech: Bool = false

    private let recordingsDir: URL

    override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        recordingsDir = appSupport.appendingPathComponent("GODA Chat/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        micSpeechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))
        sysSpeechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))
        super.init()
        refreshInputDevices()
    }

    /// Correctly resolves Bluetooth status even when `selectedInputUID == ""` (system default)!
    var isSelectedInputBluetooth: Bool {
        if !selectedInputUID.isEmpty,
           let chosen = availableInputs.first(where: { $0.id == selectedInputUID }) {
            return chosen.isBluetooth
        }
        if let def = AVCaptureDevice.default(for: .audio) {
            return Self.isDeviceBluetooth(uniqueID: def.uniqueID)
        }
        return false
    }

    var systemDefaultBluetoothName: String? {
        guard let def = AVCaptureDevice.default(for: .audio),
              Self.isDeviceBluetooth(uniqueID: def.uniqueID) else { return nil }
        return def.localizedName
    }

    var recommendedBuiltInMic: AudioInputOption? {
        availableInputs.first(where: { $0.isBuiltIn && !$0.isBluetooth })
    }

    func refreshInputDevices() {
        let disc = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        var options: [AudioInputOption] = [
            AudioInputOption(id: "", name: "Tự động (bảo vệ tai nghe BT)", isBluetooth: false, isBuiltIn: false)
        ]
        for dev in disc.devices {
            let bt = Self.isDeviceBluetooth(uniqueID: dev.uniqueID)
            let builtIn = Self.isDeviceBuiltIn(uniqueID: dev.uniqueID)
            options.append(AudioInputOption(id: dev.uniqueID, name: dev.localizedName, isBluetooth: bt, isBuiltIn: builtIn))
        }
        availableInputs = options
        if !selectedInputUID.isEmpty && !options.contains(where: { $0.id == selectedInputUID }) {
            selectedInputUID = ""
        }
    }

    func startRecording(enableLiveSpeech: Bool = true) {
        guard !isRecording else { return }
        refreshInputDevices()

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
                                self.statusText = "Đã bật Micro, nhưng chưa có quyền Nhận dạng giọng nói."
                            }
                            await self.beginCapturePipeline(enableLiveSpeech: canSpeech, requireOnDevice: self.preferOfflineSpeech)
                        }
                    }
                } else {
                    await self.beginCapturePipeline(enableLiveSpeech: false, requireOnDevice: false)
                }
            }
        }
    }

    /// Resolves mic device, automatically switching away from Bluetooth HFP/SCO earbuds to MacBook Built-in Mic
    /// when `autoAvoidBluetoothMic == true` so GODA Chat NEVER causes dinosaur distortion on live calls!
    private func resolveMicDevice() -> (device: AVCaptureDevice?, bypassedBluetoothName: String?) {
        if !selectedInputUID.isEmpty {
            return (AVCaptureDevice(uniqueID: selectedInputUID), nil)
        }
        guard let def = AVCaptureDevice.default(for: .audio) else {
            return (nil, nil)
        }
        if autoAvoidBluetoothMic && Self.isDeviceBluetooth(uniqueID: def.uniqueID),
           let builtIn = recommendedBuiltInMic,
           let builtInDev = AVCaptureDevice(uniqueID: builtIn.id) {
            return (builtInDev, def.localizedName)
        }
        return (def, nil)
    }

    private func beginCapturePipeline(enableLiveSpeech: Bool, requireOnDevice: Bool) async {
        await stopInternalPipeline()

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let outURL = recordingsDir.appendingPathComponent("hop-\(stamp).wav")

        do {
            try wavMixer.startFile(at: outURL, mixSystemAudio: captureSystemAudio)
            self.lastAudioURL = outURL
        } catch {
            statusText = "Không tạo được file ghi âm: \(error.localizedDescription)"
            return
        }

        let resolved = resolveMicDevice()
        guard let micDevice = resolved.device else {
            statusText = "Không tìm thấy Micro đầu vào. Hãy kiểm tra Cài đặt hệ thống › Âm thanh."
            wavMixer.finish()
            return
        }
        self.didAutoBypassBluetooth = (resolved.bypassedBluetoothName != nil)
        self.activeMicLabel = micDevice.localizedName

        // Mark recording state BEFORE launching Speech tasks so early Speech errors are NEVER swallowed!
        self.elapsedSeconds = 0
        self.liveTranscript = ""
        self.segments = []
        self.micCommittedLength = 0
        self.micActiveSegmentID = nil
        self.sysCommittedLength = 0
        self.sysActiveSegmentID = nil
        self.micChannelToken = UUID()
        self.sysChannelToken = UUID()
        self.micLastUpdateAt = .distantPast
        self.sysLastUpdateAt = .distantPast
        self.micRetryCount = 0
        self.sysRetryCount = 0
        self.micGotResult = false
        self.sysGotResult = false
        self.micSpeechStateText = ""
        self.sysSpeechStateText = ""
        self.isRecording = true

        // 1) Start input-only AVCaptureSession first with direct CMSampleBuffer feed to Mic Speech (Bạn)
        let session = AVCaptureSession()
        do {
            let input = try AVCaptureDeviceInput(device: micDevice)
            guard session.canAddInput(input) else {
                statusText = "Không gắn được Micro \"\(micDevice.localizedName)\"."
                isRecording = false
                wavMixer.finish()
                return
            }
            session.addInput(input)

            let output = AVCaptureAudioDataOutput()
            let delegate = MicCaptureDelegate(mixer: wavMixer, speechBox: micSpeechBox)
            output.setSampleBufferDelegate(delegate, queue: micQueue)
            guard session.canAddOutput(output) else {
                statusText = "Không khởi tạo được luồng thu âm."
                isRecording = false
                wavMixer.finish()
                return
            }
            session.addOutput(output)
            self.micDelegate = delegate
            self.captureSession = session
            session.startRunning()
        } catch {
            statusText = "Lỗi mở Micro: \(error.localizedDescription)"
            isRecording = false
            wavMixer.finish()
            return
        }

        // 2) Setup Mic Speech recognition (Bạn)
        if enableLiveSpeech, let micRec = micSpeechRecognizer, micRec.isAvailable {
            startSpeechChannel(isRemote: false, recognizer: micRec, requireOnDevice: requireOnDevice)
        } else {
            micSpeechBox.setRequest(nil)
            micSpeechStateText = enableLiveSpeech ? "Bạn: chưa sẵn sàng" : ""
        }

        // 3) Optionally capture System Audio (Người bên kia) via ScreenCaptureKit + its own Speech recognizer!
        var sysStarted = false
        var sysNote = ""
        if captureSystemAudio {
            let grabber = SystemAudioGrabber(mixer: wavMixer, speechBox: sysSpeechBox)
            grabber.onError = { [weak self] errMsg in
                Task { @MainActor in
                    guard let self else { return }
                    self.isSystemAudioActive = false
                    self.wavMixer.disableSystemAudioMixing()
                    self.sysSpeechBox.endAndClear()
                    self.sysSpeechStateText = "Loa dừng: \(errMsg)"
                    self.refreshSpeechStatusLine()
                }
            }
            do {
                try await grabber.start()
                self.systemGrabber = grabber
                sysStarted = true
                if enableLiveSpeech, let sysRec = sysSpeechRecognizer, sysRec.isAvailable {
                    startSpeechChannel(isRemote: true, recognizer: sysRec, requireOnDevice: requireOnDevice)
                } else if enableLiveSpeech {
                    sysSpeechStateText = "Người kia: chưa sẵn sàng"
                }
            } catch {
                wavMixer.disableSystemAudioMixing()
                sysSpeechBox.setRequest(nil)
                sysNote = " • chưa thu loa hệ thống (cấp quyền Ghi màn hình)"
                sysSpeechStateText = "Người kia: thiếu quyền Ghi màn hình"
            }
        } else {
            sysSpeechBox.setRequest(nil)
        }
        self.isSystemAudioActive = sysStarted
        self.refreshSpeechStatusLine()

        let btNote = resolved.bypassedBluetoothName.map { " • tránh xung đột BT \($0)" } ?? ""
        let modeDesc = sysStarted ? "\(micDevice.localizedName) + Loa" : micDevice.localizedName
        self.statusText = enableLiveSpeech
            ? "Đang ghi (\(modeDesc)) — lắng nghe 2 phía (vi-VN)…\(btNote)\(sysNote)"
            : "Đang ghi (\(modeDesc))…\(btNote)\(sysNote)"

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.elapsedSeconds += 0.25
                self.audioLevel = self.wavMixer.consumePeakLevel()
                // Auto-settle active live bubble after 4.5s pause for cleaner dialogue timeline
                let now = Date()
                if let mid = self.micActiveSegmentID, now.timeIntervalSince(self.micLastUpdateAt) > 4.5 {
                    self.settleLiveSegment(id: mid)
                    self.micActiveSegmentID = nil
                }
                if let sid = self.sysActiveSegmentID, now.timeIntervalSince(self.sysLastUpdateAt) > 4.5 {
                    self.settleLiveSegment(id: sid)
                    self.sysActiveSegmentID = nil
                }
                if enableLiveSpeech {
                    self.refreshSpeechStatusLine()
                }
            }
        }
    }

    private func settleLiveSegment(id: UUID) {
        if let idx = segments.firstIndex(where: { $0.id == id }) {
            let old = segments[idx]
            segments[idx] = TranscriptSegment(
                id: old.id,
                speaker: old.speaker,
                timestampText: old.timestampText,
                text: old.text,
                isLive: false
            )
        }
    }

    private func refreshSpeechStatusLine() {
        var parts: [String] = []
        if !micSpeechStateText.isEmpty {
            parts.append(micGotResult ? "Bạn: ✓" : "\(micSpeechStateText) (\(micSpeechBox.count()))")
        }
        if isSystemAudioActive && !sysSpeechStateText.isEmpty {
            parts.append(sysGotResult ? "Người kia: ✓" : "\(sysSpeechStateText) (\(sysSpeechBox.count()))")
        } else if !sysSpeechStateText.isEmpty {
            parts.append(sysSpeechStateText)
        }
        speechStatusLine = parts.isEmpty ? "" : "Nhận dạng: " + parts.joined(separator: " • ")
    }

    private func startSpeechChannel(isRemote: Bool, recognizer: SFSpeechRecognizer, requireOnDevice: Bool) {
        let token = UUID()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        let useOnDevice = requireOnDevice && recognizer.supportsOnDeviceRecognition
        req.requiresOnDeviceRecognition = useOnDevice

        let label = isRemote ? "Người bên kia" : "Bạn"
        let short = isRemote ? "Người kia" : "Bạn"

        // Reset per-request string offset cleanly when reopening a fresh recognitionTask
        if isRemote {
            sysRecognitionTask?.cancel()
            sysChannelToken = token
            sysCommittedLength = 0
            if let oldID = sysActiveSegmentID { settleLiveSegment(id: oldID) }
            sysActiveSegmentID = nil
            sysRecognitionRequest = req
            sysSpeechBox.setRequest(req)
            if !sysGotResult {
                sysSpeechStateText = "\(short): \(useOnDevice ? "Offline" : "Online")"
            }
        } else {
            micRecognitionTask?.cancel()
            micChannelToken = token
            micCommittedLength = 0
            if let oldID = micActiveSegmentID { settleLiveSegment(id: oldID) }
            micActiveSegmentID = nil
            micRecognitionRequest = req
            micSpeechBox.setRequest(req)
            if !micGotResult {
                micSpeechStateText = "\(short): \(useOnDevice ? "Offline" : "Online")"
            }
        }
        refreshSpeechStatusLine()

        let task = recognizer.recognitionTask(with: req) { [weak self] result, err in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                let activeToken = isRemote ? self.sysChannelToken : self.micChannelToken
                guard activeToken == token else { return }

                if let result {
                    let full = result.bestTranscription.formattedString
                    if !full.isEmpty {
                        if isRemote {
                            self.sysGotResult = true
                            self.sysRetryCount = 0
                            self.sysSpeechStateText = "\(short): ✓"
                            self.sysLastUpdateAt = Date()
                        } else {
                            self.micGotResult = true
                            self.micRetryCount = 0
                            self.micSpeechStateText = "\(short): ✓"
                            self.micLastUpdateAt = Date()
                        }
                        self.updateRealtimeSegments(speaker: label, from: full, isFinal: result.isFinal)
                        self.syncLiveTranscriptSummary()
                        self.refreshSpeechStatusLine()
                    }
                    // Apple Speech caps a single recognitionTask around ~60s — seamlessly roll into a new task!
                    if result.isFinal && self.isRecording {
                        self.scheduleChannelRestart(isRemote: isRemote, recognizer: recognizer, requireOnDevice: false, delay: 0.25)
                        return
                    }
                }
                if let err, self.isRecording {
                    let nsErr = err as NSError
                    let code = nsErr.code
                    if useOnDevice {
                        self.scheduleChannelRestart(isRemote: isRemote, recognizer: recognizer, requireOnDevice: false, delay: 0.2)
                    } else if code == 1110 || code == 203 || code == 216 || code == 301 || code == 1101 {
                        // 1110 = "No speech detected" timeout, 203 = Retry, 216 = Request interrupted/ended
                        // Keep listening continuously during the call!
                        let retryCount = isRemote ? self.sysRetryCount : self.micRetryCount
                        if retryCount < 40 {
                            if isRemote {
                                self.sysRetryCount += 1
                                if !self.sysGotResult { self.sysSpeechStateText = "\(short): đang lắng nghe…" }
                            } else {
                                self.micRetryCount += 1
                                if !self.micGotResult { self.micSpeechStateText = "\(short): đang lắng nghe…" }
                            }
                            self.refreshSpeechStatusLine()
                            let delay = (code == 1110) ? 0.5 : 1.0
                            self.scheduleChannelRestart(isRemote: isRemote, recognizer: recognizer, requireOnDevice: false, delay: delay)
                        } else {
                            if isRemote { self.sysSpeechStateText = "Lỗi \(short) (\(code))" }
                            else { self.micSpeechStateText = "Lỗi \(short) (\(code))" }
                            self.refreshSpeechStatusLine()
                        }
                    } else {
                        if isRemote {
                            self.sysSpeechStateText = "Lỗi \(short) (\(code))"
                        } else {
                            self.micSpeechStateText = "Lỗi \(short) (\(code))"
                        }
                        self.refreshSpeechStatusLine()
                    }
                }
            }
        }

        if isRemote {
            sysRecognitionTask = task
        } else {
            micRecognitionTask = task
        }
    }

    private func scheduleChannelRestart(isRemote: Bool, recognizer: SFSpeechRecognizer, requireOnDevice: Bool, delay: TimeInterval) {
        let tokenAtSchedule = isRemote ? sysChannelToken : micChannelToken
        let nsDelay = UInt64(delay * 1_000_000_000)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nsDelay)
            guard let self, self.isRecording else { return }
            let currentToken = isRemote ? self.sysChannelToken : self.micChannelToken
            guard currentToken == tokenAtSchedule else { return }
            if isRemote && !self.isSystemAudioActive { return }
            self.startSpeechChannel(isRemote: isRemote, recognizer: recognizer, requireOnDevice: requireOnDevice)
        }
    }

    private func syncLiveTranscriptSummary() {
        liveTranscript = formattedTranscript()
    }

    private func stopSyncCapture() {
        timer?.invalidate()
        timer = nil
        wavMixer.onMic16k = nil

        if let session = captureSession {
            session.stopRunning()
        }
        captureSession = nil
        micDelegate = nil

        micSpeechBox.endAndClear()
        sysSpeechBox.endAndClear()
        micRecognitionTask?.cancel()
        sysRecognitionTask?.cancel()
        micRecognitionRequest = nil
        sysRecognitionRequest = nil
        micRecognitionTask = nil
        sysRecognitionTask = nil

        // Always flush WAV header synchronously so file is immediately valid!
        wavMixer.finish()
    }

    private func stopInternalPipeline() async {
        stopSyncCapture()
        if let grabber = systemGrabber {
            await grabber.stop()
        }
        systemGrabber = nil
        isSystemAudioActive = false
        didAutoBypassBluetooth = false
    }

    private func updateRealtimeSegments(speaker: String, from fullText: String, isFinal: Bool) {
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let isRemote = (speaker == "Người bên kia")
        let committed = isRemote ? sysCommittedLength : micCommittedLength
        let activeID = isRemote ? sysActiveSegmentID : micActiveSegmentID

        let safeOffset = min(committed, trimmed.count)
        let tailStart = trimmed.index(trimmed.startIndex, offsetBy: safeOffset)
        let chunk = String(trimmed[tailStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chunk.isEmpty else { return }

        if let activeID, let idx = segments.firstIndex(where: { $0.id == activeID }) {
            segments[idx].text = chunk
        } else {
            let newSeg = TranscriptSegment(
                id: UUID(),
                speaker: speaker,
                timestampText: formatDuration(elapsedSeconds),
                text: chunk,
                isLive: !isFinal
            )
            segments.append(newSeg)
            if isRemote {
                sysActiveSegmentID = newSeg.id
            } else {
                micActiveSegmentID = newSeg.id
            }
        }

        let endsSentence = chunk.hasSuffix(".") || chunk.hasSuffix("?") || chunk.hasSuffix("!")
        if isFinal || chunk.count >= 135 || (endsSentence && chunk.count >= 45) {
            let curID = isRemote ? sysActiveSegmentID : micActiveSegmentID
            if let curID, let idx = segments.firstIndex(where: { $0.id == curID }) {
                segments[idx] = TranscriptSegment(
                    id: segments[idx].id,
                    speaker: segments[idx].speaker,
                    timestampText: segments[idx].timestampText,
                    text: segments[idx].text,
                    isLive: false
                )
            }
            if isRemote {
                sysCommittedLength = trimmed.count
                sysActiveSegmentID = nil
            } else {
                micCommittedLength = trimmed.count
                micActiveSegmentID = nil
            }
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
        isRecording = false
        audioLevel = 0
        stopSyncCapture()
        let grabber = systemGrabber
        systemGrabber = nil
        isSystemAudioActive = false
        didAutoBypassBluetooth = false
        if let grabber {
            Task { await grabber.stop() }
        }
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
        guard auth == .authorized, let recognizer = micSpeechRecognizer, recognizer.isAvailable else {
            statusText = "Chưa cấp quyền Nhận dạng giọng nói (Cài đặt hệ thống › Quyền riêng tư › Nhận dạng giọng nói)"
            return nil
        }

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
        if audioURL.pathExtension.lowercased() != "wav", let ff = ffmpegBin {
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
        let ext = audioURL.pathExtension.lowercased()
        let mime: String
        switch ext {
        case "wav": mime = "audio/wav"
        case "caf": mime = "audio/x-caf"
        case "mp3": mime = "audio/mpeg"
        default: mime = "audio/mp4"
        }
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

    // MARK: - CoreAudio Transport Inspection (Bluetooth vs Built-in)

    private static func audioDeviceID(forUniqueID uid: String) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }
        var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return nil
        }
        for id in ids {
            var uidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cf: Unmanaged<CFString>?
            var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(id, &uidAddr, 0, nil, &sz, &cf) == noErr,
               let s = cf?.takeRetainedValue() as String?, s == uid {
                return id
            }
        }
        return nil
    }

    private static func transportType(forUniqueID uid: String) -> UInt32? {
        guard let devID = audioDeviceID(forUniqueID: uid) else { return nil }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var tt: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(devID, &addr, 0, nil, &sz, &tt) == noErr else { return nil }
        return tt
    }

    private static func isDeviceBluetooth(uniqueID: String) -> Bool {
        guard let tt = transportType(forUniqueID: uniqueID) else { return false }
        return tt == kAudioDeviceTransportTypeBluetooth || tt == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func isDeviceBuiltIn(uniqueID: String) -> Bool {
        guard let tt = transportType(forUniqueID: uniqueID) else { return false }
        return tt == kAudioDeviceTransportTypeBuiltIn
    }
}
