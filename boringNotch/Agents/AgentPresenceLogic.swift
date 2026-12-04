//
//  AgentPresenceLogic.swift
//  boringNotch
//
//  Pure (Foundation-only) logic shared by the app target and the
//  `Packages/BoringNotchCore` test package. Keep this file free of AppKit /
//  SwiftUI / Defaults imports: it is symlinked into the test target.
//

import Foundation

// MARK: - Session Status

/// Status of an agent session. Extracted from `AgentModels.swift` so the state
/// projection below can be unit-tested without SwiftUI. Presentation helpers
/// (`displayLabel`, `statusColor`, `statusIcon`) live in `AgentModels.swift`.
public enum AgentPresenceStatus: String, Codable, Equatable, Sendable, CaseIterable {
    case running = "running"
    case waitingForApproval = "waiting_approval"
    case waitingForAnswer = "waiting_answer"
    case idle = "idle"
    case completed = "completed"
    case error = "error"

    /// Sessions blocked on a human decision.
    public var isPending: Bool {
        self == .waitingForApproval || self == .waitingForAnswer
    }

    /// Sessions that count as "active" for the notch live activity.
    public var isActive: Bool {
        self == .running || isPending
    }
}

// MARK: - Presence Projection

/// Narrow, value-typed projection of `AgentManager`'s aggregate counters.
///
/// `AgentPresence` used to derive these flags by observing `manager.$sessions`.
/// Because `AgentSession` is a reference type, in-place status changes never
/// republished the array, so the closed-notch banner/live activity froze. This
/// snapshot is computed from `@Published` counters instead and is fully testable.
public struct AgentPresenceSnapshot: Equatable, Sendable {
    public let hasActiveSessions: Bool
    public let hasPendingApproval: Bool
    public let pendingApprovalCount: Int

    public static let empty = AgentPresenceSnapshot(
        activeCount: 0,
        pendingCount: 0,
        latestPendingExists: false
    )

    public init(
        hasActiveSessions: Bool,
        hasPendingApproval: Bool,
        pendingApprovalCount: Int
    ) {
        self.hasActiveSessions = hasActiveSessions
        self.hasPendingApproval = hasPendingApproval
        self.pendingApprovalCount = pendingApprovalCount
    }

    /// Mirrors `AgentManager.updateCounts()`: the presence flags are derived from
    /// the manager's aggregate counters, not from the session array identity.
    public init(activeCount: Int, pendingCount: Int, latestPendingExists: Bool = false) {
        let clampedPending = max(0, pendingCount)
        self.hasActiveSessions = activeCount > 0
        self.hasPendingApproval = clampedPending > 0 || latestPendingExists
        self.pendingApprovalCount = clampedPending
    }

    /// Projects a list of raw statuses (used by tests to model a single session
    /// moving through `.running` → `.idle` → `.waitingForApproval` → …).
    public init(statuses: [AgentPresenceStatus]) {
        let pendingCount = statuses.filter(\.isPending).count
        self.hasActiveSessions = statuses.contains(where: \.isActive)
        self.hasPendingApproval = pendingCount > 0
        self.pendingApprovalCount = pendingCount
    }
}

// MARK: - Tool Catalog

/// Tool-name classification shared by `AgentServer` and the generated bridge.
public enum AgentToolCatalog {
    /// Interactive question tools (case-sensitive, matching the CLIs).
    public static let questionNames: Set<String> = ["AskUserQuestion", "ask_question", "ask"]

    /// Read-only tools (lowercased). These must never block on a human decision:
    /// Antigravity IDE Turbo mode cannot be observed from a hook subprocess.
    public static let readOnlyNames: Set<String> = [
        "read_file", "read", "view_file", "view_file_outline", "view_code_item",
        "list_dir", "list_directory", "read_directory", "find_by_name", "find_files",
        "glob", "grep", "grep_search", "search_files", "search_web",
        "read_url_content", "read_terminal", "command_status",
        "read_resource", "list_resources"
    ]

    /// Antigravity's browser tools are read-only by prefix (`browser_get_*`).
    public static let readOnlyPrefixes: [String] = ["browser_get_", "browser_read_"]

    public static func isQuestion(_ toolName: String) -> Bool {
        questionNames.contains(toolName)
    }

    public static func isReadOnly(_ toolName: String) -> Bool {
        let lowercased = toolName.lowercased()
        if readOnlyNames.contains(lowercased) {
            return true
        }
        return readOnlyPrefixes.contains { lowercased.hasPrefix($0) }
    }
}

// MARK: - Antigravity Hook Payload

/// Parsed hook payload with Antigravity (`toolCall`, `workspacePaths`,
/// `conversationId`) and Claude Code (`tool_name`, `tool_input`, `session_id`)
/// field shapes unified.
public struct AgentHookPayload {
    public let eventName: String
    public let sessionId: String?
    public let source: String
    public let cwd: String
    public let toolName: String?
    public let toolInput: [String: Any]?
    public let prompt: String?
    public let isBlocking: Bool?

    public init(json: [String: Any]) {
        let antigravityEvent = json["_antigravity_event"] as? String
        let hookEventName = json["hook_event_name"] as? String
        let eventType = (json["event"] as? [String: Any])?["type"] as? String
        self.eventName = antigravityEvent ?? hookEventName ?? eventType ?? "Unknown"

        self.sessionId = (json["session_id"] as? String)
            ?? (json["conversationId"] as? String)
            ?? (json["session_key"] as? String)
            ?? (json["_session_key"] as? String)

        self.source = (json["_source"] as? String) ?? (json["source"] as? String) ?? "claude"

        if let workspace = (json["workspacePaths"] as? [String])?.first, !workspace.isEmpty {
            self.cwd = workspace
        } else {
            self.cwd = (json["cwd"] as? String)
                ?? (json["working_directory"] as? String)
                ?? ""
        }

        if let toolCall = json["toolCall"] as? [String: Any] {
            self.toolName = toolCall["name"] as? String
            self.toolInput = toolCall["args"] as? [String: Any]
        } else {
            self.toolName = json["tool_name"] as? String
            self.toolInput = json["tool_input"] as? [String: Any]
        }

        self.prompt = (json["prompt"] as? String) ?? (json["lastUserInput"] as? String)
        self.isBlocking = json["_is_blocking"] as? Bool
    }

    /// Antigravity names the command argument `CommandLine`; Claude uses `command`.
    public var command: String? {
        (toolInput?["command"] as? String)
            ?? (toolInput?["CommandLine"] as? String)
            ?? (toolInput?["cmd"] as? String)
    }

    /// Antigravity names the target path `Path` / `TargetFile`; Claude uses `file_path`.
    public var filePath: String? {
        for key in [
            "file_path", "path", "Path", "TargetFile", "AbsolutePath",
            "DirectoryPath", "SearchDirectory"
        ] {
            if let value = toolInput?[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

// MARK: - Antigravity Hooks Configuration

/// Validates the `boring-notch` entry of `~/.gemini/config/hooks.json`.
///
/// The previous check only tested `json["boring-notch"] != nil`, so a disabled
/// (`"enabled": false`) or structurally broken entry still reported "Connected"
/// in Settings and `ensureInstalledIfNeeded()` never repaired it.
public struct AntigravityHooksConfig: Equatable {
    public static let hookKey = "boring-notch"

    public let isEnabled: Bool
    public let preToolUseCommands: [String]

    public init(json: [String: Any]) {
        guard let hook = json[Self.hookKey] as? [String: Any] else {
            self.isEnabled = false
            self.preToolUseCommands = []
            return
        }

        // A missing `enabled` key means enabled (Antigravity's default).
        self.isEnabled = (hook["enabled"] as? Bool ?? true) == true

        var commands: [String] = []
        if let entries = hook["PreToolUse"] as? [[String: Any]] {
            for entry in entries {
                if let command = entry["command"] as? String {
                    commands.append(command)
                }
                if let subHooks = entry["hooks"] as? [[String: Any]] {
                    for subHook in subHooks {
                        if let command = subHook["command"] as? String {
                            commands.append(command)
                        }
                    }
                }
            }
        }
        self.preToolUseCommands = commands
    }

    public var isInstalled: Bool {
        guard isEnabled, !preToolUseCommands.isEmpty else { return false }
        return preToolUseCommands.contains { command in
            command.contains("boring-notch-bridge") || command.contains("boring-notch")
        }
    }

    public static func isInstalled(in json: [String: Any]) -> Bool {
        AntigravityHooksConfig(json: json).isInstalled
    }
}
