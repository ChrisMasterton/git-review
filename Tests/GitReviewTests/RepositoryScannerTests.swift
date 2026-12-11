import Foundation
import Testing
@testable import GitReview

private final class GitFixture {
    let directory: URL
    let watched: URL
    let main: URL
    let remote: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("git-review-tests-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        watched = directory.appendingPathComponent("watched")
        main = watched.appendingPathComponent("example")
        remote = directory.appendingPathComponent("origin.git")
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        try git(["init", "--bare", remote.path])
        try git(["init", "--initial-branch=main", main.path])
        try git(["-C", main.path, "config", "user.name", "Fixture"])
        try git(["-C", main.path, "config", "user.email", "fixture@example.invalid"])
        try git(["-C", main.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Initial"])
        try git(["-C", main.path, "remote", "add", "origin", remote.path])
        try git(["-C", main.path, "push", "--set-upstream", "origin", "main"])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    @discardableResult
    func git(_ arguments: [String]) throws -> String {
        let result = GitCommand.run(arguments)
        guard result.exitCode == 0 else { throw FixtureError.git(result.error) }
        return result.output
    }

    func addWorktree(_ relativePath: String, branch: String? = nil) throws -> URL {
        let path = directory.appendingPathComponent(relativePath)
        var args = ["-C", main.path, "worktree", "add"]
        if let branch { args += ["-b", branch] } else { args += ["--detach"] }
        try git(args + [path.path, "HEAD"])
        return path
    }

    func dirty(_ checkout: URL) throws {
        try "unfinished work\n".write(to: checkout.appendingPathComponent("unfinished.txt"), atomically: true, encoding: .utf8)
    }

    enum FixtureError: Error { case git(String) }
}

private final class CommandRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    let failWorktreeList: Bool

    init(failWorktreeList: Bool = false) { self.failWorktreeList = failWorktreeList }

    var runner: GitCommandRunner {
        GitCommandRunner { [self] arguments, timeout in
            lock.lock()
            calls.append(arguments)
            lock.unlock()
            if failWorktreeList && arguments.contains("worktree") && arguments.contains("list") {
                return CommandResult(output: "", error: "Simulated worktree listing failure", exitCode: 1)
            }
            return GitCommand.run(arguments, timeout: timeout)
        }
    }

    func count(_ command: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return calls.filter { $0.contains(command) }.count
    }
}

@Test func discoversHiddenAndExternalDirtyWorktreesAsOneRepository() async throws {
    let fixture = try GitFixture()
    let hidden = try fixture.addWorktree("watched/.hidden/外部 checkout")
    let external = try fixture.addWorktree("external/example", branch: "feature/external")
    try fixture.dirty(hidden)
    try fixture.dirty(external)
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let groups = RepositoryGroup.grouping(snapshots)
    let group = try #require(groups.first)
    #expect(groups.count == 1)
    #expect(group.worktrees.count == 3)
    #expect(group.name == "example")
    #expect(group.workingTreeChangeCount == 2)
    #expect(group.needsAttention)
    #expect(group.matches("feature/external"))
    #expect(group.matches(hidden.path))
    let detached = try #require(snapshots.first { $0.path.path == hidden.path })
    #expect(detached.worktree.isDetached)
    #expect(detached.branch == "(detached)")
    #expect(detached.changes.map(\.path) == ["unfinished.txt"])
    try CommitService.requireCheckout(detached)
    #expect(snapshots.first { $0.path.path == fixture.main.path }?.changes.isEmpty == true)
    #expect(snapshots.allSatisfy { $0.worktreeDiscoveryError == nil && $0.canAccessCheckout })
}

@Test @MainActor func groupSelectionAndMetricsKeepCheckoutActionsScoped() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("external/linked", branch: "feature/selected")
    try fixture.dirty(linked)
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let store = RepositoryStore()
    store.repositories = snapshots
    let group = try #require(store.visibleRepositories.first)
    #expect(store.attentionCount == 1)
    #expect(store.uncommittedCount == 1)
    #expect(store.cleanCount == 0)
    store.selectGroup(group.id)
    #expect(store.selectedRepository?.path.path == linked.path)
    store.select(group.primary.id)
    #expect(store.selectedRepository?.path.path == fixture.main.path)
    #expect(store.selectedGroup?.id == group.id)
    store.query = "feature/selected"
    #expect(store.visibleRepositories.count == 1)
    // Opening the group again preserves the explicitly selected checkout.
    store.selectGroup(group.id)
    #expect(store.selectedRepository?.path.path == fixture.main.path)
}

@Test func lockedWorktreeStillReportsItsWorkingTreeChanges() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("external/locked")
    try fixture.git(["-C", fixture.main.path, "worktree", "lock", "--reason", "Portable drive", linked.path])
    try fixture.dirty(linked)
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let checkout = try #require(snapshots.first { $0.path.path == linked.path })
    #expect(checkout.worktree.lockReason == "Portable drive")
    #expect(checkout.canAccessCheckout)
    #expect(checkout.workingTreeChangeCount == 1)
}

@Test func deduplicatesOverlappingRootsAndFetchesSharedRefsOnlyOnce() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("watched/linked", branch: "feature/ahead")
    try fixture.git(["-C", linked.path, "push", "--set-upstream", "origin", "feature/ahead"])
    try fixture.git(["-C", linked.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Unpublished"])
    let recorder = CommandRecorder()
    let snapshots = await RepositoryScanner.scan(
        roots: [fixture.watched, fixture.main, linked, fixture.watched], fetchRemotes: true, command: recorder.runner
    )
    let groups = RepositoryGroup.grouping(snapshots)
    #expect(snapshots.count == 2)
    #expect(groups.count == 1)
    #expect(groups.first?.unpublishedCommitCount == 1)
    #expect(groups.first?.unpublishedBranches.count == 1)
    #expect(recorder.count("fetch") == 1)
    #expect(recorder.count("for-each-ref") == 1)
    #expect(recorder.count("list") == 1)
}

@Test func pushRefreshFetchesMatchingRemotesByLocationAndPreservesRefspecs() async throws {
    let fixture = try GitFixture()
    let peer = fixture.watched.appendingPathComponent("peer")
    let unrelated = fixture.directory.appendingPathComponent("archive.git")
    let alias = fixture.directory.appendingPathComponent("shared alias.git")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.remote)
    try fixture.git(["clone", "--branch", "main", "--origin", "mirror", fixture.remote.path, peer.path])
    try fixture.git(["clone", "--bare", fixture.remote.path, unrelated.path])
    try fixture.git(["-C", peer.path, "config", "url.\(alias.absoluteString).insteadOf", "fixture:shared"])
    try fixture.git(["-C", peer.path, "remote", "set-url", "mirror", "fixture:shared"])
    try fixture.git(["-C", peer.path, "remote", "add", "archive", unrelated.path])
    try fixture.git(["-C", fixture.main.path, "remote", "set-url", "--push", "origin", fixture.remote.absoluteString])
    _ = try fixture.addWorktree("watched/linked", branch: "linked")
    try fixture.git(["-C", fixture.main.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Ahead"])

    let before = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let source = try #require(before.first { $0.path.path == fixture.main.path })
    let push = try CommitService.push(repository: source)
    #expect(push.destinations == [.file(GitPath.canonical(fixture.remote))])

    let recorder = CommandRecorder()
    let after = await RepositoryScanner.scan(
        roots: [fixture.watched], fetchScope: .matching(push.destinations), command: recorder.runner
    )
    let updated = try #require(after.first { $0.path.path == peer.path })
    #expect(updated.upstream == "mirror/main")
    #expect(updated.behind == 1)
    #expect(updated.fetchError == nil)
    #expect(recorder.count("fetch") == 2)
    #expect(try fixture.git(["-C", peer.path, "for-each-ref", "refs/remotes/archive"]).isEmpty)
}

@Test func missingWorktreeRemainsVisibleAndPreventsCleanStatus() async throws {
    let fixture = try GitFixture()
    let missing = try fixture.addWorktree("external/missing")
    try FileManager.default.removeItem(at: missing)
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let group = try #require(RepositoryGroup.grouping(snapshots).first)
    let checkout = try #require(snapshots.first { $0.path.lastPathComponent == "missing" })
    #expect(checkout.path.path == missing.path)
    #expect(group.worktrees.count == 2)
    #expect(group.unavailableCount == 1)
    #expect(group.needsAttention)
    #expect(!group.isClean)
    #expect(checkout.isUnavailable)
    #expect(!checkout.canAccessCheckout)
    #expect(checkout.checkoutStatusLabel == "Unavailable")
    #expect(checkout.statusError != nil)
}

@Test func failedWorktreeDiscoveryKeepsKnownCheckoutButReportsIncompleteCoverage() async throws {
    let fixture = try GitFixture()
    let snapshots = await RepositoryScanner.scan(
        roots: [fixture.watched], fetchRemotes: false, command: CommandRecorder(failWorktreeList: true).runner
    )
    let group = try #require(RepositoryGroup.grouping(snapshots).first)
    #expect(group.worktrees.count == 1)
    #expect(group.primary.worktreeDiscoveryError == "Simulated worktree listing failure")
    #expect(group.primary.canAccessCheckout)
    #expect(!group.isClean)
}

@Test func discoversMainAndSiblingCheckoutsWhenOnlyLinkedCheckoutIsWatched() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("external/linked")
    let sibling = try fixture.addWorktree("external/sibling")
    try fixture.dirty(sibling)
    let snapshots = await RepositoryScanner.scan(roots: [linked], fetchRemotes: false)
    let group = try #require(RepositoryGroup.grouping(snapshots).first)
    #expect(group.worktrees.count == 3)
    #expect(group.primary.path.path == fixture.main.path)
    #expect(group.name == "example")
    #expect(group.preferredCheckout.path.path == sibling.path)
}

@Test func checkoutWhoseGitFileDisappearsCannotFallBackToParentRepository() async throws {
    let fixture = try GitFixture()
    let nested = try fixture.addWorktree("watched/example/nested")
    let before = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let snapshot = try #require(before.first { $0.path.path == nested.path })
    try FileManager.default.removeItem(at: nested.appendingPathComponent(".git"))
    try fixture.dirty(nested)
    let after = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    #expect(after.first { $0.path.path == nested.path }?.isUnavailable == true)
    #expect(throws: CommitFlowError.self) { try CommitService.requireCheckout(snapshot) }
}

@Test func separateClonesWithTheSameRemoteRemainSeparateRepositories() async throws {
    let fixture = try GitFixture()
    let clone = fixture.watched.appendingPathComponent("separate-clone")
    try fixture.git(["clone", "--branch", "main", fixture.remote.path, clone.path])
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let groups = RepositoryGroup.grouping(snapshots)
    #expect(groups.count == 2)
    #expect(groups.allSatisfy { $0.worktrees.count == 1 })
}

@Test @MainActor func failedFetchStaysVisibleInAttentionUntilRemoteRecovers() async throws {
    let fixture = try GitFixture()
    let control = try GitFixture()
    let offline = fixture.directory.appendingPathComponent("offline-origin.git")
    let base = try fixture.git(["-C", fixture.main.path, "rev-parse", "HEAD"])
    try FileManager.default.moveItem(at: fixture.remote, to: offline)
    let suiteName = "git-review-fetch-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = RepositoryStore(defaults: defaults)
    store.roots = [fixture.watched, control.watched]
    store.fetchRemotes = true
    store.refresh()
    for _ in 0..<500 {
        if !store.isRefreshing { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!store.isRefreshing)
    let repository = try #require(store.repositories.first { $0.path.path == fixture.main.path })
    #expect(repository.fetchError != nil)
    #expect(repository.canAccessCheckout && repository.changes.isEmpty)
    #expect(repository.branch == "main" && repository.upstream == "origin/main")
    #expect(repository.unpublishedBranches.isEmpty && repository.behind == 0)
    #expect(store.fetchWarningCount == 1)
    #expect(store.visibleRepositories.map(\.id) == [repository.commonDirectory.path])
    #expect(store.visibleRepositories.first?.statusLabel == "Fetch failed")
    #expect(store.attentionCount == 1 && store.cleanCount == 1)
    #expect(store.statusText == "1 of 2 repositories need attention")
    #expect(try fixture.git(["-C", fixture.main.path, "rev-parse", "HEAD"]) == base)

    try FileManager.default.moveItem(at: offline, to: fixture.remote)
    store.refresh()
    for _ in 0..<500 {
        if !store.isRefreshing { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!store.isRefreshing)
    #expect(store.fetchWarningCount == 0 && store.attentionCount == 0)
    #expect(store.cleanCount == 2 && store.visibleRepositories.isEmpty)
    #expect(store.statusText == "All 2 repositories are up to date")
    #expect(try fixture.git(["-C", fixture.main.path, "rev-parse", "HEAD"]) == base)
}

@Test func refreshClearsAttentionWhenLinkedCheckoutBecomesClean() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("external/linked")
    try fixture.dirty(linked)
    let dirty = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    #expect(RepositoryGroup.grouping(dirty).first?.needsAttention == true)
    try FileManager.default.removeItem(at: linked.appendingPathComponent("unfinished.txt"))
    let clean = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    #expect(RepositoryGroup.grouping(clean).first?.isClean == true)
    #expect(Set(dirty.map(\.id)) == Set(clean.map(\.id)))
}

@Test(arguments: [true, false]) @MainActor
func stoppingWatchingDuringRefreshCannotRestoreRemovedRepositories(_ removeAll: Bool) async throws {
    let removed = try GitFixture()
    let retained = try GitFixture()
    try removed.dirty(removed.main)
    try retained.dirty(retained.main)
    let suiteName = "git-review-refresh-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set((removeAll ? [removed.watched] : [removed.watched, retained.watched]).map(\.path), forKey: "repositoryRoots")
    defaults.set(false, forKey: "fetchRemotes")
    let store = RepositoryStore(defaults: defaults)
    store.repositories = await RepositoryScanner.scan(roots: store.roots, fetchRemotes: false)
    store.select(removed.main.path)

    store.refresh()
    #expect(store.isRefreshing)
    // This is the actual Stop Watching action. The first scan has captured
    // its roots, and no main-actor suspension lets its completion race ahead.
    store.removeRoot(removed.watched)
    for _ in 0..<500 {
        if !store.isRefreshing { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!store.isRefreshing)
    #expect(store.roots.map(\.path) == (removeAll ? [] : [retained.watched.path]))
    #expect(store.repositories.map(\.path.path) == (removeAll ? [] : [retained.main.path]))
    #expect(store.selectedRepositoryID == nil)
    let reloaded = RepositoryStore(defaults: defaults)
    #expect(reloaded.roots == store.roots)
    #expect(!reloaded.fetchRemotes)
    if removeAll { #expect(store.statusText == "Add a folder to begin") }
}

@Test func bulkCleanupRunsOncePerRepositoryAndPreservesCheckedOutBranches() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("external/linked", branch: "feature/checked-out")
    try fixture.git(["-C", fixture.main.path, "branch", "feature/gone"])
    for branch in ["feature/gone", "feature/checked-out"] {
        try fixture.git(["-C", fixture.main.path, "push", "--set-upstream", "origin", branch])
        try fixture.git(["--git-dir", fixture.remote.path, "update-ref", "-d", "refs/heads/\(branch)"])
    }
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched, linked], fetchRemotes: true)
    let result = await RepositoryScanner.cleanupGoneBranches(in: snapshots)
    #expect(result.deletedCount == 1)
    #expect(result.failures.count == 1)
    #expect(result.failures.first?.branchName == "feature/checked-out")
    let remaining = try fixture.git(["-C", linked.path, "branch", "--show-current"])
    #expect(remaining == "feature/checked-out")
}

@Test func removesOnlyTheSelectedCleanWorktreeAndKeepsItsBranch() async throws {
    let fixture = try GitFixture()
    let target = try fixture.addWorktree("external/target", branch: "feature/keep")
    let sibling = try fixture.addWorktree("external/sibling")
    try fixture.git(["-C", target.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Keep this commit"])
    let tip = try fixture.git(["-C", target.path, "rev-parse", "HEAD"])
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let checkout = try #require(snapshots.first { $0.path.path == target.path })
    _ = try WorktreeRemoval.remove(checkout)
    #expect(!FileManager.default.fileExists(atPath: target.path))
    #expect(FileManager.default.fileExists(atPath: sibling.path))
    #expect(FileManager.default.fileExists(atPath: fixture.main.path))
    #expect(try fixture.git(["-C", fixture.main.path, "rev-parse", "feature/keep"]) == tip)
    let after = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    #expect(after.count == 2)
    #expect(!after.contains { $0.path.path == target.path })
}

@Test func removingMissingWorktreeDoesNotPruneOtherMissingRegistrations() async throws {
    let fixture = try GitFixture()
    let target = try fixture.addWorktree("external/target")
    let other = try fixture.addWorktree("external/other")
    try FileManager.default.removeItem(at: target)
    try FileManager.default.removeItem(at: other)
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let checkout = try #require(snapshots.first { $0.path.path == target.path })
    _ = try WorktreeRemoval.remove(checkout)
    let after = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    #expect(after.count == 2)
    #expect(after.contains { $0.path.path == other.path && $0.isUnavailable })
    #expect(!after.contains { $0.path.path == target.path })
}

@Test(arguments: ["dirty", "locked", "changed-head", "replaced-directory"])
func refusesWorktreeThatChangesAfterReview(_ change: String) async throws {
    let fixture = try GitFixture()
    let target = try fixture.addWorktree("external/target", branch: "feature/test")
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let checkout = try #require(snapshots.first { $0.path.path == target.path })
    switch change {
    case "dirty": try fixture.dirty(target)
    case "locked": try fixture.git(["-C", fixture.main.path, "worktree", "lock", target.path])
    case "changed-head":
        try fixture.git(["-C", target.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Concurrent commit"])
    default:
        try FileManager.default.removeItem(at: target.appendingPathComponent(".git"))
        try fixture.dirty(target)
    }
    #expect(throws: CommitFlowError.self) { try WorktreeRemoval.remove(checkout) }
    #expect(FileManager.default.fileExists(atPath: target.path))
}

@Test func refusesMainWorktreeRemoval() async throws {
    let fixture = try GitFixture()
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let main = try #require(snapshots.first)
    #expect(WorktreeRemoval.disabledReason(for: main) != nil)
    #expect(throws: CommitFlowError.self) { try WorktreeRemoval.remove(main) }
    #expect(FileManager.default.fileExists(atPath: fixture.main.path))
}

@Test func removesDetachedWorktreeWithoutRetainingRef() async throws {
    let fixture = try GitFixture()
    let target = try fixture.addWorktree("external/detached")
    try fixture.git(["-C", target.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Unreferenced commit"])
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let checkout = try #require(snapshots.first { $0.path.path == target.path })
    _ = try WorktreeRemoval.remove(checkout)
    #expect(!FileManager.default.fileExists(atPath: target.path))

}

@Test @MainActor func removalRequiresAConfirmationRequestAndCanBeCancelled() async throws {
    let fixture = try GitFixture()
    let target = try fixture.addWorktree("external/target")
    let snapshots = await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false)
    let checkout = try #require(snapshots.first { $0.path.path == target.path })
    let store = RepositoryStore()
    store.repositories = snapshots
    store.removeWorktree(checkout)
    #expect(!store.isRemovingWorktree)
    #expect(FileManager.default.fileExists(atPath: target.path))
    store.requestWorktreeRemoval(checkout)
    #expect(store.worktreeToRemove?.id == checkout.id)
    #expect(FileManager.default.fileExists(atPath: target.path))
    store.cancelWorktreeRemoval()
    #expect(FileManager.default.fileExists(atPath: target.path))
}

@Test @MainActor func confirmedRemovalRefreshesTheGroupAndSelectsRemainingCheckout() async throws {
    let fixture = try GitFixture()
    let target = try fixture.addWorktree("external/target")
    let store = RepositoryStore()
    store.roots = [fixture.watched]
    store.repositories = await RepositoryScanner.scan(roots: store.roots, fetchRemotes: false)
    let checkout = try #require(store.repositories.first { $0.path.path == target.path })
    store.select(checkout.id)
    store.requestWorktreeRemoval(checkout)
    store.removeWorktree(checkout)
    for _ in 0..<200 {
        if !store.isRemovingWorktree && !store.isRefreshing { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!store.isRemovingWorktree && !store.isRefreshing)
    #expect(store.commitFlowError == nil)
    #expect(store.worktreeToRemove == nil)
    #expect(store.repositories.count == 1)
    #expect(store.selectedRepository?.path.path == fixture.main.path)
    #expect(!FileManager.default.fileExists(atPath: target.path))
}

@Test @MainActor func overviewFindsWorkAcrossTwoClonesWithoutSwitchingBranches() async throws {
    let fixture = try GitFixture()
    let laptop = fixture.directory.appendingPathComponent("laptop")
    let scratch = fixture.directory.appendingPathComponent("scratch")
    let mini = fixture.main
    let search = "feature/checkout"
    try fixture.git(["clone", "-b", "main", fixture.remote.path, laptop.path])
    for repo in [laptop, mini] {
        try fixture.git(["-C", repo.path, "config", "user.name", "Test"])
        try fixture.git(["-C", repo.path, "config", "user.email", "test@example.invalid"])
        try fixture.git(["-C", repo.path, "config", "commit.gpgsign", "false"])
    }
    func commit(_ repo: URL, _ file: String, _ message: String) throws {
        try message.write(to: repo.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try fixture.git(["-C", repo.path, "add", file])
        try fixture.git(["-C", repo.path, "commit", "-m", message])
    }
    try fixture.git(["-C", mini.path, "switch", "-c", search])
    try commit(mini, "billing.txt", "Collect a billing address")
    try fixture.git(["-C", mini.path, "push", "-u", "origin", search])
    try fixture.git(["-C", laptop.path, "fetch"])
    try fixture.git(["-C", laptop.path, "branch", "--track", search, "origin/" + search])
    try commit(mini, "postal.txt", "Validate postal codes")
    try fixture.git(["-C", mini.path, "push"])
    try fixture.git(["-C", mini.path, "switch", "-c", "feature/receipt", "main"])
    try commit(mini, "receipt.txt", "Email itemized receipts")
    try fixture.git(["-C", mini.path, "push", "-u", "origin", "feature/receipt"])
    try fixture.git(["-C", laptop.path, "worktree", "add", "--detach", scratch.path])
    try commit(scratch, "draft.txt", "Save a draft invoice")
    try fixture.dirty(laptop)
    try fixture.git(["-C", laptop.path, "stash", "push", "-u", "-m", "Invoice layout"])

    let store = RepositoryStore()
    store.repositories = await RepositoryScanner.scan(roots: [laptop], fetchRemotes: true)
    let group = try #require(store.visibleRepositories.first)
    #expect(store.attentionCount == 1 && store.cleanCount == 0)
    #expect(group.primary.review.base?.name == "origin/main")
    #expect(group.primary.review.fetchedAt != nil)
    #expect(group.findings.count == 4)
    #expect(group.branchInventory(matching: "billing").first?.tip?.name == search)
    #expect(group.branchInventory(matching: "postal").first?.tip?.name == "origin/" + search)
    #expect(group.branchInventory(matching: "Initial").count == 2)
    #expect(group.preferredCheckout.path.path == scratch.path)
    #expect(group.findings.contains { $0.title == "Detached commit" && $0.checkoutID == scratch.path })
    for query in [search, "feature/receipt", "postal codes", "invoice"] {
        store.query = query
        #expect(store.visibleRepositories.map(\.id) == [group.id])
    }
    let incoming = try #require(group.findings.first { $0.kind == .incoming })
    #expect(incoming.checkoutID == nil)
    let tip = try #require(incoming.tip)
    let base = try #require(incoming.compareTo)
    // The remote ref advances again before Inspect. Read the reviewed pair.
    try fixture.git(["-C", mini.path, "switch", search])
    try commit(mini, "newer.txt", "Later change")
    try fixture.git(["-C", mini.path, "push"])
    try fixture.git(["-C", laptop.path, "fetch"])
    let history = try ReviewHistory.read(in: group.primary, tip: tip, base: base)
    #expect(history.commits.contains("Validate postal codes"))
    #expect(!history.commits.contains("Later change"))
    #expect(history.files.contains("postal.txt") && !history.files.contains("billing.txt"))
    let stash = try #require(group.primary.review.stashes.first)
    let saved = try ReviewHistory.read(in: group.primary, tip: stash, base: nil)
    #expect(saved.files.contains("unfinished.txt"))
    let remote = try #require(group.findings.first { $0.kind == .branches })
    #expect(remote.tip?.name == "origin/feature/receipt")
    #expect(try fixture.git(["-C", laptop.path, "branch", "--show-current"]) == "main")
    #expect(try fixture.git(["-C", laptop.path, "status", "--porcelain"]).isEmpty)
}

@Test @MainActor func pushedWorkStaysVisibleUntilIncludedInTheChosenBase() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("topic", branch: "feature/weekly")
    try fixture.git(["-C", linked.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Weekly plan"])
    try fixture.git(["-C", linked.path, "push", "-u", "origin", "feature/weekly"])
    try fixture.git(["-C", linked.path, "push", "origin", "HEAD:refs/heads/release"])
    let suite = "overview-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set([fixture.watched.path], forKey: "repositoryRoots")
    let store = RepositoryStore(defaults: defaults)
    store.refresh()
    func settle(_ store: RepositoryStore) async throws {
        for _ in 0..<500 where store.isRefreshing { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!store.isRefreshing)
    }
    try await settle(store)
    let group = try #require(store.visibleRepositories.first)
    #expect(group.findings.filter { $0.kind == .branches }.count == 2)
    #expect(group.findings.contains { $0.tip?.name == "feature/weekly" && $0.checkoutID == linked.path })
    #expect(!group.findings.contains { $0.tip?.name == "origin/feature/weekly" })
    #expect(group.unpublishedBranches.isEmpty)
    #expect(group.linked.first?.integrationLabel == "Commit outside origin/main")
    #expect(group.linked.first?.worktreeFinding.title != "Review for cleanup")
    store.setComparisonBranch("refs/remotes/origin/release", for: group)
    try await settle(store)
    #expect(store.attentionCount == 0)
    #expect(store.repositoryGroups.first?.linked.first?.integrationLabel == "Commit in origin/release")
    #expect(store.repositoryGroups.first?.primary.review.fetchedAt == group.primary.review.fetchedAt)
    let relaunched = RepositoryStore(defaults: defaults)
    relaunched.refresh()
    try await settle(relaunched)
    #expect(relaunched.repositoryGroups.first?.primary.review.base?.name == "origin/release")
    try fixture.git(["-C", linked.path, "push", "origin", "--delete", "release"])
    relaunched.refresh()
    try await settle(relaunched)
    #expect(relaunched.visibleRepositories.first?.primary.review.base == nil)
    #expect(relaunched.visibleRepositories.first?.findings.contains { $0.kind == .checks } == true)
    relaunched.setComparisonBranch(nil, for: group)
    try await settle(relaunched)
    #expect(relaunched.visibleRepositories.first?.findings.count == 1)
    try fixture.git(["-C", fixture.main.path, "merge", "--ff-only", "feature/weekly"])
    try fixture.git(["-C", fixture.main.path, "push"])
    relaunched.refresh()
    try await settle(relaunched)
    #expect(relaunched.attentionCount == 0)
    #expect(relaunched.repositoryGroups.first?.linked.count == 1)
    #expect(relaunched.repositoryGroups.first?.linked.first?.worktreeFinding.title == "Review for cleanup")
    try fixture.dirty(linked)
    relaunched.refresh()
    try await settle(relaunched)
    #expect(relaunched.repositoryGroups.first?.linked.first?.worktreeFinding.title == "Uncommitted")
}

@Test func divergentInactiveBranchShowsBothSidesAndComparisonErrorsStayVisible() async throws {
    let fixture = try GitFixture()
    let repo = fixture.main
    try fixture.git(["-C", repo.path, "switch", "-c", "topic"])
    try fixture.git(["-C", repo.path, "push", "-u", "origin", "topic"])
    try fixture.git(["-C", repo.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Laptop"])
    try fixture.git(["-C", repo.path, "switch", "main"])
    try fixture.git(["-C", repo.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Mini"])
    try fixture.git(["-C", repo.path, "push", "origin", "HEAD:topic"])
    let snapshots = await RepositoryScanner.scan(roots: [repo], fetchRemotes: false)
    let group = try #require(RepositoryGroup.grouping(snapshots).first)
    #expect(group.statusLabel == "Diverged")
    let first = try #require(group.findings.first)
    #expect(first.reason.contains("1 ahead, 1 behind"))
    #expect(first.tip?.subject == "Mini" && first.compareTo?.subject == "Laptop")
    #expect(group.primary.review.fetchedAt == nil)
    let failing = GitCommandRunner { arguments, timeout in
        if arguments.contains("--merged") { return CommandResult(output: "", error: "Unavailable", exitCode: 1) }
        return GitCommand.run(arguments, timeout: timeout)
    }
    let partial = await RepositoryScanner.scan(roots: [repo], fetchRemotes: false, command: failing)
    #expect(partial.first?.review.included == nil)
    #expect(RepositoryGroup.grouping(partial).first?.findings.contains { $0.kind == .checks } == true)
}

@Test @MainActor func reportsExchangeLocalStatusWithoutFileNamesOrCommitMessages() async throws {
    let fixture = try GitFixture()
    let linked = try fixture.addWorktree("private-checkout", branch: "feature/weekly")
    try fixture.git(["-C", linked.path, "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Sensitive subject"])
    try fixture.dirty(linked)
    let groups = RepositoryGroup.grouping(await RepositoryScanner.scan(roots: [fixture.watched], fetchRemotes: false))
    let folder = fixture.directory.appendingPathComponent("shared")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let mini = MacReport(id: UUID(), device: "Mini", groups: groups, date: Date())
    #expect(throws: CommitFlowError.self) { try mini.exchange(in: linked) }
    #expect(!FileManager.default.fileExists(atPath: linked.appendingPathComponent(mini.filename).path))
    #expect(try mini.exchange(in: folder).isEmpty)
    let data = try String(contentsOf: folder.appendingPathComponent(mini.filename), encoding: .utf8)
    for hidden in ["unfinished.txt", "Sensitive subject", fixture.directory.path, "private-checkout", "origin.git"] {
        #expect(!data.contains(hidden))
    }
    let suite = "reports-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let laptop = RepositoryStore(defaults: defaults)
    laptop.roots = [fixture.watched]
    #expect(laptop.macReports.folder == nil)
    laptop.macReports.configure(folder)
    laptop.refresh()
    for _ in 0..<500 where laptop.macReports.lastWritten == nil { try await Task.sleep(for: .milliseconds(10)) }
    let report = try #require(laptop.macReports.peers.first)
    #expect(report.device == "Mini" && report.id == mini.id)
    #expect(report.summary(forProjectNamed: "example")?.contains("feature/weekly") == true)
    #expect(report.summary(forProjectNamed: "different") == nil)
    #expect(report.items.map(\.branch) == ["feature/weekly", "feature/weekly"])
    #expect(report.items.map(\.status) == ["1 changed file", "Local branch"])
    let restored = MacReports(defaults: defaults)
    #expect(restored.folder?.path == folder.path)
    restored.refresh(groups: [])
    for _ in 0..<500 where restored.lastWritten == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(restored.peers.map(\.id) == [mini.id])
    #expect(try mini.exchange(in: folder).count == 1)
    restored.configure(nil)
    #expect(MacReports(defaults: defaults).folder == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
}
