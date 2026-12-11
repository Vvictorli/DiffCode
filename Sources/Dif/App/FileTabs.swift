import AppKit
import Observation

struct FileTab: Identifiable, Equatable {
    let id: String
    let workspace: URL
    var request: DiffRequest
    var scrollY: CGFloat?

    var isExternal: Bool { request.root != workspace }
    var fileName: String { (request.path as NSString).lastPathComponent }

    static func tabID(workspace: URL, request: DiffRequest) -> String {
        "\(workspace.standardizedFileURL.path)\0\(request.root.standardizedFileURL.path)\0\(request.path)"
    }
}

/// Manages open file tabs per project, mirroring IntelliJ IDEA's editor tabs (tab limit, single/multi-row, close actions).
@MainActor
@Observable
final class FileTabsModel {
    private(set) var byWorkspace: [URL: [FileTab]] = [:]
    private(set) var activeIDByWorkspace: [URL: String] = [:]

    func tabs(for workspace: URL) -> [FileTab] {
        byWorkspace[workspace.standardizedFileURL] ?? []
    }

    func activeTabID(for workspace: URL) -> String? {
        activeIDByWorkspace[workspace.standardizedFileURL]
    }

    func record(request: DiffRequest, in workspace: URL, previousScrollY: CGFloat?, limit: Int) {
        let key = workspace.standardizedFileURL
        var list = byWorkspace[key] ?? []
        if let prevID = activeIDByWorkspace[key],
           let prevIndex = list.firstIndex(where: { $0.id == prevID }),
           let previousScrollY {
            list[prevIndex].scrollY = previousScrollY
        }

        let id = FileTab.tabID(workspace: key, request: request)
        if let existing = list.firstIndex(where: { $0.id == id }) {
            list[existing].request = request
        } else {
            list.append(FileTab(id: id, workspace: key, request: request))
        }
        activeIDByWorkspace[key] = id
        evictIfNeeded(&list, activeID: id, limit: limit)
        byWorkspace[key] = list
    }

    /// Closes `id` and returns the tab that should become active next when the active tab was closed.
    func close(_ id: String, in workspace: URL) -> (wasActive: Bool, next: FileTab?) {
        let key = workspace.standardizedFileURL
        var list = byWorkspace[key] ?? []
        guard let index = list.firstIndex(where: { $0.id == id }) else { return (false, nil) }
        let wasActive = activeIDByWorkspace[key] == id
        list.remove(at: index)
        byWorkspace[key] = list.isEmpty ? nil : list
        guard wasActive else { return (false, nil) }
        guard !list.isEmpty else {
            activeIDByWorkspace[key] = nil
            return (true, nil)
        }
        let nextIndex = min(index, list.count - 1)
        let next = list[nextIndex]
        activeIDByWorkspace[key] = next.id
        return (true, next)
    }

    func closeOthers(keeping id: String, in workspace: URL) -> FileTab? {
        let key = workspace.standardizedFileURL
        guard let kept = (byWorkspace[key] ?? []).first(where: { $0.id == id }) else { return nil }
        byWorkspace[key] = [kept]
        activeIDByWorkspace[key] = kept.id
        return kept
    }

    func closeToRight(of id: String, in workspace: URL) -> FileTab? {
        let key = workspace.standardizedFileURL
        var list = byWorkspace[key] ?? []
        guard let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        list = Array(list[...index])
        byWorkspace[key] = list
        if let active = activeIDByWorkspace[key], !list.contains(where: { $0.id == active }) {
            activeIDByWorkspace[key] = list[index].id
            return list[index]
        }
        return nil
    }

    func closeAll(in workspace: URL) {
        let key = workspace.standardizedFileURL
        byWorkspace[key] = nil
        activeIDByWorkspace[key] = nil
    }

    func trim(limit: Int) {
        let clamped = max(1, limit)
        for key in byWorkspace.keys {
            guard var list = byWorkspace[key] else { continue }
            evictIfNeeded(&list, activeID: activeIDByWorkspace[key], limit: clamped)
            byWorkspace[key] = list
        }
    }

    private func evictIfNeeded(_ list: inout [FileTab], activeID: String?, limit: Int) {
        let maxCount = max(1, limit)
        while list.count > maxCount {
            if let removeIdx = list.firstIndex(where: { $0.id != activeID }) {
                list.remove(at: removeIdx)
            } else {
                list.removeFirst()
            }
        }
    }
}

extension AppStore {
    func showsFileTabs(for project: Project) -> Bool {
        settings.fileTabsMode != .off && !fileTabs.tabs(for: project.url).isEmpty
    }

    static let defaultTabCap = 40

    func recordOpenedFileTab(_ request: DiffRequest, previousScrollY: CGFloat?) {
        let workspace = viewer.definitionNavigation.external?.workspace
            ?? projects.first(where: { $0.url.standardizedFileURL == request.root.standardizedFileURL })?.url
            ?? currentProject?.url
            ?? request.root
        fileTabs.record(request: request, in: workspace, previousScrollY: previousScrollY, limit: Self.defaultTabCap)
    }

    func selectFileTab(_ tab: FileTab) {
        guard viewer.saveEdits() else { return }
        let restoreY = tab.scrollY
        viewer.open(tab.request, preserveScroll: false)
        if let restoreY {
            Task { @MainActor [weak self] in
                for _ in 0..<40 {
                    guard let self else { return }
                    if !self.viewer.isLoading, self.viewer.request == tab.request {
                        self.viewer.container?.scroll(toY: restoreY, animated: false)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(15))
                }
            }
        }
    }

    func closeFileTab(_ tab: FileTab) {
        guard viewer.saveEdits() else { return }
        let outcome = fileTabs.close(tab.id, in: tab.workspace)
        guard outcome.wasActive else { return }
        if let next = outcome.next {
            selectFileTab(next)
        } else {
            viewer.clear()
        }
    }

    func closeOtherFileTabs(keeping tab: FileTab) {
        guard viewer.saveEdits() else { return }
        if let kept = fileTabs.closeOthers(keeping: tab.id, in: tab.workspace), viewer.request != kept.request {
            selectFileTab(kept)
        }
    }

    func closeFileTabsToRight(of tab: FileTab) {
        guard viewer.saveEdits() else { return }
        if let next = fileTabs.closeToRight(of: tab.id, in: tab.workspace) {
            selectFileTab(next)
        }
    }

    func closeAllFileTabs(in workspace: URL) {
        guard viewer.saveEdits() else { return }
        fileTabs.closeAll(in: workspace)
        viewer.clear()
    }

    func closeActiveFileTab() {
        guard let project = currentProject,
              let activeID = fileTabs.activeTabID(for: project.url),
              let tab = fileTabs.tabs(for: project.url).first(where: { $0.id == activeID }) else { return }
        closeFileTab(tab)
    }

    func setFileTabsMode(_ mode: Settings.FileTabsMode) {
        settings.fileTabsMode = mode
        settings.save()
        if mode != .off, let request = viewer.request, let project = currentProject,
           fileTabs.tabs(for: project.url).isEmpty {
            recordOpenedFileTab(request, previousScrollY: viewer.container?.scrollY)
        }
    }

    func changeFileTabMaxRows(by delta: Int) {
        let next = min(Settings.fileTabMaxRowsRange.upperBound, max(Settings.fileTabMaxRowsRange.lowerBound, settings.fileTabMaxRows + delta))
        guard next != settings.fileTabMaxRows else { return }
        settings.fileTabMaxRows = next
        settings.save()
    }
}
