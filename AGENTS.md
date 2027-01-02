# Tally Meeting 开发约定

本仓独立构建。修改前读 README.md、DESIGN.md 和相关实现，核对 Git 状态并保留已有改动。默认中文沟通；未明确要求不提交、不推送、不发版。

- macOS 使用 Swift 6、SwiftPM（含内置只读 CLI/MCP 二进制 `tally-meeting-cli`）；Windows 使用 .NET 8 WPF（支持 `--cli` / `--mcp` 参数）。沿用现有内部命名、应用 ID、数据和凭据目录。所有本地与自带 API Key 能力永久免费，禁止注册远控主机、占用远控名额或引入远控库与 Node 运行时；可选云端托管 AI/STT 仅在用户主动开启且具备 Tally Pro 权益时启用，缺省或到期自动平滑回退本地/BYOK。
- 公共包、品牌源文件由 shared.lock.json 锁定，只通过 scripts/sync_shared.py 升级。十种语言维护 shared/i18n/meeting.json，生成文件不要手改。版本用 scripts/sync_version.py --set <semver> --build <int> --check 统一两端。
- 保持开源默认端点为空、按来源校验证书；不得提交私有地址、证书、签名密钥、Token、录音、转写或本地配置。原创代码采用 AGPL-3.0-only 或单独签署的商业许可。新增第三方组件须核对两条授权路径、更新 NOTICE 和许可清单。外部贡献按 CLA.md 核验。
- macOS 官方发版两种架构共用 Meeting 专属的固定自签名证书。Actions Secrets 配置 `MACOS_SIGN_CERT_P12_BASE64`、`MACOS_SIGN_CERT_PASSWORD`、`MACOS_SIGN_IDENTITY`（钥匙串中的签名身份指纹），仓库变量 `MACOS_SIGN_CERT_SHA256` 固定为叶证书 DER 的 SHA-256（64 位十六进制）。发版前只核对配置状态，打包后用 `apps/macos/Scripts/verify_release_signing.sh` 验证 DMG 和 Sparkle ZIP 内的应用。保留原证书和 Sparkle 密钥，禁止回退到临时签名。自签名不含 Apple 公证，因此未配置公证时仅对 `.app` 及辅助二进制签名，不对 `.dmg` 外壳自签，避免 macOS 15+ 在挂载镜像阶段二次拦截。
- 运行 README 对应检查，验证时区分本地回放、平台构建和真实设备，不能把跨平台编译说成 Windows 实测。发布必须包含双端安装包、许可与校验和，不覆盖已有标签。
