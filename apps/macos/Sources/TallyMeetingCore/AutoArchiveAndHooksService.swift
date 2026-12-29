import Foundation

/// 防碰撞自动 Markdown 归档器 + 本地生命周期 Hooks 执行器（零云端依赖）。
/// - 自动导出通过核对 Frontmatter 中的 `session_id: "..."` 严格防止覆盖无关同名文件；
/// - 本地 `hooks.json` 支持 `beforeListeningStarted` / `afterListeningStopped` / `afterSummaryReady`。
public enum AutoArchiveAndHooksService {
    public struct HooksConfig: Codable, Sendable, Equatable {
        public let version: Int
        public let on: [String: [HookDefinition]]

        public init(version: Int = 0, on: [String: [HookDefinition]] = [:]) {
            self.version = version
            self.on = on
        }
    }

    public struct HookDefinition: Codable, Sendable, Equatable {
        public let command: String

        public init(command: String) {
            self.command = command
        }
    }

    public enum HookEventKind: String, Sendable {
        case beforeListeningStarted
        case afterListeningStopped
        case afterSummaryReady
    }

    /// 渲染归档文件名并执行防碰撞检查：
    /// 若目标文件已存在且不属于同一 `session_id`，自动附加短 ID 后缀，绝不覆盖用户无关文档。
    public static func resolveCollisionSafeExportURL(
        directory: URL,
        session: MeetingSessionRecord,
        pattern: String = "{date} {title}.md"
    ) -> URL {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let dateStr = df.string(from: session.startedAt)
        let invalid = CharacterSet(charactersIn: "/\\:?*|\"<>")
        let rawTitle = session.windowTitle
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = rawTitle.isEmpty ? "Tally会议笔记" : String(rawTitle.prefix(40))

        let effectivePattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "{date} {title}.md"
            : pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        var filename = effectivePattern
            .replacingOccurrences(of: "{date}", with: dateStr)
            .replacingOccurrences(of: "{title}", with: cleanTitle)
        if !filename.lowercased().hasSuffix(".md") {
            filename += ".md"
        }

        let candidate = directory.appendingPathComponent(filename, isDirectory: false)
        guard FileManager.default.fileExists(atPath: candidate.path) else {
            return candidate
        }
        if let existing = try? String(contentsOf: candidate, encoding: .utf8),
           existing.contains("session_id: \"\(session.id)\"") {
            return candidate
        }
        let stem = (filename as NSString).deletingPathExtension
        let shortID = String(session.id.prefix(6))
        return directory.appendingPathComponent("\(stem) (\(shortID)).md", isDirectory: false)
    }

    @discardableResult
    public static func exportCollisionSafeMarkdown(
        session: MeetingSessionRecord,
        modeName: String,
        transcripts: [TranscriptEntry],
        directory: URL,
        pattern: String = "{date} {title}.md"
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let targetURL = resolveCollisionSafeExportURL(directory: directory, session: session, pattern: pattern)
        let markdown = ObsidianNoteExporter.renderMarkdown(
            session: session,
            modeName: modeName,
            transcripts: transcripts,
            answers: [],
            summaryMarkdown: session.summaryMarkdown,
            notepadText: session.notepadText
        )
        try markdown.write(to: targetURL, atomically: true, encoding: .utf8)
        return targetURL
    }

    public static func defaultHooksConfigURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent(MeetingEdition.storage, isDirectory: true)
            .appendingPathComponent("hooks.json", isDirectory: false)
    }

    public static func loadHooksConfig(from url: URL = defaultHooksConfigURL()) -> HooksConfig? {
        guard let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(HooksConfig.self, from: data),
              cfg.version == 0 else {
            return nil
        }
        return cfg
    }

    /// 异步触发已配置的本地 Hook 脚本（使用环境变量与独立参数传递元数据，避免 shell 注入）
    public static func dispatchHook(
        event: HookEventKind,
        sessionID: String,
        title: String,
        exportPath: String? = nil,
        configURL: URL = defaultHooksConfigURL()
    ) {
        guard let config = loadHooksConfig(from: configURL),
              let defs = config.on[event.rawValue],
              !defs.isEmpty else {
            return
        }
        for def in defs {
            let cmd = def.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { continue }
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/sh")
                proc.arguments = ["-c", cmd]
                var env = ProcessInfo.processInfo.environment
                env["TALLY_HOOK_EVENT"] = event.rawValue
                env["TALLY_SESSION_ID"] = sessionID
                env["TALLY_SESSION_TITLE"] = title
                if let exportPath {
                    env["TALLY_EXPORT_PATH"] = exportPath
                }
                proc.environment = env
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
            }
        }
    }
}
