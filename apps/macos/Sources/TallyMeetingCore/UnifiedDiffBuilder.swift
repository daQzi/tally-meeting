import Foundation

/// 零依赖行级 LCS Unified Diff 生成器，用于 Proposal 审阅横幅、术语纠错预览及本地 CLI/MCP 输出。
public enum UnifiedDiffBuilder {
    public enum LineKind: Sendable, Equatable {
        case context
        case removed
        case added
    }

    public struct DiffLine: Sendable, Equatable, Identifiable {
        public let id: Int
        public let kind: LineKind
        public let text: String

        public init(id: Int, kind: LineKind, text: String) {
            self.id = id
            self.kind = kind
            self.text = text
        }

        public var prefix: String {
            switch kind {
            case .context: return " "
            case .removed: return "-"
            case .added: return "+"
            }
        }
    }

    public static func diffLines(oldText: String, newText: String) -> [DiffLine] {
        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)
        if oldLines == newLines {
            return oldLines.enumerated().map { DiffLine(id: $0.offset, kind: .context, text: $0.element) }
        }

        // 限制超大文本的 DP 矩阵规模，超出时退化为公共前后缀 + 块级替换，保证 UI 与 CLI 零卡顿。
        if oldLines.count * newLines.count > 160_000 {
            return fallbackDiff(oldLines: oldLines, newLines: newLines)
        }

        let m = oldLines.count
        let n = newLines.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldLines[i] == newLines[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var result: [DiffLine] = []
        var i = 0
        var j = 0
        var nextID = 0
        while i < m || j < n {
            if i < m && j < n && oldLines[i] == newLines[j] {
                result.append(DiffLine(id: nextID, kind: .context, text: oldLines[i]))
                nextID += 1
                i += 1
                j += 1
            } else if j < n && (i == m || dp[i][j + 1] >= dp[i + 1][j]) {
                result.append(DiffLine(id: nextID, kind: .added, text: newLines[j]))
                nextID += 1
                j += 1
            } else if i < m {
                result.append(DiffLine(id: nextID, kind: .removed, text: oldLines[i]))
                nextID += 1
                i += 1
            }
        }
        return result
    }

    public static func unifiedText(
        oldText: String,
        newText: String,
        oldLabel: String = "current",
        newLabel: String = "proposed"
    ) -> String {
        let lines = diffLines(oldText: oldText, newText: newText)
        let hasChanges = lines.contains { $0.kind != .context }
        guard hasChanges else { return "" }
        var out: [String] = [
            "--- \(oldLabel)",
            "+++ \(newLabel)"
        ]
        for line in lines {
            out.append("\(line.prefix)\(line.text)")
        }
        return out.joined(separator: "\n")
    }

    private static func splitLines(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.isEmpty { return [] }
        return normalized.components(separatedBy: "\n")
    }

    private static func fallbackDiff(oldLines: [String], newLines: [String]) -> [DiffLine] {
        var prefix = 0
        let minLen = min(oldLines.count, newLines.count)
        while prefix < minLen && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix)
            && oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        var result: [DiffLine] = []
        var nextID = 0
        for idx in 0..<prefix {
            result.append(DiffLine(id: nextID, kind: .context, text: oldLines[idx]))
            nextID += 1
        }
        for idx in prefix..<(oldLines.count - suffix) {
            result.append(DiffLine(id: nextID, kind: .removed, text: oldLines[idx]))
            nextID += 1
        }
        for idx in prefix..<(newLines.count - suffix) {
            result.append(DiffLine(id: nextID, kind: .added, text: newLines[idx]))
            nextID += 1
        }
        for idx in (oldLines.count - suffix)..<oldLines.count {
            result.append(DiffLine(id: nextID, kind: .context, text: oldLines[idx]))
            nextID += 1
        }
        return result
    }
}
