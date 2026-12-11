import AppKit

extension AppStore {
    func configureDefinitionNavigation() {
        viewer.definitionNavigation.onNavigate = { [weak self] visit in
            self?.openDefinition(visit)
        }
        viewer.definitionNavigation.onChoose = { [weak self] locations, kind, workspace, choose in
            let symbol: String
            let title: String
            let confirmTitle: String
            switch kind {
            case .definition:
                symbol = "arrow.turn.down.right"
                title = L("Choose Definition", "选择定义")
                confirmTitle = L("Go to Definition", "跳转到定义")
            case .implementation:
                symbol = "arrow.down.right.square"
                title = L("Implementations (\(locations.count))", "实现（\(locations.count) 处）")
                confirmTitle = L("Go to Implementation", "跳转到实现")
            case .reference:
                symbol = "list.bullet.indent"
                title = L("Usages (\(locations.count))", "引用（\(locations.count) 处）")
                confirmTitle = L("Go to Usage", "跳转到引用")
            }
            var dialog = DialogRequest(style: .info, symbol: symbol, title: title, confirmTitle: confirmTitle)
            var fileLinesCache: [URL: [String]] = [:]
            dialog.choices = locations.map { location in
                let displayPath = DefinitionNavigation.relativePath(location.url, in: workspace) ?? location.url.path
                let title = "\(location.url.lastPathComponent):\(location.position.row + 1)"
                let snippet = Self.lineSnippet(at: location, cache: &fileLinesCache)
                let detail = snippet.isEmpty ? displayPath : "\(snippet)\n\(displayPath)"
                return DialogRequest.Choice(title: title, detail: detail)
            }
            dialog.onAnswer = { answer in
                guard locations.indices.contains(answer.choice) else { return }
                choose(locations[answer.choice])
            }
            self?.ask(dialog)
        }
    }

    private static func lineSnippet(at location: DefinitionLocation, cache: inout [URL: [String]]) -> String {
        guard location.url.isFileURL else { return "" }
        let lines: [String]
        if let cached = cache[location.url] {
            lines = cached
        } else if let text = try? String(contentsOf: location.url, encoding: .utf8) {
            lines = text.components(separatedBy: .newlines)
            cache[location.url] = lines
        } else {
            cache[location.url] = []
            return ""
        }
        guard lines.indices.contains(location.position.row) else { return "" }
        let trimmed = lines[location.position.row].trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 120 ? String(trimmed.prefix(120)) + "…" : trimmed
    }

    private func openDefinition(_ visit: DefinitionNavigation.Visit) {
        let location = visit.location
        let line = location.position.row + 1
        if let path = DefinitionNavigation.relativePath(location.url, in: visit.workspace),
           let project = projects.first(where: { $0.url == visit.workspace }) {
            openFile(in: project, path: path, line: line)
            if viewer.request?.isStaged == true {
                viewer.open(DiffRequest(root: project.url, path: path, source: .file), line: line)
            }
        } else {
            // 缓存中的依赖源码保留原项目的语言服务上下文，并由 Viewer 强制只读。
            viewer.open(DiffRequest(root: location.url.deletingLastPathComponent(), path: location.url.lastPathComponent, source: .file), line: line)
        }
    }
}
