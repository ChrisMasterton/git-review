import Foundation

struct RepositoryRefresh: Sendable {
    struct Request: Identifiable, Sendable {
        let id = UUID()
        let roots: [URL]
        let fetchRemotes: Bool
    }

    enum Phase: Sendable {
        case idle
        case scanning(Request)
    }

    enum Completion { case ignored, restart, publish }

    private(set) var phase: Phase = .idle
    private(set) var lastRefreshed: Date?

    var isRefreshing: Bool {
        if case .scanning = phase { return true }
        return false
    }

    mutating func begin(roots: [URL], fetchRemotes: Bool) -> Request? {
        guard !isRefreshing, !roots.isEmpty else { return nil }
        let request = Request(roots: roots, fetchRemotes: fetchRemotes)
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
