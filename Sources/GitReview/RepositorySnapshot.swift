import Foundation
import GitReviewCore

enum GitPath {
    /// Foundation resolves /private/var aliases differently when the final
    /// directory is absent. Resolve the existing ancestor before appending
    /// missing components so unavailable checkouts retain their identity.
    static func canonical(_ url: URL) -> URL {
        var ancestor = url.standardizedFileURL
        var missingComponents: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
            missingComponents.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
        var resolved = ancestor.resolvingSymlinksInPath()
        for component in missingComponents.reversed() {
            resolved.appendPathComponent(component, isDirectory: true)
        }
        return URL(fileURLWithPath: resolved.path, isDirectory: true)
    }
}

struct RepositorySnapshot: Identifiable, Equatable, Sendable {
    let path: URL
    let workspaceRoot: URL
    let commonDirectory: URL
    let repositoryPath: URL
    let worktree: GitWorktree
    let isUnavailable: Bool
    let worktreeDiscoveryError: String?
    let branch: String
    let upstream: String?
    let ahead: Int
    let behind: Int
    let changes: [GitFileChange]
    let branches: [BranchTrackingStatus]
    let remoteURL: String?
    let lastCommitHash: String?
    let lastCommitAge: String?
    let lastCommitSubject: String?
    var fetchError: String?
    let statusError: String?
    var review = RepositoryReview()

    var hasMissingDirectory: Bool { CheckoutFolder.isMissing(path) }
    var id: String { path.path }
    var name: String { path.lastPathComponent }
    var relativePath: String {
        let rootPath = workspaceRoot.standardizedFileURL.path
        let repoPath = path.standardizedFileURL.path
        if repoPath == rootPath { return name }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return repoPath.hasPrefix(prefix) ? String(repoPath.dropFirst(prefix.count)) : repoPath
    }
    var stagedCount: Int { changes.filter(\.isStaged).count }
    var modifiedCount: Int { changes.filter(\.isModified).count }
    var untrackedCount: Int { changes.filter(\.isUntracked).count }
    var conflictCount: Int { changes.filter(\.isConflicted).count }
    var workingTreeChangeCount: Int { changes.count }
    var unpublishedBranches: [BranchTrackingStatus] { branches.filter(\.needsPush) }
    var unpublishedCommitCount: Int { branches.reduce(0) { $0 + $1.ahead } }
    var localOnlyBranchCount: Int { branches.filter { $0.upstream == nil }.count }
    var currentBranchTracking: BranchTrackingStatus? { branches.first { $0.name == branch } }
    var currentBranchNeedsPush: Bool { currentBranchTracking?.canPublish == true || currentBranchTracking?.canPush == true || ahead > 0 }
    var canAccessCheckout: Bool { !isUnavailable && statusError == nil }
    var checkoutNeedsAttention: Bool {
        !canAccessCheckout || !changes.isEmpty || currentBranchNeedsPush || behind > 0
            || currentBranchTracking?.upstreamGone == true || hasDetachedWork
    }
    var hasDetachedWork: Bool {
        worktree.isDetached && worktree.head.map { review.unanchored.contains($0) } == true
    }
    var checkoutStatusLabel: String {
        if isUnavailable { return "Unavailable" }
        if statusError != nil { return "Git error" }
        if conflictCount > 0 { return "Conflicts" }
        if !changes.isEmpty { return "Uncommitted" }
        if hasDetachedWork { return "Detached commit" }
        if currentBranchTracking?.upstreamGone == true { return "Upstream gone" }
        if ahead > 0 && behind > 0 { return "Diverged" }
        if currentBranchNeedsPush { return "Needs push" }
        if behind > 0 { return "Behind remote" }
        return "Clean checkout"
    }
}

/// Shared branch state is counted once, while each checkout keeps its own
/// working tree, selection identity, and action path.
struct RepositoryGroup: Identifiable, Sendable {
    let id: String
    let worktrees: [RepositorySnapshot]
    let findings: [ReviewFinding]

    init(id: String, worktrees: [RepositorySnapshot]) {
        self.id = id
        self.worktrees = worktrees
        findings = ReviewFinding.findings(for: worktrees)
    }

    static func grouping(_ snapshots: [RepositorySnapshot]) -> [RepositoryGroup] {
        Dictionary(grouping: snapshots, by: { $0.commonDirectory.path }).map { id, values in
            let unique = Dictionary(grouping: values, by: \.id).compactMap { $0.value.first }
            return RepositoryGroup(id: id, worktrees: unique.sorted { lhs, rhs in
                let leftMain = lhs.path == lhs.repositoryPath
                let rightMain = rhs.path == rhs.repositoryPath
                if leftMain != rightMain { return leftMain }
                return lhs.path.path.localizedStandardCompare(rhs.path.path) == .orderedAscending
            })
        }.sorted { $0.id < $1.id }
    }

    var primary: RepositorySnapshot { worktrees[0] }
    var name: String { primary.repositoryPath.lastPathComponent }
    var path: URL { primary.repositoryPath }
    var actionCheckout: RepositorySnapshot { worktrees.first(where: \.canAccessCheckout) ?? primary }
    var preferredCheckout: RepositorySnapshot {
        worktrees.first { $0.canAccessCheckout && $0.checkoutNeedsAttention }
            ?? worktrees.first(where: \.canAccessCheckout) ?? primary
    }
    var needsAttention: Bool { !findings.isEmpty }
    var isClean: Bool { !needsAttention }
    var workingTreeChangeCount: Int { worktrees.reduce(0) { $0 + $1.workingTreeChangeCount } }
    var unavailableCount: Int { worktrees.filter(\.isUnavailable).count }
    var unpublishedBranches: [BranchTrackingStatus] { primary.unpublishedBranches }
    var unpublishedCommitCount: Int { primary.unpublishedCommitCount }
    var riskRank: Int { findings.first?.priority ?? 0 }
    var statusLabel: String { findings.first?.title ?? "No findings" }
    var linked: [RepositorySnapshot] { worktrees.filter { $0.path != path } }

    func matches(_ query: String) -> Bool {
        name.localizedCaseInsensitiveContains(query) || findings.contains { $0.matches(query) }
            || primary.review.refs.contains { $0.name.localizedCaseInsensitiveContains(query) || $0.subject.localizedCaseInsensitiveContains(query) }
            || worktrees.contains { checkout in
                [checkout.path.path, checkout.branch, checkout.upstream ?? "", checkout.lastCommitSubject ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(query) }
            }
    }
}
