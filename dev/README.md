# 开发期辅助脚本（普通用户不需要）

这些脚本是我在开发和验证界面时用的工具，保留下来方便后续维护和二次开发。
它们都不会修改系统设置（唯一例外见下），都支持通过参数指定目标窗口/文件。

| 脚本 | 用途 |
| --- | --- |
| `capture.ps1` | 默认用 `PrintWindow` 截取指定应用窗口，`-Screen` 截取屏幕上实际显示的窗口区域 |
| `crop.ps1` | 裁剪并放大截图，便于逐像素检查 UI 细节 |
| `compose.ps1` | 把多张截图横向拼成一张（README 里的浅/深色对比图就是这么生成的） |
| `click.ps1` | 在指定窗口的相对坐标上模拟一次点击（用于验证按钮事件） |
| `test-drag.ps1` | 模拟拖动标题栏与右下角边框，按当前屏幕工作区调整测试坐标。拖拽或缩放失败时返回非零退出码 |
| `test-https.ps1` | 以正式 EXE 的 .NET Framework 目标运行 HTTPS 探测，验证经本机 HTTP CONNECT 后能完成 TLS 握手并收到 Google 服务的 HTTP 响应 |
| `test-system-theme.ps1` | **注意：会临时修改 Windows 应用主题**（`AppsUseLightTheme`）并广播，用于验证"跟随系统"是否实时生效，用完请自行改回 |

调用示例：

```powershell
# 抓当前浅色主题的窗口内容
powershell -ExecutionPolicy Bypass -File dev\capture.ps1 -ProcessName AIProxyTray -OutPath dev\shot.png

# 截取屏幕上显示的窗口，并临时置顶避免被遮挡
powershell -ExecutionPolicy Bypass -File dev\capture.ps1 -ProcessName AIProxyTray -OutPath dev\shot-screen.png -Screen -TopMost
```

> 使用 `-Screen` 检查实机渲染和 DWM 圆角等合成效果。
