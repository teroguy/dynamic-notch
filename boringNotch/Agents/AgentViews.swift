//
//  AgentViews.swift
//  boringNotch
//
//  Created for AI Agent Integration.
//  SwiftUI UI components for displaying active AI agent sessions,
//  interactive question answering (AskUserQuestion), and tool permissions.
//

import AppKit
import Defaults
import SwiftUI

// MARK: - Main Agents Tab View
public struct AgentNotchView: View {
    @ObservedObject var agentManager = AgentManager.shared
    @State private var hookInstaller = AgentHookInstaller.shared
    @State private var hooksInstalled: Bool = false

    public init() {}

    public var body: some View {
        VStack(spacing: 8) {
            if agentManager.sessions.isEmpty {
                emptyStateView
            } else {
                headerBar
                // Two sessions can already overflow once one of them expands into an
                // approval/question card, so scroll whenever there is any pending
                // attention rather than only above two sessions.
                if agentManager.sessions.count <= 1 && agentManager.pendingApprovalCount == 0 {
                    VStack(spacing: 8) {
                        ForEach(agentManager.sessions) { session in
                            AgentSessionCardView(session: session)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 4)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 8) {
                            ForEach(agentManager.sessions) { session in
                                AgentSessionCardView(session: session)
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.bottom, 6)
                    }
                    .frame(maxHeight: 220)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .onAppear {
            hooksInstalled = hookInstaller.areHooksInstalled
        }
    }

    private var headerBar: some View {
        HStack {
            if agentManager.activeSessionCount > 0 {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text("\(agentManager.activeSessionCount) активных")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.green)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.green.opacity(0.15)))
            } else {
                Text("\(agentManager.sessions.count) сессий")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.gray)
            }

            Spacer()

            HStack(spacing: 8) {
                Button(action: {
                    withAnimation(.smooth) {
                        agentManager.clearCompletedSessions()
                    }
                }) {
                    Text("Очистить завершенные")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.gray)
                }
                .buttonStyle(PlainButtonStyle())

                Button(action: {
                    withAnimation(.smooth) {
                        agentManager.clearAllSessions()
                    }
                }) {
                    Text("Очистить все")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.red.opacity(0.8))
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }

    private var emptyStateView: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.orange)
            }
            .padding(.top, 2)

            Text("Нет активных сессий")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)

            Text("Запустите Antigravity CLI (agy) или Claude Code в терминале.\nЗдесь появятся сессии, вопросы и подтверждения.")
                .font(.system(size: 10))
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if hooksInstalled {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 5, height: 5)
                    Text("Хуки CLI-агентов подключены")
                        .foregroundColor(.gray)
                }
                .font(.system(size: 10))
                .padding(.top, 2)
            } else {
                Button(action: {
                    if hookInstaller.installHooks() {
                        withAnimation {
                            hooksInstalled = true
                        }
                    }
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                        Text("Подключить хуки агентов")
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.orange))
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

// MARK: - Session Card View
public struct AgentSessionCardView: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var agentManager = AgentManager.shared

    public init(session: AgentSession) {
        self.session = session
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header Row: Agent logo, Project name, Directory, Status, Terminal button, Dismiss
            HStack(spacing: 8) {
                // Agent Icon
                ZStack {
                    Circle()
                        .fill(session.agentType.brandColor.opacity(0.2))
                        .frame(width: 28, height: 28)
                    Image(systemName: session.agentType.systemIcon)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(session.agentType.brandColor)
                }

                // Project, Branch & Path
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.projectName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    if let branch = session.gitBranch, !branch.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 8, weight: .semibold))
                            Text(branch)
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.10)))
                    }

                    Text(shortPath(session.cwd))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                // Right Actions: identical width pills, dismiss button vertically centered
                HStack(alignment: .center, spacing: 6) {
                    VStack(spacing: 4) {
                        // Status Badge
                        HStack(spacing: 4) {
                            Circle()
                                .fill(session.status.statusColor)
                                .frame(width: 6, height: 6)
                            Text(session.status.displayLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(session.status.statusColor)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .frame(minWidth: 96, minHeight: 22)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(Capsule().fill(session.status.statusColor.opacity(0.15)))

                        // "В терминал" Button
                        Button(action: {
                            agentManager.focusTerminal(for: session)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "terminal.fill")
                                    .font(.system(size: 9))
                                Text("В терминал")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 96, height: 22)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help("Переключиться в терминал этой сессии")
                    }

                    // Dismiss Session Button - centered vertically
                    Button(action: {
                        withAnimation {
                            agentManager.removeSession(id: session.id)
                        }
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.gray)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(0.06)))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Закрыть сессию")
                }
            }

            // User Prompt if present
            if let prompt = session.lastPrompt, !prompt.isEmpty {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.gray)
                        .padding(.top, 2)
                    Text(prompt)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
            }

            // Current Tool Indicator if running
            if session.status == .running, let tool = session.currentTool {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.5)
                        .frame(width: 12, height: 12)
                    Text(tool)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.orange)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.orange.opacity(0.1)))
            }

            // Pending Approval or Question Content
            if let req = session.pendingPermission {
                if req.isQuestion || session.status == .waitingForAnswer {
                    AgentQuestionCardView(session: session, request: req)
                } else {
                    AgentApprovalCardView(session: session, request: req)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.35))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(
                            session.status == .waitingForApproval ? Color.orange.opacity(0.5) :
                            session.status == .waitingForAnswer ? Color.purple.opacity(0.6) :
                            Color.white.opacity(0.08),
                            lineWidth: 1
                        )
                )
        )
    }

    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

// MARK: - Approval Card View (Allow / Deny commands & edits)
public struct AgentApprovalCardView: View {
    @ObservedObject var session: AgentSession
    let request: AgentPermissionRequest
    @ObservedObject var agentManager = AgentManager.shared

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: iconForTool(request.toolName))
                    .foregroundColor(.orange)
                    .font(.system(size: 11, weight: .bold))
                Text("Запрос разрешения: \(request.toolName)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)

                if let desc = request.description, !desc.isEmpty {
                    Text("— \(desc)")
                        .font(.system(size: 10))
                        .foregroundColor(.gray)
                        .lineLimit(1)
                }
                Spacer()
            }

            // Command / File Path Box
            if let command = request.command, !command.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(command)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.6)))
            } else if let filePath = request.filePath, !filePath.isEmpty {
                Text(filePath)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.6)))
            }

            // Decision Buttons
            HStack(spacing: 10) {
                Button(action: {
                    agentManager.approve(session: session)
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                        Text("Разрешить")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.green.opacity(0.85)))
                }
                .buttonStyle(PlainButtonStyle())

                Button(action: {
                    agentManager.deny(session: session)
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark")
                        Text("Отклонить")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.75)))
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.top, 2)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
    }

    private func iconForTool(_ name: String) -> String {
        switch name {
        case "Bash": return "terminal"
        case "Edit": return "pencil"
        case "Write": return "doc.badge.plus"
        case "Read": return "doc.text"
        default: return "wrench.and.screwdriver"
        }
    }
}

// MARK: - Question Card View (Interactive AskUserQuestion)
public struct AgentQuestionCardView: View {
    @ObservedObject var session: AgentSession
    let request: AgentPermissionRequest
    @ObservedObject var agentManager = AgentManager.shared

    @State private var customAnswer: String = ""
    @State private var showCustomField: Bool = false
    @State private var customTargetQuestionId: String?
    /// Answers collected for every question, keyed by `AgentQuestion.id`. With more
    /// than one question (or a multi-select question) they are submitted together.
    @State private var answers: [String: String] = [:]
    /// Checked options for multi-select questions, keyed by question id.
    @State private var multiSelection: [String: Set<String>] = [:]
    @FocusState private var isFieldFocused: Bool

    private var questions: [AgentQuestion] { request.questions ?? [] }

    private var customTargetQuestion: AgentQuestion? {
        if let id = customTargetQuestionId, let match = questions.first(where: { $0.id == id }) {
            return match
        }
        return questions.first(where: { (answers[$0.id] ?? "").isEmpty }) ?? questions.first
    }

    /// A single simple question can be answered with one click; anything richer gets
    /// an explicit submit so no follow-up question is ever discarded.
    private var requiresExplicitSubmit: Bool {
        questions.count > 1 || questions.contains(where: { $0.multiSelect })
    }

    private var trimmedCustomAnswer: String {
        customAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var allAnswered: Bool {
        guard !questions.isEmpty else { return !trimmedCustomAnswer.isEmpty }
        return questions.allSatisfy { !(answers[$0.id] ?? "").isEmpty }
    }

    private func submitCustom() {
        let value = trimmedCustomAnswer
        guard !value.isEmpty else { return }

        // Some agents ask for free-form input without a questions array at all.
        if questions.isEmpty {
            SharingStateManager.shared.releaseNotchLock(owner: .agentQuestion)
            customAnswer = ""
            showCustomField = false
            isFieldFocused = false
            agentManager.answerQuestion(session: session, answers: ["answer": value])
            return
        }

        if let target = customTargetQuestion {
            answers[target.id] = value
        }
        let ready = allAnswered
        customAnswer = ""
        customTargetQuestionId = nil
        showCustomField = false
        isFieldFocused = false

        if ready {
            submitAllAnswers()
        } else {
            SharingStateManager.shared.releaseNotchLock(owner: .agentQuestion)
        }
    }

    private func submitAllAnswers() {
        guard allAnswered else { return }
        SharingStateManager.shared.releaseNotchLock(owner: .agentQuestion)

        var answersMap: [String: String] = [:]
        for question in questions {
            guard let answer = answers[question.id], !answer.isEmpty else { continue }
            answersMap[question.question] = answer
            if session.agentType != .antigravity, !question.header.isEmpty {
                answersMap[question.header] = answer
            }
        }
        if answersMap.isEmpty, !trimmedCustomAnswer.isEmpty {
            answersMap["answer"] = trimmedCustomAnswer
        }

        // Answering transitions the card back to "В процессе"; the notch is not
        // slammed shut through an unrelated sharing notification.
        agentManager.answerQuestion(session: session, answers: answersMap)
    }

    private func selectOption(_ option: AgentQuestionOption, for question: AgentQuestion) {
        withAnimation {
            answers[question.id] = option.label
        }
        if !requiresExplicitSubmit {
            submitAllAnswers()
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Explanation label
            HStack(spacing: 5) {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundColor(.purple)
                    .font(.system(size: 11, weight: .bold))
                Text("\(session.agentType.displayName) — выберите или введите ответ:")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.purple.opacity(0.9))
                Spacer()
            }

            if !questions.isEmpty {
                ForEach(questions) { q in
                    singleQuestionView(q)
                }
            } else {
                Text(request.description ?? "Agent is asking for your input:")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
            }

            if requiresExplicitSubmit {
                Button(action: {
                    submitAllAnswers()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("Submit Answer")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.purple))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(!allAnswered)
                .opacity(allAnswered ? 1 : 0.5)
                .padding(.top, 2)
            }

            // Custom Answer Input Toggle
            if showCustomField {
                VStack(alignment: .leading, spacing: 4) {
                    if questions.count > 1, let target = customTargetQuestion {
                        let label = target.header.isEmpty ? target.question : target.header
                        Text("Answering: \(label)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.purple.opacity(0.9))
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        TextField("Type custom answer...", text: $customAnswer)
                            .textFieldStyle(PlainTextFieldStyle())
                            .font(.system(size: 11))
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.6)))
                            .foregroundColor(.white)
                            .focused($isFieldFocused)
                            .onSubmit {
                                submitCustom()
                            }
                            .onTapGesture {
                                NSApp.activate(ignoringOtherApps: true)
                                isFieldFocused = true
                            }

                        Button(action: {
                            submitCustom()
                        }) {
                            Text("Submit Answer")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.purple))
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        isFieldFocused = true
                    }
                }
            } else if questions.count <= 1 {
                Button(action: {
                    customTargetQuestionId = questions.first?.id
                    showCustomField = true
                }) {
                    Text("+ Add custom answer")
                        .font(.system(size: 10))
                        .foregroundColor(.gray)
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.top, 2)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.purple.opacity(0.12)))
        .onChange(of: isFieldFocused) { _, focused in
            // Scoped lock: never write the shared flag directly, or an unrelated File Share
            // session would lose its own hold on the notch.
            if focused {
                SharingStateManager.shared.acquireNotchLock(owner: .agentQuestion)
            } else {
                SharingStateManager.shared.releaseNotchLock(owner: .agentQuestion)
            }
        }
        .onDisappear {
            SharingStateManager.shared.releaseNotchLock(owner: .agentQuestion)
        }
    }

    @ViewBuilder
    private func singleQuestionView(_ q: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if !q.header.isEmpty {
                    Text(q.header.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.purple.opacity(0.3)))
                        .foregroundColor(.purple)
                }
                Text(q.question)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Options: single-select answers immediately unless the request has
            // several questions; multi-select toggles checkboxes for a single submit.
            VStack(spacing: 5) {
                ForEach(q.options) { option in
                    let isSelected = q.multiSelect
                        ? (multiSelection[q.id]?.contains(option.label) ?? false)
                        : (answers[q.id] == option.label)
                    Button(action: {
                        if q.multiSelect {
                            toggleMultiSelection(option.label, for: q)
                        } else {
                            selectOption(option, for: q)
                        }
                    }) {
                        HStack(spacing: 6) {
                            if q.multiSelect {
                                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(isSelected ? .purple : .gray)
                            }

                            VStack(alignment: .leading, spacing: 1) {
                                Text(option.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.white)
                                if let desc = option.description, !desc.isEmpty {
                                    Text(desc)
                                        .font(.system(size: 9))
                                        .foregroundColor(.gray)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            if !q.multiSelect {
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9))
                                        .foregroundColor(.gray.opacity(0.5))
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isSelected ? Color.purple.opacity(0.3) : Color.white.opacity(0.06))
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }

            if questions.count > 1 {
                if let currentAnswer = answers[q.id],
                   !currentAnswer.isEmpty,
                   !q.options.contains(where: { $0.label == currentAnswer }) {
                    Text("Your answer: \(currentAnswer)")
                        .font(.system(size: 10))
                        .foregroundColor(.green)
                        .lineLimit(2)
                }
                Button(action: {
                    customTargetQuestionId = q.id
                    showCustomField = true
                }) {
                    Text("+ Add custom answer")
                        .font(.system(size: 10))
                        .foregroundColor(.gray)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }

    private func toggleMultiSelection(_ label: String, for q: AgentQuestion) {
        var selected = multiSelection[q.id] ?? []
        if selected.contains(label) {
            selected.remove(label)
        } else {
            selected.insert(label)
        }
        multiSelection[q.id] = selected

        if selected.isEmpty {
            answers[q.id] = nil
        } else {
            answers[q.id] = selected.sorted().joined(separator: ", ")
        }
    }
}
