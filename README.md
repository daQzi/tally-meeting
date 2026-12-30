# Tally Meeting

Free native meeting transcription, summaries and live Q&A for macOS and Windows. [Download](https://github.com/daQzi/tally-meeting/releases/latest) · [Website](https://tally.code1024.cc) · [Tally Agent](https://github.com/daQzi/tally-agent)

Tally Meeting 是独立的桌面会议助手。分别采集麦克风和系统声音，支持本机离线语音识别、单会议三视图（速记 / 模板增强纪要 / 音频回放与重转写）、隐身实时问答、跨会议声纹复用、防碰撞 Markdown 自动归档，以及面向外部 Coding Agent 的本地 CLI 与零端口 Stdio MCP（`docs/skills/tally-meeting/SKILL.md`）。

**免费与会议会员**：全部本地能力（离线 ONNX / Apple 语音转写、本地双轨音频留存与重转写、纪要模板、AI 术语纠错、隐身实时问答、本地 CLI/MCP 与自带 API Key / Ollama）永久免费且不占用远程电脑名额。官方版的 Meeting Pro 或 Tally Pro 全家桶提供可选托管 AI / 转写额度；仅 Agent Pro 不包含会议云端额度。到期后本机数据和自有服务仍可用。

官网和 Releases 只发布官方版，首次使用请登录 Tally 账号。源码默认编译免登录开源版，直接进入工作台；自有模型、Ollama、语音服务可在设置中配置。以下有关账号、额度、托管服务的说明仅适用官方版。

官方版在账号设置的「会员套餐」中开通或续费 Meeting Pro，也可选包含 Agent 与 Meeting 的 Tally Pro。选择全家桶后，符合条件的同周期付费单品会显示补差金额、补齐的权益和到期时间。若无法获取报价，请刷新后重试。付款后客户端会自动查单，也可点「核验付款」。在线支付未开通时仍可兑换，符合条件的账号还可试用。

在设置中查看当前账号的托管额度和费率。开通 Pro 后仍需主动确认，可以分别启用托管 AI、托管语音，关闭后保留原有本地和自带密钥配置。启用后，对应请求的文本、主动附带的截图或音频会通过 Tally Cloud 发给所配置的服务商处理。语音转写按两轨实际上传的音频分别计算，静音门控不会消除所有背景声；重新转写文件会重新计费。预计可用分钟数按单轨、仅使用该功能估算。

网络或额度异常时，请留意转写状态。未安装可用本地模型时可能暂停转写；仅在开启本地音频留存且录制成功时可通过本地录音补转写。

![Meeting](assets/showcase/zh/04-listen-notes.png)

## 会议提醒

在设置中开启智能检测并选择要提醒的应用。腾讯会议、飞书、Teams、Zoom 或钉钉持续使用麦克风约 3 秒后可触发提醒；可以忽略本次或 5 分钟后再提醒。录音期间确认对应麦克风活动已停止约 2 分钟后提示结束。检测不采集音频，也不会自动开始或停止录音。macOS 可另授权本地日历，在开会前 5 分钟收到日程提醒。

可独立开启全局开录快捷键：macOS 使用 Control + Option + Command + R，Windows 使用 Ctrl + Alt + Shift + R。录音中重复按键不会停止录音。检测或快捷键不可用时，仍可在首页手动开始。

## 个人跟进

在会议转写中选择一句或多句原话，加入待办或记为决定。在「我的待办」里确认负责人、截止日和状态。手动记录、原话定位、按条件筛选和例会简报都可在本机完成。需要 AI 时再主动提取候选，核对后逐条或批量确认。任务里的负责人仅供自己跟进，应用不会向他人派单或发消息。

把相关会议关联到同一系列，例会简报会显示最近三场的有效决定，以及更早尚未完成的事项。标题相同不会自动关联。重转写后无法唯一匹配的来源需重新关联；移入回收站的会议不会参与简报。永久删除前可以选择保留已确认待办，保留的条目将与原文解除关联。

托管设置中的「最近用量」只显示当前账号最近 20 条记录。同一次实时会议的两轨合并显示；导入文件可能包含多个独立计费的分片。已释放的预占不计入实扣。

## 会议洞察

按关键词查找标题、手记、纪要和转写，可按项目、系列和本地日期缩小范围。模型只接收经你预览和确认的片段及问题，最多 12 段。提交前后会复核来源；回答中的数字可定位原文。引用编号校验不能替代人工核实结论。

「决策变化」以已确认的决定和手动替代关系为准。「个人周报」按本地周一至周日汇总本人已确认的任务。可以标记受阻、切换周次和导出 Markdown，旧数据缺少完成时间时会注明使用更新时间。打开周报即可生成，无需配置 AI。见[双端验收清单](docs/meeting-0.5-checklist.md)。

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

The default TALLY_BUILD_FLAVOR=opensource ignores local and injected official endpoints, omits sign-in, subscription controls and hosted clients at compile time, and has no official update feed. Tally Meeting Open Source uses app.tally.meeting.opensource, separate credentials and the TallyMeetingOpenSource data directory. Use its bundled CLI or its own Windows executable to query that library. On Windows, use the publish-meeting-opensource-win-x64 output directory. No existing recordings, settings or credentials are migrated automatically.

Build maintainers select TALLY_BUILD_FLAVOR=official and supply a bare HTTPS TALLY_CLOUD_URL before compiling, testing and packaging. Supply TALLY_PINNED_CA_ORIGINS and TALLY_CUSTOM_CA_PEM together when required. Never commit local overrides or credentials. GitHub Releases reject opensource builds.

Edit shared/i18n/meeting.json and run python3 scripts/sync_i18n.py --generate --check to regenerate both desktop catalogs. Use python3 scripts/sync_shared.py --update /path/to/tally-agent COMMIT only when upgrading the pinned desktop sources. Review the diff and run the checks before committing. Release from main via GitHub Actions with release_tag matching the app version and release notes.

## License

[Apache-2.0](LICENSE). Third-party notices: [NOTICE](NOTICE).
