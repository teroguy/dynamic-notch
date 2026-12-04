//
//  AgentServer.swift
//  boringNotch
//
//  Created for AI Agent Integration.
//  Lightweight, high-performance UNIX Domain Socket IPC Server.
//

import Foundation
import Defaults

// MARK: - Unix Domain Socket Server
public final class AgentServer {
    public static let shared = AgentServer()

    private var serverFd: Int32 = -1
    private var dispatchSource: DispatchSourceRead?
    private let serverQueue = DispatchQueue(label: "com.theboringteam.boringnotch.agentserver", qos: .userInitiated)
    /// Mutated only while executing on `serverQueue`; read through `isRunning`.
    private var _isRunning = false
    /// Exclusive advisory lock on the PID file, held for the lifetime of the server.
    private var lockFileDescriptor: Int32 = -1

    public static var primarySocketPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.boring-notch/run/boring-notch.sock"
    }

    public static var fallbackSocketPath: String {
        return "/tmp/boring-notch.sock"
    }

    public static var pidFilePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.boring-notch/run/boring-notch.pid"
    }

    private init() {}

    /// Thread-safe view of the server state; the stored flag is only touched on `serverQueue`.
    public var isRunning: Bool {
        serverQueue.sync { _isRunning }
    }

    public func start() {
        var shouldStart = false
        serverQueue.sync {
            guard !_isRunning else { return }
            _isRunning = true
            shouldStart = true
        }
        guard shouldStart else { return }

        serverQueue.async { [weak self] in
            self?.setupSocket()
        }
    }

    public func stop() {
        var shouldStop = false
        serverQueue.sync {
            guard _isRunning else { return }
            _isRunning = false
            shouldStop = true
        }
        guard shouldStop else { return }

        serverQueue.async { [weak self] in
            self?.teardownSocket()
        }
    }

    /// Rolls back the "running" claim and the PID lock after a setup failure;
    /// otherwise every later `start()` is permanently short-circuited.
    private func abortStartup() {
        _isRunning = false
        releaseProcessLock()
    }

    private func setupSocket() {
        let socketPath = AgentServer.primarySocketPath
        let fallbackPath = AgentServer.fallbackSocketPath

        // Ensure ~/.boring-notch/run directory exists
        let runDir = (socketPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: runDir, withIntermediateDirectories: true, attributes: nil)

        // Never clobber a socket that a live instance is serving: probe it first.
        if hasLiveListener(at: socketPath) {
            print("[AgentServer] Another instance is already listening on \(socketPath); not starting")
            _isRunning = false
            return
        }

        // Secondary guard: an exclusive lock on the PID file survives socket-file races.
        guard acquireProcessLock() else {
            print("[AgentServer] Another Boring Notch instance holds \(AgentServer.pidFilePath); not starting")
            _isRunning = false
            return
        }

        // No listener answered, so the files are stale leftovers of a crashed or SIGKILLed run.
        unlink(socketPath)
        unlink(fallbackPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            print("[AgentServer] Failed to create socket: \(errno)")
            abortStartup()
            return
        }

        // Set non-blocking
        let flags = fcntl(fd, F_GETFL, 0)
        if flags != -1 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)

        let maxSunPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        var bindPath = socketPath
        if socketPath.utf8.count >= maxSunPathLen {
            bindPath = fallbackPath
        }

        _ = withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            bindPath.withCString { cstr in
                strncpy(ptr, cstr, maxSunPathLen - 1)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, addrLen)
            }
        }

        guard bindResult == 0 else {
            print("[AgentServer] Failed to bind to \(bindPath): \(errno)")
            close(fd)
            abortStartup()
            return
        }

        guard listen(fd, 32) == 0 else {
            print("[AgentServer] Failed to listen on socket: \(errno)")
            close(fd)
            abortStartup()
            return
        }

        // Create symlink to /tmp/boring-notch.sock if bound to primary path
        if bindPath == socketPath {
            try? FileManager.default.createSymbolicLink(atPath: fallbackPath, withDestinationPath: socketPath)
        }

        // Set permissions to 0700 (owner only)
        chmod(bindPath, 0o700)

        self.serverFd = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: serverQueue)
        source.setEventHandler { [weak self] in
            self?.acceptConnections()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.dispatchSource = source

        print("[AgentServer] Listening on \(bindPath)")
    }

    /// True when something accepts connections at `path` (i.e. the socket is live, not stale).
    private func hasLiveListener(at path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxLen else { return false }
        _ = withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            path.withCString { cstr in
                strncpy(ptr, cstr, maxLen - 1)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, addrLen)
            }
        }
        return result == 0
    }

    /// Takes an exclusive, non-blocking flock on the PID file.
    private func acquireProcessLock() -> Bool {
        let path = AgentServer.pidFilePath
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            // Cannot create the lock file: fall back to the socket probe rather than refusing to run.
            return true
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        ftruncate(fd, 0)
        let pidLine = "\(getpid())\n"
        _ = pidLine.withCString { write(fd, $0, strlen($0)) }
        lockFileDescriptor = fd
        return true
    }

    private func releaseProcessLock() {
        guard lockFileDescriptor >= 0 else { return }
        flock(lockFileDescriptor, LOCK_UN)
        close(lockFileDescriptor)
        lockFileDescriptor = -1
    }

    private func acceptConnections() {
        while _isRunning {
            var clientAddr = sockaddr_un()
            var clientAddrLen = socklen_t(MemoryLayout<sockaddr_un>.size)

            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    accept(serverFd, sa, &clientAddrLen)
                }
            }

            if clientFd < 0 {
                if errno == EWOULDBLOCK || errno == EAGAIN {
                    break
                }
                break
            }

            // Handle client connection in background
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(clientFd)
            }
        }
    }

    private func handleClient(_ clientFd: Int32) {
        // Sockets accepted from a non-blocking listener on macOS inherit O_NONBLOCK.
        // Clear it so SO_RCVTIMEO governs reads instead of failing immediately with EAGAIN.
        let clientFlags = fcntl(clientFd, F_GETFL, 0)
        if clientFlags != -1 {
            _ = fcntl(clientFd, F_SETFL, clientFlags & ~O_NONBLOCK)
        }

        // Read client payload
        var buffer = [UInt8](repeating: 0, count: 65536)
        var receivedData = Data()
        let maxPayload = 1 << 20 // 1 MiB

        // Set read timeout of 10s
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        while true {
            let bytesRead = read(clientFd, &buffer, buffer.count)
            if bytesRead > 0 {
                receivedData.append(buffer, count: bytesRead)
                // Never let a misbehaving client grow this buffer without bound.
                guard receivedData.count <= maxPayload else {
                    print("[AgentServer] Dropping oversized client payload")
                    close(clientFd)
                    return
                }
                // Frame on a newline; only parse when the payload looks complete so
                // every partial read is not re-parsed from scratch.
                if receivedData.last == UInt8(ascii: "\n") {
                    break
                }
                if let last = receivedData.last,
                   last == UInt8(ascii: "}") || last == UInt8(ascii: "]"),
                   (try? JSONSerialization.jsonObject(with: receivedData)) != nil {
                    break
                }
            } else if bytesRead == 0 {
                break
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    // Try parsing what we have
                    if (try? JSONSerialization.jsonObject(with: receivedData)) != nil {
                        break
                    }
                }
                break
            }
        }

        guard !receivedData.isEmpty else {
            close(clientFd)
            return
        }

        guard let jsonObject = try? JSONSerialization.jsonObject(with: receivedData) as? [String: Any] else {
            close(clientFd)
            return
        }

        processMessage(jsonObject, clientFd: clientFd)
    }

    private func processMessage(_ json: [String: Any], clientFd: Int32) {
        // Extract event metadata
        let eventName = (json["_antigravity_event"] as? String)
            ?? (json["hook_event_name"] as? String)
            ?? (json["event"] as? [String: Any])?["type"] as? String
            ?? "Unknown"

        let sessionId = (json["session_id"] as? String)
            ?? (json["conversationId"] as? String)
            ?? (json["session_key"] as? String)
            ?? (json["_session_key"] as? String)
            ?? UUID().uuidString

        let source = (json["_source"] as? String) ?? (json["source"] as? String) ?? "claude"

        // Handle workspace path from Antigravity or standard cwd
        let cwd: String
        if let ws = (json["workspacePaths"] as? [String])?.first, !ws.isEmpty {
            cwd = ws
        } else {
            cwd = (json["cwd"] as? String) ?? (json["working_directory"] as? String) ?? ""
        }

        // Handle toolCall from Antigravity or standard tool_name
        let toolName: String?
        let toolInput: [String: Any]?
        if let toolCall = json["toolCall"] as? [String: Any] {
            toolName = toolCall["name"] as? String
            toolInput = toolCall["args"] as? [String: Any]
        } else {
            toolName = (json["tool_name"] as? String)
            toolInput = (json["tool_input"] as? [String: Any])
        }

        let prompt = (json["prompt"] as? String)
            ?? (json["lastUserInput"] as? String)

        let requireAntigravityApproval = Defaults[.antigravityRequireToolApproval]
        // The bridge computes `_is_blocking` from the exact hook contract and keeps its
        // socket open only when it expects a decision. Trust it when present so the
        // server and bridge can never disagree about whether a reply is coming.
        let bridgeIsBlocking = json["_is_blocking"] as? Bool
        let isQuestionTool = AgentPermissionRequest.questionToolNames.contains(toolName ?? "")
        let isReadOnlyTool = AgentPermissionRequest.readOnlyToolNames.contains(
            (toolName ?? "").lowercased()
        )
        var isPermissionRequest = bridgeIsBlocking
            ?? (eventName == "PermissionRequest" || eventName == "pre_approval_request"
                || (source == "antigravity" && eventName == "PreToolUse" && requireAntigravityApproval))

        // Read-only operations never need a notch approval, even when a stale bridge
        // (or Antigravity's own PreToolUse matcher) claims the request is blocking.
        if isReadOnlyTool && !isQuestionTool {
            isPermissionRequest = false
        }

        // The approval toggle only gates ordinary tool actions. Interactive questions
        // must always reach the notch, even when tool approvals are disabled.
        if source == "antigravity" && eventName == "PreToolUse"
            && !requireAntigravityApproval && !isQuestionTool {
            isPermissionRequest = false
        }

        if isPermissionRequest {
            // Keep connection open and forward to AgentManager
            let pendingConn = AgentPendingConnection(fileDescriptor: clientFd, sessionId: sessionId)

            DispatchQueue.main.async {
                AgentManager.shared.handlePermissionRequest(
                    sessionId: sessionId,
                    source: source,
                    cwd: cwd,
                    toolName: toolName ?? "Tool",
                    toolInput: toolInput,
                    hookEventName: eventName,
                    pendingConnection: pendingConn
                )
            }
        } else {
            // Non-blocking notification event
            DispatchQueue.main.async {
                AgentManager.shared.handleEvent(
                    eventName: eventName,
                    sessionId: sessionId,
                    source: source,
                    cwd: cwd,
                    toolName: toolName,
                    toolInput: toolInput,
                    prompt: prompt,
                    raw: json
                )
            }

            // Acknowledge and close
            let responseText = (source == "antigravity" && eventName == "PreToolUse") ? "{\"decision\":\"allow\"}\n" : "{\"ok\":true}\n"
            let ack = responseText.data(using: .utf8)!
            _ = ack.withUnsafeBytes { write(clientFd, $0.baseAddress, ack.count) }
            close(clientFd)
        }
    }

    private func teardownSocket() {
        if let source = dispatchSource {
            source.cancel()
            dispatchSource = nil
        }
        if serverFd >= 0 {
            close(serverFd)
            serverFd = -1
        }
        unlink(AgentServer.primarySocketPath)
        unlink(AgentServer.fallbackSocketPath)
        releaseProcessLock()
    }

    deinit {
        teardownSocket()
    }
}
