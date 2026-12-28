# Tally Meeting

Free native meeting transcription, summaries and live Q&A for macOS and Windows. [Download](https://github.com/daQzi/tally-meeting/releases/latest) · [Website](https://tally.code1024.cc) · [Tally Agent](https://github.com/daQzi/tally-agent)

Tally Meeting 是独立的桌面会议助手。分别采集麦克风和系统声音，支持本机离线语音识别、单会议三视图（速记 / 模板增强纪要 / 音频回放与重转写）、隐身实时问答、跨会议声纹复用、防碰撞 Markdown 自动归档，以及面向外部 Coding Agent 的本地 CLI 与零端口 Stdio MCP（`docs/skills/tally-meeting/SKILL.md`）。

**免费与 Tally Pro（一卡双享）**：全部本地能力（离线 ONNX / Apple 语音转写、本地双轨音频留存与重转写、纪要模板、AI 术语纠错、隐身实时问答、本地 CLI/MCP 与自带 API Key / Ollama）永久免费且不占用远程电脑名额。若账号已开通 Tally Pro（与 Tally Agent 共用会员），可额外可选启用免配 Key 的 Tally Cloud 托管 AI / 转写额度；Pro 到期后自动平滑回退到自有 Key 或本地模型，不锁定任何本机数据。

官方安装包已配置云服务，首次使用请登录 Tally 账号。自行编译时，默认不连接官方云端。

![Meeting](assets/showcase/zh/04-listen-notes.png)

## Build and test

Clone this repository alone. The SwiftPM and WPF libraries are included. Python 3.11+ verifies the catalogs and pinned sources.

~~~sh
python3 scripts/sync_shared.py --check
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check
python3 scripts/sync_endpoints.py --check
python3 -m unittest discover -s scripts
~~~

macOS 15.2+ · Swift 6

~~~sh
cd apps/macos
./Scripts/run_tests.sh
./Scripts/package_meeting_dmg.sh --arm64   # Intel: --x86_64
~~~

Windows x64 · .NET 8 · Inno Setup 6

~~~powershell
dotnet run --project tests/WindowsListen/WindowsListen.csproj
.\apps\windows\scripts\build_meeting.ps1 -Configuration Release -Runtime win-x64
iscc apps\windows\installer\TallyMeeting.iss
~~~

## Configuration and releases

Public builds have empty Cloud defaults. Official builds supply TALLY_CLOUD_URL and, when required, TALLY_PINNED_CA_ORIGINS and TALLY_CUSTOM_CA_PEM at build time. Never commit local overrides or credentials.

Edit shared/i18n/meeting.json and run python3 scripts/sync_i18n.py --generate --check to regenerate both desktop catalogs. Use python3 scripts/sync_shared.py --update /path/to/tally-agent COMMIT only when upgrading the pinned desktop sources. Review the diff and run the checks before committing. Release from main via GitHub Actions with release_tag matching the app version and release notes.

## License

[Apache-2.0](LICENSE). Third-party notices: [NOTICE](NOTICE).
