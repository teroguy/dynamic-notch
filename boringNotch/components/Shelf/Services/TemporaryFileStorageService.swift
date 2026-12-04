//
//  TemporaryFileStorageService.swift
//  boringNotch
//
//  Created by Alexander on 2025-09-24.
//

import Foundation
import AppKit
import UniformTypeIdentifiers

enum TempFileType {
    case data(Data, suggestedName: String?)
    case text(String)
    case url(URL)
}

class TemporaryFileStorageService {
    static let shared = TemporaryFileStorageService()
    
    // MARK: - Public Interface
    
    /// Creates a temporary file and tracks it for manual cleanup
    func createTempFile(for type: TempFileType) async -> URL? {
        return await withCheckedContinuation { continuation in
            let result = createTempFile(for: type)
            continuation.resume(returning: result)
        }
    }
    
    func removeTemporaryFileIfNeeded(at url: URL) {
        let tempDirectory = URL(fileURLWithPath: NSTemporaryDirectory())

        guard url.path.hasPrefix(tempDirectory.path) else {
            print("Attempted to remove temporary file outside temp directory: \(url.path)")
            return
        }

        let folderURL = url.deletingLastPathComponent()

        do {
            try FileManager.default.removeItem(at: url)
            print("Deleted file: \(url.path)")

            let contents = try FileManager.default.contentsOfDirectory(atPath: folderURL.path)
            if contents.isEmpty {
                try FileManager.default.removeItem(at: folderURL)
                print("Folder was empty, deleted folder: \(folderURL.path)")
            } else {
                print("Folder not deleted — it still contains \(contents.count) item(s).")
            }

        } catch {
            print("Error: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Private Implementation
    
    private func createTempFile(for type: TempFileType) -> URL? {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
        let uuid = UUID().uuidString
        
        switch type {
        case .data(let data, let suggestedName):
            let filename = suggestedName ?? ".dat"
            let dirURL = tempDir.appendingPathComponent(uuid, isDirectory: true)
            let fileURL = dirURL.appendingPathComponent(filename)
            
            do {
                try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                try data.write(to: fileURL)
                return fileURL
            } catch {
                print("Error: \(error)")
                return nil
            }
            
        case .text(let string):
            let filename = "\(uuid).txt"
            let dirURL = tempDir.appendingPathComponent(uuid, isDirectory: true)
            let fileURL = dirURL.appendingPathComponent(filename)
            
            guard let data = string.data(using: .utf8) else {
                print("❌ Failed to convert text to data")
                return nil
            }
            
            do {
                try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                try data.write(to: fileURL)
                return fileURL
            } catch {
                print("Error: \(error)")
                return nil
            }
            
        case .url(let url):
            let filename = "\(url.host ?? uuid).webloc"
            let dirURL = tempDir.appendingPathComponent(uuid, isDirectory: true)
            let fileURL = dirURL.appendingPathComponent(filename)
            
            let weblocContent = createWeblocContent(for: url)
            guard let data = weblocContent.data(using: String.Encoding.utf8) else {
                print("❌ Failed to create webloc data")
                return nil
            }
            
            do {
                try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                try data.write(to: fileURL)
                return fileURL
            } catch {
                print("Error: \(error)")
                return nil
            }
        }
    }
    
    private func createFile(at url: URL, data: Data) -> URL? {
        do {
            try data.write(to: url)
            return url
        } catch {
            print("❌ Failed to create temp file at \(url.path): \(error)")
            return nil
        }
    }
    func createZip(from urls: [URL], suggestedName: String? = nil) async -> URL? {
        // File copies and `/usr/bin/zip` are synchronous and slow; keep them off the
        // main thread entirely.
        await Task.detached(priority: .userInitiated) { [urls, suggestedName] in
            let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            let uuid = UUID().uuidString
            let workingDir = tempDir.appendingPathComponent("zip_\(uuid)", isDirectory: true)

            do {
                try FileManager.default.createDirectory(at: workingDir, withIntermediateDirectories: true)
            } catch {
                print("❌ Failed to create zip working directory: \(error)")
                return nil
            }

            // Single-item optimization: do not copy contents into the working dir.
            if urls.count == 1, let src = urls.first {
                let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let baseName = src.lastPathComponent
                let archiveName = "\(baseName).zip"
                let archiveURL = workingDir.appendingPathComponent(archiveName)
                let parent = src.deletingLastPathComponent()
                // Folders are stored as a top-level entry; files are stored without
                // their parent directories.
                let args = isDir
                    ? ["-r", "-q", archiveURL.path, baseName]
                    : ["-j", "-q", archiveURL.path, baseName]
                if await Self.runZip(arguments: args, currentDirectory: parent) {
                    return archiveURL
                }
                try? FileManager.default.removeItem(at: workingDir)
                return nil
            }

            // Multi-item: copy items into working dir (so their relative structure is preserved), zip, then remove copies.
            for src in urls {
                let dest = workingDir.appendingPathComponent(src.lastPathComponent)
                do {
                    if FileManager.default.fileExists(atPath: dest.path) {
                        // Avoid collision by appending a suffix
                        let unique = "\(UUID().uuidString)_\(src.lastPathComponent)"
                        try FileManager.default.copyItem(at: src, to: workingDir.appendingPathComponent(unique))
                    } else {
                        try FileManager.default.copyItem(at: src, to: dest)
                    }
                } catch {
                    print("⚠️ Failed to copy \(src.path) to working dir: \(error)")
                }
            }

            let archiveName = suggestedName ?? "Archive.zip"
            let archiveURL = workingDir.appendingPathComponent(archiveName)
            let args = ["-r", "-q", archiveURL.path, "."]
            let ok = await Self.runZip(arguments: args, currentDirectory: workingDir)
            if ok {
                // Remove the copied (uncompressed) items so the temp folder contains only the archive
                do {
                    let contents = try FileManager.default.contentsOfDirectory(at: workingDir, includingPropertiesForKeys: nil)
                    for file in contents {
                        if file.standardizedFileURL != archiveURL.standardizedFileURL {
                            try FileManager.default.removeItem(at: file)
                        }
                    }
                } catch {
                    print("⚠️ Failed to cleanup working directory after zip: \(error)")
                }
                return archiveURL
            } else {
                // The zip failed: do not leave the copied working directory behind.
                try? FileManager.default.removeItem(at: workingDir)
                return nil
            }
        }.value
    }

    /// Runs `/usr/bin/zip` and awaits exit through `terminationHandler` instead of
    /// blocking a thread in `waitUntilExit()`.
    private static func runZip(arguments: [String], currentDirectory: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            proc.arguments = arguments
            proc.currentDirectoryURL = currentDirectory
            proc.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus == 0)
            }
            do {
                try proc.run()
            } catch {
                print("❌ Failed to run zip: \(error)")
                proc.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    // MARK: - Content Creation Helpers


    private func createWeblocContent(for url: URL) -> String {
        let escaped = url.absoluteString
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>URL</key>
            <string>\(escaped)</string>
        </dict>
        </plist>
        """
    }
}
