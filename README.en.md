# Harness Proxy Manager

[中文](README.md) | **English**

**Configure and launch ChatGPT, Antigravity, and Gemini from one Windows window.**

The Windows version builds as a single executable using C# and WPF. The macOS directory contains the original SwiftUI app for ChatGPT.

[![Release](https://img.shields.io/github/v/release/xztsummer/chatgpt-proxy-manager?label=download&style=flat-square&color=4f8cff)](../../releases/latest)
[![Platform](https://img.shields.io/badge/platform-Windows%2010%20%2F%2011%20%C2%B7%20macOS%2013%2B-4f8cff?style=flat-square)](#requirements)
[![.NET](https://img.shields.io/badge/dependency-built--in%20.NET%20Framework%204.8-8b5cf6?style=flat-square)](#requirements)
[![License](https://img.shields.io/badge/license-MIT-3ddc97?style=flat-square)](LICENSE)

<img src="docs/theme-light.png" alt="Harness Proxy Manager dashboard with three apps" width="900">

---

## The pain point

If `chatgpt.com` is not directly reachable on your network, the ChatGPT desktop app **cannot finish starting** — it just sits on the splash screen and spins. So before every use you have to do one of these:

- Open Clash Verge (or similar) and turn on **system proxy** — but that is a *global* setting: your intranet, VPN and every other app get routed through it too, and things break in confusing ways;
- Or turn on **TUN mode** — which needs administrator rights, installs a virtual network adapter, and frequently fights with VPN clients, Docker or Hyper-V virtual networks;
- And you always forget to turn it off again: forgot to enable → ChatGPT won't start; forgot to disable → other apps misbehave.

In short: **you change the whole system's networking just to run one app.**

## Why "just set an environment variable" doesn't work

The ChatGPT desktop app is an MSIX package (`OpenAI.Codex`) that contains **two network stacks**:

| Component | Network stack | Which proxy setting it honours |
| --- | --- | --- |
| Chromium / Electron shell (the UI) | Chromium networking | **Only the Windows system proxy or the `--proxy-server` launch switch** — it ignores `HTTP_PROXY` |
| Bundled Rust / Node parts (model & session traffic) | their own HTTP clients | `HTTP_PROXY` / `HTTPS_PROXY` environment variables |

Measured behaviour: with environment variables only, the Rust side does reach the API (the model list is fetched), but **the UI still hangs on the splash screen**, because the Chromium half keeps connecting directly.

And MSIX packaged-app shortcuts **cannot carry launch arguments**. That is the real reason people are forced to use the system proxy or TUN mode.

## The approach

1. **Pass a proxy argument to the desktop UI.** The packaged app receives `--proxy-server` through `IApplicationActivationManager::ActivateApplication`. The standalone executable receives the same address as a process argument.
2. **Sync native Codex before launch.** The manager writes the selected address into a managed block in `%USERPROFILE%\.codex\.env`. It uses the `.env` in `CODEX_HOME` when that directory is configured. Codex loads the settings at startup.
3. **Reuse the configuration from shortcuts.** One-click enable can create or take over Windows shortcuts. The window, notification area, and `--launch` use the same launch path.

### How it compares

| Approach | Scope | Admin rights | Driver / service | Daily cost |
| --- | --- | --- | --- | --- |
| System proxy | **Global** (all apps) | No | No | Toggle by hand every time |
| TUN mode | **Global** (network layer) | Yes | Yes (virtual adapter) | Toggle by hand; often conflicts with VPNs/VMs |
| Proxifier-style per-process proxy | Selected processes | Yes | Yes (network filter driver) | Rule maintenance |
| **This tool** | **Selected apps** | No | No | Configure once, then use the shortcut normally |

## Features

| Feature | Details |
| --- | --- |
| 🚀 **One-click enable** | Creates a "ChatGPT (Local Proxy)" shortcut and can take over the desktop shortcut and launch ChatGPT |
| ♻️ **One-click restore** | Removes the managed Codex proxy block and restores the original shortcuts |
| 🔍 **Environment detection** | Seven live checks: ChatGPT version & install type, which process owns the proxy port, system proxy, TUN, Codex `.env`, shortcuts, app running state |
| 🌐 **Editable proxy + real test** | Host/port are editable and remembered; "Test connectivity" performs an HTTP `CONNECT` to `chatgpt.com:443` instead of merely probing the port |
| 🎨 **Three themes** | Light (default) / dark / follow system; the choice is remembered and live-follows Windows theme changes |
| 🖥️ **App dashboard** | Cards for ChatGPT, Antigravity, and Gemini with individual settings and launch buttons. Supports light, dark, and system themes. |
| 📜 **Run log** | Every action is logged, one-click copy, history kept in `manager.log` — no guessing when diagnosing |
| ⌨️ **CLI switches** | `--launch` / `--enable` / `--restore` / `--test` / `--detect` for scripting or integration |
| 🪶 **Single executable** | About 510 KB, built with the in-box `csc.exe` and runs on Windows' .NET Framework 4.8 |
| 🔄 **Survives app updates** | Resolves the MSIX package identity and install path dynamically — a Store update of ChatGPT needs no changes |

## Screenshots

**Light theme · ChatGPT settings**

![Light theme](docs/theme-light.png)

**Dark theme · Gemini settings**

![Dark theme](docs/theme-dark.png)

**Follow system**

![Follow system](docs/theme-system.png)

## Quick start

1. Download `ChatGPTProxyManager.exe` from [Releases](../../releases/latest) (single file, no installer);
2. Run it, confirm the proxy address (default `127.0.0.1:7897`, the usual mixed port of Clash Verge / mihomo)
   and press **Test connectivity** until it reports "available";
3. Press **One-click enable**. A "ChatGPT (Local Proxy)" shortcut appears on the desktop, and your existing
   "ChatGPT" shortcut is repointed to this program (the original is backed up automatically);
4. From now on just double-click **ChatGPT** — **no system proxy or TUN needed**.

> Windows SmartScreen may warn about an unknown publisher (the exe is not code-signed): choose
> "More info" → "Run anyway". If you prefer, build it yourself from source — the build is reproducible
> from this repository.

### App dashboard and notification area (Windows)

The status bar shows the selected proxy endpoint, whether the external proxy port is listening, and the Windows system proxy state. The app cards show process status, the last connectivity result, and its latency. Use **Launch** on a card or open its own **Configure** panel.

| App | Proxy and launch | Connectivity check |
| --- | --- | --- |
| ChatGPT | MSIX or EXE launch with native Codex `.env` sync, default `127.0.0.1:7897` | HTTP CONNECT to `chatgpt.com:443` |
| Antigravity | Auto-detect or select `Antigravity.exe`. Passes proxy arguments and child-process environment variables, default `127.0.0.1:7890` | Proxied HTTPS to `https://generativelanguage.googleapis.com/` |
| Gemini | Auto-detect the Gemini Windows app or select `Gemini.exe`. Launch uses the current system network. | HTTPS to `https://gemini.google.com/` through the test proxy, default `127.0.0.1:7890` |

The ChatGPT proxy block preserves the existing `.env` content and adds loopback proxy exceptions. **One-click restore** removes the managed block. A running ChatGPT session uses the configuration it read at startup. After changing ports, quit the app when the session is idle and launch it again to apply the selected port.

The Windows manager preserves existing system proxy settings and user-level environment variables, including values configured by earlier versions. An external sign-in browser uses its own network settings.

Leave the Gemini path blank to locate the app through Windows app registrations, installation records, Start menu shortcuts, and common install locations. For a versioned installation, the manager locates the app's `Gemini.exe` inside the version folder. Gemini for Windows rejects `--proxy-server`, so the manager uses the normal desktop launch. Gemini follows the current Windows network route and any configured system proxy. The Gemini card's proxy address controls its HTTPS test. Existing Edge or Chrome paths reset to automatic detection.

The HTTPS probe measures the tunnel, TLS handshake, and the time to receive the site's response and displays the HTTP status.

Click **×** to hide the manager. The notification-area menu shows each app's status and provides a launch action. Double-click the icon to reopen the window.

### Requirements

- Windows 10 19041+ or Windows 11 (x64)
- .NET Framework 4.8 — **included with** Windows 10 1903+ and Windows 11
- A running local proxy client (Clash Verge / mihomo / sing-box / v2rayN …) listening on a local
  HTTP/mixed port
- Install the Windows version of ChatGPT, Antigravity, or Gemini as needed.

### Uninstall / revert

Press **One-click restore** inside the app first (removes the managed Codex proxy block, deletes the created shortcuts, and restores
the original shortcut), then delete `%LOCALAPPDATA%\ChatGPTProxyManager`. The tool installs no service,
no driver, and never touches your proxy client's configuration.

## FAQ

**Do I have to use Clash Verge?**
No. Any client listening on a local HTTP/mixed port works — just edit the proxy address in the UI
(e.g. `127.0.0.1:7890`).

**My pinned taskbar icon still opens the un-proxied app.**
Taskbar pins point at the original application and cannot be rewritten by third-party programs.
Unpin it and pin the "ChatGPT (Local Proxy)" shortcut instead.

**Do I need to reconfigure after ChatGPT updates from the Store?**
No. The package identity and install path are resolved dynamically on every start.

**Is this some kind of hack? Is it safe?**
All of the logic lives in this repository. The Windows manager syncs Codex’s `.env`, manages shortcuts, and starts the packaged app through the Windows COM activation interface. Every action it takes is visible in the run log.

## Command line

Command results are logged to `%LOCALAPPDATA%\ChatGPTProxyManager\manager.log`:

```powershell
ChatGPTProxyManager.exe --detect     # print environment detection results
ChatGPTProxyManager.exe --test       # test proxy connectivity (exit 0 = ok, 2 = failed)
ChatGPTProxyManager.exe --enable     # one-click enable
ChatGPTProxyManager.exe --restore    # one-click restore
ChatGPTProxyManager.exe --launch     # silently start ChatGPT proxied (used by shortcuts)
ChatGPTProxyManager.exe --launch-antigravity # launch Antigravity with its saved profile
ChatGPTProxyManager.exe --launch-gemini      # start the Gemini Windows app on the current system network
```

## How it works

```
ChatGPTProxyManager.exe
├── detect   read the MSIX package repository in the registry → identity / version / install path
│            (no PowerShell, no admin); read netstat for the port owner, the registry for the system
│            proxy, and enumerate adapters to spot TUN
├── enable   create or take over shortcuts via WScript.Shell
├── launch   sync native Codex .env and start ChatGPT with --proxy-server,
│            or foreground the running app
└── restore  remove the managed proxy block and restore the shortcuts
```

- Stack: C# 5 + WPF (XAML loaded at runtime via `XamlReader`) + the in-box `csc.exe`. **No third-party dependencies.**
- Themes: two palette dictionaries (`src/ThemeLight.xaml` / `src/ThemeDark.xaml`) referenced through
  `DynamicResource`; switching swaps one merged dictionary and takes effect instantly.
- The borderless window uses `WindowChrome` and a custom title bar. WPF backgrounds, card shadows, and
  thin borders provide depth in both themes.

## Project layout & build

```
src/
  Core.cs            detection, shortcuts, COM activation, proxy test, enable/restore, themes
  MainWindow.cs      UI controller (events, state refresh, theme switching, animations)
  MainWindow.xaml    layout & styles (loaded at runtime)
  CodexProxyConfig.cs  native Codex .env synchronization
  TargetApps.cs      GeminiInstallation.cs  GeminiLauncher.cs  AppDashboard.cs
  ThemeLight.xaml    light palette        ThemeDark.xaml   dark palette
  Program.cs         entry point and CLI switches
  app.manifest       per-monitor DPI awareness, Windows 10/11 compatibility
build/
  build.ps1          one-shot compile (re-encodes sources as UTF-8 BOM, generates the icon if missing)
  install.ps1        install to %LOCALAPPDATA%
  make-icon.ps1      generate the multi-size .ico icon
dev/                 development helpers (screenshots, pixel probes, synthetic clicks) — see dev/README.md
docs/                screenshots used by the README
```

Build (uses the in-box `csc.exe`, no .NET SDK required):

```powershell
powershell -ExecutionPolicy Bypass -File build\build.ps1     # outputs dist\ChatGPTProxyManager.exe
powershell -ExecutionPolicy Bypass -File build\install.ps1   # install to %LOCALAPPDATA%
```

## Scope and known limitations

- Targets the **ChatGPT desktop app (MSIX package `OpenAI.Codex`)**. The same "activate with arguments"
  trick can be ported to other MSIX-packaged Electron apps by adjusting the package-name matching.
- Requires the proxy client to be running; when the port is not listening the tool says so explicitly
  instead of letting ChatGPT hang.
- The exe is not code-signed, so SmartScreen will warn on first run.
- Not affiliated with OpenAI in any way; it only drives the publicly installed desktop app.
- Developed and verified on Windows 11 (build 26200) with Clash Verge Rev (mihomo, mixed port 7897) and
  the ChatGPT desktop app 26.908.4834. Other clients/versions should work the same — feedback welcome.

## License

[MIT](LICENSE)
