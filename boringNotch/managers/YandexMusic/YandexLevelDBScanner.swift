import Foundation

/// Chromium LevelDB OAuth-token scanner for the Yandex Music desktop client.
///
/// Extraction-only move out of `YandexMusicService`: the scan is expensive (thousands
/// of Snappy window decompressions), runs on a detached utility task and has no
/// dependency on service state, so it can live — and be tested — on its own.
extension YandexMusicService {
    nonisolated static func scanLevelDBForCredentials() -> (token: String, uid: String) {
        let ldbPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/YandexMusic/Local Storage/leveldb")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: ldbPath) else { return ("", "") }

        var foundTokens: [String] = []
        var foundUid: String = ""

        let oauthMarker = Data("oauth".utf8)
        let regex = try? NSRegularExpression(pattern: #""value"\s*:\s*"(y0_[A-Za-z0-9_\-]+)""#)
        let uidRegex = try? NSRegularExpression(pattern: #"uid=(\d{5,15})|"uid"\s*:\s*"?(\d{5,15})"#)

        for file in files.sorted() where file.hasSuffix(".ldb") || file.hasSuffix(".log") {
            let fullPath = (ldbPath as NSString).appendingPathComponent(file)
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)) else { continue }

            if let rawStr = String(data: data, encoding: .isoLatin1), let uidRegex = uidRegex {
                let nsStr = rawStr as NSString
                let matches = uidRegex.matches(in: rawStr, range: NSRange(location: 0, length: nsStr.length))
                for m in matches {
                    if m.range(at: 1).location != NSNotFound {
                        foundUid = nsStr.substring(with: m.range(at: 1))
                    } else if m.range(at: 2).location != NSNotFound {
                        foundUid = nsStr.substring(with: m.range(at: 2))
                    }
                }
            }

            var searchRange = data.startIndex..<data.endIndex
            while let matchRange = data.range(of: oauthMarker, options: [], in: searchRange) {
                searchRange = matchRange.upperBound..<data.endIndex
                let matchPos = matchRange.lowerBound
                let maxBack = min(matchPos, 4096)
                backScan: for back in 10..<maxBack {
                    let start = matchPos - back
                    let end = min(data.count, matchPos + 500)
                    let lower = start - data.startIndex
                    let upper = end - data.startIndex
                    let decompressed = data.withUnsafeBytes { raw -> Data? in
                        guard lower >= 0, upper <= raw.count, lower < upper else { return nil }
                        return SnappyDecompressor.decompress(
                            UnsafeRawBufferPointer(rebasing: raw[lower..<upper])
                        )
                    }
                    if let decompressed,
                       let str = String(data: decompressed, encoding: .utf8),
                       str.contains("y0_"), str.contains("value"),
                       let regex = regex {
                        let nsStr = str as NSString
                        var foundHere = false
                        for m in regex.matches(in: str, range: NSRange(location: 0, length: nsStr.length)) {
                            let tok = nsStr.substring(with: m.range(at: 1))
                            if !foundTokens.contains(tok) {
                                foundTokens.append(tok)
                                foundHere = true
                            }
                        }
                        // This occurrence already yielded a token; stop sliding the
                        // 4,096-byte window (thousands of wasted decompressions).
                        if foundHere { break backScan }
                    }
                }
            }
        }

        return (foundTokens.last ?? "", foundUid)
    }
}
