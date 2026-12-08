import AppKit

extension AppStore {
    func configureDefinitionNavigation() {
        viewer.definitionNavigation.onNavigate = { [weak self] visit in
            self?.openDefinition(visit)
        }
        viewer.definitionNavigation.onChoose = { [weak self] locations, choose in
            var dialog = DialogRequest(style: .info, symbol: "arrow.turn.down.right",
                                       title: L("Choose Definition", "选择定义"),
                                       confirmTitle: L("Go to Definition", "跳转到定义"))
            dialog.choices = locations.map { location in
                DialogRequest.Choice(title: "\(location.url.lastPathComponent):\(location.position.row + 1)",
                                     detail: location.url.path)
            }
            dialog.onAnswer = { answer in
                guard locations.indices.contains(answer.choice) else { return }
                choose(locations[answer.choice])
            }
            self?.ask(dialog)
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
