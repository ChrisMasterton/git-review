import Foundation
import GitReviewCore

/// Independent operation slots preserve the app's existing concurrency policy:
/// push, pull, bulk cleanup, and different branch-row actions may overlap.
/// Checkout mutations require an otherwise idle app and prevent new actions.
struct RepositoryOperations: Sendable {
    struct BranchKey: Hashable, Sendable {
        let repositoryID: String
        let branch: String

        init(repository: RepositorySnapshot, branch: BranchTrackingStatus) {
            repositoryID = repository.commonDirectory.path
            self.branch = branch.name
        }
    }

    enum Key: Hashable, Sendable {
        case push, pull, branchCleanup, checkoutMutation
        case branch(BranchKey)
    }

    enum Request: Sendable {
        case push(RepositorySnapshot)
        case pull(RepositorySnapshot)
        case cleanupBranches([RepositorySnapshot])
        case pushBranch(RepositorySnapshot, BranchTrackingStatus)
        case deleteBranch(RepositorySnapshot, BranchTrackingStatus, force: Bool)
        case removeWorktree(RepositorySnapshot)
        case clearMissingWorktrees([RepositorySnapshot])
        case discard(DiscardRequest)

        var key: Key {
            switch self {
            case .push: .push
            case .pull: .pull
            case .cleanupBranches: .branchCleanup
            case let .pushBranch(repository, branch), let .deleteBranch(repository, branch, _):
                .branch(BranchKey(repository: repository, branch: branch))
            case .removeWorktree, .clearMissingWorktrees, .discard: .checkoutMutation
            }
        }
    }

    struct Ticket: Identifiable, Sendable {
        let id = UUID()
        let request: Request
    }

    enum RemovalConsent: Sendable {
        case none
        case awaitingConfirmation(RepositorySnapshot)
    }

    struct Context {
        let isRefreshing: Bool
        let hasCommitFlow: Bool
    }

    // An absent key is idle; an occupied key owns its effect until that exact
    // ticket completes. A late completion cannot release a newer operation.
    private(set) var running: [Key: Ticket] = [:]
    private(set) var removalConsent: RemovalConsent = .none

    var worktreeToRemove: RepositorySnapshot? {
        if case let .awaitingConfirmation(checkout) = removalConsent { return checkout }
        return nil
    }
    var hasBranchActions: Bool {
        running.keys.contains { if case .branch = $0 { return true }; return false }
    }
    var isRemovingWorktree: Bool {
        switch running[.checkoutMutation]?.request {
        case .removeWorktree?, .clearMissingWorktrees?: true
        default: false
        }
    }
    var isDiscardingChanges: Bool {
        if case .discard? = running[.checkoutMutation]?.request { return true }
        return false
    }
    var allowsRepositoryActions: Bool { running[.checkoutMutation] == nil && worktreeToRemove == nil }
    var allowsRefresh: Bool { allowsRepositoryActions }

    func isRunning(_ key: Key) -> Bool { running[key] != nil }

    func canRequestWorktreeRemoval(in context: Context) -> Bool {
        running.isEmpty && !context.isRefreshing && !context.hasCommitFlow
    }

    @discardableResult
    mutating func requestWorktreeRemoval(_ checkout: RepositorySnapshot, in context: Context) -> Bool {
        guard canRequestWorktreeRemoval(in: context) else { return false }
        removalConsent = .awaitingConfirmation(checkout)
        return true
    }

    mutating func cancelWorktreeRemoval() { removalConsent = .none }

    func canBegin(_ request: Request, in context: Context) -> Bool {
        guard running[request.key] == nil else { return false }
        switch request {
        case let .removeWorktree(checkout):
            return canRequestWorktreeRemoval(in: context) && worktreeToRemove?.id == checkout.id
        case let .clearMissingWorktrees(checkouts):
            return canRequestWorktreeRemoval(in: context) && !checkouts.isEmpty
        case .discard:
            return canRequestWorktreeRemoval(in: context) && worktreeToRemove == nil
        default:
            return allowsRepositoryActions
        }
    }

    mutating func begin(_ request: Request, in context: Context) -> Ticket? {
        guard canBegin(request, in: context) else { return nil }
        if case .removeWorktree = request { removalConsent = .none }
        let ticket = Ticket(request: request)
        running[request.key] = ticket
        return ticket
    }

    @discardableResult
    mutating func finish(_ ticket: Ticket) -> Bool {
        guard running[ticket.request.key]?.id == ticket.id else { return false }
        running.removeValue(forKey: ticket.request.key)
        return true
    }
}
