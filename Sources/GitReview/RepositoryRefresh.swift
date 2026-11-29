import Foundation

struct RepositoryRefresh: Sendable {
    enum Scope: Equatable, Sendable {
        case all
        case matching(Set<GitRemoteLocation>)

        static let local = Self.matching([])
    }

    struct Request: Identifiable, Sendable {
        let id = UUID()
        let roots: [URL]
        let scope: Scope
        let fetchScope: Scope
    }

    enum Phase: Sendable {
        case idle
        case scanning(Request)
    }

    enum Completion { case ignored, restart, publish }

    private(set) var phase: Phase = .idle
    private(set) var lastRefreshed: Date?
    private(set) var pendingScope: Scope?

    var isRefreshing: Bool {
        if case .scanning = phase { return true }
        return false
    }

    mutating func begin(roots: [URL], fetchRemotes: Bool, scope: Scope = .all) -> Request? {
        if case let .scanning(active) = phase {
            // A scan already underway can miss a completed mutation. A configured
            // refresh requested during a scoped scan must still get its turn.
            if scope == .all, active.scope == .all { return nil }
            switch (pendingScope, scope) {
            case (.all?, _), (_, .all):
                pendingScope = .all
            case let (.matching(pending)?, .matching(destinations)):
                pendingScope = .matching(pending.union(destinations))
            case (nil, _):
                pendingScope = scope
            }
            return nil
        }
        pendingScope = nil
        guard !roots.isEmpty else { return nil }
        let request = Request(roots: roots, scope: scope, fetchScope: fetchRemotes ? scope : .local)
        phase = .scanning(request)
        return request
    }

    mutating func finish(_ request: Request, currentRoots: [URL], at date: Date = Date()) -> Completion {
        guard case let .scanning(current) = phase, current.id == request.id else { return .ignored }
        phase = .idle
        // Fetch preference changes affect the next scan; root changes invalidate
        // this result and request another scan, just as Stop Watching requires.
        guard currentRoots == request.roots else { return .restart }
        lastRefreshed = date
        return .publish
    }
}

/// The polling task is a resource owned by the store, independent of whether a
/// scan is running. Keeping it alive does not retain the store between ticks.
enum AutoRefreshState {
    case stopped
    case running(Task<Void, Never>)

    func cancel() {
        if case let .running(task) = self { task.cancel() }
    }
}
