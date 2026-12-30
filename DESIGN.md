---
version: "6.0.0"
name: Tally Instrument
description: "Neutral precision acoustic studio craft across macOS and Windows: crisp daylight paper (#F4F5F7 / #FFFFFF) and obsidian dark graphite (#141518 / #1E2025) anchored by a shared dark cockpit stage (#111216 → #1B2032) with dual-track acoustic waveform telemetry. Acoustic Teal (#0F8A6C light / #2DD4A8 dark) marks interactive focus for Tally Meeting; colour otherwise means state only."
colors:
  primary: "#FFFFFF"
  accent: "#0F8A6C"
  accent-dark: "#2DD4A8"
  brand-red: "#E5484D"
  light:
    canvas: "#F4F5F7"
    sheet: "#FFFFFF"
    elevated: "#F8F9FB"
    well: "#ECEEF2"
    hairline: "#E2E5EC"
    ink: "#111216"
    secondary: "#5C606C"
    tertiary: "#8C919F"
    tab-well: "#ECEEF2"
    state-ok: "#16A34A"
    state-caution: "#D97706"
    state-alert: "#DC2626"
    state-info: "#2563EB"
    selected: "#0F8A6C"
    stage-bg: "#111216"
    stage-shadow: "#1B2032"
    stage-panel: "#1E2027"
    stage-hairline: "#2F333D"
  dark:
    canvas: "#141518"
    stage-shadow: "#1D2233"
    panel: "#1E2025"
    elevated: "#262930"
    well: "#2D3039"
    hairline: "#2F333D"
    ink: "#F4F5F8"
    secondary: "#A3A8B8"
    tertiary: "#6C7182"
    tab-well: "#2D3039"
    state-ok: "#22C55E"
    state-caution: "#F59E0B"
    state-alert: "#EF4444"
    state-info: "#60A5FA"
    selected: "#2DD4A8"
    stage-bg: "#141518"
    stage-panel: "#1E2025"
    stage-hairline: "#2F333D"
typography:
  countdown: { fontFamily: SF Pro, fontSize: 52px, fontWeight: 700, lineHeight: 1.0, letterSpacing: -1.2px }
  figure: { fontFamily: SF Pro, fontSize: 48px, fontWeight: 700, lineHeight: 1.0, letterSpacing: -1.0px }
  title: { fontFamily: SF Pro, fontSize: 24px, fontWeight: 700, lineHeight: 1.15, letterSpacing: -0.4px }
  sheet-title: { fontFamily: SF Pro, fontSize: 18px, fontWeight: 700, lineHeight: 1.2, letterSpacing: -0.2px }
  row-value: { fontFamily: SF Pro, fontSize: 15px, fontWeight: 600, lineHeight: 1.2, letterSpacing: 0px }
  body: { fontFamily: SF Pro, fontSize: 14px, fontWeight: 400, lineHeight: 1.4, letterSpacing: 0px }
  meta: { fontFamily: SF Pro, fontSize: 12px, fontWeight: 500, lineHeight: 1.3, letterSpacing: 0px }
  eyebrow: { fontFamily: SF Pro, fontSize: 10px, fontWeight: 500, lineHeight: 1.2, letterSpacing: 0.6px }
  pill: { fontFamily: SF Pro, fontSize: 12px, fontWeight: 600, lineHeight: 1.0, letterSpacing: 0px }
  axis: { fontFamily: SF Pro, fontSize: 9px, fontWeight: 500, lineHeight: 1.0, letterSpacing: 0.3px }
  tab: { fontFamily: SF Pro, fontSize: 10px, fontWeight: 600, lineHeight: 1.0, letterSpacing: 0px }
rounded:
  block: 2px
  control: 10px
  panel: 16px
  stat-panel: 18px
  sheet: 28px
  tab-bar: 9999px
  tab-well: 9999px
  pill: 9999px
  icon-button: 9999px
spacing:
  margin: 16px
  sheet-padding: 16px
  row-height: 52px
  panel-padding: 14px
  section-gap: 24px
  pill-height: 24px
  icon-button: 36px
  tab-height: 64px
---

## Project overrides

- **Scope**: Applied across **Tally Meeting** (macOS & Windows), sharing the exact **Flight Deck** visual grammar and tokens (`shared/brand/brushed-reel.tokens.json`) with sibling product **Tally Remote** while keeping all local & BYOK capabilities 100% free and standalone (zero `openuu` / remote control / host quota / intrusive upgrade banners); optional Tally Cloud managed AI/STT reuses the unified Tally Pro entitlement via contextual soft-gating in Settings.
- **Desktop workspace** — Both desktops open at 1152 × 768 with a 1000 × 620 minimum, capped by the available screen area. Preserve the main window frame while switching pages or signing in. Keep the floating control available on demand. The sidebar links directly to the studio, meetings, follow-ups, insights and settings pages. Pin About & Updates to the foot of the sidebar. Show the installed version and expose downloads only in official builds.
- **Recording and recent meetings** — Use a dark graphite recording surface with an 18pt radius, tabular timer, teal waveform and a visible audio source selector. Keep Record and Live Q&A together and give each a 44pt click target. Group New note and Import file with the five latest meetings. Use 14–16pt corners and hairline borders on reading surfaces and settings groups.
- **Stealth Floating Listening HUD**: The macOS floating listening panel (`ListenDrawerPanel`) and minimized top pill align with Tally Remote's dark cockpit capsule (`#1C1C1E` / `#2A2A2E`, `0.75pt` `#3A3A3F` border, `#1DB954` / `#E5383B` live state indicator, `#8E7CF8` selected filter pill, tabular elapsed clock) so it stays crisp over arbitrary apps while remaining excluded from screen capture when stealth is enabled.
- **Brand Family Icon**: Tally Meeting uses a Flight Deck sibling icon — sharing Tally Remote's anodized midnight-slate chassis, machined brushed-silver bezel, and signal-red tally lamp — paired with Meeting's signature dual-track audio waveform and structured notes sheet.
- **Instant Open**: Tally Meeting opens directly into the login gate or desktop workspace without a splash overlay so users can start recording meetings immediately.

# Design System: Flight Deck (Desktop)

## 1. Visual Theme & Atmosphere

Flight Deck is a calm, precision instrument. The **dark cockpit stage** (`#1C1C1E` lifting softly toward `#262436`) anchors hero headers, login banners, and floating HUD panels, while main desktop workspaces adapt cleanly to both **Light** (`#F5F5F7` canvas, `#FFFFFF` cards, `#E6E6EA` hairlines) and **Dark** (`#1C1C1E` canvas, `#2A2A2E` cards, `#3A3A3F` hairlines).

Colour is state only: OK `#1DB954`, Caution `#F5A623`, Alert `#E5383B`, Info `#2F7BF6`. Acoustic teal marks selected filters, active segments and focused navigation. All durations, timestamps, counts, and quotas use `.monospacedDigit()`.

## 2. Color Palette & Roles

### Ink
- **Dark**: ink `#FFFFFF`, secondary `#B5B4C2`, tertiary `#77768A`.
- **Light**: ink `#111114`, secondary `#6B6B73`, tertiary `#A3A3AB`.

### Surfaces
- **Stage**: `#1C1C1E` with `#262436` top lift; **Stage Panel**: `#2A2A2E`; **Stage Hairline**: `#3A3A3F`.
- **Light**: canvas `#F5F5F7`, surface `#FFFFFF`, recessed well `#ECECF0`, hairline `#E6E6EA`.
- **Dark**: canvas `#1C1C1E`, surface `#2A2A2E`, recessed well `#3A3A3F`, hairline `#3A3A3F`.

### Accent discipline
- **OK** `#1DB954`: active listening / ready engine / granted permissions / free open badge.
- **Caution** `#F5A623`: missing permission / warning banner / search highlight.
- **Alert** `#E5383B`: stop recording / error state / destructive action.
- **Info** `#2F7BF6`: local speaker (`我`) / neutral informational dot.
- **Selected Violet** `#8E7CF8` (`#6355E8` light): selected tab/filter pill and active outline.

## 3. Typography & Hierarchy

- **Apple (macOS)**: SF Pro / PingFang SC exclusively (no decorative serifs). Hierarchy comes from weight (`bold` / `semibold` / `medium` / `regular`) and size (`24pt` page/stage title, `15pt` card/row title, `13–14pt` body, `11–12pt` meta, `10pt` uppercase English eyebrow with `+0.6–0.8` tracking). Never uppercase or letter-space Chinese text.
- **Windows**: Segoe UI Variable Text / Microsoft YaHei UI with matching size/weight hierarchy and `Consolas` / tabular digits for clocks and code fields.

## 4. Component & Surface Craft

- **Navigation** — Use a 218pt sidebar with 41pt minimum row height and a soft teal selection fill. Keep the page title and floating control above the content. Put settings in one scrolling column with an 880pt maximum width. Use a recessed segmented selector for model sources, with a separate line for the active source.
- **Cards & Panels**: `14–16pt` continuous corner radius (`18pt` for dark cockpit stage banners), `0.6pt` hairline border, zero heavy shadows.
- **Buttons & Inputs**: `10pt` continuous corner radius, primary solid high-contrast fill (`#111114` light / `#FFFFFF` dark) with `0.97` press scale, secondary hairline-bordered surface fill, subtle ghost fill.
- **Status Pills**: `24pt` capsule height, `6–7pt` live dot + `11–12pt` semibold text.

## 5. Do's & Don'ts

**Do**
- Use tabular digits for every elapsed clock, timestamp, chunk count, and model size.
- Keep all local & BYOK workflows permanently free with zero blocking paywalls, nag banners, or remote-control toggles; show Tally Cloud first in the AI and transcription settings of Cloud builds. Keep the current source visible. Browsing a source leaves consent unchanged. Show the upgrade action only when the service is configured and the account lacks the corresponding entitlement.
- Refresh both SwiftUI `.preferredColorScheme` and AppKit/Win32 window appearance immediately when appearance mode changes.

**Don't**
- Never use New York serif, warm porcelain `#F7F5F0` / terracotta `#D9714E`, or heavy drop shadows.
- Never use macOS grouped inset `Form` / `GroupBox` for main workspace tabs.
- Never hardcode `.light` palette tokens or neon rainbow colors (`.mint`, `.yellow`, raw `.purple`) that break dark mode or clash with Flight Deck.
