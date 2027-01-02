<div align="center">

# Tally Meeting

**每一个决定，都能找到原话。**

面向 **macOS 与 Windows** 的免费原生会议录音、离线语音转写、结构化纪要、共享屏幕隐身实时问答与本地 CLI / MCP 助手。
编程助手提醒与手机原生感远程控制见独立仓库 [Tally Remote](https://github.com/daQzi/tally-remote)。

<p>
  <img src="https://img.shields.io/badge/version-v0.11.3-0F8A6C?style=flat-square" alt="Version v0.11.3" />
  <img src="https://img.shields.io/badge/license-AGPL--3.0%20%2F%20Commercial-1E2022?style=flat-square" alt="AGPL-3.0-only or commercial license" />
  <img src="https://img.shields.io/badge/platforms-macOS%20%C2%B7%20Windows-141515?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/i18n-10%20Languages-4A4E52?style=flat-square" alt="10 Languages" />
</p>

[English](README.md) · [项目主页](https://tally.code1024.cc/tally-meeting/) · [下载正式版](https://github.com/daQzi/tally-meeting/releases/latest) · [CLI 与 MCP 技能](docs/skills/tally-meeting/SKILL.md) · [Tally Remote](https://github.com/daQzi/tally-remote) · [微信交流](#微信交流)

</div>

![Tally Meeting 实机总览 — 双轨录音、本机离线转写与共享屏幕隐身实时解答](assets/showcase/zh/04-listen-notes.png)

---

## Tally Meeting v0.11.3

[官方安装包](https://github.com/daQzi/tally-meeting/releases/latest)已接入 Tally Cloud，首次使用请登录 Tally 账号（免费本地功能同样通过官方版登录使用）；源码自行编译默认进入免登录 `opensource` 开源版，直接进入工作台，可在设置中自由配置自有模型、Ollama 或本地语音引擎。

| 产品 | 支持平台 | 核心能力 | 权益说明 |
| --- | --- | --- | --- |
| **Tally Meeting** | macOS 15.2+ · Windows 10/11 x64 | 双轨麦克风与系统声音采集、本机离线 ONNX / Apple 语音转写、单会议三视图（速记 / 模板增强纪要 / 音频回放与重转写）、共享屏幕隐身实时问答、跨会议声纹复用、防碰撞 Markdown 自动归档、本地 CLI 与零端口 Stdio MCP | **全部本机能力永久免费**（含自带 API Key / Ollama，不占用 Tally Remote 电脑名额）/ **Meeting Pro**（按需开启官方云端托管 AI 与转写额度） |

---

## 免费版与 Meeting Pro 边界

- **本机核心能力永久免费**：双轨采集（macOS 15.2+ 原生 ScreenCaptureKit、Windows 原生 WASAPI 回环，免装虚拟声卡）、本机离线 ONNX / Apple 语音识别、双轨音频本地留存与重转写、纪要模板、AI 术语纠错、共享屏幕隐身实时问答、跨会议检索、个人待办与周报、本地 CLI / Stdio MCP，以及自带 API Key 或 Ollama。
- **可选 Meeting Pro**：提供 Tally Cloud 官方托管 AI 与云端转写额度（每月 3,000 积分），无需自行维护模型密钥。开通后仍需主动确认并可分别开关托管 AI 与托管转写；到期后所有本机录音、转写、纪要与自有服务继续正常使用。
- **独立边界**：Tally Meeting 完全独立运行，不注册远程主机、不占用 Tally Remote 电脑名额、不引入远控核心库。

---

## 核心功能与工作流

### 工作台与更新
- Mac 和 Windows 默认打开 1152 × 768 主窗口，屏幕空间不足时自动缩放；左侧导航可在工作台、历史与知识、我的待办、会议洞察和设置间自由切换，点「浮窗」可收成可拖动的录音控制条。
- 首次使用时自动打开「权限与检测」（官方版/开发版在登录后，开源版直接进入），按所选音源和识别引擎按需引导权限。5 秒双轨试音仅在本机检测信号，不保存、不上传。
- 正式版启动后自动检查更新（macOS 通过 Sparkle Ed25519 校验签名并安装重启，Windows 校验通过后启动安装向导）。录音、转写或生成纪要过程中自动暂缓安装，绝不打断会议。

### 会议提醒与快捷键
- 开启智能检测并勾选会议软件（腾讯会议、飞书、Teams、Zoom、钉钉）后，持续占用麦克风约 3 秒触发提醒、停止约 2 分钟提示结束；检测不采集音频，也不自动开录或停录。macOS 可选授权本地日历，在会前 5 分钟提醒。
- 全局开录快捷键：macOS 为 `Control + Option + Command + R`，Windows 为 `Ctrl + Alt + Shift + R`。

### 个人跟进与会议洞察
- 在转写原话中选中一句或多句，一键加入「我的待办」或记为「决定」，随时点击跳回当时时间戳与音频原声。关联同系列例会后，自动汇总最近三场有效决定与未完成事项。
- 支持按关键词、项目、系列与日期范围跨会议检索；模型仅接收经你预览确认的片段（最多 12 段），回答中的引用编号直接定位原文。
- 「个人周报」按本地周一至周日汇总已确认任务，支持标记受阻与导出 Markdown，无需配置 AI 即可本地生成。详见[双端验收清单](docs/meeting-0.5-checklist.md)。

### 托管计费透明度
- 官方版「AI 与纪要」和「录音与转写」清晰标注当前来源，未开通用户可直接切至「自有模型」或「其他引擎」；Mac 端云端 AI 发送截图或屏幕文字前会单独确认。
- 语音转写按两轨实际上传音频分别计算，重新转写文件会重新计费；设置中的「最近用量」展示最近 20 条实扣记录，已释放预占不计入实扣。

---

## 本地构建与测试

单独克隆本仓库即可构建（SwiftPM 与 WPF 公共库已随仓锁定），使用 Python 3.11+ 执行检查：

```sh
python3 scripts/sync_shared.py --check
python3 scripts/sync_i18n.py --check
python3 scripts/sync_version.py --check
python3 scripts/sync_brushed_reel.py --check
python3 scripts/sync_endpoints.py --check
python3 -m unittest discover -s scripts
```

### macOS（`macOS 15.2+ · Swift 6`）

```sh
cd apps/macos
./Scripts/run_tests.sh
./Scripts/package_meeting_dmg.sh --arm64   # Intel 机型：--x86_64
```

### Windows x64（`.NET 8 · Inno Setup 6`）

```powershell
dotnet run --project tests/WindowsListen/WindowsListen.csproj
.\apps\windows\scripts\build_meeting.ps1 -Configuration Release -Runtime win-x64
iscc apps\windows\installer\TallyMeeting.iss
```

---

## 版本模式与发版说明

测试、编译和打包前通过 `TALLY_BUILD_FLAVOR` 选择版本（未设置时源码默认 `opensource`；GitHub Releases 仅允许 `official`）：

| 模式 | 应用名 | 登录与更新 | macOS Bundle ID / 数据目录 |
| --- | --- | --- | --- |
| `opensource` | Tally Meeting Open Source | 纯本地免登录，无订阅入口、无托管客户端、不接官方更新源 | `app.tally.meeting.opensource` / `TallyMeetingOpenSource` |
| `dev` | Tally Meeting Dev | 登录与云端逻辑同正式版，独立目录，不接官方更新源 | `app.tally.meeting.dev` / `TallyMeetingDev` |
| `official` | Tally Meeting | 首次使用需登录 Tally 账号（含免费功能），接入官方更新源 | `app.tally.meeting` / `TallyMeeting` |

- 修改 `shared/i18n/meeting.json` 后运行 `python3 scripts/sync_i18n.py --generate --check` 重新生成双端词条。
- 升级公共桌面包副本时执行 `python3 scripts/sync_shared.py --update /path/to/tally-remote <已审查SHA>`，复核差异后跑 `--check`。
- 官方 macOS 更新使用 Meeting 独立 Ed25519 密钥对（`TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SPARKLE_PRIVATE_KEY`），正式 Release 产物包含双架构 DMG、双架构 Sparkle ZIP、Windows 安装包、许可包、`appcast.xml`、`latest.json` 与 `SHA256SUMS.txt`。

---

## 微信交流

<img src="assets/wechat-qr.png" alt="Tally 微信交流群二维码" width="220" />

---

## 开源许可

原创代码采用 [AGPL-3.0-only](LICENSE) 或[单独签署的商业许可](COMMERCIAL_LICENSE.md)。遵守 AGPL 即可商用；Meeting Pro 仅提供可选云端托管服务权益。已发布的 Apache-2.0 版本保留原许可。详见 [NOTICE](NOTICE)、[第三方许可](THIRD_PARTY_LICENSES/)与[贡献协议](CLA.md)。

[v0.10.0 · 第三方补充声明 / Supplemental third-party notices](HISTORICAL_NOTICES.md)
