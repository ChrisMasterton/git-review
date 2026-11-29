import Foundation
import GitReviewCore
import Testing
@testable import GitReview

private func workflowCheckout(_ name: String = "main") -> RepositorySnapshot {
    let root = URL(fileURLWithPath: "/tmp/git-review-workflow-fixture", isDirectory: true)
    let path = root.appendingPathComponent(name)
    return RepositorySnapshot(
        path: path, workspaceRoot: root, commonDirectory: root.appendingPathComponent("main/.git"),
        repositoryPath: root.appendingPathComponent("main"),
        worktree: GitWorktree(path: path, branch: "main", head: "reviewed-head"),
        isUnavailable: false, worktreeDiscoveryError: nil,
        branch: "main", upstream: "origin/main", ahead: 1, behind: 0,
        changes: [GitFileChange(path: "file.txt", indexStatus: nil, workTreeStatus: nil, isUntracked: true)],
        branches: [BranchTrackingStatus(name: "main", upstream: "origin/main", ahead: 1, behind: 0)],
        remoteURL: nil, lastCommitHash: nil, lastCommitAge: nil, lastCommitSubject: nil,
        fetchError: nil, statusError: nil
    )
}

@Test func latePreparationCannotReplaceTheCurrentCommitJourney() throws {
    let repository = workflowCheckout()
    let draft = CommitDraft(repository: repository, fingerprint: "reviewed", model: "Manual", summary: "Fixture")
    var flow = CommitFlow()
    flow.requestConsent(for: repository)
    let firstPreparation = flow.beginPreparation(.ai)
    let first = try #require(firstPreparation)
    // SwiftUI dismisses the choice dialog after starting preparation.
    flow.cancelConsent()
    #expect(flow.isPreparing)
    let replacementAccepted = flow.requestConsent(for: workflowCheckout("other"))
    #expect(!replacementAccepted)
    #expect(flow.beginPreparation(.manual) == nil)
    let failed = flow.failPreparation(first)
    #expect(failed)

    flow.requestConsent(for: repository)
    let nextPreparation = flow.beginPreparation(.manual)
    let second = try #require(nextPreparation)
    let lateSuccess = flow.finishPreparation(first, draft: draft, message: "Late AI response")
    let lateFailure = flow.failPreparation(first)
    #expect(!lateSuccess && !lateFailure)
    #expect(flow.isPreparing && flow.review == nil)
    let completed = flow.finishPreparation(second, draft: draft, message: "Reviewed message")
    #expect(completed)
    #expect(flow.review?.message == "Reviewed message")
    flow.cancelReview()
    #expect(!flow.isActive && flow.review == nil)
}

@Test func commitSubmissionRetainsItsReviewAndRejectsDuplicateOrLateEvents() throws {
    let repository = workflowCheckout()
    let draft = CommitDraft(repository: repository, fingerprint: "before-staging", model: "Manual", summary: "Fixture")
    var flow = CommitFlow()
    flow.requestConsent(for: repository)
    let requestedPreparation = flow.beginPreparation(.manual)
    let preparation = try #require(requestedPreparation)
    flow.finishPreparation(preparation, draft: draft, message: "Submitted message")
    let requestedSubmission = flow.beginCommit()
    let first = try #require(requestedSubmission)
    flow.cancelReview()
    flow.editMessage("Unsubmitted edit")
    #expect(flow.beginCommit() == nil)
    let replacementAccepted = flow.requestConsent(for: workflowCheckout("other"))
    #expect(!replacementAccepted)
    #expect(flow.isCommitting && flow.review?.message == "Submitted message")

    let rejected = flow.failCommit(first, retryFingerprint: "reviewed-staged-contents")
    #expect(rejected)
    #expect(flow.review?.draft.fingerprint == "reviewed-staged-contents")
    flow.editMessage("Retry message")
    let requestedRetry = flow.beginCommit()
    let retry = try #require(requestedRetry)
    let lateSuccess = flow.finishCommit(first)
    let lateFailure = flow.failCommit(first, retryFingerprint: "stale")
    #expect(!lateSuccess && !lateFailure)
    #expect(flow.isCommitting && flow.review?.message == "Retry message")
    let completed = flow.finishCommit(retry)
    #expect(completed)
    #expect(!flow.isActive && flow.review == nil)
}

@Test func operationSlotsPreserveBranchIdentityAndExistingOverlaps() throws {
    let main = workflowCheckout()
    let sibling = workflowCheckout("linked")
    let branch = BranchTrackingStatus(name: "feature", upstream: nil, ahead: 0, behind: 0)
    let otherBranch = BranchTrackingStatus(name: "other", upstream: nil, ahead: 0, behind: 0)
    let context = RepositoryOperations.Context(isRefreshing: true, hasCommitFlow: true)
    var operations = RepositoryOperations()
    let requestedPush = operations.begin(.push(main), in: context)
    let push = try #require(requestedPush)
    #expect(operations.begin(.push(sibling), in: context) == nil)
    // Command admission preserves independent header Push/Pull and branch rows.
    #expect(operations.begin(.pull(main), in: context) != nil)
    #expect(operations.begin(.pushBranch(sibling, branch), in: context) != nil)
    #expect(operations.begin(.deleteBranch(main, branch, force: true), in: context) == nil)
    #expect(operations.begin(.deleteBranch(main, otherBranch, force: false), in: context) != nil)
    #expect(operations.hasBranchActions && operations.allowsRefresh)
    #expect(!operations.canRequestWorktreeRemoval(in: context))

    operations.finish(push)
    let requestedNext = operations.begin(.push(main), in: context)
    let next = try #require(requestedNext)
    let lateCompletion = operations.finish(push)
    #expect(!lateCompletion)
    #expect(operations.isRunning(.push))
    let completed = operations.finish(next)
    #expect(completed)
}

@Test func checkoutMutationsRequireIdleContextAndRetainTheirConfirmedTarget() throws {
    let checkout = workflowCheckout("linked")
    let other = workflowCheckout("other")
    let idle = RepositoryOperations.Context(isRefreshing: false, hasCommitFlow: false)
    let scanning = RepositoryOperations.Context(isRefreshing: true, hasCommitFlow: false)
    let reviewing = RepositoryOperations.Context(isRefreshing: false, hasCommitFlow: true)
    var operations = RepositoryOperations()
    let requestedDuringScan = operations.requestWorktreeRemoval(checkout, in: scanning)
    let requestedDuringReview = operations.requestWorktreeRemoval(checkout, in: reviewing)
    #expect(!requestedDuringScan && !requestedDuringReview)
    #expect(operations.begin(.removeWorktree(checkout), in: idle) == nil)
    let requested = operations.requestWorktreeRemoval(checkout, in: idle)
    #expect(requested)
    #expect(operations.begin(.removeWorktree(other), in: idle) == nil)
    #expect(!operations.allowsRefresh && !operations.allowsRepositoryActions)
    operations.cancelWorktreeRemoval()
    #expect(operations.allowsRefresh)

    operations.requestWorktreeRemoval(checkout, in: idle)
    let requestedRemoval = operations.begin(.removeWorktree(checkout), in: idle)
    let removal = try #require(requestedRemoval)
    guard case let .removeWorktree(captured) = removal.request else { Issue.record("Missing captured target"); return }
    #expect(captured.path == checkout.path && operations.worktreeToRemove == nil)
    #expect(operations.isRemovingWorktree && !operations.isDiscardingChanges)
    #expect(operations.begin(.push(other), in: idle) == nil)
    #expect(operations.begin(.cleanupBranches([other]), in: idle) == nil)
    #expect(!operations.allowsRefresh && !operations.canRequestWorktreeRemoval(in: idle))
    operations.finish(removal)

    let request = DiscardRequest(repository: checkout, change: checkout.changes[0])
    #expect(operations.begin(.discard(request), in: scanning) == nil)
    #expect(operations.begin(.discard(request), in: reviewing) == nil)
    let requestedDiscard = operations.begin(.discard(request), in: idle)
    let discard = try #require(requestedDiscard)
    #expect(operations.isDiscardingChanges && !operations.isRemovingWorktree && !operations.allowsRefresh)
    operations.finish(discard)
    let requestedCleanup = operations.begin(.clearMissingWorktrees([checkout]), in: idle)
    let cleanup = try #require(requestedCleanup)
    #expect(operations.isRemovingWorktree && !operations.isDiscardingChanges)
    operations.finish(cleanup)
    #expect(operations.canRequestWorktreeRemoval(in: idle) && operations.allowsRefresh)
}

@Test func onlyTheCurrentRefreshCanPublishOrAdvanceTheTimestamp() throws {
    let original = workflowCheckout().workspaceRoot
    let replacement = original.appendingPathComponent("replacement")
    var refresh = RepositoryRefresh()
    let requestedScan = refresh.begin(roots: [original], fetchRemotes: false)
    let first = try #require(requestedScan)
    #expect(refresh.begin(roots: [replacement], fetchRemotes: true) == nil)
    #expect(refresh.finish(first, currentRoots: [replacement]) == .restart)
    #expect(refresh.lastRefreshed == nil)
    let requestedReplacement = refresh.begin(roots: [replacement], fetchRemotes: true)
    let second = try #require(requestedReplacement)
    #expect(refresh.finish(first, currentRoots: [original]) == .ignored)
    #expect(refresh.isRefreshing && refresh.lastRefreshed == nil)
    let completedAt = Date(timeIntervalSince1970: 42)
    #expect(refresh.finish(second, currentRoots: [replacement], at: completedAt) == .publish)
    #expect(!refresh.isRefreshing && refresh.lastRefreshed == completedAt)
    #expect(refresh.begin(roots: [], fetchRemotes: true) == nil)
    #expect(refresh.lastRefreshed == completedAt)
}

@Test func localRescansWaitForOlderScansAndPreserveConfiguredRefreshes() throws {
    let roots = [workflowCheckout().path]
    var refresh = RepositoryRefresh()
    let started = refresh.begin(roots: roots, fetchRemotes: true)
    let initial = try #require(started)

    #expect(refresh.begin(roots: roots, fetchRemotes: true, scope: .local) == nil)
    #expect(refresh.finish(initial, currentRoots: roots) == .publish)
    let localScope = try #require(refresh.pendingScope)
    let queuedLocal = refresh.begin(roots: roots, fetchRemotes: true, scope: localScope)
    let local = try #require(queuedLocal)
    #expect(local.fetchScope == .local)

    #expect(refresh.begin(roots: roots, fetchRemotes: true) == nil)
    #expect(refresh.begin(roots: roots, fetchRemotes: true, scope: .local) == nil)
    #expect(refresh.finish(local, currentRoots: roots) == .publish)
    let configuredScope = try #require(refresh.pendingScope)
    let queuedConfigured = refresh.begin(roots: roots, fetchRemotes: true, scope: configuredScope)
    let configured = try #require(queuedConfigured)
    #expect(configured.fetchScope == .all)
    #expect(refresh.pendingScope == nil)
}

@Test func overlappingPushRefreshesKeepBothDestinationsAndRespectFetchPreference() throws {
    let roots = [workflowCheckout().path]
    let origin = GitRemoteLocation.url("https://example.test/origin.git")
    let other = GitRemoteLocation.url("https://example.test/other.git")
    var refresh = RepositoryRefresh()
    let started = refresh.begin(roots: roots, fetchRemotes: true, scope: .local)
    let initial = try #require(started)

    #expect(refresh.begin(roots: roots, fetchRemotes: true, scope: .matching([origin])) == nil)
    #expect(refresh.begin(roots: roots, fetchRemotes: true, scope: .matching([other])) == nil)
    #expect(refresh.finish(initial, currentRoots: roots) == .publish)
    let pendingScope = try #require(refresh.pendingScope)
    #expect(pendingScope == .matching([origin, other]))
    let queued = refresh.begin(roots: roots, fetchRemotes: false, scope: pendingScope)
    let request = try #require(queued)
    #expect(request.fetchScope == .local)
}

private actor ControlledScanner {
    struct Query: Sendable {
        let roots: [URL]
        let fetchScope: RepositoryRefresh.Scope
    }
    private(set) var queries: [Query] = []
    private var pending: [Int: CheckedContinuation<[RepositorySnapshot], Never>] = [:]
    private var released = false

    func scan(_ roots: [URL], fetchScope: RepositoryRefresh.Scope) async -> [RepositorySnapshot] {
        guard !released else { return [] }
        let index = queries.count
        queries.append(Query(roots: roots, fetchScope: fetchScope))
        return await withCheckedContinuation { pending[index] = $0 }
    }

    func complete(_ index: Int, with snapshots: [RepositorySnapshot]) {
        pending.removeValue(forKey: index)?.resume(returning: snapshots)
    }

    func releaseAll() {
        released = true
        for continuation in pending.values { continuation.resume(returning: []) }
        pending.removeAll()
    }
}

@MainActor
private func waitForWorkflow(_ condition: @MainActor () async -> Bool) async throws {
    for _ in 0..<500 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await condition())
}

@Test @MainActor func rootChangesRestartTheScanWithoutPublishingStaleResults() async throws {
    let scanner = ControlledScanner()
    defer { Task { await scanner.releaseAll() } }
    let suite = "git-review-workflow-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "fetchRemotes")
    let store = RepositoryStore(defaults: defaults, scanRepositories: { await scanner.scan($0, fetchScope: $1) })
    let original = workflowCheckout()
    let replacement = workflowCheckout("replacement")
    store.roots = [original.path, replacement.path]
    store.repositories = [original]
    store.select(original.id)
    store.refresh()
    store.refresh()
    try await waitForWorkflow { await scanner.queries.count == 1 }
    store.fetchRemotes = true
    store.removeRoot(original.path)
    #expect(store.isRefreshing && store.lastRefreshed == nil)
    await scanner.complete(0, with: [original])
    try await waitForWorkflow { await scanner.queries.count == 2 }
    #expect(store.repositories == [original] && store.lastRefreshed == nil)
    let queries = await scanner.queries
    #expect(queries[0].roots == [original.path, replacement.path] && queries[0].fetchScope == .local)
    #expect(queries[1].roots == [replacement.path] && queries[1].fetchScope == .all)
    await scanner.complete(1, with: [replacement])
    try await waitForWorkflow { !store.isRefreshing }
    #expect(store.repositories == [replacement] && store.selectedRepositoryID == nil)
    #expect(store.lastRefreshed != nil && store.statusText == "1 of 1 repositories need attention")
}

@Test @MainActor func pollingStartsOnceAndRemovalConsentSuppressesRefreshUntilDismissed() async throws {
    let scanner = ControlledScanner()
    defer { Task { await scanner.releaseAll() } }
    let suite = "git-review-workflow-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = RepositoryStore(defaults: defaults, scanRepositories: { await scanner.scan($0, fetchScope: $1) })
    let checkout = workflowCheckout("linked")
    store.roots = [checkout.workspaceRoot]
    store.requestWorktreeRemoval(checkout)
    store.start()
    store.start()
    #expect(!store.isRefreshing && store.worktreeToRemove?.id == checkout.id)
    #expect(await scanner.queries.isEmpty)
    store.cancelWorktreeRemoval()
    store.refresh()
    try await waitForWorkflow { await scanner.queries.count == 1 }
    await scanner.complete(0, with: [checkout])
    try await waitForWorkflow { !store.isRefreshing }
    store.start()
    #expect(!store.isRefreshing)
    #expect(await scanner.queries.count == 1)
}
