# AI Proxy Tray

[简体中文](README.md) · **English**

Launch **ChatGPT, Antigravity, and Gemini** from one Windows dashboard or the notification area. ChatGPT and Antigravity can use a local HTTP or mixed proxy port. Gemini uses the current Windows network route.

[![Release](https://img.shields.io/github/v/release/LIUJ627/harness-proxy-manager?label=Windows%20Release&style=flat-square&color=4f8cff)](https://github.com/LIUJ627/harness-proxy-manager/releases/latest)
[![License](https://img.shields.io/badge/license-MIT-3ddc97?style=flat-square)](LICENSE)

[Download Windows ZIP](https://github.com/LIUJ627/harness-proxy-manager/releases/latest/download/AIProxyTray-Windows.zip) · [SHA256 checksum](https://github.com/LIUJ627/harness-proxy-manager/releases/latest/download/SHA256SUMS.txt) · [Release history](https://github.com/LIUJ627/harness-proxy-manager/releases)

![AI Proxy Tray in the light theme](docs/theme-light.png)

## Get started

1. Extract the ZIP and run `AIProxyTray.exe` on Windows 10 or 11 (x64) with .NET Framework 4.8.
2. Open an app's configuration and enter the HTTP or mixed port of your running proxy client, such as `127.0.0.1:7890`.
3. Test the connection and launch the app from its card. Click **×** to hide the launcher, then right-click the notification-area icon to launch any of the three apps.

Compare the ZIP's PowerShell hash with `SHA256SUMS.txt` from the release.

```powershell
Get-FileHash .\AIProxyTray-Windows.zip -Algorithm SHA256
```

## How each app connects

| App | Launch behavior | Connectivity check |
| --- | --- | --- |
| **ChatGPT** | Detects the Store or standalone installation. Passes `--proxy-server` to the desktop client and syncs the same address to native Codex's `.env`. Defaults to `127.0.0.1:7897` | HTTP CONNECT to `chatgpt.com:443` |
| **Antigravity** | Detects `Antigravity.exe` or accepts a custom path. Passes a proxy argument and process-level proxy variables. Defaults to `127.0.0.1:7890` | Probes the `daily-cloudcode-pa.googleapis.com` conversation backend through the proxy. The card shows reachability and latency, and the log records the HTTP status |
| **Gemini** | Detects the Gemini Windows app or accepts a custom executable path. Uses the current Windows network route | Proxied HTTPS to `gemini.google.com`, default test port `7890`. The configured address applies to the test |

If Gemini for Windows reports that it is offline, enable System Proxy in Clash or use an existing TUN route. Quit Gemini from its own notification area menu and open it again from the launcher. The launch log records the current Windows system proxy status.

The Codex configuration goes to `%USERPROFILE%\.codex\.env` or the `.env` in `CODEX_HOME` when configured. The launcher preserves existing entries and manages its own proxy block. Fully exit and relaunch a running ChatGPT instance to apply a different port. The launcher leaves Windows system proxy and user environment settings under your control. External sign-in browsers use their existing network settings.

## Upgrade from a test build

Exit the old launcher from the notification area, then extract and run `AIProxyTray.exe`. It imports missing proxy settings, theme preferences, Antigravity and Gemini profiles, and the original shortcut backup from the previous data directory into `%LOCALAPPDATA%\AIProxyTray`. Use **One-click enable** again to update any Start menu or desktop shortcuts created by the old launcher.

**One-click restore** removes the launcher-managed Codex proxy block and shortcuts, then restores the backed-up ChatGPT shortcut. The run log is at `%LOCALAPPDATA%\AIProxyTray\manager.log`.

## Commands and build

```powershell
.\AIProxyTray.exe --launch
.\AIProxyTray.exe --launch-antigravity
.\AIProxyTray.exe --launch-gemini
.\AIProxyTray.exe --detect
.\AIProxyTray.exe --test
.\AIProxyTray.exe --enable
.\AIProxyTray.exe --restore

# Build dist\AIProxyTray.exe from the repository root
powershell -File build\build.ps1
```

The Windows app uses C#, WPF, and the .NET Framework `csc.exe` compiler. The build script generates the application icon. [Development scripts](dev/README.md) · [Dark theme](docs/theme-dark.png) · [System theme](docs/theme-system.png)

## Credits and license

AI Proxy Tray is derived from [xztsummer/chatgpt-proxy-manager](https://github.com/xztsummer/chatgpt-proxy-manager). The original copyright notice and [MIT license](LICENSE) are preserved. The Windows ZIP includes the license. The [macOS source](macos/README.md) contains the upstream ChatGPT-only launcher and can be built separately.
