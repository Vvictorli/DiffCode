import XCTest
@testable import DifKit

final class ProjectTreeTests: XCTestCase {
    private let paths = ["/w/ws", "/w/other", "/w/ws/api", "/w/ws/web", "/w/ws/api/services/core", "/w/ws-2"]

    private func shown(_ collapsed: Set<String> = []) -> [String] {
        ProjectTree.rows(paths: paths, collapsed: collapsed).map { String(repeating: "  ", count: $0.depth) + paths[$0.index] }
    }

    func testARepositoryInsideAnotherSitsUnderIt() {
        XCTAssertEqual(shown(), ["/w/ws", "  /w/ws/api", "    /w/ws/api/services/core", "  /w/ws/web", "/w/other", "/w/ws-2"])
        // A name that merely starts the same is no parent, and the nearest folder is.
        XCTAssertEqual(ProjectTree.parents(paths), [nil, nil, 0, 0, 2, nil])
    }

    func testParentsKeepRemoteHostsSeparateAndUseTheFirstMatchingFolder() {
        let paths = ["ssh://user@host/work", "ssh://user@host/work/app", "ssh://user@other/work/app",
                     "/repo/child", "/repo", "/repo", "/repo-2", "/repo/child/tool"]
        XCTAssertEqual(ProjectTree.parents(paths), [nil, 0, nil, 4, nil, nil, nil, 3])
    }

    func testACollapsedProjectHidesWhatIsInside() {
        XCTAssertEqual(shown(["/w/ws/api"]), ["/w/ws", "  /w/ws/api", "  /w/ws/web", "/w/other", "/w/ws-2"])
        XCTAssertEqual(shown(["/w/ws"]), ["/w/ws", "/w/other", "/w/ws-2"])
        let rows = ProjectTree.rows(paths: paths, collapsed: ["/w/ws"])
        XCTAssertTrue(rows[0].hasChildren)
        XCTAssertFalse(rows[1].hasChildren)
        XCTAssertEqual(ProjectTree.descendants(of: 0, parents: ProjectTree.parents(paths)), [2, 3, 4])
        XCTAssertEqual(ProjectTree.ancestors(of: 4, parents: ProjectTree.parents(paths)), [2, 0])
    }

    /// A search shows the projects found where they are, under the projects above them, folded or not.
    func testASearchShowsWhatItFindsInItsPlace() {
        let found: Set<Int> = [4, 5]  // "/w/ws/api/services/core" and "/w/ws-2"
        let rows = ProjectTree.rows(paths: paths) { found.contains($0) }
        XCTAssertEqual(rows.map { String(repeating: "  ", count: $0.depth) + paths[$0.index] },
                       ["/w/ws", "  /w/ws/api", "    /w/ws/api/services/core", "/w/ws-2"])
        XCTAssertEqual(ProjectTree.rows(paths: paths) { _ in false }, [])
    }

    func testASearchFindsEveryWordWhateverItsCase() {
        XCTAssertTrue(ProjectTree.matches(["belray-market"], query: "Market"))
        XCTAssertTrue(ProjectTree.matches(["belray-market"], query: "bel mar"))
        XCTAssertFalse(ProjectTree.matches(["belray-market"], query: "bel core"))
        // The words may be in different names: the folder's, and the path under its parent.
        XCTAssertTrue(ProjectTree.matches(["core", "services/core"], query: "services core"))
        XCTAssertTrue(ProjectTree.matches(["café"], query: "CAFE"))
        XCTAssertTrue(ProjectTree.matches(["any"], query: "  "))
    }

    /// A linked work tree sits under its repository wherever its folder is: beside it, or inside another project.
    func testAWorkTreeSitsUnderItsRepository() {
        let paths = ["/w/ws", "/w/ws/api", "/elsewhere/fix-login", "/w/ws/api/.claude/worktrees/task"]
        let owners: [Int?] = [nil, nil, 1, 0]
        XCTAssertEqual(ProjectTree.parents(paths, owners: owners), [nil, 0, 1, 0])
        // A repository's work trees come before the repositories inside it.
        XCTAssertEqual(ProjectTree.rows(paths: paths, owners: owners).map(\.index), [0, 3, 1, 2])
        XCTAssertEqual(ProjectTree.rows(paths: paths, owners: owners, collapsed: ["/w/ws/api"]).map(\.index), [0, 3, 1])
        XCTAssertEqual(ProjectTree.descendants(of: 0, parents: ProjectTree.parents(paths, owners: owners)), [1, 2, 3])
    }

    func testWorkTreesAreReadFromGit() {
        let text = "worktree /w/ws\nHEAD 4d15\nbranch refs/heads/main\n\nworktree /w/ws-fix\nHEAD 4d15\nbranch refs/heads/fix\n\n"
            + "worktree /w/gone\nHEAD 4d15\ndetached\nprunable gitdir file points to non-existent location\n\nworktree /w/bare\nbare\n"
        XCTAssertEqual(Git.parseWorktrees(text), [
            Git.Worktree(path: "/w/ws", branch: "refs/heads/main"),
            Git.Worktree(path: "/w/ws-fix", branch: "refs/heads/fix"),
            Git.Worktree(path: "/w/gone", isPrunable: true),
            Git.Worktree(path: "/w/bare", isBare: true),
        ])
    }

    func testWithoutItsParentARepositoryMovesUpALevel() {
        let rows = ProjectTree.rows(paths: ["/w/ws", "/w/ws/api/services/core"])
        XCTAssertEqual(rows.map(\.depth), [0, 1])
    }

    @MainActor func testReorderingKeepsSavedOrderWithinEachParentOrGroup() {
        let paths = ["/g/api", "/solo", "/g/api/plugin", "/g/web", "/g-2/x", "/elsewhere/topic", "/g/web/pkgs/tool"]
        let projects = paths.map { Project(url: URL(fileURLWithPath: $0)) }
        projects[5].worktreeOf = projects[0].id
        let store = AppStore(single: SingleRepository(folder: URL(fileURLWithPath: "/"), roots: [], inRepository: false))
        store.projects = projects
        store.projectGroups = ["/g", "/g/web/pkgs"]
        XCTAssertEqual(Set(store.projectSiblingGroups), Set([[0, 3], [1, 4], [2, 5], [6]]))

        store.move(projects[0], by: -1)
        XCTAssertEqual(store.projects.map(\.key), paths)
        store.move(projects[0], by: 1)
        XCTAssertEqual(store.projects.map(\.key), [1, 2, 3, 0, 4, 5, 6].map { paths[$0] })
        store.move(projects[0], by: -1)
        XCTAssertEqual(store.projects.map(\.key), [1, 2, 0, 3, 4, 5, 6].map { paths[$0] })
    }

    /// Set aside as less used (#64), a project goes below the divider with all that is under it, and a group with all
    /// its repositories; a drag puts it where it is dropped, and the menu's Up and Down stay on its side of the line.
    @MainActor func testLessUsedGoBelowTheDividerWhole() {
        let paths = ["/g/app", "/solo", "/g/svc", "/solo/inner", "/mono", "/last"]
        let projects = paths.map { Project(url: URL(fileURLWithPath: $0)) }
        let store = AppStore(single: SingleRepository(folder: URL(fileURLWithPath: "/"), roots: [], inRepository: false))
        store.projects = projects
        store.projectGroups = ["/g"]
        func shown(_ lines: [ProjectTree.Line]) -> [String] {
            lines.map { line in
                switch line {
                case .group(let index, _): return "[\(store.projectGroups[index])]"
                case .project(let row): return String(repeating: "  ", count: row.depth) + store.projects[row.index].key
                }
            }
        }
        XCTAssertTrue(store.projectSections(store.projectLines).aside.isEmpty)
        store.setAside("/solo", true)
        store.setAside("/g", true)
        var parts = store.projectSections(store.projectLines)
        XCTAssertEqual(shown(parts.kept), ["/mono", "/last"])
        XCTAssertEqual(shown(parts.aside), ["[/g]", "  /g/app", "  /g/svc", "/solo", "  /solo/inner"])
        XCTAssertEqual(store.projectSiblingGroups.filter { $0.count > 1 }.map { $0.map { paths[$0] } }.sorted { $0[0] < $1[0] },
                       [["/g/app", "/g/svc"], ["/mono", "/last"]], "one row on each side of the line moves alone")

        store.setAsideFolded = true
        XCTAssertEqual(shown(store.visibleProjectLines), ["/mono", "/last"])
        // Chosen from elsewhere, a project folded away under the divider is shown again.
        store.select(projects[3])
        XCTAssertFalse(store.setAsideFolded)

        // Dragged back above the line, before "/mono": the group's repositories go together.
        store.setAside("/g", false)
        store.moveProjects([projects[0].id, projects[2].id], before: projects[4].id)
        parts = store.projectSections(store.projectLines)
        XCTAssertEqual(shown(parts.kept), ["[/g]", "  /g/app", "  /g/svc", "/mono", "/last"])
        XCTAssertEqual(shown(parts.aside), ["/solo", "  /solo/inner"])
        store.bringAllBack()
        XCTAssertTrue(store.projectSections(store.projectLines).aside.isEmpty)
    }

    /// A drop goes before the block whose middle is past the pointer, on its side of the divider; onto a folded divider
    /// it goes first among the less used.
    func testADropGoesBeforeTheRowWhoseMiddleIsPast() {
        let ids = (0..<4).map { _ in UUID() }
        let row = SidebarView.rowHeight, step = row + SidebarView.rowSpacing
        var layout = ListLayout(folded: false, firstAside: ids[2])
        layout.slots = [.init(top: 0, aside: false, root: ids[0]), .init(top: step, aside: false, root: ids[1])]
        layout.dividerTop = step * 2
        let below = step * 2 + SidebarView.dividerHeight + SidebarView.rowSpacing
        layout.slots += [.init(top: below, aside: true, root: ids[2]), .init(top: below + step, aside: true, root: nil),
                         .init(top: below + step * 2, aside: true, root: ids[3])]
        layout.end = below + step * 3
        XCTAssertEqual(SidebarView.dropTarget(at: 5, in: layout).before, ids[0])
        XCTAssertEqual(SidebarView.dropTarget(at: row * 0.6, in: layout).before, ids[1])
        let end = SidebarView.dropTarget(at: step * 2 - 1, in: layout)
        XCTAssertNil(end.before, "the end of the part above")
        XCTAssertFalse(end.aside)
        XCTAssertEqual(end.lineY, step * 2 - SidebarView.rowSpacing / 2)
        let first = SidebarView.dropTarget(at: below + 2, in: layout)
        XCTAssertEqual(first.before, ids[2])
        XCTAssertTrue(first.aside)
        // A line under another is no place to drop: past it comes the next top-level one.
        XCTAssertEqual(SidebarView.dropTarget(at: below + step + row * 0.6, in: layout).before, ids[3])
        XCTAssertNil(SidebarView.dropTarget(at: below + step * 2 + row * 0.6, in: layout).before)

        layout.folded = true
        layout.slots.removeLast(3)
        layout.end = below
        let onto = SidebarView.dropTarget(at: step * 2 + 4, in: layout)
        XCTAssertEqual(onto, DropTarget(before: ids[2], aside: true, lineY: nil, onDivider: true))
    }

    /// A plain folder the user added groups the repositories in it, wherever they are in the list, one level in;
    /// a repository inside another stays under that one.
    func testAGroupHoldsTheRepositoriesInItsFolder() {
        let paths = ["/g/app", "/solo", "/g/svc/user", "/g/app/plugin", "/g-2/x", "/mono", "/mono/pkgs/a"]
        let groups = ["/g", "/mono/pkgs", "/empty"]
        func shown(_ collapsed: Set<String> = []) -> [String] {
            let rows = ProjectTree.rows(paths: paths, collapsed: collapsed)
            return ProjectTree.lines(rows: rows, paths: paths, groups: groups, collapsed: collapsed).map { line in
                switch line {
                case .group(let index, let members): return "[\(groups[index])] \(members)"
                case .project(let row): return String(repeating: "  ", count: row.depth) + paths[row.index]
                }
            }
        }
        XCTAssertEqual(shown(), ["[/g] [0, 2]", "  /g/app", "    /g/app/plugin", "  /g/svc/user", "/solo", "/g-2/x", "/mono", "  /mono/pkgs/a"])
        XCTAssertEqual(shown(["/g"]), ["[/g] [0, 2]", "/solo", "/g-2/x", "/mono", "  /mono/pkgs/a"])
        XCTAssertEqual(shown(["/g/app"]), ["[/g] [0, 2]", "  /g/app", "  /g/svc/user", "/solo", "/g-2/x", "/mono", "  /mono/pkgs/a"])
        XCTAssertEqual(ProjectTree.group(of: "/g/svc/user", in: ["/g", "/g/svc"]), 1, "the nearest folder")
        XCTAssertNil(ProjectTree.group(of: "/g-2/x", in: groups))
    }
}
