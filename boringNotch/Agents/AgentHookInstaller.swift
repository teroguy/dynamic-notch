//
//  AgentHookInstaller.swift
//  boringNotch
//
//  Created for AI Agent Integration.
//  Installs and manages CLI agent hooks (~/.claude/settings.json, bridge executable).
//

import Foundation

public final class AgentHookInstaller {
    public static let shared = AgentHookInstaller()

    /// Bumped whenever the generated bridge script changes. Existing installs are
    /// upgraded automatically instead of keeping a stale script forever.
    public static let bridgeVersion = 5
    private static let bridgeVersionMarker = "# BORING_NOTCH_BRIDGE_VERSION="

    private let fileManager = FileManager.default

    public var binDirectory: String {
        let home = fileManager.homeDirectoryForCurrentUser.path
        return "\(home)/.boring-notch/bin"
    }

    public var bridgeScriptPath: String {
        return "\(binDirectory)/boring-notch-bridge"
    }

    public var claudeSettingsPath: String {
        let home = fileManager.homeDirectoryForCurrentUser.path
        return "\(home)/.claude/settings.json"
    }

    public var antigravityHooksPath: String {
        let home = fileManager.homeDirectoryForCurrentUser.path
        return "\(home)/.gemini/config/hooks.json"
    }

    private init() {}

    // MARK: - Status
    public var isClaudeCodeInstalled: Bool {
        let home = fileManager.homeDirectoryForCurrentUser.path
        let claudeDir = "\(home)/.claude"
        return fileManager.fileExists(atPath: claudeDir)
    }

    public var isAntigravityInstalled: Bool {
        let home = fileManager.homeDirectoryForCurrentUser.path
        let geminiDir = "\(home)/.gemini"
        let agyBin = "\(home)/.local/bin/agy"
        return fileManager.fileExists(atPath: geminiDir) || fileManager.fileExists(atPath: agyBin)
    }

    public var areClaudeHooksInstalled: Bool {
        guard fileManager.fileExists(atPath: bridgeScriptPath) else { return false }
        guard fileManager.fileExists(atPath: claudeSettingsPath) else { return false }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: claudeSettingsPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else {
            return false
        }

        // Check if PermissionRequest hook points to boring-notch
        if let permHooks = hooks["PermissionRequest"] as? [[String: Any]] {
            for entry in permHooks {
                if let subHooks = entry["hooks"] as? [[String: Any]] {
                    for h in subHooks {
                        if let cmd = h["command"] as? String, cmd.contains("boring-notch") {
                            return true
                        }
                    }
                }
            }
        }

        return false
    }

    public var areAntigravityHooksInstalled: Bool {
        guard fileManager.fileExists(atPath: bridgeScriptPath) else { return false }
        guard fileManager.fileExists(atPath: antigravityHooksPath) else { return false }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: antigravityHooksPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }

        // A bare `json["boring-notch"] != nil` reported "Connected" for a disabled
        // (`"enabled": false`) or structurally broken entry, so `ensureInstalledIfNeeded()`
        // never repaired it.
        return AntigravityHooksConfig.isInstalled(in: json)
    }

    public var areHooksInstalled: Bool {
        return areClaudeHooksInstalled || areAntigravityHooksInstalled
    }

    /// Version of the bridge script currently on disk (0 when missing/unversioned).
    public var installedBridgeVersion: Int {
        guard let contents = try? String(contentsOfFile: bridgeScriptPath, encoding: .utf8) else {
            return 0
        }
        for line in contents.split(separator: "\n").prefix(20) {
            if line.hasPrefix(Self.bridgeVersionMarker) {
                return Int(line.dropFirst(Self.bridgeVersionMarker.count)) ?? 0
            }
        }
        return 0
    }

    public var isBridgeCurrent: Bool {
        installedBridgeVersion >= Self.bridgeVersion
    }

    // MARK: - Installation
    public func ensureInstalledIfNeeded() {
        let bridgeOutdated = !isBridgeCurrent
        if isClaudeCodeInstalled && (!areClaudeHooksInstalled || bridgeOutdated) {
            _ = installClaudeHooks()
        }
        if isAntigravityInstalled && (!areAntigravityHooksInstalled || bridgeOutdated) {
            _ = installAntigravityHooks()
        }
    }

    public func installHooks() -> Bool {
        guard createBridgeScript() else { return false }
        var success = true
        if isClaudeCodeInstalled {
            success = configureClaudeSettings() && success
        }
        if isAntigravityInstalled {
            success = configureAntigravityHooks() && success
        }
        return success
    }

    public func installClaudeHooks() -> Bool {
        guard createBridgeScript() else { return false }
        return configureClaudeSettings()
    }

    public func installAntigravityHooks() -> Bool {
        guard createBridgeScript() else { return false }
        return configureAntigravityHooks()
    }

    public func uninstallHooks() -> Bool {
        let claudeRemoved = uninstallClaudeHooks()
        let antigravityRemoved = uninstallAntigravityHooks()
        return claudeRemoved && antigravityRemoved
    }

    public func uninstallClaudeHooks() -> Bool {
        guard fileManager.fileExists(atPath: claudeSettingsPath) else { return true }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: claudeSettingsPath)),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = json["hooks"] as? [String: Any] else {
            return true
        }

        // Filter out boring-notch hooks
        for (event, value) in hooks {
            if let entries = value as? [[String: Any]] {
                let filtered = entries.filter { entry in
                    guard let subHooks = entry["hooks"] as? [[String: Any]] else { return true }
                    return !subHooks.contains(where: { ($0["command"] as? String)?.contains("boring-notch") == true })
                }
                if filtered.isEmpty {
                    hooks.removeValue(forKey: event)
                } else {
                    hooks[event] = filtered
                }
            }
        }

        json["hooks"] = hooks
        if let updatedData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? updatedData.write(to: URL(fileURLWithPath: claudeSettingsPath))
            return true
        }
        return false
    }

    public func uninstallAntigravityHooks() -> Bool {
        guard fileManager.fileExists(atPath: antigravityHooksPath) else { return true }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: antigravityHooksPath)),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return true
        }

        json.removeValue(forKey: "boring-notch")
        if json.isEmpty {
            try? fileManager.removeItem(atPath: antigravityHooksPath)
            return true
        }

        if let updatedData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? updatedData.write(to: URL(fileURLWithPath: antigravityHooksPath))
            return true
        }
        return false
    }

    // MARK: - Bridge Script Generation
    private func createBridgeScript() -> Bool {
        try? fileManager.createDirectory(atPath: binDirectory, withIntermediateDirectories: true, attributes: nil)

        let script = """
        #!/usr/bin/env python3
        # BORING_NOTCH_BRIDGE_VERSION=5
        # Boring Notch CLI Agent Bridge
        import os
        import sys
        import json
        import socket
        import subprocess

        PRIMARY_SOCKET = os.path.expanduser("~/.boring-notch/run/boring-notch.sock")
        CONTAINER_SOCKET = os.path.expanduser("~/Library/Containers/theboringteam.boringnotch/Data/.boring-notch/run/boring-notch.sock")
        FALLBACK_SOCKET = "/tmp/boring-notch.sock"
        ANSWERED_TOOLS_PATH = os.path.expanduser("~/.boring-notch/run/answered_tools")

        QUESTION_TOOLS = {"AskUserQuestion", "ask_question", "ask"}
        # Read-only operations must never block; Antigravity IDE Turbo mode cannot be
        # detected from hook subprocess arguments.
        READ_ONLY_TOOLS = {
            "read_file", "read", "view_file", "view_file_outline", "view_code_item",
            "list_dir", "list_directory", "read_directory", "find_by_name", "find_files",
            "glob", "grep", "grep_search", "search_files", "search_web",
            "read_url_content", "read_terminal", "command_status",
            "read_resource", "list_resources",
        }
        # Antigravity's browser tools are read-only by prefix (`browser_get_*`).
        READ_ONLY_PREFIXES = ("browser_get_", "browser_read_")
        AUTO_FLAGS = {
            "--dangerously-skip-permissions",
            "--yolo",
            "--auto",
            "--auto-approve",
            "--full-auto",
        }

        ANTIGRAVITY_ALLOW = '{"decision": "allow"}\\n'
        CLAUDE_PERMISSION_ALLOW = '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}\\n'

        def get_socket_path():
            for path in [PRIMARY_SOCKET, CONTAINER_SOCKET, FALLBACK_SOCKET]:
                if os.path.exists(path):
                    return path
            return None

        def process_args(pid):
            try:
                return subprocess.check_output(
                    ["ps", "-p", str(pid), "-o", "args="], text=True, timeout=1
                ).strip()
            except Exception:
                return ""

        def is_auto_or_skip_permissions():
            # Only explicit CLI flags count. Matching the bare word "auto" in any
            # ancestor shell falsely disabled approvals for unrelated commands.
            pid = os.getppid()
            for _ in range(5):
                if pid <= 1:
                    break
                if any(arg in AUTO_FLAGS for arg in process_args(pid).split()):
                    return True
                try:
                    ppid_str = subprocess.check_output(
                        ["ps", "-p", str(pid), "-o", "ppid="], text=True, timeout=1
                    ).strip()
                    pid = int(ppid_str)
                except Exception:
                    break
            return False

        def extract_tool_name(payload):
            name = payload.get("tool_name")
            if not name:
                tool_call = payload.get("toolCall")
                if isinstance(tool_call, dict):
                    name = tool_call.get("name")
            return name or ""

        def extract_tool_use_id(payload):
            tool_use_id = (
                payload.get("tool_use_id")
                or payload.get("toolUseId")
                or payload.get("tool_call_id")
            )
            if not tool_use_id:
                tool_call = payload.get("toolCall")
                if isinstance(tool_call, dict):
                    tool_use_id = tool_call.get("id")
            return tool_use_id or ""

        def answered_tool_ids():
            try:
                with open(ANSWERED_TOOLS_PATH, "r", encoding="utf-8") as handle:
                    return {line.strip() for line in handle if line.strip()}
            except Exception:
                return set()

        def record_answered_tool(tool_use_id):
            if not tool_use_id:
                return
            try:
                ordered = []
                try:
                    with open(ANSWERED_TOOLS_PATH, "r", encoding="utf-8") as handle:
                        ordered = [line.strip() for line in handle if line.strip()]
                except Exception:
                    pass
                if tool_use_id in ordered:
                    ordered.remove(tool_use_id)
                ordered.append(tool_use_id)
                os.makedirs(os.path.dirname(ANSWERED_TOOLS_PATH), exist_ok=True)
                with open(ANSWERED_TOOLS_PATH, "w", encoding="utf-8") as handle:
                    for item in ordered[-50:]:
                        handle.write(item + "\\n")
            except Exception:
                pass

        def main():
            # Read input from stdin
            raw_input = sys.stdin.read()
            if not raw_input.strip():
                sys.exit(0)

            try:
                payload = json.loads(raw_input)
            except Exception:
                payload = {"raw": raw_input}

            # Tag source if argument provided
            if len(sys.argv) > 1:
                payload["_source"] = sys.argv[1]
            if len(sys.argv) > 2:
                payload["_antigravity_event"] = sys.argv[2]

            source = payload.get("_source", "")
            event = payload.get("_antigravity_event") or payload.get("hook_event_name")
            if not event:
                event_obj = payload.get("event")
                if isinstance(event_obj, dict):
                    event = event_obj.get("type")
            event = event or ""

            tool_name = extract_tool_name(payload)
            tool_use_id = extract_tool_use_id(payload)
            is_question = tool_name in QUESTION_TOOLS
            lowered_tool_name = tool_name.lower()
            is_read_only = (
                lowered_tool_name in READ_ONLY_TOOLS
                or lowered_tool_name.startswith(READ_ONLY_PREFIXES)
            )
            permission_mode = payload.get("permission_mode")
            is_auto_skip = (
                permission_mode in ("bypassPermissions", "dontAsk")
                or is_auto_or_skip_permissions()
            )

            if is_auto_skip:
                is_blocking = False
            elif event in ("PermissionRequest", "pre_approval_request"):
                # Claude Code may also emit PermissionRequest for AskUserQuestion.
                # Auto-allow only if PreToolUse already took responsibility for this
                # exact tool_use_id; otherwise the question would be silently skipped.
                if is_question and source != "antigravity" and tool_use_id in answered_tool_ids():
                    sys.stdout.write(CLAUDE_PERMISSION_ALLOW)
                    sys.stdout.flush()
                    sys.exit(0)
                is_blocking = True
            elif event == "PreToolUse":
                if is_read_only and not is_question:
                    # Read-only operations must never wait on a human decision.
                    is_blocking = False
                elif source == "antigravity":
                    is_blocking = True
                else:
                    # Intercept questions on PreToolUse: Claude Code's AskUserQuestion
                    # prompt can be answered directly from the notch.
                    is_blocking = is_question
            else:
                is_blocking = False

            # The server trusts this flag instead of guessing, so both sides always
            # agree on whether a socket reply is expected.
            payload["_is_blocking"] = is_blocking

            if is_auto_skip:
                if source == "antigravity":
                    sys.stdout.write(ANTIGRAVITY_ALLOW)
                    sys.stdout.flush()
                    sys.exit(0)
                if event in ("PermissionRequest", "pre_approval_request"):
                    sys.stdout.write(CLAUDE_PERMISSION_ALLOW)
                    sys.stdout.flush()
                    sys.exit(0)

            # Remember which tool_use_ids were answered on PreToolUse so a following
            # PermissionRequest for the same question can be allowed without prompting twice.
            if is_question and event == "PreToolUse":
                record_answered_tool(tool_use_id)

            sock_path = get_socket_path()
            if not sock_path:
                sys.stderr.write("boring-notch-bridge: Boring Notch socket not found; is the app running?\\n")
                if source == "antigravity" and event == "PreToolUse":
                    sys.stdout.write(ANTIGRAVITY_ALLOW)
                    sys.stdout.flush()
                sys.exit(0)

            try:
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                sock.settimeout(86400 if is_blocking else 2)
                sock.connect(sock_path)

                data = json.dumps(payload).encode("utf-8") + b"\\n"
                sock.sendall(data)

                if is_blocking:
                    response = b""
                    while True:
                        chunk = sock.recv(4096)
                        if not chunk:
                            break
                        response += chunk
                        if b"\\n" in chunk:
                            break
                    if response:
                        sys.stdout.write(response.decode("utf-8"))
                        sys.stdout.flush()
                    elif source == "antigravity" and event == "PreToolUse":
                        sys.stdout.write(ANTIGRAVITY_ALLOW)
                        sys.stdout.flush()
                else:
                    if source == "antigravity" and event == "PreToolUse":
                        sys.stdout.write(ANTIGRAVITY_ALLOW)
                        sys.stdout.flush()

                sock.close()
            except Exception as exc:
                sys.stderr.write("boring-notch-bridge: socket error: %s\\n" % exc)
                if source == "antigravity" and event == "PreToolUse":
                    sys.stdout.write(ANTIGRAVITY_ALLOW)
                    sys.stdout.flush()

            sys.exit(0)

        if __name__ == "__main__":
            main()
        """

        guard let data = script.data(using: .utf8) else { return false }
        let scriptURL = URL(fileURLWithPath: bridgeScriptPath)
        do {
            try data.write(to: scriptURL)
            // chmod 755
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bridgeScriptPath)

            // Also create symlink agent-hook
            let agentHookPath = "\(binDirectory)/agent-hook"
            unlink(agentHookPath)
            try? fileManager.createSymbolicLink(atPath: agentHookPath, withDestinationPath: bridgeScriptPath)
            return true
        } catch {
            print("[AgentHookInstaller] Failed to write bridge script: \(error)")
            return false
        }
    }

    // MARK: - Configure Claude settings.json
    private func configureClaudeSettings() -> Bool {
        let settingsURL = URL(fileURLWithPath: claudeSettingsPath)
        let claudeDir = (claudeSettingsPath as NSString).deletingLastPathComponent
        try? fileManager.createDirectory(atPath: claudeDir, withIntermediateDirectories: true, attributes: nil)

        var settings: [String: Any] = [:]
        if fileManager.fileExists(atPath: claudeSettingsPath),
           let existingData = try? Data(contentsOf: settingsURL),
           let existingJson = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            settings = existingJson

            // Create backup
            let backupPath = "\(claudeSettingsPath).backup"
            try? existingData.write(to: URL(fileURLWithPath: backupPath))
        }

        var hooks = (settings["hooks"] as? [String: Any]) ?? [:]
        let hookCommand = "'\(bridgeScriptPath)' claude"

        let events = [
            ("SessionStart", 10, false),
            ("SessionEnd", 10, false),
            ("UserPromptSubmit", 10, false),
            // Questions are intercepted on PreToolUse and can wait for a human answer,
            // so this hook needs the same long timeout as PermissionRequest.
            ("PreToolUse", 86400, true),
            ("PostToolUse", 10, true),
            ("PostToolUseFailure", 10, true),
            ("PermissionRequest", 86400, true),
            ("Notification", 10, false),
            ("Stop", 10, false),
            ("StopFailure", 10, false)
        ]

        for (eventName, timeout, hasMatcher) in events {
            var existingEntries = (hooks[eventName] as? [[String: Any]]) ?? []

            // Remove existing boring-notch hook if any
            existingEntries = existingEntries.filter { entry in
                guard let subHooks = entry["hooks"] as? [[String: Any]] else { return true }
                return !subHooks.contains(where: { ($0["command"] as? String)?.contains("boring-notch") == true })
            }

            var newEntry: [String: Any] = [
                "hooks": [
                    [
                        "command": hookCommand,
                        "timeout": timeout,
                        "type": "command"
                    ]
                ]
            ]
            if hasMatcher {
                newEntry["matcher"] = "*"
            }

            existingEntries.append(newEntry)
            hooks[eventName] = existingEntries
        }

        settings["hooks"] = hooks

        do {
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: settingsURL)
            print("[AgentHookInstaller] Successfully configured Claude Code hooks in \(claudeSettingsPath)")
            return true
        } catch {
            print("[AgentHookInstaller] Failed to write settings.json: \(error)")
            return false
        }
    }

    // MARK: - Configure Antigravity ~/.gemini/config/hooks.json
    private func configureAntigravityHooks() -> Bool {
        let hooksURL = URL(fileURLWithPath: antigravityHooksPath)
        let configDir = (antigravityHooksPath as NSString).deletingLastPathComponent
        try? fileManager.createDirectory(atPath: configDir, withIntermediateDirectories: true, attributes: nil)

        var rootConfig: [String: Any] = [:]
        if fileManager.fileExists(atPath: antigravityHooksPath) {
            // Back up whatever is on disk — even unparseable JSON — before touching a
            // user-owned global config. Valid JSON keeps every unrelated top-level key
            // (e.g. `orca-status`); broken JSON is preserved in the `.backup` file.
            if let existingData = try? Data(contentsOf: hooksURL) {
                let backupPath = "\(antigravityHooksPath).backup"
                try? existingData.write(to: URL(fileURLWithPath: backupPath))
                if let existingJson = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
                    rootConfig = existingJson
                }
            }
        }

        let hookCommand = "'\(bridgeScriptPath)' antigravity"

        // Antigravity hook structure
        let boringNotchHook: [String: Any] = [
            "enabled": true,
            "SessionStart": [
                [
                    "command": "\(hookCommand) SessionStart",
                    "type": "command",
                    "timeout": 10
                ]
            ],
            "PreInvocation": [
                [
                    "command": "\(hookCommand) PreInvocation",
                    "type": "command",
                    "timeout": 10
                ]
            ],
            "PostInvocation": [
                [
                    "command": "\(hookCommand) PostInvocation",
                    "type": "command",
                    "timeout": 10
                ]
            ],
            "PreToolUse": [
                [
                    "matcher": "*",
                    "hooks": [
                        [
                            "command": "\(hookCommand) PreToolUse",
                            "type": "command",
                            "timeout": 86400
                        ]
                    ]
                ]
            ],
            "PostToolUse": [
                [
                    "matcher": "*",
                    "hooks": [
                        [
                            "command": "\(hookCommand) PostToolUse",
                            "type": "command",
                            "timeout": 10
                        ]
                    ]
                ]
            ],
            "PostToolUseFailure": [
                [
                    "matcher": "*",
                    "hooks": [
                        [
                            "command": "\(hookCommand) PostToolUseFailure",
                            "type": "command",
                            "timeout": 10
                        ]
                    ]
                ]
            ],
            "Stop": [
                [
                    "command": "\(hookCommand) Stop",
                    "type": "command",
                    "timeout": 10
                ]
            ],
            "SessionEnd": [
                [
                    "command": "\(hookCommand) SessionEnd",
                    "type": "command",
                    "timeout": 10
                ]
            ]
        ]

        rootConfig["boring-notch"] = boringNotchHook

        do {
            let data = try JSONSerialization.data(withJSONObject: rootConfig, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: hooksURL)
            print("[AgentHookInstaller] Successfully configured Antigravity hooks in \(antigravityHooksPath)")
            return true
        } catch {
            print("[AgentHookInstaller] Failed to write antigravity hooks.json: \(error)")
            return false
        }
    }
}
