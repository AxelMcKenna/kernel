import CoreAudio
import Foundation

// Core Audio is the sole ring producer. Apart from its callback, all session
// work runs on the serial writer queue, including setup and teardown.
final class CaptureSession: @unchecked Sendable {
    struct Status: Sendable {
        var seconds: Double = 0
        var left: Float = 0
        var right: Float = 0
        var hasSignal = false
        var quiet = true
        var completion: Completion?
    }

    struct Completion: Sendable {
        var files: [URL] = []
        var partialFiles: [URL] = []
        var message: String?
        var seconds: Double = 0
    }

    private let queue = DispatchQueue(label: "nz.axelmckrnna.kernel.writer", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var ioStarted = false
    private var ring: AudioRing?
    private var writer: WAVRecording?
    private var timer: DispatchSourceTimer?
    private var activity: (any NSObjectProtocol)?
    private var format = AudioStreamBasicDescription()
    private var samples = [Float](repeating: 0, count: WAVRecording.bufferFrames * 2)
    private var status = Status()
    private var lastSignal: ContinuousClock.Instant?

    static func start(pid: pid_t, folder: URL) async throws -> CaptureSession {
        let session = CaptureSession()
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            session.queue.async {
                do {
                    try session.prepare(pid: pid, folder: folder)
                    ready.resume()
                } catch {
                    session.releaseHardware()
                    _ = session.writer?.finish()
                    ready.resume(throwing: error)
                }
            }
        }
        return session
    }

    func poll() async -> Status {
        await withCheckedContinuation { continuation in
            queue.async {
                let result = self.status
                self.status.left = 0
                self.status.right = 0
                continuation.resume(returning: result)
            }
        }
    }

    func stop(message: String? = nil) async -> Completion {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.finish(message: message, drainPendingAudio: true))
            }
        }
    }

    private func prepare(pid: pid_t, folder: URL) throws {
        var pid = pid
        var process = AudioObjectID(kAudioObjectUnknown)
        var address = Self.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let processStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process
        )
        guard processStatus == noErr, process != kAudioObjectUnknown else {
            throw CaptureError.noAudioProcess
        }

        let description = CATapDescription(stereoMixdownOfProcesses: [process])
        description.name = "Kernel"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(description, &tapID), "Create Rekordbox audio tap")

        format = try currentFormat()
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mBitsPerChannel == 32,
              format.mBytesPerFrame == Self.expectedBytesPerFrame(format),
              format.mFramesPerPacket == 1,
              format.mChannelsPerFrame == 2,
              format.mSampleRate.isFinite,
              format.mSampleRate >= 1,
              format.mSampleRate <= 384_000,
              format.mSampleRate.rounded() == format.mSampleRate else {
            throw CaptureError.unsupportedFormat
        }

        var uid: CFString = "" as CFString
        address = Self.address(kAudioTapPropertyUID)
        size = UInt32(MemoryLayout<CFString>.size)
        try withUnsafeMutablePointer(to: &uid) { pointer in
            try Self.check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, pointer), "Read audio tap ID")
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Kernel Capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: uid, kAudioSubTapDriftCompensationKey: true]
            ]
        ]
        try Self.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "Open capture device")

        guard let ring = AudioRing(capacity: 262_144) else {
            throw CaptureError.file("Couldn’t allocate the audio buffer.")
        }
        self.ring = ring
        writer = try WAVRecording(folder: folder, sampleRate: UInt32(format.mSampleRate))
        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil) { _, input, _, _, _ in
            recorder_ring_push(ring.pointer, input)
        }, "Set up capture")
        guard let ioProc else { throw CaptureError.coreAudio("Set up capture", -1) }
        try Self.check(AudioDeviceStart(aggregateID, ioProc), "Start capture")
        ioStarted = true
        activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Recording a DJ set")

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(40), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.writePendingAudio() }
        self.timer = timer
        timer.resume()
    }

    private func writePendingAudio() {
        do {
            try validateFormat()
            try drain()
            if let ring, recorder_ring_failed(ring.pointer) {
                _ = finish(message: CaptureError.bufferInterrupted.localizedDescription, drainPendingAudio: false)
            }
        } catch {
            _ = finish(message: error.localizedDescription, drainPendingAudio: false)
        }
    }

    private func validateFormat() throws {
        let current = try currentFormat()
        guard current.mSampleRate == format.mSampleRate,
              current.mFormatID == format.mFormatID,
              current.mFormatFlags == format.mFormatFlags,
              current.mBytesPerFrame == format.mBytesPerFrame,
              current.mBitsPerChannel == format.mBitsPerChannel,
              current.mChannelsPerFrame == format.mChannelsPerFrame else {
            throw CaptureError.formatChanged
        }
    }

    private func currentFormat() throws -> AudioStreamBasicDescription {
        var description = AudioStreamBasicDescription()
        var address = Self.address(kAudioTapPropertyFormat)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try Self.check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &description), "Read capture format")
        return description
    }

    private func drain() throws {
        guard let ring, let writer else { return }
        // Limit each pass so sustained capture can't starve Stop or status updates.
        for _ in 0..<32 {
            let frames = samples.withUnsafeMutableBufferPointer {
                recorder_ring_read(ring.pointer, $0.baseAddress, UInt32(WAVRecording.bufferFrames))
            }
            guard frames > 0 else { break }
            let peaks = try writer.append(samples, frames: Int(frames))
            status.left = max(status.left, peaks.left)
            status.right = max(status.right, peaks.right)
            if peaks.left > 0 || peaks.right > 0 {
                lastSignal = .now
            }
        }
        status.seconds = Double(writer.framesWritten) / Double(writer.sampleRate)
        status.hasSignal = writer.hasSignal
        status.quiet = lastSignal.map { $0.duration(to: .now) > .seconds(3) } ?? true
    }

    private func finish(message: String?, drainPendingAudio: Bool) -> Completion {
        if let completion = status.completion { return completion }

        var message = message
        var shouldDrain = drainPendingAudio
        if shouldDrain {
            do {
                try validateFormat()
            } catch {
                shouldDrain = false
                if message == nil { message = error.localizedDescription }
            }
        }

        stopIO()
        if shouldDrain {
            do {
                try drain()
                if let ring, recorder_ring_failed(ring.pointer), message == nil {
                    message = CaptureError.bufferInterrupted.localizedDescription
                }
            } catch {
                message = error.localizedDescription
            }
        }
        releaseHardware()

        if let writer {
            status.seconds = Double(writer.framesWritten) / Double(writer.sampleRate)
        }
        var completion = Completion(message: message, seconds: status.seconds)
        if let files = writer?.finish() {
            completion.files = files.saved
            completion.partialFiles = files.partial
            if let errorMessage = files.errorMessage {
                completion.message = errorMessage
            }
        }
        writer = nil
        status.completion = completion
        return completion
    }

    private func stopIO() {
        timer?.cancel()
        timer = nil
        if let ioProc {
            if ioStarted { _ = AudioDeviceStop(aggregateID, ioProc) }
            _ = AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            self.ioProc = nil
            ioStarted = false
        }
    }

    private func releaseHardware() {
        stopIO()
        if aggregateID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        ring = nil
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private static func expectedBytesPerFrame(_ format: AudioStreamBasicDescription) -> UInt32 {
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        return UInt32(MemoryLayout<Float>.size) * (planar ? 1 : format.mChannelsPerFrame)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw CaptureError.coreAudio(operation, status) }
    }
}

// The I/O block retains this buffer until Core Audio releases the block.
private final class AudioRing {
    let pointer: OpaquePointer

    init?(capacity: UInt32) {
        guard let pointer = recorder_ring_create(capacity) else { return nil }
        self.pointer = pointer
    }

    deinit {
        recorder_ring_destroy(pointer)
    }
}
