import Foundation

enum GitRemoteLocation: Hashable, Sendable {
    case file(URL)
    case url(String)

    init(_ value: String, relativeTo checkout: URL) {
        if let url = URL(string: value), url.isFileURL,
           url.host == nil || url.host == "" || url.host == "localhost" {
            self = .file(GitPath.canonical(url))
        } else if !value.prefix(while: { $0 != "/" }).contains(":") {
            self = .file(GitPath.canonical(URL(fileURLWithPath: value, relativeTo: checkout)))
        } else {
            self = .url(value)
        }
    }

    static func pushDestinations(for remote: String, in checkout: URL) -> Set<Self> {
        let prefix = ["-C", checkout.path, "remote", "get-url"]
        let push = GitCommand.run(prefix + ["--push", "--all", "--", remote])
        guard push.exitCode == 0, !push.output.isEmpty else { return [] }
        var destinations = Set(push.output.split(separator: "\n").map { Self(String($0), relativeTo: checkout) })

        // Git supports paired fetch and push URLs for the same repository.
        let fetch = GitCommand.run(prefix + ["--", remote])
        if fetch.exitCode == 0, !fetch.output.isEmpty {
            destinations.insert(Self(fetch.output, relativeTo: checkout))
        }
        return destinations
    }
}
