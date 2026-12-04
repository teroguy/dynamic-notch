//
//  MediaChecker.swift
//  boringNotch
//
//  Created by Alexander on 2025-07-26.
//

import Foundation

final class MediaChecker: Sendable {

    enum MediaCheckerError: Error {
        case missingResources
        case processExecutionFailed
        case timeout
    }

    /// Result of the last probe, readable synchronously from nonisolated contexts such
    /// as `Defaults.Keys` initialization, which must not touch the `@MainActor`
    /// `MusicManager` singleton. Guarded by `cacheLock`; `nil` until the probe runs.
    private static let cacheLock = NSLock()
    private static var cachedDeprecation: Bool?

    static var lastKnownDeprecation: Bool? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedDeprecation
    }

    private static func recordDeprecation(_ isDeprecated: Bool) {
        cacheLock.lock()
        cachedDeprecation = isDeprecated
        cacheLock.unlock()
    }

    func checkDeprecationStatus() async throws -> Bool {
        let isDeprecated = try await runDeprecationProbe()
        Self.recordDeprecation(isDeprecated)
        return isDeprecated
    }

    private func runDeprecationProbe() async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            guard let scriptURL = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
                  let nowPlayingTestClientPath = Bundle.main.url(forResource: "MediaRemoteAdapterTestClient", withExtension: nil)?.path,
                  let frameworkPath = Bundle.main.privateFrameworksPath?.appending("/MediaRemoteAdapter.framework")
            else {
                throw MediaCheckerError.missingResources
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = [scriptURL.path, frameworkPath, nowPlayingTestClientPath, "test"]

            do {
                try process.run()
            } catch {
                throw MediaCheckerError.processExecutionFailed
            }

            // Timeout after 10 seconds
            let didExit: Bool = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    process.waitUntilExit()
                    return true
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(10))
                    if process.isRunning {
                        process.terminate()
                    }
                    return false // Timed out
                }
                for try await exited in group {
                    if exited {
                        group.cancelAll()
                        return true
                    }
                }
                throw MediaCheckerError.timeout
            }

            if !didExit {
                throw MediaCheckerError.timeout
            }

            let isDeprecated = process.terminationStatus == 1
            return isDeprecated
        }.value
    }
}
