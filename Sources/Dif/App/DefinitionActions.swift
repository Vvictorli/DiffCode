import AppKit

extension AppStore {
    func configureDefinitionNavigation() {
        viewer.definitionNavigation.onNavigate = { [weak self] visit in
            self?.openDefinition(visit)
        }
        viewer.definitionNavigation.onChoose = { [weak self] locations, kind, workspace, symbolName, anchor, choose in
            guard let self else { return }
            let items = locations.map { location -> SymbolChooserItem in
                let rel = DefinitionNavigation.relativePath(location.url, in: workspace) ?? location.url.path
                let stem = (location.url.lastPathComponent as NSString).deletingPathExtension
                return SymbolChooserItem(
                    id: "\(location.url.path):\(location.position.row):\(location.position.column)",
                    location: location,
                    symbolName: stem,
                    displayPath: rel,
                    lineNumber: location.position.row + 1
                )
            }
            self.viewer.symbolChooser = SymbolChooserState(
                kind: kind,
                symbolName: symbolName,
                items: items,
                anchor: anchor,
                onSelect: choose
            )
        }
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
