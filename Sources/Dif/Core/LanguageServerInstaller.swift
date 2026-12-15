import Foundation

enum LanguageServerInstallError: LocalizedError {
    case notInstallable(String)
    case missingToolchain(tool: String, server: String)
    case releaseNotFound(String)
    case httpFailure(Int)
    case commandFailed(String)
    case binaryMissing(String)

    var errorDescription: String? {
        switch self {
        case .notInstallable(let hint):
            return hint
        case .missingToolchain(let tool, let server):
            return L("\(tool) is required to install \(server) · install \(tool) first",
                     "安装 \(server) 需要 \(tool) · 请先安装 \(tool)")
        case .releaseNotFound(let asset):
            return L("Could not find a macOS download (\(asset)) in the latest release",
                     "在最新版本中未找到 macOS 安装包（\(asset)）")
        case .httpFailure(let code):
            return L("Download failed (HTTP \(code))", "下载失败（HTTP \(code)）")
        case .commandFailed(let detail):
            return detail
        case .binaryMissing(let name):
            return L("Installation finished but executable '\(name)' was not found",
                     "安装完成但未找到可执行文件「\(name)」")
        }
    }
}

enum LanguageServerInstaller {
    private static var isARM64: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    static func install(
        _ spec: LanguageServerSpec,
        toolsRoot: URL = LanguageServerLocator.toolsRoot,
        onProgress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: toolsRoot, withIntermediateDirectories: true)
        let staging = toolsRoot.appendingPathComponent(".staging-\(spec.id)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let version: String?
        let stagedBinary: URL

        switch spec.installMethod {
        case .githubGzipBinary(let repo, let assetArm64, let assetX64, let binaryName):
            let assetName = isARM64 ? assetArm64 : assetX64
            onProgress(L("Fetching latest release…", "正在获取最新版本…"))
            let release = try await fetchLatestGitHubRelease(repo: repo)
            guard let downloadURL = release.assets.first(where: { $0.name == assetName })?.browserDownloadURL else {
                throw LanguageServerInstallError.releaseNotFound(assetName)
            }
            onProgress(L("Downloading \(spec.name) \(release.tagName)…", "正在下载 \(spec.name) \(release.tagName)…"))
            let downloaded = try await downloadFile(from: downloadURL)
            defer { try? fm.removeItem(at: downloaded) }
            onProgress(L("Extracting…", "正在解压…"))
            let binDir = staging.appendingPathComponent("bin", isDirectory: true)
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            let target = binDir.appendingPathComponent(binaryName)
            try await decompressGzip(from: downloaded, to: target)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            version = cleanVersion(release.tagName)
            stagedBinary = target

        case .githubTarGz(let repo, let suffixArm64, let suffixX64, let relativeBinaryPath):
            let suffix = isARM64 ? suffixArm64 : suffixX64
            onProgress(L("Fetching latest release…", "正在获取最新版本…"))
            let release = try await fetchLatestGitHubRelease(repo: repo)
            guard let downloadURL = release.assets.first(where: { $0.name.hasSuffix(suffix) })?.browserDownloadURL else {
                throw LanguageServerInstallError.releaseNotFound(suffix)
            }
            onProgress(L("Downloading \(spec.name) \(release.tagName)…", "正在下载 \(spec.name) \(release.tagName)…"))
            let downloaded = try await downloadFile(from: downloadURL)
            defer { try? fm.removeItem(at: downloaded) }
            onProgress(L("Extracting…", "正在解压…"))
            try await runProcess(
                executable: URL(fileURLWithPath: "/usr/bin/tar"),
                arguments: ["-xzf", downloaded.path, "-C", staging.path],
                environment: AppEnvironment.toolEnvironment()
            )
            let target = staging.appendingPathComponent(relativeBinaryPath)
            guard fm.fileExists(atPath: target.path) else {
                throw LanguageServerInstallError.binaryMissing(relativeBinaryPath)
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            version = cleanVersion(release.tagName)
            stagedBinary = target

        case .npm(let packages, let binaryName):
            let env = AppEnvironment.toolEnvironment(waitingUpTo: 3)
            guard let npm = findTool("npm", in: env) else {
                throw LanguageServerInstallError.missingToolchain(tool: "npm", server: spec.name)
            }
            onProgress(L("Installing via npm…", "正在通过 npm 安装…"))
            var args = ["install", "--prefix", staging.path, "--no-audit", "--no-fund"]
            args.append(contentsOf: packages)
            try await runProcess(executable: npm, arguments: args, environment: env)
            let target = staging.appendingPathComponent("node_modules/.bin").appendingPathComponent(binaryName)
            guard fm.isExecutableFile(atPath: target.path) else {
                throw LanguageServerInstallError.binaryMissing(binaryName)
            }
            version = readNpmVersion(in: staging, packageName: packages[0])
            stagedBinary = target

        case .goInstall(let packagePath, let binaryName):
            let env = AppEnvironment.toolEnvironment(waitingUpTo: 3)
            guard let go = findTool("go", in: env) else {
                throw LanguageServerInstallError.missingToolchain(tool: "go", server: spec.name)
            }
            onProgress(L("Building via go install…", "正在通过 go install 安装…"))
            let binDir = staging.appendingPathComponent("bin", isDirectory: true)
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            var goEnv = env
            goEnv["GOBIN"] = binDir.path
            try await runProcess(executable: go, arguments: ["install", packagePath], environment: goEnv)
            let target = binDir.appendingPathComponent(binaryName)
            guard fm.isExecutableFile(atPath: target.path) else {
                throw LanguageServerInstallError.binaryMissing(binaryName)
            }
            version = nil
            stagedBinary = target

        case .systemOnly(let en, let zh):
            throw LanguageServerInstallError.notInstallable(L(en, zh))
        }

        if let version, !version.isEmpty {
            try? version.write(to: staging.appendingPathComponent(".version"), atomically: true, encoding: .utf8)
        }

        // Remove quarantine attribute if set (best-effort).
        _ = try? await runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/xattr"),
            arguments: ["-dr", "com.apple.quarantine", staging.path],
            environment: AppEnvironment.toolEnvironment()
        )

        let destination = LanguageServerLocator.managedDirectory(for: spec.id, toolsRoot: toolsRoot)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: staging, to: destination)

        let relative = stagedBinary.path.replacingOccurrences(of: staging.path + "/", with: "")
        let finalBinary = destination.appendingPathComponent(relative)
        guard fm.isExecutableFile(atPath: finalBinary.path) else {
            throw LanguageServerInstallError.binaryMissing(spec.executableName)
        }
        return finalBinary
    }

    static func uninstall(
        _ spec: LanguageServerSpec,
        toolsRoot: URL = LanguageServerLocator.toolsRoot
    ) throws {
        let fm = FileManager.default
        let destination = LanguageServerLocator.managedDirectory(for: spec.id, toolsRoot: toolsRoot)
        let rootStd = toolsRoot.standardizedFileURL.path
        let destStd = destination.standardizedFileURL.path
        guard destStd.hasPrefix(rootStd + "/"), fm.fileExists(atPath: destStd) else { return }
        try fm.removeItem(at: destination)
    }

    // MARK: - Helpers

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }
        let tagName: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }

    private static func fetchLatestGitHubRelease(repo: String) async throws -> GitHubRelease {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw LanguageServerInstallError.releaseNotFound(repo)
        }
        var request = URLRequest(url: url)
        request.setValue("DiffCode", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LanguageServerInstallError.httpFailure(http.statusCode)
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    private static func downloadFile(from url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.setValue("DiffCode", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 180
        let (tempURL, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw LanguageServerInstallError.httpFailure(http.statusCode)
        }
        let persistent = FileManager.default.temporaryDirectory
            .appendingPathComponent("diffcode-lsp-download-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: tempURL, to: persistent)
        return persistent
    }

    private static func decompressGzip(from source: URL, to destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                fm.createFile(atPath: destination.path, contents: nil)
                guard let outHandle = try? FileHandle(forWritingTo: destination) else {
                    continuation.resume(throwing: LanguageServerInstallError.commandFailed(
                        L("Could not write extracted binary", "无法写入解压后的文件")
                    ))
                    return
                }
                defer { try? outHandle.close() }
                let errPipe = Pipe()
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
                process.arguments = ["-c", source.path]
                process.standardOutput = outHandle
                process.standardError = errPipe
                do {
                    try process.run()
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        continuation.resume(returning: ())
                    } else {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: LanguageServerInstallError.commandFailed(
                            errText.isEmpty ? L("gunzip failed", "解压失败") : errText
                        ))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runProcess(executable: URL, arguments: [String], environment: [String: String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let outPipe = Pipe()
                let errPipe = Pipe()
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                process.environment = environment
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = outPipe
                process.standardError = errPipe
                do {
                    try process.run()
                    // Drain pipes concurrently with waitUntilExit to avoid pipe buffer deadlocks.
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        continuation.resume(returning: ())
                    } else {
                        let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        let outText = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        let detail = !errText.isEmpty ? errText : (!outText.isEmpty ? outText : "\(executable.lastPathComponent) exited with code \(process.terminationStatus)")
                        let concise = detail.components(separatedBy: .newlines).suffix(4).joined(separator: "\n")
                        continuation.resume(throwing: LanguageServerInstallError.commandFailed(concise))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func findTool(_ name: String, in env: [String: String]) -> URL? {
        let fm = FileManager.default
        let extra = "/opt/homebrew/bin:/usr/local/bin:/usr/bin"
        let folders = ShellPath.merge(env["PATH"] ?? "", extra).split(separator: ":")
        for folder in folders {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private static func cleanVersion(_ tag: String) -> String {
        tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    private static func readNpmVersion(in staging: URL, packageName: String) -> String? {
        let pkgJSON = staging.appendingPathComponent("node_modules/\(packageName)/package.json")
        guard let data = try? Data(contentsOf: pkgJSON),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["version"] as? String else { return nil }
        return version
    }
}
