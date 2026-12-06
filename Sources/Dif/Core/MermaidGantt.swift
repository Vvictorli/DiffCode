import CoreGraphics
import Foundation

// Gantt charts: tasks in sections along a dated axis, each from a date or after other tasks, for a duration or until a
// date or another task; done, active, critical and milestone tasks; days left out (`excludes`); a title. Dates are
// read in the chart's `dateFormat` and the axis is written in its `axisFormat`, as Mermaid does, all in universal
// time, with the calendar worked out here (not by Foundation), as the Rust port `mermaid/gantt.rs` does.

extension Mermaid {
    enum Gantt {
        static let second: Double = 1000
        static let minute: Double = 60 * second
        static let hour: Double = 60 * minute
        static let day: Double = 24 * hour
        /// The furthest from 1970 a time may be, as in JavaScript: a hundred million days either way.
        static let limit: Double = 1e8 * day

        static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                             "October", "November", "December"]
        static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

        enum Unit: Equatable {
            case millisecond
            case second
            case minute
            case hour
            case day
            case week
            case month
            case year
        }

        struct Task: Equatable {
            var name: String
            var id: String
            var section: Int
            /// Milliseconds since 1970 began, in universal time.
            var start: Double
            var end: Double
            var done: Bool
            var active: Bool
            var crit: Bool
            var milestone: Bool
        }

        /// A Gantt chart as written, its tasks' dates worked out.
        struct Chart {
            var title: String?
            var dateFormat: String
            var axisFormat: String?
            var tick: (every: UInt32, unit: Unit)?
            var sections: [String]
            var tasks: [Task]
            var excludes: [String]
            var topAxis: Bool
            var compact: Bool
        }

        static func layout(_ source: Source, _ fonts: Fonts) throws -> MermaidDiagram {
            let gantt = try parse(source)
            return draw(gantt, gantt.title ?? source.title, fonts)
        }

        // MARK: - Reading

        /// A task as written, before its dates are worked out.
        private struct Raw {
            var name: String
            var section: Int
            var tags: [Bool]
            var id: String
            var start: String?
            var end: String
            var line: Int
        }

        static func parse(_ source: Source) throws -> Chart {
            let (_, lines) = source.body()
            var g = Chart(title: nil, dateFormat: "YYYY-MM-DD", axisFormat: nil, tick: nil, sections: [], tasks: [], excludes: [],
                          topAxis: false, compact: false)
            var raws: [Raw] = []
            var includes: [String] = []
            var inclusive = false
            var count = 0
            for (number, text) in lines {
                let line = text[...].trim()
                if line.isEmpty {
                    continue
                }
                let word: Substring, rest: Substring
                if let i = line.find(where: { $0.isWhitespace }) {
                    (word, rest) = (line.head(i), line.tail(i).trim())
                } else {
                    (word, rest) = (line, "")
                }
                switch word {
                case "title":
                    g.title = rest.isEmpty ? nil : String(rest)
                case "dateFormat":
                    g.dateFormat = String(rest)
                case "axisFormat":
                    g.axisFormat = String(rest)
                case "tickInterval":
                    guard let tick = tickInterval(rest) else { throw Mermaid.error("unknown tick interval `\(rest)`", number) }
                    g.tick = tick
                case "excludes":
                    g.excludes += rest.pieces { $0 == "," || $0 == " " }.map { $0.trim().asciiLowercased() }.filter { !$0.isEmpty }
                case "includes":
                    includes += rest.pieces { $0 == "," || $0 == " " }.map { String($0.trim()) }.filter { !$0.isEmpty }
                case "inclusiveEndDates":
                    inclusive = true
                case "topAxis":
                    g.topAxis = true
                case "displayMode":
                    g.compact = rest == "compact"
                case "todayMarker", "weekday", "weekend", "click":
                    break
                case "section":
                    g.sections.append(String(rest))
                default:
                    guard let (name, data) = line.splitOnce(":") else {
                        throw Mermaid.error("unknown statement `\(line)`", number)
                    }
                    if g.sections.isEmpty {
                        g.sections.append("")
                    }
                    var items = data.pieces(",").map { $0.trim() }
                    var tags = [false, false, false, false]
                    while let first = items.first, let tag = ["done", "active", "crit", "milestone"].firstIndex(where: { first == $0 }) {
                        tags[tag] = true
                        items.removeFirst()
                    }
                    func autoID() -> String {
                        count += 1
                        return "task\(count)"
                    }
                    let id: String, start: String?, end: String
                    switch items.count {
                    case 1: (id, start, end) = (autoID(), nil, String(items[0]))
                    case 2: (id, start, end) = (autoID(), String(items[0]), String(items[1]))
                    case 3: (id, start, end) = (String(items[0]), String(items[1]), String(items[2]))
                    default: throw Mermaid.error("a task is `name : [tags,] [id,] [start,] end`", number)
                    }
                    raws.append(Raw(name: String(name.trim()), section: g.sections.count - 1, tags: tags, id: id, start: start,
                                    end: end, line: number))
                }
            }
            g.tasks = try resolve(raws, g.dateFormat, g.excludes, includes, inclusive)
            return g
        }

        private static func tickInterval(_ text: Substring) -> (every: UInt32, unit: Unit)? {
            let digits = text.unicodeScalars.prefix { $0.isASCIIDigit }
            guard let every = UInt32(String(String.UnicodeScalarView(digits))), every > 0 else { return nil }
            let unit: Unit
            switch text.tail(digits.endIndex) {
            case "millisecond": unit = .millisecond
            case "second": unit = .second
            case "minute": unit = .minute
            case "hour": unit = .hour
            case "day": unit = .day
            case "week": unit = .week
            case "month": unit = .month
            default: return nil
            }
            return (every, unit)
        }

        /// The tasks' dates, worked out in as many rounds as tasks that wait on later ones need.
        private static func resolve(_ raws: [Raw], _ format: String, _ excludes: [String], _ includes: [String],
                                    _ inclusive: Bool) throws -> [Task] {
            var times = [(start: Double, end: Double)?](repeating: nil, count: raws.count)
            func find(_ id: Substring) -> Int? { raws.firstIndex { $0.id[...].sameScalars(id) } }
            while true {
                var progress = false
                for i in raws.indices where times[i] == nil {
                    let raw = raws[i]
                    let start: Double
                    if let text = raw.start {
                        if let ids = text[...].stripPrefix("after ") {
                            let known = ids.words().compactMap(find)
                            if known.isEmpty {
                                throw Mermaid.error("no task called `\(ids.trim())`", raw.line)
                            }
                            if known.contains(where: { times[$0] == nil }) {
                                continue
                            }
                            start = known.compactMap { times[$0]?.end }.reduce(-Double.greatestFiniteMagnitude) { max($0, $1) }
                        } else {
                            guard let date = parseDate(text, format) ?? looseDate(text) else {
                                throw Mermaid.error("`\(text)` is not a date", raw.line)
                            }
                            start = date
                        }
                    } else if i == 0 {
                        throw Mermaid.error("the first task needs a start", raw.line)
                    } else if let previous = times[i - 1] {
                        start = previous.end
                    } else {
                        continue
                    }
                    var end: Double
                    if let ids = raw.end[...].stripPrefix("until ") {
                        let known = ids.words().compactMap(find)
                        if known.isEmpty {
                            throw Mermaid.error("no task called `\(ids.trim())`", raw.line)
                        }
                        if known.contains(where: { times[$0] == nil }) {
                            continue
                        }
                        end = known.compactMap { times[$0]?.start }.reduce(Double.greatestFiniteMagnitude) { min($0, $1) }
                    } else if let date = parseDate(raw.end, format) {
                        end = inclusive ? date + day : date
                    } else if let (value, unit) = duration(raw.end[...]) {
                        end = add(start, value, unit)
                        // Days left out push the end later, one day for each (looked for over a century at most).
                        if !excludes.isEmpty {
                            var day = start + Gantt.day
                            while day <= end && day - start <= 36_525 * Gantt.day {
                                if excluded(day, format, excludes, includes) {
                                    end += Gantt.day
                                }
                                day += Gantt.day
                            }
                        }
                    } else {
                        end = start
                    }
                    if end.isNaN || abs(end) > limit {
                        throw Mermaid.error("this task ends too far away", raw.line)
                    }
                    times[i] = (start, max(end, start))
                    progress = true
                }
                if !progress {
                    break
                }
            }
            return try zip(raws, times).map { raw, time in
                guard let (start, end) = time else { throw Mermaid.error("this task waits on tasks that wait on it", raw.line) }
                return Task(name: raw.name, id: raw.id, section: raw.section, start: start, end: end, done: raw.tags[0],
                            active: raw.tags[1], crit: raw.tags[2], milestone: raw.tags[3])
            }
        }

        private static func excluded(_ t: Double, _ format: String, _ excludes: [String], _ includes: [String]) -> Bool {
            let day = (t / Gantt.day).rounded(.down)
            func sameDay(_ text: String) -> Bool {
                parseDate(text, format).map { ($0 / Gantt.day).rounded(.down) == day } ?? false
            }
            if includes.contains(where: sameDay) {
                return false
            }
            let weekday = weekday(t)
            if excludes.contains("weekends") && (weekday == 0 || weekday == 6) {
                return true
            }
            return excludes.contains { $0[...].equalsIgnoringASCIICase(weekdays[weekday]) || sameDay($0) }
        }

        /// `3d`, `1.5h`, `2w`, `30m`, `1M`, `1y`, `500ms`.
        private static func duration(_ text: Substring) -> (Double, Unit)? {
            let number = text.unicodeScalars.prefix { $0.isASCIIDigit || $0 == "." }
            guard let value = Mermaid.number(Substring(number)) else { return nil }
            let unit: Unit
            switch text.tail(number.endIndex) {
            case "ms": unit = .millisecond
            case "s": unit = .second
            case "m": unit = .minute
            case "h": unit = .hour
            case "d": unit = .day
            case "w": unit = .week
            case "M": unit = .month
            case "y": unit = .year
            default: return nil
            }
            return (value, unit)
        }

        private static func add(_ t: Double, _ value: Double, _ unit: Unit) -> Double {
            switch unit {
            case .millisecond: return t + value
            case .second: return t + value * second
            case .minute: return t + value * minute
            case .hour: return t + value * hour
            case .day: return t + value * day
            case .week: return t + value * 7 * day
            case .month, .year:
                if abs(value) > 1e6 {
                    return .infinity
                }
                return addMonths(t, int((unit == .year ? value * 12 : value).rounded()))
            }
        }

        private static func addMonths(_ t: Double, _ months: Int) -> Double {
            let days = int((t / day).rounded(.down))
            let within = t - Double(days) * day
            let (y, m, d) = civil(days)
            let total = y * 12 + (m - 1) + months
            let (year, month) = (divEuclid(total, 12), remEuclid(total, 12) + 1)
            return Double(daysFromCivil(year, month, min(d, monthDays(year, month)))) * day + within
        }

        // MARK: - Dates

        /// Days since 1970-01-01 of a date in the proleptic Gregorian calendar.
        static func daysFromCivil(_ y: Int, _ m: Int, _ d: Int) -> Int {
            let y = m <= 2 ? y - 1 : y
            let era = divEuclid(y, 400)
            let yoe = y - era * 400
            let mp = (m + 9) % 12
            let doy = (153 * mp + 2) / 5 + d - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            return era * 146_097 + doe - 719_468
        }

        /// The date of a day counted from 1970-01-01.
        static func civil(_ days: Int) -> (year: Int, month: Int, day: Int) {
            let z = days + 719_468
            let era = divEuclid(z, 146_097)
            let doe = z - era * 146_097
            let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
            let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
            let mp = (5 * doy + 2) / 153
            let d = doy - (153 * mp + 2) / 5 + 1
            let m = mp < 10 ? mp + 3 : mp - 9
            return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
        }

        static func monthDays(_ y: Int, _ m: Int) -> Int {
            switch m {
            case 2 where (y % 4 == 0 && y % 100 != 0) || y % 400 == 0: return 29
            case 2: return 28
            case 4, 6, 9, 11: return 30
            default: return 31
            }
        }

        /// 0 for Sunday.
        static func weekday(_ t: Double) -> Int {
            remEuclid(int((t / day).rounded(.down)) + 4, 7)
        }

        /// Rust's `div_euclid` and `rem_euclid`: division rounded towards minus infinity (for a positive divisor), and a
        /// remainder never below zero.
        private static func divEuclid(_ a: Int, _ b: Int) -> Int {
            let q = a / b
            return a % b < 0 ? (b > 0 ? q - 1 : q + 1) : q
        }

        private static func remEuclid(_ a: Int, _ b: Int) -> Int {
            let r = a % b
            return r < 0 ? r + abs(b) : r
        }

        /// A number made whole as Rust's `as i64` does: towards zero, nothing for what is no number, the largest or
        /// smallest whole number for what is beyond them.
        private static func int(_ x: Double) -> Int {
            if x.isNaN { return 0 }
            if x >= 0x1p63 { return .max }
            if x < -0x1p63 { return .min }
            return Int(x)
        }

        /// The parts of a date and time, as read or to be written.
        struct Parts {
            var year: Int
            var month: Int
            var day: Int
            var hour: Int
            var minute: Int
            var second: Int
            var milli: Int
        }

        static func parts(_ t: Double) -> Parts {
            let days = int((t / day).rounded(.down))
            let (year, month, date) = civil(days)
            let rest = int((t - Double(days) * day).rounded())
            return Parts(year: year, month: month, day: date, hour: rest / 3_600_000, minute: rest / 60_000 % 60,
                         second: rest / 1000 % 60, milli: rest % 1000)
        }

        /// The tokens of a Day.js format, longest first where one starts another.
        private static let tokens = [
            "YYYY", "MMMM", "dddd", "SSS", "MMM", "ddd", "YY", "MM", "Do", "DD", "HH", "hh", "mm", "ss", "SS", "dd", "ZZ", "M",
            "D", "H", "h", "m", "s", "S", "A", "a",
        ].map { Array($0.unicodeScalars) }

        /// A date read strictly in a Day.js format (`YYYY-MM-DD`, `DD/MM/YYYY HH:mm`, `X`…).
        static func parseDate(_ text: String, _ format: String) -> Double? {
            let text = Array(text[...].trim().unicodeScalars)
            let format = Array(format[...].trim().unicodeScalars)
            var p = Parts(year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0, milli: 0)
            var pm: Bool?
            var offset = 0
            var (i, j) = (0, 0)
            func starts(_ a: [Unicode.Scalar], _ at: Int, _ b: ArraySlice<Unicode.Scalar>) -> Bool {
                a.count - at >= b.count && a[at..<(at + b.count)].elementsEqual(b)
            }
            func digits(_ min: Int, _ max: Int) -> Int? {
                var run = 0
                while run < max, j + run < text.count, text[j + run].isASCIIDigit {
                    run += 1
                }
                if run < min {
                    return nil
                }
                let value = text[j..<(j + run)].reduce(0) { $0 * 10 + Int($1.value - 0x30) }
                j += run
                return value
            }
            while i < format.count {
                if format[i] == "[" {
                    guard let close = format[i...].firstIndex(of: "]") else { return nil }
                    let literal = format[(i + 1)..<close]
                    if !starts(text, j, literal) {
                        return nil
                    }
                    j += literal.count
                    i = close + 1
                    continue
                }
                if format[i] == "X" || format[i] == "x" {
                    var end = j
                    while end < text.count, text[end].isASCIIDigit || text[end] == "." || text[end] == "-" {
                        end += 1
                    }
                    guard let value = Mermaid.number(Substring(String(scalars: text[j..<end]))) else { return nil }
                    let t = format[i] == "X" ? value * second : value
                    return end == text.count && abs(t) <= limit ? t : nil
                }
                guard let token = tokens.first(where: { starts(format, i, $0[...]) }) else {
                    if !starts(text, j, format[i...i]) {
                        return nil
                    }
                    i += 1
                    j += 1
                    continue
                }
                switch String(scalars: token[...]) {
                case "YYYY":
                    guard let v = digits(4, 4) else { return nil }
                    p.year = v
                case "YY":
                    guard let v = digits(2, 2) else { return nil }
                    p.year = v > 68 ? 1900 + v : 2000 + v
                case "MMMM", "MMM":
                    let short = token.count == 3
                    let rest = String(scalars: text[j...])[...].asciiLowercased()
                    guard let (k, length) = months.enumerated().lazy.compactMap({ (k, name) -> (Int, Int)? in
                        let name = name[...].asciiLowercased()
                        let length = short ? 3 : name.unicodeScalars.count
                        return rest[...].startsWith(String(name.unicodeScalars.prefix(length))) ? (k, length) : nil
                    }).first else { return nil }
                    p.month = k + 1
                    j += length
                case "MM":
                    guard let v = digits(2, 2) else { return nil }
                    p.month = v
                case "M":
                    guard let v = digits(1, 2) else { return nil }
                    p.month = v
                case "DD":
                    guard let v = digits(2, 2) else { return nil }
                    p.day = v
                case "D":
                    guard let v = digits(1, 2) else { return nil }
                    p.day = v
                case "Do":
                    guard let v = digits(1, 2) else { return nil }
                    p.day = v
                    let suffix = String(scalars: text[j..<min(j + 2, text.count)])
                    if !["st", "nd", "rd", "th"].contains(where: { $0.unicodeScalars.elementsEqual(suffix.unicodeScalars) }) {
                        return nil
                    }
                    j += 2
                case "HH", "hh":
                    guard let v = digits(2, 2) else { return nil }
                    p.hour = v
                case "H", "h":
                    guard let v = digits(1, 2) else { return nil }
                    p.hour = v
                case "mm":
                    guard let v = digits(2, 2) else { return nil }
                    p.minute = v
                case "m":
                    guard let v = digits(1, 2) else { return nil }
                    p.minute = v
                case "ss":
                    guard let v = digits(2, 2) else { return nil }
                    p.second = v
                case "s":
                    guard let v = digits(1, 2) else { return nil }
                    p.second = v
                case "SSS":
                    guard let v = digits(3, 3) else { return nil }
                    p.milli = v
                case "SS":
                    guard let v = digits(2, 2) else { return nil }
                    p.milli = v * 10
                case "S":
                    guard let v = digits(1, 1) else { return nil }
                    p.milli = v * 100
                case "A", "a":
                    let word = String(scalars: text[j..<min(j + 2, text.count)])[...].asciiLowercased()
                    switch word {
                    case "am": pm = false
                    case "pm": pm = true
                    default: return nil
                    }
                    j += 2
                case "dddd", "ddd", "dd":
                    var letters = 0
                    while j + letters < text.count, text[j + letters].isAlphabetic {
                        letters += 1
                    }
                    if letters == 0 {
                        return nil
                    }
                    j += letters
                case "ZZ":
                    guard j < text.count else { return nil }
                    let sign: Int
                    switch text[j] {
                    case "+": sign = 1
                    case "-": sign = -1
                    default: return nil
                    }
                    j += 1
                    guard let hours = digits(2, 2) else { return nil }
                    if j < text.count, text[j] == ":" {
                        j += 1
                    }
                    guard let minutes = digits(2, 2) else { return nil }
                    offset = sign * (hours * 60 + minutes)
                default:
                    return nil
                }
                i += token.count
            }
            if j != text.count {
                return nil
            }
            if let pm {
                if !(1...12).contains(p.hour) {
                    return nil
                }
                p.hour = p.hour % 12 + (pm ? 12 : 0)
            }
            let valid = (1...12).contains(p.month) && p.day >= 1 && p.day <= monthDays(p.year, p.month) && p.hour < 24
                && p.minute < 60 && p.second < 60
            if !valid {
                return nil
            }
            let days = daysFromCivil(p.year, p.month, p.day)
            return Double(days) * day + Double(p.hour * 3_600_000 + p.minute * 60_000 + p.second * 1000 + p.milli - offset * 60_000)
        }

        /// A date written the common ways, for a start that does not follow the chart's format.
        private static func looseDate(_ text: String) -> Double? {
            ["YYYY-MM-DD", "YYYY-MM-DDTHH:mm", "YYYY-MM-DDTHH:mm:ss", "YYYY-MM-DD HH:mm", "YYYY-MM-DD HH:mm:ss", "YYYY/MM/DD",
             "YYYY/M/D"].lazy.compactMap { parseDate(text, $0) }.first
        }

        /// A time written in a d3 format (`%Y-%m-%d`, `%b %e`, `%H:%M`…).
        static func formatDate(_ t: Double, _ format: String) -> String {
            let p = parts(t)
            let weekday = weekday(t)
            let dayOfYear = daysFromCivil(p.year, p.month, p.day) - daysFromCivil(p.year, 1, 1) + 1
            var out = String.UnicodeScalarView()
            let chars = Array(format.unicodeScalars)
            var k = 0
            while k < chars.count {
                let c = chars[k]
                k += 1
                if c != "%" {
                    out.append(c)
                    continue
                }
                var pad: String?
                if k < chars.count {
                    switch chars[k] {
                    case "-": pad = ""
                    case "_": pad = " "
                    case "0": pad = "0"
                    default: break
                    }
                    if pad != nil {
                        k += 1
                    }
                }
                guard k < chars.count else { break }
                let code = chars[k]
                k += 1
                func number(_ value: Int, _ width: Int, _ fallback: String) -> String {
                    let fill = pad ?? fallback
                    let digits = String(value)
                    if fill.isEmpty || digits.count >= width {
                        return digits
                    }
                    return String(repeating: fill, count: width - digits.count) + digits
                }
                let text: String
                switch code {
                case "Y": text = String(p.year)
                case "y": text = number(remEuclid(p.year, 100), 2, "0")
                case "m": text = number(p.month, 2, "0")
                case "d": text = number(p.day, 2, "0")
                case "e": text = number(p.day, 2, " ")
                case "H": text = number(p.hour, 2, "0")
                case "I": text = number((p.hour + 11) % 12 + 1, 2, "0")
                case "M": text = number(p.minute, 2, "0")
                case "S": text = number(p.second, 2, "0")
                case "L": text = number(p.milli, 3, "0")
                case "j": text = number(dayOfYear, 3, "0")
                case "p": text = p.hour < 12 ? "AM" : "PM"
                case "a": text = String(weekdays[weekday].prefix(3))
                case "A": text = weekdays[weekday]
                case "b", "h": text = String(months[p.month - 1].prefix(3))
                case "B": text = months[p.month - 1]
                case "w": text = String(weekday)
                case "u": text = String(weekday == 0 ? 7 : weekday)
                case "U": text = number((dayOfYear + 6 - weekday) / 7, 2, "0")
                case "W": text = number((dayOfYear + 6 - (weekday + 6) % 7) / 7, 2, "0")
                case "%": text = "%"
                default: text = "%" + String(code)
                }
                out.append(contentsOf: text.unicodeScalars)
            }
            return String(out)
        }

        // MARK: - Drawing

        /// Times for ticks: every so many units, on round values, from `start` to `end`.
        private static func ticks(_ start: Double, _ end: Double, _ every: UInt32, _ unit: Unit) -> [Double] {
            let every = Int(max(every, 1))
            var out: [Double] = []
            switch unit {
            case .millisecond, .second, .minute, .hour:
                let length: Double
                switch unit {
                case .millisecond: length = 1
                case .second: length = second
                case .minute: length = minute
                default: length = hour
                }
                let step = Double(every) * length
                var t = (start / step).rounded(.up) * step
                while t <= end && out.count < 1000 {
                    out.append(t)
                    t += step
                }
            case .day, .week:
                let first = int((start / day).rounded(.up))
                var d = first
                while Double(d) * day <= end && out.count < 1000 && d - first < 400_000 {
                    let keep: Bool
                    if unit == .day {
                        keep = (civil(d).day - 1) % every == 0
                    } else {
                        keep = remEuclid(d + 4, 7) == 0 && divEuclid(d + 4, 7) % every == 0
                    }
                    if keep {
                        out.append(Double(d) * day)
                    }
                    d += 1
                }
            case .month, .year:
                let apart = unit == .year ? every * 12 : every
                let (y, m, _) = civil(int((start / day).rounded(.down)))
                let first = y * 12 + (m - 1)
                var index = first
                while true {
                    let (year, month) = (divEuclid(index, 12), remEuclid(index, 12) + 1)
                    let t = Double(daysFromCivil(year, month, 1)) * day
                    if t > end || out.count >= 1000 || index - first > 120_000 {
                        break
                    }
                    if t >= start && remEuclid(index, apart) == 0 {
                        out.append(t)
                    }
                    index += 1
                }
            }
            return out
        }

        /// The intervals ticks may come at, as d3 has them, with their lengths.
        private static let steps: [(every: UInt32, unit: Unit, length: Double)] = [
            (1, .second, second),
            (5, .second, 5 * second),
            (15, .second, 15 * second),
            (30, .second, 30 * second),
            (1, .minute, minute),
            (5, .minute, 5 * minute),
            (15, .minute, 15 * minute),
            (30, .minute, 30 * minute),
            (1, .hour, hour),
            (3, .hour, 3 * hour),
            (6, .hour, 6 * hour),
            (12, .hour, 12 * hour),
            (1, .day, day),
            (2, .day, 2 * day),
            (1, .week, 7 * day),
            (1, .month, 30 * day),
            (3, .month, 91 * day),
            (1, .year, 365 * day),
        ]

        /// The series colours sections take in turn: none that could pass for a critical (red), done (grey) or active
        /// task.
        private static let sectionColors = [4, 2, 1, 6, 5, 8, 9, 0, 11]

        private static func draw(_ g: Chart, _ title: String?, _ fonts: Fonts) -> MermaidDiagram {
            let f = fonts.size
            let size = f * 0.9
            var out: [MermaidShape] = []
            if g.tasks.isEmpty {
                titled(&out, title, fonts)
                return MermaidDiagram(width: 0, height: 0, shapes: out)
            }
            let row = f * 1.9
            let bar = f * 1.35
            let half = bar * 0.55
            let width = f * 40
            let t0 = g.tasks.reduce(Double.greatestFiniteMagnitude) { min($0, $1.start) }
            var t1 = g.tasks.reduce(-Double.greatestFiniteMagnitude) { max($0, $1.end) }
            if t1 <= t0 {
                t1 = t0 + day
            }

            // Sections in the order written, each with its tasks in rows.
            let sections = g.sections.indices.filter { s in g.tasks.contains { $0.section == s } }
            let titles = g.sections.map { fonts.lay(Label.parse($0), size, false, f * 10) }
            let left = sections.reduce(0) { max($0, titles[$1].w) }
            let x0 = left > 0 ? left + f * 1.2 : 0
            func x(_ t: Double) -> CGFloat { x0 + CGFloat((t - t0) / (t1 - t0)) * width }
            let axisRoom = f * 1.6
            let top = g.topAxis ? axisRoom : 0
            // Each task on a row of its own, or in compact mode on the first row of its section that is free by then.
            var rowY = [CGFloat](repeating: 0, count: g.tasks.count)
            var bands: [(section: Int, top: CGFloat, height: CGFloat)] = []
            var y = top
            for s in sections {
                // How far along each row is taken, a milestone's diamond included.
                var ends: [CGFloat] = []
                for (i, task) in g.tasks.enumerated() where task.section == s {
                    var (a, b) = (x(task.start), x(task.end))
                    if task.milestone {
                        (a, b) = ((a + b) / 2 - half, (a + b) / 2 + half)
                    }
                    let free = g.compact ? ends.firstIndex { $0 <= a + 0.5 } : nil
                    let slot = free ?? ends.count
                    if slot == ends.count {
                        ends.append(-.greatestFiniteMagnitude)
                    }
                    ends[slot] = b
                    rowY[i] = y + CGFloat(slot) * row
                }
                let height = CGFloat(max(ends.count, 1)) * row
                bands.append((s, y, height))
                y += height
            }
            let bottom = y

            for (k, band) in bands.enumerated() where k % 2 == 0 {
                out.append(.rect(MermaidRect(0, band.top, x0 + width, band.height), 0, .role(.stripe), .none, 0))
            }

            // Days left out, shaded across every row.
            if !g.excludes.isEmpty && (t1 - t0) / day <= 400 {
                var d = (t0 / day).rounded(.down) * day
                while d < t1 {
                    if excluded(d, g.dateFormat, g.excludes, []) {
                        let (a, b) = (x(max(d, t0)), x(min(d + day, t1)))
                        out.append(.rect(MermaidRect(a, top, b - a, bottom - top), 0, .role(.stripe), .none, 0))
                    }
                    d += day
                }
            }

            // The axis: ticks as far apart as their labels need, lines across the rows.
            let format = g.axisFormat ?? "%Y-%m-%d"
            let labelW = fonts.width(formatDate(t1, format), f * 0.8, false) + f
            func fits(_ count: Int) -> Bool { CGFloat(count) * labelW <= width + labelW }
            var chosen = g.tick.map { ticks(t0, t1, $0.every, $0.unit) }
            if let found = chosen, found.count > 400 {
                chosen = nil
            }
            let tickTimes: [Double]
            if let chosen {
                tickTimes = chosen
            } else {
                let target = (t1 - t0) / 10
                var k = steps.firstIndex { $0.length >= target } ?? steps.count - 1
                if k > 0 && target / steps[k - 1].length < steps[k].length / target {
                    k -= 1
                }
                while true {
                    let found = ticks(t0, t1, steps[k].every, steps[k].unit)
                    if fits(found.count) {
                        tickTimes = found
                        break
                    }
                    if k + 1 == steps.count {
                        // Many years: as many of them between ticks as the labels need.
                        let years = max((CGFloat(found.count) * labelW / width).rounded(.up), 1)
                        tickTimes = ticks(t0, t1, years >= 0x1p32 ? .max : UInt32(years), .year)
                        break
                    }
                    k += 1
                }
            }
            // Labels under the rows, and over them too with `topAxis`.
            for t in tickTimes {
                let at = x(t)
                out.append(.line(CGPoint(x: at, y: top), CGPoint(x: at, y: bottom), .role(.grid), 1))
                let label = fonts.lay(Label.plain(formatDate(t, format)), f * 0.8, false, nil)
                label.draw(at, bottom + f * 0.3, .middle, .role(.secondaryText), into: &out)
                if g.topAxis {
                    label.draw(at, top - f * 0.3 - label.h, .middle, .role(.secondaryText), into: &out)
                }
            }

            // Bars, and their names inside them or beside them.
            for (i, task) in g.tasks.enumerated() {
                let y = rowY[i] + (row - bar) / 2
                let (a, b) = (x(task.start), x(task.end))
                let fill: MermaidPaint
                if task.done {
                    fill = .role(.done)
                } else if task.active {
                    fill = .role(.active)
                } else if task.crit {
                    fill = .role(.critical)
                } else {
                    fill = .role(.series(sectionColors[task.section % sectionColors.count]))
                }
                let (stroke, strokeWidth): (MermaidPaint, CGFloat) = task.crit && (task.done || task.active) ? (.role(.critical), 2) : (.none, 0)
                let name = fonts.lay(Label.parse(task.name), size, false, nil)
                let centerY = y + bar / 2
                if task.milestone {
                    let c = CGPoint(x: (a + b) / 2, y: centerY)
                    let points = [CGPoint(x: c.x, y: c.y - half), CGPoint(x: c.x + half, y: c.y), CGPoint(x: c.x, y: c.y + half),
                                  CGPoint(x: c.x - half, y: c.y)]
                    out.append(.polygon(points, fill, stroke, strokeWidth))
                    name.draw(c.x + half + f * 0.4, centerY - name.h / 2, .start, .role(.text), into: &out)
                    continue
                }
                out.append(.rect(MermaidRect(a, y, max(b - a, 1), bar), 3, fill, stroke, strokeWidth))
                if name.w + f * 0.8 <= b - a {
                    name.draw((a + b) / 2, centerY - name.h / 2, .middle, .role(.text), into: &out)
                } else if b + f * 0.4 + name.w <= x0 + width + f * 8 || a - x0 < name.w + f * 0.4 {
                    name.draw(b + f * 0.4, centerY - name.h / 2, .start, .role(.text), into: &out)
                } else {
                    name.draw(a - f * 0.4, centerY - name.h / 2, .end, .role(.text), into: &out)
                }
            }

            for band in bands {
                let block = titles[band.section]
                block.draw(0, band.top + (band.height - block.h) / 2, .start, .role(.text), into: &out)
            }
            titled(&out, title, fonts)
            return MermaidDiagram(width: 0, height: 0, shapes: out)
        }

        /// The title over everything drawn so far, bold and a little larger. (The flowchart's `titled` in the Rust
        /// engine.)
        private static func titled(_ out: inout [MermaidShape], _ title: String?, _ fonts: Fonts) {
            guard let title, !title[...].trim().isEmpty else { return }
            let size = CGFloat((Float(fonts.size) * 1.2).rounded())
            let block = fonts.lay(Label.parse(title), size, true, nil)
            let bounds = Shapes.bounds(out) ?? .zero
            block.draw(bounds.center.x, bounds.y - block.h - fonts.size * 0.8, .middle, .role(.text), into: &out)
        }
    }
}
