import AppKit

/// What the keys do in rendered Markdown beyond typing: lists and quotes carry on, markers are taken away as a
/// whole, items move in and out. Every one of them changes the source the way a careful hand would.
extension MarkdownTextView {
    private var text: NSString { string as NSString }

    private func substring(_ range: Range<Int>) -> String {
        range.isEmpty ? "" : text.substring(with: NSRange(range))
    }

    private func caretLine() -> (caret: Int, index: Int, line: MarkdownDocument.Line)? {
        let selection = selectedRange()
        guard selection.length == 0, !document.lines.isEmpty, !hasMarkedText() else { return nil }
        let index = document.lineIndex(at: selection.location)
        return (selection.location, index, document.lines[index])
    }

    /// The markers of a line that carries on `line`: the same quote marks and indentation, the next number,
    /// an empty tick box.
    private func continuation(of line: MarkdownDocument.Line) -> String {
        var result = ""
        for prefix in line.prefixes {
            switch prefix {
            case .quote(let range), .indent(let range):
                result += substring(range)
            case .item(let range, let marker, _, _, _):
                result += substring(range.lowerBound..<marker.lowerBound) + nextMarker(after: prefix)
            }
        }
        return result
    }

    /// The marker of the item after one: the same bullet, or the next number, with the room after it and an
    /// empty tick box if the item had one.
    private func nextMarker(after prefix: MarkdownDocument.Prefix) -> String {
        guard case .item(let range, let marker, let ordered, let number, let task) = prefix else { return "" }
        var result = substring(marker)
        if ordered, let delimiter = result.last { result = "\(number + 1)\(delimiter)" }
        let spaces = substring(marker.upperBound..<(task?.box.lowerBound ?? range.upperBound))
        result += spaces.isEmpty ? " " : spaces
        if task != nil { result += "[ ] " }
        return result
    }

    private func listLevel(_ line: MarkdownDocument.Line) -> Int {
        line.prefixes.filter { if case .quote = $0 { return false } else { return true } }.count
    }

    /// The first line of the item that the line at `index` is inside at list level `level` (0 the outermost).
    private func itemLine(above index: Int, level: Int) -> MarkdownDocument.Line? {
        var current = index - 1
        while current >= 0 {
            let line = document.lines[current]
            defer { current -= 1 }
            if line.kind == .blank, line.prefixes.isEmpty { continue }
            let levels = line.prefixes.filter { if case .quote = $0 { return false } else { return true } }
            guard levels.count > level else { return nil }
            if levels.count == level + 1, case .item = levels[level] { return line }
        }
        return nil
    }

    // MARK: Return

    /// Return. Gives false when a plain line break is all that is wanted.
    /// `staying`: the line carries on what it is in even when it is empty (⇧↩).
    func breakLine(staying: Bool) -> Bool {
        guard isEditable, let (caret, index, line) = caretLine() else { return false }
        let start = line.range.lowerBound, end = line.range.upperBound, textStart = line.textStart
        guard caret >= textStart else { return false }
        let zone = substring(start..<textStart)

        func insert(_ string: String, caretAfter offset: Int? = nil) {
            replace(NSRange(location: caret, length: 0), with: string,
                    select: NSRange(location: caret + (offset ?? (string as NSString).length), length: 0))
        }

        switch line.kind {
        case .fenceOpen(let block):
            let info = document.codeBlocks[block]
            if caret == end, !info.closed, info.flavor == .fenced {
                // The fence is closed at once, and the caret waits between the two.
                let written = substring(textStart..<end)
                let fence = String(written.prefix { $0 == written.first })
                insert("\n" + zone + "\n" + zone + fence, caretAfter: 1 + (zone as NSString).length)
                return true
            }
            insert("\n" + zone)
            return true
        case .code:
            // The next line of code starts under this one.
            let before = substring(textStart..<min(caret, end))
            insert("\n" + zone + String(before.prefix { $0 == " " || $0 == "\t" }))
            return true
        case .fenceClose, .tableHeader, .tableDelimiter, .tableRow, .html:
            guard !zone.isEmpty else { return false }
            insert("\n" + zone)
            return true
        default:
            break
        }

        guard !line.prefixes.isEmpty else { return false }
        if textStart == end, !staying { return leaveContainer(index, line) }
        insert("\n" + continuation(of: line))
        return true
    }

    /// Return in an empty item or an empty quoted line steps out of it by one level.
    private func leaveContainer(_ index: Int, _ line: MarkdownDocument.Line) -> Bool {
        guard let last = line.prefixes.last else { return false }
        let textStart = line.textStart
        var from = last.range.lowerBound
        var replacement = ""
        switch last {
        case .quote:
            break
        case .item:
            // An item inside another becomes the next item of the list around it.
            let level = listLevel(line) - 1
            if level > 0, line.prefixes.count >= 2, case .indent(let outer) = line.prefixes[line.prefixes.count - 2],
               let parent = itemLine(above: index, level: level - 1), let marker = parent.prefixes.last(where: { if case .item = $0 { return true } else { return false } }) {
                from = outer.lowerBound
                replacement = nextMarker(after: marker)
            }
        case .indent(let range):
            // An empty line inside an item starts the next item.
            let level = listLevel(line) - 1
            if let item = itemLine(above: index, level: level), let marker = item.prefixes.last(where: { if case .item = $0 { return true } else { return false } }),
               case .item(let itemRange, let itemMarker, _, _, _) = marker {
                from = range.lowerBound
                replacement = substring(itemRange.lowerBound..<itemMarker.lowerBound) + nextMarker(after: marker)
            }
        }
        // Out of the list or the quote, what is typed next is a paragraph of its own only with an empty line above
        // it: right under a paragraph it would be read as that paragraph going on.
        if replacement.isEmpty, index > 0, case .paragraph = document.lines[index - 1].kind {
            let kept = substring(line.range.lowerBound..<from)
            var trimmed = kept[...]
            while let last = trimmed.last, last == " " || last == "\t" { trimmed = trimmed.dropLast() }
            from = line.range.lowerBound + (String(trimmed) as NSString).length
            replacement = "\n" + kept
        }
        replace(NSRange(location: from, length: textStart - from), with: replacement,
                select: NSRange(location: from + (replacement as NSString).length, length: 0))
        return true
    }

    // MARK: Delete

    /// Delete at the start of a line's text takes away the marker before it, which is not shown as written:
    /// first a tick box, then the bullet or number or quote mark; a line that carries on an item joins the
    /// line above. Gives false when the caret is anywhere else.
    func deleteMarker() -> Bool {
        guard isEditable, let (caret, _, line) = caretLine() else { return false }
        let textStart = line.textStart
        guard caret == textStart, textStart > line.range.lowerBound else { return false }
        var from = line.range.lowerBound
        switch line.prefixes.last {
        case .item(let range, _, _, _, let task)?:
            from = range.lowerBound
            if let task, task.box.lowerBound > range.lowerBound, task.box.upperBound <= textStart { from = task.box.lowerBound }
        case .quote(let range)?:
            from = range.lowerBound
        case .indent?:
            from = max(0, line.range.lowerBound - 1)
        case nil:
            break
        }
        replace(NSRange(location: from, length: textStart - from), with: "", select: NSRange(location: from, length: 0))
        return true
    }

    // MARK: Tab

    /// Tab and ⇧Tab move the items the selection is in one level in or out, with everything inside them; in
    /// code they indent. Gives false when the key is not for a list or for code.
    func shiftLines(outwards: Bool) -> Bool {
        guard isEditable, !document.lines.isEmpty, !hasMarkedText() else { return false }
        let selection = selectedRange()
        let first = document.lineIndex(at: selection.location)
        var last = document.lineIndex(at: NSMaxRange(selection))
        let line = document.lines[first]

        if case .code = line.kind {
            return shiftCode(first...last, outwards: outwards, selection: selection)
        }
        guard case .item? = line.prefixes.last else { return false }
        let position = line.prefixes.count - 1
        let level = listLevel(line) - 1

        // Everything inside the last item moves with it.
        var next = last + 1
        while next < document.lines.count {
            let below = document.lines[next]
            if below.kind == .blank, below.prefixes.count <= position { next += 1; continue }
            guard below.prefixes.count > position, case .indent = below.prefixes[position] else { break }
            last = next
            next += 1
        }

        var edits: [(at: Int, remove: Int, insert: String)] = []
        if outwards {
            guard level > 0, position > 0, case .indent = line.prefixes[position - 1] else { return true }
            for index in first...last {
                let moved = document.lines[index]
                guard moved.prefixes.count >= position, case .indent(let range) = moved.prefixes[position - 1] else { continue }
                edits.append((range.lowerBound, range.count, ""))
            }
        } else {
            // It goes inside the item above it, if there is one at its level.
            guard let above = itemLine(above: first, level: level), listLevel(above) == level + 1,
                  case .item(let range, let marker, _, _, _)? = above.prefixes.last else {
                NSSound.beep()
                return true
            }
            let spaces = String(repeating: " ", count: marker.upperBound - range.lowerBound + 1)
            for index in first...last {
                let moved = document.lines[index]
                guard moved.prefixes.count > position else { continue }
                edits.append((moved.prefixes[position].range.lowerBound, 0, spaces))
            }
        }
        apply(edits, selection: selection)
        return true
    }

    private func shiftCode(_ lines: ClosedRange<Int>, outwards: Bool, selection: NSRange) -> Bool {
        if !outwards, selection.length == 0 {
            replace(selection, with: "    ", select: NSRange(location: selection.location + 4, length: 0))
            return true
        }
        var edits: [(at: Int, remove: Int, insert: String)] = []
        for index in lines {
            let line = document.lines[index]
            guard case .code = line.kind else { continue }
            let start = line.textStart
            if outwards {
                var count = 0
                while count < 4, start + count < line.range.upperBound, text.character(at: start + count) == 0x20 { count += 1 }
                if count == 0, start < line.range.upperBound, text.character(at: start) == 0x09 { count = 1 }
                if count > 0 { edits.append((start, count, "")) }
            } else if start < line.range.upperBound {
                edits.append((start, 0, "    "))
            }
        }
        apply(edits, selection: selection)
        return true
    }

    /// Makes several changes as one, the selection moving with the text it is in.
    private func apply(_ edits: [(at: Int, remove: Int, insert: String)], selection: NSRange) {
        guard let first = edits.map(\.at).min(), let last = edits.map({ $0.at + $0.remove }).max() else { return }
        let result = NSMutableString(string: text.substring(with: NSRange(location: first, length: last - first)))
        var start = selection.location, end = NSMaxRange(selection)
        for edit in edits.sorted(by: { $0.at > $1.at }) {
            result.replaceCharacters(in: NSRange(location: edit.at - first, length: edit.remove), with: edit.insert)
            let delta = (edit.insert as NSString).length - edit.remove
            func moved(_ offset: Int) -> Int {
                if offset <= edit.at { return offset }
                if offset >= edit.at + edit.remove { return offset + delta }
                return edit.at
            }
            // An insertion at the caret pushes it along.
            start = edit.remove == 0 && start == edit.at ? start + delta : moved(start)
            end = edit.remove == 0 && end == edit.at ? end + delta : moved(end)
        }
        replace(NSRange(location: first, length: last - first), with: result as String,
                select: NSRange(location: start, length: max(0, end - start)))
    }

    // MARK: Emphasis

    /// Puts `marker` around the selection, or takes it away when the selection is inside such a span already.
    /// With the caret at the end of what such a span holds, the caret steps out of it instead: the key that began
    /// bold ends it, and what is typed next is plain, as in a word processor.
    func toggle(_ kind: MarkdownDocument.Span.Kind, marker: String) {
        guard isEditable, !hasMarkedText() else { return }
        let selection = selectedRange()
        let range = selection.location..<NSMaxRange(selection)
        let length = (marker as NSString).length
        if let span = document.spans.last(where: {
            $0.kind == kind && !$0.open.isEmpty && $0.range.lowerBound <= range.lowerBound && range.upperBound <= $0.range.upperBound
        }) {
            if range.isEmpty, !span.content.isEmpty, range.lowerBound == span.content.upperBound {
                setSelectedRange(NSRange(location: span.range.upperBound, length: 0))
                return
            }
            let content = substring(span.content)
            let location = min(max(span.range.lowerBound, selection.location - span.open.count), span.range.lowerBound + (content as NSString).length)
            let kept = min(selection.length, span.range.lowerBound + (content as NSString).length - location)
            replace(NSRange(span.range), with: content, select: NSRange(location: location, length: max(0, kept)))
            return
        }
        // A pair just put in, with nothing in it yet, comes out again.
        let all = text
        let (before, after) = (selection.location - length, selection.location + length)
        let caret = selection.location
        let inMarker = document.spans.contains {
            ($0.open.lowerBound < caret && caret < $0.open.upperBound) || ($0.close.lowerBound < caret && caret < $0.close.upperBound)
        }
        if range.isEmpty, !inMarker, length > 0, before >= 0, after <= all.length,
           all.substring(with: NSRange(location: before, length: length)) == marker,
           all.substring(with: NSRange(location: selection.location, length: length)) == marker {
            let sign = (marker as NSString).character(at: 0)
            if (before == 0 || all.character(at: before - 1) != sign) && (after == all.length || all.character(at: after) != sign) {
                replace(NSRange(location: before, length: length * 2), with: "", select: NSRange(location: before, length: 0))
                return
            }
        }
        let inner = text.substring(with: selection)
        replace(selection, with: marker + inner + marker, select: NSRange(location: selection.location + length, length: selection.length))
    }

    /// A marker typed over a selection goes around it.
    func wrapSelection(typing string: String) -> Bool {
        guard isEditable, !hasMarkedText(), ["*", "_", "`", "~"].contains(string) else { return false }
        let selection = selectedRange()
        guard selection.length > 0 else { return false }
        let inner = text.substring(with: selection)
        guard !inner.contains("\n") else { return false }
        replace(selection, with: string + inner + string, select: NSRange(location: selection.location + 1, length: selection.length))
        return true
    }

    /// Pictures pasted or dropped: picture files, or a picture itself (a screenshot) when there is no text with it, go
    /// where `MarkdownAssets` puts them, and the Markdown that shows them goes in at `location` (the selection when
    /// nil). Returns whether there were pictures to put in.
    func insertPictures(from pasteboard: NSPasteboard, at location: Int? = nil) -> Bool {
        guard isEditable, !hasMarkedText(), let folder = images.base else { return false }
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        var png: Data?
        if files.isEmpty, pasteboard.string(forType: .string) == nil {
            if let data = pasteboard.data(forType: .png) {
                png = data
            } else if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation {
                png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            }
        }
        // Other files are not pictures to show: they go in as what the text view makes of them.
        guard png != nil || (!files.isEmpty && files.allSatisfy(MarkdownAssets.isPicture)),
              let markdown = MarkdownAssets.place(files: files, png: png, folder: folder, root: images.root) else { return false }
        let range = location.map { NSRange(location: $0, length: 0) } ?? selectedRange()
        replace(range, with: markdown, select: NSRange(location: range.location + (markdown as NSString).length, length: 0))
        return true
    }

    /// An address pasted over selected words makes them a link to it.
    func pasteLink() -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        let selection = selectedRange()
        guard selection.length > 0, let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              Self.isAddress(pasted) else { return false }
        let inner = text.substring(with: selection)
        guard !inner.contains("\n"), !Self.isAddress(inner.trimmingCharacters(in: .whitespaces)) else { return false }
        // Not inside code, where it would be text.
        if document.spans.contains(where: { $0.kind == .code && $0.range.lowerBound <= selection.location && NSMaxRange(selection) <= $0.range.upperBound }) {
            return false
        }
        let index = document.lineIndex(at: selection.location)
        if case .code = document.lines[index].kind { return false }
        let link = "[" + inner + "](" + pasted + ")"
        replace(selection, with: link, select: NSRange(location: selection.location + (link as NSString).length, length: 0))
        return true
    }

    private static func isAddress(_ string: String) -> Bool {
        let lower = string.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://"), string.count > 10 else { return false }
        return !string.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" })
    }
}
