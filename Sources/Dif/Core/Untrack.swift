import Foundation

/// Leaving out files git already tracks: a line in `.gitignore` does nothing for them until git stops tracking them.
extension WorkingTree {
    /// Stops git tracking `path`, a file or every file in a folder, and adds the line that leaves it out to the
    /// repository's `.gitignore`. The files stay on disk: their removal is staged, and committing it takes them out of
    /// the repository. nil when git tracks nothing there. Undoing gives the index and `.gitignore` back.
    static func untrack(_ path: String, isDirectory: Bool, in root: URL) async throws -> Untracked? {
        let listed = try await Git.run(["--literal-pathspecs", "ls-files", "-z", "--", path], in: root)
        let paths = listed.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        guard !paths.isEmpty else { return nil }
        var snapshot = IndexSnapshot(before: try await indexEntries(paths, in: root))
        let gitignore = root.appendingPathComponent(".gitignore")
        var record = try await addIgnorePatterns([GitIgnore.pattern(for: path, isDirectory: isDirectory)], to: gitignore, in: root)
            ?? Record(root: root)
        do {
            // Out of the index only: `update-index` never touches the working tree.
            try await git(["update-index", "--force-remove"], paths: paths, in: root)
            snapshot.after = try await indexEntries(paths, in: root)
        } catch {
            try? await setIndexEntries(snapshot.before, in: root)
            _ = await undo(record)
            record.discard()
            throw error
        }
        record.index = snapshot
        let tracked = try await Git.run(["--literal-pathspecs", "ls-files", "--", ".gitignore"], in: root)
        return Untracked(record: record, files: paths.count, gitignoreIsNew: tracked.isEmpty)
    }

    struct Untracked {
        var record: Record
        /// The files git stopped tracking.
        var files: Int
        /// `.gitignore` is not in the repository yet: unlike a change to one that is, it is not ticked for the commit.
        var gitignoreIsNew: Bool
    }

    /// The paths HEAD has and the index has taken out: removals staged on purpose, such as files git was told to stop
    /// tracking, which a commit must take out even though they are still on disk. Empty before the first commit.
    static func stagedRemovals(in root: URL) async -> Set<String> {
        guard let data = try? await Git.run(["diff", "--cached", "--name-only", "--diff-filter=D", "--no-renames", "-z"], in: root) else {
            return []
        }
        return Set(data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) })
    }
}
