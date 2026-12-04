//
//  SppFrameAssembler.swift
//  boringNotch
//
//  Incremental Galaxy Buds SPP frame splitter. Reads from a cursor instead of
//  `Data.removeFirst()`, so a long stream of 5+ byte frames costs O(N) instead of
//  O(N²) memmoves, while still resynchronising on garbage and capping the backlog.
//

import Foundation

struct SppFrameAssembler {
    /// A corrupt stream must never grow the buffer without bound.
    let maxBufferSize: Int

    private var buffer = Data()
    /// Number of bytes at the front of `buffer` already consumed.
    private var readOffset = 0
    /// Set by `append` when the backlog exceeded `maxBufferSize` and was dropped.
    private(set) var didResetOnOverflow = false

    init(maxBufferSize: Int = 64 * 1024) {
        self.maxBufferSize = maxBufferSize
    }

    mutating func reset() {
        buffer = Data()
        readOffset = 0
        didResetOnOverflow = false
    }

    mutating func append(_ data: Data) {
        // Drop fully consumed bytes first so the cap applies to the live tail only.
        compact(force: true)
        buffer.append(data)
        didResetOnOverflow = false
        if buffer.count > maxBufferSize {
            buffer = Data()
            readOffset = 0
            didResetOnOverflow = true
        }
    }

    /// Decodes and consumes the next complete frame, or returns `nil` when the buffer
    /// does not yet contain a full frame.
    mutating func nextMessage() -> SppMessage? {
        while available >= 5 {
            let base = buffer.startIndex + readOffset
            let preamble = buffer[base]

            let size: Int
            switch preamble {
            case 0xFE:
                size = Int(buffer[base + 2])
            case 0xFD, 0xFC:
                let header = Int(buffer[base + 1]) | (Int(buffer[base + 2]) << 8)
                size = header & 0x3FF
            default:
                readOffset += 1
                continue
            }

            let frameLength = size + 4
            guard frameLength >= 5 else {
                // Consume a corrupted zero-size preamble instead of wedging the stream.
                readOffset += 1
                continue
            }
            guard available >= frameLength else {
                compact(force: false)
                return nil
            }

            let frame = Data(buffer[base..<(base + frameLength)])
            readOffset += frameLength
            compact(force: false)

            if let message = SppMessage.decode(frame) {
                return message
            }
        }
        compact(force: false)
        return nil
    }

    private var available: Int { buffer.count - readOffset }

    private mutating func compact(force: Bool) {
        guard readOffset > 0 else { return }
        // Compact eagerly after a large consumption, otherwise leave short gaps to
        // avoid copying on every frame.
        if force || readOffset >= 4096 || readOffset * 2 >= buffer.count {
            buffer = Data(buffer.dropFirst(readOffset))
            readOffset = 0
        }
    }
}
