import Foundation

/// 本地 CLI 与零端口 Stdio MCP 协议核心路由器（驻留于 `TallyMeetingCore`，便于单测直接覆盖全部命令与 JSON-RPC 往返）。
/// 绝不开启任何网络监听端口；默认只读读取本地 SQLite，写操作仅限创建/拒绝待审阅 Proposal（绝不静默修改会议原文）。
public enum MeetingCLIAndMCPCore {
    public static let cliVersion = "0.11.2"

    public static func defaultMeetingDatabaseURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent(MeetingEdition.storage, isDirectory: true)
            .appendingPathComponent("knowledge.sqlite", isDirectory: false)
    }

    public struct CLIOutput: Sendable, Equatable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String

        public init(exitCode: Int32, stdout: String, stderr: String = "") {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    /// 执行本地 CLI 子命令（`doctor` / `meetings` / `folders` / `proposals`）
    public static func runCLI(arguments: [String], databaseURL: URL? = nil) -> CLIOutput {
        var args = arguments
        var jsonMode = false
        var explicitDBPath: String?

        var filtered: [String] = []
        var i = 0
        while i < args.count {
            let token = args[i]
            if token == "--json" {
                jsonMode = true
                i += 1
            } else if token == "--db", i + 1 < args.count {
                explicitDBPath = args[i + 1]
                i += 2
            } else {
                filtered.append(token)
                i += 1
            }
        }
        args = filtered
        let dbURL = explicitDBPath.map { URL(fileURLWithPath: $0) } ?? databaseURL ?? defaultMeetingDatabaseURL()

        guard let cmd = args.first else {
            return CLIOutput(exitCode: 0, stdout: usageText)
        }

        switch cmd {
        case "-h", "--help", "help":
            return CLIOutput(exitCode: 0, stdout: usageText)
        case "-v", "--version", "version":
            return CLIOutput(exitCode: 0, stdout: "tally-meeting-cli \(cliVersion)")
        case "doctor":
            return runDoctor(dbURL: dbURL, jsonMode: jsonMode)
        case "folders":
            return runFolders(dbURL: dbURL, jsonMode: jsonMode)
        case "meetings":
            return runMeetings(subargs: Array(args.dropFirst()), dbURL: dbURL, jsonMode: jsonMode)
        case "proposals":
            return runProposals(subargs: Array(args.dropFirst()), dbURL: dbURL, jsonMode: jsonMode)
        default:
            return CLIOutput(exitCode: 2, stdout: "", stderr: "Unknown command '\(cmd)'. Run 'tally-meeting-cli --help'.")
        }
    }

    private static let usageText = """
    Tally Meeting Local CLI & Zero-Port Stdio MCP Server (\(cliVersion))

    Usage:
      tally-meeting-cli [--json] [--db <path>] doctor
      tally-meeting-cli [--json] [--db <path>] folders
      tally-meeting-cli [--json] [--db <path>] meetings list [--query <q>] [--folder <f>] [--limit <n>]
      tally-meeting-cli [--json] [--db <path>] meetings get <meeting_id>
      tally-meeting-cli [--json] [--db <path>] meetings transcript <meeting_id> [--offset <n>] [--limit <n>]
      tally-meeting-cli [--json] [--db <path>] meetings search <query> [--limit <n>]
      tally-meeting-cli [--json] [--db <path>] meetings export <meeting_id> [--output <path>]
      tally-meeting-cli [--json] [--db <path>] proposals create --meeting <id> --kind <summary|memo> --content <text>
      tally-meeting-cli [--json] [--db <path>] proposals list [--meeting <id>] [--status <pending|applied|declined>]
      tally-meeting-cli [--json] [--db <path>] proposals show <proposal_id>
      tally-meeting-cli [--json] [--db <path>] proposals decline <proposal_id>
      tally-meeting-cli [--db <path>] mcp [--meeting <meeting_id>]
    """

    // MARK: - Subcommands

    private static func runDoctor(dbURL: URL, jsonMode: Bool) -> CLIOutput {
        let exists = FileManager.default.fileExists(atPath: dbURL.path)
        var opened = false
        var schemaOK = false
        var errMsg: String?

        if !exists {
            errMsg = "database file does not exist"
        } else {
            do {
                let store = try LocalKnowledgeFTSStore(readOnlyDatabaseURL: dbURL)
                opened = true
                try store.verifySchemaHealth()
                schemaOK = true
            } catch {
                errMsg = error.localizedDescription
            }
        }
        let ready = opened && schemaOK
        if jsonMode {
            let payload: [String: Any] = [
                "command": "doctor",
                "cli_version": cliVersion,
                "ready": ready,
                "database": [
                    "path": dbURL.path,
                    "exists": exists,
                    "opened_read_only": opened,
                    "schema_ready": schemaOK,
                    "error": errMsg as Any
                ]
            ]
            return CLIOutput(exitCode: ready ? 0 : 1, stdout: encodeJSON(payload))
        }
        let text = """
        Tally Meeting CLI \(cliVersion)
        Ready: \(ready ? "yes" : "no")
        Database: \(dbURL.path)
        Exists: \(exists ? "yes" : "no")
        Opened read-only: \(opened ? "yes" : "no")
        Schema ready: \(schemaOK ? "yes" : "no")\(errMsg.map { "\nError: \($0)" } ?? "")
        """
        return CLIOutput(exitCode: ready ? 0 : 1, stdout: text)
    }

    private static func runFolders(dbURL: URL, jsonMode: Bool) -> CLIOutput {
        do {
            let store = try LocalKnowledgeFTSStore(readOnlyDatabaseURL: dbURL)
            let folders = try store.listFolders()
            if jsonMode {
                return CLIOutput(exitCode: 0, stdout: encodeJSON(["command": "folders", "folders": folders]))
            }
            return CLIOutput(exitCode: 0, stdout: folders.isEmpty ? "No folders found." : folders.joined(separator: "\n"))
        } catch {
            return CLIOutput(exitCode: 1, stdout: "", stderr: error.localizedDescription)
        }
    }

    private static func runMeetings(subargs: [String], dbURL: URL, jsonMode: Bool) -> CLIOutput {
        guard let action = subargs.first else {
            return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing meetings subcommand (list|get|transcript|search|export).")
        }
        let rest = Array(subargs.dropFirst())

        do {
            let store = try LocalKnowledgeFTSStore(readOnlyDatabaseURL: dbURL)
            switch action {
            case "list":
                let query = flagValue("--query", in: rest)
                let folder = flagValue("--folder", in: rest)
                let limit = min(100, max(1, Int(flagValue("--limit", in: rest) ?? "20") ?? 20))
                let sessions = try store.listMeetingSessions(limit: limit, folderPath: folder, query: query)
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON([
                        "command": "meetings.list",
                        "meetings": sessions.map(serializeSessionBrief)
                    ]))
                }
                if sessions.isEmpty { return CLIOutput(exitCode: 0, stdout: "No meetings found.") }
                let lines = sessions.map { "\($0.id)  \($0.windowTitle)\($0.folderPath.isEmpty ? "" : "  [\($0.folderPath)]")" }
                return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n"))

            case "get":
                guard let id = rest.first, !id.isEmpty else {
                    return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing meeting_id.")
                }
                guard let session = try store.listMeetingSessions(limit: 1, id: id).first else {
                    return CLIOutput(exitCode: 1, stdout: "", stderr: "Meeting not found: \(id)")
                }
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON([
                        "command": "meetings.get",
                        "meeting": serializeSessionDetail(session)
                    ]))
                }
                let text = "# \(session.windowTitle)\nID: \(session.id)\nFolder: \(session.folderPath)\n\n## Memo\n\(session.notepadText)\n\n## Summary\n\(session.summaryMarkdown)"
                return CLIOutput(exitCode: 0, stdout: text)

            case "transcript":
                guard let id = rest.first, !id.isEmpty else {
                    return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing meeting_id.")
                }
                let offset = max(0, Int(flagValue("--offset", in: rest) ?? "0") ?? 0)
                let limit = min(80, max(1, Int(flagValue("--limit", in: rest) ?? "40") ?? 40))
                let fetched = try store.fetchTranscriptLines(sessionId: id, limit: limit + 1, offset: offset)
                let hasMore = fetched.count > limit
                let page = Array(fetched.prefix(limit))
                let nextOffset: Any = hasMore ? (offset + limit) : NSNull()
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON([
                        "command": "meetings.transcript",
                        "meeting_id": id,
                        "lines": page.map(serializeTranscriptLine),
                        "pagination": [
                            "offset": offset,
                            "limit": limit,
                            "returned": page.count,
                            "has_more": hasMore,
                            "next_offset": nextOffset
                        ]
                    ]))
                }
                let lines = page.map { "[\($0.formattedElapsedTime)] \($0.resolvedSpeakerLabel): \($0.text)" }
                return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n"))

            case "search":
                guard let query = rest.first, !query.isEmpty else {
                    return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing search query.")
                }
                let limit = min(50, max(1, Int(flagValue("--limit", in: rest) ?? "10") ?? 10))
                let hits = try store.searchAcrossPastMeetings(query: query, limit: limit)
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON([
                        "command": "meetings.search",
                        "query": query,
                        "hits": hits.map(serializeHit)
                    ]))
                }
                if hits.isEmpty { return CLIOutput(exitCode: 0, stdout: "No matches.") }
                let lines = hits.map { "[\($0.sessionId)] \($0.windowTitle) (\($0.speaker)): \($0.content)" }
                return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n"))

            case "export":
                guard let id = rest.first, !id.isEmpty else {
                    return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing meeting_id.")
                }
                guard let session = try store.listMeetingSessions(limit: 1, id: id).first else {
                    return CLIOutput(exitCode: 1, stdout: "", stderr: "Meeting not found: \(id)")
                }
                let lines = try store.fetchTranscriptLines(sessionId: id, limit: 4000, offset: 0)
                let md = ObsidianNoteExporter.renderMarkdown(
                    session: session,
                    modeName: session.modeId,
                    transcripts: lines,
                    answers: [],
                    summaryMarkdown: session.summaryMarkdown,
                    notepadText: session.notepadText
                )
                if let outPath = flagValue("--output", in: rest), !outPath.isEmpty {
                    let outURL = URL(fileURLWithPath: (outPath as NSString).expandingTildeInPath)
                    try md.write(to: outURL, atomically: true, encoding: .utf8)
                    if jsonMode {
                        return CLIOutput(exitCode: 0, stdout: encodeJSON(["command": "meetings.export", "path": outURL.path]))
                    }
                    return CLIOutput(exitCode: 0, stdout: "Exported to \(outURL.path)")
                }
                return CLIOutput(exitCode: 0, stdout: md)

            default:
                return CLIOutput(exitCode: 2, stdout: "", stderr: "Unknown meetings subcommand: \(action)")
            }
        } catch {
            return CLIOutput(exitCode: 1, stdout: "", stderr: error.localizedDescription)
        }
    }

    private static func runProposals(subargs: [String], dbURL: URL, jsonMode: Bool) -> CLIOutput {
        guard let action = subargs.first else {
            return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing proposals subcommand (create|list|show|decline).")
        }
        let rest = Array(subargs.dropFirst())

        do {
            let needsWrite = (action == "create" || action == "decline")
            let store = needsWrite
                ? try LocalKnowledgeFTSStore(databaseURL: dbURL)
                : try LocalKnowledgeFTSStore(readOnlyDatabaseURL: dbURL)

            switch action {
            case "create":
                guard let meetingId = flagValue("--meeting", in: rest), !meetingId.isEmpty else {
                    return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing --meeting <id>.")
                }
                let kind = flagValue("--kind", in: rest) ?? "summary"
                let content: String
                if let c = flagValue("--content", in: rest) {
                    content = c
                } else if let file = flagValue("--content-file", in: rest) {
                    content = try String(contentsOfFile: file, encoding: .utf8)
                } else {
                    return CLIOutput(exitCode: 2, stdout: "", stderr: "Pass --content or --content-file.")
                }
                let proposal = try store.createProposal(meetingId: meetingId, kind: kind, proposedContent: content, source: "cli")
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON(["command": "proposals.create", "proposal": serializeProposal(proposal)]))
                }
                return CLIOutput(exitCode: 0, stdout: "Staged proposal \(proposal.id) for meeting \(meetingId) (pending desktop review).")

            case "list":
                let meetingId = flagValue("--meeting", in: rest)
                let status = flagValue("--status", in: rest)
                let items = try store.listProposals(meetingId: meetingId, status: status, limit: 50)
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON([
                        "command": "proposals.list",
                        "proposals": items.map(serializeProposal)
                    ]))
                }
                if items.isEmpty { return CLIOutput(exitCode: 0, stdout: "No proposals found.") }
                return CLIOutput(exitCode: 0, stdout: items.map { "\($0.status)  \($0.kind)  \($0.meetingId)  \($0.id)" }.joined(separator: "\n"))

            case "show":
                guard let id = rest.first, !id.isEmpty, let prop = try store.getProposal(id: id) else {
                    return CLIOutput(exitCode: 1, stdout: "", stderr: "Proposal not found.")
                }
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON(["command": "proposals.show", "proposal": serializeProposal(prop)]))
                }
                return CLIOutput(exitCode: 0, stdout: "ID: \(prop.id)\nStatus: \(prop.status)\n\n\(prop.diffText)")

            case "decline":
                guard let id = rest.first, !id.isEmpty else {
                    return CLIOutput(exitCode: 2, stdout: "", stderr: "Missing proposal_id.")
                }
                let resolved = try store.resolveProposal(id: id, apply: false)
                if jsonMode {
                    return CLIOutput(exitCode: 0, stdout: encodeJSON(["command": "proposals.decline", "proposal": serializeProposal(resolved)]))
                }
                return CLIOutput(exitCode: 0, stdout: "Declined proposal \(resolved.id).")

            default:
                return CLIOutput(exitCode: 2, stdout: "", stderr: "Unknown proposals subcommand: \(action)")
            }
        } catch {
            return CLIOutput(exitCode: 1, stdout: "", stderr: error.localizedDescription)
        }
    }

    // MARK: - Zero-Port Stdio JSON-RPC 2.0 MCP Handler

    public final class StdioMCPHandler: @unchecked Sendable {
        private let databaseURL: URL
        private let scopedMeetingID: String?
        private let inMemoryStore: LocalKnowledgeFTSStore?

        public init(databaseURL: URL? = nil, scopedMeetingID: String? = nil, store: LocalKnowledgeFTSStore? = nil) {
            self.databaseURL = databaseURL ?? MeetingCLIAndMCPCore.defaultMeetingDatabaseURL()
            self.scopedMeetingID = scopedMeetingID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? scopedMeetingID
                : nil
            self.inMemoryStore = store
        }

        /// 处理单行 JSON-RPC 2.0 请求，返回响应 JSON 字符串（notification 返回 nil）
        public func handleRequestLine(_ rawLine: String) -> String? {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = req["method"] as? String else {
                return nil
            }
            let id = req["id"]
            let params = (req["params"] as? [String: Any]) ?? [:]

            // Notifications (no id) require no response
            if id == nil { return nil }
            let requestID = id!

            switch method {
            case "initialize":
                let result: [String: Any] = [
                    "protocolVersion": "2024-11-05",
                    "serverInfo": [
                        "name": "tally-meeting",
                        "version": MeetingCLIAndMCPCore.cliVersion
                    ],
                    "capabilities": [
                        "tools": ["listChanged": false]
                    ],
                    "instructions": "Local zero-port access to Tally Meeting SQLite database. Start with list_meetings or list_folders, call get_meeting before get_meeting_transcript (paginated, max 60 lines/page), and use propose_summary_edit / propose_memo_edit to stage edits for desktop review. Never access SQLite directly or invent meeting records."
                ]
                return encodeJSON(["jsonrpc": "2.0", "id": requestID, "result": result])

            case "ping":
                return encodeJSON(["jsonrpc": "2.0", "id": requestID, "result": [:]])

            case "tools/list":
                return encodeJSON(["jsonrpc": "2.0", "id": requestID, "result": ["tools": toolDefinitions()]])

            case "tools/call":
                guard let toolName = params["name"] as? String else {
                    return errorResponse(id: requestID, code: -32602, message: "Missing tool name")
                }
                let args = (params["arguments"] as? [String: Any]) ?? [:]
                return handleToolCall(id: requestID, name: toolName, args: args)

            default:
                return errorResponse(id: requestID, code: -32601, message: "Method not found: \(method)")
            }
        }

        private func openStore(write: Bool) throws -> LocalKnowledgeFTSStore {
            if let inMemoryStore { return inMemoryStore }
            return write
                ? try LocalKnowledgeFTSStore(databaseURL: databaseURL)
                : try LocalKnowledgeFTSStore(readOnlyDatabaseURL: databaseURL)
        }

        private func checkScope(meetingId: String) -> String? {
            if let scopedMeetingID, scopedMeetingID != meetingId {
                return "This MCP server is scoped to meeting '\(scopedMeetingID)' only."
            }
            return nil
        }

        private func handleToolCall(id: Any, name: String, args: [String: Any]) -> String {
            do {
                switch name {
                case "list_meetings":
                    if scopedMeetingID != nil {
                        return toolErrorResult(id: id, message: "list_meetings is disabled in single-meeting scoped mode.")
                    }
                    let store = try openStore(write: false)
                    let query = args["query"] as? String
                    let folder = args["folder_path"] as? String
                    let limit = min(50, max(1, (args["limit"] as? Int) ?? 15))
                    let sessions = try store.listMeetingSessions(limit: limit, folderPath: folder, query: query)
                    return toolJSONResult(id: id, payload: ["meetings": sessions.map(serializeSessionBrief)])

                case "list_folders":
                    let store = try openStore(write: false)
                    return toolJSONResult(id: id, payload: ["folders": try store.listFolders()])

                case "get_meeting":
                    guard let meetingId = args["meeting_id"] as? String, !meetingId.isEmpty else {
                        return toolErrorResult(id: id, message: "meeting_id is required")
                    }
                    if let scopeErr = checkScope(meetingId: meetingId) { return toolErrorResult(id: id, message: scopeErr) }
                    let store = try openStore(write: false)
                    guard let session = try store.listMeetingSessions(limit: 1, id: meetingId).first else {
                        return toolErrorResult(id: id, message: "Meeting not found: \(meetingId)")
                    }
                    return toolJSONResult(id: id, payload: ["meeting": serializeSessionDetail(session)])

                case "get_meeting_transcript":
                    guard let meetingId = args["meeting_id"] as? String, !meetingId.isEmpty else {
                        return toolErrorResult(id: id, message: "meeting_id is required")
                    }
                    if let scopeErr = checkScope(meetingId: meetingId) { return toolErrorResult(id: id, message: scopeErr) }
                    let offset = max(0, (args["offset"] as? Int) ?? 0)
                    let limit = min(60, max(1, (args["limit"] as? Int) ?? 30))
                    let store = try openStore(write: false)
                    let fetched = try store.fetchTranscriptLines(sessionId: meetingId, limit: limit + 1, offset: offset)
                    let hasMore = fetched.count > limit
                    let page = Array(fetched.prefix(limit))
                    return toolJSONResult(id: id, payload: [
                        "meeting_id": meetingId,
                        "lines": page.map(serializeTranscriptLine),
                        "pagination": [
                            "offset": offset,
                            "limit": limit,
                            "has_more": hasMore,
                            "next_offset": hasMore ? (offset + limit) : NSNull()
                        ]
                    ])

                case "search_meetings":
                    if scopedMeetingID != nil {
                        return toolErrorResult(id: id, message: "search_meetings is disabled in single-meeting scoped mode.")
                    }
                    guard let query = args["query"] as? String, !query.isEmpty else {
                        return toolErrorResult(id: id, message: "query is required")
                    }
                    let limit = min(20, max(1, (args["limit"] as? Int) ?? 8))
                    let store = try openStore(write: false)
                    let hits = try store.searchAcrossPastMeetings(query: query, limit: limit)
                    return toolJSONResult(id: id, payload: ["hits": hits.map(serializeHit)])

                case "propose_summary_edit", "propose_memo_edit":
                    guard let meetingId = args["meeting_id"] as? String, !meetingId.isEmpty,
                          let content = args["content"] as? String, !content.isEmpty else {
                        return toolErrorResult(id: id, message: "meeting_id and content are required")
                    }
                    if let scopeErr = checkScope(meetingId: meetingId) { return toolErrorResult(id: id, message: scopeErr) }
                    let kind = name == "propose_memo_edit" ? "memo" : "summary"
                    let store = try openStore(write: true)
                    let prop = try store.createProposal(meetingId: meetingId, kind: kind, proposedContent: content, source: "mcp")
                    return toolJSONResult(id: id, payload: [
                        "proposal": serializeProposal(prop),
                        "note": "Staged as pending. A human must apply or decline it inside the Tally Meeting desktop app."
                    ])

                case "list_proposals":
                    let meetingId = scopedMeetingID ?? (args["meeting_id"] as? String)
                    let status = args["status"] as? String
                    let store = try openStore(write: false)
                    let items = try store.listProposals(meetingId: meetingId, status: status, limit: 30)
                    return toolJSONResult(id: id, payload: ["proposals": items.map(serializeProposal)])

                case "decline_proposal":
                    guard let proposalId = args["proposal_id"] as? String, !proposalId.isEmpty else {
                        return toolErrorResult(id: id, message: "proposal_id is required")
                    }
                    let store = try openStore(write: true)
                    let resolved = try store.resolveProposal(id: proposalId, apply: false)
                    return toolJSONResult(id: id, payload: ["proposal": serializeProposal(resolved)])

                default:
                    return toolErrorResult(id: id, message: "Unknown tool: \(name)")
                }
            } catch {
                return toolErrorResult(id: id, message: error.localizedDescription)
            }
        }

        private func toolDefinitions() -> [[String: Any]] {
            var tools: [[String: Any]] = []
            if scopedMeetingID == nil {
                tools.append([
                    "name": "list_meetings",
                    "description": "List recent local Tally Meeting sessions with optional title query or folder_path filter.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "query": ["type": "string"],
                            "folder_path": ["type": "string"],
                            "limit": ["type": "integer"]
                        ]
                    ]
                ])
                tools.append([
                    "name": "list_folders",
                    "description": "List available meeting folders in local Tally Meeting.",
                    "inputSchema": ["type": "object", "properties": [:]]
                ])
                tools.append([
                    "name": "search_meetings",
                    "description": "Full-text search across past local meeting transcripts.",
                    "inputSchema": [
                        "type": "object",
                        "required": ["query"],
                        "properties": [
                            "query": ["type": "string"],
                            "limit": ["type": "integer"]
                        ]
                    ]
                ])
            }
            tools.append(contentsOf: [
                [
                    "name": "get_meeting",
                    "description": "Get structured details (title, folder, memo, summary) for one meeting_id.",
                    "inputSchema": [
                        "type": "object",
                        "required": ["meeting_id"],
                        "properties": ["meeting_id": ["type": "string"]]
                    ]
                ],
                [
                    "name": "get_meeting_transcript",
                    "description": "Read paginated transcript lines (max 60 lines per page) with next_offset.",
                    "inputSchema": [
                        "type": "object",
                        "required": ["meeting_id"],
                        "properties": [
                            "meeting_id": ["type": "string"],
                            "offset": ["type": "integer"],
                            "limit": ["type": "integer"]
                        ]
                    ]
                ],
                [
                    "name": "propose_summary_edit",
                    "description": "Stage a summary revision proposal (never overwrites silently; reviewed in desktop app).",
                    "inputSchema": [
                        "type": "object",
                        "required": ["meeting_id", "content"],
                        "properties": [
                            "meeting_id": ["type": "string"],
                            "content": ["type": "string"]
                        ]
                    ]
                ],
                [
                    "name": "propose_memo_edit",
                    "description": "Stage a memo revision proposal (never overwrites silently; reviewed in desktop app).",
                    "inputSchema": [
                        "type": "object",
                        "required": ["meeting_id", "content"],
                        "properties": [
                            "meeting_id": ["type": "string"],
                            "content": ["type": "string"]
                        ]
                    ]
                ],
                [
                    "name": "list_proposals",
                    "description": "List staged meeting proposals.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "meeting_id": ["type": "string"],
                            "status": ["type": "string"]
                        ]
                    ]
                ],
                [
                    "name": "decline_proposal",
                    "description": "Decline a pending proposal without modifying the meeting.",
                    "inputSchema": [
                        "type": "object",
                        "required": ["proposal_id"],
                        "properties": ["proposal_id": ["type": "string"]]
                    ]
                ]
            ])
            return tools
        }

        private func toolJSONResult(id: Any, payload: [String: Any]) -> String {
            let text = encodeJSON(payload)
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "content": [["type": "text", "text": text]],
                    "isError": false
                ]
            ])
        }

        private func toolErrorResult(id: Any, message: String) -> String {
            encodeJSON([
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "content": [["type": "text", "text": message]],
                    "isError": true
                ]
            ])
        }

        private func errorResponse(id: Any, code: Int, message: String) -> String {
            encodeJSON([
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": code, "message": message]
            ])
        }
    }

    // MARK: - Serialization Helpers

    private static func flagValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func isoDate(_ date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }

    private static func serializeSessionBrief(_ s: MeetingSessionRecord) -> [String: Any] {
        [
            "id": s.id,
            "title": s.windowTitle,
            "started_at": isoDate(s.startedAt),
            "folder_path": s.folderPath,
            "template_id": s.templateId,
            "has_summary": !s.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "has_audio": !s.audioFilePath.isEmpty
        ]
    }

    private static func serializeSessionDetail(_ s: MeetingSessionRecord) -> [String: Any] {
        [
            "id": s.id,
            "title": s.windowTitle,
            "started_at": isoDate(s.startedAt),
            "ended_at": s.endedAt.map(isoDate) as Any,
            "folder_path": s.folderPath,
            "template_id": s.templateId,
            "calendar_series_id": s.calendarSeriesId,
            "memo": s.notepadText,
            "summary_markdown": s.summaryMarkdown
        ]
    }

    private static func serializeTranscriptLine(_ line: TranscriptEntry) -> [String: Any] {
        [
            "row_id": line.dbRowID as Any,
            "elapsed_seconds": Int(line.elapsedSeconds.rounded()),
            "time": line.formattedElapsedTime,
            "speaker": line.resolvedSpeakerLabel,
            "text": line.text
        ]
    }

    private static func serializeHit(_ h: PastMeetingHit) -> [String: Any] {
        [
            "meeting_id": h.sessionId,
            "meeting_title": h.windowTitle,
            "started_at": isoDate(h.startedAt),
            "speaker": h.speaker,
            "elapsed_seconds": Int(h.elapsedSeconds.rounded()),
            "content": h.content
        ]
    }

    private static func serializeProposal(_ p: MeetingProposalRecord) -> [String: Any] {
        [
            "id": p.id,
            "meeting_id": p.meetingId,
            "kind": p.kind,
            "source": p.source,
            "status": p.status,
            "created_at": isoDate(p.createdAt),
            "diff": p.diffText
        ]
    }

    private static func encodeJSON(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}
