import SwiftUI

struct FileMaskControl: View {
    @Binding var text: String
    @Binding var isEnabled: Bool
    private static let presets = ["*", "*.java", "*.kt", "*.xml", "*.json", "*.yaml, *.yml", "*.properties",
                                  "*.md", "*.txt", "*.js, *.ts", "*.vue", "*.html", "*.css", "*.py",
                                  "*.swift", "*.sql", "*.sh", "*.toml", "*.log"]

    var body: some View {
        HStack(spacing: 8) {
            Toggle(L("File types", "文件类型"), isOn: $isEnabled)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.ui(size: 12))
                .foregroundStyle(Color.difText2)
                .fixedSize()
            HStack(spacing: 0) {
                SearchField(text: $text, placeholder: L("All types", "全部类型"),
                            font: .systemFont(ofSize: 12 * UI.scale), focusToken: nil)
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                Menu {
                    ForEach(Self.presets, id: \.self) { pattern in
                        Button {
                            text = pattern == "*" ? "" : pattern
                        } label: {
                            if text == pattern || (text.isEmpty && pattern == "*") {
                                Label(pattern == "*" ? L("All types", "全部类型") : pattern, systemImage: "checkmark")
                            } else {
                                Text(pattern == "*" ? L("All types", "全部类型") : pattern)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.ui(size: 10, weight: .semibold))
                        .foregroundStyle(Color.difText3)
                        .frame(width: UI.s(24), height: UI.s(24))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L("Choose file types", "选择文件类型"))
            }
            .frame(width: UI.s(220), height: UI.s(28))
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.difChip))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.difHairline, lineWidth: 1))
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.5)
            .help(L("Patterns separated by commas, e.g. *.java, *.xml", "多个条件用逗号分隔，例如 *.java, *.xml"))
        }
    }
}
