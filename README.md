<div align="center">

# Tally Meeting

**Every decision, traced to the exact quote.**

Free native meeting recording, offline transcription, summaries, stealth live Q&A, and local CLI / MCP for **macOS and Windows**.
For coding agent notifications and mobile-native remote control, see [Tally Remote](https://github.com/daQzi/tally-remote).

<p>
  <img src="https://img.shields.io/badge/version-v0.11.3-0F8A6C?style=flat-square" alt="Version v0.11.3" />
  <img src="https://img.shields.io/badge/license-AGPL--3.0%20%2F%20Commercial-1E2022?style=flat-square" alt="AGPL-3.0-only or commercial license" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[简体中文](README.zh-CN.md) · [Website](https://tally.code1024.cc/tally-meeting/) · [Download](https://github.com/daQzi/tally-meeting/releases/latest) · [CLI & MCP Skill](docs/skills/tally-meeting/SKILL.md) · [Tally Remote](https://github.com/daQzi/tally-remote) · [WeChat](#wechat)

</div>

![Tally Meeting Overview — Dual-Track Recording, Offline Transcription & Stealth Live Q&A](assets/showcase/en/04-listen-notes.png)

---

## Tally Meeting v0.11.3

[Official installers](https://github.com/daQzi/tally-meeting/releases/latest) connect to Tally Cloud and require sign-in on first use (including free local usage). Source builds default to `opensource` mode with no login required; bring your own API keys, Ollama, or local speech models anytime.

| Product | Platforms | Highlights | Tier |
| --- | --- | --- | --- |
| **Tally Meeting** | macOS 15.2+ · Windows 10/11 x64 | Dual-track mic & system audio, offline ONNX / Apple transcription, three-view review (Memo / Summary / Audio Replay & Retranscribe), screen-share stealth live Q&A, speaker reuse, Markdown archiving, local CLI & zero-port Stdio MCP | **Free forever** for all local features & BYO API Key / Ollama (does not use Tally Remote computer slots) / **Meeting Pro** (optional hosted cloud AI & transcription credits) |

---

## Free vs. Meeting Pro

- **Permanently Free Local Capabilities**: Dual-track audio capture (native ScreenCaptureKit on macOS 15.2+, native WASAPI loopback on Windows — no virtual audio driver needed), local offline ONNX / Apple speech recognition, local dual-track audio retention and re-transcription, summary templates, AI terminology correction, screen-share stealth live Q&A, cross-meeting insights, tasks, personal weekly reports, local CLI / Stdio MCP, and your own API keys or Ollama.
- **Optional Meeting Pro**: Managed Tally Cloud AI and cloud transcription credits (3,000 monthly credits) when you prefer zero API key setup. Even after subscribing, hosted AI and hosted speech are opt-in and can be toggled independently. After expiry, all local recordings, transcripts, notes, and your own model providers remain fully usable.
- **Independent Product Boundary**: Tally Meeting runs completely standalone without registering remote hosts, occupying Tally Remote device slots, or bundling remote-control libraries.

---

## Core Workflow

### Workspace & Updates
- Opens at 1152 × 768 on macOS and Windows (scales gracefully on smaller displays). Switch between Workspace, History & Knowledge, Tasks, Insights, and Settings from the left sidebar; click the floating bar toggle to collapse into a draggable mini recorder.
- **Permissions & Checks** runs on first use (after sign-in in official/dev builds, immediately in Open Source). Only permissions for your chosen audio sources and recognition engine are requested. The 5-second dual-track sound test runs strictly locally and never saves or uploads audio.
- Official builds check updates on launch (macOS via Sparkle Ed25519 signature verification; Windows via verified installer handoff). Updates pause automatically during active recording, transcription, or summary generation.

### Meeting Reminders & Shortcuts
- Smart mic-activity detection notifies you after ~3 seconds when Tencent Meeting, Feishu, Teams, Zoom, or DingTalk uses the microphone (and suggests stopping after ~2 minutes of silence). Detection never captures audio or auto-starts recording. Optional macOS Calendar integration sends a reminder 5 minutes before meetings.
- Global start-recording shortcut: `Control + Option + Command + R` on macOS, `Ctrl + Alt + Shift + R` on Windows.

### Personal Follow-Up & Meeting Insights
- Highlight any quote in a transcript to save it as a task or decision, with one-click jump back to the original timestamp and audio. Link recurring meetings into a series for automatic briefings of the last three meetings' active decisions and open items.
- Search across titles, notes, summaries, and transcripts by keyword, project, series, or date range. Models only receive up to 12 excerpts that you preview and confirm first; every cited number links straight back to the source quote.
- **Personal Weekly Report** summarizes confirmed tasks (Monday–Sunday local time) with blocker flags and Markdown export — works locally with zero AI configuration. See the [dual-platform checklist](docs/meeting-0.5-checklist.md).

### Local CLI & Stdio MCP
- Expose your local meeting archive read-only to external coding assistants via the bundled CLI or zero-port Stdio MCP server. See [`docs/skills/tally-meeting/SKILL.md`](docs/skills/tally-meeting/SKILL.md).

---

## Build and Test

Clone this repository alone — SwiftPM and WPF libraries are bundled. Python 3.11+ verifies catalogs and pinned sources.

```sh
python3 scripts/sync_shared.py --check
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check
python3 scripts/sync_endpoints.py --check
python3 -m unittest discover -s scripts
```

### macOS (`macOS 15.2+ · Swift 6`)

```sh
cd apps/macos
./Scripts/run_tests.sh
./Scripts/package_meeting_dmg.sh --arm64   # Intel: --x86_64
```

### Windows x64 (`.NET 8 · Inno Setup 6`)

```powershell
dotnet run --project tests/WindowsListen/WindowsListen.csproj
.\apps\windows\scripts\build_meeting.ps1 -Configuration Release -Runtime win-x64
iscc apps\windows\installer\TallyMeeting.iss
```

---

## Configuration and Releases

Set `TALLY_BUILD_FLAVOR` before testing, compiling, and packaging. Without it, source builds use `opensource` even if local or injected Cloud settings exist. GitHub Releases only accept `official`.

| Flavor | App | Sign-in and Updates | macOS Bundle ID / Data Folder |
| --- | --- | --- | --- |
| `opensource` | Tally Meeting Open Source | Local only. No sign-in, subscription controls, hosted clients, or official update feed. | `app.tally.meeting.opensource` / `TallyMeetingOpenSource` |
| `dev` | Tally Meeting Dev | Same sign-in and Cloud access as official. No official update feed. | `app.tally.meeting.dev` / `TallyMeetingDev` |
| `official` | Tally Meeting | Sign in with a Tally account, including for free use. | `app.tally.meeting` / `TallyMeeting` |

- For `dev` or `official` builds, supply bare HTTPS `TALLY_CLOUD_URL` (plus `TALLY_PINNED_CA_ORIGINS` and `TALLY_CUSTOM_CA_PEM` together when required). Never commit local overrides or credentials.
- Edit `shared/i18n/meeting.json` and run `python3 scripts/sync_i18n.py --generate --check` to regenerate both desktop catalogs.
- Use `python3 scripts/sync_shared.py --update /path/to/tally-remote <COMMIT>` only when intentionally upgrading pinned desktop sources.
- **Official Desktop Updates**: Use a Meeting-specific Ed25519 key pair (`TALLY_SPARKLE_PUBLIC_KEY` variable + `TALLY_SPARKLE_PRIVATE_KEY` secret). Each release publishes both macOS DMGs (`arm64` / `x86_64`), both Sparkle ZIPs, Windows x64 installer, license archive, `appcast.xml`, `latest.json`, and `SHA256SUMS.txt`.

---

## WeChat

<img src="assets/wechat-qr.png" alt="Tally WeChat Group QR" width="220" />

---

## License

Original code is available under [AGPL-3.0-only](LICENSE) or a [separate commercial agreement](COMMERCIAL_LICENSE.md). Commercial use is allowed under the AGPL. Meeting Pro covers optional hosted services only. Earlier Apache-2.0 releases keep their terms. See [NOTICE](NOTICE), [THIRD_PARTY_LICENSES/](THIRD_PARTY_LICENSES/), and [CLA.md](CLA.md).

[v0.10.0 · Supplemental third-party notices](HISTORICAL_NOTICES.md)
