import AppKit
import CryptoKit
import SwiftUI

/// Authors' pictures for the Log and the Git graph (#82). GitHub shows the picture of the account a commit email
/// belongs to without signing in (`avatars.githubusercontent.com/u/e?email=`, the address GitHub Desktop uses), so a
/// repository on github.com gets them; the emails of a repository anywhere else stay on this computer. A picture is
/// kept on disk for a week, and so is the fact that GitHub does not know an email (it answers with its default
/// picture then), so each email is asked for once a week at most.
@MainActor
@Observable
final class AuthorPictures {
    static let shared = AuthorPictures()

    /// The pictures that arrived, by lower-cased email.
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var running = 0

    /// The size asked for, in pixels: enough for the largest place a picture shows, on a Retina screen.
    nonisolated static let pixels = 64
    /// GitHub's picture for an email it does not know: its SHA-256, which GitHub also sends as the ETag.
    nonisolated static let defaultDigest = "6fc333308ecddc5d9d3c67b9df7f74161551c2cfa5f7229eb1286693ed377401"
    nonisolated static let keepFor: TimeInterval = 7 * 24 * 3600
    /// How many are asked for at once, so a Log of many authors does not open dozens of connections.
    private static let atOnce = 4

    func image(for email: String) -> NSImage? { images[Self.key(email)] }

    /// Reads `email`'s picture from disk or GitHub, unless it is known or on its way.
    func want(_ email: String) {
        let key = Self.key(email)
        guard key.contains("@"), images[key] == nil, asked.insert(key).inserted else { return }
        waiting.append(key)
        pump()
    }

    private func pump() {
        while running < Self.atOnce, !waiting.isEmpty {
            let key = waiting.removeFirst()
            running += 1
            Task { [weak self] in
                let data = await Self.load(key)
                guard let self else { return }
                self.running -= 1
                if let data, let image = NSImage(data: data) { self.images[key] = image }
                self.pump()
            }
        }
    }

    nonisolated static func key(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    nonisolated static func url(for key: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~@")
        guard let email = key.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://avatars.githubusercontent.com/u/e?email=\(email)&s=\(pixels)")
    }

    nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static var folder: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "DiffCode").appendingPathComponent("avatars")
    }

    /// The picture for `key`: from disk while it is fresh, else from GitHub. Nil when GitHub does not know the email,
    /// or cannot be reached (then not written down, so the next run asks again).
    private nonisolated static func load(_ key: String) async -> Data? {
        let folder = Self.folder
        let name = digest(Data(key.utf8))
        let file = folder.appendingPathComponent(name)
        let unknown = folder.appendingPathComponent(name + ".none")
        if isFresh(file), let data = try? Data(contentsOf: file) { return data }
        if isFresh(unknown) { return nil }
        guard let url = url(for: key), let data = await download(url) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if digest(data) == defaultDigest {
            try? Data().write(to: unknown)
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        try? data.write(to: file)
        try? FileManager.default.removeItem(at: unknown)
        return data
    }

    private nonisolated static func isFresh(_ file: URL) -> Bool {
        guard let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return Date().timeIntervalSince(date) < keepFor
    }

    /// A picture from GitHub, without cookies, in 15 seconds at most.
    private nonisolated static func download(_ url: URL) async -> Data? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 15)),
              let status = (response as? HTTPURLResponse)?.statusCode, status == 200, !data.isEmpty, data.count < 1 << 20 else { return nil }
        return data
    }
}

/// A commit's author as a small round picture (#82): GitHub's for a repository on github.com, else the first letter
/// of the name in a circle coloured by it.
struct AuthorAvatar: View {
    var name: String
    var email: String
    /// Whether GitHub's picture may be asked for: Settings says so and the repository is on github.com.
    var github: Bool
    var size: CGFloat = 14

    var body: some View {
        let image = github ? AuthorPictures.shared.image(for: email) : nil
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                letter
            }
        }
        .frame(width: UI.s(size), height: UI.s(size))
        .clipShape(Circle())
        .task(id: github ? email : "") {
            if github { AuthorPictures.shared.want(email) }
        }
    }

    private var letter: some View {
        let pair = ProjectAvatar.colors(for: name)
        return Circle()
            .fill(LinearGradient(colors: [Color(NSColor(hex: pair.0)), Color(NSColor(hex: pair.1))],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(
                Text(String(name.trimmingCharacters(in: .whitespaces).first ?? "?").uppercased())
                    .font(.ui(size: size * 0.56, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            )
    }
}

/// A commit on no remote yet (#82): an arrow up, as on the push button.
struct UnpushedMark: View {
    var body: some View {
        Image(systemName: "arrow.up")
            .font(.ui(size: 8.5, weight: .bold))
            .foregroundStyle(Color.difAccent)
            .frame(width: UI.s(17), height: UI.s(14))
            .background(Capsule().fill(Color.difAccent.opacity(0.15)))
            .help(Self.tip)
    }

    static let tip = L("Not pushed: on no remote branch yet", "未推送：还不在任何远程分支上")
}

/// The branches that hold a commit (#82), under its message: local ones, then remote ones.
struct CommitBranchesLine: View {
    /// Nil while they are read.
    var branches: [String]?
    var unpushed = false

    /// How many are named; the rest are counted, and all are in the tooltip.
    static let shown = 6

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            Image(systemName: "arrow.triangle.branch").font(.ui(size: 9.5))
            Text(branches.map(Self.text) ?? L("Reading branches…", "正在读取分支…"))
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if unpushed { UnpushedMark() }
        }
        .font(.ui(size: 11))
        .foregroundStyle(Color.difText3)
        .help(Self.tip(branches))
    }

    static func text(_ branches: [String]) -> String {
        if branches.isEmpty { return L("On no branch", "不在任何分支上") }
        let names = branches.prefix(shown).joined(separator: L(", ", "、"))
        return branches.count > shown ? L("\(names) and \(branches.count - shown) more", "\(names) 等 \(branches.count) 个分支") : names
    }

    static func tip(_ branches: [String]?) -> String {
        guard let branches, !branches.isEmpty else { return L("The branches that hold this commit", "包含这个提交的分支") }
        let listed = branches.prefix(40).joined(separator: "\n")
        return L("Branches that hold this commit:", "包含这个提交的分支：") + "\n" + listed + (branches.count > 40 ? "\n…" : "")
    }
}
