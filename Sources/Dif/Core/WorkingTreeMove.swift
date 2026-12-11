import Foundation

/// Renaming and moving what the file tree shows (#81), here or on another computer.
extension WorkingTree {
    /// Renames or moves the file or folder at `path` to `destination` (both relative to `root`), making the folders
    /// above it as needed. What git tracks goes through `git mv`, so that the change lists as a rename; anything
    /// else is moved as it is. Undoing moves it back and gives the index back what it had.
    static func move(_ path: String, to destination: String, in root: URL) async throws -> Record {
        guard path != destination else { throw Failure(message: L("The new path is the same as the old one.", "新路径和原来的一样。")) }
        let caseOnly = path.lowercased() == destination.lowercased()
        let now = await stamps([path, destination], in: root)
        guard now[0] != nil else { throw Failure(message: L("“\(path)” is no longer there.", "“\(path)”已经不在了。")) }
        guard caseOnly || now[1] == nil else { throw Failure(message: L("“\(destination)” already exists.", "“\(destination)”已经存在。")) }

        // The folders the move makes, deepest first, for undoing to take away again.
        let above = FileTree.ancestors(of: destination).reversed().map { $0 }
        let missing = zip(above, await stamps(above, in: root)).filter { $0.1 == nil }.map(\.0)
        let tracked = try await trackedPaths(under: path, in: root)
        let movedTo = tracked.map { destination + $0.dropFirst(path.count) }
        let before = tracked.isEmpty ? [:] : try await indexEntries(tracked + movedTo, in: root)
        if tracked.isEmpty {
            try await moveItem(path, to: destination, in: root)
        } else {
            // git moves the whole folder, what it does not track included, but wants the folder it goes into.
            try await makeFolder((destination as NSString).deletingLastPathComponent, in: root)
            _ = try await Git.run(["--literal-pathspecs", "mv", "--", path, destination], in: root)
        }

        var record = Record(root: root)
        record.createdFolders = missing
        // Undoing moves what is now at the destination back, if nothing has taken the old place since.
        record.entries = [Entry(path: path, backup: root.appendingPathComponent(destination), moved: true, after: nil)]
        if !tracked.isEmpty {
            record.index = IndexSnapshot(before: before, after: (try? await indexEntries(tracked + movedTo, in: root)) ?? [:])
        }
        return record
    }

    /// What git tracks at `path`: the file itself, or every file in the folder.
    static func trackedPaths(under path: String, in root: URL) async throws -> [String] {
        let data = try await Git.run(["--literal-pathspecs", "ls-files", "-z", "--cached", "--", path], in: root)
        let prefix = path + "/"
        return Set(data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) })
            .filter { $0 == path || $0.hasPrefix(prefix) }
            .sorted()
    }

    /// The path typed for a file or folder, without the "./" in front or the "/" behind.
    nonisolated static func normalizedPath(_ text: String) -> String {
        var path = text.trimmingCharacters(in: .whitespaces)
        while path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Why `text` cannot be the new path of what is at `old`, nil when it can (or when it is `old` itself, which
    /// changes nothing). `taken` says whether a path is in use already.
    nonisolated static func newPathProblem(_ text: String, from old: String, taken: (String) -> Bool) -> String? {
        let path = normalizedPath(text)
        guard !path.isEmpty else { return L("Type a name", "请输入名字") }
        guard path != old else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if path.hasPrefix("/") || parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            return L("Use a path inside the project, like src/Main.kt", "请填写项目里的路径，例如 src/Main.kt")
        }
        if parts.contains(where: { $0.lowercased() == ".git" }) { return L("Nothing can go into .git", "不能放进 .git") }
        if path.hasPrefix(old + "/") { return L("A folder cannot go inside itself", "不能把文件夹移到它自己里面") }
        if path.lowercased() != old.lowercased(), taken(path) { return L("“\(path)” already exists", "“\(path)”已经存在") }
        return nil
    }
}
