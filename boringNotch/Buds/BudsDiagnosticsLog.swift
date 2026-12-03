//
//  BudsDiagnosticsLog.swift
//  boringNotch
//
//  Adapted from vedatkilic/budsy (https://github.com/vedatkilic/budsy), MIT License.
//  Copyright (c) 2025 Vedat Kılıç
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
//  THE SOFTWARE.
//
//

import Foundation
import os

/// Thread-safe in-memory ring buffer for Galaxy Buds connection diagnostics.
/// Kept in memory only; `export` produces a paste-ready report for bug reports.
final class BudsDiagnosticsLog: @unchecked Sendable {
    static let shared = BudsDiagnosticsLog()

    private let capacity = 400
    private let lock = NSLock()
    private var lines: [String] = []
    private let started = Date()
    private let logger = Logger(
        subsystem: "com.theboringteam.boringnotch",
        category: "galaxy-buds"
    )

    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private init() {}

    func log(_ message: @autoclosure () -> String) {
        let text = message()
        logger.notice("\(text, privacy: .public)")

        let line = "[\(formatter.string(from: Date()))] \(text)"
        lock.lock()
        lines.append(line)
        if lines.count > capacity {
            lines.removeFirst(lines.count - capacity)
        }
        lock.unlock()
    }

    func export(deviceSummary: String) -> String {
        lock.lock()
        let body = lines.joined(separator: "\n")
        lock.unlock()

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"

        return """
            Boring Notch \(version) (\(build))
            macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
            Uptime \(Int(Date().timeIntervalSince(started)))s
            \(deviceSummary)

            \(body)
            """
    }

    func clear() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
    }
}
