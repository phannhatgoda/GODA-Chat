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

// MARK: - Single Serial Live Speech Feeder (exact Apple Speech nativeAudioFormat: 16 kHz, 1 ch, Int16!)
// Avoids Apple's Online Dictation dual-task throttling (error 1110 / dropped words) completely!

private final class SingleSpeechFeeder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.goda.chat.singlespeech")
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let int16Format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var pending: [Int16] = []
    private var bufferCount: Int = 0
    private let chunkThreshold = 1600 // 100 ms packets

    func setRequest(_ req: SFSpeechAudioBufferRecognitionRequest?) {
        queue.sync {
            self.request = req
            self.pending.removeAll(keepingCapacity: true)
            self.bufferCount = 0
        }
    }

    func packetCount() -> Int {
        queue.sync { bufferCount }
    }

    func feed(floatSamples: [Float]) {
        guard !floatSamples.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, let req = self.request else { return }
            self.pending.reserveCapacity(self.pending.count + floatSamples.count)
            for s in floatSamples {
                let clamped = max(-1.0, min(1.0, s))
                self.pending.append(Int16(clamped * 32767.0))
            }
            guard self.pending.count >= self.chunkThreshold else { return }
            let count = AVAudioFrameCount(self.pending.count)
            guard let buf = AVAudioPCMBuffer(pcmFormat: self.int16Format, frameCapacity: count),
                  let dst = buf.int16ChannelData?[0] else {
                self.pending.removeAll(keepingCapacity: true)
                return
            }
            buf.frameLength = count
            self.pending.withUnsafeBufferPointer { bp in
                if let base = bp.baseAddress {
                    dst.update(from: base, count: self.pending.count)
                }
            }
            self.pending.removeAll(keepingCapacity: true)
            self.bufferCount += 1
            req.append(buf)
        }
    }

    func endAndClear() {
        queue.sync {
            if let req = self.request {
                if !self.pending.isEmpty {
                    let count = AVAudioFrameCount(self.pending.count)
                    if let buf = AVAudioPCMBuffer(pcmFormat: self.int16Format, frameCapacity: count),
                       let dst = buf.int16ChannelData?[0] {
                        buf.frameLength = count
                        self.pending.withUnsafeBufferPointer { bp in
                            if let base = bp.baseAddress {
                                dst.update(from: base, count: self.pending.count)
                            }
                        }
                        req.append(buf)
                    }
                    self.pending.removeAll()
                }
                req.endAudio()
            }
            self.request = nil
            self.bufferCount = 0
        }
    }
}

// MARK: - System Audio Capture via ScreenCaptureKit (Bluetooth HFP-safe + Live Sample-Rate Watcher!)

final class SystemAudioGrabber: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let mixer: MeetingWavMixer
    private let queue = DispatchQueue(label: "com.goda.chat.sysaudio")
    private var activeSampleRate: Int = 48_000
    private var isStopped: Bool = false
    private var isRestarting: Bool = false
    private var watchedOutputDevice: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var defaultOutListener: AudioObjectPropertyListenerBlock?
    private var sampleRateListener: AudioObjectPropertyListenerBlock?
    private var pendingRestartWork: DispatchWorkItem?
    var onError: ((String) -> Void)?
    var onStatusChange: ((String) -> Void)?

    init(mixer: MeetingWavMixer) {
        self.mixer = mixer
        super.init()
    }

    /// Pure unit-testable sample-rate selector that prevents macOS Bluetooth HFP 48kHz<->16kHz "dinosaur roar"!
    /// Proven on Buds3 FE + ZaloCall: ANY Bluetooth output MUST use 16 kHz MONO (1 ch) — our entire pipeline
    /// (MeetingWavMixer / Apple Speech / Whisper / Deepgram) is 16 kHz mono anyway!
    static func chooseOptimalStreamSampleRate(
        nominalOutputRate: Double,
        outputIsBluetooth: Bool,
        inputIsBluetooth: Bool,
        callActive: Bool
    ) -> Int {
        if outputIsBluetooth {
            return 16_000
        }
        if nominalOutputRate > 0 && nominalOutputRate <= 16_000 { return 16_000 }
        if nominalOutputRate > 0 && nominalOutputRate <= 24_000 { return 24_000 }
        return 48_000
    }

    /// Pure unit-testable Bluetooth HFP collision guard.
    /// On macOS, when ANY call app (e.g. ZaloCall) opens a Bluetooth headset's INPUT mic (HFP SCO mode),
    /// attaching ScreenCaptureKit or CoreAudio Process Tap to the Bluetooth output causes 6x slowed-down
    /// "dinosaur roar" in the user's ears. Pausing system capture while BT HFP input is active guarantees
    /// crystal-clear call audio, and auto-resuming once the call app switches mic to MacBook Air (A2DP)
    /// captures both sides cleanly!
    static func shouldPauseSystemCaptureForBluetoothHFP(
        outputIsBluetooth: Bool,
        bluetoothInputRunning: Bool,
        outputNominalRate: Double,
        guardEnabled: Bool
    ) -> Bool {
        guard guardEnabled && outputIsBluetooth else { return false }
        if bluetoothInputRunning { return true }
        if outputNominalRate > 0 && outputNominalRate <= 16_000 { return true }
        return false
    }

    static func detectActiveBluetoothHFP() -> (isHFPActive: Bool, deviceName: String?) {
        let outDev = defaultDeviceID(input: false)
        guard isDeviceIDBluetooth(outDev) else { return (false, nil) }
        let outName = deviceName(for: outDev)
        let nomOut = nominalOutputRate(for: outDev)
        let btInName = activeBluetoothInputDeviceName()
        let pause = shouldPauseSystemCaptureForBluetoothHFP(
            outputIsBluetooth: true,
            bluetoothInputRunning: btInName != nil,
            outputNominalRate: nomOut,
            guardEnabled: true
        )
        return (pause, btInName ?? outName)
    }

    private static func deviceName(for dev: AudioDeviceID) -> String? {
        guard dev != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &cfStr) == noErr,
              let name = cfStr?.takeRetainedValue() as String?,
              !name.isEmpty else { return nil }
        return name
    }

    private static func deviceHasInputChannels(_ dev: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &sz) == noErr, sz > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(sz), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let abl = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, abl) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(abl)
        return list.contains { $0.mNumberChannels > 0 }
    }

    private static func activeBluetoothInputDeviceName() -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz) == noErr,
              sz > 0 else { return nil }
        var devs = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: Int(sz) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &devs) == noErr else { return nil }

        for dev in devs where dev != AudioDeviceID(kAudioObjectUnknown) {
            guard isDeviceIDBluetooth(dev), deviceHasInputChannels(dev) else { continue }
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var rsz = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &runAddr, 0, nil, &rsz, &running) == noErr, running != 0 {
                return deviceName(for: dev) ?? "Bluetooth"
            }
        }
        return nil
    }

    static func isDefaultOutputBluetooth() -> Bool {
        isDeviceIDBluetooth(defaultDeviceID(input: false))
    }

    private static func defaultDeviceID(input: Bool) -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &dev) == noErr else {
            return AudioDeviceID(kAudioObjectUnknown)
        }
        return dev
    }

    private static func isDeviceIDBluetooth(_ dev: AudioDeviceID) -> Bool {
        guard dev != AudioDeviceID(kAudioObjectUnknown) else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var tt: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &tt) == noErr else { return false }
        return tt == kAudioDeviceTransportTypeBluetooth || tt == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func nominalOutputRate(for dev: AudioDeviceID) -> Double {
        guard dev != AudioDeviceID(kAudioObjectUnknown) else { return 48_000 }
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
        return sr
    }

    private static func isAnyCallInputRunning() -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz) == noErr, sz > 0 else { return false }
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(sz) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &ids) == noErr else { return false }
        let myPid = ProcessInfo.processInfo.processIdentifier
        for obj in ids where obj != kAudioObjectUnknown {
            var pid: pid_t = 0; var ps = UInt32(MemoryLayout<pid_t>.size)
            var pAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(obj, &pAddr, 0, nil, &ps, &pid) == noErr, pid > 0, pid != myPid else { continue }
            var inVal: UInt32 = 0; var us = UInt32(MemoryLayout<UInt32>.size)
            var iAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectGetPropertyData(obj, &iAddr, 0, nil, &us, &inVal)
            if inVal != 0 { return true }
        }
        return false
    }

    private static func bestStreamSampleRate() -> (rate: Int, btSafe: Bool) {
        let outDev = defaultDeviceID(input: false)
        let inDev = defaultDeviceID(input: true)
        let outBT = isDeviceIDBluetooth(outDev)
        let inBT = isDeviceIDBluetooth(inDev)
        let nom = nominalOutputRate(for: outDev)
        let callActive = isAnyCallInputRunning()
        let rate = chooseOptimalStreamSampleRate(
            nominalOutputRate: nom,
            outputIsBluetooth: outBT,
            inputIsBluetooth: inBT,
            callActive: callActive
        )
        return (rate, outBT && rate == 16_000)
    }

    func start() async throws {
        isStopped = false
        let choice = Self.bestStreamSampleRate()
        try await startStream(sampleRate: choice.rate, btSafe: choice.btSafe)
        installRouteListeners()
    }

    private func startStream(sampleRate: Int, btSafe: Bool) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "GODAMiT", code: 1, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy màn hình để thu âm thanh hệ thống."])
        }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = sampleRate
        cfg.channelCount = 1 // CRITICAL: MONO (1 ch) matches Bluetooth HFP 16kHz mono — proven 0 dinosaur roar on Buds3 FE!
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
        self.activeSampleRate = sampleRate
        let tag = btSafe ? "ScreenCaptureKit • \(sampleRate/1000)kHz BT-safe" : "ScreenCaptureKit • \(sampleRate/1000)kHz"
        onStatusChange?(tag)
    }

    private func installRouteListeners() {
        queue.sync {
            removeRouteListenersOnQueue()
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.scheduleRateCheck()
            }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &outAddr, queue, outBlock) == noErr {
                defaultOutListener = outBlock
            }
            attachSampleRateListener(to: Self.defaultDeviceID(input: false))
        }
    }

    private func attachSampleRateListener(to dev: AudioDeviceID) {
        if let old = sampleRateListener, watchedOutputDevice != AudioDeviceID(kAudioObjectUnknown) {
            var oldAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(watchedOutputDevice, &oldAddr, queue, old)
            sampleRateListener = nil
        }
        watchedOutputDevice = dev
        guard dev != AudioDeviceID(kAudioObjectUnknown) else { return }
        var srAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let srBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRateCheck()
        }
        if AudioObjectAddPropertyListenerBlock(dev, &srAddr, queue, srBlock) == noErr {
            sampleRateListener = srBlock
        }
    }

    private func removeRouteListeners() {
        queue.sync {
            removeRouteListenersOnQueue()
        }
    }

    private func removeRouteListenersOnQueue() {
        pendingRestartWork?.cancel()
        pendingRestartWork = nil
        if let block = defaultOutListener {
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &outAddr, queue, block)
            defaultOutListener = nil
        }
        if let block = sampleRateListener, watchedOutputDevice != AudioDeviceID(kAudioObjectUnknown) {
            var srAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(watchedOutputDevice, &srAddr, queue, block)
            sampleRateListener = nil
        }
        watchedOutputDevice = AudioDeviceID(kAudioObjectUnknown)
    }

    private func scheduleRateCheck() {
        guard !isStopped else { return }
        pendingRestartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped, !self.isRestarting else { return }
            let curOut = Self.defaultDeviceID(input: false)
            if curOut != self.watchedOutputDevice {
                self.attachSampleRateListener(to: curOut)
            }
            let choice = Self.bestStreamSampleRate()
            guard choice.rate != self.activeSampleRate else { return }
            self.isRestarting = true
            Task { [weak self] in
                guard let self, !self.isStopped else { return }
                defer { self.isRestarting = false }
                if let old = self.stream {
                    try? await old.stopCapture()
                    self.stream = nil
                }
                guard !self.isStopped else { return }
                try? await self.startStream(sampleRate: choice.rate, btSafe: choice.btSafe)
            }
        }
        pendingRestartWork = work
        queue.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    func stop() async {
        isStopped = true
        removeRouteListeners()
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

// MARK: - Hardware-native Mic Capture via AVAudioEngine (supports shared Bluetooth HFP 16kHz + auto-recovery!)

private final class MicEngineCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var restartWorkItem: DispatchWorkItem?
    private let listenerQueue = DispatchQueue(label: "com.goda.chat.syncmic.listener", qos: .userInitiated)
    private var wantRunning: Bool = false
    private var lastFrameAt: Date = .distantPast
    private let mixer: MeetingWavMixer
    private let explicitDeviceUID: String?

    init(mixer: MeetingWavMixer, deviceUID: String?) {
        self.mixer = mixer
        if let uid = deviceUID, !uid.isEmpty {
            self.explicitDeviceUID = uid
        } else {
            self.explicitDeviceUID = nil
        }
    }

    func start() throws {
        lock.lock()
        wantRunning = true
        lock.unlock()
        if explicitDeviceUID == nil {
            installDefaultInputListener()
        }
        try startEngineInternal()
    }

    private static func audioDeviceID(forUID uid: String) -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz) == noErr,
              sz > 0 else { return AudioDeviceID(kAudioObjectUnknown) }
        var devs = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: Int(sz) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &devs) == noErr else {
            return AudioDeviceID(kAudioObjectUnknown)
        }
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for dev in devs where dev != AudioDeviceID(kAudioObjectUnknown) {
            var cfStr: Unmanaged<CFString>?
            var uSz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(dev, &uidAddr, 0, nil, &uSz, &cfStr) == noErr,
               let devUID = cfStr?.takeRetainedValue() as String?,
               devUID == uid {
                return dev
            }
        }
        return AudioDeviceID(kAudioObjectUnknown)
    }

    private func startEngineInternal() throws {
        stopEngineOnly()

        let eng = AVAudioEngine()
        let input = eng.inputNode

        if let uid = explicitDeviceUID {
            var devID = Self.audioDeviceID(forUID: uid)
            if devID != AudioDeviceID(kAudioObjectUnknown), let audioUnit = input.audioUnit {
                _ = AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &devID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
            }
        }

        let hwFmt = input.inputFormat(forBus: 0)
        guard hwFmt.sampleRate > 0, hwFmt.channelCount > 0 else {
            throw NSError(domain: "GODAMiT", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Không tìm thấy Micro đầu vào hợp lệ (kiểm tra Cài đặt hệ thống › Âm thanh)."
            ])
        }

        // CRITICAL: format: nil delivers the exact native hardware format (e.g. 16kHz 1ch for Buds3 FE HFP)
        // with ZERO forced sample-rate conversion or Bluetooth profile conflicts!
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            let sr = buffer.format.sampleRate
            guard sr > 0 else { return }
            let chCount = max(1, Int(buffer.format.channelCount))

            self.lock.lock()
            self.lastFrameAt = Date()
            self.lock.unlock()

            if let floatChannels = buffer.floatChannelData {
                if chCount == 1 {
                    self.mixer.appendMic(floatChannels[0], count: frames, inputSampleRate: sr)
                } else {
                    var mono = [Float](repeating: 0, count: frames)
                    let scale = 1.0 / Float(chCount)
                    for c in 0..<chCount {
                        let ptr = floatChannels[c]
                        for i in 0..<frames { mono[i] += ptr[i] * scale }
                    }
                    mono.withUnsafeBufferPointer { bp in
                        if let base = bp.baseAddress {
                            self.mixer.appendMic(base, count: frames, inputSampleRate: sr)
                        }
                    }
                }
            } else if let i16Channels = buffer.int16ChannelData {
                var mono = [Float](repeating: 0, count: frames)
                let scale = 1.0 / (32768.0 * Float(chCount))
                for c in 0..<chCount {
                    let ptr = i16Channels[c]
                    for i in 0..<frames { mono[i] += Float(ptr[i]) * scale }
                }
                mono.withUnsafeBufferPointer { bp in
                    if let base = bp.baseAddress {
                        self.mixer.appendMic(base, count: frames, inputSampleRate: sr)
                    }
                }
            } else if let i32Channels = buffer.int32ChannelData {
                var mono = [Float](repeating: 0, count: frames)
                let scale = 1.0 / (2147483648.0 * Float(chCount))
                for c in 0..<chCount {
                    let ptr = i32Channels[c]
                    for i in 0..<frames { mono[i] += Float(ptr[i]) * scale }
                }
                mono.withUnsafeBufferPointer { bp in
                    if let base = bp.baseAddress {
                        self.mixer.appendMic(base, count: frames, inputSampleRate: sr)
                    }
                }
            }
        }

        let obs = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: eng,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleRestart(delay: 0.45)
        }

        eng.prepare()
        try eng.start()

        lock.lock()
        self.engine = eng
        self.configObserver = obs
        self.lastFrameAt = Date()
        lock.unlock()
    }

    func checkHealthAndRecoverIfNeeded() {
        lock.lock()
        let shouldRun = wantRunning
        let running = engine?.isRunning ?? false
        let stalled = Date().timeIntervalSince(lastFrameAt)
        lock.unlock()
        guard shouldRun else { return }
        if !running || stalled > 3.5 {
            scheduleRestart(delay: 0.25)
        }
    }

    private func scheduleRestart(delay: TimeInterval) {
        lock.lock()
        guard wantRunning else {
            lock.unlock()
            return
        }
        restartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillWant = self.wantRunning
            self.lock.unlock()
            guard stillWant else { return }
            try? self.startEngineInternal()
        }
        restartWorkItem = item
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func installDefaultInputListener() {
        lock.lock()
        let already = defaultInputListener != nil
        lock.unlock()
        guard !already else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRestart(delay: 0.5)
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, listenerQueue, block) == noErr {
            lock.lock()
            defaultInputListener = block
            lock.unlock()
        }
    }

    private func removeDefaultInputListener() {
        lock.lock()
        let block = defaultInputListener
        defaultInputListener = nil
        lock.unlock()
        guard let block else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, listenerQueue, block)
    }

    private func stopEngineOnly() {
        lock.lock()
        let eng = engine
        let obs = configObserver
        engine = nil
        configObserver = nil
        lock.unlock()
        if let obs { NotificationCenter.default.removeObserver(obs) }
        if let eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
    }

    func stop() {
        lock.lock()
        wantRunning = false
        restartWorkItem?.cancel()
        restartWorkItem = nil
        lock.unlock()
        removeDefaultInputListener()
        stopEngineOnly()
    }
}

// MARK: - Main Recorder Controller

@MainActor
final class MeetingRecorder: NSObject, ObservableObject {
    static let shared = MeetingRecorder()
    @Published var isRecording: Bool = false
    @Published var isTranscribing: Bool = false
    @Published var elapsedSeconds: Double = 0
    @Published var continuousSilentSeconds: Double = 0
    @Published var liveTranscript: String = ""
    @Published var segments: [TranscriptSegment] = []
    @Published var audioLevel: Float = 0
    @Published var statusText: String = "Sẵn sàng ghi âm cuộc họp"
    @Published var lastAudioURL: URL?

    // Audio source controls — defaults to shared system/Bluetooth headset mic via AVAudioEngine (format: nil)
    // so users can stand up & walk away wearing Buds3 FE / AirPods while recording BOTH sides clearly!
    @Published var availableInputs: [AudioInputOption] = []
    @Published var selectedInputUID: String = ""
    @Published var autoAvoidBluetoothMic: Bool = false
    @Published var activeMicLabel: String = ""
    @Published var didAutoBypassBluetooth: Bool = false
    @Published var captureSystemAudio: Bool = true
    @Published var preferCoreAudioTap: Bool = true // Audio-only CoreAudio Process Tap (Mono) — matches Fireflies ("Chỉ bản ghi âm thanh hệ thống", zero Screen Recording needed!)
    @Published var protectBluetoothHFP: Bool = false
    @Published var bluetoothHFPBlockedNotice: String? = nil
    @Published var autoStopWhenCallEnds: Bool = true
    @Published var autoRefineDualTrack: Bool = true
    @Published var liveGroqRefine: Bool = false // Recommended OFF by default (uses rolling 45s live Speech + full post-call Groq Whisper 2-channel); when ON, safely splices ~15s windows without overwriting earlier text!
    @Published var showFloatingMiniBar: Bool = true
    @Published var isSystemAudioActive: Bool = false
    @Published var activeSystemAudioEngine: String = ""
    @Published var speechStatusLine: String = ""
    @Published var lastMicTrackURL: URL?
    @Published var lastSysTrackURL: URL?
    @Published var mySpeakerName: String = "Bạn"
    @Published var remoteSpeakerName: String = "Người bên kia"
    private var lastAppliedMyName: String = "Bạn"
    private var lastAppliedRemoteName: String = "Người bên kia"

    static func dualTrackURLs(for mergedURL: URL) -> (mic: URL, sys: URL)? {
        guard mergedURL.pathExtension.lowercased() == "wav" else { return nil }
        let base = mergedURL.deletingPathExtension().path
        let mic = URL(fileURLWithPath: "\(base)-mic.wav")
        let sys = URL(fileURLWithPath: "\(base)-sys.wav")
        let fm = FileManager.default
        guard fm.fileExists(atPath: mic.path), fm.fileExists(atPath: sys.path) else { return nil }
        return (mic, sys)
    }

    private var timer: Timer?
    private var hfpPollTick: Int = 0
    private var hfpClearStreak: Int = 0
    private var isSwitchingSystemCapture: Bool = false
    private var allowCloudForCurrentRecording: Bool = false
    private var liveGroqCursorSample: Int = 0
    private var liveGroqInFlight: Bool = false
    private var liveGroqUtterances: [DiarizedUtterance] = []
    private var liveGroqActive: Bool = false
    private var liveGroqBackoffUntil: Date = .distantPast
    private var liveGroqConsecutive429: Int = 0
    private let wavMixer = MeetingWavMixer()
    private let speechFeeder = SingleSpeechFeeder()
    private var micCapture: MicEngineCapture?
    private var systemGrabber: SystemAudioGrabber?
    private var processTapCapture: Any? // CoreAudioProcessTapCapture (macOS 14.2+)
    private let speakerReader = ActiveSpeakerReader.shared

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechToken: UUID = UUID()
    private var recordingSessionToken: UUID = UUID()
    private var speechTaskStartedAt: Date = .distantPast
    private var lastLiveTranscriptSyncAt: Date = .distantPast
    private var groqSegmentIDMap: [String: UUID] = [:]
    private var committedPrefixLength: Int = 0
    private var lastFullSpeechText: String = ""
    private var activeSegmentID: UUID?
    private var activeSegmentSpeaker: String = "Bạn"
    private var lastSpeechUpdateAt: Date = .distantPast
    private var gotAnyResult: Bool = false
    private var retryCount: Int = 0

    /// Decides when to proactively roll `SFSpeechAudioBufferRecognitionRequest` into a fresh session.
    /// Prevents macOS `localspeechrecognition.xpc` from accumulating 30+ minutes of audio lattice (>1 GB RAM, 100%+ CPU)
    /// which causes real-time words to lag and trickle out slowly on long meetings.
    static func shouldRotateSpeechSession(
        sessionAge: TimeInterval,
        sinceLastSpeechUpdate: TimeInterval,
        hasActiveSegment: Bool
    ) -> Bool {
        if sessionAge >= 65.0 { return true } // Hard safety cap even during nonstop speech
        if sessionAge >= 45.0 && (!hasActiveSegment || sinceLastSpeechUpdate >= 1.2) { return true } // Soft pause-aligned roll
        return false
    }

    private let recordingsDir: URL

    override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        recordingsDir = appSupport.appendingPathComponent("GODA Chat/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))
        super.init()
        refreshInputDevices()
    }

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
            AudioInputOption(id: "", name: "Tự động (dùng chung Mic hệ thống / tai nghe)", isBluetooth: false, isBuiltIn: false)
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

    func startRecording(enableLiveSpeech: Bool = true, allowCloud: Bool = false) {
        guard !isRecording else { return }
        SystemSleepGuard.shared.setRecordingActive(true)
        self.allowCloudForCurrentRecording = allowCloud
        refreshInputDevices()

        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    SystemSleepGuard.shared.setRecordingActive(false)
                    self.statusText = "Chưa cấp quyền Micro (Cài đặt hệ thống › Quyền riêng tư › Micro)"
                    return
                }
                if enableLiveSpeech {
                    SFSpeechRecognizer.requestAuthorization { [weak self] speechStatus in
                        Task { @MainActor in
                            guard let self else { return }
                            let canSpeech = (speechStatus == .authorized)
                            if !canSpeech {
                                self.speechStatusLine = "Chưa cấp quyền Nhận dạng giọng nói (Cài đặt hệ thống › Quyền riêng tư)"
                            }
                            await self.beginCapturePipeline(enableLiveSpeech: canSpeech)
                        }
                    }
                } else {
                    await self.beginCapturePipeline(enableLiveSpeech: false)
                }
            }
        }
    }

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

    private func beginCapturePipeline(enableLiveSpeech: Bool) async {
        await stopInternalPipeline()

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let outURL = recordingsDir.appendingPathComponent("hop-\(stamp).wav")
        let micTrackURL = recordingsDir.appendingPathComponent("hop-\(stamp)-mic.wav")
        let sysTrackURL = recordingsDir.appendingPathComponent("hop-\(stamp)-sys.wav")

        let resolved = resolveMicDevice()
        guard let micDevice = resolved.device else {
            statusText = "Không tìm thấy Micro đầu vào. Hãy kiểm tra Cài đặt hệ thống › Âm thanh."
            return
        }
        self.didAutoBypassBluetooth = (resolved.bypassedBluetoothName != nil)
        self.activeMicLabel = micDevice.localizedName

        do {
            // Balanced boost: 2.2x on Bluetooth HFP mic (Buds3 FE) & 1.8x on desk MacBook bypass so user's voice matches digital PCM sys.wav!
            let isUsingBTMic = Self.isDeviceBluetooth(uniqueID: micDevice.uniqueID)
            let micGain: Float = resolved.bypassedBluetoothName != nil ? 1.8 : (isUsingBTMic ? 2.2 : 1.0)
            try wavMixer.startFile(at: outURL, micURL: micTrackURL, sysURL: sysTrackURL, mixSystemAudio: captureSystemAudio, micGain: micGain)
            self.lastAudioURL = outURL
            self.lastMicTrackURL = micTrackURL
            self.lastSysTrackURL = captureSystemAudio ? sysTrackURL : nil
        } catch {
            statusText = "Không tạo được file ghi âm: \(error.localizedDescription)"
            return
        }

        // Mark recording BEFORE launching Speech task so early errors are NEVER swallowed!
        self.elapsedSeconds = 0
        self.continuousSilentSeconds = 0
        self.liveTranscript = ""
        self.segments = []
        self.committedPrefixLength = 0
        self.lastFullSpeechText = ""
        self.activeSegmentID = nil
        self.activeSegmentSpeaker = "Bạn"
        self.lastSpeechUpdateAt = .distantPast
        self.speechTaskStartedAt = .distantPast
        self.lastLiveTranscriptSyncAt = .distantPast
        self.groqSegmentIDMap = [:]
        self.gotAnyResult = false
        self.retryCount = 0
        self.speechToken = UUID()
        self.recordingSessionToken = UUID()
        self.liveGroqCursorSample = 0
        self.liveGroqInFlight = false
        self.liveGroqUtterances = []
        self.liveGroqActive = false
        self.liveGroqBackoffUntil = .distantPast
        self.liveGroqConsecutive429 = 0
        self.isRecording = true

        // Feed ONE single SFSpeechRecognizer task from the mixed 16kHz mono stream (both Bạn & Người bên kia!)
        let feeder = self.speechFeeder
        wavMixer.onMixed16k = { samples, _ in
            feeder.feed(floatSamples: samples)
        }

        // 1) Start hardware-native AVAudioEngine mic capture (format: nil -> exact 16kHz 1ch on Buds3 FE HFP, auto-recovers on route change!)
        let explicitUID: String? = (selectedInputUID.isEmpty && resolved.bypassedBluetoothName == nil) ? nil : micDevice.uniqueID
        let micEng = MicEngineCapture(mixer: wavMixer, deviceUID: explicitUID)
        do {
            try micEng.start()
            self.micCapture = micEng
        } catch {
            statusText = "Lỗi mở Micro: \(error.localizedDescription)"
            isRecording = false
            wavMixer.finish()
            return
        }

        // 2) Optionally capture System Audio (guarded against macOS Bluetooth HFP 6x dinosaur distortion!)
        self.bluetoothHFPBlockedNotice = nil
        self.hfpPollTick = 0
        self.hfpClearStreak = 0
        self.isSwitchingSystemCapture = false
        var sysStarted = false
        var sysNote = ""
        activeSystemAudioEngine = ""
        if captureSystemAudio {
            let res = await startSystemAudioCaptureIfSafe()
            sysStarted = res.started
            sysNote = res.note
        }
        self.isSystemAudioActive = sysStarted

        // Start read-only Accessibility + Window Title Active Speaker Tracker (Fireflies style!)
        speakerReader.startTracking { [weak self] in
            self?.elapsedSeconds ?? 0
        }

        // 3) Launch ONE single Online vi-VN Speech recognition task (zero dual-task throttling!)
        if enableLiveSpeech, let rec = speechRecognizer, rec.isAvailable {
            startSingleSpeechTask(recognizer: rec)
        } else {
            speechFeeder.setRequest(nil)
            if enableLiveSpeech {
                speechStatusLine = "Nhận dạng giọng nói chưa sẵn sàng (vi-VN)"
            }
        }

        let btNote = resolved.bypassedBluetoothName.map { " • tránh xung đột BT \($0)" } ?? ""
        let modeDesc = sysStarted ? "\(micDevice.localizedName) + Loa" : micDevice.localizedName
        self.statusText = enableLiveSpeech
            ? "Đang ghi (\(modeDesc)) — tự tách giọng 2 phía…\(btNote)\(sysNote)"
            : "Đang ghi (\(modeDesc))…\(btNote)\(sysNote)"

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.hfpPollTick += 1
                // Publish elapsedSeconds once per whole second (avoids 4x/sec full MeetingsView SwiftUI redraws!)
                if self.hfpPollTick % 4 == 0 {
                    self.elapsedSeconds += 1.0
                }
                let peak = self.wavMixer.consumePeakLevel()
                if abs(peak - self.audioLevel) >= 0.025 || (peak == 0 && self.audioLevel > 0) {
                    self.audioLevel = peak
                }
                if peak > 0.035 {
                    self.continuousSilentSeconds = 0
                } else {
                    self.continuousSilentSeconds += 0.25
                }
                if self.hfpPollTick % 4 == 0 {
                    self.micCapture?.checkHealthAndRecoverIfNeeded()
                    self.checkBluetoothHFPGuardTick()
                }
                if self.hfpPollTick % 60 == 0 {
                    // Every ~15s: safely splice live dual-track Groq Whisper chunk when opted-in (avoids Groq 429 burst & preserves all Apple Speech text!)
                    self.triggerLiveGroqChunkIfReady()
                }
                if let aid = self.activeSegmentID, Date().timeIntervalSince(self.lastSpeechUpdateAt) > 3.5 {
                    self.settleLiveSegment(id: aid, finalizedSpeaker: self.displaySpeakerName(for: self.wavMixer.consumeUtteranceSpeaker()))
                    // CRITICAL: advance committedPrefixLength so Apple Speech's next partial result NEVER duplicates settled text!
                    self.committedPrefixLength = max(self.committedPrefixLength, self.lastFullSpeechText.count)
                    self.activeSegmentID = nil
                    self.liveTranscript = self.formattedTranscript()
                    self.lastLiveTranscriptSyncAt = Date()
                }
                if enableLiveSpeech && !self.gotAnyResult && !self.speechStatusLine.contains("Lỗi") {
                    let count = self.speechFeeder.packetCount()
                    self.speechStatusLine = "Nhận dạng trực tiếp: Online (vi-VN) • \(count) gói audio"
                } else if enableLiveSpeech, let rec = self.speechRecognizer, rec.isAvailable {
                    let nowDate = Date()
                    let sessionAge = nowDate.timeIntervalSince(self.speechTaskStartedAt)
                    let sinceLastWord = nowDate.timeIntervalSince(self.lastSpeechUpdateAt)
                    if self.speechTaskStartedAt != .distantPast && Self.shouldRotateSpeechSession(
                        sessionAge: sessionAge,
                        sinceLastSpeechUpdate: sinceLastWord,
                        hasActiveSegment: self.activeSegmentID != nil
                    ) {
                        // Proactive rolling refresh every ~45-65s keeps macOS localspeechrecognition.xpc RAM <150MB & instant speed even on 2-hour meetings!
                        self.startSingleSpeechTask(recognizer: rec)
                    } else if self.gotAnyResult && self.audioLevel > 0.30 && sinceLastWord > 12.0 {
                        // Auto-recover if Apple Online Speech silently stalls mid-call while real voice is arriving
                        self.lastSpeechUpdateAt = nowDate
                        self.speechStatusLine = "Đang khôi phục nhận dạng trực tiếp…"
                        self.startSingleSpeechTask(recognizer: rec)
                    }
                }
            }
        }
    }

    private func startSystemAudioCaptureIfSafe() async -> (started: Bool, note: String) {
        if protectBluetoothHFP {
            let hfp = SystemAudioGrabber.detectActiveBluetoothHFP()
            if hfp.isHFPActive {
                let btLabel = hfp.deviceName ?? "Bluetooth"
                wavMixer.disableSystemAudioMixing()
                isSystemAudioActive = false
                activeSystemAudioEngine = "Tạm dừng thu loa (bảo vệ BT HFP)"
                bluetoothHFPBlockedNotice = "Zalo/App gọi đang dùng Micro tai nghe \(btLabel) (chế độ HFP). Đã tạm tắt thu loa để KHÔNG làm méo tiếng cuộc gọi. Để thu rõ cả 2 phía mà vẫn nghe qua tai nghe: đổi Micro trong Zalo → Micrô MacBook Air (giữ nguyên Loa = \(btLabel)), GODA MiT sẽ tự bật thu tiếng bên kia ngay!"
                return (false, " • bảo vệ BT HFP (đổi Micro trong Zalo sang MacBook để thu 2 phía)")
            }
        }

        bluetoothHFPBlockedNotice = nil
        var sysStarted = false
        var sysNote = ""
        if preferCoreAudioTap, #available(macOS 14.2, *) {
            let mixerRef = self.wavMixer
            let tap = CoreAudioProcessTapCapture { samples, count, sr in
                mixerRef.appendSystem(samples, count: count, inputSampleRate: sr)
            }
            do {
                try await tap.startWithTimeout(seconds: 2.0)
                self.processTapCapture = tap
                sysStarted = true
                activeSystemAudioEngine = "CoreAudio Tap • \(tap.targetDescription)"
            } catch {
                self.processTapCapture = nil
            }
        }

        if !sysStarted {
            let grabber = SystemAudioGrabber(mixer: wavMixer)
            grabber.onStatusChange = { [weak self] label in
                Task { @MainActor in
                    self?.activeSystemAudioEngine = label
                }
            }
            grabber.onError = { [weak self] errMsg in
                Task { @MainActor in
                    guard let self else { return }
                    self.isSystemAudioActive = false
                    self.wavMixer.disableSystemAudioMixing()
                    self.statusText = "Đang ghi âm Micro (Loa dừng: \(errMsg))"
                }
            }
            do {
                try await grabber.start()
                self.systemGrabber = grabber
                sysStarted = true
                if activeSystemAudioEngine.isEmpty {
                    activeSystemAudioEngine = "ScreenCaptureKit"
                }
            } catch {
                wavMixer.disableSystemAudioMixing()
                sysNote = " • chưa thu loa hệ thống (cấp quyền Âm thanh hệ thống / Ghi màn hình)"
            }
        }
        isSystemAudioActive = sysStarted
        return (sysStarted, sysNote)
    }

    /// Runs every 1.0s while recording:
    /// - Mid-call rescue: if ZaloCall/Teams activates BT HFP mic while SCStream is running, immediately pauses
    ///   system capture so the user NEVER hears 6x dinosaur distortion!
    /// - Auto-resume: as soon as the user switches Zalo's mic to MacBook Air (keeping BT earbuds as speaker),
    ///   automatically resumes ScreenCaptureKit system audio capture in ~2s!
    private func checkBluetoothHFPGuardTick() {
        guard isRecording, captureSystemAudio, protectBluetoothHFP, !isSwitchingSystemCapture else { return }
        let hfp = SystemAudioGrabber.detectActiveBluetoothHFP()
        if hfp.isHFPActive {
            hfpClearStreak = 0
            if isSystemAudioActive {
                isSwitchingSystemCapture = true
                let btLabel = hfp.deviceName ?? "Bluetooth"
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.isSwitchingSystemCapture = false }
                    if #available(macOS 14.2, *), let tap = self.processTapCapture as? CoreAudioProcessTapCapture {
                        tap.stop()
                    }
                    self.processTapCapture = nil
                    if let grabber = self.systemGrabber {
                        await grabber.stop()
                    }
                    self.systemGrabber = nil
                    self.wavMixer.disableSystemAudioMixing()
                    self.isSystemAudioActive = false
                    self.activeSystemAudioEngine = "Tạm dừng thu loa (bảo vệ BT HFP)"
                    self.bluetoothHFPBlockedNotice = "Phát hiện Micro tai nghe \(btLabel) (HFP) vừa bật — đã tự tạm dừng thu loa để bảo vệ tiếng cuộc gọi. Đổi Micro trong Zalo → Micrô MacBook Air để thu lại cả 2 phía!"
                    self.statusText = "Đang ghi (\(self.activeMicLabel)) • đã bảo vệ tai nghe BT (không méo tiếng)"
                }
            }
        } else if !isSystemAudioActive && bluetoothHFPBlockedNotice != nil {
            hfpClearStreak += 1
            if hfpClearStreak >= 2 {
                hfpClearStreak = 0
                isSwitchingSystemCapture = true
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording else { return }
                    defer { self.isSwitchingSystemCapture = false }
                    let res = await self.startSystemAudioCaptureIfSafe()
                    if res.started {
                        self.statusText = "Đang ghi (\(self.activeMicLabel) + Loa) — đã tự bật lại thu tiếng 2 phía!"
                    }
                }
            }
        }
    }

    private func startSingleSpeechTask(recognizer: SFSpeechRecognizer) {
        let token = UUID()
        speechToken = token
        speechTaskStartedAt = Date()
        // Properly flush & release previous Apple Speech request so localspeechrecognition.xpc frees RAM immediately
        speechFeeder.endAndClear()
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        committedPrefixLength = 0
        lastFullSpeechText = ""
        if let oldID = activeSegmentID {
            settleLiveSegment(id: oldID, finalizedSpeaker: displaySpeakerName(for: wavMixer.consumeUtteranceSpeaker()))
        }
        activeSegmentID = nil

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = false
        req.taskHint = .dictation
        self.recognitionRequest = req
        self.speechFeeder.setRequest(req)
        if !gotAnyResult {
            self.speechStatusLine = "Nhận dạng trực tiếp: Online (vi-VN) • 0 gói audio"
        }

        self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
            Task { @MainActor in
                guard let self, self.isRecording, self.speechToken == token else { return }
                if let result {
                    let full = result.bestTranscription.formattedString
                    if !full.isEmpty {
                        self.gotAnyResult = true
                        self.retryCount = 0
                        let now = Date()
                        self.lastSpeechUpdateAt = now
                        self.speechStatusLine = "Nhận dạng trực tiếp: Đang chạy (Bạn + Người kia)"
                        let spk = self.displaySpeakerName(for: self.wavMixer.peekUtteranceSpeaker())
                        self.updateRealtimeSegments(speaker: spk, from: full, isFinal: result.isFinal)
                        // Throttle full-string transcript joins during rapid partial callbacks (segments update instantaneously!)
                        if result.isFinal || self.activeSegmentID == nil || now.timeIntervalSince(self.lastLiveTranscriptSyncAt) >= 1.5 {
                            self.liveTranscript = self.formattedTranscript()
                            self.lastLiveTranscriptSyncAt = now
                        }
                    }
                    // Roll cleanly into a fresh task at Apple's ~60s dictation limit!
                    if result.isFinal && self.isRecording {
                        self.scheduleSpeechRestart(recognizer: recognizer, delay: 0.2)
                        return
                    }
                }
                if let err, self.isRecording {
                    let nsErr = err as NSError
                    let code = nsErr.code
                    if code == 1110 || code == 203 || code == 216 || code == 301 || code == 1101 {
                        if self.retryCount < 60 {
                            self.retryCount += 1
                            let delay = (code == 1110) ? 0.45 : 0.9
                            self.scheduleSpeechRestart(recognizer: recognizer, delay: delay)
                        } else {
                            self.speechStatusLine = "Lỗi Speech (\(code)): \(nsErr.localizedDescription)"
                        }
                    } else {
                        self.speechStatusLine = "Lỗi Speech (\(code)): \(nsErr.localizedDescription)"
                    }
                }
            }
        }
    }

    private func scheduleSpeechRestart(recognizer: SFSpeechRecognizer, delay: TimeInterval) {
        let tokenAtSchedule = speechToken
        let nsDelay = UInt64(delay * 1_000_000_000)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nsDelay)
            guard let self, self.isRecording, self.speechToken == tokenAtSchedule else { return }
            self.startSingleSpeechTask(recognizer: recognizer)
        }
    }

    private func settleLiveSegment(id: UUID, finalizedSpeaker: String? = nil) {
        if let idx = segments.firstIndex(where: { $0.id == id }) {
            let old = segments[idx]
            segments[idx] = TranscriptSegment(
                id: old.id,
                speaker: finalizedSpeaker ?? old.speaker,
                timestampText: old.timestampText,
                text: old.text,
                isLive: false
            )
        }
    }

    private func stopSyncCapture() {
        timer?.invalidate()
        timer = nil
        wavMixer.onMixed16k = nil

        micCapture?.stop()
        micCapture = nil

        speechFeeder.endAndClear()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil

        wavMixer.finish()
    }

    private func stopInternalPipeline() async {
        stopSyncCapture()
        speakerReader.stopTracking()
        if #available(macOS 14.2, *), let tap = processTapCapture as? CoreAudioProcessTapCapture {
            tap.stop()
        }
        processTapCapture = nil
        if let grabber = systemGrabber {
            await grabber.stop()
        }
        systemGrabber = nil
        isSystemAudioActive = false
        bluetoothHFPBlockedNotice = nil
        hfpPollTick = 0
        hfpClearStreak = 0
        isSwitchingSystemCapture = false
        activeSystemAudioEngine = ""
        didAutoBypassBluetooth = false
    }

    private func updateRealtimeSegments(speaker: String, from fullText: String, isFinal: Bool) {
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastFullSpeechText = trimmed

        // Guard against Apple Speech shortening a revised string slightly
        if committedPrefixLength > trimmed.count {
            committedPrefixLength = trimmed.count
            return
        }

        let tailStart = trimmed.index(trimmed.startIndex, offsetBy: committedPrefixLength)
        let rawTail = String(trimmed[tailStart...])
        let leadingWhitespaceCount = rawTail.prefix(while: { $0.isWhitespace }).count
        let chunk = rawTail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chunk.isEmpty else { return }

        if let activeID = activeSegmentID, let idx = segments.firstIndex(where: { $0.id == activeID }) {
            // Update bubble text smoothly AND refine speaker label using integrated utterance energy (NO mid-word splitting!)
            let refinedSpeaker = speaker
            let old = segments[idx]
            segments[idx] = TranscriptSegment(
                id: old.id,
                speaker: refinedSpeaker,
                timestampText: old.timestampText,
                text: chunk,
                isLive: !isFinal
            )
            activeSegmentSpeaker = refinedSpeaker
        } else {
            activeSegmentSpeaker = speaker
            let newSeg = TranscriptSegment(
                id: UUID(),
                speaker: speaker,
                timestampText: formatDuration(elapsedSeconds),
                text: chunk,
                isLive: !isFinal
            )
            segments.append(newSeg)
            activeSegmentID = newSeg.id
        }

        let endsSentence = chunk.hasSuffix(".") || chunk.hasSuffix("?") || chunk.hasSuffix("!")
        let shouldSplitLong = chunk.count >= 160 && chunk.contains(" ")

        if isFinal || (endsSentence && chunk.count >= 35) {
            if let activeID = activeSegmentID {
                let winner = displaySpeakerName(for: wavMixer.consumeUtteranceSpeaker())
                settleLiveSegment(id: activeID, finalizedSpeaker: winner)
            }
            committedPrefixLength = trimmed.count
            activeSegmentID = nil
        } else if shouldSplitLong {
            // ALWAYS split cleanly at the LAST whitespace word boundary — NEVER chop a word in half!
            if let lastSpace = chunk.lastIndex(of: " "),
               lastSpace > chunk.index(chunk.startIndex, offsetBy: min(80, chunk.count - 1)) {
                let head = String(chunk[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines)
                let winner = displaySpeakerName(for: wavMixer.consumeUtteranceSpeaker())
                if let activeID = activeSegmentID, let idx = segments.firstIndex(where: { $0.id == activeID }) {
                    let old = segments[idx]
                    segments[idx] = TranscriptSegment(
                        id: old.id,
                        speaker: winner,
                        timestampText: old.timestampText,
                        text: head,
                        isLive: false
                    )
                }
                // Include any leading whitespace skipped when trimming `rawTail` so no word repeats!
                let rawHeadCount = leadingWhitespaceCount + chunk.distance(from: chunk.startIndex, to: lastSpace) + 1
                committedPrefixLength = min(trimmed.count, committedPrefixLength + rawHeadCount)
                activeSegmentID = nil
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
        SystemSleepGuard.shared.setRecordingActive(false)
        guard isRecording || micCapture != nil || systemGrabber != nil || processTapCapture != nil else {
            return (lastAudioURL, elapsedSeconds, formattedTranscript())
        }
        let dur = elapsedSeconds
        let savedText = formattedTranscript()
        let savedURL = lastAudioURL
        isRecording = false
        audioLevel = 0
        continuousSilentSeconds = 0
        stopSyncCapture()
        speakerReader.stopTracking()
        if #available(macOS 14.2, *), let tap = processTapCapture as? CoreAudioProcessTapCapture {
            tap.stop()
        }
        processTapCapture = nil
        let grabber = systemGrabber
        systemGrabber = nil
        isSystemAudioActive = false
        activeSystemAudioEngine = ""
        didAutoBypassBluetooth = false
        if let grabber {
            Task { await grabber.stop() }
        }
        MiniRecorderPanelController.shared.hide()
        statusText = "Đã dừng & lưu bản ghi (\(formatDuration(dur)))"
        return (savedURL, dur, savedText)
    }

    /// Parses `"mm:ss"` or `"hh:mm:ss"` segment timestamps into seconds.
    static func parseTimestampSeconds(_ ts: String) -> Double? {
        let parts = ts.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 { return parts[0] * 60.0 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600.0 + parts[1] * 60.0 + parts[2] }
        return nil
    }

    /// Non-destructively splices newly refined Groq utterances into ONLY their `[windowStart, windowEnd]` slice.
    /// NEVER deletes or overwrites Apple Speech segments outside that window (prevents rate-limit gaps from wiping transcript!).
    static func spliceLiveGroqSegments(
        existing: [TranscriptSegment],
        newUtterances: [DiarizedUtterance],
        windowStart: Double,
        windowEnd: Double,
        idLookup: inout [String: UUID],
        formatDuration: (Double) -> String
    ) -> [TranscriptSegment] {
        let mergedNew = mergeDiarizedUtterances(newUtterances)
        guard !mergedNew.isEmpty else { return existing }

        let lo = max(0, windowStart - 1.5)
        let hi = windowEnd + 1.5

        var liveBubbles: [TranscriptSegment] = []
        var kept: [(sec: Double, seg: TranscriptSegment)] = []

        for seg in existing {
            if seg.isLive {
                liveBubbles.append(seg)
                continue
            }
            let sec = parseTimestampSeconds(seg.timestampText) ?? 0
            // Keep EVERY segment outside the refined window intact!
            if sec < lo || sec > hi {
                kept.append((sec, seg))
            }
        }

        for u in mergedNew {
            let stableKey = "\(Int(round(u.start * 10)))|\(u.speaker)"
            let sid: UUID
            if let reused = idLookup[stableKey] {
                sid = reused
            } else {
                let fresh = UUID()
                idLookup[stableKey] = fresh
                sid = fresh
            }
            kept.append((
                u.start,
                TranscriptSegment(
                    id: sid,
                    speaker: u.speaker,
                    timestampText: formatDuration(u.start),
                    text: u.text,
                    isLive: false
                )
            ))
        }

        kept.sort { $0.sec < $1.sec }
        return kept.map(\.seg) + liveBubbles
    }

    /// Streams newly recorded ~15s dual-track slices (Mic = Bạn, System = Remote Partner) to Groq Whisper
    /// in real time when opted-in, non-destructively splicing ONLY that time slice (never wiping earlier text!)
    /// and backing off automatically on HTTP 429 rate limits.
    private func triggerLiveGroqChunkIfReady() {
        guard isRecording, liveGroqRefine, allowCloudForCurrentRecording, !liveGroqInFlight else { return }
        guard Date() >= liveGroqBackoffUntil else { return }
        let apiKey = KeychainStore.load(.groqAPIKey)
        guard !apiKey.isEmpty else { return }
        guard let chunk = wavMixer.extractLiveDualChunk(fromSample: liveGroqCursorSample, minSamples: 16_000 * 12) else {
            return
        }
        liveGroqInFlight = true
        liveGroqCursorSample = chunk.endSample
        let sessionTok = recordingSessionToken
        let offsetSec = Double(chunk.startSample) / 16_000.0
        let endSec = Double(chunk.endSample) / 16_000.0
        let myName = displaySpeakerName(for: "Bạn")
        let fallbackRemote = displaySpeakerName(for: "Người bên kia")
        let runMic = chunk.micRMS > 0.015
        let runSys = isSystemAudioActive && chunk.sysRMS > 0.018

        guard runMic || runSys else {
            liveGroqInFlight = false
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.liveGroqInFlight = false }

            async let micRes: (segments: [WhisperSeg], words: [WhisperWord], errorMessage: String?) = runMic
                ? self.fetchGroqVerboseSegments(audioData: chunk.micWav, filename: "live-mic.wav", apiKey: apiKey)
                : (segments: [], words: [], errorMessage: nil)
            async let sysRes: (segments: [WhisperSeg], words: [WhisperWord], errorMessage: String?) = runSys
                ? self.fetchGroqVerboseSegments(audioData: chunk.sysWav, filename: "live-sys.wav", apiKey: apiKey)
                : (segments: [], words: [], errorMessage: nil)
            let (mOut, sOut) = await (micRes, sysRes)

            guard self.isRecording, self.recordingSessionToken == sessionTok else { return }

            // Back off cleanly on Groq HTTP 429 rate-limit without losing any live Apple Speech bubbles!
            let combinedErr = "\(mOut.errorMessage ?? "") \(sOut.errorMessage ?? "")".lowercased()
            if combinedErr.contains("429") || combinedErr.contains("rate") || combinedErr.contains("limit") {
                self.liveGroqConsecutive429 += 1
                let waitSec = min(300.0, 60.0 * Double(self.liveGroqConsecutive429))
                self.liveGroqBackoffUntil = Date().addingTimeInterval(waitSec)
                self.speechStatusLine = "Nhận dạng trực tiếp: Apple Speech (Groq tạm nghỉ \(Int(waitSec))s tránh giới hạn)"
                return
            }

            var added: [DiarizedUtterance] = []
            for seg in mOut.segments {
                guard let txt = Self.cleanWhisperSegment(seg) else { continue }
                added.append(DiarizedUtterance(start: offsetSec + seg.start, end: offsetSec + seg.end, speaker: myName, text: txt))
            }
            for seg in sOut.segments {
                guard let txt = Self.cleanWhisperSegment(seg) else { continue }
                let absStart = offsetSec + seg.start
                let who = self.speakerReader.remoteSpeaker(at: absStart, fallback: fallbackRemote)
                added.append(DiarizedUtterance(start: absStart, end: offsetSec + seg.end, speaker: who, text: txt))
            }
            guard !added.isEmpty else { return }

            self.liveGroqConsecutive429 = 0
            self.liveGroqActive = true
            self.liveGroqUtterances = Self.mergeDiarizedUtterances(self.liveGroqUtterances + added)
            self.segments = Self.spliceLiveGroqSegments(
                existing: self.segments,
                newUtterances: added,
                windowStart: offsetSec,
                windowEnd: endSec,
                idLookup: &self.groqSegmentIDMap,
                formatDuration: { self.formatDuration($0) }
            )
            self.liveTranscript = self.formattedTranscript()
            self.lastLiveTranscriptSyncAt = Date()
            self.speechStatusLine = "Nhận dạng trực tiếp: Groq 2 kênh LIVE (\(myName) & \(fallbackRemote))"
        }
    }

    func displaySpeakerName(for rawLabel: String) -> String {
        if rawLabel == "Bạn" {
            let custom = mySpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
            return custom.isEmpty ? "Bạn" : custom
        }
        if rawLabel == "Người bên kia" {
            let custom = remoteSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty && custom != "Người bên kia" {
                return custom
            }
            if let detected = speakerReader.currentRemoteSpeaker, !detected.isEmpty {
                return detected
            }
            return "Người bên kia"
        }
        return rawLabel
    }

    func applySpeakerNames() {
        let newMy = mySpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newRemote = remoteSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMy = newMy.isEmpty ? "Bạn" : newMy
        let resolvedRemote = newRemote.isEmpty ? "Người bên kia" : newRemote
        let oldMySet = Set(["Bạn", lastAppliedMyName])
        let oldRemoteSet = Set(["Người bên kia", lastAppliedRemoteName])
        segments = segments.map { seg in
            if oldMySet.contains(seg.speaker) {
                return TranscriptSegment(id: seg.id, speaker: resolvedMy, timestampText: seg.timestampText, text: seg.text, isLive: seg.isLive)
            }
            if oldRemoteSet.contains(seg.speaker) {
                return TranscriptSegment(id: seg.id, speaker: resolvedRemote, timestampText: seg.timestampText, text: seg.text, isLive: seg.isLive)
            }
            return seg
        }
        lastAppliedMyName = resolvedMy
        lastAppliedRemoteName = resolvedRemote
        mySpeakerName = resolvedMy
        remoteSpeakerName = resolvedRemote
        liveTranscript = formattedTranscript()
    }

    func renameSpeaker(oldName: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, oldName != trimmed else { return }
        if oldName == mySpeakerName || oldName == "Bạn" {
            mySpeakerName = trimmed
            lastAppliedMyName = trimmed
        }
        if oldName == remoteSpeakerName || oldName == "Người bên kia" {
            remoteSpeakerName = trimmed
            lastAppliedRemoteName = trimmed
        }
        segments = segments.map { seg in
            guard seg.speaker == oldName else { return seg }
            return TranscriptSegment(id: seg.id, speaker: trimmed, timestampText: seg.timestampText, text: seg.text, isLive: seg.isLive)
        }
        liveTranscript = formattedTranscript()
    }

    // MARK: - Fireflies-style Dual-Track Timestamp Diarization via Groq Whisper verbose_json

    struct WhisperSeg: Decodable {
        let start: Double
        let end: Double
        let text: String
        let no_speech_prob: Double?
        let avg_logprob: Double?
        let compression_ratio: Double?

        init(
            start: Double,
            end: Double,
            text: String,
            no_speech_prob: Double?,
            avg_logprob: Double? = nil,
            compression_ratio: Double? = nil
        ) {
            self.start = start
            self.end = end
            self.text = text
            self.no_speech_prob = no_speech_prob
            self.avg_logprob = avg_logprob
            self.compression_ratio = compression_ratio
        }
    }

    struct WhisperWord: Decodable, Equatable {
        let word: String
        let start: Double
        let end: Double
    }

    struct AcousticTurnCue: Equatable {
        let start: Double
        let end: Double
        let text: String
        let rms: Double
        let zcr: Double
        let gapBefore: Double
    }

    struct DiarizedUtterance: Equatable {
        let start: Double
        let end: Double
        let speaker: String
        var text: String
    }

    /// Pure unit-testable silence watchdog preventing runaway 3-5h recordings after a meeting ends quietly.
    /// - Never fires if `autoStopEnabled` is false or during the first 3 minutes (`elapsedSeconds < 180`).
    /// - Fires after **5 continuous minutes of silence** once past a scheduled meeting's end time.
    /// - Fires after **15 continuous minutes of total silence** on both Mic + Speaker during any scheduled/Bot meeting.
    nonisolated static func shouldAutoStopForProlongedSilence(
        elapsedSeconds: Double,
        silentSeconds: Double,
        autoStopEnabled: Bool,
        pastScheduledEnd: Bool,
        isScheduledOrBotMeeting: Bool
    ) -> Bool {
        guard autoStopEnabled, elapsedSeconds >= 180 else { return false }
        if pastScheduledEnd && silentSeconds >= 300 { return true }
        if isScheduledOrBotMeeting && silentSeconds >= 900 { return true }
        return false
    }

    /// Computes RMS energy and Peak amplitude (0.0...1.0) of a 16-bit PCM WAV track safely.
    nonisolated static func wavTrackStats(url: URL) -> (rms: Double, peak: Double) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 44 else { return (0, 0) }
        let sampleCount = (data.count - 44) / 2
        guard sampleCount > 0 else { return (0, 0) }
        let strideStep = max(1, sampleCount / 40_000)
        var sumSq: Double = 0
        var peak: Double = 0
        var count: Int = 0
        data.withUnsafeBytes { raw in
            let ptr = raw.baseAddress!.advanced(by: 44).assumingMemoryBound(to: Int16.self)
            var idx = 0
            while idx < sampleCount {
                let v = Double(Int16(littleEndian: ptr[idx])) / 32768.0
                let av = abs(v)
                if av > peak { peak = av }
                sumSq += v * v
                count += 1
                idx += strideStep
            }
        }
        let rms = count > 0 ? sqrt(sumSq / Double(count)) : 0
        return (rms, peak)
    }

    /// Computes RMS energy (0.0...1.0) of a 16-bit PCM WAV track safely without loading huge arrays.
    nonisolated static func wavTrackRMS(url: URL) -> Double {
        wavTrackStats(url: url).rms
    }

    /// Returns true when a WAV track is missing or effectively silent (both low RMS and low peak).
    nonisolated static func isSilentAudioTrack(url: URL, threshold: Double = 0.0025) -> Bool {
        let stats = wavTrackStats(url: url)
        return stats.rms < threshold && stats.peak < max(0.025, threshold * 8.0)
    }

    /// Detects classic Whisper silence hallucinations, prompt-echo leaks, foreign-script gibberish
    /// (e.g. Icelandic "Og hún er hvort og hvað er hvað...") & degenerate word loops on background noise/music.
    nonisolated static func isWhisperHallucinationText(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard lower.count >= 2 else { return true }

        // 1) Known Vietnamese/English YouTube outro & prompt-echo hallucinations
        let hallucinations = [
            "hãy subscribe", "subscribe cho kênh", "h subscribe cho k", "đăng ký kênh",
            "để không bỏ lỡ những video hấp dẫn", "những video hấp dẫn",
            "cảm ơn các bạn đã theo dõi", "cảm ơn đã xem", "hẹn gặp lại các bạn",
            "hẹn gặp lại ở video", "nhấn chuông thông báo",
            "amara.org", "subtitle by", "subtitles by",
            "ghiền mì gõ", "la la school",
            "thanks for watching", "thank you for watching", "thank you yeah",
            // Prompt-echo leaks from previous generic prompt
            "cuộc họp công việc tiếng việt",
            "báo cáo, tạm ứng, thanh toán",
            "tạm ứng, thanh toán, đồng phục",
            "tìm sân, ticket",
            "cúộc hó, tạm ứng",
            "khách hàng, kpi, tiến độ, goda",
            // Classic Whisper silence filler hallucinations in Vietnamese
            "vì vậy, chúng tôi sẽ có thể tìm ra những vấn đề khác nhau",
            "vì vậy, chúng tôi sẽ tìm ra những điều đáng chú ý của các bạn",
            "các bạn có thể nhận thêm thông tin về các cơ sở hữu ích của chúng tôi"
        ]
        if hallucinations.contains(where: { lower.contains($0) }) { return true }

        // 1b) Broken vowel-stripped consonant gibberish (e.g. "V d nh th n V v ch t s c th t ra nh ch c c b")
        let allTokens = lower
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if allTokens.count >= 8 {
            let singleCharCount = allTokens.filter { $0.count == 1 }.count
            if Double(singleCharCount) / Double(allTokens.count) >= 0.42 {
                return true
            }
        }

        // 2) Foreign-script noise characters impossible in Vietnamese/English business meetings
        // (catches Icelandic þ/ð/æ/ø/å like "Og hún er hvort og hvað er hvað", Cyrillic, CJK, Hangul, Arabic)
        let foreignChars = CharacterSet(charactersIn: "þðÞÐæÆøØåÅß")
        if trimmed.unicodeScalars.contains(where: { scalar in
            if foreignChars.contains(scalar) { return true }
            let v = scalar.value
            // Cyrillic (0400-04FF), Arabic (0600-06FF), CJK/Hiragana/Katakana/Hangul (3040-9FFF, AC00-D7AF)
            if (0x0400...0x04FF).contains(v) || (0x0600...0x06FF).contains(v)
                || (0x3040...0x9FFF).contains(v) || (0xAC00...0xD7AF).contains(v) {
                return true
            }
            return false
        }) {
            return true
        }

        // 3) Degenerate repetition loops (e.g. "hvað er hvað það er hvað" or "của anh của anh của anh của anh")
        let words = lower
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        if words.count >= 8 {
            var freq: [String: Int] = [:]
            for w in words { freq[w, default: 0] += 1 }
            let maxFreq = freq.values.max() ?? 0
            let uniqueRatio = Double(freq.count) / Double(words.count)
            if maxFreq >= 5 && Double(maxFreq) / Double(words.count) >= 0.30 {
                return true
            }
            if words.count >= 12 && uniqueRatio < 0.34 {
                return true
            }
        }
        return false
    }

    /// Splits word-level Whisper timestamps into fine-grained utterances at natural speaker pauses
    /// while strictly rejecting silence hallucinations & segments rejected by `cleanWhisperSegment`!
    nonisolated static func splitWordsIntoTurns(
        words: [WhisperWord],
        segments: [WhisperSeg],
        pauseThreshold: Double = 0.65,
        sentencePauseThreshold: Double = 0.32
    ) -> [DiarizedUtterance] {
        // 1) Respect segment-level quality & hallucination filtering first!
        var validRanges: [(Double, Double)] = []
        if !segments.isEmpty {
            validRanges = segments.compactMap { seg -> (Double, Double)? in
                guard cleanWhisperSegment(seg) != nil else { return nil }
                return (seg.start - 0.15, seg.end + 0.15)
            }
            // If Whisper returned segments and EVERY single one was rejected as silence/hallucination, stop immediately!
            if validRanges.isEmpty { return [] }
        }

        let cleanedWords = words.filter { w in
            guard !w.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if validRanges.isEmpty { return true }
            let mid = (w.start + w.end) * 0.5
            return validRanges.contains { mid >= $0.0 && mid <= $0.1 }
        }

        if !cleanedWords.isEmpty {
            var turns: [DiarizedUtterance] = []
            var bufWords: [String] = []
            var curStart = cleanedWords[0].start
            var curEnd = cleanedWords[0].end

            func flush() {
                let text = bufWords.joined(separator: " ")
                    .replacingOccurrences(of: " ,", with: ",")
                    .replacingOccurrences(of: " .", with: ".")
                    .replacingOccurrences(of: " ?", with: "?")
                    .replacingOccurrences(of: " !", with: "!")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if text.count >= 2 && !isWhisperHallucinationText(text) {
                    turns.append(DiarizedUtterance(start: curStart, end: max(curStart, curEnd), speaker: "Speaker 1", text: text))
                }
                bufWords.removeAll(keepingCapacity: true)
            }

            for (idx, w) in cleanedWords.enumerated() {
                let token = w.word.trimmingCharacters(in: .whitespacesAndNewlines)
                if idx > 0 {
                    let gap = w.start - curEnd
                    let prevEndedSentence = bufWords.last?.last.map { ".?!…".contains($0) } ?? false
                    let shouldBreak = gap >= pauseThreshold
                        || (prevEndedSentence && gap >= sentencePauseThreshold)
                        || (prevEndedSentence && bufWords.count >= 18)
                    if shouldBreak {
                        flush()
                        curStart = w.start
                    }
                } else {
                    curStart = w.start
                }
                bufWords.append(token)
                curEnd = max(curEnd, w.end)
            }
            flush()
            if !turns.isEmpty { return turns }
        }

        // Fallback: split clean Whisper segments by sentence punctuation so turns remain atomic
        var fallback: [DiarizedUtterance] = []
        for s in segments {
            guard let cleaned = cleanWhisperSegment(s) else { continue }
            let sentences = splitIntoAtomicSentences(cleaned)
            let dur = max(0.5, s.end - s.start)
            let totalChars = max(1, sentences.reduce(0) { $0 + $1.count })
            var cursor = s.start
            for sent in sentences {
                guard !isWhisperHallucinationText(sent) else { continue }
                let frac = Double(sent.count) / Double(totalChars)
                let sliceDur = max(0.4, dur * frac)
                fallback.append(DiarizedUtterance(
                    start: cursor,
                    end: min(s.end, cursor + sliceDur),
                    speaker: "Speaker 1",
                    text: sent
                ))
                cursor += sliceDur
            }
        }
        return fallback
    }

    private nonisolated static func splitIntoAtomicSentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ".?!".contains(ch) {
                let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count >= 2 { result.append(t) }
                current = ""
            }
        }
        let rem = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if rem.count >= 2 { result.append(rem) }
        return result.isEmpty ? [text] : result
    }

    /// Measures RMS loudness (near-mic vs far-mic) and Zero-Crossing Rate (vocal brightness/pitch proxy)
    /// for each utterance directly from the 16kHz PCM16 WAV file.
    nonisolated static func enrichTurnsWithAcousticCues(_ turns: [DiarizedUtterance], wavURL: URL) -> [AcousticTurnCue] {
        guard !turns.isEmpty else { return [] }
        let wavData = try? Data(contentsOf: wavURL, options: .mappedIfSafe)
        let sampleRate = 16_000.0
        let totalSamples = max(0, ((wavData?.count ?? 0) - 44) / 2)

        return turns.enumerated().map { idx, u in
            let gapBefore = idx == 0 ? 0.0 : max(0.0, u.start - turns[idx - 1].end)
            var rms: Double = 0
            var zcr: Double = 0
            if let data = wavData, totalSamples > 0 {
                let s0 = max(0, min(totalSamples - 1, Int(u.start * sampleRate)))
                let s1 = max(s0 + 1, min(totalSamples, Int(max(u.end, u.start + 0.35) * sampleRate)))
                let n = s1 - s0
                if n > 4 {
                    data.withUnsafeBytes { raw in
                        let ptr = raw.baseAddress!.advanced(by: 44).assumingMemoryBound(to: Int16.self)
                        var sumSq: Double = 0
                        var crossings: Int = 0
                        var prevSign = ptr[s0] >= 0
                        for i in s0..<s1 {
                            let sample = Int16(littleEndian: ptr[i])
                            let v = Double(sample) / 32768.0
                            sumSq += v * v
                            let sign = sample >= 0
                            if sign != prevSign {
                                crossings += 1
                                prevSign = sign
                            }
                        }
                        rms = sqrt(sumSq / Double(n))
                        zcr = Double(crossings) / Double(n)
                    }
                }
            }
            return AcousticTurnCue(start: u.start, end: u.end, text: u.text, rms: rms, zcr: zcr, gapBefore: gapBefore)
        }
    }

    nonisolated static func mergeDiarizedUtterances(_ raw: [DiarizedUtterance], maxGapSeconds: Double = 1.3, maxMergedChars: Int = 260) -> [DiarizedUtterance] {
        let sorted = raw.sorted { $0.start < $1.start }
        var merged: [DiarizedUtterance] = []
        for u in sorted {
            if let last = merged.last,
               last.speaker == u.speaker,
               (u.start - last.end) <= maxGapSeconds,
               last.text.count < maxMergedChars {
                merged[merged.count - 1] = DiarizedUtterance(
                    start: last.start,
                    end: max(last.end, u.end),
                    speaker: last.speaker,
                    text: "\(last.text) \(u.text)"
                )
            } else {
                merged.append(u)
            }
        }
        return merged
    }

    func transcribeDualTrackGroq(mergedURL: URL, allowCloud: Bool, settings: AISettings = AISettings()) async -> String? {
        guard allowCloud else {
            statusText = "Bị chặn: Hãy bật 'Cloud OK' cho cuộc họp này để tinh chỉnh qua Groq Whisper."
            return nil
        }
        let key = KeychainStore.load(.groqAPIKey)
        guard !key.isEmpty else {
            statusText = "Chưa nhập Groq API key trong Cài đặt › GODA AI & Bảo mật."
            return nil
        }
        guard let pair = Self.dualTrackURLs(for: mergedURL) else {
            return await transcribeOfflineSharedMic(audioURL: mergedURL, allowCloud: allowCloud, settings: settings)
        }

        // Automatically detect OFFLINE shared-mic recording when `-sys.wav` is silent!
        if Self.isSilentAudioTrack(url: pair.sys) {
            return await transcribeOfflineSharedMic(audioURL: pair.mic, allowCloud: allowCloud, settings: settings)
        }

        isTranscribing = true
        statusText = "Đang chép lời & tách 2 kênh chuẩn (whisper-large-v3 • Bạn / Người bên kia)…"
        defer { isTranscribing = false }

        async let micRes = fetchGroqVerboseSegments(audioURL: pair.mic, apiKey: key, model: "whisper-large-v3", includeWords: false, glossary: settings.godaMitGlossary)
        async let sysRes = fetchGroqVerboseSegments(audioURL: pair.sys, apiKey: key, model: "whisper-large-v3", includeWords: false, glossary: settings.godaMitGlossary)
        let (mOut, sOut) = await (micRes, sysRes)

        if mOut.segments.isEmpty && sOut.segments.isEmpty, let errMsg = mOut.errorMessage ?? sOut.errorMessage {
            statusText = errMsg
            return nil
        }

        var combined: [DiarizedUtterance] = []
        let myName = mySpeakerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Bạn" : mySpeakerName
        let customRemote = remoteSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let userSetCustomRemote = !customRemote.isEmpty && customRemote != "Người bên kia"
        let fallbackRemote = customRemote.isEmpty ? "Người bên kia" : customRemote
        for s in mOut.segments {
            if let cleaned = Self.cleanWhisperSegment(s) {
                combined.append(DiarizedUtterance(start: s.start, end: s.end, speaker: myName, text: cleaned))
            }
        }
        for s in sOut.segments {
            if let cleaned = Self.cleanWhisperSegment(s) {
                // Respect explicit user-entered remote name; otherwise use AX/window title timeline!
                let realSpeaker = userSetCustomRemote
                    ? fallbackRemote
                    : speakerReader.remoteSpeaker(at: s.start, fallback: fallbackRemote)
                combined.append(DiarizedUtterance(start: s.start, end: s.end, speaker: realSpeaker, text: cleaned))
            }
        }

        let merged = Self.mergeDiarizedUtterances(combined)
        guard !merged.isEmpty else {
            statusText = "Không nhận dạng được lời thoại trong 2 kênh âm thanh."
            return nil
        }

        // Update live speaker cards immediately with the finalized, pinpoint-accurate transcript!
        self.segments = merged.map {
            TranscriptSegment(
                id: UUID(),
                speaker: $0.speaker,
                timestampText: formatDuration($0.start),
                text: $0.text,
                isLive: false
            )
        }
        let formatted = formattedTranscript()
        self.liveTranscript = formatted
        statusText = "Đã chép chuẩn 2 kênh (\(merged.count) lượt thoại • \(myName) & \(fallbackRemote))!"
        return formatted
    }

    /// Multi-speaker offline shared-mic pipeline:
    /// 1) Deepgram Nova-3 Diarize (if key available & Deepgram selected)
    /// 2) Gemini Audio Multimodal Diarize (if Gemini key available & Gemini selected or no Groq key)
    /// 3) Groq `whisper-large-v3` (word-level pause segmentation + RMS/ZCR acoustic voice cues) + AI LLM Diarization & Vietnamese Context Polish!
    func transcribeOfflineSharedMic(audioURL: URL, allowCloud: Bool, settings: AISettings) async -> String? {
        // Guard against sending silent / room-hum-only recordings to Whisper (prevents YouTube outro hallucinations!)
        if Self.isSilentAudioTrack(url: audioURL, threshold: 0.0025) {
            statusText = "Không phát hiện giọng nói trong bản ghi âm (âm thanh im lặng)."
            return nil
        }

        guard allowCloud else {
            statusText = "Họp trực tiếp (Local) — bật 'Cloud OK' để AI tự tách nhiều người nói chuẩn hơn."
            return nil
        }
        let dgKey = KeychainStore.load(.deepgramAPIKey)
        let gemKey = KeychainStore.load(.geminiAPIKey)
        let groqKey = KeychainStore.load(.groqAPIKey)

        // Priority 1: Deepgram Nova-3 native voice diarization (best for 2-10+ offline speakers!)
        if !dgKey.isEmpty && (settings.godaMitDefaultSTTMode == .deepgramDiarize || groqKey.isEmpty) {
            isTranscribing = true
            defer { isTranscribing = false }
            statusText = "Phát hiện họp trực tiếp chung mic — đang tách đa người nói bằng Deepgram \(settings.deepgramModel)…"
            if let res = await transcribeWithDeepgramDiarize(
                audioURL: audioURL,
                apiKey: dgKey,
                model: settings.deepgramModel,
                glossary: settings.godaMitGlossary
            ) {
                return res
            }
        }

        // Priority 2: Gemini Audio multimodal diarization (listens directly to raw WAV voices!)
        if !gemKey.isEmpty && (settings.godaMitDefaultSTTMode == .geminiAudio || groqKey.isEmpty) {
            isTranscribing = true
            defer { isTranscribing = false }
            statusText = "Phát hiện họp trực tiếp chung mic — đang tách đa người nói bằng Gemini Audio…"
            if let res = await transcribeWithGeminiAudio(
                audioURL: audioURL,
                apiKey: gemKey,
                model: settings.geminiModel,
                glossary: settings.godaMitGlossary
            ) {
                return res
            }
        }

        // Priority 3: Groq whisper-large-v3 (full model + word timestamps) + Acoustic Cues + AI Diarization & Vietnamese Polish
        guard !groqKey.isEmpty else {
            statusText = "Chưa nhập API key (Groq / Deepgram / Gemini) trong Cài đặt › GODA AI & Bảo mật."
            return nil
        }

        isTranscribing = true
        statusText = "Phát hiện họp trực tiếp chung mic — đang chép chuẩn tiếng Việt (whisper-large-v3)…"
        defer { isTranscribing = false }

        var wOut = await fetchGroqVerboseSegments(
            audioURL: audioURL,
            apiKey: groqKey,
            model: "whisper-large-v3",
            includeWords: true,
            glossary: settings.godaMitGlossary
        )
        // Fallback once to turbo if whisper-large-v3 hits rate limit/error
        if wOut.segments.isEmpty && wOut.words.isEmpty {
            wOut = await fetchGroqVerboseSegments(
                audioURL: audioURL,
                apiKey: groqKey,
                model: "whisper-large-v3-turbo",
                includeWords: true,
                glossary: settings.godaMitGlossary
            )
        }
        guard !wOut.segments.isEmpty || !wOut.words.isEmpty else {
            statusText = wOut.errorMessage ?? "Không nhận dạng được lời thoại trong file ghi âm."
            return nil
        }

        let atomicTurns = Self.splitWordsIntoTurns(words: wOut.words, segments: wOut.segments)
        guard !atomicTurns.isEmpty else {
            statusText = "Không phát hiện lời thoại rõ ràng trong bản ghi âm."
            return nil
        }

        let acousticCues = Self.enrichTurnsWithAcousticCues(atomicTurns, wavURL: audioURL)
            .filter { $0.rms >= 0.0025 && !Self.isWhisperHallucinationText($0.text) }
        guard !acousticCues.isEmpty else {
            statusText = "Không phát hiện giọng nói rõ ràng trong bản ghi âm (đã lọc tiếng im lặng/nhiễu nền)."
            return nil
        }
        statusText = "Đang tách lượt người nói & chuẩn hóa tiếng Việt theo ngữ cảnh (\(acousticCues.count) câu)…"

        if let aiResult = await AIEngine.diarizeAndPolishOfflineTranscript(
            turns: acousticCues,
            settings: settings,
            allowCloud: allowCloud
        ), !aiResult.utterances.isEmpty {
            let uniqueSpeakers = Set(aiResult.utterances.map(\.speaker)).count
            applyDiarizedSegments(aiResult.utterances)
            statusText = "Đã tách \(uniqueSpeakers) người nói họp trực tiếp (\(aiResult.utterances.count) lượt • \(aiResult.engineUsed))!"
            return liveTranscript
        }

        // Clean fallback: preserve pause-segmented atomic turns (NEVER collapse back into 2 giant walls!)
        applyDiarizedSegments(atomicTurns)
        statusText = "Đã chép \(atomicTurns.count) câu họp trực tiếp (whisper-large-v3) — bấm 'Gán tên' để chỉnh người nói."
        return liveTranscript
    }

    nonisolated static func cleanWhisperSegment(_ seg: WhisperSeg) -> String? {
        if let nsp = seg.no_speech_prob, nsp > 0.72 { return nil }
        if let lp = seg.avg_logprob, lp < -1.05 { return nil }
        if let cr = seg.compression_ratio, cr > 2.6 { return nil }
        let t = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2 else { return nil }
        if isWhisperHallucinationText(t) { return nil }
        let lower = t.lowercased()
        if (lower == "thank you" || lower == "thank you." || lower == "you" || lower == "yeah"),
           (seg.no_speech_prob ?? 0) > 0.35 {
            return nil
        }
        return t
    }

    /// Splits a standard 44-byte-header 16 kHz / 16-bit mono PCM WAV into <= `maxChunkSeconds` slices
    /// (default 540s = 9 min ~ 17.3 MB) so 1-hour to 3-hour+ meetings NEVER hit Groq Whisper's 25 MB upload limit!
    nonisolated static func slicePCM16WavChunks(
        wavData: Data,
        maxChunkSeconds: Int = 540
    ) -> [(offsetSeconds: Double, wavData: Data)] {
        guard wavData.count > 44 else { return [] }
        let sampleRate = 16_000
        let bytesPerSample = 2
        let bytesPerSecond = sampleRate * bytesPerSample // 32,000 B/s
        let chunkBytes = max(bytesPerSecond * 10, maxChunkSeconds * bytesPerSecond)
        let pcmTotal = wavData.count - 44

        if pcmTotal <= chunkBytes {
            return [(0.0, wavData)]
        }

        // Parse header fields from source WAV when valid; fallback to 16kHz mono PCM16
        let srcChannels: UInt16 = wavData.withUnsafeBytes { raw in
            UInt16(littleEndian: raw.load(fromByteOffset: 22, as: UInt16.self))
        }
        let srcRate: UInt32 = wavData.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.load(fromByteOffset: 24, as: UInt32.self))
        }
        let srcBits: UInt16 = wavData.withUnsafeBytes { raw in
            UInt16(littleEndian: raw.load(fromByteOffset: 34, as: UInt16.self))
        }
        let channels = (srcChannels == 1 || srcChannels == 2) ? srcChannels : 1
        let rate = (srcRate >= 8_000 && srcRate <= 96_000) ? srcRate : 16_000
        let bits = (srcBits == 16 || srcBits == 24 || srcBits == 32) ? srcBits : 16
        let frameAlign = Int(channels) * Int(bits / 8)
        let actualBytesPerSec = Int(rate) * frameAlign
        let actualChunkBytes = max(actualBytesPerSec * 10, (maxChunkSeconds * actualBytesPerSec / frameAlign) * frameAlign)

        var chunks: [(Double, Data)] = []
        var offset = 0
        while offset < pcmTotal {
            let len = min(actualChunkBytes, pcmTotal - offset)
            let alignedLen = (len / frameAlign) * frameAlign
            guard alignedLen > 0 else { break }

            var out = Data(capacity: 44 + alignedLen)
            let riffSize = UInt32(36 + alignedLen).littleEndian
            let fmtSize = UInt32(16).littleEndian
            let audioFmt = UInt16(1).littleEndian
            let chLE = channels.littleEndian
            let rateLE = rate.littleEndian
            let byteRateLE = UInt32(actualBytesPerSec).littleEndian
            let blockAlignLE = UInt16(frameAlign).littleEndian
            let bitsLE = bits.littleEndian
            let dataSizeLE = UInt32(alignedLen).littleEndian

            out.append(contentsOf: "RIFF".utf8)
            withUnsafeBytes(of: riffSize) { out.append(contentsOf: $0) }
            out.append(contentsOf: "WAVEfmt ".utf8)
            withUnsafeBytes(of: fmtSize) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: audioFmt) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: chLE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: rateLE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: byteRateLE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: blockAlignLE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: bitsLE) { out.append(contentsOf: $0) }
            out.append(contentsOf: "data".utf8)
            withUnsafeBytes(of: dataSizeLE) { out.append(contentsOf: $0) }
            out.append(wavData.subdata(in: (44 + offset)..<(44 + offset + alignedLen)))

            let offsetSec = Double(offset) / Double(actualBytesPerSec)
            chunks.append((offsetSec, out))
            offset += alignedLen
        }
        return chunks
    }

    private nonisolated static func isSilentWavChunkData(_ wavData: Data, threshold: Double = 0.0022) -> Bool {
        guard wavData.count > 44 + 1600 else { return true }
        let totalSamples = (wavData.count - 44) / 2
        let strideStep = max(1, totalSamples / 16_000)
        var sumSq: Double = 0
        var peak: Double = 0
        var count = 0
        wavData.withUnsafeBytes { raw in
            let ptr = raw.baseAddress!.advanced(by: 44).assumingMemoryBound(to: Int16.self)
            var i = 0
            while i < totalSamples {
                let v = Double(Int16(littleEndian: ptr[i])) / 32768.0
                let av = abs(v)
                if av > peak { peak = av }
                sumSq += v * v
                count += 1
                i += strideStep
            }
        }
        guard count > 0 else { return true }
        let rms = sqrt(sumSq / Double(count))
        return rms < threshold || peak < max(0.014, threshold * 5.0)
    }

    private func fetchGroqVerboseSegments(
        audioURL: URL,
        apiKey: String,
        model: String = "whisper-large-v3-turbo",
        includeWords: Bool = false,
        glossary: String = ""
    ) async -> (segments: [WhisperSeg], words: [WhisperWord], errorMessage: String?) {
        guard let audioData = try? Data(contentsOf: audioURL, options: .mappedIfSafe), audioData.count > 2048 else {
            return ([], [], nil)
        }
        // Fast path for normal meetings <= 18 MB (~9.3 minutes @ 16kHz PCM16 mono)
        if audioData.count <= 18_000_000 {
            return await fetchGroqVerboseSegments(
                audioData: audioData,
                filename: audioURL.lastPathComponent,
                apiKey: apiKey,
                model: model,
                includeWords: includeWords,
                glossary: glossary
            )
        }

        // Long meeting chunked path (supports 1-hour to 4-hour+ meetings cleanly under Groq's 25 MB limit!)
        let chunks = Self.slicePCM16WavChunks(wavData: audioData, maxChunkSeconds: 540)
        guard !chunks.isEmpty else { return ([], [], nil) }

        var allSegments: [WhisperSeg] = []
        var allWords: [WhisperWord] = []
        var lastError: String? = nil

        for (idx, chunk) in chunks.enumerated() {
            // Skip completely silent 9-minute chunks (saves API quota & prevents silence hallucinations)
            if Self.isSilentWavChunkData(chunk.wavData) { continue }

            statusText = "Đang chép lời đoạn \(idx + 1)/\(chunks.count) (Groq Whisper)…"
            var res = await fetchGroqVerboseSegments(
                audioData: chunk.wavData,
                filename: "chunk_\(idx + 1)_\(audioURL.lastPathComponent)",
                apiKey: apiKey,
                model: model,
                includeWords: includeWords,
                glossary: glossary
            )
            // Single polite retry on transient HTTP 429 rate-limit during long 3h transcription
            if res.segments.isEmpty, let err = res.errorMessage, err.contains("429") {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                res = await fetchGroqVerboseSegments(
                    audioData: chunk.wavData,
                    filename: "chunk_\(idx + 1)_\(audioURL.lastPathComponent)",
                    apiKey: apiKey,
                    model: model,
                    includeWords: includeWords,
                    glossary: glossary
                )
            }
            if let err = res.errorMessage { lastError = err }
            let offset = chunk.offsetSeconds
            for s in res.segments {
                allSegments.append(WhisperSeg(
                    start: s.start + offset,
                    end: s.end + offset,
                    text: s.text,
                    no_speech_prob: s.no_speech_prob,
                    avg_logprob: s.avg_logprob,
                    compression_ratio: s.compression_ratio
                ))
            }
            for w in res.words {
                allWords.append(WhisperWord(
                    word: w.word,
                    start: w.start + offset,
                    end: w.end + offset
                ))
            }
            if idx + 1 < chunks.count {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
        return (allSegments, allWords, allSegments.isEmpty ? lastError : nil)
    }

    private func fetchGroqVerboseSegments(
        audioData: Data,
        filename: String,
        apiKey: String,
        model: String = "whisper-large-v3-turbo",
        includeWords: Bool = false,
        glossary: String = ""
    ) async -> (segments: [WhisperSeg], words: [WhisperWord], errorMessage: String?) {
        guard audioData.count > 2048,
              let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else {
            return ([], [], nil)
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField("model", model)
        appendField("language", "vi")
        // Only send a short bare glossary prompt when explicitly configured by the user.
        // Long narrative prompts cause Whisper to echo the prompt verbatim on lobby/music background noise!
        let terms = Self.parseGlossaryTerms(glossary)
        if !terms.isEmpty {
            appendField("prompt", terms.prefix(15).joined(separator: ", "))
        }
        appendField("response_format", "verbose_json")
        appendField("timestamp_granularities[]", "segment")
        if includeWords {
            appendField("timestamp_granularities[]", "word")
        }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        struct VerboseResp: Decodable {
            let segments: [WhisperSeg]?
            let words: [WhisperWord]?
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return ([], [], "Phản hồi không hợp lệ từ Groq Whisper.")
            }
            guard (200...299).contains(http.statusCode) else {
                return ([], [], "Lỗi Groq Whisper (HTTP \(http.statusCode)). Kiểm tra API key hoặc giới hạn lượt gọi.")
            }
            guard let decoded = try? JSONDecoder().decode(VerboseResp.self, from: data) else {
                return ([], [], "Không giải mã được JSON từ Groq Whisper.")
            }
            return (decoded.segments ?? [], decoded.words ?? [], nil)
        } catch {
            return ([], [], "Lỗi kết nối Groq Whisper: \(error.localizedDescription)")
        }
    }

    func transcribeFile(
        url: URL,
        mode: MeetingSTTMode,
        whisperModelPath: String,
        allowCloud: Bool,
        deepgramModel: String = "nova-3",
        geminiModel: String = "gemini-2.5-flash",
        glossary: String = ""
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

        case .deepgramDiarize:
            guard allowCloud else {
                statusText = "Bị chặn: Hãy bật 'Cloud OK' cho cuộc họp này trước khi gửi audio lên Deepgram."
                return nil
            }
            let key = KeychainStore.load(.deepgramAPIKey)
            guard !key.isEmpty else {
                statusText = "Chưa nhập Deepgram API key trong Cài đặt › GODA AI & Bảo mật."
                return nil
            }
            statusText = "Đang chép lời & tách đa người nói (Deepgram \(deepgramModel))…"
            return await transcribeWithDeepgramDiarize(
                audioURL: url,
                apiKey: key,
                model: deepgramModel,
                glossary: glossary
            )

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
            statusText = "Đang chép lời & tách đa người nói qua Gemini (\(geminiModel))…"
            return await transcribeWithGeminiAudio(
                audioURL: url,
                apiKey: key,
                model: geminiModel,
                glossary: glossary
            )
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

    // MARK: - Stage 1 Multi-Speaker Diarization (Deepgram + Gemini + Glossary + Quick Rename)

    struct DetectedSpeaker: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let turnCount: Int
        let sampleText: String
    }

    nonisolated static func parseGlossaryTerms(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.count <= 48 }
            .reduce(into: [String]()) { acc, item in
                if !acc.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) {
                    acc.append(item)
                }
            }
    }

    nonisolated static func extractSpeakers(from transcript: String) -> [DetectedSpeaker] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var samples: [String: String] = [:]
        for line in transcript.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { continue }
            let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard let colon = rest.firstIndex(of: ":") else { continue }
            let speaker = String(rest[..<colon]).trimmingCharacters(in: .whitespaces)
            let body = String(rest[rest.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !speaker.isEmpty, speaker.count <= 48 else { continue }
            if counts[speaker] == nil {
                order.append(speaker)
                counts[speaker] = 0
                samples[speaker] = String(body.prefix(80))
            }
            counts[speaker, default: 0] += 1
        }
        return order.map {
            DetectedSpeaker(name: $0, turnCount: counts[$0] ?? 1, sampleText: samples[$0] ?? "")
        }
    }

    /// Renames speaker labels strictly on `[MM:SS] Speaker: ...` headers without corrupting message body text.
    nonisolated static func renameSpeakersInText(_ transcript: String, mapping: [String: String]) -> String {
        let cleanMap = mapping.reduce(into: [String: String]()) { acc, pair in
            let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty && k != v { acc[k] = v }
        }
        guard !cleanMap.isEmpty else { return transcript }
        return transcript.components(separatedBy: .newlines).map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { return line }
            let prefix = String(trimmed[...close])
            let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard let colon = rest.firstIndex(of: ":") else { return line }
            let spk = String(rest[..<colon]).trimmingCharacters(in: .whitespaces)
            guard let renamed = cleanMap[spk] else { return line }
            let body = String(rest[rest.index(after: colon)...])
            return "\(prefix) \(renamed):\(body)"
        }.joined(separator: "\n")
    }

    /// Single-pass collision-safe replacement (prevents `Speaker 1 -> Speaker 2` swapping bugs or `Speaker 1` hitting `Speaker 10`).
    nonisolated static func replaceSpeakerNamesSinglePass(_ text: String, mapping: [String: String]) -> String {
        let cleanMap = mapping.reduce(into: [String: String]()) { acc, pair in
            let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty && k != v { acc[k] = v }
        }
        guard !cleanMap.isEmpty else { return text }
        let keysSorted = cleanMap.keys.sorted { $0.count > $1.count }
        let alternation = keysSorted.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = "(?<!\\p{L})(?:\(alternation))(?!\\p{L}|\\d)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for m in matches.reversed() {
            let matched = ns.substring(with: m.range)
            if let rep = cleanMap[matched] {
                mutable.replaceCharacters(in: m.range, with: rep)
            }
        }
        return mutable as String
    }

    func applySpeakerMapping(_ mapping: [String: String]) {
        let cleanMap = mapping.reduce(into: [String: String]()) { acc, pair in
            let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty && k != v { acc[k] = v }
        }
        guard !cleanMap.isEmpty else { return }
        if let newMy = cleanMap[mySpeakerName] ?? cleanMap["Bạn"] {
            mySpeakerName = newMy
            lastAppliedMyName = newMy
        }
        if let newRem = cleanMap[remoteSpeakerName] ?? cleanMap["Người bên kia"] {
            remoteSpeakerName = newRem
            lastAppliedRemoteName = newRem
        }
        segments = segments.map { seg in
            guard let renamed = cleanMap[seg.speaker] else { return seg }
            return TranscriptSegment(id: seg.id, speaker: renamed, timestampText: seg.timestampText, text: seg.text, isLive: seg.isLive)
        }
        liveTranscript = formattedTranscript()
    }

    nonisolated static func parseDeepgramUtterances(from data: Data, speakerPrefix: String = "Speaker ") -> [DiarizedUtterance] {
        struct DGWord: Decodable {
            let word: String?
            let punctuated_word: String?
            let start: Double
            let end: Double
            let speaker: Int?
        }
        struct DGUtterance: Decodable {
            let start: Double
            let end: Double
            let transcript: String
            let speaker: Int?
        }
        struct DGAlt: Decodable {
            let transcript: String?
            let words: [DGWord]?
        }
        struct DGChannel: Decodable {
            let alternatives: [DGAlt]?
        }
        struct DGResults: Decodable {
            let utterances: [DGUtterance]?
            let channels: [DGChannel]?
        }
        struct DGResp: Decodable {
            let results: DGResults?
        }

        guard let decoded = try? JSONDecoder().decode(DGResp.self, from: data),
              let results = decoded.results else {
            return []
        }

        if let utts = results.utterances, !utts.isEmpty {
            let raw = utts.compactMap { u -> DiarizedUtterance? in
                let txt = u.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !txt.isEmpty else { return nil }
                let label = "\(speakerPrefix)\((u.speaker ?? 0) + 1)"
                return DiarizedUtterance(start: u.start, end: u.end, speaker: label, text: txt)
            }
            if !raw.isEmpty { return mergeDiarizedUtterances(raw) }
        }

        // Fallback: group word-level diarization by speaker ID
        if let words = results.channels?.first?.alternatives?.first?.words, !words.isEmpty {
            var grouped: [DiarizedUtterance] = []
            for w in words {
                let token = (w.punctuated_word ?? w.word ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { continue }
                let spkLabel = "\(speakerPrefix)\((w.speaker ?? 0) + 1)"
                if let last = grouped.last, last.speaker == spkLabel, (w.start - last.end) <= 1.5 {
                    grouped[grouped.count - 1] = DiarizedUtterance(
                        start: last.start,
                        end: max(last.end, w.end),
                        speaker: spkLabel,
                        text: "\(last.text) \(token)"
                    )
                } else {
                    grouped.append(DiarizedUtterance(start: w.start, end: w.end, speaker: spkLabel, text: token))
                }
            }
            return grouped
        }
        return []
    }

    nonisolated static func parseGeminiDiarizedResponse(_ raw: String) -> [DiarizedUtterance]? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            if lines.count >= 3 {
                cleaned = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        struct GemTurn: Decodable {
            let start: Double?
            let end: Double?
            let speaker: String
            let text: String
        }
        if let startIdx = cleaned.firstIndex(of: "["),
           let endIdx = cleaned.lastIndex(of: "]"),
           startIdx < endIdx,
           let jsonData = String(cleaned[startIdx...endIdx]).data(using: .utf8),
           let turns = try? JSONDecoder().decode([GemTurn].self, from: jsonData) {
            let valid = turns.enumerated().compactMap { idx, t -> DiarizedUtterance? in
                let txt = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let spk = t.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !txt.isEmpty else { return nil }
                let st = t.start ?? Double(idx * 5)
                let en = max(st, t.end ?? (st + 3.0))
                return DiarizedUtterance(start: st, end: en, speaker: spk.isEmpty ? "Speaker 1" : spk, text: txt)
            }
            if !valid.isEmpty { return mergeDiarizedUtterances(valid) }
        }

        // Fallback: parse `[MM:SS] Speaker: text` lines
        var fallback: [DiarizedUtterance] = []
        for (idx, line) in cleaned.components(separatedBy: .newlines).enumerated() {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("["), let close = l.firstIndex(of: "]") else { continue }
            let tsStr = String(l[l.index(after: l.startIndex)..<close])
            let rest = l[l.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard let colon = rest.firstIndex(of: ":") else { continue }
            let spk = String(rest[..<colon]).trimmingCharacters(in: .whitespaces)
            let txt = String(rest[rest.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !txt.isEmpty else { continue }
            let parts = tsStr.split(separator: ":").compactMap { Double($0) }
            let sec = parts.count == 2 ? (parts[0] * 60 + parts[1]) : Double(idx * 5)
            fallback.append(DiarizedUtterance(start: sec, end: sec + 2.0, speaker: spk.isEmpty ? "Speaker 1" : spk, text: txt))
        }
        return fallback.isEmpty ? nil : mergeDiarizedUtterances(fallback)
    }

    private func audioContentType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "wav": return "audio/wav"
        case "mp3": return "audio/mpeg"
        case "m4a", "mp4": return "audio/mp4"
        case "ogg": return "audio/ogg"
        case "webm": return "audio/webm"
        case "flac": return "audio/flac"
        default: return "application/octet-stream"
        }
    }

    private func fetchDeepgramDiarizedSegments(
        audioURL: URL,
        apiKey: String,
        model: String,
        glossary: String,
        speakerPrefix: String = "Speaker ",
        includeGlossary: Bool = true
    ) async -> (utterances: [DiarizedUtterance], errorMessage: String?) {
        guard let audioData = try? Data(contentsOf: audioURL), audioData.count > 2048 else {
            return ([], nil)
        }
        let chosenModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "nova-3" : model
        var comps = URLComponents(string: "https://api.deepgram.com/v1/listen")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "model", value: chosenModel),
            URLQueryItem(name: "language", value: "vi"),
            URLQueryItem(name: "diarize", value: "true"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "utterances", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
        ]
        let terms = includeGlossary ? Self.parseGlossaryTerms(glossary).prefix(25) : []
        let paramName = chosenModel.lowercased().hasPrefix("nova-3") ? "keyterm" : "keywords"
        for t in terms {
            items.append(URLQueryItem(name: paramName, value: t))
        }
        comps.queryItems = items
        guard let url = comps.url else {
            return ([], "URL Deepgram không hợp lệ.")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue(audioContentType(for: audioURL), forHTTPHeaderField: "Content-Type")
        req.httpBody = audioData

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return ([], "Phản hồi Deepgram không hợp lệ.")
            }
            guard (200...299).contains(http.statusCode) else {
                let errDetail: String = {
                    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let msg = (obj["err_msg"] ?? obj["message"]) as? String else { return "" }
                    return msg
                }()
                // Retry once cleanly without keyterm/keywords if Deepgram rejects glossary params on vi/nova
                if http.statusCode == 400 && includeGlossary && !terms.isEmpty {
                    return await fetchDeepgramDiarizedSegments(
                        audioURL: audioURL,
                        apiKey: apiKey,
                        model: model,
                        glossary: glossary,
                        speakerPrefix: speakerPrefix,
                        includeGlossary: false
                    )
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    return ([], "Key Deepgram bị từ chối (HTTP \(http.statusCode)) — kiểm tra lại API key.")
                }
                if http.statusCode == 402 {
                    return ([], "Tài khoản Deepgram hết hạn mức (HTTP 402).")
                }
                let suffix = errDetail.isEmpty ? "" : ": \(errDetail)"
                return ([], "Lỗi Deepgram (HTTP \(http.statusCode))\(suffix)")
            }
            let utts = Self.parseDeepgramUtterances(from: data, speakerPrefix: speakerPrefix)
            return (utts, nil)
        } catch {
            return ([], "Lỗi kết nối Deepgram: \(error.localizedDescription)")
        }
    }

    func transcribeWithDeepgramDiarize(
        audioURL: URL,
        apiKey: String,
        model: String = "nova-3",
        glossary: String = ""
    ) async -> String? {
        let res = await fetchDeepgramDiarizedSegments(audioURL: audioURL, apiKey: apiKey, model: model, glossary: glossary)
        if let err = res.errorMessage {
            statusText = err
            return nil
        }
        guard !res.utterances.isEmpty else {
            statusText = "Deepgram không nhận dạng được lời thoại trong file này."
            return nil
        }
        let uniqueSpeakers = Set(res.utterances.map(\.speaker)).count
        applyDiarizedSegments(res.utterances)
        statusText = "Đã tách \(uniqueSpeakers) người nói (\(res.utterances.count) lượt thoại • Deepgram \(model))!"
        return liveTranscript
    }

    /// Hybrid Online Mode: keeps track A (`-mic.wav`) 100% locked to `mySpeakerName`,
    /// while running Deepgram `diarize=true` on track B (`-sys.wav`) to split 2–10+ remote participants!
    func transcribeDualTrackHybridDeepgram(
        mergedURL: URL,
        allowCloud: Bool,
        model: String = "nova-3",
        glossary: String = ""
    ) async -> String? {
        guard allowCloud else {
            statusText = "Bị chặn: Hãy bật 'Cloud OK' cho cuộc họp này trước khi tách đa người nói."
            return nil
        }
        let key = KeychainStore.load(.deepgramAPIKey)
        guard !key.isEmpty else {
            statusText = "Chưa nhập Deepgram API key trong Cài đặt › GODA AI & Bảo mật."
            return nil
        }
        guard let pair = Self.dualTrackURLs(for: mergedURL) else {
            return await transcribeFile(
                url: mergedURL,
                mode: .deepgramDiarize,
                whisperModelPath: "",
                allowCloud: allowCloud,
                deepgramModel: model,
                glossary: glossary
            )
        }

        // Offline shared-mic recording (`-sys.wav` silent): diarize ALL voices on `-mic.wav` as Speaker 1, Speaker 2...
        if Self.isSilentAudioTrack(url: pair.sys) {
            isTranscribing = true
            statusText = "Phát hiện họp trực tiếp chung mic — đang tách đa người nói trên kênh Mic (Deepgram \(model))…"
            defer { isTranscribing = false }
            return await transcribeWithDeepgramDiarize(
                audioURL: pair.mic,
                apiKey: key,
                model: model,
                glossary: glossary
            )
        }

        isTranscribing = true
        statusText = "Đang tách đa người nói 2 kênh (Mic Bạn + Deepgram nhóm bên kia)…"
        defer { isTranscribing = false }

        async let micOut = fetchDeepgramDiarizedSegments(
            audioURL: pair.mic,
            apiKey: key,
            model: model,
            glossary: glossary,
            speakerPrefix: "Bạn"
        )
        async let sysOut = fetchDeepgramDiarizedSegments(
            audioURL: pair.sys,
            apiKey: key,
            model: model,
            glossary: glossary,
            speakerPrefix: "Speaker "
        )
        let (mRes, sRes) = await (micOut, sysOut)

        if mRes.utterances.isEmpty && sRes.utterances.isEmpty,
           let err = mRes.errorMessage ?? sRes.errorMessage {
            statusText = err
            return nil
        }

        let myName = mySpeakerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Bạn" : mySpeakerName
        var combined: [DiarizedUtterance] = []
        for u in mRes.utterances {
            combined.append(DiarizedUtterance(start: u.start, end: u.end, speaker: myName, text: u.text))
        }
        combined.append(contentsOf: sRes.utterances)
        let merged = Self.mergeDiarizedUtterances(combined)
        guard !merged.isEmpty else {
            statusText = "Không nhận dạng được lời thoại trong 2 kênh âm thanh."
            return nil
        }
        let remoteCount = Set(sRes.utterances.map(\.speaker)).count
        applyDiarizedSegments(merged)
        statusText = "Đã tách chuẩn: \(myName) + \(remoteCount) người bên kia (\(merged.count) lượt thoại)!"
        return liveTranscript
    }

    private func applyDiarizedSegments(_ merged: [DiarizedUtterance]) {
        self.segments = merged.map {
            TranscriptSegment(
                id: UUID(),
                speaker: $0.speaker,
                timestampText: formatDuration($0.start),
                text: $0.text,
                isLive: false
            )
        }
        self.liveTranscript = formattedTranscript()
    }

    private func transcribeWithGeminiAudio(
        audioURL: URL,
        apiKey: String,
        model: String = "gemini-2.5-flash",
        glossary: String = ""
    ) async -> String? {
        let chosenModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "gemini-2.5-flash" : model
        guard let audioData = try? Data(contentsOf: audioURL), audioData.count < 18_000_000,
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(chosenModel):generateContent?key=\(apiKey)") else {
            statusText = "File quá lớn (>18MB) hoặc lỗi đọc audio cho Gemini — dùng Deepgram cho file dài hơn."
            return nil
        }
        let mime: String
        switch audioURL.pathExtension.lowercased() {
        case "mp3": mime = "audio/mp3"
        case "wav": mime = "audio/wav"
        case "caf": mime = "audio/x-caf"
        default: mime = "audio/mp4"
        }
        let terms = Self.parseGlossaryTerms(glossary)
        let glossaryHint = terms.isEmpty ? "" : "\nCác tên riêng/từ khóa có thể xuất hiện: \(terms.joined(separator: ", "))."
        let prompt = """
        Hãy chép lại chính xác toàn bộ cuộc họp tiếng Việt và TÁCH RÕ từng người nói (Speaker 1, Speaker 2, Speaker 3...).\(glossaryHint)
        Trả về DUY NHẤT JSON array hợp lệ theo schema (không kèm markdown):
        [{"start": 0.0, "end": 4.2, "speaker": "Speaker 1", "text": "Lời thoại chính xác"}]
        """
        let payload: [String: Any] = [
            "contents": [[
                "parts": [
                    ["text": prompt],
                    ["inline_data": ["mime_type": mime, "data": audioData.base64EncodedString()]],
                ]
            ]],
            "generationConfig": ["responseMimeType": "application/json"]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                statusText = "Phản hồi Gemini Audio không hợp lệ."
                return nil
            }
            guard (200...299).contains(http.statusCode) else {
                let errMsg: String = {
                    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let errObj = obj["error"] as? [String: Any],
                          let msg = errObj["message"] as? String else { return "" }
                    return msg
                }()
                statusText = errMsg.isEmpty
                    ? "Lỗi Gemini Audio API (HTTP \(http.statusCode))."
                    : "Lỗi Gemini Audio API (HTTP \(http.statusCode)): \(errMsg)"
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let text = parts.first?["text"] as? String else {
                statusText = "Không đọc được kết quả từ Gemini Audio."
                return nil
            }
            if let parsed = Self.parseGeminiDiarizedResponse(text), !parsed.isEmpty {
                let uniqueSpeakers = Set(parsed.map(\.speaker)).count
                applyDiarizedSegments(parsed)
                statusText = "Đã tách \(uniqueSpeakers) người nói (\(parsed.count) lượt thoại • Gemini Audio)!"
                return liveTranscript
            }
            statusText = "Đã chép lời xong (Gemini Audio)"
            return text
        } catch {
            statusText = "Lỗi kết nối Gemini Audio: \(error.localizedDescription)"
            return nil
        }
    }

    func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - CoreAudio Transport Inspection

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
