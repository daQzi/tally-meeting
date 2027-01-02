# Tally Meeting

Free native meeting transcription, summaries and live Q&A for macOS and Windows. [Download](https://github.com/daQzi/tally-meeting/releases/latest) · [Website](https://tally.code1024.cc) · [Tally Remote](https://github.com/daQzi/tally-remote)

Tally Meeting 是独立的桌面会议助手。分别采集麦克风和系统声音，支持本机离线语音识别、单会议三视图（速记 / 模板增强纪要 / 音频回放与重转写）、隐身实时问答、跨会议声纹复用、防碰撞 Markdown 自动归档，以及面向外部编程助手 的本地 CLI 与零端口 Stdio MCP（`docs/skills/tally-meeting/SKILL.md`）。

**免费与会议会员**：全部本地能力（离线 ONNX / Apple 语音转写、本地双轨音频留存与重转写、纪要模板、AI 术语纠错、隐身实时问答、本地 CLI/MCP 与自带 API Key / Ollama）永久免费且不占用远程电脑名额。官方版的 Meeting Pro 或 Tally Pro 全家桶提供可选托管 AI / 转写额度；仅 Remote Pro 不包含会议云端额度。到期后本机数据和自有服务仍可用。

官网和 Releases 只发布官方版，首次使用请登录 Tally 账号。源码默认编译免登录开源版，直接进入工作台；自有模型、Ollama、语音服务可在设置中配置。本地开发版的登录、额度与托管服务规则和官方版一致，使用独立的数据和凭据目录，不接收官方更新。

首次使用时，官方版和开发版在登录后打开「权限与检测」，开源版直接进入。新安装默认选择麦克风和系统声音，也可以只选一路。Mac 只引导开启所选音源和识别引擎所需的权限，会议通知和日历提醒可选。Windows 只在需要麦克风时检查访问状态，并提供隐私设置入口。

双轨试音时，先用其他应用播放声音，再点「测试声音」并说一句话。5 秒试音只在本机检测各路声音，不保存、不上传。两路都有信号才显示通过，转写引擎单独检查。选择「稍后继续」后，可从首页或语音设置重新打开清单。

官方版在账号设置的「会员套餐」中开通或续费 Meeting Pro，也可选包含 Remote 与 Meeting 的 Tally Pro。选择全家桶后，符合条件的同周期付费单品会显示补差金额、补齐的权益和到期时间。若无法获取报价，请刷新后重试。付款后客户端会自动查单，也可点「核验付款」。在线支付未开通时仍可兑换，符合条件的账号还可试用。

官方版的「AI 与纪要」和「录音与转写」默认先展示 Tally Cloud，页面会标出当前使用的来源。切换标签仅浏览选项。未开通的用户可在该服务可用时进入「账号与会员」查看套餐，也可直接选择「自有模型」或「其他引擎」。开通 Pro 后仍需主动确认，可以分别启用托管 AI、托管语音，关闭后保留原有本地和自带密钥配置。启用后，对应请求的文本、主动附带的截图或音频会通过 Tally Cloud 发给所配置的服务商处理。语音转写按两轨实际上传的音频分别计算，静音门控不会消除所有背景声；重新转写文件会重新计费。预计可用分钟数按单轨、仅使用该功能估算。

实时与文件转写需分别配置可用的服务商。服务商变更后请按提示重新确认。Mac 端云端 AI 发送截图或屏幕文字前会单独确认。网络或额度异常时，请留意转写状态。未安装可用本地模型时可能暂停转写；仅在开启本地音频留存且录制成功时可通过本地录音补转写。

![Meeting](assets/showcase/zh/04-listen-notes.png)

## 工作台与更新

Mac 和 Windows 默认打开 1152 × 768 的主窗口，屏幕空间不足时会缩小。左侧导航可以直接切换工作台、会议记录、待办、洞察和各项设置，切换时保留当前窗口的大小和位置。「关于与更新」固定在侧栏底部。

在工作台可以选择音源、开始录音或实时解答，也可以新建笔记、导入文件或打开最近五场会议。点「浮窗」可以把主窗口收成可拖动的录音控制条。

正式版默认在启动并登录后检查更新，发现新版会提示「立即更新」或「稍后提醒」。在侧栏底部的「关于与更新」里可以手动检查、关闭自动检查，或从稳定版切换到测试版。测试版通道也接收更高的稳定版，切回稳定版不会降级。开发版和开源版只显示版本。

- Mac 通过 Sparkle 验证签名、安装并重新启动。使用旧版安装新流程的首个版本时，仍需按旧提示打开 DMG，替换应用一次。
- Windows 点「下载并安装」后会显示下载进度，校验通过后自动打开安装向导并退出 Meeting。
- 录音、暂停录音、转写、生成或调整纪要时暂缓安装。若下载时开始了会议，先结束录音并等待处理完成，再点更新。只有当前版本低于发布方指定的最低版本时，才必须更新才能继续使用。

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

Set `TALLY_BUILD_FLAVOR` before testing, compiling and packaging. Without it, a source build uses `opensource` even if local or injected Cloud settings exist. GitHub Releases only accept `official`.

| Flavor | App | Sign-in and updates | macOS bundle ID / data folder |
| --- | --- | --- | --- |
| `opensource` | Tally Meeting Open Source | Local only. No sign-in, subscription controls, hosted clients or official update feed. | `app.tally.meeting.opensource` / `TallyMeetingOpenSource` |
| `dev` | Tally Meeting Dev | Same sign-in and Cloud access as official. No official update feed. | `app.tally.meeting.dev` / `TallyMeetingDev` |
| `official` | Tally Meeting | Sign in with a Tally account, including for free use. | `app.tally.meeting` / `TallyMeeting` |

For Dev or official builds, supply a bare HTTPS `TALLY_CLOUD_URL`. Supply `TALLY_PINNED_CA_ORIGINS` and `TALLY_CUSTOM_CA_PEM` together when required. Never commit local overrides or credentials. For local development, set `export TALLY_BUILD_FLAVOR=dev` (macOS) or `$env:TALLY_BUILD_FLAVOR = 'dev'` (PowerShell), then use the build commands above in the same shell. On Windows the output folders are `publish-meeting-opensource-win-x64`, `publish-meeting-dev-win-x64` and `publish-meeting-win-x64` respectively. Use the matching bundled CLI or Windows executable to query each library. Recordings, settings and credentials are separate and are not migrated between editions.

**Permissions & checks** opens on first use after sign-in, or immediately in Open Source. Choose the microphone, system audio or both. System audio alone needs no microphone access. For a dual-track test, play audio in another app first, then speak during the five-second check. Each selected source must produce a signal. The test saves and uploads no audio. You can reopen it from the workspace or Settings.

Edit shared/i18n/meeting.json and run python3 scripts/sync_i18n.py --generate --check to regenerate both desktop catalogs. Use python3 scripts/sync_shared.py --update /path/to/tally-remote COMMIT only when upgrading the pinned desktop sources. Review the diff and run the checks before committing. Release from main via GitHub Actions with release_tag matching the app version and release notes.

### Official desktop updates

Use a Meeting-specific Ed25519 key pair, separate from Remote. Set the GitHub Actions variable `TALLY_SPARKLE_PUBLIC_KEY` to the Base64 public key (32 bytes). Set the repository secret `TALLY_SPARKLE_PRIVATE_KEY` to the Base64 seed (32 bytes) or seed followed by public key (64 bytes). Keep the same pair for future releases. Only the public key is needed to bundle an official Mac app. The publishing job uses OpenSSL 3 or newer to sign both ZIP archives and verify the signatures against the embedded key.

Keep the build number increasing across stable and beta releases. The release contains the two DMGs, two Sparkle ZIPs, Windows installer, license archive, `appcast.xml`, `latest.json` and `SHA256SUMS.txt`. Do not remove DMGs needed by older versions. Each app checks its own Meeting GitHub release, including the tag-specific metadata. The default policy in `shared/release/minimum_supported_versions.json` is empty. Set minimum versions separately under `stable` or `beta` for `macos` and `windows` only when an update is mandatory. Never set a minimum higher than the available release.

## License

原创代码采用 [AGPL-3.0-only](LICENSE) 或[单独签署的商业许可](COMMERCIAL_LICENSE.md)。遵守 AGPL 即可商用。Pro 会员只提供服务权益。已发布的 Apache-2.0 版本保留原许可。详见 [NOTICE](NOTICE)、[第三方许可](THIRD_PARTY_LICENSES/)和[贡献协议](CLA.md)。

Original code is available under [AGPL-3.0-only](LICENSE) or a [separate commercial agreement](COMMERCIAL_LICENSE.md). Commercial use is allowed under the AGPL. Pro subscriptions cover hosted services. Earlier Apache-2.0 releases keep their terms. See [NOTICE](NOTICE), [third-party licenses](THIRD_PARTY_LICENSES/) and [contribution terms](CLA.md).

[v0.10.0 · 第三方补充声明 / Supplemental third-party notices](HISTORICAL_NOTICES.md)
