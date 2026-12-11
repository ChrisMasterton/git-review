import Foundation

struct ReviewHistory: Sendable {
    let commits: String
    let files: String

    /// Only compare the captured commits. No branch switching, merging or
    /// worktree creation is needed to see the changes on an inactive branch.
    static func read(in checkout: RepositorySnapshot, tip: ReviewRef, base: ReviewRef?) throws -> Self {
        try CommitService.requireCheckout(checkout)
        func read(_ arguments: [String]) throws -> String {
            let result = GitCommand.run(["-C", checkout.path.path] + arguments)
            guard result.exitCode == 0 else {
                throw CommitFlowError.command(result.error.isEmpty ? "History unavailable. Refresh and try again." : result.error)
            }
            return result.output
        }
        if tip.id.hasPrefix("stash@{") {
            return try Self(commits: tip.subject, files: read(["stash", "show", "--stat", "--include-untracked", tip.oid]))
        }
        let range = base.map { "\($0.oid)..\(tip.oid)" } ?? tip.oid
        let commits = try read(["log", "--no-color", "--max-count=20", "--format=%h  %s  ·  %ar", range, "--"])
        let diff = base.map { "\($0.oid)...\(tip.oid)" } ?? tip.oid
        let files = try read([base == nil ? "show" : "diff", "--no-color", "--no-ext-diff", "--stat=85,60,40"] +
                             (base == nil ? ["--format="] : []) + [diff, "--"])
        return Self(commits: commits, files: files)
    }
}
