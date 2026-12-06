import Foundation

// The few string operations the Mermaid readers are written with, as the Rust engine has them on `str`: they work on
// Unicode scalars (Rust's `char`), never on Characters, so a mark that combines with a space or a quote does not hide
// it, and every slice keeps the indices of the text it was cut from.

extension Unicode.Scalar {
    /// White_Space, as Rust's `char::is_whitespace`.
    var isWhitespace: Bool {
        if isASCII { return value == 0x20 || (0x09...0x0D).contains(value) }
        return properties.isWhitespace
    }

    /// A letter or a number in any script, as Rust's `char::is_alphanumeric`.
    var isAlphanumeric: Bool {
        if isASCII { return isASCIIAlphanumeric }
        if properties.isAlphabetic { return true }
        switch properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// Alphabetic, as Rust's `char::is_alphabetic`.
    var isAlphabetic: Bool {
        if isASCII { return isASCIILetter }
        return properties.isAlphabetic
    }

    var isASCIIDigit: Bool { value >= 0x30 && value <= 0x39 }
    var isASCIILetter: Bool { (value >= 0x41 && value <= 0x5A) || (value >= 0x61 && value <= 0x7A) }
    var isASCIIAlphanumeric: Bool { isASCIIDigit || isASCIILetter }
}

extension Substring {
    /// Without White_Space at either end.
    func trim() -> Substring { trimStart().trimEnd() }

    func trimStart() -> Substring { trimStart { $0.isWhitespace } }

    func trimEnd() -> Substring { trimEnd { $0.isWhitespace } }

    /// Without the scalars at its start that `drop` picks.
    func trimStart(where drop: (Unicode.Scalar) -> Bool) -> Substring {
        let s = unicodeScalars
        var lo = s.startIndex
        while lo < s.endIndex, drop(s[lo]) { lo = s.index(after: lo) }
        return Substring(s[lo...])
    }

    /// Without the scalars at its end that `drop` picks.
    func trimEnd(where drop: (Unicode.Scalar) -> Bool) -> Substring {
        let s = unicodeScalars
        var hi = s.endIndex
        while hi > s.startIndex {
            let p = s.index(before: hi)
            guard drop(s[p]) else { break }
            hi = p
        }
        return Substring(s[..<hi])
    }

    /// Without every `c` at its start, as Rust's `trim_start_matches`.
    func trimStart(_ c: Unicode.Scalar) -> Substring { trimStart { $0 == c } }

    /// Without every `c` at its end, as Rust's `trim_end_matches`.
    func trimEnd(_ c: Unicode.Scalar) -> Substring { trimEnd { $0 == c } }

    /// Without every repeat of `suffix` at its end.
    func trimEnd(_ suffix: String) -> Substring {
        guard !suffix.isEmpty else { return self }
        var rest = self
        while let shorter = rest.stripSuffix(suffix) { rest = shorter }
        return rest
    }

    func startsWith(_ prefix: String) -> Bool {
        var i = unicodeScalars.startIndex
        for c in prefix.unicodeScalars {
            guard i < unicodeScalars.endIndex, unicodeScalars[i] == c else { return false }
            i = unicodeScalars.index(after: i)
        }
        return true
    }

    func startsWith(where pick: (Unicode.Scalar) -> Bool) -> Bool {
        unicodeScalars.first.map(pick) ?? false
    }

    func endsWith(_ suffix: String) -> Bool { stripSuffix(suffix) != nil }

    func endsWith(where pick: (Unicode.Scalar) -> Bool) -> Bool {
        unicodeScalars.last.map(pick) ?? false
    }

    /// What follows `prefix`, when it starts with it.
    func stripPrefix(_ prefix: String) -> Substring? {
        var i = unicodeScalars.startIndex
        for c in prefix.unicodeScalars {
            guard i < unicodeScalars.endIndex, unicodeScalars[i] == c else { return nil }
            i = unicodeScalars.index(after: i)
        }
        return Substring(unicodeScalars[i...])
    }

    /// What comes before `suffix`, when it ends with it.
    func stripSuffix(_ suffix: String) -> Substring? {
        var i = unicodeScalars.endIndex
        for c in suffix.unicodeScalars.reversed() {
            guard i > unicodeScalars.startIndex else { return nil }
            let p = unicodeScalars.index(before: i)
            guard unicodeScalars[p] == c else { return nil }
            i = p
        }
        return Substring(unicodeScalars[..<i])
    }

    /// Where `c` first stands.
    func find(_ c: Unicode.Scalar) -> String.Index? { unicodeScalars.firstIndex(of: c) }

    func find(where pick: (Unicode.Scalar) -> Bool) -> String.Index? { unicodeScalars.firstIndex(where: pick) }

    /// Where `needle` first starts.
    func find(_ needle: String) -> String.Index? {
        let n = Array(needle.unicodeScalars)
        guard let head = n.first else { return startIndex }
        let s = unicodeScalars
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == head {
                var j = i
                var k = 0
                while k < n.count, j < s.endIndex, s[j] == n[k] {
                    j = s.index(after: j)
                    k += 1
                }
                if k == n.count { return i }
            }
            i = s.index(after: i)
        }
        return nil
    }

    /// Where `c` last stands.
    func rfind(_ c: Unicode.Scalar) -> String.Index? { unicodeScalars.lastIndex(of: c) }

    func rfind(where pick: (Unicode.Scalar) -> Bool) -> String.Index? { unicodeScalars.lastIndex(where: pick) }

    /// Everything before `i`.
    func head(_ i: String.Index) -> Substring { Substring(unicodeScalars[..<i]) }

    /// Everything from `i` on.
    func tail(_ i: String.Index) -> Substring { Substring(unicodeScalars[i...]) }

    /// Everything after the scalar at `i`.
    func after(_ i: String.Index) -> Substring { Substring(unicodeScalars[unicodeScalars.index(after: i)...]) }

    /// Everything from `n` scalars past `i` on.
    func tail(_ i: String.Index, plus n: Int) -> Substring {
        Substring(unicodeScalars[unicodeScalars.index(i, offsetBy: n)...])
    }

    /// The scalars from `a` up to `b`.
    func slice(_ a: String.Index, _ b: String.Index) -> Substring { Substring(unicodeScalars[a..<b]) }

    /// How many scalars stand before `i`.
    func offset(of i: String.Index) -> Int { unicodeScalars.distance(from: unicodeScalars.startIndex, to: i) }

    /// Cut at the first `c`, which goes.
    func splitOnce(_ c: Unicode.Scalar) -> (Substring, Substring)? {
        guard let i = find(c) else { return nil }
        return (head(i), after(i))
    }

    /// Cut at the first scalar `pick` takes, which goes.
    func splitOnce(where pick: (Unicode.Scalar) -> Bool) -> (Substring, Substring)? {
        guard let i = find(where: pick) else { return nil }
        return (head(i), after(i))
    }

    /// Cut at the last scalar `pick` takes, which goes.
    func rsplitOnce(where pick: (Unicode.Scalar) -> Bool) -> (Substring, Substring)? {
        guard let i = rfind(where: pick) else { return nil }
        return (head(i), after(i))
    }

    /// The pieces between the scalars `pick` takes, empty ones too, as Rust's `split`.
    func pieces(where pick: (Unicode.Scalar) -> Bool) -> [Substring] {
        unicodeScalars.split(omittingEmptySubsequences: false, whereSeparator: pick).map { Substring($0) }
    }

    func pieces(_ c: Unicode.Scalar) -> [Substring] { pieces { $0 == c } }

    /// The words between runs of White_Space.
    func words() -> [Substring] {
        unicodeScalars.split(whereSeparator: { $0.isWhitespace }).map { Substring($0) }
    }

    /// With A to Z made a to z, and nothing else changed.
    func asciiLowercased() -> String {
        var out = String.UnicodeScalarView()
        for c in unicodeScalars {
            out.append(c.isASCIILetter && c.value < 0x61 ? Unicode.Scalar(c.value + 0x20) ?? c : c)
        }
        return String(out)
    }

    /// Equal to `other` but for the case of A to Z, scalar by scalar (Rust's `eq_ignore_ascii_case`).
    func equalsIgnoringASCIICase(_ other: String) -> Bool {
        asciiLowercased().unicodeScalars.elementsEqual(other[...].asciiLowercased().unicodeScalars)
    }

    var firstScalar: Unicode.Scalar? { unicodeScalars.first }
    var lastScalar: Unicode.Scalar? { unicodeScalars.last }
    var scalarCount: Int { unicodeScalars.count }

    /// The same scalars, compared as Rust compares strings: scalar by scalar, not by canonical equivalence.
    func sameScalars(_ other: Substring) -> Bool { unicodeScalars.elementsEqual(other.unicodeScalars) }
}

extension String {
    /// The text as a key that tells names apart as Rust tells strings apart: by their scalars, not by canonical
    /// equivalence (so `é` written as one scalar and as two are two names).
    var scalarKey: [Unicode.Scalar] { Array(unicodeScalars) }

    /// Whether the two hold the same scalars, as Rust's `==` on strings.
    func sameScalars(_ other: String) -> Bool { unicodeScalars.elementsEqual(other.unicodeScalars) }

    /// The scalars `a..<b` of an array, as a string.
    init(scalars: ArraySlice<Unicode.Scalar>) {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }

    /// This text with every `target` in it replaced by `replacement`, matched scalar by scalar as Rust's `replace`
    /// matches (so a `"\n"` is found in a `"\r\n"` too). An empty `target` replaces nothing.
    func replacingScalars(_ target: String, with replacement: String) -> String {
        let needle = Array(target.unicodeScalars)
        guard let first = needle.first else { return self }
        let scalars = Array(unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            if scalars[i] == first, i + needle.count <= scalars.count, scalars[i..<(i + needle.count)].elementsEqual(needle) {
                out.append(contentsOf: replacement.unicodeScalars)
                i += needle.count
            } else {
                out.append(scalars[i])
                i += 1
            }
        }
        return String(out)
    }
}

extension Mermaid {
    /// A number as Rust reads one (`f64::from_str`): an optional sign, then digits with a point and an exponent, or
    /// `inf`, `infinity` or `nan`; no hexadecimal, no spaces.
    static func number(_ text: Substring) -> Double? {
        isNumber(text) ? Double(String(text)) : nil
    }

    /// The same in single precision, rounded once from the digits, as Rust reads an `f32`.
    static func float(_ text: Substring) -> Float? {
        isNumber(text) ? Float(String(text)) : nil
    }

    private static func isNumber(_ text: Substring) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return false }
        var i = 0
        if scalars[0] == "+" || scalars[0] == "-" { i = 1 }
        let word = String(scalars: scalars[i...]).lowercased()
        if word == "inf" || word == "infinity" || word == "nan" { return true }
        var digits = 0
        while i < scalars.count, scalars[i].isASCIIDigit {
            i += 1
            digits += 1
        }
        if i < scalars.count, scalars[i] == "." {
            i += 1
            while i < scalars.count, scalars[i].isASCIIDigit {
                i += 1
                digits += 1
            }
        }
        guard digits > 0 else { return false }
        if i < scalars.count, scalars[i] == "e" || scalars[i] == "E" {
            i += 1
            if i < scalars.count, scalars[i] == "+" || scalars[i] == "-" { i += 1 }
            var exponent = 0
            while i < scalars.count, scalars[i].isASCIIDigit {
                i += 1
                exponent += 1
            }
            guard exponent > 0 else { return false }
        }
        return i == scalars.count
    }

    /// A whole number as Rust reads an unsigned one: digits, after an optional `+`.
    static func unsigned(_ text: Substring) -> Int? {
        let digits = text.stripPrefix("+") ?? text
        guard !digits.isEmpty, digits.unicodeScalars.allSatisfy({ $0.isASCIIDigit }) else { return nil }
        return Int(String(digits))
    }

    /// A number as Rust writes an `f64` with `{}`: as short as it reads back, never in exponent form.
    static func display(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-inf" : "inf" }
        if value == value.rounded(), abs(value) < 1e15 {
            let whole = String(Int64(value))
            return value == 0 && value.sign == .minus ? "-0" : whole
        }
        // Swift's shortest digits, moved out of exponent form.
        let text = "\(value)"
        guard let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) else {
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
        let mantissa = text[..<e]
        guard let exponent = Int(text[text.index(after: e)...]) else { return text }
        let negative = mantissa.hasPrefix("-")
        let unsigned = negative ? mantissa.dropFirst() : mantissa[...]
        let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        let whole = String(parts[0])
        let fraction = parts.count > 1 ? String(parts[1]) : ""
        var digits = whole + fraction
        var point = whole.count + exponent
        if point <= 0 {
            digits = String(repeating: "0", count: 1 - point) + digits
            point = 1
        } else if point > digits.count {
            digits += String(repeating: "0", count: point - digits.count)
        }
        var intPart = String(digits.prefix(point))
        var fracPart = String(digits.dropFirst(point))
        while fracPart.hasSuffix("0") { fracPart.removeLast() }
        while intPart.count > 1, intPart.hasPrefix("0") { intPart.removeFirst() }
        return (negative ? "-" : "") + intPart + (fracPart.isEmpty ? "" : "." + fracPart)
    }
}
