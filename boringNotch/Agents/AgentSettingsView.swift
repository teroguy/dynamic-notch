//
//  AgentSettingsView.swift
//  boringNotch
//
//  Created for AI Agent Integration.
//  Settings panel for configuring AI coding agents (Claude Code, Codex, etc.).
//

import Defaults
import SwiftUI

public struct AgentSettingsView: View {
    @State private var hookInstaller = AgentHookInstaller.shared
    @State private var claudeHooksInstalled: Bool = false
    @State private var antigravityHooksInstalled: Bool = false
    @State private var statusMessage: String?

    @Default(.enableAgentIntegration) var enableAgentIntegration
    @Default(.agentLiveActivityEnabled) var agentLiveActivityEnabled
    @Default(.autoOpenNotchOnApproval) var autoOpenNotchOnApproval
    @Default(.playAgentNotificationSound) var playAgentNotificationSound
    @Default(.antigravityRequireToolApproval) var antigravityRequireToolApproval

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.orange.opacity(0.15))
                            .frame(width: 44, height: 44)
                        Image(systemName: "sparkles")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(.orange)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("ИИ-ассистенты для кода")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("Управление в челке для Antigravity CLI, Claude Code и консольных агентов")
                            .font(.subheadline)
                            .foregroundColor(.gray)
                    }
                }
                .padding(.bottom, 4)

                Divider()

                // Master Toggle
                Toggle("Включить интеграцию с агентами", isOn: $enableAgentIntegration)
                    .font(.system(size: 13, weight: .medium))

                // Antigravity CLI Connection Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: "atom")
                                    .foregroundColor(Color(red: 0.25, green: 0.52, blue: 0.95))
                                Text("Интеграция с Antigravity CLI (agy)")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            Text("Подключается через глобальные хуки ~/.gemini/config/hooks.json")
                                .font(.system(size: 11))
                                .foregroundColor(.gray)
                        }

                        Spacer()

                        if antigravityHooksInstalled {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                                Text("Подключено")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.green)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundColor(.orange)
                                Text("Не подключено")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.orange)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.orange.opacity(0.15)))
                        }
                    }

                    HStack(spacing: 10) {
                        Button(action: {
                            if hookInstaller.installAntigravityHooks() {
                                withAnimation {
                                    antigravityHooksInstalled = true
                                    statusMessage = "Хуки Antigravity CLI успешно установлены в ~/.gemini/config/hooks.json!"
                                }
                            } else {
                                statusMessage = "Не удалось установить хуки Antigravity."
                            }
                        }) {
                            Text(antigravityHooksInstalled ? "Переустановить хуки Antigravity" : "Установить хуки Antigravity CLI")
                                .font(.system(size: 12, weight: .medium))
                        }

                        if antigravityHooksInstalled {
                            Button(role: .destructive, action: {
                                if hookInstaller.uninstallAntigravityHooks() {
                                    withAnimation {
                                        antigravityHooksInstalled = false
                                        statusMessage = "Хуки Antigravity удалены."
                                    }
                                }
                            }) {
                                Text("Удалить")
                                    .font(.system(size: 12))
                                    .foregroundColor(.red)
                            }
                        }
                    }

                    if antigravityHooksInstalled {
                        VStack(alignment: .leading, spacing: 3) {
                            Toggle(
                                "Запрашивать подтверждение изменяющих действий в чёлке",
                                isOn: $antigravityRequireToolApproval
                            )
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)

                            Text("Режим Turbo/Review в Antigravity IDE не передаётся в хуки. Включайте это только для явного подтверждения команд и изменений; чтение файлов и поиск никогда не блокируются.")
                                .font(.system(size: 9.5))
                                .foregroundColor(.gray)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 10) {
                            Button(action: {
                                guard antigravityRequireToolApproval else {
                                    statusMessage = String(localized: "Turn on the approval switch to test Antigravity tool approvals.")
                                    return
                                }
                                sendBridgeTest(
                                    source: "antigravity",
                                    event: "PreToolUse",
                                    toolName: "run_command",
                                    toolInput: ["CommandLine": "echo Boring Notch Antigravity approval test"]
                                )
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.shield.fill")
                                    Text("Antigravity approval test")
                                }
                                .font(.system(size: 11))
                            }

                            Button(action: {
                                sendBridgeTest(
                                    source: "antigravity",
                                    event: "PreToolUse",
                                    toolName: "ask_question",
                                    toolInput: [
                                        "questions": [
                                            [
                                                "header": "Проверка",
                                                "question": "Ответьте из чёлки, чтобы проверить связь с Antigravity?",
                                                "options": [
                                                    ["label": "Да", "description": "Мост работает"],
                                                    ["label": "Нет", "description": "Нужно проверить хуки"]
                                                ],
                                                "multiSelect": false
                                            ]
                                        ]
                                    ]
                                )
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "play.fill")
                                    Text("Antigravity question test")
                                }
                                .font(.system(size: 11))
                            }
                        }

                        if !antigravityRequireToolApproval {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "info.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(.orange)
                                Text("Tool approvals are off: the notch only shows live activity and ask_question prompts. Turn the switch on above to confirm commands and file edits.")
                                    .font(.system(size: 9.5))
                                    .foregroundColor(.orange.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))

                // Claude Code Connection Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .foregroundColor(Color(red: 0.85, green: 0.45, blue: 0.25))
                                Text("Интеграция с Claude Code")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            Text("Подключается через хуки ~/.claude/settings.json")
                                .font(.system(size: 11))
                                .foregroundColor(.gray)
                        }

                        Spacer()

                        if claudeHooksInstalled {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                                Text("Подключено")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.green)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundColor(.orange)
                                Text("Не подключено")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.orange)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.orange.opacity(0.15)))
                        }
                    }

                    HStack(spacing: 10) {
                        Button(action: {
                            if hookInstaller.installClaudeHooks() {
                                withAnimation {
                                    claudeHooksInstalled = true
                                    statusMessage = "Хуки Claude Code успешно установлены!"
                                }
                            } else {
                                statusMessage = "Не удалось установить хуки."
                            }
                        }) {
                            Text(claudeHooksInstalled ? "Переустановить хуки" : "Установить хуки Claude Code")
                                .font(.system(size: 12, weight: .medium))
                        }

                        if claudeHooksInstalled {
                            Button(role: .destructive, action: {
                                if hookInstaller.uninstallClaudeHooks() {
                                    withAnimation {
                                        claudeHooksInstalled = false
                                        statusMessage = "Хуки удалены."
                                    }
                                }
                            }) {
                                Text("Удалить")
                                    .font(.system(size: 12))
                                    .foregroundColor(.red)
                            }
                        }

                        Spacer()

                        Button(action: {
                            sendBridgeTest(source: "claude", event: "PermissionRequest", toolName: "Bash", toolInput: [
                                "command": "echo Boring Notch approval test",
                                "description": "Test approval round-trip"
                            ])
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.shield.fill")
                                Text("Тестовый аппрув")
                            }
                            .font(.system(size: 11))
                        }

                        Button(action: {
                            sendBridgeTest(source: "claude", event: "PreToolUse", toolName: "AskUserQuestion", toolInput: [
                                "questions": [
                                    [
                                        "header": "Проверка",
                                        "question": "Ответьте из чёлки, чтобы проверить связь?",
                                        "options": [
                                            ["label": "Да", "description": "Мост работает"],
                                            ["label": "Нет", "description": "Нужно проверить хуки"]
                                        ],
                                        "multiSelect": false
                                    ]
                                ]
                            ])
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                Text("Тестовый вопрос")
                            }
                            .font(.system(size: 11))
                        }
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))

                if let msg = statusMessage {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 4)
                }

                // Behavior Settings
                VStack(alignment: .leading, spacing: 14) {
                    Text("Поведение")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)

                    Toggle("Показывать активность агента в закрытой челке (Live Activity)", isOn: $agentLiveActivityEnabled)
                    Toggle("Автоматически открывать челку при запросе подтверждения", isOn: $autoOpenNotchOnApproval)
                    Toggle("Звуковой сигнал при запросе подтверждения", isOn: $playAgentNotificationSound)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))

                // Supported Agents
                VStack(alignment: .leading, spacing: 10) {
                    Text("Поддерживаемые CLI-агенты")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        agentBadge(name: "Antigravity CLI (agy)", icon: "atom", color: Color(red: 0.25, green: 0.52, blue: 0.95))
                        agentBadge(name: "Claude Code", icon: "sparkles", color: .orange)
                        agentBadge(name: "OpenAI Codex", icon: "cpu", color: .green, comingSoon: true)
                        agentBadge(name: "Gemini CLI", icon: "diamond.fill", color: .blue, comingSoon: true)
                        agentBadge(name: "Cursor Agent", icon: "cursorarrow.rays", color: .purple, comingSoon: true)
                        agentBadge(name: "OpenCode", icon: "chevron.left.forwardslash.chevron.right", color: .yellow, comingSoon: true)
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
            }
            .padding(20)
        }
        .onAppear {
            claudeHooksInstalled = hookInstaller.areClaudeHooksInstalled
            antigravityHooksInstalled = hookInstaller.areAntigravityHooksInstalled
        }
    }

    private func agentBadge(name: String, icon: String, color: Color, comingSoon: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundColor(color)
                .font(.system(size: 12))
            Text(name)
                .font(.system(size: 12))
                .foregroundColor(.white)
            Spacer()
            if comingSoon {
                Text("Скоро")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(.gray)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
            }
        }
        .opacity(comingSoon ? 0.6 : 1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.03)))
    }

    /// Exercises the real socket round-trip through `boring-notch-bridge`, exactly as
    /// Claude Code would invoke it. This catches installation/version drift that an
    /// in-process dummy call would hide.
    private func sendBridgeTest(
        source: String,
        event: String,
        toolName: String,
        toolInput: [String: Any]
    ) {
        let bridgePath = hookInstaller.bridgeScriptPath
        guard FileManager.default.fileExists(atPath: bridgePath) else {
            statusMessage = "Сначала установите хуки: \(bridgePath) не найден."
            return
        }
        guard AgentServer.shared.isRunning else {
            statusMessage = "Сервер агентов не запущен — включите интеграцию с агентами."
            return
        }

        let sessionId = "notch-test-\(UUID().uuidString.prefix(6))"
        let cwd = FileManager.default.currentDirectoryPath
        var payload: [String: Any] = [
            "hook_event_name": event,
            "session_id": sessionId,
            "tool_name": toolName,
            "tool_input": toolInput,
            "cwd": cwd
        ]
        if source == "antigravity" {
            // Mirror the real Antigravity payload shape so the test exercises the
            // same parser path (`toolCall`, `conversationId`, `workspacePaths`).
            payload["conversationId"] = sessionId
            payload["workspacePaths"] = [cwd]
            payload["toolCall"] = ["name": toolName, "args": toolInput]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        // Antigravity's hook command passes the event as a second argument
        // (`boring-notch-bridge antigravity PreToolUse`); Claude passes source only.
        process.arguments = source == "antigravity"
            ? ["python3", bridgePath, source, event]
            : ["python3", bridgePath, source]

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        process.terminationHandler = { _ in
            let output = String(
                data: stdout.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let diagnostics = String(
                data: stderr.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            DispatchQueue.main.async {
                if !output.isEmpty {
                    // Surface the actual hook decision so the round-trip is verifiable.
                    statusMessage = "Мост вернул: \(output)"
                } else if !diagnostics.isEmpty {
                    statusMessage = "Мост: \(diagnostics)"
                } else {
                    statusMessage = "Мост завершился без ответа."
                }
            }
        }

        do {
            try process.run()
            stdin.fileHandleForWriting.write(data)
            try? stdin.fileHandleForWriting.close()
            statusMessage = "Тест отправлен через boring-notch-bridge — ответьте в чёлке."
        } catch {
            statusMessage = "Не удалось запустить мост: \(error.localizedDescription)"
        }
    }
}
