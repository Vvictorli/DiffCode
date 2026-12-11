import AppKit
import SwiftUI

struct SymbolChooserItem: Identifiable, Equatable {
    let id: String
    let location: DefinitionLocation
    let symbolName: String
    let displayPath: String
    let lineNumber: Int

    var shortLocation: String {
        let base = "\(displayPath):\(lineNumber)"
        guard base.count > 44 else { return base }
        return "…" + String(base.suffix(43))
    }
}

struct SymbolChooserState: Equatable {
    let id = UUID()
    let kind: DefinitionNavigation.Kind
    let symbolName: String
    let items: [SymbolChooserItem]
    let anchor: CGRect
    let onSelect: (DefinitionLocation) -> Void

    static func == (lhs: SymbolChooserState, rhs: SymbolChooserState) -> Bool {
        lhs.id == rhs.id
    }
}

/// IDEA-style floating inline chooser anchored directly under the clicked line/gutter icon.
/// Single click (or Enter) jumps immediately; supports live keyword filtering, ↑/↓ navigation, and Esc to close.
struct SymbolChooserPopup: View {
    let state: SymbolChooserState
    let containerSize: CGSize
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var hoveredID: String?
    @State private var focusToken = 1

    private var filtered: [SymbolChooserItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return state.items }
        return state.items.filter {
            $0.symbolName.lowercased().contains(needle) || $0.displayPath.lowercased().contains(needle)
        }
    }

    private var headerTitle: String {
        let target = state.symbolName.isEmpty ? L("symbol", "符号") : state.symbolName
        switch state.kind {
        case .implementation:
            return L("Choose Implementation of \(target)", "选择 \(target) 的实现")
        case .reference:
            return L("Usages of \(target)", "\(target) 的引用")
        case .definition:
            return L("Choose Definition of \(target)", "选择 \(target) 的定义")
        }
    }

    var body: some View {
        let items = filtered
        let popupWidth = min(max(UI.s(460), min(UI.s(640), containerSize.width - 32)), max(UI.s(300), containerSize.width - 24))
        let rowH = UI.s(28)
        let listHeight = min(UI.s(280), max(rowH * 1.5, CGFloat(max(1, items.count)) * rowH + 10))
        let totalHeight = UI.s(36) + listHeight + 2

        let belowY = state.anchor.maxY + 4
        let fitsBelow = belowY + totalHeight <= containerSize.height - 12
        let topY = fitsBelow
            ? max(8, belowY)
            : max(8, state.anchor.minY - totalHeight - 4)
        let leftX = min(max(12, state.anchor.minX), max(12, containerSize.width - popupWidth - 12))

        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(headerTitle)
                        .font(.ui(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.difText)
                        .lineLimit(1)
                    Text(L("(\(items.count) found)", "（共 \(items.count) 处）"))
                        .font(.ui(size: 11.5))
                        .foregroundStyle(Color.difText3)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.ui(size: 10.5))
                            .foregroundStyle(Color.difText3)
                        SearchField(
                            text: $query,
                            placeholder: L("Filter…", "输入关键词筛选…"),
                            font: .systemFont(ofSize: 11.5 * UI.scale),
                            focusToken: focusToken,
                            onMove: { delta in moveSelection(delta, count: items.count) },
                            onSubmit: { confirmSelection(items) },
                            onCancel: { onDismiss() }
                        )
                    }
                    .padding(.horizontal, 6)
                    .frame(width: UI.s(155), height: UI.s(22))
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.difWindow.opacity(0.85)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.difHairline, lineWidth: 1))
                }
                .padding(.horizontal, 12)
                .frame(height: UI.s(36))
                .background(Color.difSidebar.opacity(0.65))

                Rectangle().fill(Color.difHairline).frame(height: 1)

                if items.isEmpty {
                    Text(L("No matching entries", "没有匹配项"))
                        .font(.ui(size: 12))
                        .foregroundStyle(Color.difText3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(height: listHeight)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    chooserRow(item, isSelected: index == selectedIndex)
                                        .id(item.id)
                                        .onTapGesture {
                                            onDismiss()
                                            state.onSelect(item.location)
                                        }
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                        }
                        .frame(height: listHeight)
                        .onChange(of: selectedIndex) { _, idx in
                            if items.indices.contains(idx) {
                                withAnimation(.easeOut(duration: 0.1)) {
                                    proxy.scrollTo(items[idx].id)
                                }
                            }
                        }
                    }
                }
            }
            .frame(width: popupWidth)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.difElevated))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.difHairline, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: Color.black.opacity(0.42), radius: 18, y: 8)
            .offset(x: leftX, y: topY)
        }
        .onChange(of: query) { _, _ in selectedIndex = 0 }
        .onAppear { selectedIndex = 0 }
    }

    private func chooserRow(_ item: SymbolChooserItem, isSelected: Bool) -> some View {
        let hovering = hoveredID == item.id
        return HStack(spacing: 8) {
            JavaKindBadge(name: item.location.url.lastPathComponent, fileURL: item.location.url)
            Text(item.symbolName)
                .font(.ui(size: 12.5, weight: isSelected ? .medium : .regular))
                .foregroundStyle(Color.difText)
                .lineLimit(1)
            Spacer(minLength: 10)
            Text(item.shortLocation)
                .font(.ui(size: 11.5))
                .foregroundStyle(isSelected ? Color.difText2 : Color.difText3)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(height: UI.s(26))
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.difSelection : (hovering ? Color.difHover : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hoveredID = $0 ? item.id : nil }
        .help("\(item.displayPath):\(item.lineNumber)")
    }

    private func moveSelection(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func confirmSelection(_ items: [SymbolChooserItem]) {
        guard items.indices.contains(selectedIndex) else { return }
        let chosen = items[selectedIndex].location
        onDismiss()
        state.onSelect(chosen)
    }
}
