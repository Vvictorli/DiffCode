import AppKit

/// The colours rendered Markdown is drawn in, taken from the scheme in use.
struct MarkdownTheme {
    let revision: Int
    let isDark: Bool
    let background: NSColor
    let text: NSColor
    let secondary: NSColor
    let tertiary: NSColor
    let accent: NSColor
    /// Behind a code block, and behind code in a line.
    let codeBackground: NSColor
    let chipBackground: NSColor
    let border: NSColor
    let hairline: NSColor
    let quoteBar: NSColor
    let tableHeader: NSColor
    let tableStripe: NSColor
    let selection: NSColor
    /// In `TokenKind` order.
    let syntax: [NSColor]
    /// The bars beside what changed, as in the diff: added, modified, deleted.
    let added: NSColor
    let modified: NSColor
    let deleted: NSColor
    let searchMatch: NSColor
    let searchCurrent: NSColor

    @MainActor
    init(dark: Bool, library: ThemeLibrary = .shared) {
        let colors = library.spec.side(dark: dark)
        func c(_ slot: ThemeSlot) -> NSColor { NSColor(rgba: colors[slot]) }
        revision = library.revision
        isDark = dark
        background = c(.window)
        text = c(.editorText)
        secondary = c(.textSecondary)
        tertiary = c(.textTertiary)
        accent = c(.accent)
        codeBackground = text.withAlphaComponent(dark ? 0.065 : 0.045)
        chipBackground = text.withAlphaComponent(dark ? 0.11 : 0.075)
        border = text.withAlphaComponent(dark ? 0.16 : 0.14)
        hairline = text.withAlphaComponent(dark ? 0.11 : 0.1)
        quoteBar = text.withAlphaComponent(dark ? 0.22 : 0.18)
        tableHeader = text.withAlphaComponent(dark ? 0.07 : 0.05)
        tableStripe = text.withAlphaComponent(dark ? 0.03 : 0.022)
        selection = c(.editorSelection)
        syntax = [ThemeSlot.editorText, .keyword, .string, .comment, .number, .annotation, .function, .constant, .tag, .attribute].map(c)
        added = c(.addedMark)
        modified = c(.modifiedMark)
        deleted = c(.deletedMark)
        searchMatch = c(.searchMatch)
        searchCurrent = c(.searchCurrent)
    }
}

/// The faces and measures of rendered Markdown, all derived from one size.
struct MarkdownMetrics: Equatable {
    /// The size of running text.
    let base: CGFloat
    let body: NSFont
    let mono: NSFont
    /// The height of a line of running text, of a line of code, and of an empty line between blocks.
    let lineHeight: CGFloat
    let codeLineHeight: CGFloat
    let blankHeight: CGFloat
    /// How far a list item's text stands from its marker's left edge, and a quote's from its bar.
    let listIndent: CGFloat
    let quoteIndent: CGFloat
    /// The padding inside a code block: at its sides, and above and below (the height of a hidden fence).
    let codePadding: CGFloat
    let fenceHeight: CGFloat
    /// The widest the text gets, however wide the window is.
    let maxWidth: CGFloat

    init(codeSize: CGFloat, codeFamily: String?) {
        base = (codeSize + 3).rounded()
        body = NSFont.systemFont(ofSize: base)
        mono = MonospaceFonts.font(family: codeFamily, size: (base * 0.87).rounded())
        lineHeight = (base * 1.62).rounded()
        codeLineHeight = (mono.pointSize * 1.55).rounded()
        blankHeight = (base * 0.9).rounded()
        listIndent = (base * 1.7).rounded()
        quoteIndent = (base * 1.15).rounded()
        codePadding = (base * 0.85).rounded()
        fenceHeight = (base * 0.65).rounded()
        maxWidth = (base * 54).rounded()
    }

    static func == (a: MarkdownMetrics, b: MarkdownMetrics) -> Bool { a.base == b.base && a.mono.fontName == b.mono.fontName }

    func headingSize(_ level: Int) -> CGFloat {
        let factors: [CGFloat] = [1.85, 1.5, 1.25, 1.1, 1.0, 0.92]
        return (base * factors[max(1, min(6, level)) - 1]).rounded()
    }

    func headingFont(_ level: Int) -> NSFont {
        NSFont.systemFont(ofSize: headingSize(level), weight: level <= 2 ? .bold : .semibold)
    }

    func headingLineHeight(_ level: Int) -> CGFloat { (headingSize(level) * 1.4).rounded() }
}

/// Bold, italic and monospace versions of a face, kept so that restyling a line does not look them up again.
@MainActor
enum MarkdownFonts {
    private static var cache: [String: NSFont] = [:]

    static func variant(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        guard bold || italic else { return font }
        let key = "\(font.fontName)|\(font.pointSize)|\(bold)|\(italic)"
        if let cached = cache[key] { return cached }
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        var result = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
        // A face without a bold of its own (some code faces): the font manager may still find one.
        if bold, !result.fontDescriptor.symbolicTraits.contains(.bold) {
            result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask)
        }
        if cache.count > 400 { cache.removeAll() }
        cache[key] = result
        return result
    }

    static func resized(_ font: NSFont, to size: CGFloat) -> NSFont {
        guard abs(font.pointSize - size) > 0.01 else { return font }
        let key = "\(font.fontName)|size|\(size)"
        if let cached = cache[key] { return cached }
        let result = NSFont(descriptor: font.fontDescriptor, size: size) ?? font
        cache[key] = result
        return result
    }
}

extension LanguageSpec {
    /// The language a code fence names (`swift`, `js`, `c++`…), by the names people write there.
    static func named(_ name: String) -> LanguageSpec {
        let aliases: [String: String] = [
            "javascript": "js", "typescript": "ts", "node": "js", "python": "py", "python3": "py", "kotlin": "kt", "rust": "rs",
            "ruby": "rb", "shell": "sh", "bash": "sh", "zsh": "sh", "console": "sh", "terminal": "sh", "shellscript": "sh",
            "c++": "cpp", "cxx": "cpp", "objective-c": "m", "objc": "m", "objectivec": "m", "csharp": "cs", "c#": "cs",
            "golang": "go", "yml": "yaml", "jsonc": "json", "html": "html", "markdown": "md", "protobuf": "proto",
            "dockerfile": "sh", "makefile": "sh", "make": "sh", "gradle": "gradle", "plist": "xml", "svg": "xml", "vue": "vue",
            "scss": "scss", "less": "less", "tsx": "tsx", "jsx": "jsx", "patch": "diff",
        ]
        let lower = name.lowercased()
        guard !lower.isEmpty else { return .plain }
        return detect(path: "x." + (aliases[lower] ?? lower))
    }
}
