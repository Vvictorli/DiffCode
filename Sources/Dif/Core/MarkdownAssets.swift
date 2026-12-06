import Foundation

/// Where pictures pasted into or dropped on a Markdown page go (#42): a picture of the repository is linked where it
/// is; any other is put in `assets/` beside the Markdown file, under a name no file there has yet, and linked there.
///
/// The Rust port is `windows/crates/core/src/markdown_assets.rs`.
enum MarkdownAssets {
    static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic", "avif", "ico"]

    static func isPicture(_ file: URL) -> Bool {
        pictureExtensions.contains(file.pathExtension.lowercased())
    }

    /// The name a pasted picture gets, from when it was pasted: `image-20261206-153012.png`.
    static func pastedName(at date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "image-%04d%02d%02d-%02d%02d%02d.png", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                      parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    /// `name` in `folder`, or `name-2`, `name-3`… when that is taken.
    static func freeFile(in folder: URL, named name: String) -> URL {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var file = folder.appendingPathComponent(name)
        var n = 1
        while FileManager.default.fileExists(atPath: file.path) {
            n += 1
            file = folder.appendingPathComponent(ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)")
        }
        return file
    }

    /// How a document in `folder` links to `file`: a path from the folder, with `/` between its parts and with what
    /// Markdown would read otherwise escaped.
    static func reference(to file: URL, from folder: URL) -> String {
        let to = file.standardizedFileURL.pathComponents, from = folder.standardizedFileURL.pathComponents
        var common = 0
        while common < to.count - 1, common < from.count, to[common] == from[common] { common += 1 }
        let parts = Array(repeating: "..", count: from.count - common) + to[common...]
        return parts.map(escaped).joined(separator: "/")
    }

    /// The Markdown that shows a picture, named by its file.
    static func markdown(_ reference: String, file: URL) -> String {
        var name = (file.lastPathComponent as NSString).deletingPathExtension
        for c in ["\\", "[", "]"] { name = name.replacingOccurrences(of: c, with: "\\" + c) }
        return "![\(name)](\(reference))"
    }

    /// Puts pictures where the document in `folder` (of the repository at `root`) links them, and gives the Markdown
    /// for them: files of the repository stay where they are, others are copied into `assets/`, and `png` (a pasted
    /// picture) is written there. Nil when nothing could be put anywhere.
    static func place(files: [URL], png: Data?, folder: URL, root: URL?, now: Date = Date()) -> String? {
        let assets = folder.appendingPathComponent("assets")
        var shown: [String] = []
        func ensureAssets() -> Bool {
            (try? FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)) != nil
        }
        for file in files where isPicture(file) {
            let standard = file.standardizedFileURL
            if let root, standard.path.hasPrefix(root.standardizedFileURL.path + "/") {
                shown.append(markdown(reference(to: standard, from: folder), file: standard))
            } else if ensureAssets() {
                let copy = freeFile(in: assets, named: standard.lastPathComponent)
                guard (try? FileManager.default.copyItem(at: standard, to: copy)) != nil else { continue }
                shown.append(markdown(reference(to: copy, from: folder), file: copy))
            }
        }
        if let png, ensureAssets() {
            let file = freeFile(in: assets, named: pastedName(at: now))
            if (try? png.write(to: file)) != nil { shown.append(markdown(reference(to: file, from: folder), file: file)) }
        }
        return shown.isEmpty ? nil : shown.joined(separator: "\n\n")
    }

    private static func escaped(_ part: String) -> String {
        var out = ""
        for c in part {
            switch c {
            case "%": out += "%25"
            case " ": out += "%20"
            case "(": out += "%28"
            case ")": out += "%29"
            case "<": out += "%3C"
            case ">": out += "%3E"
            default: out.append(c)
            }
        }
        return out
    }
}
