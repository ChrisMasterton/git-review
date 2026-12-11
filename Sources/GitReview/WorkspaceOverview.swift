import SwiftUI

private extension ReviewFinding.Kind {
    var symbol: String {
        switch self {
        case .checks: "exclamationmark.triangle"
        case .incoming: "arrow.down.circle"
        case .local: "laptopcomputer"
        case .branches: "arrow.triangle.branch"
        case .worktrees: "square.stack.3d.up"
        }
    }

    var color: Color {
        switch self {
        case .checks: .red
        case .incoming: .blue
        case .local: .orange
        case .branches: .indigo
        case .worktrees: .teal
        }
    }
}

private struct OverviewItem: Identifiable {
    let group: RepositoryGroup
    let finding: ReviewFinding
    var id: String { group.id + "\0" + finding.kind.rawValue + "\0" + finding.id }
}

struct WorkspaceOverview: View {
    @EnvironmentObject private var store: RepositoryStore
    private typealias Kind = ReviewFinding.Kind

    private var sections: [Kind: [OverviewItem]] {
        let query = store.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [Kind: [OverviewItem]] = [:]
        for group in store.repositoryGroups {
            let matchAll = query.isEmpty || group.path.path.localizedCaseInsensitiveContains(query)
            for finding in group.findings + group.linked.map(\.worktreeFinding) where matchAll || finding.matches(query) {
                items[finding.kind, default: []].append(OverviewItem(group: group, finding: finding))
            }
        }
        return items.mapValues { values in
            values.sorted {
                if $0.finding.priority != $1.finding.priority { return $0.finding.priority > $1.finding.priority }
                let lhs = $0.finding.tip?.date ?? .distantPast
                let rhs = $1.finding.tip?.date ?? .distantPast
                if lhs != rhs { return lhs > rhs }
                return $0.group.name.localizedStandardCompare($1.group.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        let items = sections
        let active = store.overviewFilter
        let kinds = Kind.allCases.filter { kind in
            guard (items[kind]?.count ?? 0) > 0 else { return false }
            return active.map { $0 == kind } ?? (kind != .worktrees)
        }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Workspace overview").font(.title.bold())
                    Spacer()
                    MacReportsButton(reports: store.macReports)
                    Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(store.isRefreshing || store.roots.isEmpty || store.isRemovingWorktree)
                        .help("Refresh repositories and Mac reports")
                }
                coverage
                MacReportsSummary(reports: store.macReports)
                if !store.repositories.isEmpty {
                    WrappingHStack(horizontalSpacing: 5, verticalSpacing: 6) {
                        filter(nil, count: nil)
                        ForEach(Kind.allCases, id: \.self) { kind in
                            if kind != .checks || items[kind] != nil || active == .checks {
                                filter(kind, count: items[kind]?.count ?? 0)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
            Divider()
            if store.repositories.isEmpty || kinds.isEmpty {
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(kinds, id: \.self) { kind in
                            let entries = items[kind] ?? []
                            let limit = active == nil ? 5 : entries.count
                            Label("\(kind.rawValue)  ·  \(entries.count)", systemImage: kind.symbol)
                                .font(.headline).foregroundStyle(kind.color)
                                .padding(.top, 22).padding(.bottom, 6)
                            if kind == .worktrees {
                                Text("Cleanup candidates have a clean checkout and a commit in the comparison branch. Check for ignored files before removing a folder.")
                                    .font(.callout).foregroundStyle(.secondary).padding(.bottom, 5)
                            } else if kind == .branches {
                                Text("Branch tips outside the comparison branch. Squash merges may still appear here.")
                                    .font(.callout).foregroundStyle(.secondary).padding(.bottom, 5)
                            }
                            ForEach(entries.prefix(limit)) { entry in
                                FindingRow(group: entry.group, finding: entry.finding, showProject: true)
                                Divider()
                            }
                            if entries.count > limit {
                                Button("Show all \(entries.count)") { store.overviewFilter = kind }
                                    .buttonStyle(.link).padding(.top, 10)
                            }
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 24)
                }
                .id(active)
            }
        }
    }

    @ViewBuilder private var coverage: some View {
        let groups = store.repositoryGroups
        let fetched = groups.compactMap { $0.primary.review.fetchedAt }
        let stale = groups.filter { $0.primary.fetchError != nil }.count
        VStack(alignment: .leading, spacing: 4) {
            if !groups.isEmpty {
                Text("\(groups.count) repos · \(groups.reduce(0) { $0 + $1.primary.branches.count }) local branches · \(groups.reduce(0) { $0 + $1.linked.count }) linked worktrees")
                    .font(.callout.weight(.medium))
                if !store.fetchRemotes {
                    Label("Fetching off · Remote results use saved refs.", systemImage: "icloud.slash").foregroundStyle(.orange)
                } else if stale > 0 {
                    Label("Fetch failed for \(stale) · Remote results may be stale.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let oldest = fetched.min() {
                    Label("Fetched \(fetched.count) of \(groups.count) repos · \(oldest.formatted(date: .abbreviated, time: .shortened))", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    Label("No current remote check · Only work visible on this Mac is shown.", systemImage: "desktopcomputer")
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func filter(_ kind: Kind?, count: Int?) -> some View {
        let selected = store.overviewFilter == kind
        return Button { store.overviewFilter = kind } label: {
            HStack(spacing: 5) {
                Text(kind?.rawValue ?? "Summary")
                if let count { Text(String(count)).monospacedDigit().opacity(0.8) }
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var emptyState: some View {
        if store.isRefreshing {
            ProgressView("Checking repositories…")
        } else if store.roots.isEmpty {
            ContentUnavailableView {
                Label("Watch your projects", systemImage: "folder.badge.plus")
            } description: {
                Text("Choose a folder to check its repositories, branches and linked worktrees.")
            } actions: {
                Button("Add Folders…") { store.addRoots() }
            }
        } else if store.repositories.isEmpty {
            ContentUnavailableView("No repositories found", systemImage: "folder.badge.questionmark")
        } else if !store.query.isEmpty || store.overviewFilter != nil {
            ContentUnavailableView {
                Label("No matching items", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear Filters") { store.query = ""; store.overviewFilter = nil }
            }
        } else {
            ContentUnavailableView {
                Label("No outstanding work found here", systemImage: "checkmark.circle")
            } description: {
                Text("This covers scanned checkouts, local branches, stashes and known remote branches.")
            } actions: {
                if store.repositoryGroups.contains(where: { !$0.linked.isEmpty }) {
                    Button("Review Linked Worktrees") { store.overviewFilter = .worktrees }
                }
            }
        }
    }
}

struct RepositoryReviewSection: View {
    @EnvironmentObject private var store: RepositoryStore
    let group: RepositoryGroup
    @State private var expanded = false
    @State private var browsing = false
    @State private var branchSearch = ""

    var body: some View {
        let review = group.primary.review
        let rows = browsing ? group.branchInventory(matching: branchSearch) : group.findings.filter { $0.tip != nil }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Branch review").font(.headline)
                Spacer()
                Menu {
                    Button("Automatic") { store.setComparisonBranch(nil, for: group) }
                    Divider()
                    ForEach(review.refs) { ref in
                        Button {
                            store.setComparisonBranch(ref.id, for: group)
                        } label: {
                            let label = ref.local ? "\(ref.name) (local)" : ref.name
                            if store.comparisonBranches[group.id] == ref.id {
                                Label(label, systemImage: "checkmark")
                            } else { Text(label) }
                        }
                    }
                } label: {
                    Text("Compare with \(review.base?.name ?? "…")").lineLimit(1).truncationMode(.middle)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 290)
                .disabled(store.isRefreshing || review.refs.isEmpty)
            }
            if !review.problems.isEmpty {
                WarningStrip(title: "History incomplete", detail: review.problems.joined(separator: "\n"))
            }
            if group.primary.fetchError == nil, (!store.fetchRemotes || review.fetchedAt == nil) {
                Text("Using saved remote information.").font(.caption).foregroundStyle(.secondary)
            }
            if !review.refs.isEmpty {
                Button(browsing ? "Back to findings" : "Browse all branches (\(review.refs.count))") {
                    browsing.toggle()
                    expanded = false
                    branchSearch = ""
                }.buttonStyle(.link)
            }
            if browsing {
                TextField("Filter branch names and latest commits", text: $branchSearch)
            }
            if rows.isEmpty, review.problems.isEmpty {
                Text(browsing ? "No matching branches." : "No branch or stash findings.").foregroundStyle(.secondary)
            }
            ForEach(rows.prefix(expanded ? rows.count : 4)) { finding in
                FindingRow(group: group, finding: finding, showProject: false)
                Divider()
            }
            if rows.count > 4 {
                Button(expanded ? "Show fewer" : "Show all \(rows.count)") { expanded.toggle() }.buttonStyle(.link)
            }
        }
        .onChange(of: group.id) { _, _ in
            expanded = false
            browsing = false
            branchSearch = ""
        }
    }
}

private struct FindingRow: View {
    @EnvironmentObject private var store: RepositoryStore
    let group: RepositoryGroup
    let finding: ReviewFinding
    let showProject: Bool
    @State private var inspect = false

    var body: some View {
        let checkout = finding.checkoutID.flatMap { id in group.worktrees.first { $0.id == id } }
        let destination = checkout ?? group.preferredCheckout
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if showProject {
                        Button(group.name) { open(destination) }
                            .buttonStyle(.plain).font(.body.weight(.semibold)).lineLimit(1)
                            .help(group.path.path)
                    }
                    Text(finding.title).font(.callout.weight(.medium)).foregroundStyle(finding.priority >= 7 ? .red : finding.kind.color)
                    if let date = finding.tip?.date {
                        Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated)).font(.caption).foregroundStyle(.secondary)
                            .help(date.formatted())
                    }
                }
                Text(finding.reason).font(.callout).textSelection(.enabled)
                if let tip = finding.tip, !tip.subject.isEmpty {
                    Text(tip.subject).foregroundStyle(.secondary).lineLimit(2).help(tip.subject)
                }
                if let note = finding.note {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).help(note)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let tip = finding.tip {
                Button("Inspect") { inspect = true }
                    .sheet(isPresented: $inspect) {
                        HistorySheet(group: group, finding: finding, tip: tip)
                    }
            } else {
                Button("Open") { open(destination) }
            }
        }
        .padding(.vertical, 10)
    }

    private func open(_ destination: RepositorySnapshot) {
        if !group.needsAttention { store.scope = .all }
        store.select(destination.id)
    }
}

private struct HistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: RepositoryStore
    let group: RepositoryGroup
    let finding: ReviewFinding
    let tip: ReviewRef
    @State private var history: ReviewHistory?
    @State private var error: String?
    @State private var reversed = false

    var body: some View {
        let source = reversed ? finding.compareTo ?? tip : tip
        let base = reversed ? tip : finding.compareTo
        VStack(alignment: .leading, spacing: 14) {
            Text(group.name).foregroundStyle(.secondary)
            Text(source.name).font(.title2.weight(.semibold)).textSelection(.enabled)
            Text("\(source.oid.prefix(10)) · \(source.subject)").textSelection(.enabled)
            if let base {
                HStack {
                    Text("Commits outside \(base.name)").font(.headline)
                    Spacer()
                    Button("Swap Sides") { reversed.toggle() }
                }
            }
            Divider()
            ScrollView {
                if let error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                } else if let history {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(source.id.hasPrefix("stash@{") ? "Stash" : "Recent commits · up to 20").font(.headline)
                        Text(history.commits.isEmpty ? "No additional commits." : history.commits)
                        Text(base == nil && !source.id.hasPrefix("stash@{") ? "Files in latest commit" : "Changed files").font(.headline)
                        Text(history.files.isEmpty ? "No file differences." : history.files)
                    }
                    .font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            if let id = finding.checkoutID {
                Text("Checkout · \(id)").font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
            } else {
                Text("Repository · \(group.path.path)").font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
            }
            HStack {
                if let id = finding.checkoutID, store.repositories.contains(where: { $0.id == id && $0.commonDirectory.path == group.id }) {
                    Button("Open Checkout") { dismiss(); store.select(id) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 680, height: 510)
        .task(id: [source.oid, base?.oid]) {
            history = nil
            error = nil
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ReviewHistory.read(in: group.actionCheckout, tip: source, base: base) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value): history = value
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}
