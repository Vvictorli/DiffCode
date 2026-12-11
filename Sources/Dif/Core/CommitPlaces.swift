import Foundation

/// Where commits are (#82): which are on no remote yet, which branches hold one, and whether GitHub hosts the
/// repository (and so knows its authors' pictures).
extension Git {
    /// At most this many commits are read as not pushed: a long local history (an import not pushed yet) stays cheap.
    static let unpushedLimit = 10_000

    /// The commits on a local branch (or HEAD) that no remote branch has: what pushing would send somewhere. Empty for
    /// a repository with no remote, where every commit would stand out and none would mean anything.
    static func unpushedCommits(in dir: URL, remotes: [String: String]) async -> Set<String> {
        guard !remotes.isEmpty else { return [] }
        let out = (try? await runString(["rev-list", "--max-count=\(unpushedLimit)", "HEAD", "--branches", "--not", "--remotes", "--"],
                                        in: dir)) ?? ""
        return Set(out.split(whereSeparator: \.isNewline).map(String.init))
    }

    /// The branches that hold `hash`, local ones first, by their short names ("main", "origin/main").
    static func branches(containing hash: String, in dir: URL) async -> [String] {
        let out = (try? await runString(["for-each-ref", "--contains", hash, "--format=%(refname)", "refs/heads", "refs/remotes"],
                                        in: dir)) ?? ""
        return parseBranchRefs(out)
    }

    /// `for-each-ref --format=%(refname)`: local branches, then remote ones, without a remote's HEAD.
    static func parseBranchRefs(_ text: String) -> [String] {
        var local: [String] = [], remote: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("refs/heads/") {
                local.append(String(line.dropFirst("refs/heads/".count)))
            } else if line.hasPrefix("refs/remotes/"), !line.hasSuffix("/HEAD") {
                remote.append(String(line.dropFirst("refs/remotes/".count)))
            }
        }
        return local + remote
    }

    /// Whether a remote is on github.com, which shows an author's picture for a commit email without signing in.
    static func isOnGitHub(_ remotes: [String: String]) -> Bool {
        remotes.values.contains { url in webLocation(url).map { $0.host.lowercased() == "github.com" } ?? false }
    }
}
