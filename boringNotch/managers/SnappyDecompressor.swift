//
//  SnappyDecompressor.swift
//  boringNotch
//
//  Minimal raw Snappy block decompressor used to read Chromium LevelDB `.ldb`/`.log`
//  records. Operates directly on a byte range so scanning thousands of candidate
//  windows does not allocate a `Data` copy (and then a `[UInt8]` copy) per window.
//

import Foundation

enum SnappyDecompressor {
    /// LevelDB values we care about are tiny; cap the output to avoid a hostile or
    /// corrupt length prefix reserving gigabytes.
    static let maxOutputSize = 262_144

    /// Decompresses a raw Snappy block. Returns `nil` for any malformed input.
    static func decompress(_ bytes: UnsafeRawBufferPointer) -> Data? {
        guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return nil
        }
        let n = bytes.count
        var pos = 0
        var uncompLen = 0
        var shift = 0

        // Uncompressed-length varint.
        while pos < n {
            let b = Int(base[pos])
            pos += 1
            uncompLen |= (b & 0x7f) << shift
            if (b & 0x80) == 0 { break }
            shift += 7
            if shift > 28 { return nil }
        }
        if uncompLen <= 0 || uncompLen > maxOutputSize { return nil }

        var out = [UInt8]()
        out.reserveCapacity(min(uncompLen, 16_384))

        while pos < n && out.count < uncompLen {
            let tag = Int(base[pos])
            pos += 1
            let tagType = tag & 0x03
            if tagType == 0 {
                var length = (tag >> 2) + 1
                if length > 60 {
                    let extra = length - 60
                    if pos + extra > n { return nil }
                    length = 0
                    for i in 0..<extra {
                        length |= Int(base[pos + i]) << (8 * i)
                    }
                    length += 1
                    pos += extra
                }
                if length <= 0 || pos + length > n { return nil }
                out.append(contentsOf: UnsafeBufferPointer(start: base + pos, count: length))
                pos += length
            } else {
                var length = 0
                var offset = 0
                if tagType == 1 {
                    if pos >= n { return nil }
                    length = ((tag >> 2) & 0x07) + 4
                    offset = ((tag & 0xe0) << 3) | Int(base[pos])
                    pos += 1
                } else if tagType == 2 {
                    if pos + 2 > n { return nil }
                    length = (tag >> 2) + 1
                    offset = Int(base[pos]) | (Int(base[pos + 1]) << 8)
                    pos += 2
                } else {
                    if pos + 4 > n { return nil }
                    length = (tag >> 2) + 1
                    offset = Int(base[pos])
                        | (Int(base[pos + 1]) << 8)
                        | (Int(base[pos + 2]) << 16)
                        | (Int(base[pos + 3]) << 24)
                    pos += 4
                }
                if offset <= 0 || offset > out.count { return nil }
                // `offset` can overlap the bytes being written, so copy one at a time.
                out.reserveCapacity(out.count + length)
                for _ in 0..<length {
                    out.append(out[out.count - offset])
                }
            }
        }

        // Match the previous scanner behaviour: a window cut mid-block may stop early,
        // and the partial prefix can still contain the token being searched for.
        return out.isEmpty ? nil : Data(out)
    }

    /// Convenience overload for a whole `Data` value.
    static func decompress(_ data: Data) -> Data? {
        data.withUnsafeBytes { decompress($0) }
    }
}
