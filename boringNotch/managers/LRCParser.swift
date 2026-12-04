//
//  LRCParser.swift
//  boringNotch
//
//  Pure LRC (timed lyrics) parser, extracted from `MusicManager` so it can be unit-tested.
//

import Foundation

enum LRCParser {
    private static let regex = try? NSRegularExpression(
        pattern: #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,2}))?\]"#
    )

    /// Parses lines of the form `[mm:ss.xx] text` or `[m:ss] text`, sorted by time.
    /// Lines without a valid timestamp or with empty text are skipped.
    static func parse(_ lrc: String) -> [(time: Double, text: String)] {
        var result: [(Double, String)] = []
        guard let regex else { return [] }
        lrc.split(separator: "\n").forEach { lineSub in
            let line = String(lineSub)
            let nsLine = line as NSString
            if let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)) {
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                let csRange = match.range(at: 3)
                let centiStr = csRange.location != NSNotFound ? nsLine.substring(with: csRange) : "0"
                let minutes = Double(minStr) ?? 0
                let seconds = Double(secStr) ?? 0
                let centis = Double(centiStr) ?? 0
                let time = minutes * 60 + seconds + centis / 100.0
                let textStart = match.range.location + match.range.length
                let text = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    result.append((time, text))
                }
            }
        }
        return result.sorted { $0.0 < $1.0 }
    }
}
