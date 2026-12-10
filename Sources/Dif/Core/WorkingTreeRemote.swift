import Foundation

/// The working tree's file operations wherever the repository is: through the file system on this Mac, by commands
/// in its ssh connections on another computer (#13). There the files are copied, moved and checked where they are,
/// so that nothing but the answers crosses the network, and permissions and links stay what they were.
///
/// The copies an operation keeps for undoing it live on the same computer as the files: on another one, in a folder
/// beside the repository's own files (`.git/diffcode-undo`), on the same disk, so that moving a file there and back
/// is a rename. Leftovers of an earlier run of DiffCode are cleared after a week.
extension WorkingTree {
    /// `__dc_st PATH` prints what tells whether a file there changed: "time crc size" (crc and size as `cksum` gives
    /// them; of the link's target path for a link), or "-" when nothing is there. Links are not followed.
    static let remoteStampFunction = """
    __dc_st() { if [ -L "$1" ]; then __dc_c=$(readlink -- "$1" | cksum); elif [ -f "$1" ]; then __dc_c=$(cksum <"$1"); \
    elif [ -e "$1" ]; then __dc_c='0 0'; else echo -; return; fi; printf '%s %s\\n' "$($__dc_m "$1" 2>/dev/null || echo 0)" "$__dc_c"; }

    """

    /// A stamp as `__dc_st` printed it; nil for "-" (or anything else it does not print).
    static func remoteStamp(_ text: Substring) -> Stamp? {
        let fields = text.split(separator: " ")
        guard fields.count == 3, let time = TimeInterval(fields[0]), let size = Int64(fields[2]) else { return nil }
        return Stamp(size: size, modified: Date(timeIntervalSince1970: time), checksum: String(fields[1]))
    }

    /// Runs `script` in `root` there; throws when it cannot be run or does not finish with status 0.
    private static func runThere(_ script: String, in root: URL) async throws -> String {
        guard let target = root.sshTarget else { throw Failure(message: "Not on another computer.") }
        let reply = try await SSH.run("cd -- \(SSH.quote(root.remotePath)) || exit 3\n" + script, on: target)
        guard reply.status == 0 else {
            let said = reply.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: said.isEmpty ? L("The command failed on \(target.label).", "命令在 \(target.label) 上失败了。") : said)
        }
        return String(decoding: reply.output, as: UTF8.self)
    }

    /// Answer lines of a script that prints one line per path.
    private static func lines(_ output: String, count: Int) throws -> [Substring] {
        let lines = output.split(separator: "\n").prefix(count)
        guard lines.count == count else { throw Failure(message: L("An answer was cut short.", "回复不完整。")) }
        return Array(lines)
    }

    /// A folder for one operation's copies, beside the files they are copies of.
    static func makeBackupDirectory(for root: URL) async throws -> URL {
        guard let target = root.sshTarget else { return try makeBackupDirectory() }
        let output = try await runThere("""
        h=$(git rev-parse --git-path diffcode-undo) || exit 4
        case $h in /*) ;; *) h=$PWD/$h;; esac
        mkdir -p -- "$h" || exit 4
        find "$h" ! -path "$h" -prune -mtime +7 -exec rm -rf -- {} + 2>/dev/null
        mktemp -d "$h/XXXXXXXX"
        """, in: root)
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SSH.isAbsolutePath(path), path.contains("/diffcode-undo/") else {
            throw Failure(message: L("No folder for the copies could be made on \(target.label).", "无法在 \(target.label) 上创建存放副本的文件夹。"))
        }
        return .ssh(target, path: path)
    }

    /// Copies of `paths` in `directory`, named by their place in the list; nil for a path with nothing there.
    /// - Parameter followingLinks: a link's target is copied rather than the link.
    static func backUp(_ paths: [String], in root: URL, to directory: URL, followingLinks: Bool = false) async throws -> [URL?] {
        guard !paths.isEmpty else { return [] }
        guard root.isSSH else {
            let fm = FileManager.default
            return try paths.enumerated().map { index, path in
                let url = root.appendingPathComponent(path)
                guard stamp(url) != nil else { return nil }
                let copy = directory.appendingPathComponent(String(index))
                if followingLinks {
                    try Data(contentsOf: url).write(to: copy)
                } else {
                    try fm.copyItem(at: url, to: copy)
                }
                return copy
            }
        }
        let output = try await runThere("""
        d=\(SSH.quote(directory.remotePath)); i=0
        for f in \(paths.map(SSH.quote).joined(separator: " ")); do
          if [ -e "$f" ] || [ -L "$f" ]; then cp \(followingLinks ? "-p" : "-pPR") -- "$f" "$d/$i" && echo 1 || echo e; else echo 0; fi
          i=$((i+1))
        done
        """, in: root)
        return try lines(output, count: paths.count).enumerated().map { index, line in
            switch line {
            case "1": return directory.appendingPathComponent(String(index))
            case "0": return nil
            default: throw Failure(message: L("“\(paths[index])” could not be copied.", "无法复制“\(paths[index])”。"))
            }
        }
    }

    /// The stamps of `paths` now, nil where nothing is there.
    static func stamps(_ paths: [String], in root: URL) async -> [Stamp?] {
        guard root.isSSH else { return paths.map { stamp(root.appendingPathComponent($0)) } }
        guard !paths.isEmpty,
              let output = try? await runThere(remoteStampFunction + "for f in \(paths.map(SSH.quote).joined(separator: " ")); do __dc_st \"$f\"; done",
                                               in: root),
              let lines = try? lines(output, count: paths.count) else { return paths.map { _ in nil } }
        return lines.map(remoteStamp)
    }

    /// Removes the files at `paths` (not folders).
    static func removeFiles(_ paths: [String], in root: URL) async throws {
        guard !paths.isEmpty else { return }
        guard root.isSSH else {
            for path in paths { try FileManager.default.removeItem(at: root.appendingPathComponent(path)) }
            return
        }
        _ = try await runThere("rm -f -- \(paths.map(SSH.quote).joined(separator: " "))", in: root)
    }

    /// Moves the file or folder at `path` to `destination` as it is, making the folders above it as needed (#81).
    /// A change of case alone goes by way of another name, for disks that see both names as one.
    static func moveItem(_ path: String, to destination: String, in root: URL) async throws {
        let caseOnly = path != destination && path.lowercased() == destination.lowercased()
        guard root.isSSH else {
            let fm = FileManager.default
            let from = root.appendingPathComponent(path), to = root.appendingPathComponent(destination)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if caseOnly {
                let aside = root.appendingPathComponent(path + ".diffcode-rename-" + UUID().uuidString.prefix(8))
                try fm.moveItem(at: from, to: aside)
                try fm.moveItem(at: aside, to: to)
            } else {
                try fm.moveItem(at: from, to: to)
            }
            return
        }
        let parent = (destination as NSString).deletingLastPathComponent
        _ = try await runThere((parent.isEmpty ? "" : "mkdir -p -- \(SSH.quote(parent)) && ")
                               + "mv -- \(SSH.quote(path)) \(SSH.quote(destination))", in: root)
    }

    /// Removes the folders at `paths`, in that order, where they are empty; leaves the others.
    static func removeEmptyFolders(_ paths: [String], in root: URL) async {
        guard !paths.isEmpty else { return }
        guard root.isSSH else {
            let fm = FileManager.default
            for path in paths {
                let url = root.appendingPathComponent(path)
                if (try? fm.contentsOfDirectory(atPath: url.path))?.isEmpty == true { try? fm.removeItem(at: url) }
            }
            return
        }
        _ = try? await runThere(paths.map { "rmdir -- \(SSH.quote($0)) 2>/dev/null" }.joined(separator: "\n") + "\ntrue", in: root)
    }

    /// Makes the folder at `path` and those above it.
    static func makeFolder(_ path: String, in root: URL) async throws {
        guard !path.isEmpty else { return }
        guard root.isSSH else {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
            return
        }
        _ = try await runThere("mkdir -p -- \(SSH.quote(path))", in: root)
    }

    /// On another computer, where there is no Trash: moves the files and folders at `paths` into `directory`, named
    /// by their place in the list. Returns where each went, nil for a path with nothing there, and the paths that
    /// could not be moved.
    static func moveAway(_ paths: [String], in root: URL, to directory: URL) async throws -> (moved: [URL?], failed: [String]) {
        guard !paths.isEmpty else { return ([], []) }
        let output = try await runThere("""
        d=\(SSH.quote(directory.remotePath)); i=0
        for f in \(paths.map(SSH.quote).joined(separator: " ")); do
          if [ -e "$f" ] || [ -L "$f" ]; then mv -- "$f" "$d/$i" && echo 1 || echo e; else echo 0; fi
          i=$((i+1))
        done
        """, in: root)
        var moved: [URL?] = [], failed: [String] = []
        for (index, line) in try lines(output, count: paths.count).enumerated() {
            moved.append(line == "1" ? directory.appendingPathComponent(String(index)) : nil)
            if line == "e" { failed.append(paths[index]) }
        }
        return (moved, failed)
    }

    /// `undo`'s files on another computer: in one command, each entry is put back only if its file is still what
    /// the operation left. Returns the new stamp of every path put back, and how many were left as they were.
    static func undoThere(_ record: Record) async -> (restored: [String: Stamp?], skipped: Int) {
        guard !record.entries.isEmpty else { return ([:], 0) }
        var script = remoteStampFunction + """
        u() {
          [ "$(__dc_st "$1")" = "$2" ] || { echo s; return; }
          if [ "$4" = 1 ]; then
            { [ -e "$3" ] || [ -L "$3" ]; } && mkdir -p -- "$(dirname -- "$1")" && mv -- "$3" "$1" || { echo s; return; }
          else
            if [ -L "$1" ]; then rm -f -- "$1" || { echo s; return; }; fi
            if [ -n "$3" ]; then
              mkdir -p -- "$(dirname -- "$1")" && mv -f -- "$3" "$1" || { echo s; return; }
              [ -L "$1" ] || touch -- "$1"
            elif [ "$2" != - ]; then rm -f -- "$1" || { echo s; return; }
            fi
          fi
          echo "r $(__dc_st "$1")"
        }

        """
        for entry in record.entries {
            let after = entry.after.map { "\(Int64($0.modified.timeIntervalSince1970)) \($0.checksum ?? "0 0") \($0.size)" } ?? "-"
            script += "u \(SSH.quote(entry.path)) \(SSH.quote(after)) \(SSH.quote(entry.backup?.remotePath ?? "")) \(entry.moved ? 1 : 0)\n"
        }
        guard let output = try? await runThere(script, in: record.root),
              let lines = try? lines(output, count: record.entries.count) else { return ([:], record.entries.count) }
        var restored: [String: Stamp?] = [:]
        var skipped = 0
        for (entry, line) in zip(record.entries, lines) {
            if line.hasPrefix("r ") {
                restored[entry.path] = .some(remoteStamp(line.dropFirst(2)))
            } else {
                skipped += 1
            }
        }
        return (restored, skipped)
    }

    /// Removes folders of copies (in the background, for those on another computer).
    static func discardBackups(_ directories: [URL]) {
        for directory in directories {
            guard let target = directory.sshTarget else {
                try? FileManager.default.removeItem(at: directory)
                continue
            }
            // Only ever a folder `makeBackupDirectory(for:)` made.
            let path = directory.remotePath
            guard path.contains("/diffcode-undo/") else { continue }
            Task.detached { _ = try? await SSH.run("rm -rf -- \(SSH.quote(path))", on: target) }
        }
    }
}
