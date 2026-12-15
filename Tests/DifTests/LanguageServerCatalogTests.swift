import XCTest
@testable import DifKit

final class LanguageServerCatalogTests: XCTestCase {
    func testCatalogCoversAllTwelveRequestedLanguagesAndExtensions() {
        XCTAssertEqual(12, LanguageServerCatalog.languages.count)
        let expectedIDs = ["java", "typescript", "python", "go", "rust", "swift", "cpp", "vue", "html", "css", "json", "yaml"]
        XCTAssertEqual(expectedIDs, LanguageServerCatalog.languages.map(\.id))

        XCTAssertEqual("java", LanguageServerCatalog.language(forPath: "src/Main.java")?.id)
        XCTAssertEqual("typescript", LanguageServerCatalog.language(forPath: "src/App.tsx")?.id)
        XCTAssertEqual("typescriptreact", LanguageServerCatalog.language(forPath: "src/App.tsx")?.lspLanguageId(forPath: "src/App.tsx"))
        XCTAssertEqual("javascriptreact", LanguageServerCatalog.language(forPath: "src/App.jsx")?.lspLanguageId(forPath: "src/App.jsx"))
        XCTAssertEqual("python", LanguageServerCatalog.language(forPath: "app/main.py")?.id)
        XCTAssertEqual("go", LanguageServerCatalog.language(forPath: "cmd/server.go")?.id)
        XCTAssertEqual("rust", LanguageServerCatalog.language(forPath: "src/lib.rs")?.id)
        XCTAssertEqual("swift", LanguageServerCatalog.language(forPath: "Sources/App.swift")?.id)
        XCTAssertEqual("cpp", LanguageServerCatalog.language(forPath: "src/engine.cpp")?.id)
        XCTAssertEqual("c", LanguageServerCatalog.language(forPath: "include/api.h")?.lspLanguageId(forPath: "include/api.h"))
        XCTAssertEqual("vue", LanguageServerCatalog.language(forPath: "src/Home.vue")?.id)
        XCTAssertEqual("html", LanguageServerCatalog.language(forPath: "index.html")?.id)
        XCTAssertEqual("css", LanguageServerCatalog.language(forPath: "styles/app.scss")?.id)
        XCTAssertEqual("scss", LanguageServerCatalog.language(forPath: "styles/app.scss")?.lspLanguageId(forPath: "styles/app.scss"))
        XCTAssertEqual("json", LanguageServerCatalog.language(forPath: "package.json")?.id)
        XCTAssertEqual("yaml", LanguageServerCatalog.language(forPath: "config.yml")?.id)
        XCTAssertNil(LanguageServerCatalog.language(forPath: "README.md"))
    }

    func testParseArgumentsHandlesQuotesAndSpaces() {
        XCTAssertEqual(["--stdio"], LanguageServerLocator.parseArguments("  --stdio  "))
        XCTAssertEqual(["--log-file", "/tmp/my log.txt", "--stdio"],
                       LanguageServerLocator.parseArguments("--log-file \"/tmp/my log.txt\" --stdio"))
        XCTAssertEqual(["--arg", "a b"], LanguageServerLocator.parseArguments("--arg 'a b'"))
        XCTAssertEqual([], LanguageServerLocator.parseArguments("   "))
    }

    func testLocatorRespectsCustomPathManagedInstallAndDisabledChoice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-lsp-locator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let toolsRoot = root.appendingPathComponent("tools", isDirectory: true)
        let managedBin = toolsRoot.appendingPathComponent("gopls/bin/gopls")
        try FileManager.default.createDirectory(at: managedBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: managedBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: managedBin.path)
        try "0.18.0".write(to: toolsRoot.appendingPathComponent("gopls/.version"), atomically: true, encoding: .utf8)

        let customBin = root.appendingPathComponent("custom-gopls")
        try "#!/bin/sh\n".write(to: customBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customBin.path)

        let goLang = try XCTUnwrap(LanguageServerCatalog.language(id: "go"))
        var config = LanguageServersConfig()

        // 1. Managed binary found in automatic mode
        let managed = try XCTUnwrap(LanguageServerLocator.resolve(language: goLang, config: config, environment: ["PATH": ""], toolsRoot: toolsRoot))
        XCTAssertEqual(.managed, managed.source)
        XCTAssertEqual("0.18.0", managed.version)
        XCTAssertEqual(managedBin.path, managed.executable.path)

        // 2. Custom path + custom arguments override managed binary
        config.setOverride(.init(customPath: customBin.path, customArguments: "-remote=auto"), for: "gopls")
        let custom = try XCTUnwrap(LanguageServerLocator.resolve(language: goLang, config: config, environment: ["PATH": ""], toolsRoot: toolsRoot))
        XCTAssertEqual(.custom, custom.source)
        XCTAssertEqual(customBin.path, custom.executable.path)
        XCTAssertEqual(["-remote=auto"], custom.arguments)

        // 3. Disabled selection returns nil
        config.setSelection(LanguageServersConfig.disabledSelection, for: "go")
        XCTAssertTrue(LanguageServerLocator.isDisabled(language: goLang, config: config))
        XCTAssertNil(LanguageServerLocator.resolve(language: goLang, config: config, environment: ["PATH": ""], toolsRoot: toolsRoot))

        // 4. Uninstall removes managed directory cleanly
        try LanguageServerInstaller.uninstall(goLang.servers[0], toolsRoot: toolsRoot)
        XCTAssertFalse(LanguageServerLocator.isManagedInstalled(goLang.servers[0], toolsRoot: toolsRoot))
    }

    @MainActor
    func testSettingsPersistsLanguageServersConfig() throws {
        let suite = "dif-lsp-settings-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))

        let first = Settings(defaults: defaults)
        first.languageServers.setSelection("pyright", for: "python")
        first.languageServers.setSelection(LanguageServersConfig.disabledSelection, for: "yaml")
        first.languageServers.setOverride(.init(customPath: "/usr/local/bin/pyright-langserver", customArguments: "--stdio --verbose"), for: "pyright")
        first.save()

        let reloaded = Settings(defaults: defaults)
        XCTAssertEqual("pyright", reloaded.languageServers.selection(for: "python"))
        XCTAssertEqual(LanguageServersConfig.disabledSelection, reloaded.languageServers.selection(for: "yaml"))
        XCTAssertEqual("/usr/local/bin/pyright-langserver", reloaded.languageServers.override(for: "pyright").customPath)
        XCTAssertEqual("--stdio --verbose", reloaded.languageServers.override(for: "pyright").customArguments)
    }

    @MainActor
    func testGenericLanguageServiceResolvesNonJavaFileAndHandlesUTF8Encoding() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-generic-lsp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("utils.ts")
        let targetText = "export function greet() { return '你好'; }\n"
        try targetText.write(to: target, atomically: true, encoding: .utf8)

        let caller = root.appendingPathComponent("App.vue")
        let callerText = "// 你好\nimport { greet } from './utils'\n"
        try callerText.write(to: caller, atomically: true, encoding: .utf8)

        let script = root.appendingPathComponent("mock-lsp.py")
        let scriptSource = #"""
        #!/usr/bin/env python3
        import sys, json

        def send(obj):
            body = json.dumps(obj, ensure_ascii=False).encode('utf-8')
            sys.stdout.buffer.write(f'Content-Length: {len(body)}\r\n\r\n'.encode('ascii') + body)
            sys.stdout.buffer.flush()

        def read():
            length = 0
            while True:
                line = sys.stdin.buffer.readline()
                if not line:
                    sys.exit(0)
                if line == b'\r\n':
                    break
                if line.lower().startswith(b'content-length:'):
                    length = int(line.split(b':')[1].strip())
            return json.loads(sys.stdin.buffer.read(length))

        target_uri = sys.argv[1]
        while True:
            msg = read()
            method = msg.get('method')
            if method == 'initialize':
                send({'jsonrpc': '2.0', 'id': msg['id'], 'result': {
                    'capabilities': {'positionEncoding': 'utf-8', 'definitionProvider': True}
                }})
            elif method == 'textDocument/definition':
                send({'jsonrpc': '2.0', 'id': msg['id'], 'result': [{
                    'uri': target_uri,
                    'range': {'start': {'line': 0, 'character': 16}, 'end': {'line': 0, 'character': 21}}
                }]})
        """#
        try scriptSource.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let service = LanguageService()
        defer { service.stop() }
        let launch = LanguageService.ServerLaunch(
            serverID: "vue-language-server",
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-u", script.path, target.absoluteString]
        )
        let locations = try await service.definitions(
            in: root,
            launch: launch,
            document: .init(url: caller, text: callerText, languageId: "vue", position: .init(row: 1, column: 10))
        )
        XCTAssertEqual(1, locations.count)
        XCTAssertEqual(target.resolvingSymlinksInPath(), locations[0].url.resolvingSymlinksInPath())
        XCTAssertEqual(0, locations[0].position.row)
        XCTAssertEqual(16, locations[0].position.column)
        XCTAssertTrue(service.isWarm(in: root, serverID: "vue-language-server"))
        service.stop(serverID: "vue-language-server")
        XCTAssertFalse(service.isWarm(in: root, serverID: "vue-language-server"))
    }
}
