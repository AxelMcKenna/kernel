import CoreAudio
import XCTest

final class RecorderRingTests: XCTestCase {
    func testInterleavedCaptureWrapsWithoutReorderingStereoFrames() throws {
        let ring = try XCTUnwrap(recorder_ring_create(4))
        defer { recorder_ring_destroy(ring) }

        push([1, -1, 2, -2, 3, -3], into: ring)
        XCTAssertEqual(read(2, from: ring), [1, -1, 2, -2])
        push([4, -4, 5, -5, 6, -6], into: ring)
        XCTAssertEqual(read(4, from: ring), [3, -3, 4, -4, 5, -5, 6, -6])
        XCTAssertEqual(read(4, from: ring), [])
        XCTAssertFalse(recorder_ring_failed(ring))
    }

    func testPlanarCaptureInterleavesBothChannels() throws {
        let ring = try XCTUnwrap(recorder_ring_create(4))
        defer { recorder_ring_destroy(ring) }
        let input = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(input.unsafeMutablePointer) }
        var left: [Float] = [1, 2]
        var right: [Float] = [-1, -2]
        left.withUnsafeMutableBytes { leftBytes in
            right.withUnsafeMutableBytes { rightBytes in
                input[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(leftBytes.count),
                                       mData: leftBytes.baseAddress)
                input[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rightBytes.count),
                                       mData: rightBytes.baseAddress)
                recorder_ring_push(ring, input.unsafePointer)
            }
        }
        XCTAssertEqual(read(4, from: ring), [1, -1, 2, -2])
    }

    func testOverflowKeepsBufferedAudioAndRejectsSubsequentInput() throws {
        let ring = try XCTUnwrap(recorder_ring_create(2))
        defer { recorder_ring_destroy(ring) }
        push([1, -1, 2, -2], into: ring)
        push([3, -3], into: ring)
        XCTAssertTrue(recorder_ring_failed(ring))
        XCTAssertEqual(read(2, from: ring), [1, -1, 2, -2])
        push([4, -4], into: ring)
        XCTAssertEqual(read(2, from: ring), [])
    }

    private func push(_ samples: [Float], into ring: OpaquePointer) {
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1,
                                       mBuffers: AudioBuffer(mNumberChannels: 2,
                                                             mDataByteSize: UInt32(bytes.count),
                                                             mData: bytes.baseAddress))
            recorder_ring_push(ring, &list)
        }
    }

    private func read(_ frames: Int, from ring: OpaquePointer) -> [Float] {
        var samples = [Float](repeating: 0, count: frames * 2)
        let read = recorder_ring_read(ring, &samples, UInt32(frames))
        return Array(samples.prefix(Int(read) * 2))
    }
}
