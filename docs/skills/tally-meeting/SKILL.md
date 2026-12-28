---
name: tally-meeting
description: Read local Tally Meeting sessions, notes, summaries, paginated transcripts, and search across past meetings, or stage a reviewed summary/memo edit proposal via the zero-port local CLI and Stdio MCP server.
---

# Tally Meeting (Local CLI & Stdio MCP)

Use Tally Meeting's local CLI (`tally-meeting-cli`) or Stdio MCP server (`tally-meeting-cli mcp` on macOS, `TallyMeeting.exe --mcp` on Windows) to inspect meeting context without any cloud dependency or open network port.

## Rules

1. **Never query or mutate `knowledge.sqlite` directly.** Always use the CLI or MCP server so schema compatibility, soft-deletes, and FTS5 indexes stay intact.
2. **Start with structured context before transcripts.** Call `list_meetings` (or `list_folders`) → `get_meeting` first. Only call `get_meeting_transcript` when verbatim evidence is needed, and page with `next_offset` (capped at 60 lines per page).
3. **Never silently overwrite user notes.** To suggest an improved summary or memo, call `propose_summary_edit` or `propose_memo_edit` (or `proposals create`). Proposals stay `pending` until the user reviews the Unified Diff inside the Tally Meeting desktop app and explicitly clicks **Apply**.
4. **Check readiness first with `doctor`.** Run `tally-meeting-cli --json doctor` before assuming the database is missing.

## Stdio MCP Configuration

macOS (bundled inside `Tally Meeting.app`):
```json
{
  "mcpServers": {
    "tally-meeting": {
      "command": "/Applications/Tally Meeting.app/Contents/MacOS/tally-meeting-cli",
      "args": ["mcp"]
    }
  }
}
```

Windows:
```json
{
  "mcpServers": {
    "tally-meeting": {
      "command": "C:\\Program Files\\Tally Meeting\\TallyMeeting.exe",
      "args": ["--mcp"]
    }
  }
}
```
