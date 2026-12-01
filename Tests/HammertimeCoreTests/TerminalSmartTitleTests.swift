import Foundation
import Testing
@testable import HammertimeCore

@Suite("TerminalSmartTitleResolver")
struct TerminalSmartTitleTests {
    @Test("Resolves 4-level cascade: manualTitle > currentTask > non-default branch > process/title")
    func smartTitleCascade() {
        let dir = URL(fileURLWithPath: "/tmp/my-app")

        // Level 1: Manual title overrides agent currentTask & branch
        var s1 = TerminalSession(
            title: "Claude Code",
            manualTitle: "  Auth Refactor  ",
            workingDirectory: dir,
            foregroundProcess: "claude",
            agentState: AgentSessionState(status: .working, currentTask: "Fix login tokens")
        )
        let p1 = TerminalSmartTitleResolver.resolve(session: s1, branchName: "feat/oauth", workspaceName: "my-app")
        #expect(p1.primaryTitle == "Auth Refactor")
        #expect(p1.isManualTitle == true)
        #expect(p1.tickerText == "Работает: Fix login tokens")
        #expect(p1.severity == .working)

        // Clearing manualTitle falls back to Level 2: agent currentTask (truncated at 48 chars)
        s1.manualTitle = nil
        s1.agentState.currentTask = "Implement a very long task description that exceeds forty eight characters easily"
        let p2 = TerminalSmartTitleResolver.resolve(session: s1, branchName: "feat/oauth", workspaceName: "my-app")
        #expect(p2.isManualTitle == false)
        #expect(p2.primaryTitle.count == 48)
        #expect(p2.primaryTitle.hasSuffix("…"))
        #expect(p2.tickerText == "Выполняет задачу…")

        // Level 3: Non-default branch when title is generic and no currentTask
        let s3 = TerminalSession(title: "Claude Code 2", workingDirectory: dir)
        let p3 = TerminalSmartTitleResolver.resolve(session: s3, branchName: "feat/git-log-tree", workspaceName: "my-app")
        #expect(p3.primaryTitle == "feat/git-log-tree")

        // On main/master branch, generic title falls back to Level 4: foregroundProcess or title
        let s4 = TerminalSession(title: "zsh 1", workingDirectory: dir, foregroundProcess: "swift test")
        let p4 = TerminalSmartTitleResolver.resolve(session: s4, branchName: "main", workspaceName: "my-app")
        #expect(p4.primaryTitle == "swift test")

        // Explicit custom OSC title (non-generic) wins over branch
        let s5 = TerminalSession(title: "vite dev :5173", workingDirectory: dir)
        let p5 = TerminalSmartTitleResolver.resolve(session: s5, branchName: "feat/ui", workspaceName: "my-app")
        #expect(p5.primaryTitle == "vite dev :5173")
    }

    @Test("Ticker reflects needsInput, error, subagent working, done durations, and idle/OSC states in Russian")
    func liveTickerStates() {
        let dir = URL(fileURLWithPath: "/tmp/repo")

        let needsInput = TerminalSession(
            title: "Codex",
            workingDirectory: dir,
            agentState: AgentSessionState(status: .needsInput, currentTask: "Run migrations", attentionReason: "Approve rm command")
        )
        let r1 = TerminalSmartTitleResolver.resolve(session: needsInput)
        #expect(r1.severity == .attention)
        #expect(r1.tickerText == "Ждёт ответ: Approve rm command")

        let genericNeedsInput = TerminalSession(
            title: "Codex",
            workingDirectory: dir,
            agentState: AgentSessionState(status: .needsInput, attentionReason: "Waiting for input")
        )
        #expect(TerminalSmartTitleResolver.resolve(session: genericNeedsInput).tickerText == "Ждёт ваш ответ")

        let failed = TerminalSession(
            title: "Codex",
            workingDirectory: dir,
            agentState: AgentSessionState(status: .error, attentionReason: "Build failed (exit 1)")
        )
        let r2 = TerminalSmartTitleResolver.resolve(session: failed)
        #expect(r2.severity == .error)
        #expect(r2.tickerText == "Ошибка: Build failed (exit 1)")

        let subagent = TerminalSession(
            title: "Claude Code",
            workingDirectory: dir,
            agentState: AgentSessionState(
                status: .working,
                currentTask: "Audit security",
                subagents: [AgentSubagentState(id: "s1", name: "Repo Explorer", status: .working)]
            )
        )
        let r3 = TerminalSmartTitleResolver.resolve(session: subagent)
        #expect(r3.severity == .working)
        #expect(r3.tickerText == "Субагент: Repo Explorer")

        let done = TerminalSession(
            title: "zsh",
            workingDirectory: dir,
            lastCommandDurationNanos: 12_000_000_000,
            agentState: AgentSessionState(status: .done, currentTask: "Swift test")
        )
        let r4 = TerminalSmartTitleResolver.resolve(session: done)
        #expect(r4.severity == .done)
        #expect(r4.tickerText == "Готово · 12 с")

        // OSC-driven agent status when hooks are disabled
        let agyReady = TerminalSession(title: "[agy] hammertime ✓", workingDirectory: dir, foregroundProcess: "zsh")
        let rAgyReady = TerminalSmartTitleResolver.resolve(session: agyReady, branchName: "main", workspaceName: "hammertime")
        #expect(rAgyReady.severity == .idle)
        #expect(rAgyReady.tickerText == "Готов, ждёт задачу")

        let agyWorking = TerminalSession(title: "[agy] hammertime ⠋", workingDirectory: dir, foregroundProcess: "zsh")
        let rAgyWorking = TerminalSmartTitleResolver.resolve(session: agyWorking)
        #expect(rAgyWorking.severity == .working)
        #expect(rAgyWorking.tickerText == "Агент работает…")

        let agyNeedsInput = TerminalSession(title: "[agy] hammertime ?", workingDirectory: dir, foregroundProcess: "zsh")
        let rAgyInput = TerminalSmartTitleResolver.resolve(session: agyNeedsInput)
        #expect(rAgyInput.severity == .attention)
        #expect(rAgyInput.tickerText == "Ждёт ваш ответ")

        let agyError = TerminalSession(title: "[agy] hammertime ✗", workingDirectory: dir, foregroundProcess: "zsh")
        let rAgyError = TerminalSmartTitleResolver.resolve(session: agyError)
        #expect(rAgyError.severity == .error)
        #expect(rAgyError.tickerText == "Ошибка агента")

        // Plain shell, running command, non-shell process, bell, and exit code
        let idleShell = TerminalSession(title: "zsh 1", workingDirectory: dir, foregroundProcess: "zsh")
        #expect(TerminalSmartTitleResolver.resolve(session: idleShell).tickerText == "Ждёт команду")

        let runningCmd = TerminalSession(title: "zsh", workingDirectory: dir, foregroundProcess: "swift test", activity: .running)
        #expect(TerminalSmartTitleResolver.resolve(session: runningCmd).tickerText == "Выполняет swift test…")

        let openTool = TerminalSession(title: "vim", workingDirectory: dir, foregroundProcess: "vim")
        #expect(TerminalSmartTitleResolver.resolve(session: openTool).tickerText == "Открыт vim")

        let bellShell = TerminalSession(title: "zsh", workingDirectory: dir, activity: .bell)
        #expect(TerminalSmartTitleResolver.resolve(session: bellShell).tickerText == "Требует внимания")

        let exitErr = TerminalSession(title: "zsh", workingDirectory: dir, lastCommandDurationNanos: 125_000_000_000, lastExitCode: 2)
        let rExitErr = TerminalSmartTitleResolver.resolve(session: exitErr)
        #expect(rExitErr.severity == .error)
        #expect(rExitErr.tickerText == "Ошибка (код 2) · 2 мин 5 с")
    }

    @Test("Pod rollup summarizes counts and selects highest priority terminal (error > needsInput > working > first)")
    func podRollupPriority() {
        let wsID = UUID()
        let groupID = UUID()
        let dir = URL(fileURLWithPath: "/tmp/repo")

        let idleWork = TerminalWorkItem(
            workspaceID: wsID, workspaceName: "repo", tabID: UUID(), groupID: groupID,
            session: TerminalSession(title: "zsh", workingDirectory: dir)
        )
        let workingWork = TerminalWorkItem(
            workspaceID: wsID, workspaceName: "repo", tabID: UUID(), groupID: groupID,
            session: TerminalSession(title: "claude", workingDirectory: dir, agentState: AgentSessionState(status: .working))
        )
        let inputWork = TerminalWorkItem(
            workspaceID: wsID, workspaceName: "repo", tabID: UUID(), groupID: groupID,
            session: TerminalSession(title: "codex", workingDirectory: dir, agentState: AgentSessionState(status: .needsInput))
        )
        let errorWork = TerminalWorkItem(
            workspaceID: wsID, workspaceName: "repo", tabID: UUID(), groupID: groupID,
            session: TerminalSession(title: "agy", workingDirectory: dir, agentState: AgentSessionState(status: .error))
        )

        let summaryWithError = TerminalSmartTitleResolver.summarizePod(works: [idleWork, workingWork, inputWork, errorWork])
        #expect(summaryWithError.totalTerminals == 4)
        #expect(summaryWithError.errorCount == 1)
        #expect(summaryWithError.needsInputCount == 1)
        #expect(summaryWithError.workingCount == 1)
        #expect(summaryWithError.attentionCount == 2)
        #expect(summaryWithError.highestPriorityTerminal?.tabID == errorWork.tabID)

        let summaryWithoutError = TerminalSmartTitleResolver.summarizePod(works: [idleWork, workingWork, inputWork])
        #expect(summaryWithoutError.highestPriorityTerminal?.tabID == inputWork.tabID)
    }
}
