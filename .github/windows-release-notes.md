## AI Proxy Tray 的首个 Windows 正式版

AI Proxy Tray 从同一个窗口或系统托盘启动 ChatGPT、Antigravity 和 Gemini。原测试版使用的代理地址、主题、应用配置和快捷方式备份会自动导入。

- ChatGPT 启动时把当前代理地址同步到本机 Codex 的 `.env`。
- Antigravity 按自己的代理配置启动。Gemini 启动时沿用 Windows 当前网络，卡片上的代理地址用于连通性测试。
- 启动和还原流程保留 Windows 系统代理和用户级环境变量的现有值。

从 Assets 下载 **AIProxyTray-Windows.zip**，解压运行 `AIProxyTray.exe`。用 **SHA256SUMS.txt** 校验 ZIP。需要更新旧桌面快捷方式时，在新版点击「一键开启」。

Requires Windows 10 or 11 (x64) with .NET Framework 4.8. The ZIP contains the portable executable and the original MIT license.

本项目源自 [xztsummer/chatgpt-proxy-manager](https://github.com/xztsummer/chatgpt-proxy-manager)。ZIP 随附保留原作者署名的 MIT 许可证。
