import Foundation

/// Someone whose commits the Log can list on their own (#58).
struct LogAuthor: Hashable, Sendable {
    var name: String
    var email: String
    /// How many of the commits the Log lists are theirs, for the order of the menu.
    var commits = 0

    /// What `git log --author` matches with `--fixed-strings`: the address in its brackets, or, without one, the name
    /// and the bracket after it.
    var pattern: String { email.isEmpty ? "\(name) <" : "<\(email)>" }

    /// The arguments that list only their commits.
    var logArguments: [String] { ["--fixed-strings", "--author=\(pattern)"] }

    /// The same person: the same address, or the same name where one has no address.
    func isSame(as other: LogAuthor) -> Bool {
        email.isEmpty || other.email.isEmpty ? name == other.name : email.lowercased() == other.email.lowercased()
    }

    var label: String { name.isEmpty ? email : name }

    /// Whether they wrote `commit`, as `logArguments` would pick it: by address, or by name where they have none.
    func wrote(_ commit: Commit) -> Bool {
        email.isEmpty ? commit.author == name : commit.email.lowercased() == email.lowercased()
    }
}

extension Git {
    /// Who wrote the commits `scope` lists (HEAD's when it is empty), most commits first.
    static func logAuthors(in dir: URL, scope: [String]) async -> [LogAuthor] {
        let revisions = scope.isEmpty ? ["HEAD"] : scope
        // Without a revision, `git shortlog` would read a log from its input.
        guard let text = try? await runString(["shortlog", "-sne"] + revisions + ["--"], in: dir) else { return [] }
        return parseShortlog(text)
    }

    /// Parses `git shortlog -sne`: "   12\tName <address>" per author.
    static func parseShortlog(_ text: String) -> [LogAuthor] {
        let authors: [LogAuthor] = text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let count = Int(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
            let who = parts[1].trimmingCharacters(in: .whitespaces)
            if who.hasSuffix(">"), let open = who.lastIndex(of: "<") {
                let name = who[..<open].trimmingCharacters(in: .whitespaces)
                let email = String(who[who.index(after: open)..<who.index(before: who.endIndex)])
                return LogAuthor(name: name, email: email, commits: count)
            }
            return LogAuthor(name: who, email: "", commits: count)
        }
        return authors.enumerated().sorted { a, b in
            a.element.commits != b.element.commits ? a.element.commits > b.element.commits : a.offset < b.offset
        }.map(\.element)
    }

    /// Whom commits here are made as (`user.name`, `user.email`); nil when neither is set.
    static func identity(in dir: URL) async -> LogAuthor? {
        async let name = runString(["config", "user.name"], in: dir, okStatuses: [0, 1])
        async let email = runString(["config", "user.email"], in: dir, okStatuses: [0, 1])
        let n = ((try? await name) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let e = ((try? await email) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty && e.isEmpty ? nil : LogAuthor(name: n, email: e)
    }
}
