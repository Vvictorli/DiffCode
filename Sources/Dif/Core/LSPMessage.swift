import Foundation

enum LanguageServerError: LocalizedError {
    case protocolError, stopped, timeout, unavailable, remote(String)

    var errorDescription: String? {
        switch self {
        case .protocolError: return L("Invalid language server response", "语言服务响应格式错误")
        case .stopped: return L("Java language server stopped", "Java 语言服务已停止")
        case .timeout: return L("Java analysis timed out · try again after project import", "Java 分析超时 · 项目导入后请重试")
        case .unavailable:
            return L("java-analyzer not found · install it on PATH or set DIFFCODE_JAVA_ANALYZER to its path",
                     "未找到 java-analyzer · 请放入 PATH，或用 DIFFCODE_JAVA_ANALYZER 指定路径")
        case .remote(let message): return message
        }
    }
}

/// stdio 可以在任意字节处拆包；长度计算必须使用 UTF-8 字节数。
struct LSPFramer {
    private var buffer = Data()
    private static let separator = Data("\r\n\r\n".utf8)
    private static let maxBody = 32 * 1024 * 1024
    private static let maxHeader = 8192

    static func packet(_ body: Data) -> Data {
        Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
    }

    mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var messages: [Data] = []
        while let boundary = buffer.range(of: Self.separator) {
            guard boundary.lowerBound - buffer.startIndex <= Self.maxHeader,
                  let length = bodyLength(before: boundary.lowerBound), (0...Self.maxBody).contains(length) else {
                throw LanguageServerError.protocolError
            }
            let start = boundary.upperBound
            guard buffer.endIndex - start >= length else { return messages }
            messages.append(Data(buffer[start..<(start + length)]))
            buffer = Data(buffer[(start + length)...])
        }
        guard buffer.count <= Self.maxHeader else { throw LanguageServerError.protocolError }
        return messages
    }

    private func bodyLength(before end: Data.Index) -> Int? {
        let lines = String(decoding: buffer[..<end], as: UTF8.self).components(separatedBy: "\r\n")
        let lengths = lines.compactMap { line -> String? in
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2, pair[0].lowercased() == "content-length" else { return nil }
            return pair[1].trimmingCharacters(in: .whitespaces)
        }
        return lengths.count == 1 ? Int(lengths[0]) : nil
    }
}

struct DefinitionLocation: Equatable, Sendable {
    struct Position: Equatable, Comparable, Sendable {
        var row: Int
        var column: Int

        static func < (lhs: Position, rhs: Position) -> Bool {
            lhs.row != rhs.row ? lhs.row < rhs.row : lhs.column < rhs.column
        }
    }
    var url: URL
    var position: Position
    var end: Position?

    init(url: URL, position: Position, end: Position? = nil) {
        self.url = url
        self.position = position
        self.end = end
    }

    func contains(_ target: Position, in targetURL: URL) -> Bool {
        guard url.isFileURL, targetURL.isFileURL,
              url.resolvingSymlinksInPath().standardizedFileURL == targetURL.resolvingSymlinksInPath().standardizedFileURL else {
            return false
        }
        if let end {
            return position <= target && target <= end
        }
        return position == target
    }

    static func response(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LanguageServerError.protocolError
        }
        if let error = object["error"] as? [String: Any] {
            throw LanguageServerError.remote(error["message"] as? String ?? "Language server error")
        }
        return object
    }

    static func decodeResponse(_ data: Data) throws -> [DefinitionLocation] {
        let result = try response(data)["result"]
        if result is NSNull { return [] }
        let entries: [[String: Any]]
        if let array = result as? [[String: Any]] { entries = array }
        else if let object = result as? [String: Any] { entries = [object] }
        else { throw LanguageServerError.protocolError }
        return try entries.map(decode)
    }

    private static func decode(_ object: [String: Any]) throws -> DefinitionLocation {
        let range = (object["targetSelectionRange"] ?? object["range"]) as? [String: Any]
        guard let uri = (object["targetUri"] ?? object["uri"]) as? String, let url = URL(string: uri),
              let start = range?["start"] as? [String: Any], let row = start["line"] as? Int,
              let column = start["character"] as? Int, row >= 0, column >= 0 else {
            throw LanguageServerError.protocolError
        }
        var endPos: Position?
        if let end = range?["end"] as? [String: Any],
           let endRow = end["line"] as? Int, let endCol = end["character"] as? Int,
           endRow >= 0, endCol >= 0 {
            endPos = Position(row: endRow, column: endCol)
        }
        return DefinitionLocation(url: url, position: Position(row: row, column: column), end: endPos)
    }
}
