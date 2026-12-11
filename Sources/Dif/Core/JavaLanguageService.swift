import Foundation

/// 每个查看器只按需保留一个项目的语言服务，不在浏览仓库时预先导入。
@MainActor
final class JavaLanguageService {
    struct Document {
        var url: URL
        var text: String
        var position: DefinitionLocation.Position
    }
    private let executable: URL?
    private var connection: LSPConnection?
    private var initializing: Task<Void, Error>?
    private var opened: (url: URL, text: String, version: Int)?
    private var waitsForImport = false
    var workspace: URL? { connection?.root }

    init(executable: URL? = nil) { self.executable = executable }

    func stop() {
        initializing?.cancel()
        initializing = nil
        connection?.stop()
        connection = nil
        opened = nil
        waitsForImport = false
    }

    func definitions(in root: URL, document: Document) async throws -> [DefinitionLocation] {
        let server = try await prepare(in: root, document: document)
        let data = try await server.request("textDocument/definition", parameters: [
            "textDocument": ["uri": document.url.absoluteString],
            "position": ["line": document.position.row, "character": document.position.column]
        ])
        return try DefinitionLocation.decodeResponse(data)
    }

    func implementations(in root: URL, document: Document) async throws -> [DefinitionLocation] {
        let server = try await prepare(in: root, document: document)
        let data = try await server.request("textDocument/implementation", parameters: [
            "textDocument": ["uri": document.url.absoluteString],
            "position": ["line": document.position.row, "character": document.position.column]
        ])
        return try DefinitionLocation.decodeResponse(data)
    }

    func references(in root: URL, document: Document, includeDeclaration: Bool = false) async throws -> [DefinitionLocation] {
        let server = try await prepare(in: root, document: document)
        let data = try await server.request("textDocument/references", parameters: [
            "textDocument": ["uri": document.url.absoluteString],
            "position": ["line": document.position.row, "character": document.position.column],
            "context": ["includeDeclaration": includeDeclaration]
        ])
        return try DefinitionLocation.decodeResponse(data)
    }

    /// Queries `textDocument/codeLens` (when the language server is already warm) to obtain exact
    /// `[0-based line: UTF-16 start column]` positions for symbols with implementations.
    func implementationCodeLenses(in root: URL, url: URL, text: String) async throws -> [Int: Int] {
        let doc = Document(url: url, text: text, position: .init(row: 0, column: 0))
        let server = try await prepare(in: root, document: doc)
        let data = try await server.request("textDocument/codeLens", parameters: [
            "textDocument": ["uri": url.absoluteString]
        ])
        let response = try DefinitionLocation.response(data)
        guard let list = response["result"] as? [[String: Any]] else { return [:] }
        var out: [Int: Int] = [:]
        for item in list {
            guard let extra = item["data"] as? [String: Any],
                  extra["implementations"] as? Bool == true,
                  let range = item["range"] as? [String: Any],
                  let start = range["start"] as? [String: Any],
                  let line = start["line"] as? Int,
                  let col = start["character"] as? Int,
                  line >= 0, col >= 0 else { continue }
            if out[line] == nil { out[line] = col }
        }
        return out
    }

    private func prepare(in root: URL, document: Document) async throws -> LSPConnection {
        let server = try start(in: root)
        try await initializing?.value
        try Task.checkCancellation()
        guard connection === server, server.isRunning else { throw LanguageServerError.stopped }
        synchronize(document, with: server)
        if waitsForImport {
            // initialize 只建立连接；首次定义/引用查询必须等工程模型导入完成。
            let imported = try await server.request("java-analyzer/projectClasspath", parameters: ["uri": document.url.absoluteString])
            _ = try DefinitionLocation.response(imported)
            try Task.checkCancellation()
        }
        return server
    }

    private func start(in root: URL) throws -> LSPConnection {
        if let connection, connection.root == root, connection.isRunning { return connection }
        stop()
        let executable = try self.executable ?? Self.findExecutable()
        let server = try LSPConnection(executable: executable, root: root)
        connection = server
        initializing = Task { @MainActor [weak self] in
            do {
                let data = try await server.request("initialize", parameters: Self.initializeParameters(root))
                let result = try DefinitionLocation.response(data)["result"] as? [String: Any]
                guard let capabilities = result?["capabilities"] as? [String: Any] else {
                    throw LanguageServerError.protocolError
                }
                let encoding = capabilities["positionEncoding"] as? String ?? "utf-16"
                guard encoding == "utf-16" else { throw LanguageServerError.protocolError }
                let experimental = capabilities["experimental"] as? [String: Any]
                if self?.connection === server {
                    self?.waitsForImport = experimental?["java-analyzer/projectClasspath"] as? Bool == true
                }
                server.notify("initialized", parameters: [:])
            } catch { server.stop(); throw error }
        }
        return server
    }

    private func synchronize(_ document: Document, with server: LSPConnection) {
        if let opened, opened.url != document.url {
            server.notify("textDocument/didClose", parameters: ["textDocument": ["uri": opened.url.absoluteString]])
            self.opened = nil
        }
        if let opened {
            guard opened.text != document.text else { return }
            let version = opened.version + 1
            server.notify("textDocument/didChange", parameters: [
                "textDocument": ["uri": document.url.absoluteString, "version": version],
                "contentChanges": [["text": document.text]]
            ])
            self.opened = (document.url, document.text, version)
        } else {
            server.notify("textDocument/didOpen", parameters: ["textDocument": [
                "uri": document.url.absoluteString, "languageId": "java", "version": 1, "text": document.text
            ]])
            opened = (document.url, document.text, 1)
        }
    }

    private static func initializeParameters(_ root: URL) -> [String: Any] {
        [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "clientInfo": ["name": "DiffCode"], "rootUri": root.absoluteString,
            "workspaceFolders": [["uri": root.absoluteString, "name": root.lastPathComponent]],
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "textDocument": [
                    "definition": ["linkSupport": true],
                    "implementation": ["linkSupport": true],
                    "references": [:]
                ],
                "workspace": ["configuration": true, "workspaceFolders": true]
            ]
        ]
    }

    private static func findExecutable() throws -> URL {
        let env = AppEnvironment.toolEnvironment()
        if let path = env["DIFFCODE_JAVA_ANALYZER"], !path.isEmpty {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard FileManager.default.isExecutableFile(atPath: url.path) else { throw LanguageServerError.unavailable }
            return url
        }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/java-analyzer")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        let folders = ShellPath.merge(env["PATH"] ?? "", local).split(separator: ":")
        for folder in folders {
            let url = URL(fileURLWithPath: String(folder)).appendingPathComponent("java-analyzer")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        throw LanguageServerError.unavailable
    }
}
