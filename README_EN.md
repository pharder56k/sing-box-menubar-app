# SingBoxMenuBar

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6-orange)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
[![Release v0.6.7](https://img.shields.io/badge/Release-v0.6.7-brightgreen)](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.6.7)

[中文](README.md) | [English](README_EN.md)

> A lightweight native macOS menu-bar remote + status dashboard for folks who
> bring their own **sing-box 1.14+ core config**: live speeds in the menu bar,
> routing / node switching, safe core start/stop, mutually exclusive TUN vs.
> system-proxy takeover, end-to-end encrypted Mac-to-Mac cloud sync, and
> silent password-free updates for both the core and the app — zero third-party
> dependencies, light enough for an 8GB MacBook Air.

<table align="center">
  <tr>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/en/panel-flow-dark.webp">
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/en/panel-flow-light.webp">
        <img src="docs/assets/en/panel-flow-dark.webp" width="260" alt="Flow theme">
      </picture>
      <br />
      <sub><b>Flow (Default)</b></sub>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/en/panel-tactile-dark.webp">
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/en/panel-tactile-light.webp">
        <img src="docs/assets/en/panel-tactile-dark.webp" width="260" alt="Tactile theme">
      </picture>
      <br />
      <sub><b>Tactile</b></sub>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/en/panel-classic-dark.webp">
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/en/panel-classic-light.webp">
        <img src="docs/assets/en/panel-classic-dark.webp" width="260" alt="Classic theme">
      </picture>
      <br />
      <sub><b>Classic</b></sub>
    </td>
  </tr>
</table>
<p align="center"><i>All 3 built-in themes automatically adapt to Light &amp; Dark mode; captured from real native SwiftUI rendering using sanitized demo data.</i></p>

<details>
<summary>Expand to view unified 4-Tab Bento Settings across all 3 themes (Light &amp; Dark)</summary>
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

## What this is / is not

- **Is**: a native remote that only does “show status + switch mode/node +
  safely start/stop the core + sync between Macs”. It talks directly to
  sing-box 1.14's native gRPC-Web API (single loopback port `127.0.0.1:20124`,
  one Keychain-stored bearer secret, hand-written zero-dependency Protobuf).
  Privileged actions (start/stop/validate/upgrade) go through the separate
  `SingBoxHelper` daemon (Unix socket with UID checks); the UI process never
  runs `sudo` itself.
- **Is not**: a rule editor, a full-featured proxy client, a Tailscale/Mihomo
  adapter, or a Clash-API client (the legacy Clash API on `20123` is gone —
  Zashboard 3.23.0+ dropped sing-box). You still need your own sing-box 1.14+
  config (or start from the multi-device template below).

### Highlights (v0.6.7)

- **Native bilingual English & Simplified Chinese UI**: follows macOS system
  language by default and switches instantly without restarting from Settings,
  updating menus, panel, and windows live.
- **3 built-in themes + unified 4-Tab Bento Settings**: choose between **Flow**
  (default), **Tactile**, and **Classic** (all Light/Dark adaptive) on a
  `356pt` non-activating floating panel with live theme switching inside the
  unified 4-Tab Bento Settings window.
- **Snappy panel controls & 0% idle CPU**: 3-state menu-bar icon with optional
  speed readout (3s sliding average, auto-hides when idle); three equal
  telemetry columns (`DOWNLOAD / UPLOAD / MEMORY`) with a dual-line sparkline,
  routing segments (`Rule / Global / Direct`), mutually exclusive
  `Takeover [TUN | System Proxy]` switch, anti-squeeze proxy group cards,
  **one-click test-all-groups** plus inline latency tests, and subscription
  quota bars. Animations and live streams strictly pause when hidden or
  disconnected (**0% idle CPU**).
- **Safe network takeover & setup wizard**: automatic system-DNS
  takeover/restore in TUN mode, plus a one-click setup wizard (one admin
  prompt, offline bundled-core DMGs supported).
- **Independent idle auto-silent upgrades**: both the app and the `sing-box`
  core have independent **silent idle auto-upgrade** toggles — keeping
  structured release highlights while verifying, replacing, and restarting
  password-free once the window closes, with automatic per-version circuit
  breaking and rollback on failure.

## 🤖 One-click install & setup with an AI agent (recommended)

Copy the whole block below and paste it to any AI coding agent running on
your Mac (Claude Code / Codex / Antigravity / Cursor / Orca …):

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

Full steps (probes, Path A single-machine / Path B multi-device,
verification, troubleshooting table): **[docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)**;
the agent-readable index is [`llms.txt`](llms.txt) in the repo root.

## 📥 Install (three ways)

### 1. Homebrew Cask (recommended)

```bash
brew tap pharder56k/tap
brew install --cask sing-box-menubar
```

### 2. GitHub Releases DMG

Grab `SingBoxMenuBar-0.6.7.dmg` and its `.sha256` from
[Releases](https://github.com/pharder56k/sing-box-menubar-app/releases/tag/v0.6.7),
verify, then drag the app into `/Applications`:

```bash
shasum -a 256 SingBoxMenuBar-0.6.7.dmg   # must match the .sha256 file
```

> [!IMPORTANT]
> The app is ad-hoc signed and **not notarized by Apple**. If macOS says
> “damaged” or “cannot verify the developer” on first launch, run:
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/SingBoxMenuBar.app
> ```
>
> then open the app normally.

### 3. Build from source (no Xcode — Command Line Tools only)

```bash
xcode-select --install        # if CLT is not installed yet
git clone https://github.com/pharder56k/sing-box-menubar-app.git
cd sing-box-menubar-app
swift build -c release
./scripts/package-app.sh --dmg
# Fully offline installer (embeds a sing-box core; great for a brand-new Mac):
./scripts/package-app.sh --bundle-core /path/to/sing-box --dmg
```

## 🚀 3-minute quick start (single machine)

1. Open the app → if it says the managed environment is not set up yet,
   run the one-click wizard and enter your admin password once. It installs
   `SingBoxHelper` and the sing-box core under
   `/Library/Application Support/sing-box-menubar/` (config `0600`, dir `0700`).
2. In **Settings → Connection & Secret**, confirm the official API URL is
   `http://127.0.0.1:20124` (loopback only) and enter the API secret from
   your `config.json` (`services[].api.secret`) into the Keychain — never
   commit it. Hit **Test Connection**.
3. Make sure your sing-box 1.14+ config has a TUN inbound and the
   `type: "api"` service, then flip the power switch on the panel: TUN mode
   takes over system DNS automatically; switching to System Proxy mutually
   exclusively disables TUN and takes over HTTP/HTTPS/SOCKS proxies — and
   stopping the core always restores the system proxy so you never get cut off.

## ☁️ Automatic Mac-to-Mac Cloud Sync (recommended for dual Macs)

Enable it in **Settings → Cloud Sync** to keep two Macs (e.g. a Mac Studio and
a MacBook Air) in sync automatically with zero custom scripts:

- **Dual sync engines**: built-in **iCloud Drive folder** (no paid Apple
  Developer certificate required; native macOS sync + `kqueue` near-instant
  directory watching) and **WebDAV** (Jianguoyun / NAS / Nextcloud).
- **End-to-end encryption**: all synced payloads are encrypted locally via
  Apple **CryptoKit AES-256-GCM**, with the passphrase stored exclusively in
  each Mac's Keychain.
- **Anti-ping-pong normalized fingerprint**: strips host-specific fields before
  hashing so two Macs never trigger endless sync loops.
- **Safe idle reload & conflict protection**: app preferences sync
  automatically; core config updates are validated via `SingBoxHelper`
  (`sing-box check`), backed up, and reloaded automatically when idle — rolling
  back automatically on failure and prompting a clear side-by-side choice when
  both Macs edit concurrently.

## Advanced: multi-platform config sync (including iPad / Android)

Want one shared rule set across several Macs plus one-tap subscription updates
on iPad/Android? Start from the sanitized template in
[`templates/multi-device-sync/`](templates/multi-device-sync/) and build your
**private** config repo: local four-platform compilation, GitHub Actions
validation, Cloudflare KV distribution to mobile clients. Step-by-step guide:
**[docs/MULTI_DEVICE_SYNC.md](docs/MULTI_DEVICE_SYNC.md)** (template ships
with its own README and a dry-run check).

## Conflicts & FAQ

- **Coexisting with Tailscale (the golden setup)**: Tailscale's MagicDNS
  hijacks resolver #1 and breaks sing-box DNS. On each Mac run
  `Tailscale set --accept-dns=false` and give the `ts.net` suffix its own
  resolver in `/etc/resolver/ts.net` (e.g. `100.100.100.100`), so sing-box
  and Tailscale never fight over DNS.
- **Coexisting with LuLu / outbound firewalls**: LuLu can block sing-box's
  delegated UDP DNS and makes it look like “everything resolves but nothing
  loads”. Enable **Allow DNS Traffic** in LuLu and allow outbound traffic
  for SingBoxMenuBar and the sing-box core.
- **Mutually exclusive with Clash / Mihomo / GUI.for.SingBox TUN clients**:
  only **one** TUN core may run at a time (dual TUN = route/DNS fights and
  traffic black holes). The panel shows a conflict banner when it detects an
  external sing-box process — quit the other TUN client first, then let this
  app's helper start the core.
- **Why not the Clash API?** sing-box 1.14 ships a native `type: "api"`
  gRPC service, and Zashboard 3.23.0+ dropped sing-box backend support, so
  the legacy Clash API (20123) is unmaintained in new cores. This project
  therefore locks onto the single loopback port 20124.
- **Minimum system & memory**: macOS 14 (Sonoma) or later, Apple Silicon.
  Closing the panel unsubscribes from streaming data and pauses animations
  (0% idle CPU) — built specifically for an 8GB MacBook Air's memory budget.

## Contributing

Dev constraints (zero-dependency SwiftPM, the five safety red lines, CLT
build flow, release process): see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT — see [LICENSE](LICENSE). Note: if you bundle a sing-box core via
`--bundle-core` / DMG, that core itself is GPL-3.0 (upstream
[SagerNet/sing-box](https://github.com/SagerNet/sing-box)).
