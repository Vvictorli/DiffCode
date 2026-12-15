import Foundation

/// Multi-language LSP client pool. Each `(workspace, serverID)` starts lazily on first navigation
/// request and stays warm until the workspace changes, the user updates server settings, or the
/// viewer stops it.
@MainActor
final class LanguageService {
    struct Document: Sendable {
        var url: URL
        var text: String
        var languageId: String
        var position: DefinitionLocation.Position
    }

    struct ServerLaunch: Equatable, Sendable {
        var serverID: String
        var executable: URL
        var arguments: [String]
    }

    private struct SessionKey: Hashable {
        var root: URL
        var serverID: String
    }

    @MainActor
    private final class Session {
        let key: SessionKey
        let launch: ServerLaunch
        let connection: LSPConnection
        var initializing: Task<Void, Error>?
        var opened: (url: URL, text: String, languageId: String, version: Int)?
        var waitsForJavaImport = false
        var positionEncoding = "utf-16"
        var lastUsed: UInt64 = 0

        init(key: SessionKey, launch: ServerLaunch, connection: LSPConnection) {
            self.key = key
            self.launch = launch
            self.connection = connection
        }

        func stop() {
            initializing?.cancel()
            initializing = nil
            connection.stop()
            opened = nil
            waitsForJavaImport = false
        }
    }

    private static let maxSessions = 4
    private var sessions: [SessionKey: Session] = [:]
    private var tick: UInt64 = 0

    /// The workspace of the most recently used live session, if any.
    var workspace: URL? {
        sessions.values
            .filter { $0.connection.isRunning }
            .max(by: { $0.lastUsed < $1.lastUsed })?
            .key.root
    }

    func isWarm(in root: URL, serverID: String) -> Bool {
        let key = SessionKey(root: root.standardizedFileURL, serverID: serverID)
        return sessions[key]?.connection.isRunning == true
    }

    func stop() {
        for session in sessions.values { session.stop() }
        sessions.removeAll()
    }

    func stop(serverID: String) {
        let matching = sessions.keys.filter { $0.serverID == serverID }
        for key in matching {
            sessions.removeValue(forKey: key)?.stop()
        }
    }

    func stopSessions(outside root: URL) {
        let normalized = root.standardizedFileURL
        let stale = sessions.keys.filter { $0.root != normalized }
        for key in stale {
            sessions.removeValue(forKey: key)?.stop()
        }
    }

    func definitions(in root: URL, launch: ServerLaunch, document: Document) async throws -> [DefinitionLocation] {
        let session = try await prepare(in: root, launch: launch, document: document)
        let pos = encodedPosition(document.position, in: document.text, encoding: session.positionEncoding)
        let data = try await session.connection.request("textDocument/definition", parameters: [
            "textDocument": ["uri": document.url.absoluteString],
            "position": ["line": pos.row, "character": pos.column]
        ])
        return decodeLocations(try DefinitionLocation.decodeResponse(data), encoding: session.positionEncoding)
    }

    func implementations(in root: URL, launch: ServerLaunch, document: Document) async throws -> [DefinitionLocation] {
        let session = try await prepare(in: root, launch: launch, document: document)
        let pos = encodedPosition(document.position, in: document.text, encoding: session.positionEncoding)
        let data = try await session.connection.request("textDocument/implementation", parameters: [
            "textDocument": ["uri": document.url.absoluteString],
            "position": ["line": pos.row, "character": pos.column]
        ])
        return decodeLocations(try DefinitionLocation.decodeResponse(data), encoding: session.positionEncoding)
    }

    func references(in root: URL, launch: ServerLaunch, document: Document, includeDeclaration: Bool = false) async throws -> [DefinitionLocation] {
        let session = try await prepare(in: root, launch: launch, document: document)
        let pos = encodedPosition(document.position, in: document.text, encoding: session.positionEncoding)
        let data = try await session.connection.request("textDocument/references", parameters: [
            "textDocument": ["uri": document.url.absoluteString],
            "position": ["line": pos.row, "character": pos.column],
            "context": ["includeDeclaration": includeDeclaration]
        ])
        return decodeLocations(try DefinitionLocation.decodeResponse(data), encoding: session.positionEncoding)
    }

    /// Queries `textDocument/codeLens` (when the language server is already warm) to obtain exact
    /// `[0-based line: UTF-16 start column]` positions for symbols with implementations.
    func implementationCodeLenses(in root: URL, launch: ServerLaunch, url: URL, languageId: String, text: String) async throws -> [Int: Int] {
        let doc = Document(url: url, text: text, languageId: languageId, position: .init(row: 0, column: 0))
        let session = try await prepare(in: root, launch: launch, document: doc)
        let data = try await session.connection.request("textDocument/codeLens", parameters: [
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

    // MARK: - Session lifecycle

    private func prepare(in root: URL, launch: ServerLaunch, document: Document) async throws -> Session {
        let session = try start(in: root, launch: launch)
        try await session.initializing?.value
        try Task.checkCancellation()
        guard sessions[session.key] === session, session.connection.isRunning else {
            throw LanguageServerError.stopped
        }
        tick += 1
        session.lastUsed = tick
        synchronize(document, with: session)
        if session.waitsForJavaImport {
            let imported = try await session.connection.request(
                "java-analyzer/projectClasspath",
                parameters: ["uri": document.url.absoluteString]
            )
            _ = try DefinitionLocation.response(imported)
            try Task.checkCancellation()
        }
        return session
    }

    private func start(in root: URL, launch: ServerLaunch) throws -> Session {
        let normalizedRoot = root.standardizedFileURL
        let key = SessionKey(root: normalizedRoot, serverID: launch.serverID)
        if let existing = sessions[key], existing.connection.isRunning, existing.launch == launch {
            tick += 1
            existing.lastUsed = tick
            return existing
        }
        sessions.removeValue(forKey: key)?.stop()
        evictIfNeeded()

        let connection = try LSPConnection(executable: launch.executable, arguments: launch.arguments, root: normalizedRoot)
        let session = Session(key: key, launch: launch, connection: connection)
        tick += 1
        session.lastUsed = tick
        sessions[key] = session

        session.initializing = Task { @MainActor [weak self, weak session] in
            do {
                let data = try await connection.request("initialize", parameters: Self.initializeParameters(normalizedRoot))
                let result = try DefinitionLocation.response(data)["result"] as? [String: Any]
                guard let capabilities = result?["capabilities"] as? [String: Any] else {
                    throw LanguageServerError.protocolError
                }
                let encoding = capabilities["positionEncoding"] as? String ?? "utf-16"
                guard encoding == "utf-16" || encoding == "utf-8" else {
                    throw LanguageServerError.protocolError
                }
                let experimental = capabilities["experimental"] as? [String: Any]
                if let session, self?.sessions[key] === session {
                    session.positionEncoding = encoding
                    session.waitsForJavaImport = experimental?["java-analyzer/projectClasspath"] as? Bool == true
                }
                connection.notify("initialized", parameters: [:])
            } catch {
                connection.stop()
                if let session, self?.sessions[key] === session {
                    self?.sessions.removeValue(forKey: key)
                }
                throw error
            }
        }
        return session
    }

    private func evictIfNeeded() {
        while sessions.count >= Self.maxSessions {
            guard let oldest = sessions.values.min(by: { $0.lastUsed < $1.lastUsed }) else { break }
            sessions.removeValue(forKey: oldest.key)?.stop()
        }
    }

    private func synchronize(_ document: Document, with session: Session) {
        if let opened = session.opened, opened.url != document.url || opened.languageId != document.languageId {
            session.connection.notify("textDocument/didClose", parameters: [
                "textDocument": ["uri": opened.url.absoluteString]
            ])
            session.opened = nil
        }
        if let opened = session.opened {
            guard opened.text != document.text else { return }
            let version = opened.version + 1
            session.connection.notify("textDocument/didChange", parameters: [
                "textDocument": ["uri": document.url.absoluteString, "version": version],
                "contentChanges": [["text": document.text]]
            ])
            session.opened = (document.url, document.text, document.languageId, version)
        } else {
            session.connection.notify("textDocument/didOpen", parameters: ["textDocument": [
                "uri": document.url.absoluteString,
                "languageId": document.languageId,
                "version": 1,
                "text": document.text
            ]])
            session.opened = (document.url, document.text, document.languageId, 1)
        }
    }

    // MARK: - Position encoding conversion (UTF-16 <-> UTF-8)

    private func encodedPosition(_ position: DefinitionLocation.Position, in text: String, encoding: String) -> DefinitionLocation.Position {
        guard encoding == "utf-8" else { return position }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.indices.contains(position.row) else { return position }
        let line = String(lines[position.row])
        let utf16 = line.utf16
        let clamped = min(max(0, position.column), utf16.count)
        let idx = utf16.index(utf16.startIndex, offsetBy: clamped)
        let utf8Column = line.utf8.distance(from: line.utf8.startIndex, to: idx.samePosition(in: line.utf8) ?? line.utf8.endIndex)
        return DefinitionLocation.Position(row: position.row, column: utf8Column)
    }

    private func decodeLocations(_ locations: [DefinitionLocation], encoding: String) -> [DefinitionLocation] {
        guard encoding == "utf-8" else { return locations }
        var fileLineCache: [URL: [String]] = [:]
        return locations.map { loc in
            guard loc.url.isFileURL else { return loc }
            let lines: [String]
            if let cached = fileLineCache[loc.url] {
                lines = cached
            } else if let content = try? String(contentsOf: loc.url, encoding: .utf8) {
                lines = content.components(separatedBy: "\n")
                fileLineCache[loc.url] = lines
            } else {
                return loc
            }
            let start = utf8ToUTF16(loc.position, in: lines)
            let end = loc.end.map { utf8ToUTF16($0, in: lines) }
            return DefinitionLocation(url: loc.url, position: start, end: end)
        }
    }

    private func utf8ToUTF16(_ position: DefinitionLocation.Position, in lines: [String]) -> DefinitionLocation.Position {
        guard lines.indices.contains(position.row) else { return position }
        let line = lines[position.row]
        let utf8 = line.utf8
        let clamped = min(max(0, position.column), utf8.count)
        let idx = utf8.index(utf8.startIndex, offsetBy: clamped)
        let utf16Column = line.utf16.distance(from: line.utf16.startIndex, to: idx.samePosition(in: line.utf16) ?? line.utf16.endIndex)
        return DefinitionLocation.Position(row: position.row, column: utf16Column)
    }

    private static func initializeParameters(_ root: URL) -> [String: Any] {
        [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "clientInfo": ["name": "DiffCode"],
            "rootUri": root.absoluteString,
            "workspaceFolders": [["uri": root.absoluteString, "name": root.lastPathComponent]],
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "textDocument": [
                    "definition": ["linkSupport": true],
                    "implementation": ["linkSupport": true],
                    "references": [:],
                    "codeLens": [:]
                ],
                "workspace": ["configuration": true, "workspaceFolders": true]
            ]
        ]
    }
}
