import AVFoundation
import CoreAudio
import XCTest

@testable import BoringNotchCore

final class TapMixerRenderTests: XCTestCase {
    private var allocations: [UnsafeMutableRawPointer] = []

    override func tearDown() {
        allocations.forEach { $0.deallocate() }
        allocations.removeAll()
        super.tearDown()
    }

    /// Builds an `AudioBufferList` with one buffer per entry in `channels`.
    /// `samples` is interleaved for a single buffer; for multiple buffers it is
    /// read per channel.
    private func makeList(
        channels: [UInt32],
        frames: Int,
        samples: [Float]? = nil
    ) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: channels.count)
        for (index, channelCount) in channels.enumerated() {
            let byteCount = frames * Int(channelCount) * MemoryLayout<Float>.size
            let raw = UnsafeMutableRawPointer.allocate(
                byteCount: max(byteCount, MemoryLayout<Float>.size),
                alignment: MemoryLayout<Float>.alignment
            )
            raw.initializeMemory(as: UInt8.self, repeating: 0, count: max(byteCount, 1))
            allocations.append(raw)
            list[index].mNumberChannels = channelCount
            list[index].mDataByteSize = UInt32(byteCount)
            list[index].mData = raw
        }
        if let samples, channels.count == 1 {
            let pointer = list[0].mData!.assumingMemoryBound(to: Float.self)
            for (i, value) in samples.enumerated() { pointer[i] = value }
        } else if let samples {
            var offset = 0
            for (index, channelCount) in channels.enumerated() {
                let pointer = list[index].mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<(frames * Int(channelCount)) {
                    pointer[i] = samples[offset + i]
                }
                offset += frames * Int(channelCount)
            }
        }
        return list
    }

    private func floats(_ list: UnsafeMutableAudioBufferListPointer, buffer: Int, count: Int) -> [Float] {
        let pointer = list[buffer].mData!.assumingMemoryBound(to: Float.self)
        return (0..<count).map { pointer[$0] }
    }

    func testSilenceZeroesEveryBuffer() {
        let list = makeList(channels: [2], frames: 4, samples: Array(repeating: 1, count: 8))
        TapMixerRender.silence(list)
        XCTAssertEqual(floats(list, buffer: 0, count: 8), Array(repeating: 0, count: 8))
    }

    func testInterleavedStereoAppliesGain() {
        let input = makeList(channels: [2], frames: 2, samples: [1, -1, 0.5, -0.5])
        let output = makeList(channels: [2], frames: 2)
        TapMixerRender.applyGain(
            input: UnsafePointer(input.unsafeMutablePointer),
            output: output.unsafeMutablePointer,
            gain: 0.5,
            tapChannels: 2
        )
        XCTAssertEqual(floats(output, buffer: 0, count: 4), [0.5, -0.5, 0.25, -0.25])
    }

    func testMonoSourceIsUpmixedToStereo() {
        let input = makeList(channels: [1], frames: 2, samples: [1, -0.5])
        let output = makeList(channels: [2], frames: 2)
        TapMixerRender.applyGain(
            input: UnsafePointer(input.unsafeMutablePointer),
            output: output.unsafeMutablePointer,
            gain: 1,
            tapChannels: 1
        )
        XCTAssertEqual(floats(output, buffer: 0, count: 4), [1, 1, -0.5, -0.5])
    }

    func testStereoSourceIsDownmixedToMono() {
        let input = makeList(channels: [2], frames: 2, samples: [1, 0, -0.5, -0.5])
        let output = makeList(channels: [1], frames: 2)
        TapMixerRender.applyGain(
            input: UnsafePointer(input.unsafeMutablePointer),
            output: output.unsafeMutablePointer,
            gain: 1,
            tapChannels: 2
        )
        XCTAssertEqual(floats(output, buffer: 0, count: 2), [0.5, -0.5])
    }

    func testGainIsClamped() {
        let input = makeList(channels: [1], frames: 1, samples: [1])
        let loud = makeList(channels: [1], frames: 1)
        TapMixerRender.applyGain(
            input: UnsafePointer(input.unsafeMutablePointer),
            output: loud.unsafeMutablePointer,
            gain: 4,
            tapChannels: 1
        )
        XCTAssertEqual(floats(loud, buffer: 0, count: 1), [1])

        let quiet = makeList(channels: [1], frames: 1)
        TapMixerRender.applyGain(
            input: UnsafePointer(input.unsafeMutablePointer),
            output: quiet.unsafeMutablePointer,
            gain: -1,
            tapChannels: 1
        )
        XCTAssertEqual(floats(quiet, buffer: 0, count: 1), [0])
    }

    func testNilPointersAndZeroChannelsAreNoOps() {
        TapMixerRender.applyGain(input: nil, output: nil, gain: 1, tapChannels: 1)

        let output = makeList(channels: [1], frames: 1, samples: [1])
        TapMixerRender.applyGain(
            input: nil,
            output: output.unsafeMutablePointer,
            gain: 1,
            tapChannels: 1
        )
        // Output is silenced even when there is no input.
        XCTAssertEqual(floats(output, buffer: 0, count: 1), [0])

        let input = makeList(channels: [1], frames: 1, samples: [1])
        let second = makeList(channels: [1], frames: 1)
        TapMixerRender.applyGain(
            input: UnsafePointer(input.unsafeMutablePointer),
            output: second.unsafeMutablePointer,
            gain: 1,
            tapChannels: 0
        )
        XCTAssertEqual(floats(second, buffer: 0, count: 1), [0])
    }

    func testNonInterleavedStereoAppliesGainPerChannel() {
        let input = makeList(channels: [1, 1], frames: 2, samples: [1, 0.5, -1, -0.5])
        let output = makeList(channels: [1, 1], frames: 2)
        TapMixerRender.applyGain(
            input: UnsafePointer(input.unsafeMutablePointer),
            output: output.unsafeMutablePointer,
            gain: 0.5,
            tapChannels: 2
        )
        XCTAssertEqual(floats(output, buffer: 0, count: 2), [0.5, 0.25])
        XCTAssertEqual(floats(output, buffer: 1, count: 2), [-0.5, -0.25])
    }
}
