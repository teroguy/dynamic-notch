//
//  TapMixerRender.swift
//  boringNotch
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//
//  Realtime frame copying/scaling for the CoreAudio process tap IOProc.
//  Split into its own file so the allocation-free rendering math can be unit-tested.
//

import Accelerate
import CoreAudio
import Foundation

// MARK: - Realtime mixer

/// Frame copying/scaling for the tap IOProc. All functions are allocation-free.
enum TapMixerRender {
    @inline(__always)
    static func silence(_ buffers: UnsafeMutableAudioBufferListPointer) {
        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
        }
    }

    /// Scales the tapped stream by `gain` and writes it into the aggregate device's
    /// output buffers. The tap buffer is located by channel count and searched from the
    /// end: devices with built-in mics expose mic input buffers before the tap buffers.
    /// Both interleaved and non-interleaved tap layouts are supported.
    @inline(__always)
    static func applyGain(
        input: UnsafePointer<AudioBufferList>?,
        output: UnsafeMutablePointer<AudioBufferList>?,
        gain: Float,
        tapChannels: UInt32
    ) {
        guard let output else { return }
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)
        // HAL buffers may contain stale frames from a previous cycle: always zero first.
        silence(outBuffers)

        guard let input, tapChannels > 0 else { return }
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let channels = Int(tapChannels)
        guard channels > 0 else { return }
        let gain = max(0, min(1, gain))

        // Locate the tap input: either one interleaved buffer carrying all channels,
        // or `channels` consecutive single-channel (non-interleaved) buffers.
        var candidate = inBuffers.count - 1
        while candidate >= 0 {
            let buffer = inBuffers[candidate]
            if Int(buffer.mNumberChannels) == channels, buffer.mData != nil {
                guard let source = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                guard frames > 0 else { return }

                // Fast path: matching interleaved layout. vDSP keeps the realtime
                // callback vectorized instead of walking sample-by-sample.
                if outBuffers.count == 1 {
                    let out = outBuffers[0]
                    if Int(out.mNumberChannels) == channels,
                       let destination = out.mData?.assumingMemoryBound(to: Float.self) {
                        let availableFrames = Int(out.mDataByteSize)
                            / (MemoryLayout<Float>.size * channels)
                        let scaleCount = min(frames, availableFrames) * channels
                        var scale = gain
                        vDSP_vsmul(source, 1, &scale, destination, 1, vDSP_Length(scaleCount))
                        return
                    }
                }

                render(
                    outBuffers: outBuffers,
                    channels: channels,
                    sourceFrames: frames,
                    gain: gain,
                    sample: { channel, frame in source[frame * channels + channel] }
                )
                return
            }
            candidate -= 1
        }

        guard inBuffers.count >= channels else { return }
        let base = inBuffers.count - channels
        var frameCount = Int.max
        for offset in 0..<channels {
            let buffer = inBuffers[base + offset]
            guard buffer.mNumberChannels == 1, buffer.mData != nil else { return }
            frameCount = min(frameCount, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
        }
        guard frameCount > 0, frameCount != Int.max else { return }
        render(
            outBuffers: outBuffers,
            channels: channels,
            sourceFrames: frameCount,
            gain: gain,
            sample: { channel, frame in
                let buffer = inBuffers[base + channel]
                guard let pointer = buffer.mData?.assumingMemoryBound(to: Float.self) else { return 0 }
                return pointer[frame]
            }
        )
    }

    /// Writes `sourceFrames` frames of a `channels`-wide interleaved stream, accessed
    /// through `sample(channel, frame)`, into every output-buffer layout CoreAudio
    /// can hand us. Allocation-free.
    @inline(__always)
    private static func render(
        outBuffers: UnsafeMutableAudioBufferListPointer,
        channels: Int,
        sourceFrames: Int,
        gain: Float,
        sample: (Int, Int) -> Float
    ) {
        // Common case: one interleaved output buffer.
        if outBuffers.count == 1 {
            let out = outBuffers[0]
            guard let destination = out.mData?.assumingMemoryBound(to: Float.self) else { return }
            let outChannels = max(1, Int(out.mNumberChannels))
            let availableFrames = Int(out.mDataByteSize) / (MemoryLayout<Float>.size * outChannels)
            let frames = min(sourceFrames, availableFrames)

            for frame in 0..<frames {
                if channels == 1 {
                    // Mono source: duplicate into every output channel (upmix).
                    let value = sample(0, frame) * gain
                    for channel in 0..<outChannels {
                        destination[frame * outChannels + channel] = value
                    }
                } else if outChannels == 1 {
                    var sum: Float = 0
                    for channel in 0..<channels {
                        sum += sample(channel, frame)
                    }
                    destination[frame] = (sum / Float(channels)) * gain
                } else {
                    let copiedChannels = min(outChannels, channels)
                    for channel in 0..<copiedChannels {
                        destination[frame * outChannels + channel] = sample(channel, frame) * gain
                    }
                }
            }
            return
        }

        // Non-interleaved output: one buffer per channel.
        if outBuffers.count == channels, outBuffers.allSatisfy({ $0.mNumberChannels == 1 }) {
            for channel in 0..<channels {
                guard let destination = outBuffers[channel].mData?
                    .assumingMemoryBound(to: Float.self) else { continue }
                let availableFrames =
                    Int(outBuffers[channel].mDataByteSize) / MemoryLayout<Float>.size
                let frames = min(sourceFrames, availableFrames)
                for frame in 0..<frames {
                    destination[frame] = sample(channel, frame) * gain
                }
            }
            return
        }

        // Mono source spanning several output buffers: duplicate into each channel.
        if channels == 1 {
            for buffer in outBuffers {
                let bufferChannels = max(1, Int(buffer.mNumberChannels))
                guard let destination = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                    continue
                }
                let availableFrames =
                    Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * bufferChannels)
                let frames = min(sourceFrames, availableFrames)
                for frame in 0..<frames {
                    let value = sample(0, frame) * gain
                    for channel in 0..<bufferChannels {
                        destination[frame * bufferChannels + channel] = value
                    }
                }
            }
            return
        }

        // Fallback: walk buffers sequentially and map channels best-effort.
        var outputChannelOffset = 0
        for buffer in outBuffers {
            let bufferChannels = max(1, Int(buffer.mNumberChannels))
            guard let destination = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                outputChannelOffset += bufferChannels
                continue
            }
            let availableFrames =
                Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * bufferChannels)
            let frames = min(sourceFrames, availableFrames)
            for frame in 0..<frames {
                for channel in 0..<bufferChannels {
                    let sourceChannel = outputChannelOffset + channel
                    if sourceChannel < channels {
                        destination[frame * bufferChannels + channel] =
                            sample(sourceChannel, frame) * gain
                    }
                }
            }
            outputChannelOffset += bufferChannels
        }
    }
}
