import Darwin
import Foundation

/// Owns the parts of one recording. All calls run on the capture writer queue.
final class WAVRecording {
    static let bufferFrames = 8_192

    struct Files {
        var saved: [URL] = []
        var partial: [URL] = []
        var errorMessage: String?
    }

    let sampleRate: UInt32
    private let folder: URL
    private let name: String
    private let partFrameLimit: Int64
    private var current: WAVPart?
    private var sealed: [URL] = []
    private var sealedFrames: Int64 = 0
    private var sealedHasSignal = false

    var framesWritten: Int64 { sealedFrames + (current?.framesWritten ?? 0) }
    var hasSignal: Bool { sealedHasSignal || current?.hasSignal == true }

    init(folder: URL, sampleRate: UInt32, date: Date = .now, partFrameLimit: Int64? = nil) throws {
        self.folder = folder
        self.sampleRate = sampleRate
        self.partFrameLimit = partFrameLimit ?? WAVPart.maxFrames
        precondition(self.partFrameLimit > 0 && self.partFrameLimit <= WAVPart.maxFrames)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let timestamp = formatter.string(from: date)
        let suffix = UUID().uuidString.prefix(8).lowercased()
        name = "DJ Set \(timestamp) \(suffix)"
        current = try openPart()
    }

    func append(_ samples: [Float], frames: Int) throws -> RecorderPeaks {
        precondition(frames > 0 && frames <= Self.bufferFrames && samples.count >= frames * 2)
        return try samples.withUnsafeBufferPointer { samples in
            var peaks = RecorderPeaks()
            var offset = 0
            while offset < frames {
                let part = try writablePart()
                let count = min(frames - offset, Int(partFrameLimit - part.framesWritten))
                let chunk = UnsafeBufferPointer(start: samples.baseAddress! + offset * 2, count: count * 2)
                let partPeaks = try part.append(chunk)
                peaks.left = max(peaks.left, partPeaks.left)
                peaks.right = max(peaks.right, partPeaks.right)
                offset += count
            }
            return peaks
        }
    }

    func finish() -> Files {
        var result = Files()
        guard hasSignal else {
            for url in sealed + [current?.url].compactMap({ $0 }) {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    result.errorMessage = error.localizedDescription
                }
            }
            current = nil
            return result
        }

        let partCount = sealed.count + (current.map { $0.framesWritten > 0 ? 1 : 0 } ?? 0)
        if let part = current {
            do {
                if part.framesWritten > 0 {
                    try sealCurrentPart()
                } else {
                    try FileManager.default.removeItem(at: part.url)
                }
            } catch {
                if part.framesWritten > 0, FileManager.default.fileExists(atPath: part.url.path) {
                    result.partial.append(part.url)
                }
                result.errorMessage = error.localizedDescription
            }
            current = nil
        }

        for (index, temporaryURL) in sealed.enumerated() {
            let label = partCount > 1 ? Self.partLabel(index + 1) : ""
            let finalURL = folder.appendingPathComponent("\(name)\(label).wav")
            do {
                try WAVPart.synchronize(temporaryURL)
                try FileManager.default.moveItem(at: temporaryURL, to: finalURL)
                result.saved.append(finalURL)
            } catch {
                if FileManager.default.fileExists(atPath: temporaryURL.path) {
                    result.partial.append(temporaryURL)
                }
                if result.errorMessage == nil { result.errorMessage = error.localizedDescription }
            }
        }
        return result
    }

    private func writablePart() throws -> WAVPart {
        if let current, current.framesWritten < partFrameLimit { return current }
        try sealCurrentPart()
        let part = try openPart()
        current = part
        return part
    }

    private func openPart() throws -> WAVPart {
        let label = Self.partLabel(sealed.count + 1)
        let url = folder.appendingPathComponent("\(name)\(label).partial.wav")
        return try WAVPart(url: url, sampleRate: sampleRate)
    }

    private func sealCurrentPart() throws {
        guard let part = current else { return }
        try part.seal()
        sealed.append(part.url)
        sealedFrames += part.framesWritten
        sealedHasSignal = sealedHasSignal || part.hasSignal
        current = nil
    }

    private static func partLabel(_ index: Int) -> String {
        " - Part \(String(format: "%02ld", index))"
    }
}

private final class WAVPart {
    private static let bytesPerFrame = 2 * MemoryLayout<Float>.size
    private static let headerSize = 58
    private static let riffOverhead = UInt32(headerSize - 8)
    static let maxFrames = Int64((UInt32.max - riffOverhead) / UInt32(bytesPerFrame))

    let url: URL
    private let sampleRate: UInt32
    private var descriptor: Int32
    private(set) var framesWritten: Int64 = 0
    private(set) var hasSignal = false

    init(url: URL, sampleRate: UInt32) throws {
        self.url = url
        self.sampleRate = sampleRate
        descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.fileError("Create recording") }

        do {
            try writeHeader()
        } catch {
            closeFile()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    deinit {
        closeFile()
    }

    func append(_ samples: UnsafeBufferPointer<Float>) throws -> RecorderPeaks {
        let offset = Int64(Self.headerSize) + framesWritten * Int64(Self.bytesPerFrame)
        var written = 0
        var peaks = RecorderPeaks()
        do {
            defer {
                let completeFrames = written / Self.bytesPerFrame
                framesWritten += Int64(completeFrames)
                peaks = recorder_measure_peaks(samples.baseAddress, UInt32(completeFrames))
                hasSignal = hasSignal || peaks.left > 0 || peaks.right > 0
            }
            // Both supported Mac architectures store Float32 in WAV's little-endian order.
            try Self.write(UnsafeRawBufferPointer(samples), offset: offset, to: descriptor, written: &written)
        }
        return peaks
    }

    func seal() throws {
        let end = Int64(Self.headerSize) + framesWritten * Int64(Self.bytesPerFrame)
        // After a partial write, retain complete stereo frames and trim the incomplete tail.
        guard ftruncate(descriptor, end) == 0 else { throw Self.fileError("Trim recording") }
        try writeHeader()
        closeFile()
    }

    static func synchronize(_ url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw fileError("Open recording for saving") }
        defer { _ = close(descriptor) }
        guard fsync(descriptor) == 0 else { throw fileError("Flush recording") }
    }

    private func closeFile() {
        if descriptor >= 0 {
            _ = close(descriptor)
            descriptor = -1
        }
    }

    private func writeHeader() throws {
        let dataBytes = UInt32(framesWritten * Int64(Self.bytesPerFrame))
        var header = Data("RIFF".utf8)
        header.appendLittleEndian(dataBytes + Self.riffOverhead)
        header.append(contentsOf: "WAVEfmt ".utf8)
        header.appendLittleEndian(UInt32(18))
        header.appendLittleEndian(UInt16(3)) // WAVE_FORMAT_IEEE_FLOAT
        header.appendLittleEndian(UInt16(2))
        header.appendLittleEndian(sampleRate)
        header.appendLittleEndian(sampleRate * UInt32(Self.bytesPerFrame))
        header.appendLittleEndian(UInt16(Self.bytesPerFrame))
        header.appendLittleEndian(UInt16(32))
        header.appendLittleEndian(UInt16(0)) // cbSize
        header.append(contentsOf: "fact".utf8)
        header.appendLittleEndian(UInt32(4))
        header.appendLittleEndian(UInt32(framesWritten))
        header.append(contentsOf: "data".utf8)
        header.appendLittleEndian(dataBytes)
        var written = 0
        try header.withUnsafeBytes {
            try Self.write($0, offset: 0, to: descriptor, written: &written)
        }
    }

    private static func write(_ bytes: UnsafeRawBufferPointer, offset: Int64, to descriptor: Int32,
                              written: inout Int) throws {
        while written < bytes.count {
            let result = pwrite(descriptor, bytes.baseAddress! + written, bytes.count - written,
                                offset + Int64(written))
            if result > 0 {
                written += result
            } else if result == 0 || errno != EINTR {
                throw fileError("Write recording", code: result == 0 ? EIO : errno)
            }
        }
    }

    private static func fileError(_ operation: String, code: Int32 = errno) -> CaptureError {
        .file("\(operation): \(String(cString: strerror(code)))")
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
