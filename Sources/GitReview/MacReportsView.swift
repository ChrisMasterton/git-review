import SwiftUI

struct MacReportsButton: View {
    @ObservedObject var reports: MacReports
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("Other Macs", systemImage: "desktopcomputer")
        }
        .sheet(isPresented: $showing) { MacReportsSheet(reports: reports) }
    }
}

struct MacReportsSummary: View {
    @ObservedObject var reports: MacReports
    var project: String? = nil
    @State private var showing = false

    var body: some View {
        let peers = reports.peers.filter { $0.summary(forProjectNamed: project) != nil }
        if reports.folder != nil, project == nil || !peers.isEmpty {
            Button { showing = true } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if reports.error != nil {
                        Label("Couldn’t update Mac reports. Check the shared folder.", systemImage: "exclamationmark.triangle")
                    } else if peers.isEmpty {
                        Label("Waiting for a report from another Mac", systemImage: "desktopcomputer")
                    }
                    if project != nil {
                        Label("Same project name on another Mac", systemImage: "desktopcomputer").foregroundStyle(.secondary)
                    }
                    ForEach(peers) { peer in
                        HStack {
                            Text(peer.device).fontWeight(.semibold)
                            Text(peer.summary(forProjectNamed: project) ?? "").lineLimit(2)
                            Spacer()
                            Text(peer.date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                                .foregroundStyle(.secondary).help(peer.date.formatted())
                            Image(systemName: "chevron.right")
                        }
                    }
                }
                .font(.callout).foregroundStyle(.primary).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showing) { MacReportsSheet(reports: reports) }
        }
    }
}

private struct MacReportsSheet: View {
    @EnvironmentObject private var store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var reports: MacReports

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Other Macs").font(.title2.bold())
            Text("Choose the same private, synced folder on both Macs, such as a folder in iCloud Drive. Git Review writes a status file after each scan while the app is open.")
            Text("Anyone with access can see Mac, project and branch names, status counts and scan times. Reports omit paths, code, filenames, commit messages and remote addresses.")
                .foregroundStyle(.secondary)
            if let folder = reports.folder {
                Text(folder.path).textSelection(.enabled).font(.callout)
                if let error = reports.error {
                    WarningStrip(title: "Reports may be out of date", detail: error)
                } else if let date = reports.lastWritten {
                    Text("This Mac wrote its report \(date.formatted()).").font(.caption)
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if reports.peers.isEmpty {
                            Text("No other reports received. Enable this folder on your other Mac and refresh both apps.")
                        }
                        ForEach(reports.peers) { peer in
                            Text(peer.device).font(.headline)
                            Text("Last report · \(peer.date.formatted()) · \(peer.scanned) \(peer.scanned == 1 ? "repo" : "repos") scanned").foregroundStyle(.secondary)
                            if peer.items.isEmpty, let summary = peer.summary() { Text(summary) }
                            ForEach(peer.items.indices, id: \.self) { index in
                                let item = peer.items[index]
                                Text([item.project, item.branch, item.status].compactMap { $0 }.joined(separator: "  ·  "))
                                    .textSelection(.enabled)
                            }
                            Divider()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("These are snapshots. Stopping leaves the last report in the folder.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if reports.folder != nil {
                    Button("Stop Sharing") { reports.configure(nil) }
                    Button("Refresh") { store.refresh() }.disabled(store.isRefreshing)
                } else {
                    Button("Choose Folder and Share…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.canCreateDirectories = true
                        panel.prompt = "Share Reports Here"
                        panel.message = "Use a private synced folder outside your repositories. Reports include names and statuses for all watched projects."
                        if panel.runModal() == .OK, let url = panel.url {
                            reports.configure(url)
                            store.refresh()
                        }
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 570, height: reports.folder == nil ? nil : 515)
    }
}
