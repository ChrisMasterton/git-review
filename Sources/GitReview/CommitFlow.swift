import Foundation

/// Owns the draft and message for one commit journey. Errors are presented by
/// the store's shared action alert; a rejected commit returns to review.
struct CommitFlow: Sendable {
    enum Method: Sendable { case manual, ai }

    struct Preparation: Identifiable, Sendable {
        let id = UUID()
        let repository: RepositorySnapshot
        let method: Method
    }

    struct Review: Sendable {
        var draft: CommitDraft
        var message: String
    }

    struct Submission: Identifiable, Sendable {
        let id = UUID()
        let review: Review
    }

    enum Phase: Sendable {
        case idle
        case awaitingConsent(RepositorySnapshot)
        case preparing(Preparation)
        case reviewing(Review)
        case committing(Submission)
    }

    private(set) var phase: Phase = .idle

    var isActive: Bool {
        if case .idle = phase { return false }
        return true
    }
    var isPreparing: Bool {
        if case .preparing = phase { return true }
        return false
    }
    var isCommitting: Bool {
        if case .committing = phase { return true }
        return false
    }
    var consentRepository: RepositorySnapshot? {
        if case let .awaitingConsent(repository) = phase { return repository }
        return nil
    }
    var review: Review? {
        switch phase {
        case let .reviewing(review): review
        case let .committing(submission): submission.review
        default: nil
        }
    }

    @discardableResult
    mutating func requestConsent(for repository: RepositorySnapshot) -> Bool {
        guard !isActive else { return false }
        phase = .awaitingConsent(repository)
        return true
    }

    mutating func cancelConsent() {
        guard case .awaitingConsent = phase else { return }
        phase = .idle
    }

    mutating func beginPreparation(_ method: Method) -> Preparation? {
        guard let repository = consentRepository else { return nil }
        let preparation = Preparation(repository: repository, method: method)
        phase = .preparing(preparation)
        return preparation
    }

    @discardableResult
    mutating func finishPreparation(_ preparation: Preparation, draft: CommitDraft, message: String) -> Bool {
        guard case let .preparing(current) = phase, current.id == preparation.id else { return false }
        phase = .reviewing(Review(draft: draft, message: message))
        return true
    }

    @discardableResult
    mutating func failPreparation(_ preparation: Preparation) -> Bool {
        guard case let .preparing(current) = phase, current.id == preparation.id else { return false }
        phase = .idle
        return true
    }

    mutating func editMessage(_ message: String) {
        guard case var .reviewing(review) = phase else { return }
        review.message = message
        phase = .reviewing(review)
    }

    mutating func cancelReview() {
        guard case .reviewing = phase else { return }
        phase = .idle
    }

    mutating func beginCommit() -> Submission? {
        guard case let .reviewing(review) = phase else { return nil }
        let submission = Submission(review: review)
        phase = .committing(submission)
        return submission
    }

    @discardableResult
    mutating func finishCommit(_ submission: Submission) -> Bool {
        guard case let .committing(current) = phase, current.id == submission.id else { return false }
        phase = .idle
        return true
    }

    @discardableResult
    mutating func failCommit(_ submission: Submission, retryFingerprint: String?) -> Bool {
        guard case let .committing(current) = phase, current.id == submission.id else { return false }
        var review = current.review
        if let retryFingerprint { review.draft.fingerprint = retryFingerprint }
        phase = .reviewing(review)
        return true
    }
}
