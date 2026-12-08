import AppKit

@MainActor
final class DefinitionNavigation {
    struct Visit {
        var location: DefinitionLocation
        var workspace: URL
    }
    var service = JavaLanguageService()
    var task: Task<Void, Never>?
    var generation = 0
    var pending: DefinitionLocation?
    var external: (file: URL, workspace: URL)?
    var history: [Visit] = []
    var onNavigate: ((Visit) -> Void)?
    var onChoose: (([DefinitionLocation], @escaping (DefinitionLocation) -> Void) -> Void)?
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
    func goToDefinition(side: Side, position: TextPosition) {
        guard let request, (request.path as NSString).pathExtension.lowercased() == "java" else { return }
        guard !request.root.isSSH, AppEnvironment.canOpenEditors else {
            onToast?(L("Java navigation needs a local project in the direct-download edition",
                       "Java 跳转需要在直接下载版中打开本地项目"))
            return
        }
        guard side == .right, request.source == .file || isWorkingTree(request.source) else {
            onToast?(L("Jump from the working-tree side · historical and staged code is not indexed",
                       "请在工作区一侧跳转 · 历史版本和暂存代码没有建立索引"))
            return
        }
        guard let doc = document, !isLoading, doc.right.lines.indices.contains(position.row),
              let canvas = container?.canvas else { return }
        let state = definitionNavigation
        state.cancel()
        let generation = state.generation
        let edits = canvas.editCount
        let file = request.root.appendingPathComponent(request.path)
        let root = state.external?.workspace ?? request.root
        let origin = DefinitionNavigation.Visit(location: .init(url: file, position: .init(row: position.row, column: position.column)), workspace: root)
        let text = doc.right.lines.joined(separator: "\n")
        onToast?(L("Looking up definition…", "正在查找定义…"))
        state.task = Task { @MainActor [weak self] in
            do {
                let locations = try await state.service.definitions(in: root, document: .init(url: file, text: text, position: origin.location.position))
                guard let self, self.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) else { return }
                self.chooseDefinition(locations, origin: origin) { [weak self] in
                    self?.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) == true
                }
            } catch is CancellationError { return }
            catch {
                guard let self, self.definitionIsCurrent(request, document: doc, edits: edits, generation: generation) else { return }
                self.onToast?(error.localizedDescription)
            }
            if state.generation == generation { state.task = nil }
        }
    }

    private func isWorkingTree(_ source: DiffRequest.Source) -> Bool {
        if case .worktree = source { return true }
        return false
    }

    private func definitionIsCurrent(_ origin: DiffRequest, document: DiffDocument, edits: Int, generation: Int) -> Bool {
        !Task.isCancelled && request == origin && self.document === document && !isLoading
            && container?.canvas.editCount == edits && definitionNavigation.generation == generation
    }

    private func chooseDefinition(_ locations: [DefinitionLocation], origin: DefinitionNavigation.Visit, isCurrent: @escaping () -> Bool) {
        var unique: [DefinitionLocation] = []
        for location in locations where !unique.contains(location) { unique.append(location) }
        guard !unique.isEmpty else { onToast?(L("No definition found", "没有找到定义")); return }
        let choose: (DefinitionLocation) -> Void = { [weak self] location in
            guard let self, isCurrent() else { return }
            guard location.url.isFileURL, location.url.pathExtension.lowercased() == "java" else {
                self.onToast?(L("This definition is not a local Java source file", "这个定义不是本地 Java 源文件"))
                return
            }
            self.definitionNavigation.history.append(origin)
            if self.definitionNavigation.history.count > DefinitionNavigation.historyLimit { self.definitionNavigation.history.removeFirst() }
            self.navigateToDefinition(.init(location: location, workspace: origin.workspace))
        }
        if unique.count == 1 { choose(unique[0]) }
        else { definitionNavigation.onChoose?(unique, choose) }
    }

    func navigateToDefinition(_ visit: DefinitionNavigation.Visit) {
        guard visit.location.url.isFileURL, FileManager.default.fileExists(atPath: visit.location.url.path) else {
            onToast?(L("Definition source file is missing", "定义所在的源文件不存在"))
            return
        }
        let state = definitionNavigation
        state.pending = visit.location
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
        let state = definitionNavigation
        state.cancel()
        let file = request.root.appendingPathComponent(request.path).resolvingSymlinksInPath()
        if state.external?.file.resolvingSymlinksInPath() != file { state.external = nil }
        if state.pending?.url.resolvingSymlinksInPath() != file { state.pending = nil }
        let root = state.external?.workspace ?? request.root
        if let previous = state.service.workspace, previous != root {
            state.service.stop()
            state.history.removeAll()
        }
    }

    func finishDefinitionNavigation() {
        let state = definitionNavigation
        guard !isLoading, let pending = state.pending, let request, let doc = document, case .text = doc.content,
              request.root.appendingPathComponent(request.path).resolvingSymlinksInPath() == pending.url.resolvingSymlinksInPath(),
              doc.right.lines.indices.contains(pending.position.row), let container else { return }
        state.pending = nil
        let line = pending.position.row
        let column = min(pending.position.column, doc.right.lines[line].utf16.count)
        let canvas = container.canvas
        canvas.unfold(line: line, side: .right)
        let position = canvas.rowPosition(TextPosition(row: line, column: column))
        canvas.selection = TextSelection(pane: .right, anchor: position, head: position)
        canvas.focusLine = (.right, line)
        container.scroll(toRow: canvas.row(forLine: line, side: .right), fraction: 0.35, animated: false)
        detachedFromFocus = true
        focusCanvas()
        let back = ShortcutPreferences.shared.resolve("nav.definitionBack", fallback: KeyboardBinding(key: "\u{F702}", modifiers: [.command, .option])).label
        onToast?(back.isEmpty ? L("Definition opened", "已跳转到定义") : L("Definition · \(back) to go back", "已跳转到定义 · \(back) 返回"))
    }
}
