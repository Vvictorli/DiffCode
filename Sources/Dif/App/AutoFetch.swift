import Foundation

/// Fetches the remotes of every project in a window now and then while the window can be seen, so the ↓ in the sidebar
/// and the "to pull" bar over the Changes list show what is waiting without a Fetch from the user (#51).
///
/// Quiet: no progress, no toast, no dialog. Git and ssh never ask for anything here — there is no terminal,
/// `GIT_TERMINAL_PROMPT=0`, and askpass helpers and Git Credential Manager are told not to show themselves — so a
/// remote that wants a password just fails, and is tried again the next round. A fetch that brings nothing moves no
/// ref, so the file watcher stays quiet; one that brings commits moves `refs/remotes`, and the usual refresh shows
/// them.
@MainActor
final class AutoFetcher {
    /// Fetches running at once, across all windows.
    static let parallel = 2
    /// How often the schedule is looked at while a window shows.
    static let tick: TimeInterval = 60
    /// From a window coming into sight to the first round: room for a launch to settle.
    static let firstDelay: TimeInterval = 5
    /// What keeps git, ssh and credential helpers from showing anything: no terminal prompt, no askpass program (an
    /// empty GIT_ASKPASS stops git looking further), none for ssh, no Git Credential Manager window.
    static let environment = ["GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "SSH_ASKPASS_REQUIRE": "never", "GCM_INTERACTIVE": "never"]

    /// When each repository (by folder) was last fetched, and the fetches running: shared by all windows, so a
    /// repository listed in two is fetched once.
    private static var lastFetched: [URL: Date] = [:]
    private static var fetching: [URL: Task<Void, Never>] = [:]

    private weak var store: AppStore?
    private var timer: Timer?
    private var first: DispatchWorkItem?

    init(store: AppStore) {
        self.store = store
    }

    /// Runs while the window can be seen, and stops otherwise: an idle DiffCode in the background never wakes up for it.
    /// Each round reads the setting, which all windows share, so a change made in one window holds in the others by
    /// their next round.
    func update() {
        guard let store, store.isWindowVisible else { return stop() }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runDue() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.runDue() } }
        first = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstDelay, execute: work)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        first?.cancel()
        first = nil
    }

    /// Whether the rounds are running, for test runs.
    var isRunning: Bool { timer != nil }
    /// Fetches running now, across all windows, for test runs.
    static var fetchingCount: Int { fetching.count }

    /// Starts the fetches that are due: the project on screen first, then the others in the sidebar's order. `force`
    /// runs a round while the rounds are stopped (test runs, where the window starts out of sight).
    func runDue(force: Bool = false) {
        guard let store, store.settings.autoFetchMinutes > 0, timer != nil || force else { return }
        let interval = TimeInterval(store.settings.autoFetchMinutes * 60)
        let now = Date()
        var order = store.projects.filter(Self.fetches)
        if let current = store.currentProject, let index = order.firstIndex(where: { $0 === current }) {
            order.insert(order.remove(at: index), at: 0)
        }
        for project in order {
            guard Self.fetching.count < Self.parallel else { return }
            let url = project.url
            // Git work of the user's on it comes first; it is looked at again next round.
            guard Self.fetching[url] == nil, project.activity == nil else { continue }
            if let last = Self.lastFetched[url], now.timeIntervalSince(last) < interval { continue }
            Self.lastFetched[url] = now
            Self.fetching[url] = Task { @MainActor [weak self] in
                _ = try? await Git.run(["fetch", "--all", "--prune", "--quiet"], in: url, environment: Self.environment)
                Self.fetching[url] = nil
                // A slot is free: what else is due need not wait for the next round.
                self?.runDue()
            }
        }
    }

    /// A repository of its own the user listed, that git can be asked about. A linked work tree shares its
    /// repository's remote branches, so fetching that repository is enough.
    private static func fetches(_ project: Project) -> Bool {
        !project.isDerived && project.worktreeOf == nil && !project.needsAccess && project.hasLoaded && project.errorMessage == nil
    }

    /// Git work of the user's is starting on `project`: an automatic fetch of it gives way, so the two never contend
    /// for the same refs. Returns that fetch, to wait for (it ends at once, cancelled); it is tried again later.
    static func giveWay(_ project: Project) -> Task<Void, Never>? {
        guard let task = fetching[project.url] else { return nil }
        task.cancel()
        lastFetched[project.url] = nil
        return task
    }

    /// The user fetched `project` themselves: the next automatic fetch of it counts from now.
    static func fetched(_ project: Project) {
        lastFetched[project.url] = Date()
    }
}
