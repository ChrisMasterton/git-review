import Foundation

struct ReviewFinding: Identifiable, Sendable {
    enum Kind: String, CaseIterable {
        case checks = "Incomplete checks"
        case incoming = "Incoming"
        case local = "On this Mac"
        case branches = "Merge review"
        case worktrees = "Worktrees"
    }
    let kind: Kind
    let id: String
    let title: String
    let reason: String
    var checkoutID: String? = nil
    var tip: ReviewRef? = nil
    var compareTo: ReviewRef? = nil
    var note: String? = nil
    var priority = 1

    func matches(_ query: String) -> Bool {
        query.isEmpty || [title, reason, note, tip?.name, tip?.subject, checkoutID]
            .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static func findings(for checkouts: [RepositorySnapshot]) -> [Self] {
        let repo = checkouts[0]
        let review = repo.review
        var items: [Self] = []
        if let error = repo.fetchError {
            items.append(Self(kind: .checks, id: "fetch", title: "Fetch failed", reason: "Remote information may be stale", note: error, priority: 4))
        }
        if let error = repo.worktreeDiscoveryError {
            items.append(Self(kind: .checks, id: "discovery", title: "Worktree discovery failed", reason: "Some checkouts may be missing", note: error, priority: 6))
        }
        if !review.problems.isEmpty {
            items.append(Self(kind: .checks, id: "history", title: "History incomplete", reason: review.problems.joined(separator: " "), priority: 4))
        }

        for checkout in checkouts {
            let label = checkout.branchLabel
            if !checkout.canAccessCheckout {
                items.append(Self(kind: .checks, id: checkout.id, title: checkout.isUnavailable ? "Unavailable worktree" : "Git error",
                                  reason: label, checkoutID: checkout.id, note: checkout.path.path, priority: 6))
                continue
            }
            if !checkout.changes.isEmpty {
                let conflicts = checkout.conflictCount
                let count = checkout.workingTreeChangeCount
                items.append(Self(kind: .local, id: checkout.id, title: conflicts > 0 ? "Conflicts" : "Uncommitted",
                                  reason: conflicts > 0 ? "\(conflicts) conflicted · \(label)" : "\(count) changed \(count == 1 ? "file" : "files") · \(label)",
                                  checkoutID: checkout.id, note: checkout.changes.prefix(3).map(\.path).joined(separator: ", "), priority: conflicts > 0 ? 8 : 5))
            }
            if checkout.worktree.isDetached, let head = checkout.worktree.head, review.unanchored.contains(head) {
                items.append(Self(kind: .local, id: "detached:" + checkout.id, title: "Detached commit",
                                  reason: "No branch contains \(head.prefix(9))", checkoutID: checkout.id,
                                  tip: ReviewRef(id: label, oid: head, date: nil, subject: checkout.lastCommitSubject ?? ""),
                                  compareTo: review.base, note: "Keep this checkout until you’ve saved the commit on a branch.", priority: 7))
            }
        }

        let byID = Dictionary(review.refs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tracked = Set(review.refs.compactMap(\.upstream))
        let locals = Dictionary(repo.branches.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for branch in repo.branches {
            let id = "refs/heads/" + branch.name
            let ref = byID[id]
            let checkout = checkouts.first { !$0.worktree.isDetached && $0.branch == branch.name }
            let upstream = ref?.upstream.flatMap { byID[$0] }
            if branch.behind > 0 {
                let both = branch.ahead > 0
                items.append(Self(kind: .incoming, id: id, title: both ? "Diverged" : "Behind remote",
                                  reason: "\(branch.name) · \(both ? "\(branch.ahead) ahead, " : "")\(branch.behind) behind \(branch.upstream ?? "upstream")",
                                  checkoutID: checkout?.id, tip: upstream, compareTo: ref,
                                  note: both ? "Review both histories before continuing." : nil, priority: both ? 8 : 5))
            } else if branch.needsPush {
                let title = branch.upstreamGone ? "Upstream gone" : branch.canPublish ? "Local branch" : "Needs push"
                let status = branch.ahead > 0 ? " · \(branch.ahead) ahead" : ""
                let relation = ref.flatMap { review.relation(to: $0.oid) }
                items.append(Self(kind: .local, id: id, title: title, reason: branch.name + status,
                                  checkoutID: checkout?.id, tip: ref, compareTo: upstream ?? review.base, note: relation, priority: 4))
            }
        }
        if let base = review.base, let included = review.included {
            for ref in review.refs where !included.contains(ref.oid) {
                // A tracked pair appears once. For a branch that has moved,
                // Incoming compares the two tips before any merge decision.
                if ref.local {
                    guard let branch = locals[ref.name], !branch.needsPush, branch.behind == 0 else { continue }
                } else if tracked.contains(ref.id) { continue }
                let checkout = ref.local ? checkouts.first { !$0.worktree.isDetached && $0.branch == ref.name } : nil
                items.append(Self(kind: .branches, id: ref.id, title: ref.local ? "Review branch" : "Remote branch",
                                  reason: "\(ref.name) · Outside \(base.name)", checkoutID: checkout?.id,
                                  tip: ref, compareTo: base))
            }
        }
        for stash in review.stashes {
            items.append(Self(kind: .local, id: stash.id, title: "Stashed changes", reason: stash.name, tip: stash, priority: 2))
        }
        return items.sorted {
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            return ($0.tip?.date ?? .distantPast) > ($1.tip?.date ?? .distantPast)
        }
    }
}

extension RepositorySnapshot {
    var branchLabel: String {
        worktree.isDetached ? "Detached HEAD · \(path.lastPathComponent)" : branch
    }

    var integrationLabel: String? {
        guard let head = worktree.head else { return nil }
        if review.unanchored.contains(head) { return "No branch contains this commit" }
        return review.relation(to: head)
    }

    var worktreeFinding: ReviewFinding {
        let included = worktree.head.map { review.included?.contains($0) == true } ?? false
        let candidate = path != repositoryPath && included && !checkoutNeedsAttention && worktree.lockReason == nil
            && worktreeDiscoveryError == nil && fetchError == nil && review.problems.isEmpty
            && (review.base?.local == true || review.fetchedAt != nil)
        let label = candidate ? "Review for cleanup" : checkoutStatusLabel
        let relation = canAccessCheckout ? integrationLabel : nil
        let lock = worktree.lockReason != nil ? "Locked" : nil
        return ReviewFinding(kind: .worktrees, id: id, title: label,
                             reason: [branchLabel, relation, lock].compactMap { $0 }.joined(separator: " · "),
                             checkoutID: id, note: path.path, priority: checkoutNeedsAttention ? 3 : (candidate ? 1 : 0))
    }
}

extension RepositoryReview {
    func relation(to head: String) -> String? {
        guard let base, let included else { return nil }
        return included.contains(head) ? "Commit in \(base.name)" : "Commit outside \(base.name)"
    }
}

extension RepositoryGroup {
    /// Browsing includes quiet branches without putting them in Attention.
    func branchInventory(matching query: String) -> [ReviewFinding] {
        let review = primary.review
        return review.refs.compactMap { ref in
            guard query.isEmpty || ref.name.localizedCaseInsensitiveContains(query)
                    || ref.subject.localizedCaseInsensitiveContains(query) else { return nil }
            let checkout = ref.local ? worktrees.first { !$0.worktree.isDetached && $0.branch == ref.name } : nil
            let outside = review.included?.contains(ref.oid) == false
            return ReviewFinding(kind: .branches, id: ref.id, title: ref.local ? "Local" : "Remote",
                                 reason: ref.name, checkoutID: checkout?.id, tip: ref,
                                 compareTo: outside ? review.base : nil, note: review.relation(to: ref.oid))
        }
    }
}
