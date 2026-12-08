import Foundation

/// 文件查找和 git grep 共用相同的条件拆分；通配符保持 Git 现有语义。
struct FileMask: Sendable {
    let gitPatterns: [String]
    var isEmpty: Bool { gitPatterns.isEmpty }

    init(_ text: String) {
        gitPatterns = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map {
            let pattern = String($0)
            return pattern.contains("*") || pattern.contains("/") ? pattern : "*\(pattern)*"
        }
    }

    func matches(_ path: String) -> Bool {
        isEmpty || gitPatterns.contains { fnmatch($0, path, 0) == 0 }
    }
}
