import Foundation

/// Deliberately separate from RepositorySnapshot. Reports are for display
/// only and cannot supply paths, Git arguments or action targets.
struct MacReport: Codable, Identifiable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        let project: String
        let branch: String?
        let status: String
    }

    let id: UUID
    let device: String
    let date: Date
    let scanned: Int
    let items: [Item]

    init(id: UUID, device: String, groups: [RepositoryGroup], date: Date) {
        self.id = id
        self.device = device
        self.date = date
        scanned = groups.count
        var result: [Item] = []
        for group in groups {
            for checkout in group.worktrees where !checkout.changes.isEmpty || checkout.hasDetachedWork {
                let changes = checkout.workingTreeChangeCount
                let status = [changes > 0 ? "\(changes) changed \(changes == 1 ? "file" : "files")" : nil,
                              checkout.hasDetachedWork ? "Detached commit" : nil].compactMap { $0 }.joined(separator: " · ")
                result.append(Item(project: group.name, branch: checkout.branch, status: status))
            }
            for branch in group.unpublishedBranches {
                let status = branch.upstreamGone ? "Upstream gone" : branch.canPublish ? "Local branch" :
                    branch.behind > 0 ? "Diverged" : "\(branch.ahead) ahead"
                result.append(Item(project: group.name, branch: branch.name, status: status))
            }
            let count = group.primary.review.stashes.count
            if count > 0 {
                result.append(Item(project: group.name, branch: nil, status: "\(count) \(count == 1 ? "stash" : "stashes")"))
            }
            if group.findings.contains(where: { $0.kind == .checks }) {
                result.append(Item(project: group.name, branch: nil, status: "Incomplete check"))
            }
        }
        items = result
    }

    // A project name is only a hint. Never treat it as repository identity.
    func summary(forProjectNamed project: String? = nil) -> String? {
        let matches = items.filter { project == nil || $0.project == project }
        guard let first = matches.first else {
            if project != nil { return nil }
            return scanned == 0 ? "No repos scanned" : "No local work reported"
        }
        let description = [first.project, first.branch, first.status].compactMap { $0 }.joined(separator: " · ")
        return matches.count == 1 ? description : "\(description) +\(matches.count - 1) more"
    }

    var filename: String { "git-review-\(id.uuidString).json" }

    func exchange(in folder: URL) throws -> [Self] {
        // A report inside a checkout could be staged by Commit All and
        // would itself create another uncommitted change on every scan.
        var parent = folder.resolvingSymlinksInPath()
        while parent.path != "/" {
            guard parent.lastPathComponent != ".git", !FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path) else {
                throw CommitFlowError.command("Choose a private synced folder outside Git repositories.")
            }
            parent.deleteLastPathComponent()
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent(filename), options: .atomic)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        var reports: [Self] = []
        for file in files where file.lastPathComponent != filename {
            let name = file.lastPathComponent
            guard name.hasPrefix("git-review-"), name.hasSuffix(".json"),
                  let other = UUID(uuidString: String(name.dropFirst("git-review-".count).dropLast(5))), other != id else { continue }
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) <= 2_000_000 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let report = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
            guard report.id == other else { throw CocoaError(.fileReadCorruptFile) }
            reports.append(report)
        }
        return reports.sorted { $0.date > $1.date }
    }
}

@MainActor
final class MacReports: ObservableObject {
    @Published private(set) var folder: URL?
    @Published private(set) var peers: [MacReport] = []
    @Published private(set) var error: String?
    @Published private(set) var lastWritten: Date?
    private let defaults: UserDefaults
    private let id: UUID
    private var pending: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        folder = defaults.url(forKey: "reportFolder")
        id = defaults.string(forKey: "reportID").flatMap(UUID.init(uuidString:)) ?? UUID()
    }

    func configure(_ directory: URL?) {
        pending?.cancel()
        folder = directory
        defaults.set(directory, forKey: "reportFolder")
        if directory != nil { defaults.set(id.uuidString, forKey: "reportID") }
        peers = []
        lastWritten = nil
        error = nil
    }

    func refresh(groups: [RepositoryGroup]) {
        guard let folder else { return }
        let report = MacReport(id: id, device: Host.current().localizedName ?? "Mac", groups: groups, date: Date())
        // Serialize file writes so an older scan cannot replace a newer one.
        let previous = pending
        pending = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) {
                Result { try report.exchange(in: folder) }
            }.value
            guard let self, !Task.isCancelled, folder == self.folder else { return }
            switch result {
            case .success(let peers):
                self.peers = peers
                lastWritten = report.date
                error = nil
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }
}
