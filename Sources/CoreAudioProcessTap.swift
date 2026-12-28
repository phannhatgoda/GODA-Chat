import AppKit
import AudioToolbox
import CoreAudio
import Foundation

/// Native macOS 14.2+ CoreAudio Process Tap system audio capture
/// (inspired by Fireflies `NSAudioCaptureUsageDescription` — zero `replayd` / zero Screen Recording needed!).
/// - Can isolate ONLY the active call process (e.g., `ZaloCall`, `Zoom`, `Teams`, `Webex`) so YouTube/pings don't leak in!
/// - Falls back gracefully to excluding our own process if no single call PID is matched yet.
/// - Destroys both the private Aggregate Device & Tap cleanly on `stop()` (zero leftover virtual devices!).
@available(macOS 14.2, *)
final class CoreAudioProcessTapCapture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.goda.chat.processtap")
    private let stateLock = NSLock()
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var sampleRate: Double = 48_000
    private var channels: Int = 1
    private var isFloat: Bool = true
    private var isRunning: Bool = false

    private let onMonoFloat: (UnsafePointer<Float>, Int, Double) -> Void
    private(set) var targetDescription: String = "Toàn hệ thống"

    private static let callAppNeedles = [
        "com.vng.zalo.zalocall", "zalocall", "us.zoom.xos", "zoom.us",
        "com.microsoft.teams", "cisco-systems.spark", "com.facebook.archon",
        "com.apple.facetime", "com.apple.avconferenced", "fptchat",
        "com.hnc.discord", "com.tinyspeck.slackmacgap", "telegram"
    ]

    init(onMonoFloat: @escaping (UnsafePointer<Float>, Int, Double) -> Void) {
        self.onMonoFloat = onMonoFloat
    }

    func start() throws {
        stop()

        let myPid = ProcessInfo.processInfo.processIdentifier
        let callObjIDs = Self.findActiveCallAudioProcessObjects()
        let tapDesc: CATapDescription
        if !callObjIDs.isEmpty {
            tapDesc = CATapDescription(monoMixdownOfProcesses: callObjIDs)
            targetDescription = "Cách ly cuộc gọi (\(callObjIDs.count) tiến trình • Mono)"
        } else {
            let myObjIDs = Self.findAudioProcessObjects(matchingPID: myPid)
            tapDesc = CATapDescription(monoGlobalTapButExcludeProcesses: myObjIDs)
            targetDescription = "Chỉ âm thanh hệ thống (Mono • không quay màn hình)"
        }

        let tapUUID = UUID()
        tapDesc.uuid = tapUUID
        tapDesc.name = "GODA MiT Process Tap"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapErr = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
        guard tapErr == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw NSError(domain: "GODACoreAudioTap", code: Int(tapErr), userInfo: [
                NSLocalizedDescriptionKey: "CoreAudio Process Tap không khởi tạo được (mã \(tapErr))."
            ])
        }
        self.tapID = newTapID

        // Always read the actual kAudioTapPropertyUID assigned by coreaudiod
        var realTapUID = tapUUID.uuidString
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID: Unmanaged<CFString>?
        var uidSz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        if AudioObjectGetPropertyData(newTapID, &uidAddr, 0, nil, &uidSz, &cfUID) == noErr,
           let s = cfUID?.takeRetainedValue() as String?, !s.isEmpty {
            realTapUID = s
        }

        // Build a private Aggregate Device wrapping the tap (never visible in System Settings!)
        let aggUID = "com.goda.chat.tapagg.\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "GODA MiT Tap Aggregate",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: realTapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]

        var newAggID = AudioObjectID(kAudioObjectUnknown)
        let aggErr = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAggID)
        guard aggErr == noErr, newAggID != AudioObjectID(kAudioObjectUnknown) else {
            AudioHardwareDestroyProcessTap(newTapID)
            self.tapID = AudioObjectID(kAudioObjectUnknown)
            throw NSError(domain: "GODACoreAudioTap", code: Int(aggErr), userInfo: [
                NSLocalizedDescriptionKey: "Không tạo được thiết bị tổng hợp CoreAudio (mã \(aggErr))."
            ])
        }
        self.aggregateDeviceID = newAggID

        // Read actual tap stream format
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioObjectGetPropertyData(newTapID, &fmtAddr, 0, nil, &asbdSize, &asbd) == noErr, asbd.mSampleRate > 0 {
            self.sampleRate = asbd.mSampleRate
            self.channels = max(1, Int(asbd.mChannelsPerFrame))
            self.isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        }

        let callback = self.onMonoFloat
        let sr = self.sampleRate
        let ch = self.channels
        let floatFlag = self.isFloat

        var newIOProc: AudioDeviceIOProcID?
        let ioErr = AudioDeviceCreateIOProcIDWithBlock(&newIOProc, newAggID, queue) { _, inInputData, _, _, _ in
            guard floatFlag, sr > 0 else { return }
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let first = abl.first, let dataPtr = first.mData, first.mDataByteSize > 0 else { return }

            if abl.count > 1 {
                // Non-interleaved
                let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                guard frames > 0 else { return }
                var mono = [Float](repeating: 0, count: frames)
                let scale = 1.0 / Float(abl.count)
                for b in abl {
                    guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let n = min(frames, Int(b.mDataByteSize) / MemoryLayout<Float>.size)
                    for i in 0..<n { mono[i] += p[i] * scale }
                }
                mono.withUnsafeBufferPointer { bp in
                    if let base = bp.baseAddress { callback(base, frames, sr) }
                }
            } else {
                // Interleaved
                let bufCh = max(1, Int(first.mNumberChannels) > 0 ? Int(first.mNumberChannels) : ch)
                let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                let frames = totalFloats / bufCh
                guard frames > 0 else { return }
                let floats = dataPtr.assumingMemoryBound(to: Float.self)
                if bufCh == 1 {
                    callback(floats, frames, sr)
                } else {
                    var mono = [Float](repeating: 0, count: frames)
                    let scale = 1.0 / Float(bufCh)
                    for i in 0..<frames {
                        var sum: Float = 0
                        for c in 0..<bufCh { sum += floats[i * bufCh + c] }
                        mono[i] = sum * scale
                    }
                    mono.withUnsafeBufferPointer { bp in
                        if let base = bp.baseAddress { callback(base, frames, sr) }
                    }
                }
            }
        }

        guard ioErr == noErr, let proc = newIOProc else {
            stop()
            throw NSError(domain: "GODACoreAudioTap", code: Int(ioErr), userInfo: [
                NSLocalizedDescriptionKey: "Không tạo được IOProc CoreAudio Tap (mã \(ioErr))."
            ])
        }
        self.ioProcID = proc

        let startErr = AudioDeviceStart(newAggID, proc)
        guard startErr == noErr else {
            stop()
            throw NSError(domain: "GODACoreAudioTap", code: Int(startErr), userInfo: [
                NSLocalizedDescriptionKey: "Không bắt đầu được CoreAudio Tap (mã \(startErr))."
            ])
        }
        isRunning = true
    }

    /// Runs `start()` on a background thread with a hard watchdog timeout so a macOS CoreAudio
    /// permission hang or IOProc stall can NEVER freeze the app's UI thread!
    func startWithTimeout(seconds: Double = 2.0) async throws {
        final class StartOnceBox: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Void, Error>?
            private var didTimeout = false

            init(_ continuation: CheckedContinuation<Void, Error>) {
                self.continuation = continuation
            }

            func succeed() -> Bool {
                lock.lock()
                if didTimeout {
                    lock.unlock()
                    return false
                }
                let cont = continuation
                continuation = nil
                lock.unlock()
                cont?.resume()
                return true
            }

            func fail(_ error: Error) {
                lock.lock()
                if didTimeout {
                    lock.unlock()
                    return
                }
                let cont = continuation
                continuation = nil
                lock.unlock()
                cont?.resume(throwing: error)
            }

            func timeout(seconds: Double) {
                lock.lock()
                guard let cont = continuation else {
                    lock.unlock()
                    return
                }
                didTimeout = true
                continuation = nil
                lock.unlock()
                cont.resume(throwing: NSError(domain: "GODACoreAudioTap", code: -999, userInfo: [
                    NSLocalizedDescriptionKey: "CoreAudio Process Tap quá thời gian chờ (\(seconds)s) — chuyển sang ScreenCaptureKit."
                ]))
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = StartOnceBox(cont)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
                box.timeout(seconds: seconds)
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    box.fail(NSError(domain: "GODACoreAudioTap", code: -1, userInfo: [
                        NSLocalizedDescriptionKey: "CoreAudio Process Tap đã bị giải phóng."
                    ]))
                    return
                }
                do {
                    try self.start()
                    if !box.succeed() {
                        // Start returned late after watchdog already timed out — clean up immediately!
                        self.stop()
                    }
                } catch {
                    self.stop()
                    box.fail(error)
                }
            }
        }
    }

    func stop() {
        stateLock.lock()
        let agg = aggregateDeviceID
        let proc = ioProcID
        let tap = tapID
        aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        ioProcID = nil
        tapID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
        stateLock.unlock()

        if agg != AudioObjectID(kAudioObjectUnknown) {
            if let proc {
                _ = AudioDeviceStop(agg, proc)
                _ = AudioDeviceDestroyIOProcID(agg, proc)
            }
            _ = AudioHardwareDestroyAggregateDevice(agg)
        }
        if tap != AudioObjectID(kAudioObjectUnknown) {
            _ = AudioHardwareDestroyProcessTap(tap)
        }
    }

    deinit {
        stop()
    }

    private static func listAllProcessObjects() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.filter { $0 != AudioObjectID(kAudioObjectUnknown) }
    }

    private static func pidOfProcessObject(_ obj: AudioObjectID) -> pid_t {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var sz = UInt32(MemoryLayout<pid_t>.size)
        _ = AudioObjectGetPropertyData(obj, &addr, 0, nil, &sz, &pid)
        return pid
    }

    private static func isProcessOutputRunning(_ obj: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var val: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(obj, &addr, 0, nil, &sz, &val)
        return val != 0
    }

    private static func findAudioProcessObjects(matchingPID targetPID: pid_t) -> [AudioObjectID] {
        listAllProcessObjects().filter { pidOfProcessObject($0) == targetPID }
    }

    private static func findActiveCallAudioProcessObjects() -> [AudioObjectID] {
        let myPid = ProcessInfo.processInfo.processIdentifier
        return listAllProcessObjects().filter { obj in
            let pid = pidOfProcessObject(obj)
            guard pid > 0, pid != myPid, isProcessOutputRunning(obj) else { return false }
            let app = NSRunningApplication(processIdentifier: pid)
            let hay = "\(app?.bundleIdentifier ?? "") \(app?.localizedName ?? "")".lowercased()
            return callAppNeedles.contains(where: { hay.contains($0) })
        }
    }
}
