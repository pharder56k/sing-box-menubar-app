<div align="center">

<img src="docs/assets/en/hero-banner.webp" width="100%" alt="SingBoxMenuBar v0.6.10 — Native Swift macOS Menu Bar Remote for sing-box" />

<br /><br />

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-0F172A?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift 6 · Zero Deps](https://img.shields.io/badge/Swift_6-Zero_Deps-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Latest Release](https://img.shields.io/github/v/release/pharder56k/sing-box-menubar-app?style=flat-square&color=0891B2&label=Release)](https://github.com/pharder56k/sing-box-menubar-app/releases/latest)
[![Homebrew Cask](https://img.shields.io/badge/Homebrew-Cask-D97706?style=flat-square&logo=homebrew&logoColor=white)](#quick-install)
[![License: MIT](https://img.shields.io/badge/License-MIT-10B981?style=flat-square)](LICENSE)

**English** · [简体中文](README.md)

[Live Motion Showcase](#live-motion-showcase) · [Light & Dark Gallery](#light--dark-gallery) · [Quick Install](#quick-install) · [Cloud Sync](#cloud-sync) · [Architecture & FAQ](#architecture--faq)

<br />

<p align="center">
  A lightweight native macOS menu-bar remote &amp; status dashboard for <strong>sing-box 1.14+ bare-core configs</strong> —<br />
  live speeds, routing &amp; node switching, safe start/stop, mutually exclusive TUN vs. System Proxy takeover,<br />
  E2E encrypted Mac-to-Mac cloud sync, and silent idle upgrades. Zero third-party dependencies, built to stay crisp on an 8GB MacBook Air.
</p>

</div>

---

## Live Motion Showcase

<table align="center">
  <tr>
    <td width="33%" valign="middle" align="center">
      <img src="docs/assets/en/motion-flow.webp" width="100%" alt="Flow theme native motion showcase (auto Dark/Light cycle)" />
    </td>
    <td width="33%" valign="middle" align="center">
      <img src="docs/assets/en/motion-tactile.webp" width="100%" alt="Tactile theme native motion showcase (auto Dark/Light cycle)" />
    </td>
    <td width="33%" valign="middle" align="center">
      <img src="docs/assets/en/motion-classic.webp" width="100%" alt="Classic theme native motion showcase (auto Dark/Light cycle)" />
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top" align="center">
      <b>Flow · Luminous Glass (Default)</b>
      <br />
      <sub>Single-hue cyan fiber breath with live dual-channel telemetry</sub>
      <br />
      <code>single-hue&nbsp;pulse</code> <code>auto&nbsp;dark/light</code> <code>0%&nbsp;idle&nbsp;CPU</code>
    </td>
    <td width="33%" valign="top" align="center">
      <b>Tactile · Retro Hardware</b>
      <br />
      <sub>Anodized aluminum chassis, 32-band LCD spectrum &amp; peak envelope</sub>
      <br />
      <code>32-band&nbsp;LED</code> <code>auto&nbsp;dark/light</code> <code>peak&nbsp;envelope</code>
    </td>
    <td width="33%" valign="top" align="center">
      <b>Classic · Precision Gauge</b>
      <br />
      <sub>Compact high-density readout with live ping-sweep scanline</sub>
      <br />
      <code>dual&nbsp;waveform</code> <code>ping&nbsp;sweep</code> <code>compact&nbsp;density</code>
    </td>
  </tr>
</table>

<p align="center"><sub>Captured frame-by-frame from real native SwiftUI rendering using sanitized demo data, cycling smoothly between Dark and Light appearance every ~3 seconds; animations and live streams strictly pause when hidden or disconnected (0% idle CPU).</sub></p>

## Light & Dark Gallery

<details>
<summary><b>Expand to view static high-DPI main panel gallery across all 3 themes (Light &amp; Dark · 6 views)</b></summary>
<br />
<table align="center">
  <tr>
    <th align="center">Flow (Default)</th>
    <th align="center">Tactile</th>
    <th align="center">Classic</th>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/assets/en/panel-flow-dark.webp" width="260" alt="Flow Main Panel (Dark)" />
      <br />
      <sub>Dark Mode</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/en/panel-tactile-dark.webp" width="260" alt="Tactile Main Panel (Dark)" />
      <br />
      <sub>Dark Mode</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/en/panel-classic-dark.webp" width="260" alt="Classic Main Panel (Dark)" />
      <br />
      <sub>Dark Mode</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/assets/en/panel-flow-light.webp" width="260" alt="Flow Main Panel (Light)" />
      <br />
      <sub>Light Mode</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/en/panel-tactile-light.webp" width="260" alt="Tactile Main Panel (Light)" />
      <br />
      <sub>Light Mode</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/en/panel-classic-light.webp" width="260" alt="Classic Main Panel (Light)" />
      <br />
      <sub>Light Mode</sub>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>Expand to view unified 4-Tab Bento Settings across all 3 themes (Light &amp; Dark · 6 views)</b></summary>
<br />
<table align="center">
  <tr>
    <th align="center">Flow</th>
    <th align="center">Tactile</th>
    <th align="center">Classic</th>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/assets/en/settings-flow-dark.webp" width="260" alt="Flow Settings (Dark)" />
      <br />
      <sub>Dark Mode</sub>
    </td>
    <td align="center">
      <img src="docs/assets/en/settings-tactile-dark.webp" width="260" alt="Tactile Settings (Dark)" />
      <br />
      <sub>Dark Mode</sub>
    </td>
    <td align="center">
      <img src="docs/assets/en/settings-classic-dark.webp" width="260" alt="Classic Settings (Dark)" />
      <br />
      <sub>Dark Mode</sub>
    </td>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/assets/en/settings-flow-light.webp" width="260" alt="Flow Settings (Light)" />
      <br />
      <sub>Light Mode</sub>
    </td>
    <td align="center">
      <img src="docs/assets/en/settings-tactile-light.webp" width="260" alt="Tactile Settings (Light)" />
      <br />
      <sub>Light Mode</sub>
    </td>
    <td align="center">
      <img src="docs/assets/en/settings-classic-light.webp" width="260" alt="Classic Settings (Light)" />
      <br />
      <sub>Light Mode</sub>
    </td>
  </tr>
</table>
</details>

---

## Scope & Highlights (v0.6.10)

- **What it is**: a focused native remote for live telemetry, mode/node switching, safe core lifecycle management, and Mac-to-Mac sync. It speaks sing-box 1.14's official gRPC-Web API (`127.0.0.1:20124` loopback + Keychain bearer secret + hand-written zero-dependency Protobuf), while privileged actions run through the isolated `SingBoxHelper` daemon (Unix socket + UID verification) — the UI process never invokes `sudo`.
- **What it is not**: not a rule editor, not a monolithic proxy client, not a Tailscale/Mihomo adapter, and not a legacy Clash-API (`20123`) client (Zashboard 3.23.0+ dropped sing-box). Bring your own sing-box 1.14+ config or start from the multi-device template below.

| Pillar | Highlights |
| --- | --- |
| **Native Bilingual UI** | Follows macOS language by default with instant restart-free switching in Settings across menus, panel, and windows |
| **3 Themes + Bento Settings** | `Flow`, `Tactile`, and `Classic` (all Light/Dark adaptive) on a `356pt` non-activating floating panel with live switching in unified 4-Tab Bento Settings |
| **Snappy Controls & 0% Idle** | 3-state menu-bar icon with optional 3s sliding speed readout, equal-width `DOWNLOAD / UPLOAD / MEMORY` telemetry, `Rule / Global / Direct` routing, mutually exclusive `TUN \| System Proxy`, anti-squeeze proxy groups, one-click test-all-groups, and subscription quota bars |
| **Safe Takeover & Setup** | Automatic system-DNS takeover/restore in TUN mode; guaranteed system-proxy restore on stop; one-click setup wizard (single admin prompt, offline bundled-core DMGs supported) |
| **Independent Silent Upgrades** | Separate idle auto-silent upgrade toggles for both the app and `sing-box` core — structured release highlights, password-free verify/replace/restart when idle, per-version circuit breaker & rollback |

---

## Quick Install

### 1. Homebrew Cask (recommended)

```bash
brew install --cask pharder56k/tap/sing-box-menubar
```

### 2. GitHub Releases DMG

Download `SingBoxMenuBar-0.6.10.dmg` and its `.sha256` from [Releases](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.6.10), verify, and drag into `/Applications`:

```bash
shasum -a 256 SingBoxMenuBar-0.6.10.dmg   # must match the .sha256 file
```

> [!IMPORTANT]
> The app is ad-hoc signed and **not notarized by Apple**. If macOS says “damaged” or “cannot verify the developer” on first launch, remove quarantine first:
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/SingBoxMenuBar.app
> ```

### 3. Build from source (no Xcode — Command Line Tools only)

```bash
xcode-select --install        # if CLT is not installed yet
git clone https://github.com/pharder56k/sing-box-menubar-app.git
cd sing-box-menubar-app
swift build -c release
./scripts/package-app.sh --dmg
# Offline installer (embeds a sing-box core for brand-new Macs):
./scripts/package-app.sh --bundle-core /path/to/sing-box --dmg
```

### One-click install & setup with an AI agent

Paste the block below into any AI coding agent running on your Mac (Claude Code / Codex / Antigravity / Cursor / Orca …):

```text
Please follow https://github.com/pharder56k/sing-box-menubar-app/blob/main/docs/AGENT_SETUP.md
to install SingBoxMenuBar on this Mac and configure sing-box 1.14+ (single-machine
mode is enough). First run the read-only probes (chip arch, macOS version, port
20124 usage, TUN/proxy conflicts, Tailscale/LuLu presence) and stop and tell me
if anything conflicts. Ask for my confirmation before any sudo, system-DNS
change, or proxy install/uninstall. Never write node secrets, subscription
contents, or Keychain secrets to git, logs, or your output. After each step,
run the verification commands and report the results concisely.
```

Full guide (probes, single-machine / multi-device paths, verification, troubleshooting): **[docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)**; agent-readable index: [`llms.txt`](llms.txt).

### 3-minute quick start (single machine)

1. Open the app → if prompted, run the one-click setup wizard (single admin prompt) to install `SingBoxHelper` and `sing-box` under `/Library/Application Support/sing-box-menubar/` (config `0600`, dir `0700`).
2. In **Settings → Connection & Secret**, confirm the official API URL is `http://127.0.0.1:20124` (loopback only), store `services[].api.secret` from your `config.json` in Keychain, and hit **Test Connection**.
3. Ensure your config has a TUN inbound and `type: "api"` service, then flip the power switch: TUN takes over system DNS automatically; switching to System Proxy mutually exclusively disables TUN and manages HTTP/HTTPS/SOCKS proxies — always restoring them on stop.

---

## Cloud Sync

Enable in **Settings → Cloud Sync** to keep two Macs (e.g. Mac Studio and MacBook Air) automatically in sync with zero custom scripts:

- **Dual sync engines**: built-in **iCloud Drive folder** (no paid Apple Developer certificate required; native macOS sync + `kqueue` near-instant directory watching) and **WebDAV** (Jianguoyun / NAS / Nextcloud).
- **End-to-end encryption**: all synced payloads are encrypted locally via Apple **CryptoKit AES-256-GCM**, with the passphrase stored exclusively in each Mac's Keychain.
- **Anti-ping-pong normalized fingerprint**: strips host-specific fields before hashing so two Macs never trigger sync loops.
- **Safe idle reload & conflict protection**: core config changes are validated via `SingBoxHelper` (`sing-box check`), backed up, and hot-reloaded when idle — rolling back automatically on failure and prompting a clear side-by-side choice on concurrent edits.

> **Advanced (multi-platform sync incl. iPad / Android)**: start from the sanitized template in [`templates/multi-device-sync/`](templates/multi-device-sync/) to build your private config repo (local 4-platform compilation + GitHub Actions validation + Cloudflare KV mobile distribution). Guide: **[docs/MULTI_DEVICE_SYNC.md](docs/MULTI_DEVICE_SYNC.md)**.

---

## Architecture & FAQ

- **Privilege isolation**: the UI process runs unprivileged; start/stop, config validation, DNS takeover, and core upgrades go through `SingBoxHelper` over a UID-checked Unix domain socket.
- **Coexisting with Tailscale (golden setup)**: run `Tailscale set --accept-dns=false` and configure `/etc/resolver/ts.net` (e.g. `100.100.100.100`) so MagicDNS never hijacks system resolver #1.
- **Coexisting with LuLu / outbound firewalls**: enable **Allow DNS Traffic** in LuLu and allow outbound connections for SingBoxMenuBar and the `sing-box` core.
- **Mutually exclusive with Clash / Mihomo / GUI.for.SingBox**: only **one** TUN core may run at a time; the panel displays a conflict banner if an external `sing-box` process is detected.
- **Why port 20124 gRPC-Web API**: sing-box 1.14 ships a native `type: "api"` gRPC service, while the legacy Clash API (`20123`) is unmaintained in newer cores.
- **Requirements**: macOS 14 (Sonoma) or later, Apple Silicon. Built for an 8GB MacBook Air's memory budget with 0% idle CPU.

---

## Contributing & License

- Development guidelines (zero-dependency SwiftPM, five safety red lines, CLT build & release flow): [CONTRIBUTING.md](CONTRIBUTING.md).
- Licensed under **MIT** — see [LICENSE](LICENSE). Note: if you bundle a `sing-box` core via `--bundle-core` / DMG, that core is **GPL-3.0** (upstream [SagerNet/sing-box](https://github.com/SagerNet/sing-box)).
