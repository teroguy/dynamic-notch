//
//  AgentManager.swift
//  boringNotch
//
//  Created for AI Agent Integration.
//  Coordinates active AI coding agent sessions, permissions, and question answering.
//

import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

@MainActor
public final class AgentManager: ObservableObject {
    public static let shared = AgentManager()

    @Published public private(set) var sessions: [AgentSession] = []
    @Published public private(set) var activeSessionCount: Int = 0
    @Published public private(set) var pendingApprovalCount: Int = 0
    @Published public private(set) var latestPendingSession: AgentSession?

    private var cancellables = Set<AnyCancellable>()

    private init() {
        // Auto cleanup finished or stale sessions every 15 seconds for crisper idle
        // detection without falsely reaping long-running tool calls.
        Timer.publish(every: 15, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.cleanupStaleSessions()
            }
            .store(in: &cancellables)
    }

    public var hasActiveSessions: Bool {
        activeSessionCount > 0
    }

    public var activeSessions: [AgentSession] {
        sessions.filter { $0.status == .running || $0.status == .waitingForApproval || $0.status == .waitingForAnswer }
    }

    public var primaryActiveSession: AgentSession? {
        // Prioritize sessions needing attention (waiting for approval/answer)
        if let pending = sessions.first(where: { $0.status == .waitingForApproval || $0.status == .waitingForAnswer }) {
            return pending
        }
        return sessions.first(where: { $0.status == .running }) ?? sessions.first
    }

    // MARK: - Event Handling
    public func handleEvent(
        eventName: String,
        sessionId: String,
        source: String,
        cwd: String,
        toolName: String?,
        toolInput: [String: Any]?,
        prompt: String?,
        raw: [String: Any]
    ) {
        let session = getOrCreateSession(id: sessionId, source: source, cwd: cwd)
        session.updatedAt = Date()
        refreshWorkspaceMetadata(for: session, cwd: cwd, eventName: eventName)

        switch eventName {
        case "SessionStart", "on_session_start":
            setRunningIfNotBlocked(session, clearTool: true)
            session.terminalAppName = detectCurrentTerminalApp()

        case "UserPromptSubmit", "pre_llm_call":
            setRunningIfNotBlocked(session, clearTool: true)
            if let p = prompt ?? raw["user_message"] as? String {
                session.lastPrompt = p
            }

        case "PreToolUse", "pre_tool_call":
            if let t = toolName ?? raw["tool_name"] as? String {
                setRunningIfNotBlocked(
                    session,
                    toolDisplay: formatToolDisplay(toolName: t, input: toolInput)
                )
            } else {
                setRunningIfNotBlocked(session)
            }

        case "PostToolUse", "post_tool_call",
             "PostToolUseFailure", "post_tool_call_failure":
            setRunningIfNotBlocked(session, clearTool: true)

        case "Stop", "StopFailure", "on_session_finalize":
            // Terminal lifecycle event: allowed to clear a blocked decision.
            session.status = (eventName == "StopFailure") ? .error : .idle
            session.currentTool = nil
            session.pendingPermission = nil
            session.pendingHookEventName = nil
            session.rawToolInput = nil
            session.closeAllPendingConnections()

        case "SessionEnd", "on_session_end":
            let isError = (raw["interrupted"] as? Bool == true) || (raw["reason"] as? String == "error")
            session.status = isError ? .error : .completed
            session.currentTool = nil
            session.pendingPermission = nil
            session.pendingHookEventName = nil
            session.rawToolInput = nil
            session.closeAllPendingConnections()

        case "PreInvocation", "pre_invocation":
            // Antigravity fires this before each model invocation. It is a lifecycle ping,
            // not a permission gate, so only refresh the session state.
            setRunningIfNotBlocked(session)
            if session.pendingPermission == nil, session.currentTool == nil {
                session.currentTool = "Thinking..."
            }
            if let p = prompt ?? raw["prompt"] as? String, !p.isEmpty {
                session.lastPrompt = p
            }

        case "PostInvocation", "post_invocation":
            // The model turn ended. Leave the session running: a PreToolUse may follow.
            if session.pendingPermission == nil {
                session.status = .running
                if session.currentTool == "Thinking..." {
                    session.currentTool = nil
                }
            }

        case "Notification":
            // idle_prompt is the CLI's explicit "waiting for the user" signal.
            let notificationType = (raw["notification_type"] as? String) ?? ""
            if notificationType == "idle_prompt" && session.pendingPermission == nil {
                session.status = .idle
                session.currentTool = nil
            }

        default:
            print("[AgentManager] Unhandled agent event: \(eventName)")
        }

        updateCounts()
    }

    // MARK: - Permission & Question Requests
    public func handlePermissionRequest(
        sessionId: String,
        source: String,
        cwd: String,
        toolName: String,
        toolInput: [String: Any]?,
        hookEventName: String = "PermissionRequest",
        pendingConnection: AgentPendingConnection
    ) {
        let session = getOrCreateSession(id: sessionId, source: source, cwd: cwd)
        session.updatedAt = Date()

        let isQuestion = AgentPermissionRequest.questionToolNames.contains(toolName)
        var questions: [AgentQuestion]?

        if isQuestion, let input = toolInput {
            questions = parseQuestions(from: input)
        }

        // Antigravity names the same fields differently (`CommandLine`, `Path`).
        let command = (toolInput?["command"] as? String)
            ?? (toolInput?["CommandLine"] as? String)
            ?? (toolInput?["cmd"] as? String)
        let filePath = (toolInput?["file_path"] as? String)
            ?? (toolInput?["path"] as? String)
            ?? (toolInput?["Path"] as? String)
        let desc = (toolInput?["description"] as? String)

        let permissionReq = AgentPermissionRequest(
            toolName: toolName,
            command: command,
            filePath: filePath,
            description: desc,
            questions: questions,
            rawInput: nil,
            timestamp: Date()
        )

        let targetStatus: AgentSessionStatus = isQuestion ? .waitingForAnswer : .waitingForApproval
        let targetTool = isQuestion ? "Answering Question" : "Approval: \(toolName)"

        if session.pendingConnection != nil || session.pendingPermission != nil {
            session.pendingRequestQueue.append(PendingAgentRequest(
                permission: permissionReq,
                connection: pendingConnection,
                hookEventName: hookEventName,
                rawToolInput: toolInput,
                status: targetStatus,
                currentTool: targetTool
            ))
            updateCounts()
            return
        }

        session.pendingConnection = pendingConnection
        session.pendingHookEventName = hookEventName
        session.pendingPermission = permissionReq
        session.rawToolInput = toolInput
        session.status = targetStatus
        session.currentTool = targetTool

        updateCounts()
        notifyUser(for: session)
    }

    // MARK: - Decision Actions
    public func approve(session: AgentSession) {
        // Show the approved tool's real label while it runs, not "Approval: …".
        let nextTool = session.pendingPermission.map {
            formatToolDisplay(toolName: $0.toolName, input: session.rawToolInput)
        }

        if let connection = session.pendingConnection {
            let response = decisionResponse(
                session: session,
                behavior: "allow",
                reason: nil,
                updatedInput: nil
            )
            send(response, on: connection)
        }

        finalizePendingDecision(for: session, nextTool: nextTool)
    }

    public func deny(session: AgentSession, reason: String? = nil) {
        if let connection = session.pendingConnection {
            let denialReason = reason ?? "Declined from Boring Notch"
            let response = decisionResponse(
                session: session,
                behavior: "deny",
                reason: denialReason,
                updatedInput: nil
            )
            send(response, on: connection)
        }

        // The tool was rejected; don't keep displaying it as executing.
        finalizePendingDecision(for: session, nextTool: nil)
    }

    public func answerQuestion(session: AgentSession, answers: [String: String]) {
        if let connection = session.pendingConnection {
            let response: [String: Any]
            if session.agentType == .antigravity {
                // Antigravity's PreToolUse hook uses protojson (no `updatedInput` field)
                // and `ask_question` only accepts `questions`. Returning `deny` with the
                // formatted answers in `reason` prevents re-prompting in the CLI while
                // delivering the user's answer back to the model.
                let reason = formatAntigravityAnswerReason(for: session, answers: answers)
                response = decisionResponse(
                    session: session,
                    behavior: "deny",
                    reason: reason,
                    updatedInput: nil
                )
            } else {
                // Preserve the original tool input (notably the questions array) and attach
                // the user's selections for Claude Code hook schemas.
                var updatedInput: [String: Any] = session.rawToolInput ?? [:]
                updatedInput["answers"] = answers

                response = decisionResponse(
                    session: session,
                    behavior: "allow",
                    reason: nil,
                    updatedInput: updatedInput
                )
            }
            send(response, on: connection)
        }

        finalizePendingDecision(for: session, nextTool: "Thinking...")
    }

    private func formatAntigravityAnswerReason(
        for session: AgentSession,
        answers: [String: String]
    ) -> String {
        var lines: [String] = []
        if let questions = session.pendingPermission?.questions, !questions.isEmpty {
            var usedKeys = Set<String>()
            for q in questions {
                if let val = answers[q.question], !val.isEmpty {
                    let label = q.header.isEmpty ? q.question : q.header
                    lines.append("- \(label): \(val)")
                    usedKeys.insert(q.question)
                } else if !q.header.isEmpty, let val = answers[q.header], !val.isEmpty {
                    lines.append("- \(q.header): \(val)")
                    usedKeys.insert(q.header)
                }
            }
            for (key, val) in answers.sorted(by: { $0.key < $1.key }) where !usedKeys.contains(key) && !val.isEmpty {
                lines.append("- \(key): \(val)")
            }
        } else {
            for (key, val) in answers.sorted(by: { $0.key < $1.key }) where !val.isEmpty {
                lines.append("- \(key): \(val)")
            }
        }

        if lines.isEmpty {
            return "User answered in Boring Notch."
        }
        return "User answered in Boring Notch:\n" + lines.joined(separator: "\n")
    }

    /// Clears every per-request field in one place (or advances to the next queued
    /// request) so approve/deny/answerQuestion cannot drift apart again.
    private func finalizePendingDecision(for session: AgentSession, nextTool: String?) {
        if !session.pendingRequestQueue.isEmpty {
            let next = session.pendingRequestQueue.removeFirst()
            session.pendingPermission = next.permission
            session.pendingConnection = next.connection
            session.pendingHookEventName = next.hookEventName
            session.rawToolInput = next.rawToolInput
            session.status = next.status
            session.currentTool = next.currentTool
            session.updatedAt = Date()
            updateCounts()
            notifyUser(for: session)
            return
        }

        session.pendingPermission = nil
        session.pendingConnection = nil
        session.pendingHookEventName = nil
        session.rawToolInput = nil
        session.status = .running
        session.currentTool = nextTool
        session.updatedAt = Date()
        updateCounts()
    }

    // MARK: - Hook Response Formatting
    private func decisionResponse(
        session: AgentSession,
        behavior: String,
        reason: String?,
        updatedInput: [String: Any]?
    ) -> [String: Any] {
        if session.agentType == .antigravity {
            var response: [String: Any] = ["decision": behavior]
            if let reason { response["reason"] = reason }
            return response
        }

        // Claude Code distinguishes the two hook contracts: PreToolUse expects
        // `permissionDecision`, PermissionRequest expects `decision.behavior`.
        if session.pendingHookEventName == "PreToolUse" {
            var output: [String: Any] = [
                "hookEventName": "PreToolUse",
                "permissionDecision": behavior
            ]
            if let reason { output["permissionDecisionReason"] = reason }
            if let updatedInput { output["updatedInput"] = updatedInput }
            return ["hookSpecificOutput": output]
        }

        var decision: [String: Any] = ["behavior": behavior]
        if let reason { decision["reason"] = reason }
        if let updatedInput { decision["updatedInput"] = updatedInput }
        return [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": decision
            ]
        ]
    }

    private func send(_ response: [String: Any], on connection: AgentPendingConnection) {
        if let data = try? JSONSerialization.data(withJSONObject: response),
           let jsonString = String(data: data, encoding: .utf8) {
            connection.respond(with: jsonString + "\n")
        } else {
            connection.respond(with: "{}\n")
        }
    }

    // MARK: - Terminal Focus Jump-back
    public func focusTerminal(for session: AgentSession) {
        let appName = session.terminalAppName ?? detectCurrentTerminalApp() ?? "Terminal"
        let escapedName = appName
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let appleScript = """
        tell application "\(escapedName)"
            activate
        end tell
        """

        Task.detached(priority: .userInitiated) {
            var error: NSDictionary?
            if let script = NSAppleScript(source: appleScript) {
                script.executeAndReturnError(&error)
            }

            if error != nil {
                await MainActor.run {
                    // Fallback: try NSWorkspace by app name
                    let ws = NSWorkspace.shared
                    if let running = ws.runningApplications.first(where: {
                        $0.localizedName?.localizedCaseInsensitiveContains(appName) == true
                    }) {
                        running.activate()
                    }
                }
            }
        }
    }

    public func removeSession(id: String) {
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index].closeAllPendingConnections()
            sessions.remove(at: index)
            updateCounts()
        }
    }

    public func clearCompletedSessions() {
        for session in sessions
        where session.status == .completed || session.status == .error || session.status == .idle {
            session.closeAllPendingConnections()
        }
        sessions.removeAll { $0.status == .completed || $0.status == .error || $0.status == .idle }
        updateCounts()
    }

    public func clearAllSessions() {
        for s in sessions {
            s.closeAllPendingConnections()
        }
        sessions.removeAll()
        updateCounts()
    }

    // MARK: - Private Helpers
    /// Non-terminal telemetry (tool/invocation events) must never overwrite a session
    /// that is blocked on an approval or question. A concurrent read-only tool finishing
    /// in the same session used to flip the status back to `.running`.
    private func setRunningIfNotBlocked(
        _ session: AgentSession,
        toolDisplay: String? = nil,
        clearTool: Bool = false
    ) {
        guard session.pendingPermission == nil else { return }
        session.status = .running
        if clearTool {
            session.currentTool = nil
        } else if let toolDisplay {
            session.currentTool = toolDisplay
        }
    }

    /// Backfills and refreshes workspace metadata for sessions created mid-run, and
    /// re-reads the branch on turn boundaries / directory changes.
    private func refreshWorkspaceMetadata(
        for session: AgentSession,
        cwd: String,
        eventName: String
    ) {
        let cwdChanged = !cwd.isEmpty && cwd != session.cwd
        if cwdChanged {
            session.cwd = cwd
            session.projectName = AgentSession.extractProjectName(from: cwd)
        }

        let shouldRefreshBranch = eventName == "SessionStart"
            || eventName == "UserPromptSubmit" || eventName == "pre_llm_call"
            || eventName == "Stop"
            || cwdChanged
        if shouldRefreshBranch {
            session.refreshGitBranchAsync()
        }
    }

    private func getOrCreateSession(id: String, source: String, cwd: String) -> AgentSession {
        if let existing = sessions.first(where: { $0.id == id }) {
            return existing
        }
        let agentType = AgentType.from(source: source)
        let newSession = AgentSession(
            id: id,
            agentType: agentType,
            cwd: cwd,
            status: .running,
            terminalAppName: detectCurrentTerminalApp()
        )
        sessions.insert(newSession, at: 0)
        return newSession
    }

    private func updateCounts() {
        activeSessionCount = sessions.filter { $0.status == .running || $0.status == .waitingForApproval || $0.status == .waitingForAnswer }.count
        pendingApprovalCount = sessions.filter { $0.status == .waitingForApproval || $0.status == .waitingForAnswer }.count
        latestPendingSession = sessions.first(where: { $0.status == .waitingForApproval || $0.status == .waitingForAnswer })
    }

    private func notifyUser(for session: AgentSession) {
        if Defaults[.playAgentNotificationSound] {
            NSSound.beep()
        }

        // If auto-open is enabled, route the notch to the active screen's agents tab.
        if Defaults[.autoOpenNotchOnApproval] {
            var targetUUID = BoringViewCoordinator.shared.selectedScreenUUID
            // A stale preference (e.g. an unplugged monitor) must not silently drop
            // the notification; fall back to the current main display.
            if targetUUID.isEmpty || NSScreen.screen(withUUID: targetUUID) == nil {
                targetUUID = NSScreen.main?.displayUUID ?? ""
            }

            let notificationUserInfo: [String: String]?
            if Defaults[.showOnAllDisplays] {
                // Every display has its own window: address only the active one.
                BoringViewCoordinator.shared.setView(.agents, for: targetUUID)
                notificationUserInfo = targetUUID.isEmpty ? nil : ["screenUUID": targetUUID]
            } else {
                // A single window owns the notch; no screen filter so it always opens
                // and switches its own tab in ContentView.
                BoringViewCoordinator.shared.setView(.agents, for: targetUUID)
                notificationUserInfo = nil
            }

            NotificationCenter.default.post(
                name: Notification.Name("OpenNotchToAgents"),
                object: nil,
                userInfo: notificationUserInfo)
        }
    }

    private func parseQuestions(from input: [String: Any]) -> [AgentQuestion]? {
        // Claude Code sends an array under `questions`; some CLIs send a single
        // question object in the same key or flatten it into the tool input.
        var rawQuestions: [[String: Any]] = []
        if let array = input["questions"] as? [[String: Any]] {
            rawQuestions = array
        } else if let single = input["questions"] as? [String: Any] {
            rawQuestions = [single]
        } else if input["question"] is String {
            rawQuestions = [input]
        }

        guard !rawQuestions.isEmpty else { return nil }

        var result: [AgentQuestion] = []
        for q in rawQuestions {
            let header = (q["header"] as? String) ?? ""
            let questionText = (q["question"] as? String) ?? (q["text"] as? String) ?? ""
            let multiSelect = (q["multiSelect"] as? Bool) ?? (q["multiple"] as? Bool) ?? false

            var options: [AgentQuestionOption] = []
            if let rawOptions = q["options"] as? [[String: Any]] {
                for opt in rawOptions {
                    if let label = opt["label"] as? String {
                        let desc = opt["description"] as? String
                        options.append(AgentQuestionOption(label: label, description: desc))
                    }
                }
            } else if let rawStringOptions = q["options"] as? [String] {
                for label in rawStringOptions {
                    options.append(AgentQuestionOption(label: label))
                }
            }

            guard !questionText.isEmpty || !header.isEmpty else { continue }

            result.append(AgentQuestion(
                header: header,
                question: questionText.isEmpty ? header : questionText,
                options: options,
                multiSelect: multiSelect
            ))
        }

        return result.isEmpty ? nil : result
    }

    /// Antigravity and Claude use different keys for the same path fields.
    private func extractedToolPath(from input: [String: Any]?) -> String? {
        guard let input else { return nil }
        for key in [
            "file_path", "path", "Path", "TargetFile", "AbsolutePath",
            "DirectoryPath", "SearchDirectory"
        ] {
            if let value = input[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func formatToolDisplay(toolName: String, input: [String: Any]?) -> String {
        let path = extractedToolPath(from: input)
        let fileName = path.map { URL(fileURLWithPath: $0).lastPathComponent }

        switch toolName {
        case "Bash", "run_command":
            if let cmd = (input?["command"] as? String) ?? (input?["CommandLine"] as? String) {
                let firstLine = cmd.components(separatedBy: "\n").first ?? cmd
                return "Bash: \(firstLine.prefix(40))"
            }
            return "Bash"
        case "Edit", "edit_file", "replace_file_content", "multi_replace_file_content":
            return fileName.map { "Editing \($0)" } ?? "Editing file"
        case "Write", "write_file":
            return fileName.map { "Writing \($0)" } ?? "Writing file"
        case "Read", "read_file", "view_file", "view_file_outline", "view_code_item":
            return fileName.map { "Reading \($0)" } ?? "Reading file"
        case "list_dir", "list_directory", "read_directory":
            return fileName.map { "Listing \($0)" } ?? "Listing files"
        case "Grep", "grep_search", "search_files":
            if let query = (input?["Query"] as? String) ?? (input?["query"] as? String),
               !query.isEmpty {
                return "Search: \(query.prefix(35))"
            }
            return "Searching files"
        case "Glob", "glob", "find_by_name", "find_files":
            if let pattern = (input?["Pattern"] as? String)
                ?? (input?["pattern"] as? String)
                ?? (input?["name"] as? String),
               !pattern.isEmpty {
                return "Finding \(pattern.prefix(35))"
            }
            return "Finding files"
        case "search_web":
            if let query = (input?["query"] as? String) ?? (input?["Query"] as? String),
               !query.isEmpty {
                return "Search: \(query.prefix(35))"
            }
            return "Web Search"
        case "read_url_content":
            if let url = (input?["Url"] as? String) ?? (input?["url"] as? String), !url.isEmpty {
                return "Reading \(url.prefix(35))"
            }
            return "Reading URL"
        case "read_terminal":
            return "Reading terminal"
        case "command_status":
            if let command = (input?["Command"] as? String) ?? (input?["command"] as? String) {
                return "Checking: \(command.prefix(30))"
            }
            return "Checking command"
        case "AskUserQuestion", "ask_question", "ask":
            return "Asking question"
        default:
            return toolName
        }
    }

    private func detectCurrentTerminalApp() -> String? {
        let knownTerminals = [
            "Ghostty",
            "iTerm2",
            "Terminal",
            "Warp",
            "Code",
            "Cursor",
            "Zed",
            "WezTerm",
            "kitty",
            "Alacritty"
        ]

        let ws = NSWorkspace.shared
        // Check frontmost app first
        if let frontmost = ws.frontmostApplication?.localizedName {
            for term in knownTerminals {
                if frontmost.localizedCaseInsensitiveContains(term) {
                    return term
                }
            }
        }

        // Check running apps
        for app in ws.runningApplications {
            guard let name = app.localizedName else { continue }
            for term in knownTerminals {
                if name.localizedCaseInsensitiveContains(term) {
                    return term
                }
            }
        }

        // Terminal.app is guaranteed to exist on every macOS install; a hardcoded
        // third-party terminal would focus nothing when it is not installed.
        return "Terminal"
    }

    private func cleanupStaleSessions() {
        let now = Date()
        for session in sessions {
            guard session.status == .running, session.pendingPermission == nil else { continue }
            let inactiveFor = now.timeIntervalSince(session.updatedAt)
            let hasConcreteTool = session.currentTool != nil
                && session.currentTool != "Thinking..."

            if hasConcreteTool {
                // Long builds/tests legitimately stay silent for minutes.
                if inactiveFor > 120 {
                    session.currentTool = nil
                    session.status = .idle
                }
            } else if inactiveFor > 45 {
                // "Thinking..." or no tool at all: the turn is effectively idle.
                session.currentTool = nil
                session.status = .idle
            }
        }
        sessions.removeAll { session in
            (session.status == .completed || session.status == .error || session.status == .idle) &&
            now.timeIntervalSince(session.updatedAt) > 600
        }
        updateCounts()
    }
}
