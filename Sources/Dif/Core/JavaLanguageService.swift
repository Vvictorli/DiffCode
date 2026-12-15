import Foundation

/// Backward-compatible Java wrapper around `LanguageService` (used by Java integration tests).
@MainActor
final class JavaLanguageService {
    struct Document {
        var url: URL
        var text: String
        var position: DefinitionLocation.Position
    }

    private let executable: URL?
    private let service = LanguageService()
    var workspace: URL? { service.workspace }

    init(executable: URL? = nil) { self.executable = executable }

    func stop() { service.stop() }

    func definitions(in root: URL, document: Document) async throws -> [DefinitionLocation] {
        try await service.definitions(in: root, launch: try resolveLaunch(), document: toGeneric(document))
    }

    func implementations(in root: URL, document: Document) async throws -> [DefinitionLocation] {
        try await service.implementations(in: root, launch: try resolveLaunch(), document: toGeneric(document))
    }

    func references(in root: URL, document: Document, includeDeclaration: Bool = false) async throws -> [DefinitionLocation] {
        try await service.references(in: root, launch: try resolveLaunch(), document: toGeneric(document), includeDeclaration: includeDeclaration)
    }

    func implementationCodeLenses(in root: URL, url: URL, text: String) async throws -> [Int: Int] {
        try await service.implementationCodeLenses(in: root, launch: try resolveLaunch(), url: url, languageId: "java", text: text)
    }

    private func toGeneric(_ document: Document) -> LanguageService.Document {
        LanguageService.Document(url: document.url, text: document.text, languageId: "java", position: document.position)
    }

    private func resolveLaunch() throws -> LanguageService.ServerLaunch {
        if let executable {
            return LanguageService.ServerLaunch(serverID: "java-analyzer", executable: executable, arguments: [])
        }
        guard let java = LanguageServerCatalog.language(id: "java"),
              let resolved = LanguageServerLocator.resolve(language: java, config: LanguageServersConfig()) else {
            throw LanguageServerError.unavailableLanguage("Java")
        }
        return LanguageService.ServerLaunch(
            serverID: resolved.spec.id,
            executable: resolved.executable,
            arguments: resolved.arguments
        )
    }
}
