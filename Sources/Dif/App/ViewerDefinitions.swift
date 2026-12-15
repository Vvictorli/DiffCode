import AppKit

@MainActor
final class DefinitionNavigation {
    enum Kind {
        case definition
        case implementation
        case reference
    }

    struct Visit {
        var location: DefinitionLocation
        var workspace: URL
        var kind: Kind = .definition
    }
    var service = LanguageService()
    var task: Task<Void, Never>?
    var generation = 0
    var pending: (location: DefinitionLocation, kind: Kind)?
    var external: (file: URL, workspace: URL)?
    var history: [Visit] = []
    var onNavigate: ((Visit) -> Void)?
    var onChoose: (([DefinitionLocation], Kind, URL, String, CGRect, @escaping (DefinitionLocation) -> Void) -> Void)?
    var markerTask: Task<Void, Never>?
    static let historyLimit = 100

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    static func relativePath(_ file: URL, in root: URL) -> String? {
        let prefix = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let path = file.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }
}

extension ViewerModel {
    var currentLanguage: LSPLanguageSpec? {
        guard let request else { return nil }
        return LanguageServerCatalog.language(forPath: request.path)
    }

    var canRunCodeNavigation: Bool {
        guard let request, let language = LanguageServerCatalog.language(forPath: request.path),
              !LanguageServerLocator.isDisabled(language: language, config: settings?.languageServers ?? LanguageServersConfig()),
              !request.root.isSSH, AppEnvironment.canOpenEditors else { return false }
        return request.source == .file || isWorkingTree(request.source)
    }

    var canRunJavaNavigation: Bool { canRunCodeNavigation }

    func goToDefinition(side: Side, position: TextPosition) {
        runCodeNavigation(side: side, position: position, kind: .definition, anchor: nil)
    }

    func goToImplementation(side: Side, position: TextPosition, anchor: CGRect? = nil) {
        runCodeNavigation(side: side, position: position, kind: .implementation, anchor: anchor)
    }

    func findReferences(side: Side, position: TextPosition) {
        runCodeNavigation(side: side, position: position, kind: .reference, anchor: nil)
    }

    func refreshImplementationMarkers(_ doc: DiffDocument) {
        let state = definitionNavigation
        state.markerTask?.cancel()
        state.markerTask = nil
        guard canRunCodeNavigation, let request, let language = currentLanguage, case .text = doc.content else {
            container?.canvas.implementationMarkers = [:]
            return
        }
        guard language.id == "java" else {
            container?.canvas.implementationMarkers = [:]
            return
        }
        // 1. Instant local scan: zero latency for Java interfaces, abstract classes, and interface/abstract methods.
        let quick = JavaSymbolScanner.implementationMarkers(in: doc.right.lines)
        container?.canvas.implementationMarkers = quick

        // 2. If the Java language server is already warm for this workspace, refine with exact LSP code lenses.
        let file = request.root.appendingPathComponent(request.path)
        let root = state.external?.workspace ?? request.root
        guard let resolved = LanguageServerLocator.resolve(language: language, config: settings?.languageServers ?? LanguageServersConfig()),
              state.service.isWarm(in: root, serverID: resolved.spec.id) else { return }
        let launch = LanguageService.ServerLaunch(
            serverID: resolved.spec.id,
            executable: resolved.executable,
            arguments: resolved.arguments
        )
        let text = doc.right.lines.joined(separator: "\n")
        let languageId = language.lspLanguageId(forPath: request.path)
        state.markerTask = Task { @MainActor [weak self] in
            guard let lenses = try? await state.service.implementationCodeLenses(in: root, launch: launch, url: file, languageId: languageId, text: text),
                  let self, !Task.isCancelled, self.request == request, self.document === doc else { return }
            var merged = quick
            for (line, col) in lenses { merged[line] = col }
            self.container?.canvas.implementationMarkers = merged
        }
    }

    func goToImplementationAtSelection() {
        guard let target = container?.canvas.currentDefinitionTarget() else {
            onToast?(L("Place the cursor on a symbol first", "请先将光标放在符号上"))
            return
        }
        goToImplementation(side: target.side, position: target.position)
    }

    func findReferencesAtSelection() {
        guard let target = container?.canvas.currentDefinitionTarget() else {
            onToast?(L("Place the cursor on a symbol first", "请先将光标放在符号上"))
            return
        }
        findReferences(side: target.side, position: target.position)
    }

    private func runCodeNavigation(side: Side, position: TextPosition, kind: DefinitionNavigation.Kind, anchor: CGRect?) {
        guard let request, let language = LanguageServerCatalog.language(forPath: request.path) else { return }
        let lspConfig = settings?.languageServers ?? LanguageServersConfig()
        guard !LanguageServerLocator.isDisabled(language: language, config: lspConfig) else {
            onToast?(LanguageServerError.disabledLanguage(language.name).localizedDescription)
            return
        }
        guard !request.root.isSSH, AppEnvironment.canOpenEditors else {
            onToast?(L("Code navigation needs a local project in the direct-download edition",
                       "代码跳转需要在直接下载版中打开本地项目"))
            return
        }
        guard side == .right, request.source == .file || isWorkingTree(request.source) else {
            onToast?(L("Jump from the working-tree side · historical and staged code is not indexed",
                       "请在工作区一侧跳转 · 历史版本和暂存代码没有建立索引"))
            return
        }
        guard let doc = document, !isLoading, doc.right.lines.indices.contains(position.row),
              let canvas = container?.canvas else { return }
        guard let resolved = LanguageServerLocator.resolve(language: language, config: lspConfig) else {
            onToast?(LanguageServerError.unavailableLanguage(language.name).localizedDescription)
            return
        }
        symbolChooser = nil
        let state = definitionNavigation
        state.cancel()
        let generation = state.generation
        let edits = canvas.editCount
        let file = request.root.appendingPathComponent(request.path)
        let root = state.external?.workspace ?? request.root
        let origin = DefinitionNavigation.Visit(location: .init(url: file, position: .init(row: position.row, column: position.column)), workspace: root)
        let text = doc.right.lines.joined(separator: "\n")
        let queryDoc = LanguageService.Document(
            url: file,
            text: text,
            languageId: language.lspLanguageId(forPath: request.path),
            position: origin.location.position
        )
        let launch = LanguageService.ServerLaunch(
            serverID: resolved.spec.id,
            executable: resolved.executable,
            arguments: resolved.arguments
        )
        let symbolName = Self.identifierAt(line: doc.right.lines[position.row], column: position.column)
        let popupAnchor = anchor ?? canvas.anchorRect(forLine: position.row)
        switch kind {
        case .definition: onToast?(L("Looking up definition…", "正在查找定义…"))
        case .implementation: onToast?(L("Finding implementations…", "正在查找实现…"))
        case .reference: onToast?(L("Finding usages…", "正在查找引用…"))
        }
        state.task = Task { @MainActor [weak self] in
            do {
                let isCurrent: () -> Bool = { [weak self] in
                    self?.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) == true
                }
                switch kind {
                case .definition:
                    let locations = try await state.service.definitions(in: root, launch: launch, document: queryDoc)
                    guard let self, self.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) else { return }
                    // 光标已在定义处时（类似 IDEA），改为查找引用。
                    if !locations.isEmpty, locations.allSatisfy({ $0.contains(origin.location.position, in: origin.location.url) }) {
                        self.onToast?(L("Finding usages…", "正在查找引用…"))
                        let references = try await state.service.references(in: root, launch: launch, document: queryDoc, includeDeclaration: false)
                        guard self.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) else { return }
                        let filtered = references.filter { !$0.contains(origin.location.position, in: origin.location.url) }
                        self.chooseTarget(filtered, kind: .reference, symbolName: symbolName, anchor: popupAnchor, origin: origin, isCurrent: isCurrent)
                    } else {
                        self.chooseTarget(locations, kind: .definition, symbolName: symbolName, anchor: popupAnchor, origin: origin, isCurrent: isCurrent)
                    }
                case .implementation:
                    let implementations = try await state.service.implementations(in: root, launch: launch, document: queryDoc)
                    guard let self, self.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) else { return }
                    let filtered = implementations.filter { !$0.contains(origin.location.position, in: origin.location.url) }
                    self.chooseTarget(filtered, kind: .implementation, symbolName: symbolName, anchor: popupAnchor, origin: origin, isCurrent: isCurrent)
                case .reference:
                    let references = try await state.service.references(in: root, launch: launch, document: queryDoc, includeDeclaration: false)
                    guard let self, self.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) else { return }
                    let filtered = references.filter { !$0.contains(origin.location.position, in: origin.location.url) }
                    self.chooseTarget(filtered, kind: .reference, symbolName: symbolName, anchor: popupAnchor, origin: origin, isCurrent: isCurrent)
                }
            } catch is CancellationError { return }
            catch {
                guard let self, self.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) else { return }
                self.onToast?(error.localizedDescription)
            }
            if state.generation == generation { state.task = nil }
        }
    }

    private static func identifierAt(line: String, column: Int) -> String {
        let ns = line as NSString
        guard ns.length > 0 else { return "" }
        func isIdent(_ c: unichar) -> Bool {
            c == 95 || c == 36 || UnicodeScalar(c).map({ CharacterSet.alphanumerics.contains($0) }) == true
        }
        var pivot = min(max(0, column), ns.length - 1)
        if !isIdent(ns.character(at: pivot)), pivot > 0, isIdent(ns.character(at: pivot - 1)) { pivot -= 1 }
        guard isIdent(ns.character(at: pivot)) else { return "" }
        var start = pivot, end = pivot + 1
        while start > 0, isIdent(ns.character(at: start - 1)) { start -= 1 }
        while end < ns.length, isIdent(ns.character(at: end)) { end += 1 }
        return ns.substring(with: NSRange(location: start, length: end - start))
    }

    private func isWorkingTree(_ source: DiffRequest.Source) -> Bool {
        if case .worktree = source { return true }
        return false
    }

    private func definitionIsCurrent(_ origin: DiffRequest, document: DiffDocument, edits: Int, generation: Int) -> Bool {
        !Task.isCancelled && request == origin && self.document === document && !isLoading
            && container?.canvas.editCount == edits && definitionNavigation.generation == generation
    }

    private func chooseTarget(_ locations: [DefinitionLocation], kind: DefinitionNavigation.Kind,
                              symbolName: String, anchor: CGRect,
                              origin: DefinitionNavigation.Visit, isCurrent: @escaping () -> Bool) {
        var unique: [DefinitionLocation] = []
        for location in locations {
            let duplicate = unique.contains {
                $0.url.resolvingSymlinksInPath().standardizedFileURL == location.url.resolvingSymlinksInPath().standardizedFileURL
                    && $0.position == location.position
            }
            if !duplicate { unique.append(location) }
        }
        guard !unique.isEmpty else {
            switch kind {
            case .definition: onToast?(L("No definition found", "没有找到定义"))
            case .implementation: onToast?(L("No implementations found", "没有找到实现"))
            case .reference: onToast?(L("No usages found", "没有找到引用"))
            }
            return
        }
        let choose: (DefinitionLocation) -> Void = { [weak self] location in
            guard let self, isCurrent() else { return }
            guard location.url.isFileURL else {
                switch kind {
                case .definition: self.onToast?(L("This definition is not a local source file", "这个定义不是本地源文件"))
                case .implementation: self.onToast?(L("This implementation is not a local source file", "该实现不是本地源文件"))
                case .reference: self.onToast?(L("This usage is not in a local source file", "该引用不在本地源文件中"))
                }
                return
            }
            self.definitionNavigation.history.append(origin)
            if self.definitionNavigation.history.count > DefinitionNavigation.historyLimit { self.definitionNavigation.history.removeFirst() }
            self.navigateToDefinition(.init(location: location, workspace: origin.workspace, kind: kind))
        }
        if unique.count == 1 {
            choose(unique[0])
        } else if let onChoose = definitionNavigation.onChoose {
            onChoose(unique, kind, origin.workspace, symbolName, anchor, choose)
        } else {
            let items = unique.map { loc -> SymbolChooserItem in
                let rel = DefinitionNavigation.relativePath(loc.url, in: origin.workspace) ?? loc.url.path
                let stem = (loc.url.lastPathComponent as NSString).deletingPathExtension
                return SymbolChooserItem(
                    id: "\(loc.url.path):\(loc.position.row):\(loc.position.column)",
                    location: loc,
                    symbolName: stem,
                    displayPath: rel,
                    lineNumber: loc.position.row + 1
                )
            }
            symbolChooser = SymbolChooserState(kind: kind, symbolName: symbolName, items: items, anchor: anchor, onSelect: choose)
        }
    }

    func navigateToDefinition(_ visit: DefinitionNavigation.Visit) {
        guard visit.location.url.isFileURL, FileManager.default.fileExists(atPath: visit.location.url.path) else {
            switch visit.kind {
            case .definition: onToast?(L("Definition source file is missing", "定义所在的源文件不存在"))
            case .implementation: onToast?(L("Implementation source file is missing", "实现所在的源文件不存在"))
            case .reference: onToast?(L("Usage source file is missing", "引用所在的源文件不存在"))
            }
            return
        }
        let state = definitionNavigation
        state.pending = (visit.location, visit.kind)
        let relative = DefinitionNavigation.relativePath(visit.location.url, in: visit.workspace)
        state.external = relative == nil ? (visit.location.url, visit.workspace) : nil
        if let navigate = state.onNavigate { navigate(visit) }
        else {
            let root = relative == nil ? visit.location.url.deletingLastPathComponent() : visit.workspace
            open(DiffRequest(root: root, path: relative ?? visit.location.url.lastPathComponent, source: .file), line: visit.location.position.row + 1)
        }
        finishDefinitionNavigation()
    }

    func goBackFromDefinition() {
        definitionNavigation.cancel()
        guard let visit = definitionNavigation.history.popLast() else { return }
        navigateToDefinition(visit)
    }

    /// 切换文件后，旧请求即使晚到也不能抢走用户正在看的文件。
    func definitionWillLoad(_ request: DiffRequest) {
        symbolChooser = nil
        let state = definitionNavigation
        state.cancel()
        state.markerTask?.cancel()
        state.markerTask = nil
        let file = request.root.appendingPathComponent(request.path).resolvingSymlinksInPath()
        if state.external?.file.resolvingSymlinksInPath() != file { state.external = nil }
        if state.pending?.location.url.resolvingSymlinksInPath() != file { state.pending = nil }
        let root = state.external?.workspace ?? request.root
        if let previous = state.service.workspace, previous != root.standardizedFileURL {
            state.service.stopSessions(outside: root)
            state.history.removeAll()
        }
    }

    func finishDefinitionNavigation() {
        let state = definitionNavigation
        guard !isLoading, let pending = state.pending, let request, let doc = document, case .text = doc.content,
              request.root.appendingPathComponent(request.path).resolvingSymlinksInPath() == pending.location.url.resolvingSymlinksInPath(),
              doc.right.lines.indices.contains(pending.location.position.row), let container else { return }
        state.pending = nil
        let line = pending.location.position.row
        let column = min(pending.location.position.column, doc.right.lines[line].utf16.count)
        let canvas = container.canvas
        canvas.unfold(line: line, side: .right)
        let position = canvas.rowPosition(TextPosition(row: line, column: column))
        canvas.selection = TextSelection(pane: .right, anchor: position, head: position)
        canvas.focusLine = (.right, line)
        container.scroll(toRow: canvas.row(forLine: line, side: .right), fraction: 0.35, animated: false)
        detachedFromFocus = true
        focusCanvas()
        let back = settings.shortcuts["nav.definitionBack"] ?? "⌥⌘←"
        switch pending.kind {
        case .definition:
            onToast?(back.isEmpty ? L("Definition opened", "已跳转到定义") : L("Definition · \(back) to go back", "已跳转到定义 · \(back) 返回"))
        case .implementation:
            onToast?(back.isEmpty ? L("Implementation opened", "已跳转到实现") : L("Implementation · \(back) to go back", "已跳转到实现 · \(back) 返回"))
        case .reference:
            onToast?(back.isEmpty ? L("Usage opened", "已跳转到引用") : L("Usage · \(back) to go back", "已跳转到引用 · \(back) 返回"))
        }
    }
}
