import AVFoundation
import Foundation
import XCTest
@testable import Kernel

final class WAVFileTests: XCTestCase {
    func testFloatWAVPreservesBitsSampleRateChannelOrderAndFrameCount() throws {
        try withFolder { folder in
            let recording = try WAVRecording(folder: folder, sampleRate: 48_000)
            let samples: [Float] = [1.25, -1.5, Float(sign: .plus, exponent: -40, significand: 1),
                                    Float(0.125).nextUp, -0.0, 0]
            let peak = try recording.append(samples, frames: 3)
            XCTAssertEqual(peak.left, 1.25)
            XCTAssertEqual(peak.right, 1.5)
            let url = try savedFile(recording)
            XCTAssertFalse(url.lastPathComponent.contains(" - Part"))
            XCTAssertEqual(try payloadBits(url), samples.map(\.bitPattern))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [url.lastPathComponent])

            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.length, 3)
            XCTAssertEqual(file.fileFormat.sampleRate, 48_000)
            XCTAssertEqual(file.fileFormat.channelCount, 2)
            let format = file.fileFormat.streamDescription.pointee
            XCTAssertEqual(format.mBitsPerChannel, 32)
            XCTAssertNotEqual(format.mFormatFlags & kAudioFormatFlagIsFloat, 0)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3))
            try file.read(into: buffer)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            XCTAssertEqual(channels[0][0], 1.25)
            XCTAssertEqual(channels[1][0], -1.5)
        }
    }

    func testRolloverPreservesEveryFrameAndOrdersParts() throws {
        try withFolder { folder in
            let recording = try WAVRecording(folder: folder, sampleRate: 48_000, partFrameLimit: 2)
            // Preserve a silent leading part when there is signal anywhere in the recording.
            let samples: [Float] = [0, 0, -0.0, 0, 1.25, -0.125, Float(0.25).nextUp, 0.5, 0, 0]
            let peaks = try recording.append(samples, frames: 5)
            XCTAssertEqual(peaks.left, 1.25)
            XCTAssertEqual(peaks.right, 0.5)
            XCTAssertEqual(recording.framesWritten, 5)
            XCTAssertTrue(recording.hasSignal)

            let result = recording.finish()
            XCTAssertNil(result.errorMessage)
            XCTAssertTrue(result.partial.isEmpty)
            XCTAssertEqual(result.saved.count, 3)
            for (index, url) in result.saved.enumerated() {
                XCTAssertTrue(url.lastPathComponent.hasSuffix(" - Part 0\(index + 1).wav"))
                XCTAssertEqual(try AVAudioFile(forReading: url).length, index == 2 ? 1 : 2)
            }
            XCTAssertEqual(try result.saved.flatMap(payloadBits), samples.map(\.bitPattern))
        }
    }

    func testStoppingOnPartBoundaryDoesNotCreateEmptyWAV() throws {
        try withFolder { folder in
            let recording = try WAVRecording(folder: folder, sampleRate: 48_000, partFrameLimit: 2)
            _ = try recording.append([0.25, 0.5, 0, 0], frames: 2)
            _ = try recording.append([0.5, 0.25, 0, 0], frames: 2)
            let result = recording.finish()
            XCTAssertNil(result.errorMessage)
            XCTAssertEqual(result.saved.count, 2)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
            XCTAssertEqual(try result.saved.map { try AVAudioFile(forReading: $0).length }, [2, 2])
        }
    }

    func testFinalizeTrimsIncompleteTailAndKeepsEarlierPart() throws {
        try withFolder { folder in
            let recording = try WAVRecording(folder: folder, sampleRate: 44_100, partFrameLimit: 1)
            _ = try recording.append([0.25, 0.75, -0.25, -0.75], frames: 2)
            let current = try XCTUnwrap(temporaryFile(in: folder, part: "02"))
            let extra = try FileHandle(forWritingTo: current)
            try extra.seekToEnd()
            try extra.write(contentsOf: Data([0xff, 0x01, 0x02]))
            try extra.close()

            let result = recording.finish()
            XCTAssertNil(result.errorMessage)
            XCTAssertEqual(result.saved.count, 2)
            XCTAssertEqual(try result.saved.map { try AVAudioFile(forReading: $0).length }, [1, 1])
            XCTAssertEqual(try result.saved.map { try Data(contentsOf: $0).count }, [66, 66])
        }
    }

    func testFailedPublishKeepsPartialAndSavesOtherParts() throws {
        try withFolder { folder in
            let recording = try WAVRecording(folder: folder, sampleRate: 48_000, partFrameLimit: 1)
            _ = try recording.append([0.5, -0.5, 0.25, -0.25], frames: 2)
            let first = try XCTUnwrap(temporaryFile(in: folder, part: "01"))
            let occupied = first.deletingPathExtension().deletingPathExtension().appendingPathExtension("wav")
            let original = Data("existing".utf8)
            try original.write(to: occupied)

            let result = recording.finish()
            XCTAssertNotNil(result.errorMessage)
            XCTAssertEqual(result.saved.count, 1)
            XCTAssertEqual(result.partial.map { $0.resolvingSymlinksInPath().path },
                           [first.resolvingSymlinksInPath().path])
            XCTAssertEqual(try Data(contentsOf: occupied), original)
            XCTAssertEqual(try AVAudioFile(forReading: first).length, 1)
            XCTAssertEqual(try payloadBits(first), [Float(0.5).bitPattern, Float(-0.5).bitPattern])
        }
    }

    func testSilentCaptureDiscardsAllParts() throws {
        try withFolder { folder in
            let recording = try WAVRecording(folder: folder, sampleRate: 48_000, partFrameLimit: 1)
            _ = try recording.append([0, -0.0, .nan, .infinity], frames: 2)
            let result = recording.finish()
            XCTAssertNil(result.errorMessage)
            XCTAssertTrue(result.saved.isEmpty)
            XCTAssertTrue(result.partial.isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }
    }

    func testIncludesSilenceBetweenSignalAndStop() throws {
        try withFolder { folder in
            let recording = try WAVRecording(folder: folder, sampleRate: 48_000)
            _ = try recording.append([0, 0, 0.25, -0.25], frames: 2)
            _ = try recording.append([0, 0, 0, 0], frames: 2)
            XCTAssertEqual(try AVAudioFile(forReading: savedFile(recording)).length, 4)
        }
    }

    func testRepeatedRecordingsWithTheSameStartTimeKeepBothFiles() throws {
        try withFolder { folder in
            let start = Date.now
            let first = try WAVRecording(folder: folder, sampleRate: 48_000, date: start)
            let second = try WAVRecording(folder: folder, sampleRate: 48_000, date: start)
            _ = try first.append([0.125, -0.125], frames: 1)
            _ = try second.append([0.25, -0.25, 0, 0], frames: 2)
            let firstURL = try savedFile(first)
            let secondURL = try savedFile(second)
            XCTAssertNotEqual(firstURL, secondURL)
            XCTAssertEqual(try AVAudioFile(forReading: firstURL).length, 1)
            XCTAssertEqual(try AVAudioFile(forReading: secondURL).length, 2)
        }
    }

    func testTwoHourStereoWAVWithFixedSizeWrites() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RECORDER_RUN_LONG_TEST"] == "1",
                          "Set RECORDER_RUN_LONG_TEST=1 to exercise a two-hour WAV.")
        try withFolder { folder in
            let sampleRate: UInt32 = 48_000
            let recording = try WAVRecording(folder: folder, sampleRate: sampleRate)
            let frames = Int(sampleRate) * 60 * 60 * 2
            let samples = [Float](repeating: 0.125, count: WAVRecording.bufferFrames * 2)
            var remaining = frames
            while remaining > 0 {
                let count = min(remaining, WAVRecording.bufferFrames)
                _ = try recording.append(samples, frames: count)
                remaining -= count
            }
            let url = try savedFile(recording)
            XCTAssertEqual(try AVAudioFile(forReading: url).length, Int64(frames))
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.size] as? NSNumber)?.int64Value, 58 + Int64(frames) * 8)
        }
    }

    private func savedFile(_ recording: WAVRecording) throws -> URL {
        let result = recording.finish()
        XCTAssertNil(result.errorMessage)
        XCTAssertTrue(result.partial.isEmpty)
        XCTAssertEqual(result.saved.count, 1)
        return try XCTUnwrap(result.saved.first)
    }

    private func temporaryFile(in folder: URL, part: String) throws -> URL? {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasSuffix(" - Part \(part).partial.wav") }
    }

    private func payloadBits(_ url: URL) throws -> [UInt32] {
        let data = try Data(contentsOf: url)
        return data.withUnsafeBytes { bytes in
            XCTAssertEqual(String(decoding: bytes[38..<42], as: UTF8.self), "fact")
            XCTAssertEqual(String(decoding: bytes[50..<54], as: UTF8.self), "data")
            let dataSize = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 54, as: UInt32.self))
            let frames = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 46, as: UInt32.self))
            XCTAssertEqual(Int(dataSize), bytes.count - 58)
            XCTAssertEqual(dataSize, frames * 8)
            return stride(from: 58, to: bytes.count, by: 4).map {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self))
            }
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
}
