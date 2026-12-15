import Foundation

enum LanguageServerInstallMethod: Sendable, Equatable {
    case githubGzipBinary(repo: String, assetArm64: String, assetX64: String, binaryName: String)
    case githubTarGz(repo: String, assetSuffixArm64: String, assetSuffixX64: String, relativeBinaryPath: String)
    case npm(packages: [String], binaryName: String)
    case goInstall(packagePath: String, binaryName: String)
    case systemOnly(hintEn: String, hintZh: String)

    var isInstallable: Bool {
        if case .systemOnly = self { return false }
        return true
    }

    var systemHint: String? {
        guard case .systemOnly(let en, let zh) = self else { return nil }
        return L(en, zh)
    }

    var installSummary: String {
        switch self {
        case .githubGzipBinary, .githubTarGz:
            return L("Downloads prebuilt binary from GitHub Releases", "从 GitHub Releases 下载预编译二进制")
        case .npm(let packages, _):
            return L("Installs via npm (\(packages.joined(separator: ", ")))", "通过 npm 安装（\(packages.joined(separator: ", "))）")
        case .goInstall(let packagePath, _):
            return L("Installs via go install (\(packagePath))", "通过 go install 安装（\(packagePath)）")
        case .systemOnly(let en, let zh):
            return L(en, zh)
        }
    }
}

struct LanguageServerSpec: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let executableName: String
    let defaultArguments: [String]
    let homepage: URL
    let envOverride: String?
    let installMethod: LanguageServerInstallMethod
    /// Extra read-only fallback executable paths (tilde-expanded) checked during auto-detect.
    let extraSearchPaths: [String]

    init(
        id: String,
        name: String,
        executableName: String,
        defaultArguments: [String] = [],
        homepage: String,
        envOverride: String? = nil,
        installMethod: LanguageServerInstallMethod,
        extraSearchPaths: [String] = []
    ) {
        self.id = id
        self.name = name
        self.executableName = executableName
        self.defaultArguments = defaultArguments
        self.homepage = URL(string: homepage)!
        self.envOverride = envOverride
        self.installMethod = installMethod
        self.extraSearchPaths = extraSearchPaths
    }
}

struct LSPLanguageSpec: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let badge: String
    let accentHex: UInt32
    let extensions: [String]
    let defaultLanguageId: String
    let extensionLanguageIds: [String: String]
    let servers: [LanguageServerSpec]

    init(
        id: String,
        name: String,
        badge: String,
        accentHex: UInt32,
        extensions: [String],
        defaultLanguageId: String? = nil,
        extensionLanguageIds: [String: String] = [:],
        servers: [LanguageServerSpec]
    ) {
        self.id = id
        self.name = name
        self.badge = badge
        self.accentHex = accentHex
        self.extensions = extensions
        self.defaultLanguageId = defaultLanguageId ?? id
        self.extensionLanguageIds = extensionLanguageIds
        self.servers = servers
    }

    func lspLanguageId(forPath path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        return extensionLanguageIds[ext] ?? defaultLanguageId
    }

    var extensionsSummary: String {
        extensions.map { ".\($0)" }.joined(separator: ", ")
    }
}

struct LanguageServerOverride: Codable, Equatable, Sendable {
    var customPath: String = ""
    var customArguments: String = ""

    var isEmpty: Bool {
        customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && customArguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct LanguageServersConfig: Codable, Equatable, Sendable {
    static let automaticSelection = "auto"
    static let disabledSelection = "none"

    /// languageID -> "auto" | "none" | serverID
    var selections: [String: String] = [:]
    /// serverID -> custom path & startup arguments
    var overrides: [String: LanguageServerOverride] = [:]

    func selection(for languageID: String) -> String {
        let value = selections[languageID] ?? Self.automaticSelection
        return value.isEmpty ? Self.automaticSelection : value
    }

    mutating func setSelection(_ value: String, for languageID: String) {
        if value == Self.automaticSelection || value.isEmpty {
            selections.removeValue(forKey: languageID)
        } else {
            selections[languageID] = value
        }
    }

    func override(for serverID: String) -> LanguageServerOverride {
        overrides[serverID] ?? LanguageServerOverride()
    }

    mutating func setOverride(_ value: LanguageServerOverride, for serverID: String) {
        if value.isEmpty {
            overrides.removeValue(forKey: serverID)
        } else {
            overrides[serverID] = value
        }
    }
}

struct ResolvedLanguageServer: Sendable, Equatable {
    enum Source: String, Sendable, Equatable {
        case custom
        case environment
        case managed
        case detected
    }

    let spec: LanguageServerSpec
    let executable: URL
    let arguments: [String]
    let source: Source
    let version: String?
}

enum LanguageServerCatalog {
    static let languages: [LSPLanguageSpec] = [
        LSPLanguageSpec(
            id: "java",
            name: "Java",
            badge: "Jv",
            accentHex: 0xE76F51,
            extensions: ["java"],
            servers: [
                LanguageServerSpec(
                    id: "java-analyzer",
                    name: "java-analyzer",
                    executableName: "java-analyzer",
                    homepage: "https://github.com/l0ng-ai/java-analyzer",
                    envOverride: "DIFFCODE_JAVA_ANALYZER",
                    installMethod: .githubGzipBinary(
                        repo: "l0ng-ai/java-analyzer",
                        assetArm64: "java-analyzer-macos-aarch64.gz",
                        assetX64: "java-analyzer-macos-x86_64.gz",
                        binaryName: "java-analyzer"
                    ),
                    extraSearchPaths: [
                        "~/Library/Application Support/ai.l0ng.openidea/tools/java-analyzer/bin/java-analyzer"
                    ]
                ),
                LanguageServerSpec(
                    id: "jdtls",
                    name: "Eclipse JDT Language Server",
                    executableName: "jdtls",
                    homepage: "https://github.com/eclipse-jdtls/eclipse.jdt.ls",
                    installMethod: .systemOnly(
                        hintEn: "Install via Homebrew: brew install jdtls",
                        hintZh: "可通过 Homebrew 安装：brew install jdtls"
                    ),
                    extraSearchPaths: [
                        "~/Library/Application Support/ai.l0ng.openidea/tools/jdtls/bin/jdtls"
                    ]
                )
            ]
        ),
        LSPLanguageSpec(
            id: "typescript",
            name: "TypeScript / JavaScript",
            badge: "TS",
            accentHex: 0x3178C6,
            extensions: ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"],
            defaultLanguageId: "typescript",
            extensionLanguageIds: [
                "ts": "typescript", "mts": "typescript", "cts": "typescript",
                "tsx": "typescriptreact",
                "js": "javascript", "mjs": "javascript", "cjs": "javascript",
                "jsx": "javascriptreact"
            ],
            servers: [
                LanguageServerSpec(
                    id: "vtsls",
                    name: "vtsls",
                    executableName: "vtsls",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/yioneko/vtsls",
                    installMethod: .npm(packages: ["@vtsls/language-server"], binaryName: "vtsls")
                ),
                LanguageServerSpec(
                    id: "typescript-language-server",
                    name: "typescript-language-server",
                    executableName: "typescript-language-server",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/typescript-language-server/typescript-language-server",
                    installMethod: .npm(packages: ["typescript-language-server", "typescript"], binaryName: "typescript-language-server")
                )
            ]
        ),
        LSPLanguageSpec(
            id: "python",
            name: "Python",
            badge: "Py",
            accentHex: 0x3776AB,
            extensions: ["py", "pyi"],
            servers: [
                LanguageServerSpec(
                    id: "basedpyright",
                    name: "basedpyright",
                    executableName: "basedpyright-langserver",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/DetachHead/basedpyright",
                    installMethod: .npm(packages: ["basedpyright"], binaryName: "basedpyright-langserver")
                ),
                LanguageServerSpec(
                    id: "pyright",
                    name: "Pyright",
                    executableName: "pyright-langserver",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/microsoft/pyright",
                    installMethod: .npm(packages: ["pyright"], binaryName: "pyright-langserver")
                )
            ]
        ),
        LSPLanguageSpec(
            id: "go",
            name: "Go",
            badge: "Go",
            accentHex: 0x00ADD8,
            extensions: ["go"],
            servers: [
                LanguageServerSpec(
                    id: "gopls",
                    name: "gopls",
                    executableName: "gopls",
                    homepage: "https://pkg.go.dev/golang.org/x/tools/gopls",
                    installMethod: .goInstall(packagePath: "golang.org/x/tools/gopls@latest", binaryName: "gopls")
                )
            ]
        ),
        LSPLanguageSpec(
            id: "rust",
            name: "Rust",
            badge: "Rs",
            accentHex: 0xCE422B,
            extensions: ["rs"],
            servers: [
                LanguageServerSpec(
                    id: "rust-analyzer",
                    name: "rust-analyzer",
                    executableName: "rust-analyzer",
                    homepage: "https://rust-analyzer.github.io",
                    installMethod: .githubGzipBinary(
                        repo: "rust-lang/rust-analyzer",
                        assetArm64: "rust-analyzer-aarch64-apple-darwin.gz",
                        assetX64: "rust-analyzer-x86_64-apple-darwin.gz",
                        binaryName: "rust-analyzer"
                    )
                )
            ]
        ),
        LSPLanguageSpec(
            id: "swift",
            name: "Swift",
            badge: "Sw",
            accentHex: 0xF05138,
            extensions: ["swift"],
            servers: [
                LanguageServerSpec(
                    id: "sourcekit-lsp",
                    name: "sourcekit-lsp",
                    executableName: "sourcekit-lsp",
                    homepage: "https://github.com/swiftlang/sourcekit-lsp",
                    installMethod: .systemOnly(
                        hintEn: "Included with Xcode and Command Line Tools (xcode-select --install)",
                        hintZh: "随 Xcode 和命令行工具自带（xcode-select --install）"
                    )
                )
            ]
        ),
        LSPLanguageSpec(
            id: "cpp",
            name: "C / C++",
            badge: "C++",
            accentHex: 0x659AD2,
            extensions: ["c", "h", "cc", "cpp", "cxx", "hh", "hpp", "hxx", "m", "mm"],
            defaultLanguageId: "cpp",
            extensionLanguageIds: [
                "c": "c", "h": "c",
                "m": "objective-c", "mm": "objective-cpp"
            ],
            servers: [
                LanguageServerSpec(
                    id: "clangd",
                    name: "clangd",
                    executableName: "clangd",
                    homepage: "https://clangd.llvm.org",
                    installMethod: .systemOnly(
                        hintEn: "Included with Xcode Command Line Tools, or install via brew install llvm",
                        hintZh: "随 Xcode 命令行工具自带，或通过 brew install llvm 安装"
                    ),
                    extraSearchPaths: [
                        "/opt/homebrew/opt/llvm/bin/clangd",
                        "/usr/local/opt/llvm/bin/clangd"
                    ]
                )
            ]
        ),
        LSPLanguageSpec(
            id: "vue",
            name: "Vue",
            badge: "Vu",
            accentHex: 0x42B883,
            extensions: ["vue"],
            servers: [
                LanguageServerSpec(
                    id: "vue-language-server",
                    name: "Vue Language Server",
                    executableName: "vue-language-server",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/vuejs/language-tools",
                    installMethod: .npm(packages: ["@vue/language-server"], binaryName: "vue-language-server")
                )
            ]
        ),
        LSPLanguageSpec(
            id: "html",
            name: "HTML",
            badge: "<>",
            accentHex: 0xE34F26,
            extensions: ["html", "htm"],
            servers: [
                LanguageServerSpec(
                    id: "vscode-html-language-server",
                    name: "vscode-html-language-server",
                    executableName: "vscode-html-language-server",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/hrsh7th/vscode-langservers-extracted",
                    installMethod: .npm(packages: ["vscode-langservers-extracted"], binaryName: "vscode-html-language-server")
                )
            ]
        ),
        LSPLanguageSpec(
            id: "css",
            name: "CSS / SCSS",
            badge: "#",
            accentHex: 0x264DE4,
            extensions: ["css", "scss", "less"],
            defaultLanguageId: "css",
            extensionLanguageIds: ["scss": "scss", "less": "less"],
            servers: [
                LanguageServerSpec(
                    id: "vscode-css-language-server",
                    name: "vscode-css-language-server",
                    executableName: "vscode-css-language-server",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/hrsh7th/vscode-langservers-extracted",
                    installMethod: .npm(packages: ["vscode-langservers-extracted"], binaryName: "vscode-css-language-server")
                )
            ]
        ),
        LSPLanguageSpec(
            id: "json",
            name: "JSON",
            badge: "{}",
            accentHex: 0xD4A017,
            extensions: ["json", "jsonc"],
            defaultLanguageId: "json",
            extensionLanguageIds: ["jsonc": "jsonc"],
            servers: [
                LanguageServerSpec(
                    id: "vscode-json-language-server",
                    name: "vscode-json-language-server",
                    executableName: "vscode-json-language-server",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/hrsh7th/vscode-langservers-extracted",
                    installMethod: .npm(packages: ["vscode-langservers-extracted"], binaryName: "vscode-json-language-server")
                )
            ]
        ),
        LSPLanguageSpec(
            id: "yaml",
            name: "YAML",
            badge: "Ym",
            accentHex: 0xCB171E,
            extensions: ["yaml", "yml"],
            servers: [
                LanguageServerSpec(
                    id: "yaml-language-server",
                    name: "yaml-language-server",
                    executableName: "yaml-language-server",
                    defaultArguments: ["--stdio"],
                    homepage: "https://github.com/redhat-developer/yaml-language-server",
                    installMethod: .npm(packages: ["yaml-language-server"], binaryName: "yaml-language-server")
                )
            ]
        )
    ]

    private static let languageByExtension: [String: LSPLanguageSpec] = {
        var map: [String: LSPLanguageSpec] = [:]
        for lang in languages {
            for ext in lang.extensions {
                map[ext.lowercased()] = lang
            }
        }
        return map
    }()

    private static let languageByID: [String: LSPLanguageSpec] = {
        Dictionary(uniqueKeysWithValues: languages.map { ($0.id, $0) })
    }()

    static func language(forPath path: String) -> LSPLanguageSpec? {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        return languageByExtension[ext]
    }

    static func language(id: String) -> LSPLanguageSpec? {
        languageByID[id]
    }

    static func server(id: String) -> LanguageServerSpec? {
        for lang in languages {
            if let match = lang.servers.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }
}

enum LanguageServerLocator {
    static var toolsRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("DiffCode/tools", isDirectory: true)
    }

    static func managedDirectory(for serverID: String, toolsRoot: URL = Self.toolsRoot) -> URL {
        toolsRoot.appendingPathComponent(serverID, isDirectory: true)
    }

    static func managedVersion(for serverID: String, toolsRoot: URL = Self.toolsRoot) -> String? {
        let file = managedDirectory(for: serverID, toolsRoot: toolsRoot).appendingPathComponent(".version")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func managedExecutable(for spec: LanguageServerSpec, toolsRoot: URL = Self.toolsRoot) -> URL? {
        let dir = managedDirectory(for: spec.id, toolsRoot: toolsRoot)
        let candidates: [URL]
        switch spec.installMethod {
        case .githubGzipBinary(_, _, _, let binaryName),
             .goInstall(_, let binaryName):
            candidates = [dir.appendingPathComponent("bin").appendingPathComponent(binaryName)]
        case .githubTarGz(_, _, _, let relativePath):
            candidates = [dir.appendingPathComponent(relativePath)]
        case .npm(_, let binaryName):
            candidates = [dir.appendingPathComponent("node_modules/.bin").appendingPathComponent(binaryName)]
        case .systemOnly:
            candidates = [dir.appendingPathComponent("bin").appendingPathComponent(spec.executableName)]
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func isManagedInstalled(_ spec: LanguageServerSpec, toolsRoot: URL = Self.toolsRoot) -> Bool {
        managedExecutable(for: spec, toolsRoot: toolsRoot) != nil
    }

    static func parseArguments(_ text: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false
        for ch in text {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }
            if ch == "\\", quote != "'" {
                escaping = true
                continue
            }
            if let q = quote {
                if ch == q { quote = nil }
                else { current.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    args.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { args.append(current) }
        return args
    }

    static func arguments(for spec: LanguageServerSpec, override: LanguageServerOverride) -> [String] {
        let trimmed = override.customArguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return parseArguments(trimmed)
        }
        return spec.defaultArguments
    }

    static func resolve(
        server spec: LanguageServerSpec,
        override: LanguageServerOverride = LanguageServerOverride(),
        environment: [String: String]? = nil,
        toolsRoot: URL = Self.toolsRoot
    ) -> ResolvedLanguageServer? {
        let fm = FileManager.default
        let args = arguments(for: spec, override: override)

        let custom = override.customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return ResolvedLanguageServer(
                    spec: spec,
                    executable: URL(fileURLWithPath: expanded),
                    arguments: args,
                    source: .custom,
                    version: nil
                )
            }
            return nil
        }

        let env = environment ?? AppEnvironment.toolEnvironment()
        if let envKey = spec.envOverride, let envPath = env[envKey], !envPath.isEmpty {
            let expanded = (envPath as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return ResolvedLanguageServer(
                    spec: spec,
                    executable: URL(fileURLWithPath: expanded),
                    arguments: args,
                    source: .environment,
                    version: nil
                )
            }
        }

        if let managed = managedExecutable(for: spec, toolsRoot: toolsRoot) {
            return ResolvedLanguageServer(
                spec: spec,
                executable: managed,
                arguments: args,
                source: .managed,
                version: managedVersion(for: spec.id, toolsRoot: toolsRoot)
            )
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraFolders = [
            "\(home)/.local/bin",
            "\(home)/go/bin",
            "\(home)/.cargo/bin",
            "\(home)/.local/share/nvim/mason/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin"
        ].joined(separator: ":")
        let folders = ShellPath.merge(env["PATH"] ?? "", extraFolders).split(separator: ":")
        for folder in folders {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent(spec.executableName)
            if fm.isExecutableFile(atPath: candidate.path) {
                return ResolvedLanguageServer(
                    spec: spec,
                    executable: candidate,
                    arguments: args,
                    source: .detected,
                    version: nil
                )
            }
        }

        for extra in spec.extraSearchPaths {
            let expanded = (extra as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return ResolvedLanguageServer(
                    spec: spec,
                    executable: URL(fileURLWithPath: expanded),
                    arguments: args,
                    source: .detected,
                    version: nil
                )
            }
        }

        return nil
    }

    static func isDisabled(language: LSPLanguageSpec, config: LanguageServersConfig) -> Bool {
        config.selection(for: language.id) == LanguageServersConfig.disabledSelection
    }

    static func resolve(
        language: LSPLanguageSpec,
        config: LanguageServersConfig,
        environment: [String: String]? = nil,
        toolsRoot: URL = Self.toolsRoot
    ) -> ResolvedLanguageServer? {
        let selection = config.selection(for: language.id)
        if selection == LanguageServersConfig.disabledSelection {
            return nil
        }
        if selection != LanguageServersConfig.automaticSelection,
           let specific = language.servers.first(where: { $0.id == selection }) {
            return resolve(
                server: specific,
                override: config.override(for: specific.id),
                environment: environment,
                toolsRoot: toolsRoot
            )
        }
        for spec in language.servers {
            if let resolved = resolve(
                server: spec,
                override: config.override(for: spec.id),
                environment: environment,
                toolsRoot: toolsRoot
            ) {
                return resolved
            }
        }
        return nil
    }
}
