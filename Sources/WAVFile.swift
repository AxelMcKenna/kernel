import Darwin
import Foundation

final class WAVFile {
    static let bufferFrames = 8_192
    private static let bytesPerFrame = 6
    private static let headerSize = 44
    private static let maxFrames = Int64((UInt32.max - 36) / UInt32(bytesPerFrame))

    let temporaryURL: URL
    let sampleRate: UInt32
    private let finalURL: URL
    private var descriptor: Int32
    private var encoded = [UInt8](repeating: 0, count: bufferFrames * bytesPerFrame)
    private(set) var framesWritten: Int64 = 0
    private(set) var hasSignal = false

    init(folder: URL, sampleRate: UInt32, date: Date = .now) throws {
        self.sampleRate = sampleRate
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let timestamp = formatter.string(from: date)
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let name = "DJ Set \(timestamp) \(suffix)"
        finalURL = folder.appendingPathComponent("\(name).wav")
        temporaryURL = folder.appendingPathComponent("\(name).partial.wav")
        descriptor = open(temporaryURL.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.fileError("Create recording") }

        do {
            try writeHeader()
        } catch {
            closeFile()
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }

    deinit {
        closeFile()
    }

    func append(_ samples: [Float], frames: Int) throws -> RecorderPeaks {
        precondition(frames >= 0 && frames <= Self.bufferFrames && samples.count >= frames * 2)
        let writableFrames = min(frames, Int(Self.maxFrames - framesWritten))
        guard writableFrames > 0 else { throw CaptureError.wavLimit }

        let peaks = samples.withUnsafeBufferPointer { samples in
            encoded.withUnsafeMutableBufferPointer { bytes in
                recorder_encode_pcm24(samples.baseAddress, bytes.baseAddress, UInt32(writableFrames))
            }
        }
        let offset = Int64(Self.headerSize) + framesWritten * Int64(Self.bytesPerFrame)
        try encoded.withUnsafeBytes { bytes in
            try Self.write(bytes.baseAddress!, count: writableFrames * Self.bytesPerFrame, offset: offset, to: descriptor)
        }
        framesWritten += Int64(writableFrames)
        hasSignal = hasSignal || peaks.left > 0 || peaks.right > 0
        if writableFrames < frames {
            throw CaptureError.wavLimit
        }
        return peaks
    }

    func finish() throws -> URL? {
        guard descriptor >= 0 else { return nil }
        defer { closeFile() }

        guard hasSignal else {
            try FileManager.default.removeItem(at: temporaryURL)
            return nil
        }

        // A failed write can leave an incomplete block at the end of the file.
        let end = Int64(Self.headerSize) + framesWritten * Int64(Self.bytesPerFrame)
        guard ftruncate(descriptor, end) == 0 else { throw Self.fileError("Trim recording") }
        try writeHeader()
        guard fsync(descriptor) == 0 else { throw Self.fileError("Flush recording") }
        try FileManager.default.moveItem(at: temporaryURL, to: finalURL)
        return finalURL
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
        header.appendLittleEndian(dataBytes + 36)
        header.append(contentsOf: "WAVEfmt ".utf8)
        header.appendLittleEndian(UInt32(16))
        header.appendLittleEndian(UInt16(1))
        header.appendLittleEndian(UInt16(2))
        header.appendLittleEndian(sampleRate)
        header.appendLittleEndian(sampleRate * UInt32(Self.bytesPerFrame))
        header.appendLittleEndian(UInt16(Self.bytesPerFrame))
        header.appendLittleEndian(UInt16(24))
        header.append(contentsOf: "data".utf8)
        header.appendLittleEndian(dataBytes)
        try header.withUnsafeBytes { bytes in
            try Self.write(bytes.baseAddress!, count: bytes.count, offset: 0, to: descriptor)
        }
    }

    private static func write(_ bytes: UnsafeRawPointer, count: Int, offset: Int64, to descriptor: Int32) throws {
        var written = 0
        while written < count {
            let result = pwrite(descriptor, bytes + written, count - written, offset + Int64(written))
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
