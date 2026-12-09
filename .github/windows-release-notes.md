## HTTPS 探测修复

修复 v1.0.0 中 Antigravity 和 Gemini 点击「测试 HTTPS」时出现 `sslProtocolType` 无效的问题。新版显式声明 .NET Framework 4.8 目标，由 Windows 按其 TLS 策略协商连接。遇到拒绝自动选择协议的旧版兼容设置时，探测器使用 TLS 1.2。

在 Windows 上通过本地 HTTP CONNECT 隧道验证了 `generativelanguage.googleapis.com` 和 `gemini.google.com` 的 TLS 握手及 HTTP 响应。

下载 **AIProxyTray-Windows.zip**，退出托盘中的旧启动器，再解压运行新版 `AIProxyTray.exe`。现有配置自动沿用。**SHA256SUMS.txt** 用于校验 ZIP。

Fixes the HTTPS probe error in Antigravity and Gemini by declaring the .NET Framework 4.8 target. The ZIP includes the portable executable and original MIT license. Based on [xztsummer/chatgpt-proxy-manager](https://github.com/xztsummer/chatgpt-proxy-manager).
