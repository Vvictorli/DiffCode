import SwiftUI

struct AISettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var revealKey = false
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?
    @State private var testResult: TestOutcome?

    private enum TestOutcome {
        case success(String)
        case failure(String)
    }

    private var controlWidth: CGFloat { UI.s(250) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
            testing = false
        }
    }

    private var content: some View {
        let config = store.settings.aiCommit
        return VStack(alignment: .leading, spacing: 14) {
            row(L("Provider", "厂商")) {
                Picker("", selection: Binding(
                    get: { store.settings.aiCommit.provider },
                    set: { next in
                        store.settings.aiCommit.switchProvider(to: next)
                        store.settings.save()
                        testResult = nil
                    }
                )) {
                    ForEach(AIProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                .labelsHidden()
                .frame(width: controlWidth, alignment: .trailing)
            }

            row(L("API URL", "API 地址")) {
                styledField {
                    TextField(
                        config.provider.defaultBaseURL.isEmpty ? "https://api.example.com/v1" : config.provider.defaultBaseURL,
                        text: binding(\.baseURL)
                    )
                    .textFieldStyle(.plain)
                    .font(.ui(size: 12.5))
                }
            }

            row("API Key") {
                styledField {
                    HStack(spacing: 6) {
                        Group {
                            if revealKey {
                                TextField(keyPlaceholder(for: config), text: binding(\.apiKey))
                            } else {
                                SecureField(keyPlaceholder(for: config), text: binding(\.apiKey))
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.ui(size: 12.5))

                        Button { revealKey.toggle() } label: {
                            Image(systemName: revealKey ? "eye.slash" : "eye")
                                .font(.ui(size: 11.5))
                                .foregroundStyle(Color.difText3)
                                .frame(width: UI.s(18), height: UI.s(18))
                        }
                        .buttonStyle(.plain)
                        .help(revealKey ? L("Hide API key", "隐藏 API Key") : L("Show API key", "显示 API Key"))
                    }
                }
            }

            row(L("Model", "模型")) {
                styledField {
                    HStack(spacing: 4) {
                        TextField(
                            config.provider.defaultModel.isEmpty ? "gpt-4o-mini" : config.provider.defaultModel,
                            text: binding(\.model)
                        )
                        .textFieldStyle(.plain)
                        .font(.ui(size: 12.5))

                        if !config.provider.suggestedModels.isEmpty {
                            Menu {
                                ForEach(config.provider.suggestedModels, id: \.self) { model in
                                    Button(model) {
                                        store.settings.aiCommit.model = model
                                        store.settings.save()
                                        testResult = nil
                                    }
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.ui(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.difText3)
                                    .frame(width: UI.s(18), height: UI.s(18))
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help(L("Suggested models", "常用模型"))
                        }
                    }
                }
            }

            Rectangle().fill(Color.difHairline).frame(height: 1)

            row(L("Language", "生成语言")) {
                Picker("", selection: binding(\.language)) {
                    ForEach(AICommitLanguage.allCases) { lang in
                        Text(lang.title).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: controlWidth, alignment: .trailing)
            }

            row(L("Format", "提交格式")) {
                Picker("", selection: binding(\.style)) {
                    ForEach(AICommitStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .labelsHidden()
                .frame(width: controlWidth, alignment: .trailing)
            }

            row(L("Custom prompt", "自定义提示词")) {
                styledField {
                    TextField(L("Optional (blank uses built-in)", "可选（留空使用内置提示词）"), text: binding(\.customPrompt))
                        .textFieldStyle(.plain)
                        .font(.ui(size: 12.5))
                }
            }

            Rectangle().fill(Color.difHairline).frame(height: 1)

            HStack(spacing: 10) {
                testStatusView
                Spacer(minLength: 8)
                BannerButton(
                    title: testing ? L("Cancel", "取消") : L("Test Connection", "测试连接"),
                    prominent: !testing
                ) {
                    if testing {
                        testTask?.cancel()
                        testTask = nil
                        testing = false
                    } else {
                        runTest()
                    }
                }
            }

            if case .failure(let message) = testResult {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.ui(size: 11.5))
                    .foregroundStyle(Color.difRemoved)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.difRemoved.opacity(0.08)))
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private var testStatusView: some View {
        if testing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.75)
                Text(L("Testing connection…", "正在测试连接…"))
                    .font(.ui(size: 12))
                    .foregroundStyle(Color.difText2)
            }
        } else if case .success(let summary) = testResult {
            Label(summary, systemImage: "checkmark.circle.fill")
                .font(.ui(size: 12))
                .foregroundStyle(Color.difAdded)
                .lineLimit(1)
        } else {
            Text(L("Used by the ✨ button next to Commit", "用于提交按钮旁的 ✨ 一键生成提交说明"))
                .font(.ui(size: 11.5))
                .foregroundStyle(Color.difText3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func runTest() {
        let config = store.settings.aiCommit
        testTask?.cancel()
        testing = true
        testResult = nil
        testTask = Task { @MainActor in
            do {
                let result = try await AICommitClient.testConnection(config: config)
                guard !Task.isCancelled else { return }
                testing = false
                testResult = .success(L("Connected (\(result.latencyMs) ms)", "连接成功（\(result.latencyMs) ms）"))
            } catch is CancellationError {
                testing = false
            } catch {
                guard !Task.isCancelled else { return }
                testing = false
                testResult = .failure(error.localizedDescription)
            }
        }
    }

    private func keyPlaceholder(for config: AICommitConfig) -> String {
        (!config.provider.requiresAPIKey || config.isLocalEndpoint)
            ? L("Optional for local endpoints", "本地服务可留空")
            : "sk-..."
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<AICommitConfig, Value>) -> Binding<Value> {
        Binding(
            get: { store.settings.aiCommit[keyPath: keyPath] },
            set: { newValue in
                store.settings.aiCommit[keyPath: keyPath] = newValue
                store.settings.save()
                testResult = nil
            }
        )
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.ui(size: 13)).foregroundStyle(Color.difText2)
            Spacer(minLength: 8)
            content()
        }
    }

    private func styledField<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 8)
            .frame(width: controlWidth, height: UI.s(28), alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.difChip))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.difHairline, lineWidth: 1))
    }
}
