import AppKit
import SwiftUI

struct LanguageServersSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var selectedLanguageID = LanguageServerCatalog.languages.first?.id ?? "java"
    @State private var inspectedServerID: String?
    /// Cached resolution snapshot per server ID, refreshed off the main thread.
    @State private var resolvedByServerID: [String: ResolvedLanguageServer] = [:]
    @State private var managedServerIDs: Set<String> = []
    @State private var scanning = false
    /// Active install tasks keyed by server ID.
    @State private var installingProgress: [String: String] = [:]
    @State private var installTasks: [String: Task<Void, Never>] = [:]
    @State private var installErrors: [String: String] = [:]

    private var filteredLanguages: [LSPLanguageSpec] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return LanguageServerCatalog.languages }
        return LanguageServerCatalog.languages.filter { lang in
            lang.name.lowercased().contains(trimmed)
                || lang.extensions.contains(where: { $0.contains(trimmed) })
                || lang.servers.contains(where: { $0.name.lowercased().contains(trimmed) || $0.id.lowercased().contains(trimmed) })
        }
    }

    private var selectedLanguage: LSPLanguageSpec {
        LanguageServerCatalog.language(id: selectedLanguageID) ?? LanguageServerCatalog.languages[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Rectangle().fill(Color.difHairline).frame(height: 1)
            HStack(spacing: 0) {
                languageListPane
                    .frame(width: UI.s(205))
                Rectangle().fill(Color.difHairline).frame(width: 1)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await rescan() }
        .onDisappear {
            for task in installTasks.values { task.cancel() }
            installTasks.removeAll()
            installingProgress.removeAll()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text(L("Missing language servers can be installed into DiffCode's tools folder; nothing is downloaded until you click Install.",
                   "缺失的语言服务可按需安装到 DiffCode 工具目录；点击安装前不会自动下载。"))
                .font(.ui(size: 11.5))
                .foregroundStyle(Color.difText3)
                .lineLimit(2)
            Spacer(minLength: 8)
            if scanning {
                ProgressView().controlSize(.small).scaleEffect(0.7)
            }
            IconButton(symbol: "arrow.clockwise", help: L("Rescan installed servers", "重新扫描已安装的服务")) {
                Task { await rescan() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Left language list

    private var languageListPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.ui(size: 11))
                    .foregroundStyle(Color.difText3)
                TextField(L("Language or server", "搜索语言或服务"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.ui(size: 12))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.ui(size: 11))
                            .foregroundStyle(Color.difText3)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: UI.s(26))
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.difChip))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.difHairline, lineWidth: 1))
            .padding(10)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filteredLanguages) { lang in
                        languageRow(lang)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
        }
        .background(Color.difSidebar.opacity(0.32))
    }

    private func languageRow(_ lang: LSPLanguageSpec) -> some View {
        let isSelected = lang.id == selectedLanguage.id
        let state = languageStatus(for: lang)
        return Button {
            selectedLanguageID = lang.id
            inspectedServerID = nil
        } label: {
            HStack(spacing: 8) {
                languageBadge(lang, size: 19)
                Text(lang.name)
                    .font(.ui(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.difText : Color.difText2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                switch state {
                case .ready:
                    Circle()
                        .fill(Color.difAdded)
                        .frame(width: 6, height: 6)
                case .disabled:
                    Text(L("Off", "关"))
                        .font(.ui(size: 10.5))
                        .foregroundStyle(Color.difText3)
                case .notSetUp:
                    Text(L("Not set up", "未配置"))
                        .font(.ui(size: 10.5))
                        .foregroundStyle(Color.difText3)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.difChip : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right detail pane

    private var detailPane: some View {
        let lang = selectedLanguage
        let status = languageStatus(for: lang)
        let selection = store.settings.languageServers.selection(for: lang.id)
        let activeResolved = activeResolvedServer(for: lang)
        let focusedServer = serverToInspect(for: lang, selection: selection, active: activeResolved)

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Language title + status badge
                HStack(spacing: 8) {
                    languageBadge(lang, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 8) {
                            Text(lang.name)
                                .font(.ui(size: 14, weight: .semibold))
                                .foregroundStyle(Color.difText)
                            statusPill(status)
                        }
                        Text(lang.extensionsSummary)
                            .font(.ui(size: 11, design: .monospaced))
                            .foregroundStyle(Color.difText3)
                    }
                    Spacer()
                }

                // Server selection list
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(L("Language server for \(lang.name)", "\(lang.name) 语言服务"))
                            .font(.ui(size: 12, weight: .medium))
                            .foregroundStyle(Color.difText)
                        Text(L("Only one runs at a time", "同时只运行一个"))
                            .font(.ui(size: 11))
                            .foregroundStyle(Color.difText3)
                    }

                    VStack(spacing: 0) {
                        selectionRadioRow(
                            isSelected: selection == LanguageServersConfig.automaticSelection,
                            title: L("Automatic", "自动"),
                            subtitle: L("First available: \(lang.servers.map(\.name).joined(separator: " → "))",
                                        "优先使用首个可用：\(lang.servers.map(\.name).joined(separator: " → "))")
                        ) {
                            updateSelection(LanguageServersConfig.automaticSelection, for: lang)
                        }

                        ForEach(lang.servers) { server in
                            Rectangle().fill(Color.difHairline).frame(height: 1)
                            serverRadioRow(
                                server: server,
                                language: lang,
                                isSelected: selection == server.id,
                                isActive: activeResolved?.spec.id == server.id,
                                isFocused: focusedServer?.id == server.id
                            )
                        }

                        Rectangle().fill(Color.difHairline).frame(height: 1)
                        selectionRadioRow(
                            isSelected: selection == LanguageServersConfig.disabledSelection,
                            title: L("None", "关闭"),
                            subtitle: L("No language server for these files", "不对这类文件启用语言服务")
                        ) {
                            updateSelection(LanguageServersConfig.disabledSelection, for: lang)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.difChip.opacity(0.45)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.difHairline, lineWidth: 1))
                }

                // Selected / active server configuration card
                if selection != LanguageServersConfig.disabledSelection, let server = focusedServer {
                    serverDetailCard(server: server, language: lang)
                }
            }
            .padding(16)
        }
    }

    private func selectionRadioRow(
        isSelected: Bool,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                radioCircle(isSelected: isSelected)
                Text(title)
                    .font(.ui(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(Color.difText)
                Text(subtitle)
                    .font(.ui(size: 11.5))
                    .foregroundStyle(Color.difText3)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func serverRadioRow(
        server: LanguageServerSpec,
        language: LSPLanguageSpec,
        isSelected: Bool,
        isActive: Bool,
        isFocused: Bool
    ) -> some View {
        let resolved = resolvedByServerID[server.id]
        let progress = installingProgress[server.id]

        return HStack(spacing: 8) {
            Button {
                inspectedServerID = server.id
                updateSelection(server.id, for: language)
            } label: {
                HStack(spacing: 8) {
                    radioCircle(isSelected: isSelected)
                    Circle()
                        .fill(resolved != nil ? Color.difAdded : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(server.name)
                        .font(.ui(size: 12.5, weight: isFocused ? .semibold : .regular))
                        .foregroundStyle(Color.difText)
                        .lineLimit(1)
                    if isActive {
                        Text(L("In use", "使用中"))
                            .font(.ui(size: 10, weight: .semibold))
                            .foregroundStyle(Color.difAdded)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.difAdded.opacity(0.14)))
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let progress {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small).scaleEffect(0.65)
                    Text(progress)
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difText2)
                        .lineLimit(1)
                }
            } else if let resolved {
                let label: String = {
                    if let v = resolved.version { return "\(v) · " + L("Installed", "已安装") }
                    switch resolved.source {
                    case .managed: return L("Installed", "已安装")
                    case .custom: return L("Custom", "自定义")
                    case .environment: return L("Env", "环境变量")
                    case .detected: return L("Detected", "已检测")
                    }
                }()
                Text(label)
                    .font(.ui(size: 11))
                    .foregroundStyle(Color.difText3)
                    .lineLimit(1)
            } else {
                Text(L("Missing", "未安装"))
                    .font(.ui(size: 11))
                    .foregroundStyle(Color.difText3)
                if server.installMethod.isInstallable {
                    Button(L("Install", "安装")) {
                        inspectedServerID = server.id
                        startInstall(server)
                    }
                    .buttonStyle(.plain)
                    .font(.ui(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isFocused ? Color.accentColor.opacity(0.10) : Color.clear)
    }

    private func serverDetailCard(server: LanguageServerSpec, language: LSPLanguageSpec) -> some View {
        let resolved = resolvedByServerID[server.id]
        let isManaged = managedServerIDs.contains(server.id)
        let isInstalling = installingProgress[server.id] != nil
        let override = store.settings.languageServers.override(for: server.id)

        return VStack(alignment: .leading, spacing: 12) {
            // Server title + Homepage + Install/Update/Uninstall buttons
            HStack(spacing: 8) {
                Text(server.name)
                    .font(.ui(size: 13, weight: .semibold))
                    .foregroundStyle(Color.difText)
                Button {
                    NSWorkspace.shared.open(server.homepage)
                } label: {
                    HStack(spacing: 3) {
                        Text(L("Homepage", "主页"))
                        Image(systemName: "arrow.up.right.square")
                            .font(.ui(size: 10))
                    }
                    .font(.ui(size: 11.5))
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                if server.installMethod.isInstallable {
                    if isInstalling {
                        BannerButton(title: L("Cancel", "取消"), prominent: false) {
                            cancelInstall(server.id)
                        }
                    } else if isManaged {
                        BannerButton(title: L("Update", "更新"), prominent: false) {
                            startInstall(server)
                        }
                        BannerButton(title: L("Uninstall", "卸载"), prominent: false) {
                            uninstall(server)
                        }
                    } else {
                        BannerButton(title: L("Install", "安装"), prominent: resolved == nil) {
                            startInstall(server)
                        }
                    }
                }
            }

            if let progress = installingProgress[server.id] {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.75)
                    Text(progress)
                        .font(.ui(size: 11.5))
                        .foregroundStyle(Color.difText2)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.difChip))
            } else if let error = installErrors[server.id] {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.ui(size: 11.5))
                    .foregroundStyle(Color.difRemoved)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.difRemoved.opacity(0.08)))
            } else {
                Text(server.installMethod.installSummary)
                    .font(.ui(size: 11.5))
                    .foregroundStyle(Color.difText3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle().fill(Color.difHairline).frame(height: 1)

            // Executable Path
            VStack(alignment: .leading, spacing: 5) {
                Text(L("Executable Path", "可执行文件路径"))
                    .font(.ui(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.difText2)

                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        TextField(L("Auto-detect", "自动检测"), text: customPathBinding(for: server.id))
                            .textFieldStyle(.plain)
                            .font(.ui(size: 12, design: .monospaced))
                        if !override.customPath.isEmpty {
                            Button {
                                setCustomPath("", for: server.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.ui(size: 11))
                                    .foregroundStyle(Color.difText3)
                            }
                            .buttonStyle(.plain)
                            .help(L("Reset to Auto-detect", "恢复自动检测"))
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: UI.s(26))
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.difChip))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.difHairline, lineWidth: 1))

                    IconButton(symbol: "folder", help: L("Choose executable…", "选择可执行文件…")) {
                        browseExecutable(for: server.id)
                    }
                }

                if let resolved {
                    let versionSuffix = resolved.version.map { " (\($0))" } ?? ""
                    Text(L("Using \(resolved.executable.path)\(versionSuffix)", "当前使用：\(resolved.executable.path)\(versionSuffix)"))
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difText3)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                } else if !override.customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L("Executable not found at this path", "该路径下未找到可执行文件"))
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difRemoved)
                } else {
                    Text(L("Not found automatically · click Install or choose a local binary",
                           "未自动检测到 · 可点击安装或手动指定本机可执行文件"))
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difText3)
                }
            }

            // Startup Arguments
            VStack(alignment: .leading, spacing: 5) {
                Text(L("Startup Arguments", "启动参数"))
                    .font(.ui(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.difText2)

                let placeholder = server.defaultArguments.isEmpty
                    ? L("None", "无")
                    : server.defaultArguments.joined(separator: " ")

                HStack(spacing: 4) {
                    TextField(placeholder, text: customArgsBinding(for: server.id))
                        .textFieldStyle(.plain)
                        .font(.ui(size: 12, design: .monospaced))
                    if !override.customArguments.isEmpty {
                        Button {
                            setCustomArguments("", for: server.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.ui(size: 11))
                                .foregroundStyle(Color.difText3)
                        }
                        .buttonStyle(.plain)
                        .help(L("Reset to default arguments", "恢复默认参数"))
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: UI.s(26))
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.difChip))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.difHairline, lineWidth: 1))

                Text(L("Changing path or arguments restarts the running server.",
                       "修改路径或启动参数后将自动重启运行中的语言服务。"))
                    .font(.ui(size: 11))
                    .foregroundStyle(Color.difText3)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.difChip.opacity(0.32)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.difHairline, lineWidth: 1))
    }

    // MARK: - Small visual helpers

    private enum LanguageStatus {
        case ready, disabled, notSetUp
    }

    private func languageStatus(for lang: LSPLanguageSpec) -> LanguageStatus {
        if LanguageServerLocator.isDisabled(language: lang, config: store.settings.languageServers) {
            return .disabled
        }
        return activeResolvedServer(for: lang) != nil ? .ready : .notSetUp
    }

    private func activeResolvedServer(for lang: LSPLanguageSpec) -> ResolvedLanguageServer? {
        let selection = store.settings.languageServers.selection(for: lang.id)
        if selection == LanguageServersConfig.disabledSelection { return nil }
        if selection != LanguageServersConfig.automaticSelection {
            return resolvedByServerID[selection]
        }
        for server in lang.servers {
            if let resolved = resolvedByServerID[server.id] { return resolved }
        }
        return nil
    }

    private func serverToInspect(for lang: LSPLanguageSpec, selection: String, active: ResolvedLanguageServer?) -> LanguageServerSpec? {
        if let inspectedServerID, let match = lang.servers.first(where: { $0.id == inspectedServerID }) {
            return match
        }
        if selection != LanguageServersConfig.automaticSelection,
           selection != LanguageServersConfig.disabledSelection,
           let match = lang.servers.first(where: { $0.id == selection }) {
            return match
        }
        if let active { return active.spec }
        return lang.servers.first
    }

    private func languageBadge(_ lang: LSPLanguageSpec, size: CGFloat) -> some View {
        let r = Double((lang.accentHex >> 16) & 0xFF) / 255.0
        let g = Double((lang.accentHex >> 8) & 0xFF) / 255.0
        let b = Double(lang.accentHex & 0xFF) / 255.0
        let tint = Color(red: r, green: g, blue: b)
        return Text(lang.badge)
            .font(.ui(size: size * 0.48, weight: .bold, design: .rounded))
            .foregroundStyle(tint)
            .frame(width: UI.s(size), height: UI.s(size))
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tint.opacity(0.15)))
    }

    private func statusPill(_ status: LanguageStatus) -> some View {
        let (label, color): (String, Color) = {
            switch status {
            case .ready: return (L("Ready", "就绪"), Color.difAdded)
            case .disabled: return (L("Disabled", "已关闭"), Color.difText3)
            case .notSetUp: return (L("Not set up", "未配置"), Color.difText3)
            }
        }()
        return Text(label)
            .font(.ui(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.14)))
    }

    private func radioCircle(isSelected: Bool) -> some View {
        ZStack {
            Circle()
                .strokeBorder(isSelected ? Color.accentColor : Color.difText3.opacity(0.6), lineWidth: 1.5)
                .frame(width: 13, height: 13)
            if isSelected {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
            }
        }
    }

    // MARK: - Actions & persistence

    private func updateSelection(_ selection: String, for language: LSPLanguageSpec) {
        store.settings.languageServers.setSelection(selection, for: language.id)
        store.settings.save()
        for server in language.servers {
            store.viewer.definitionNavigation.service.stop(serverID: server.id)
        }
    }

    private func customPathBinding(for serverID: String) -> Binding<String> {
        Binding(
            get: { store.settings.languageServers.override(for: serverID).customPath },
            set: { setCustomPath($0, for: serverID) }
        )
    }

    private func customArgsBinding(for serverID: String) -> Binding<String> {
        Binding(
            get: { store.settings.languageServers.override(for: serverID).customArguments },
            set: { setCustomArguments($0, for: serverID) }
        )
    }

    private func setCustomPath(_ path: String, for serverID: String) {
        var override = store.settings.languageServers.override(for: serverID)
        override.customPath = path
        store.settings.languageServers.setOverride(override, for: serverID)
        store.settings.save()
        store.viewer.definitionNavigation.service.stop(serverID: serverID)
        Task { await rescan() }
    }

    private func setCustomArguments(_ args: String, for serverID: String) {
        var override = store.settings.languageServers.override(for: serverID)
        override.customArguments = args
        store.settings.languageServers.setOverride(override, for: serverID)
        store.settings.save()
        store.viewer.definitionNavigation.service.stop(serverID: serverID)
        Task { await rescan() }
    }

    private func browseExecutable(for serverID: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = L("Select", "选择")
        if panel.runModal() == .OK, let url = panel.url {
            setCustomPath(url.path, for: serverID)
        }
    }

    private func startInstall(_ server: LanguageServerSpec) {
        installTasks[server.id]?.cancel()
        installErrors.removeValue(forKey: server.id)
        installingProgress[server.id] = L("Preparing…", "正在准备…")
        installTasks[server.id] = Task { @MainActor in
            do {
                _ = try await LanguageServerInstaller.install(server) { status in
                    Task { @MainActor in
                        if installingProgress[server.id] != nil {
                            installingProgress[server.id] = status
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                installingProgress.removeValue(forKey: server.id)
                installTasks.removeValue(forKey: server.id)
                store.viewer.definitionNavigation.service.stop(serverID: server.id)
                await rescan()
            } catch is CancellationError {
                installingProgress.removeValue(forKey: server.id)
                installTasks.removeValue(forKey: server.id)
            } catch {
                guard !Task.isCancelled else { return }
                installingProgress.removeValue(forKey: server.id)
                installTasks.removeValue(forKey: server.id)
                installErrors[server.id] = error.localizedDescription
            }
        }
    }

    private func cancelInstall(_ serverID: String) {
        installTasks[serverID]?.cancel()
        installTasks.removeValue(forKey: serverID)
        installingProgress.removeValue(forKey: serverID)
    }

    private func uninstall(_ server: LanguageServerSpec) {
        installErrors.removeValue(forKey: server.id)
        do {
            store.viewer.definitionNavigation.service.stop(serverID: server.id)
            try LanguageServerInstaller.uninstall(server)
            Task { await rescan() }
        } catch {
            installErrors[server.id] = error.localizedDescription
        }
    }

    private func rescan() async {
        scanning = true
        let config = store.settings.languageServers
        let (resolved, managed) = await Task.detached(priority: .userInitiated) {
            let env = AppEnvironment.toolEnvironment(waitingUpTo: 2)
            var found: [String: ResolvedLanguageServer] = [:]
            var managedIDs: Set<String> = []
            for lang in LanguageServerCatalog.languages {
                for server in lang.servers {
                    if LanguageServerLocator.isManagedInstalled(server) {
                        managedIDs.insert(server.id)
                    }
                    if let res = LanguageServerLocator.resolve(
                        server: server,
                        override: config.override(for: server.id),
                        environment: env
                    ) {
                        found[server.id] = res
                    }
                }
            }
            return (found, managedIDs)
        }.value
        resolvedByServerID = resolved
        managedServerIDs = managed
        scanning = false
    }
}
