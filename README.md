# Tally Meeting

Free native meeting transcription, summaries and live Q&A for macOS and Windows. [Download](https://github.com/daQzi/tally-meeting/releases/latest) · [Website](https://tally.code1024.cc) · [Tally Agent](https://github.com/daQzi/tally-agent)

Tally Meeting 是免费、独立的桌面会议助手。分别采集麦克风和系统声音，支持本地语音识别、会议纪要和实时问答。与 Tally Agent 共用账号，不占远程电脑名额。录音与本地资料独立存储。启用第三方模型时，相关内容会发送给所选服务，费用由服务商决定。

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
