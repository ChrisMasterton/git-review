import Foundation
import GitReviewCore

/// A name and the immutable commit seen during this scan. Detail requests use
/// these object IDs even if another checkout moves a branch in the meantime.
struct ReviewRef: Identifiable, Equatable, Sendable {
    let id: String
    let oid: String
    let date: Date?
    let subject: String
    var upstream: String? = nil

    var local: Bool { id.hasPrefix("refs/heads/") }
    var name: String {
        if local { return String(id.dropFirst("refs/heads/".count)) }
        if id.hasPrefix("refs/remotes/") { return String(id.dropFirst("refs/remotes/".count)) }
        return id
    }
}

struct RepositoryReview: Equatable, Sendable {
    var refs: [ReviewRef] = []
    var base: ReviewRef?
    var included: Set<String>?
    var unanchored: Set<String> = []
    var stashes: [ReviewRef] = []
    var problems: [String] = []
    var fetchedAt: Date?

    /// One enumeration for both the existing branch actions and the overview.
    /// Qualified names avoid collisions with tags, remote aliases and local branches.
    static func scan(
        prefix: [String], worktrees: [GitWorktree], preferredBase: String?,
        command: GitCommandRunner
    ) -> (review: Self, branches: [BranchTrackingStatus]) {
        var review = Self()
        var tracking: [BranchTrackingStatus] = []
        var defaults: [String: String] = [:]
        func git(_ args: [String]) -> CommandResult { command.run(prefix + args) }
        let listing = git([
            "for-each-ref",
            "--format=%(refname)%09%(objectname)%09%(symref)%09%(upstream)%09%(upstream:short)%09%(upstream:track)%09%(committerdate:unix)%09%(subject)",
            "refs/heads", "refs/remotes", "refs/stash"
        ])
        if listing.exitCode != 0 {
            review.problems.append("Could not read branches. " + listing.error)
        }
        for line in String(decoding: listing.rawOutput, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: "\t", maxSplits: 7, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 8 else {
                review.problems.append("Incomplete branch information.")
                continue
            }
            if f[0] == "refs/stash" {
                let stashes = git(["stash", "list", "--format=%gd%x09%H%x09%ct%x09%gs"])
                if stashes.exitCode != 0 { review.problems.append("Could not inspect stashes.") }
                for entry in stashes.output.split(separator: "\n") {
                    let fields = entry.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                    guard fields.count >= 3 else { continue }
                    review.stashes.append(ReviewRef(id: fields[0], oid: fields[1],
                        date: TimeInterval(fields[2]).map(Date.init(timeIntervalSince1970:)),
                        subject: fields.count == 4 ? fields[3] : "Saved changes"))
                }
                continue
            }
            if !f[2].isEmpty {
                if f[0].hasPrefix("refs/remotes/"), f[0].hasSuffix("/HEAD") { defaults[f[0]] = f[2] }
                continue
            }
            let ref = ReviewRef(id: f[0], oid: f[1], date: TimeInterval(f[6]).map(Date.init(timeIntervalSince1970:)),
                                subject: f[7], upstream: f[3].isEmpty ? nil : f[3])
            review.refs.append(ref)
            if ref.local {
                tracking += BranchTrackingParser.parse([ref.name, f[4], f[5], f[6]].joined(separator: "\t"))
            }
        }

        let automatic = defaults["refs/remotes/origin/HEAD"] ?? (defaults.count == 1 ? defaults.values.first : nil)
        let candidates = preferredBase.map { [$0] } ?? ([automatic].compactMap { $0 } + [
            "refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master"
        ])
        let byID = Dictionary(review.refs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        review.base = candidates.lazy.compactMap { byID[$0] }.first
        if let base = review.base {
            // Git walks the graph once for all branch tips. A clean checkout
            // or a matching upstream alone says nothing about integration.
            let merged = git(["branch", "--all", "--merged", base.oid, "--format=%(objectname)"])
            if merged.exitCode == 0 {
                review.included = Set(merged.output.split(separator: "\n").map(String.init)).union([base.oid])
            } else {
                review.problems.append("Could not compare branch history with \(base.name).")
            }
        } else if preferredBase != nil || !review.refs.isEmpty {
            review.problems.append("Choose a comparison branch to check which commits are included.")
        }

        for head in Set(worktrees.filter(\.isDetached).compactMap(\.head)) {
            if review.included?.contains(head) == true { continue }
            let branches = git(["branch", "--all", "--contains", head, "--format=%(refname)"])
            guard branches.exitCode == 0 else {
                review.problems.append("Could not check the detached commit \(head.prefix(10)).")
                continue
            }
            if !branches.output.split(separator: "\n").contains(where: { $0.hasPrefix("refs/") }) {
                review.unanchored.insert(head)
            }
            if let base = review.base, review.included != nil {
                let result = git(["merge-base", "--is-ancestor", head, base.oid])
                if result.exitCode == 0 { review.included?.insert(head) }
                else if result.exitCode != 1 {
                    review.problems.append("Could not compare detached history with \(base.name).")
                }
            }
        }
        return (review, tracking)
    }
}
