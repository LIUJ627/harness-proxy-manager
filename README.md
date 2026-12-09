# AI Proxy Tray

**简体中文** · [English](README.en.md)

在 Windows 上从同一个窗口或系统托盘启动 **ChatGPT、Antigravity 和 Gemini**。ChatGPT 和 Antigravity 使用本地 HTTP 或混合代理端口。Gemini 使用 Clash 混合端口按进程转发。

[![Release](https://img.shields.io/github/v/release/LIUJ627/harness-proxy-manager?label=Windows%20Release&style=flat-square&color=4f8cff)](https://github.com/LIUJ627/harness-proxy-manager/releases/latest)
[![License](https://img.shields.io/badge/license-MIT-3ddc97?style=flat-square)](LICENSE)

[下载 Windows ZIP](https://github.com/LIUJ627/harness-proxy-manager/releases/latest/download/AIProxyTray-Windows.zip) · [SHA256 校验文件](https://github.com/LIUJ627/harness-proxy-manager/releases/latest/download/SHA256SUMS.txt) · [发布记录](https://github.com/LIUJ627/harness-proxy-manager/releases)

![AI Proxy Tray 浅色仪表板](docs/theme-light.png)

## 开始使用

1. 在 Windows 10 或 11（x64）上解压 ZIP，运行 `AIProxyTray.exe`。程序使用 .NET Framework 4.8。
2. 在「配置」中填入已运行的 Clash Verge、mihomo 或其他代理客户端的 HTTP／混合端口，例如 `127.0.0.1:7890`。
3. 使用「测试连通性」检查所选端口，然后从应用卡片启动对应程序。点击右上角 **×** 后，右键托盘图标也能启动三个应用。

可以用 PowerShell 计算下载文件的 SHA256，与发布页的 `SHA256SUMS.txt` 对照。

```powershell
Get-FileHash .\AIProxyTray-Windows.zip -Algorithm SHA256
```

## 各应用的启动方式

| 应用 | 启动与代理 | 连通性测试 |
| --- | --- | --- |
| **ChatGPT** | 识别微软商店版和独立安装版。启动时为界面传入 `--proxy-server`，并把同一地址同步到本机 Codex 的 `.env`。默认 `127.0.0.1:7897` | HTTP CONNECT 到 `chatgpt.com:443` |
| **Antigravity** | 自动查找或手动选择 `Antigravity.exe`。向启动的进程传入代理参数和环境变量。默认 `127.0.0.1:7890` | 经代理访问会话后端 `daily-cloudcode-pa.googleapis.com`，卡片显示连通状态与耗时，HTTP 状态码记录在日志 |
| **Gemini** | 查找本机的 Gemini Windows 版，也可手动指定 `Gemini.exe`。由 AI Proxy Tray 启动转发组件，经 `127.0.0.1:7890` 混合端口代理 Gemini 进程 | 经同一端口探测 `gemini.google.com` |

### 首次准备 Gemini 进程代理

Windows x64 上，先启动 Clash 的混合端口，然后在管理员 Windows PowerShell 运行 ZIP 里的 `Prepare-GeminiProxy.ps1`。源码中脚本位于 `build/`。脚本从上游下载并核对签名驱动和代理组件的校验值，将转发组件安装到 Program Files，并为该组件添加专用防火墙规则。安装驱动时网络可能短暂重新连接。

```powershell
.\Prepare-GeminiProxy.ps1 -Port 7890
```

准备完成后，以普通用户运行 AI Proxy Tray，保持系统代理和 TUN 关闭，从应用卡片或托盘启动 Gemini。启动器随 Gemini 会话管理后台转发进程。Gemini 的网络过滤驱动和组件只在首次准备时安装。组件使用现有 Windows DNS，Clash 出站仍根据你的分流规则选择节点。若调整混合端口，先完全退出 Gemini，再用新端口重新运行准备脚本并更新 Gemini 卡片配置。

转发组件使用独立的 [ProxiFyre](https://github.com/wiresock/proxifyre) 和 [Windows Packet Filter](https://github.com/wiresock/ndisapi) 上游发布包。

ChatGPT 的 Codex 配置默认写入 `%USERPROFILE%\.codex\.env`。设置了 `CODEX_HOME` 时使用对应目录。程序保留原有条目，更新自己的代理区块。若 ChatGPT 已运行，完全退出再从托盘或窗口启动即可应用新配置。Windows 系统代理和用户级环境变量由用户自行管理，外部登录浏览器使用其现有网络设置。

## 从测试版升级

退出托盘里的旧启动器，解压新版并运行 `AIProxyTray.exe`。新版会从旧目录读取代理地址、主题、Antigravity 与 Gemini 配置以及原快捷方式备份，并把缺失项复制到 `%LOCALAPPDATA%\AIProxyTray`。如果之前用过「一键开启」，在新版再点一次即可更新桌面和开始菜单快捷方式。

「一键还原」可以移除启动器写入的 Codex 代理区块和受管快捷方式，并恢复原始 ChatGPT 快捷方式。日志位于 `%LOCALAPPDATA%\AIProxyTray\manager.log`。

## 命令行与构建

```powershell
.\AIProxyTray.exe --launch
.\AIProxyTray.exe --launch-antigravity
.\AIProxyTray.exe --launch-gemini
.\AIProxyTray.exe --detect
.\AIProxyTray.exe --test
.\AIProxyTray.exe --enable
.\AIProxyTray.exe --restore

# 从仓库根目录构建 dist\AIProxyTray.exe
powershell -File build\build.ps1
```

Windows 版使用 C#、WPF 和 .NET Framework 自带的 `csc.exe`。构建所需的图标由脚本生成。[开发辅助脚本](dev/README.md) · [深色主题](docs/theme-dark.png) · [跟随系统主题](docs/theme-system.png)

## 来源与许可证

本项目由 [xztsummer/chatgpt-proxy-manager](https://github.com/xztsummer/chatgpt-proxy-manager) 派生，保留原作者 xztsummer 的版权声明及 [MIT 许可证](LICENSE)。Windows ZIP 随附该许可证。[macOS 源码](macos/README.md)保留上游的 ChatGPT 专用启动器，可单独构建。
