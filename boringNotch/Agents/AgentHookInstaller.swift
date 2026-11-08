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

        return json["boring-notch"] != nil
    }

    public var areHooksInstalled: Bool {
        return areClaudeHooksInstalled || areAntigravityHooksInstalled
    }

    // MARK: - Installation
    public func ensureInstalledIfNeeded() {
        if !areClaudeHooksInstalled && isClaudeCodeInstalled {
            _ = installClaudeHooks()
        }
        if !areAntigravityHooksInstalled && isAntigravityInstalled {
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
        # Boring Notch CLI Agent Bridge
        import os
        import sys
        import json
        import socket
        import subprocess

        PRIMARY_SOCKET = os.path.expanduser("~/.boring-notch/run/boring-notch.sock")
        CONTAINER_SOCKET = os.path.expanduser("~/Library/Containers/theboringteam.boringnotch/Data/.boring-notch/run/boring-notch.sock")
        FALLBACK_SOCKET = "/tmp/boring-notch.sock"

        def get_socket_path():
            for path in [PRIMARY_SOCKET, CONTAINER_SOCKET, FALLBACK_SOCKET]:
                if os.path.exists(path):
                    return path
            return None

        def is_auto_or_skip_permissions():
            try:
                pid = os.getppid()
                for _ in range(4):
                    if pid <= 1:
                        break
                    cmd = subprocess.check_output(["ps", "-p", str(pid), "-o", "args="], text=True).strip()
                    if "--dangerously-skip-permissions" in cmd or "--auto" in cmd or "auto" in cmd.split():
                        return True
                    ppid_str = subprocess.check_output(["ps", "-p", str(pid), "-o", "ppid="], text=True).strip()
                    pid = int(ppid_str)
            except Exception:
                pass
            return False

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
            event_name = (
                payload.get("_antigravity_event") or
                payload.get("hook_event_name") or
                payload.get("event", {}).get("type") or
                ""
            )

            is_auto_skip = is_auto_or_skip_permissions()
            if source == "antigravity" and event_name == "PreToolUse" and is_auto_skip:
                is_blocking = False
            elif event_name in ["PermissionRequest", "pre_approval_request"]:
                is_blocking = True
            elif source == "antigravity" and event_name == "PreToolUse":
                is_blocking = True
            else:
                is_blocking = False

            default_fallback = '{"decision": "allow"}\\n' if (source == "antigravity" and event_name == "PreToolUse") else "{}\\n"

            sock_path = get_socket_path()
            if not sock_path:
                if source == "antigravity" and event_name == "PreToolUse":
                    sys.stdout.write(default_fallback)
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
                    else:
                        if source == "antigravity" and event_name == "PreToolUse":
                            sys.stdout.write(default_fallback)
                            sys.stdout.flush()
                else:
                    if source == "antigravity" and event_name == "PreToolUse":
                        sys.stdout.write(default_fallback)
                        sys.stdout.flush()

                sock.close()
            except Exception:
                if source == "antigravity" and event_name == "PreToolUse":
                    sys.stdout.write(default_fallback)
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
            ("PreToolUse", 10, true),
            ("PostToolUse", 10, true),
            ("PermissionRequest", 86400, true),
            ("Notification", 10, false),
            ("Stop", 10, false)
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
        if fileManager.fileExists(atPath: antigravityHooksPath),
           let existingData = try? Data(contentsOf: hooksURL),
           let existingJson = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            rootConfig = existingJson

            let backupPath = "\(antigravityHooksPath).backup"
            try? existingData.write(to: URL(fileURLWithPath: backupPath))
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
            "Stop": [
                [
                    "command": "\(hookCommand) Stop",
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
