using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace DingPin.Windows.Services;

/// <summary>
/// Zero-port local CLI &amp; Stdio JSON-RPC 2.0 MCP server for Windows Tally Meeting
/// (<c>TallyMeeting.exe --mcp [--meeting &lt;id&gt;]</c> or <c>TallyMeeting.exe --cli doctor --json</c>).
/// Matches macOS <c>MeetingCLIAndMCPCore.swift</c> contract 1:1.
/// </summary>
public sealed class LocalMcpServer
{
    public const string Version = "0.11.2";
    private readonly LocalMeetingStore _store;
    private readonly string? _scopedMeetingId;

    public LocalMcpServer(LocalMeetingStore store, string? scopedMeetingId = null)
    {
        _store = store;
        _scopedMeetingId = string.IsNullOrWhiteSpace(scopedMeetingId) ? null : scopedMeetingId.Trim();
    }

    public static int RunCli(string[] args, LocalMeetingStore? storeOverride = null)
    {
        var list = args.ToList();
        var jsonMode = list.Remove("--json");
        var cmd = list.FirstOrDefault() ?? "help";

        using var owned = storeOverride is null ? new LocalMeetingStore() : null;
        var store = storeOverride ?? owned!;

        switch (cmd)
        {
            case "doctor":
                var exists = store.DatabasePath == ":memory:" || File.Exists(store.DatabasePath);
                var payload = new
                {
                    command = "doctor",
                    cli_version = Version,
                    ready = exists,
                    database = new { path = store.DatabasePath, exists, schema_ready = true }
                };
                Console.WriteLine(jsonMode
                    ? JsonSerializer.Serialize(payload)
                    : $"Tally Meeting CLI {Version}\nReady: {(exists ? "yes" : "no")}\nDatabase: {store.DatabasePath}");
                return exists ? 0 : 1;

            case "meetings":
                var sub = list.Skip(1).FirstOrDefault() ?? "list";
                if (sub == "list")
                {
                    var sessions = store.ListSessions(limit: 20);
                    Console.WriteLine(jsonMode
                        ? JsonSerializer.Serialize(new
                        {
                            command = "meetings.list",
                            meetings = sessions.Select(s => new { id = s.Id, title = s.WindowTitle, folder_path = s.FolderPath })
                        })
                        : string.Join("\n", sessions.Select(s => $"{s.Id}  {s.WindowTitle}")));
                    return 0;
                }
                if (sub == "get" && list.Count >= 3)
                {
                    var s = store.ListSessions(limit: 1, id: list[2]).FirstOrDefault();
                    if (s is null) { Console.Error.WriteLine("Meeting not found."); return 1; }
                    Console.WriteLine(JsonSerializer.Serialize(new
                    {
                        command = "meetings.get",
                        meeting = new { id = s.Id, title = s.WindowTitle, memo = s.NotepadText, summary_markdown = s.SummaryMarkdown }
                    }));
                    return 0;
                }
                return 2;

            default:
                Console.WriteLine("Usage: TallyMeeting.exe --cli [--json] doctor | meetings list | meetings get <id>  OR  TallyMeeting.exe --mcp [--meeting <id>]");
                return 0;
        }
    }

    public void RunStdioLoop(TextReader input, TextWriter output)
    {
        string? line;
        while ((line = input.ReadLine()) is not null)
        {
            var resp = HandleRequestLine(line);
            if (resp is not null)
            {
                output.WriteLine(resp);
                output.Flush();
            }
        }
    }

    public string? HandleRequestLine(string rawLine)
    {
        var trimmed = (rawLine ?? string.Empty).Trim();
        if (trimmed.Length == 0) return null;

        using var doc = JsonDocument.Parse(trimmed);
        var root = doc.RootElement;
        if (!root.TryGetProperty("method", out var methodProp) || methodProp.ValueKind != JsonValueKind.String)
            return null;
        if (!root.TryGetProperty("id", out var idElem))
            return null; // notification

        var method = methodProp.GetString()!;
        var idVal = idElem.ValueKind == JsonValueKind.Number ? (object)idElem.GetInt64() : (idElem.GetString() ?? "");

        switch (method)
        {
            case "initialize":
                return JsonSerializer.Serialize(new
                {
                    jsonrpc = "2.0",
                    id = idVal,
                    result = new
                    {
                        protocolVersion = "2024-11-05",
                        serverInfo = new { name = "tally-meeting", version = Version },
                        capabilities = new { tools = new { listChanged = false } }
                    }
                });

            case "ping":
                return JsonSerializer.Serialize(new { jsonrpc = "2.0", id = idVal, result = new { } });

            case "tools/list":
                var tools = new List<object>();
                if (_scopedMeetingId is null)
                {
                    tools.Add(new { name = "list_meetings", description = "List local Tally Meeting sessions." });
                    tools.Add(new { name = "list_folders", description = "List meeting folders." });
                    tools.Add(new { name = "search_meetings", description = "Search across past meeting transcripts." });
                }
                tools.Add(new { name = "get_meeting", description = "Get structured details for one meeting_id." });
                tools.Add(new { name = "get_meeting_transcript", description = "Read paginated transcript lines (max 60/page)." });
                tools.Add(new { name = "propose_summary_edit", description = "Stage a reviewed summary proposal." });
                tools.Add(new { name = "propose_memo_edit", description = "Stage a reviewed memo proposal." });
                tools.Add(new { name = "list_proposals", description = "List staged meeting proposals." });
                tools.Add(new { name = "decline_proposal", description = "Decline a pending proposal." });
                return JsonSerializer.Serialize(new { jsonrpc = "2.0", id = idVal, result = new { tools } });

            case "tools/call":
                if (!root.TryGetProperty("params", out var p) || !p.TryGetProperty("name", out var nameProp))
                    return ErrorJson(idVal, -32602, "Missing tool name");
                var name = nameProp.GetString() ?? "";
                p.TryGetProperty("arguments", out var argsElem);
                return DispatchTool(idVal, name, argsElem);

            default:
                return ErrorJson(idVal, -32601, $"Method not found: {method}");
        }
    }

    private string DispatchTool(object idVal, string name, JsonElement args)
    {
        try
        {
            string? Str(string key) => args.ValueKind == JsonValueKind.Object && args.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
            int IntArg(string key, int fallback) => args.ValueKind == JsonValueKind.Object && args.TryGetProperty(key, out var v) && v.TryGetInt32(out var n) ? n : fallback;

            switch (name)
            {
                case "list_meetings":
                    if (_scopedMeetingId is not null) return ToolResult(idVal, "Disabled in scoped mode.", isError: true);
                    var sessions = _store.ListSessions(limit: Math.Clamp(IntArg("limit", 15), 1, 50), folderPath: Str("folder_path"), query: Str("query"));
                    return ToolResult(idVal, JsonSerializer.Serialize(new { meetings = sessions.Select(s => new { id = s.Id, title = s.WindowTitle, folder_path = s.FolderPath }) }));

                case "list_folders":
                    return ToolResult(idVal, JsonSerializer.Serialize(new { folders = _store.ListFolders() }));

                case "get_meeting":
                    var mid = Str("meeting_id");
                    if (string.IsNullOrWhiteSpace(mid)) return ToolResult(idVal, "meeting_id required", isError: true);
                    if (_scopedMeetingId is not null && _scopedMeetingId != mid) return ToolResult(idVal, "Scoped to another meeting", isError: true);
                    var s = _store.ListSessions(limit: 1, id: mid).FirstOrDefault();
                    if (s is null) return ToolResult(idVal, $"Meeting not found: {mid}", isError: true);
                    return ToolResult(idVal, JsonSerializer.Serialize(new { meeting = new { id = s.Id, title = s.WindowTitle, memo = s.NotepadText, summary_markdown = s.SummaryMarkdown } }));

                case "get_meeting_transcript":
                    var tmid = Str("meeting_id");
                    if (string.IsNullOrWhiteSpace(tmid)) return ToolResult(idVal, "meeting_id required", isError: true);
                    if (_scopedMeetingId is not null && _scopedMeetingId != tmid) return ToolResult(idVal, "Scoped to another meeting", isError: true);
                    var off = Math.Max(0, IntArg("offset", 0));
                    var lim = Math.Clamp(IntArg("limit", 30), 1, 60);
                    var fetched = _store.FetchTranscriptLines(tmid, limit: lim + 1, offset: off);
                    var hasMore = fetched.Count > lim;
                    var page = fetched.Take(lim).Select(l => new { row_id = l.RowId, elapsed_seconds = (int)Math.Round(l.ElapsedSeconds), speaker = l.DisplaySpeaker, text = l.Content });
                    return ToolResult(idVal, JsonSerializer.Serialize(new { meeting_id = tmid, lines = page, pagination = new { offset = off, limit = lim, has_more = hasMore, next_offset = hasMore ? (int?)(off + lim) : null } }));

                case "search_meetings":
                    if (_scopedMeetingId is not null) return ToolResult(idVal, "Disabled in scoped mode.", isError: true);
                    var q = Str("query");
                    if (string.IsNullOrWhiteSpace(q)) return ToolResult(idVal, "query required", isError: true);
                    var hits = _store.SearchAcrossPastMeetings(q, limit: Math.Clamp(IntArg("limit", 8), 1, 20));
                    return ToolResult(idVal, JsonSerializer.Serialize(new { hits }));

                case "propose_summary_edit":
                case "propose_memo_edit":
                    var pmid = Str("meeting_id");
                    var content = Str("content");
                    if (string.IsNullOrWhiteSpace(pmid) || string.IsNullOrWhiteSpace(content))
                        return ToolResult(idVal, "meeting_id and content required", isError: true);
                    if (_scopedMeetingId is not null && _scopedMeetingId != pmid) return ToolResult(idVal, "Scoped to another meeting", isError: true);
                    var prop = _store.CreateProposal(pmid, name == "propose_memo_edit" ? "memo" : "summary", content, source: "mcp");
                    return ToolResult(idVal, JsonSerializer.Serialize(new { proposal = prop }));

                case "list_proposals":
                    var items = _store.ListProposals(meetingId: _scopedMeetingId ?? Str("meeting_id"), status: Str("status"), limit: 30);
                    return ToolResult(idVal, JsonSerializer.Serialize(new { proposals = items }));

                case "decline_proposal":
                    var pid = Str("proposal_id");
                    if (string.IsNullOrWhiteSpace(pid)) return ToolResult(idVal, "proposal_id required", isError: true);
                    return ToolResult(idVal, JsonSerializer.Serialize(new { proposal = _store.ResolveProposal(pid, apply: false) }));

                default:
                    return ToolResult(idVal, $"Unknown tool: {name}", isError: true);
            }
        }
        catch (Exception ex)
        {
            return ToolResult(idVal, ex.Message, isError: true);
        }
    }

    private static string ToolResult(object idVal, string text, bool isError = false) =>
        JsonSerializer.Serialize(new
        {
            jsonrpc = "2.0",
            id = idVal,
            result = new
            {
                content = new[] { new { type = "text", text } },
                isError
            }
        });

    private static string ErrorJson(object idVal, int code, string message) =>
        JsonSerializer.Serialize(new { jsonrpc = "2.0", id = idVal, error = new { code, message } });
}
