import AVFoundation
import Foundation
import XCTest
@testable import Kernel

final class WAVFileTests: XCTestCase {
    func testStereoWAVPreservesSampleRateChannelOrderAndFrameCount() throws {
        try withFolder { folder in
            let writer = try WAVFile(folder: folder, sampleRate: 48_000)
            let peak = try writer.append([0.75, -0.25, -0.5, 0.125, 0, 0], frames: 3)
            XCTAssertEqual(peak.left, 0.75)
            XCTAssertEqual(peak.right, 0.25)
            let url = try XCTUnwrap(writer.finish())
            XCTAssertFalse(FileManager.default.fileExists(atPath: writer.temporaryURL.path))

            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.length, 3)
            XCTAssertEqual(file.fileFormat.sampleRate, 48_000)
            XCTAssertEqual(file.fileFormat.channelCount, 2)
            XCTAssertEqual(file.fileFormat.streamDescription.pointee.mBitsPerChannel, 24)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3))
            try file.read(into: buffer)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            XCTAssertEqual(Array(UnsafeBufferPointer(start: channels[0], count: 3)), [0.75, -0.5, 0])
            XCTAssertEqual(Array(UnsafeBufferPointer(start: channels[1], count: 3)), [-0.25, 0.125, 0])
        }
    }

    func testFinalizeKeepsCommittedFramesAndTrimsIncompleteTail() throws {
        try withFolder { folder in
            let writer = try WAVFile(folder: folder, sampleRate: 44_100)
            _ = try writer.append([0.25, 0.75, 0, 0], frames: 2)
            let extra = try FileHandle(forWritingTo: writer.temporaryURL)
            try extra.seekToEnd()
            try extra.write(contentsOf: Data([0xff, 0x01, 0x02]))
            try extra.close()

            let url = try XCTUnwrap(writer.finish())
            XCTAssertEqual(try AVAudioFile(forReading: url).length, 2)
            XCTAssertEqual(try Data(contentsOf: url).count, 44 + 2 * 6)
        }
    }

    func testSilentCaptureProducesNoFile() throws {
        try withFolder { folder in
            let writer = try WAVFile(folder: folder, sampleRate: 48_000)
            _ = try writer.append([0, 0, .nan, .infinity], frames: 2)
            XCTAssertNil(try writer.finish())
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }
    }

    func testIncludesSilenceBetweenSignalAndStop() throws {
        try withFolder { folder in
            let writer = try WAVFile(folder: folder, sampleRate: 48_000)
            _ = try writer.append([0, 0, 0.25, -0.25], frames: 2)
            _ = try writer.append([0, 0, 0, 0], frames: 2)
            let url = try XCTUnwrap(writer.finish())
            XCTAssertEqual(try AVAudioFile(forReading: url).length, 4)
        }
    }

    func testRepeatedRecordingsWithTheSameStartTimeKeepBothFiles() throws {
        try withFolder { folder in
            let start = Date.now
            let first = try WAVFile(folder: folder, sampleRate: 48_000, date: start)
            let second = try WAVFile(folder: folder, sampleRate: 48_000, date: start)
            _ = try first.append([0.125, -0.125], frames: 1)
            _ = try second.append([0.25, -0.25, 0, 0], frames: 2)
            let firstURL = try XCTUnwrap(first.finish())
            let secondURL = try XCTUnwrap(second.finish())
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
            let writer = try WAVFile(folder: folder, sampleRate: sampleRate)
            let frames = Int(sampleRate) * 60 * 60 * 2
            let samples = [Float](repeating: 0.125, count: WAVFile.bufferFrames * 2)
            var remaining = frames
            while remaining > 0 {
                let count = min(remaining, WAVFile.bufferFrames)
                _ = try writer.append(samples, frames: count)
                remaining -= count
            }
            let url = try XCTUnwrap(writer.finish())
            XCTAssertEqual(try AVAudioFile(forReading: url).length, Int64(frames))
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.size] as? NSNumber)?.int64Value, 44 + Int64(frames) * 6)
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
}
