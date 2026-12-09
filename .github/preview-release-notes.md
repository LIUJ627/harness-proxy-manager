## 原生 Gemini 进程代理预览

AI Proxy Tray 启动原生 Gemini 时，自动管理后台转发组件，将 `Gemini.exe` 的 TCP 和 UDP 连接交给 Clash 的混合端口。启动路径支持主窗口、托盘和 `--launch-gemini`。Windows 系统代理和 TUN 可以保持关闭。

### 首次准备（Windows x64）

先运行 Clash 的混合端口 `127.0.0.1:7890`。核对 ZIP 的 SHA256 后解压，以管理员权限打开 Windows PowerShell，从解压目录运行下面的脚本。

```powershell
.\Prepare-GeminiProxy.ps1 -Port 7890
```

准备脚本校验上游包，安装签名 Windows Packet Filter 驱动，在 Program Files 安装独立的 ProxiFyre 转发组件，并创建该程序的防火墙规则。安装驱动时网络可能短暂重连。

之后从 Gemini 的托盘完全退出旧实例，再以普通用户运行 `AIProxyTray.exe`，点击「启动 Gemini」。关闭 Gemini 后，启动器会结束本次转发进程。

This is an opt-in Windows preview for native Gemini process forwarding via the local Clash mixed port. The ZIP includes the preparation script and the original MIT license. Based on [xztsummer/chatgpt-proxy-manager](https://github.com/xztsummer/chatgpt-proxy-manager).
