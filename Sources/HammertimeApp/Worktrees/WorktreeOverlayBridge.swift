import Foundation
import HammertimeCore

struct WorktreeGitLogOverlayBundle: Sendable, Equatable {
    let overlayNodes: [GitLogOverlayNode]
    let branchAnnotations: [String: GitLogBranchAnnotation]
}

enum WorktreeOverlayBridge {
    /// Collects live worktree WIP overlay nodes and branch annotations for `GitLogDockViewController`.
    static func buildOverlays(
        for repoURL: URL,
        works: [TerminalWorkItem],
        worktreeService: GitWorktreeService
    ) async -> WorktreeGitLogOverlayBundle {
        let resolvedRepo = repoURL.standardizedFileURL.resolvingSymlinksInPath().path
        let entries = (try? await worktreeService.listWorktrees(in: repoURL)) ?? []
        let entryByBranch = Dictionary(
            entries.compactMap { entry -> (String, GitWorktreeEntry)? in
                guard let branch = entry.branch, !branch.isEmpty else { return nil }
                return (branch, entry)
            },
            uniquingKeysWith: { first, _ in first }
        )

        var overlays: [GitLogOverlayNode] = []
        var annotations: [String: GitLogBranchAnnotation] = [:]

        // Annotate all linked worktree branches discovered via git
        for entry in entries where !entry.isMainCheckout {
            guard let branch = entry.branch, !branch.isEmpty else { continue }
            annotations[branch] = GitLogBranchAnnotation(
                branchName: branch,
                isWorktree: true
            )
        }

        // Enrich with live active terminal sessions bound to this repository
        for work in works {
            switch work.session.isolationMode {
            case .worktree(let meta):
                let metaRepoPath = meta.mainRepositoryURL.standardizedFileURL.resolvingSymlinksInPath().path
                guard metaRepoPath == resolvedRepo else { continue }
                let presentation = TerminalSmartTitleResolver.resolve(
                    session: work.session,
                    branchName: meta.branch,
                    workspaceName: work.workspaceName
                )
                annotations[meta.branch] = GitLogBranchAnnotation(
                    branchName: meta.branch,
                    isWorktree: true,
                    agentName: presentation.primaryTitle,
                    agentStatus: work.session.agentState.status,
                    terminalTabID: work.tabID,
                    workspaceID: work.workspaceID
                )

                // Check for uncommitted WIP changes in the worktree directory
                let wtEntry = entryByBranch[meta.branch]
                if let headSHA = wtEntry?.headSHA, !headSHA.isEmpty,
                   FileManager.default.fileExists(atPath: meta.worktreePath.path),
                   let status = try? await worktreeService.gitService.status(in: meta.worktreePath),
                   status.totalChangesCount > 0 {
                    overlays.append(
                        GitLogOverlayNode(
                            id: "wip-wt-\(work.tabID.uuidString)",
                            parentCommitHash: headSHA,
                            branchName: meta.branch,
                            title: "WIP (\(status.totalChangesCount) files) · \(presentation.primaryTitle)",
                            isWorktree: true,
                            agentName: presentation.primaryTitle,
                            agentStatus: work.session.agentState.status,
                            terminalTabID: work.tabID,
                            workspaceID: work.workspaceID,
                            changedFilesCount: status.totalChangesCount
                        )
                    )
                }

            case .local:
                // Annotate main branch if an active local agent runs on it
                guard let mainEntry = entries.first(where: \.isMainCheckout),
                      let mainBranch = mainEntry.branch, !mainBranch.isEmpty,
                      work.session.workingDirectory.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(resolvedRepo) else {
                    continue
                }
                if annotations[mainBranch] == nil {
                    let presentation = TerminalSmartTitleResolver.resolve(
                        session: work.session,
                        branchName: mainBranch,
                        workspaceName: work.workspaceName
                    )
                    annotations[mainBranch] = GitLogBranchAnnotation(
                        branchName: mainBranch,
                        isWorktree: false,
                        agentName: presentation.primaryTitle,
                        agentStatus: work.session.agentState.status,
                        terminalTabID: work.tabID,
                        workspaceID: work.workspaceID
                    )
                }
            }
        }

        return WorktreeGitLogOverlayBundle(
            overlayNodes: overlays,
            branchAnnotations: annotations
        )
    }
}
