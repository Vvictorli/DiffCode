import Foundation

/// Lightweight, zero-latency scanner for Java interface/abstract declarations so gutter implementation
/// arrows and file-tab badges show immediately without waiting for LSP project import.
enum JavaSymbolScanner {
    private final class InterfaceCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [URL: Bool] = [:]

        func get(_ url: URL) -> Bool? {
            lock.lock(); defer { lock.unlock() }
            return values[url]
        }

        func set(_ url: URL, value: Bool) {
            lock.lock(); defer { lock.unlock() }
            if values.count > 512 { values.removeAll() }
            values[url] = value
        }
    }

    private static let cache = InterfaceCache()

    static func isInterfaceFile(_ url: URL) -> Bool {
        let key = url.standardizedFileURL
        if let cached = cache.get(key) { return cached }

        let result: Bool
        if let handle = try? FileHandle(forReadingFrom: key) {
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: 8192)) ?? Data()
            let text = String(decoding: data, as: UTF8.self)
            result = containsInterfaceDeclaration(text)
        } else {
            result = false
        }

        cache.set(key, value: result)
        return result
    }

    static func containsInterfaceDeclaration(_ text: String) -> Bool {
        let stripped = stripCommentsAndStrings(text)
        return stripped.range(of: #"\binterface\s+[A-Za-z_$][A-Za-z0-9_$]*"#, options: .regularExpression) != nil
    }

    /// Returns `[0-based line: UTF-16 column of symbol name]` for interface/abstract type declarations
    /// and interface / abstract methods that can have implementations.
    static func implementationMarkers(in lines: [String]) -> [Int: Int] {
        var markers: [Int: Int] = [:]
        var inBlockComment = false
        var braceDepth = 0
        // Stack of (braceDepthWhereBodyStarts, isInterface, isAbstractClass)
        var typeStack: [(depth: Int, isInterface: Bool, isAbstract: Bool)] = []
        var pendingType: (isInterface: Bool, isAbstract: Bool)?

        for (lineIndex, rawLine) in lines.enumerated() {
            let cleaned = stripLine(rawLine, inBlockComment: &inBlockComment)
            let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
            let nsLine = rawLine as NSString

            if !trimmed.isEmpty {
                // 1. Detect `interface Name` or `abstract class Name`
                if let match = firstMatch(#"(?<!@)\binterface\s+([A-Za-z_$][A-Za-z0-9_$]*)"#, in: cleaned) {
                    let name = (cleaned as NSString).substring(with: match.range(at: 1))
                    if let col = utf16Column(of: name, near: match.range(at: 1).location, in: nsLine) {
                        markers[lineIndex] = col
                    }
                    pendingType = (true, false)
                } else if let match = firstMatch(#"\babstract\s+class\s+([A-Za-z_$][A-Za-z0-9_$]*)"#, in: cleaned) {
                    let name = (cleaned as NSString).substring(with: match.range(at: 1))
                    if let col = utf16Column(of: name, near: match.range(at: 1).location, in: nsLine) {
                        markers[lineIndex] = col
                    }
                    pendingType = (false, true)
                } else if let match = firstMatch(#"\b(?:class|enum|record)\s+([A-Za-z_$][A-Za-z0-9_$]*)"#, in: cleaned) {
                    _ = match
                    pendingType = (false, false)
                } else if let current = typeStack.last, braceDepth == current.depth {
                    // Inside a top-level body of an interface or abstract class
                    let canBeOverridden: Bool
                    if current.isInterface {
                        let isStaticOrPrivate = trimmed.hasPrefix("static ") || trimmed.contains(" static ")
                            || trimmed.hasPrefix("private ") || trimmed.contains(" private ")
                        canBeOverridden = !isStaticOrPrivate && !trimmed.hasPrefix("@")
                    } else if current.isAbstract {
                        canBeOverridden = trimmed.range(of: #"\babstract\b"#, options: .regularExpression) != nil
                    } else {
                        canBeOverridden = false
                    }

                    if canBeOverridden, let methodCol = methodNameColumn(in: cleaned, raw: nsLine) {
                        markers[lineIndex] = methodCol
                    }
                }
            }

            // Track braces after scanning the line
            for ch in cleaned {
                if ch == "{" {
                    braceDepth += 1
                    if let pending = pendingType {
                        typeStack.append((braceDepth, pending.isInterface, pending.isAbstract))
                        pendingType = nil
                    }
                } else if ch == "}" {
                    while let last = typeStack.last, last.depth == braceDepth {
                        typeStack.removeLast()
                    }
                    braceDepth = max(0, braceDepth - 1)
                }
            }
        }
        return markers
    }

    private static let nonMethodKeywords: Set<String> = [
        "if", "for", "while", "switch", "catch", "synchronized", "return", "throw", "new", "super", "this"
    ]

    private static func methodNameColumn(in cleaned: String, raw: NSString) -> Int? {
        // Ignore annotations like `@RequestMapping(...)` when they are the whole line
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("@") else { return nil }
        // Match `<returnType> <methodName>(` — exclude assignments `=` before `(`
        guard let paren = cleaned.firstIndex(of: "(") else { return nil }
        let beforeParen = String(cleaned[..<paren])
        if beforeParen.contains("=") { return nil }
        guard let match = firstMatch(#"(?:^|[\s>\]])([A-Za-z_$][A-Za-z0-9_$]*)\s*$"#, in: beforeParen) else { return nil }
        let nameRange = match.range(at: 1)
        let name = (beforeParen as NSString).substring(with: nameRange)
        guard !nonMethodKeywords.contains(name) else { return nil }
        // Must have a return type token before the method name (not a bare constructor or call)
        let prefix = (beforeParen as NSString).substring(to: nameRange.location).trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty else { return nil }
        return utf16Column(of: name, near: nameRange.location, in: raw)
    }

    private static func utf16Column(of token: String, near hint: Int, in raw: NSString) -> Int? {
        let searchStart = max(0, min(raw.length, hint - 4))
        let range = raw.range(of: token, options: [], range: NSRange(location: searchStart, length: raw.length - searchStart))
        if range.location != NSNotFound { return range.location }
        let fallback = raw.range(of: token)
        return fallback.location != NSNotFound ? fallback.location : nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    /// Replaces comments and string/char literals with spaces while preserving UTF-16 column alignment.
    private static func stripLine(_ line: String, inBlockComment: inout Bool) -> String {
        let chars = Array(line)
        var out = Array<Character>(repeating: " ", count: chars.count)
        var i = 0
        var inString = false
        var inChar = false
        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
            if inBlockComment {
                if c == "*" && next == "/" {
                    inBlockComment = false
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            if inString {
                if c == "\\" { i += 2; continue }
                if c == "\"" { inString = false }
                i += 1
                continue
            }
            if inChar {
                if c == "\\" { i += 2; continue }
                if c == "'" { inChar = false }
                i += 1
                continue
            }
            if c == "/" && next == "/" { break }
            if c == "/" && next == "*" {
                inBlockComment = true
                i += 2
                continue
            }
            if c == "\"" { inString = true; i += 1; continue }
            if c == "'" { inChar = true; i += 1; continue }
            out[i] = c
            i += 1
        }
        return String(out)
    }

    private static func stripCommentsAndStrings(_ text: String) -> String {
        var inBlock = false
        return text.components(separatedBy: .newlines).map { stripLine($0, inBlockComment: &inBlock) }.joined(separator: "\n")
    }
}
