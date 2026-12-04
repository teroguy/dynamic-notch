import XCTest

@testable import BoringNotchCore

final class AgentPresenceLogicTests: XCTestCase {

    // MARK: - Presence projection (existing session, in-place status changes)

    /// Regression for the `AgentPresence` freeze: a session already in the array
    /// changes `status` without the array republishing. The projection must track
    /// each transition.
    func testExistingSessionStatusTransitionsKeepPresenceLive() {
        func snapshot(_ status: AgentPresenceStatus) -> AgentPresenceSnapshot {
            AgentPresenceSnapshot(statuses: [status])
        }

        var current = snapshot(.running)
        XCTAssertTrue(current.hasActiveSessions)
        XCTAssertFalse(current.hasPendingApproval)
        XCTAssertEqual(current.pendingApprovalCount, 0)

        // 45 s of silence → idle; it stays in `sessions` for up to 600 s.
        current = snapshot(.idle)
        XCTAssertFalse(current.hasActiveSessions)
        XCTAssertFalse(current.hasPendingApproval)

        // A new PreToolUse / handlePermissionRequest on the same session.
        current = snapshot(.waitingForApproval)
        XCTAssertTrue(current.hasActiveSessions)
        XCTAssertTrue(current.hasPendingApproval)
        XCTAssertEqual(current.pendingApprovalCount, 1)

        current = snapshot(.waitingForAnswer)
        XCTAssertTrue(current.hasActiveSessions)
        XCTAssertTrue(current.hasPendingApproval)
        XCTAssertEqual(current.pendingApprovalCount, 1)

        // finalizePendingDecision → running.
        current = snapshot(.running)
        XCTAssertTrue(current.hasActiveSessions)
        XCTAssertFalse(current.hasPendingApproval)
        XCTAssertEqual(current.pendingApprovalCount, 0)
    }

    func testSessionInsertedDirectlyAsWaitingForApproval() {
        let snapshot = AgentPresenceSnapshot(statuses: [.waitingForApproval])
        XCTAssertTrue(snapshot.hasActiveSessions)
        XCTAssertTrue(snapshot.hasPendingApproval)
        XCTAssertEqual(snapshot.pendingApprovalCount, 1)
    }

    func testMultipleSessionsAggregate() {
        let snapshot = AgentPresenceSnapshot(statuses: [
            .running, .waitingForApproval, .waitingForAnswer, .idle, .completed, .error
        ])
        XCTAssertTrue(snapshot.hasActiveSessions)
        XCTAssertTrue(snapshot.hasPendingApproval)
        XCTAssertEqual(snapshot.pendingApprovalCount, 2)
    }

    func testSnapshotFromManagerCounters() {
        XCTAssertEqual(
            AgentPresenceSnapshot(activeCount: 0, pendingCount: 0),
            AgentPresenceSnapshot(hasActiveSessions: false, hasPendingApproval: false, pendingApprovalCount: 0)
        )

        let activeOnly = AgentPresenceSnapshot(activeCount: 2, pendingCount: 0)
        XCTAssertTrue(activeOnly.hasActiveSessions)
        XCTAssertFalse(activeOnly.hasPendingApproval)

        let pending = AgentPresenceSnapshot(activeCount: 2, pendingCount: 1)
        XCTAssertTrue(pending.hasPendingApproval)
        XCTAssertEqual(pending.pendingApprovalCount, 1)

        // A pending session reference without a matching counter is still pending.
        let latestOnly = AgentPresenceSnapshot(
            activeCount: 0,
            pendingCount: 0,
            latestPendingExists: true
        )
        XCTAssertTrue(latestOnly.hasPendingApproval)

        // Defensive: counters must never surface a negative badge count.
        let negative = AgentPresenceSnapshot(activeCount: 0, pendingCount: -3)
        XCTAssertEqual(negative.pendingApprovalCount, 0)
        XCTAssertFalse(negative.hasPendingApproval)
    }

    func testEmptySnapshot() {
        XCTAssertEqual(
            AgentPresenceSnapshot.empty,
            AgentPresenceSnapshot(hasActiveSessions: false, hasPendingApproval: false, pendingApprovalCount: 0)
        )
    }

    // MARK: - Antigravity hooks.json validation

    func testAntigravityHooksInstalledForNestedPreToolUse() {
        let json: [String: Any] = [
            "orca-status": ["enabled": true], // sibling top-level key must be ignored
            "boring-notch": [
                "enabled": true,
                "PreToolUse": [
                    [
                        "matcher": "*",
                        "hooks": [
                            [
                                "command": "'/Users/me/.boring-notch/bin/boring-notch-bridge' antigravity PreToolUse",
                                "type": "command",
                                "timeout": 86400
                            ]
                        ]
                    ]
                ]
            ]
        ]

        XCTAssertTrue(AntigravityHooksConfig.isInstalled(in: json))
        XCTAssertTrue(AntigravityHooksConfig(json: json).isEnabled)
    }

    func testAntigravityHooksRejectsDisabledEntry() {
        let json: [String: Any] = [
            "boring-notch": [
                "enabled": false,
                "PreToolUse": [[
                    "command": "'/Users/me/.boring-notch/bin/boring-notch-bridge' antigravity PreToolUse"
                ]]
            ]
        ]
        XCTAssertFalse(AntigravityHooksConfig.isInstalled(in: json))
    }

    func testAntigravityHooksRejectsMissingPreToolUse() {
        let json: [String: Any] = [
            "boring-notch": ["enabled": true]
        ]
        XCTAssertFalse(AntigravityHooksConfig.isInstalled(in: json))
    }

    func testAntigravityHooksRejectsEmptyPreToolUse() {
        let json: [String: Any] = [
            "boring-notch": ["enabled": true, "PreToolUse": []]
        ]
        XCTAssertFalse(AntigravityHooksConfig.isInstalled(in: json))
    }

    func testAntigravityHooksAcceptsFlatPreToolUseCommand() {
        let json: [String: Any] = [
            "boring-notch": [
                "PreToolUse": [[
                    "command": "'/Users/me/.boring-notch/bin/boring-notch-bridge' antigravity PreToolUse"
                ]]
            ]
        ]
        // Missing `enabled` defaults to true.
        XCTAssertTrue(AntigravityHooksConfig.isInstalled(in: json))
    }

    func testAntigravityHooksRejectsUnrelatedCommand() {
        let json: [String: Any] = [
            "boring-notch": [
                "enabled": true,
                "PreToolUse": [["command": "/usr/bin/some-other-hook"]]
            ]
        ]
        XCTAssertFalse(AntigravityHooksConfig.isInstalled(in: json))
    }

    func testAntigravityHooksRejectsMissingEntry() {
        XCTAssertFalse(AntigravityHooksConfig.isInstalled(in: [:]))
        XCTAssertFalse(AntigravityHooksConfig.isInstalled(in: ["orca-status": ["enabled": true]]))
    }

    // MARK: - Antigravity / Claude payload parsing

    func testAntigravityPreToolUsePayload() {
        let json: [String: Any] = [
            "_source": "antigravity",
            "_antigravity_event": "PreToolUse",
            "conversationId": "conv-42",
            "workspacePaths": ["/Users/me/project"],
            "toolCall": [
                "name": "run_command",
                "args": ["CommandLine": "ls -la", "Path": "/Users/me/project"]
            ],
            "_is_blocking": true
        ]

        let payload = AgentHookPayload(json: json)
        XCTAssertEqual(payload.eventName, "PreToolUse")
        XCTAssertEqual(payload.sessionId, "conv-42")
        XCTAssertEqual(payload.source, "antigravity")
        XCTAssertEqual(payload.cwd, "/Users/me/project")
        XCTAssertEqual(payload.toolName, "run_command")
        XCTAssertEqual(payload.command, "ls -la")
        XCTAssertEqual(payload.filePath, "/Users/me/project")
        XCTAssertEqual(payload.isBlocking, true)
    }

    func testAntigravityTargetFilePathParsing() {
        let json: [String: Any] = [
            "_source": "antigravity",
            "_antigravity_event": "PreToolUse",
            "toolCall": ["name": "view_file", "args": ["TargetFile": "/tmp/Sources/App.swift"]]
        ]

        let payload = AgentHookPayload(json: json)
        XCTAssertEqual(payload.toolName, "view_file")
        XCTAssertEqual(payload.filePath, "/tmp/Sources/App.swift")
        XCTAssertNil(payload.command)
    }

    func testAntigravityAskQuestionPayload() {
        let questions: [[String: Any]] = [[
            "header": "Check",
            "question": "Proceed?",
            "options": [["label": "Yes"], ["label": "No"]],
            "multiSelect": false
        ]]
        let json: [String: Any] = [
            "_source": "antigravity",
            "_antigravity_event": "PreToolUse",
            "toolCall": [
                "name": "ask_question",
                "args": ["questions": questions]
            ]
        ]

        let payload = AgentHookPayload(json: json)
        XCTAssertEqual(payload.toolName, "ask_question")
        XCTAssertTrue(AgentToolCatalog.isQuestion(payload.toolName ?? ""))
        XCTAssertEqual((payload.toolInput?["questions"] as? [[String: Any]])?.count, 1)
        XCTAssertNil(payload.command)
    }

    func testClaudePayloadFallbacks() {
        let json: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "session_id": "session-1",
            "tool_name": "Bash",
            "tool_input": ["command": "npm test"],
            "cwd": "/tmp/project"
        ]

        let payload = AgentHookPayload(json: json)
        XCTAssertEqual(payload.eventName, "PermissionRequest")
        XCTAssertEqual(payload.sessionId, "session-1")
        XCTAssertEqual(payload.source, "claude") // default source
        XCTAssertEqual(payload.cwd, "/tmp/project")
        XCTAssertEqual(payload.command, "npm test")
        XCTAssertNil(payload.filePath)
    }

    func testPayloadDefaultsWhenFieldsMissing() {
        let payload = AgentHookPayload(json: [:])
        XCTAssertEqual(payload.eventName, "Unknown")
        XCTAssertNil(payload.sessionId)
        XCTAssertEqual(payload.source, "claude")
        XCTAssertEqual(payload.cwd, "")
        XCTAssertNil(payload.toolName)
        XCTAssertNil(payload.toolInput)
        XCTAssertNil(payload.isBlocking)
    }

    // MARK: - Read-only tool safety

    func testReadOnlyCatalogRejectsMutatingTools() {
        let mutating = [
            "run_command", "write_to_file", "write_file", "edit_file",
            "replace_file_content", "multi_replace_file_content"
        ]
        for tool in mutating {
            XCTAssertFalse(AgentToolCatalog.isReadOnly(tool), "\(tool) must not be treated as read-only")
        }
    }

    func testReadOnlyCatalogAcceptsSafeTools() {
        let safe = [
            "view_file", "view_file_outline", "view_code_item", "list_dir",
            "grep_search", "find_by_name", "read_url_content", "read_terminal",
            "command_status", "search_web", "read_resource", "list_resources",
            "browser_get_page_content", "BROWSER_GET_CONSOLE_LOGS"
        ]
        for tool in safe {
            XCTAssertTrue(AgentToolCatalog.isReadOnly(tool), "\(tool) should be read-only")
        }
    }

    func testQuestionCatalog() {
        for tool in ["AskUserQuestion", "ask_question", "ask"] {
            XCTAssertTrue(AgentToolCatalog.isQuestion(tool))
        }
        XCTAssertFalse(AgentToolCatalog.isQuestion("run_command"))
    }
}
