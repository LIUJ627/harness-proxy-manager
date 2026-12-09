## Antigravity HTTPS 探测

- 使用会话后端 `daily-cloudcode-pa.googleapis.com` 做代理 HTTPS 探测。
- 探测通过时，卡片显示「HTTPS 可达」，HTTP 状态码记录在运行日志中。API 根路径的 `404` 表示服务器已通过 HTTPS 响应。

## Gemini Windows 桌面版

- 探测结果旁提示 Gemini 启动使用 Windows 当前网络，启动日志记录系统代理状态。
- 如果 Gemini 显示离线，可在 Clash 开启「系统代理」，或使用已配置的 TUN 路由，再从 Gemini 自己的托盘退出并重新打开。Windows 上已验证 Gemini 1.21.1 能通过系统代理加载主页面。

下载 **AIProxyTray-Windows.zip**，从托盘退出旧版 AI Proxy Tray，解压运行新版 `AIProxyTray.exe`。**SHA256SUMS.txt** 用于校验 ZIP。

The Antigravity check now probes its conversation backend. The dashboard shows HTTPS reachability and the log records the status code. The Gemini launch log reports the Windows system proxy status. The ZIP includes the original MIT license. Based on [xztsummer/chatgpt-proxy-manager](https://github.com/xztsummer/chatgpt-proxy-manager).
