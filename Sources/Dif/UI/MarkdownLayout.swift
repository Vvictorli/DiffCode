import AppKit
import ImageIO

extension NSAttributedString.Key {
    /// On characters that take no room: markers the caret is not in.
    static let markdownHidden = NSAttributedString.Key("DifMarkdownHidden")
    /// On a character that stands for something drawn in its place (a `MarkdownBox`).
    static let markdownBox = NSAttributedString.Key("DifMarkdownBox")
    /// On text with a rounded background behind it: code in a line, a key.
    static let markdownChip = NSAttributedString.Key("DifMarkdownChip")
    /// Where a link leads (a String).
    static let markdownLink = NSAttributedString.Key("DifMarkdownLink")
    /// On a line break that is laid out as a space, so that the next source line flows on.
    static let markdownJoin = NSAttributedString.Key("DifMarkdownJoin")
}

extension NSRange {
    init(_ range: Range<Int>) { self.init(location: range.lowerBound, length: range.count) }
}

/// Something drawn in the place of one character.
final class MarkdownBox: NSObject {
    enum Content: Equatable {
        /// Nothing: gives a line whose text is all hidden a place in the layout.
        case anchor
        case image(URL)
        /// A picture that is not shown (it is on the network, or missing): what it is called.
        case placeholder(String)
        /// A badge whose address says what it shows, so it is drawn without asking the network.
        case badge(label: String, message: String, color: UInt32)
        /// An index into the document's tables.
        case table(Int)
    }

    let content: Content
    let size: NSSize

    init(_ content: Content, size: NSSize = .zero) {
        self.content = content
        self.size = size
    }

    /// How far below the baseline it reaches: a small one sits in the line as a word does, a picture stands on it.
    var descent: CGFloat {
        switch content {
        case .badge, .placeholder: return 5
        case .anchor, .image, .table: return 0
        }
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? MarkdownBox else { return false }
        return other.content == content && other.size == size
    }

    override var hash: Int { Int(size.width) &* 31 &+ Int(size.height) }
}

/// How one source line is laid out and what is drawn around its text.
struct MarkdownLineLook: Equatable {
    enum Marker: Equatable {
        /// A bullet, by how deep its list is.
        case bullet(Int)
        case number(String)
        case task(checked: Bool)
    }

    /// Lines next to each other with the same panel share one background.
    enum Panel: Equatable { case code(Int), table(Int), html(Int) }

    /// The height of each of its line fragments, and where the baseline is in it.
    var height: CGFloat
    var baseline: CGFloat
    /// Room above its first fragment and below its last, inside the line's own background.
    var spaceBefore: CGFloat = 0
    var spaceAfter: CGFloat = 0
    /// Room above all of that, outside the background: the line starts something new right under something else.
    var gapBefore: CGFloat = 0
    /// How many of its quote bars carry on from the line above, through that room.
    var quoteBarsAbove = 0
    /// Where its text starts.
    var indent: CGFloat = 0
    /// The left edges of the quote bars it stands behind.
    var quoteBars: [CGFloat] = []
    var marker: Marker?
    /// The left edge of the marker's column.
    var markerX: CGFloat = 0
    var panel: Panel?
    /// The left edge of the panel.
    var panelX: CGFloat = 0
    /// A hairline under the line (the two largest headings).
    var underline = false
    /// A rule across the line, in the place of its text.
    var rule = false
    /// The fragment's height is the font's own (a line of text whose markers hide something taller).
    var collapsed = false
}

/// What of the source is shown as written: the things the selection lies inside.
struct MarkdownReveal: Equatable {
    var selection: Range<Int>?

    func shows(_ range: Range<Int>) -> Bool {
        guard let selection else { return false }
        return range.lowerBound <= selection.lowerBound && selection.upperBound <= range.upperBound
    }
}

/// The pictures of a document: where a reference leads, how large the picture is, and the picture itself.
@MainActor
final class MarkdownImages {
    /// The folder of the document, and of the repository (a path that starts with `/` counts from there).
    var base: URL?
    var root: URL?

    private struct Entry {
        var size: NSSize
        var modified: Date?
        var image: NSImage?
    }

    private static var entries: [String: Entry] = [:]

    /// The file a reference names, if it is a file on this computer that exists.
    func resolve(_ reference: String) -> URL? {
        let trimmed = reference.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !Self.isRemote(trimmed) else { return nil }
        var path = trimmed
        if let cut = path.firstIndex(where: { $0 == "#" || $0 == "?" }) { path = String(path[..<cut]) }
        path = path.removingPercentEncoding ?? path
        let url: URL
        if path.hasPrefix("file://") {
            guard let parsed = URL(string: path) else { return nil }
            url = parsed
        } else if path.hasPrefix("/") {
            guard let root else { return nil }
            url = root.appendingPathComponent(String(path.dropFirst()))
        } else {
            guard let base else { return nil }
            url = base.appendingPathComponent(path)
        }
        let standard = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standard.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return standard
    }

    static func isRemote(_ reference: String) -> Bool {
        let lower = reference.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//") || lower.hasPrefix("data:")
    }

    /// The picture's size in points, read from the start of the file.
    func size(of url: URL) -> NSSize? {
        entry(url)?.size
    }

    func image(at url: URL) -> NSImage? {
        guard var entry = entry(url) else { return nil }
        if let image = entry.image { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        entry.image = image
        Self.entries[url.path] = entry
        return image
    }

    private func entry(_ url: URL) -> Entry? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let entry = Self.entries[url.path], entry.modified == modified { return entry }
        var size: NSSize?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? CGFloat, let height = properties[kCGImagePropertyPixelHeight] as? CGFloat {
            // A picture taken on a 2x screen says so, and is shown at half its pixels.
            let dpi = properties[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
            let scale: CGFloat = dpi >= 143 ? 2 : 1
            size = NSSize(width: width / scale, height: height / scale)
        } else if let image = NSImage(contentsOf: url), image.size.width > 0 {
            // What ImageIO does not read (SVG).
            size = image.size
        }
        guard let size, size.width > 0, size.height > 0 else { return nil }
        if Self.entries.count > 200 { Self.entries.removeAll() }
        let entry = Entry(size: size, modified: modified, image: nil)
        Self.entries[url.path] = entry
        return entry
    }
}

/// A badge whose address holds its text and colour: `…/badge/<label>-<message>-<color>`.
@MainActor
enum MarkdownBadge {
    static func parse(_ address: String) -> (label: String, message: String, color: UInt32)? {
        guard let components = URLComponents(string: address), let host = components.host?.lowercased(),
              host == "img.shields.io" || host == "shields.io" else { return nil }
        let path = components.percentEncodedPath
        guard let range = path.range(of: "/badge/") else { return nil }
        var rest = String(path[range.upperBound...])
        for suffix in [".svg", ".png"] where rest.hasSuffix(suffix) { rest = String(rest.dropLast(suffix.count)) }
        // "-" parts the fields, "--" is a dash, "__" an underscore, "_" a space.
        var fields: [String] = [""]
        let characters = Array(rest)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if character == "-", next == "-" {
                fields[fields.count - 1].append("-")
                index += 2
            } else if character == "_", next == "_" {
                fields[fields.count - 1].append("_")
                index += 2
            } else if character == "-" {
                fields.append("")
                index += 1
            } else {
                fields[fields.count - 1].append(character == "_" ? " " : character)
                index += 1
            }
        }
        fields = fields.map { $0.removingPercentEncoding ?? $0 }
        let label: String, message: String, colorName: String
        switch fields.count {
        case 2: (label, message, colorName) = ("", fields[0], fields[1])
        case 3: (label, message, colorName) = (fields[0], fields[1], fields[2])
        default: return nil
        }
        return (label, message, color(named: colorName))
    }

    private static func color(named name: String) -> UInt32 {
        let named: [String: UInt32] = [
            "brightgreen": 0x44CC11, "green": 0x97CA00, "yellowgreen": 0xA4A61D, "yellow": 0xDFB317, "orange": 0xFE7D37,
            "red": 0xE05D44, "blue": 0x007EC6, "lightgrey": 0x9F9F9F, "lightgray": 0x9F9F9F, "grey": 0x555555, "gray": 0x555555,
            "blueviolet": 0x8A2BE2, "success": 0x44CC11, "important": 0xFE7D37, "critical": 0xE05D44, "informational": 0x007EC6,
            "inactive": 0x9F9F9F, "black": 0x000000, "white": 0xFFFFFF, "purple": 0x800080, "pink": 0xFFC0CB,
        ]
        let lower = name.lowercased()
        if let value = named[lower] { return value }
        var hex = lower
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        if hex.count == 6, let value = UInt32(hex, radix: 16) { return value }
        return 0x9F9F9F
    }

    static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let height: CGFloat = 20
    private static let padding: CGFloat = 6

    static func width(_ text: String) -> CGFloat {
        text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width) + padding * 2
    }

    static func size(label: String, message: String) -> NSSize {
        NSSize(width: width(label) + width(message), height: height)
    }

    static func draw(label: String, message: String, color: UInt32, in rect: NSRect) {
        let labelWidth = width(label)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
        NSColor(srgbRed: 0x55 / 255, green: 0x55 / 255, blue: 0x55 / 255, alpha: 1).setFill()
        NSRect(x: rect.minX, y: rect.minY, width: labelWidth, height: rect.height).fill()
        let fill = NSColor(srgbRed: CGFloat((color >> 16) & 0xFF) / 255, green: CGFloat((color >> 8) & 0xFF) / 255,
                           blue: CGFloat(color & 0xFF) / 255, alpha: 1)
        fill.setFill()
        NSRect(x: rect.minX + labelWidth, y: rect.minY, width: rect.width - labelWidth, height: rect.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        // Light badges (white, yellow) take dark text.
        let luminance = 0.299 * CGFloat((color >> 16) & 0xFF) + 0.587 * CGFloat((color >> 8) & 0xFF) + 0.114 * CGFloat(color & 0xFF)
        let lineHeight = ceil(font.ascender - font.descender)
        func text(_ string: String, x: CGFloat, color: NSColor) {
            guard !string.isEmpty else { return }
            let y = rect.minY + ((rect.height - lineHeight) / 2).rounded()
            (string as NSString).draw(at: NSPoint(x: x + padding, y: y), withAttributes: [.font: font, .foregroundColor: color])
        }
        text(label, x: rect.minX, color: .white)
        text(message, x: rect.minX + labelWidth, color: luminance > 170 ? NSColor(white: 0.2, alpha: 1) : .white)
    }
}
