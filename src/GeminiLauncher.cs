using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

namespace AIProxyTray
{
    internal static class GeminiLauncher
    {
        public static string MigrateSavedExecutablePath(string path)
        {
            string name;
            try { name = Path.GetFileName(path.Trim().Trim('"')); }
            catch (ArgumentException) { return path; }
            if (string.Equals(name, "msedge.exe", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(name, "chrome.exe", StringComparison.OrdinalIgnoreCase))
                return "";
            return path;
        }

        public static bool? IsRunning()
        {
            return TargetApps.ProcessInSession(Path.GetFileNameWithoutExtension(GeminiInstallation.ExecutableName));
        }

        public static int Launch(string path)
        {
            string executable = GeminiInstallation.ResolveExecutable(path);
            if (executable.Length == 0 && !string.IsNullOrWhiteSpace(path))
                executable = GeminiInstallation.FindExecutable();
            if (executable.Length == 0)
                throw new InvalidOperationException("未检测到 Gemini Windows 版。请安装 Gemini，或在配置中选择 Gemini.exe。");

            // Coordinate launch attempts across the old and new launcher names.
            using (var gate = new Mutex(false, @"Local\HarnessProxyManager.GeminiLaunch"))
            {
                try
                {
                    if (!gate.WaitOne(5000)) throw new InvalidOperationException("Gemini 正在启动，请稍后再试。");
                }
                catch (AbandonedMutexException) { }
                try
                {
                    if (IsRunning() == true)
                        throw new InvalidOperationException("Gemini 已在运行。可从 Gemini 自己的托盘图标打开窗口。");
                    LogBus.Write("Gemini 启动程序：" + executable, LogKind.Detail);
                    LogBus.Write("Gemini 启动网络为 Windows 当前网络 · " + SystemProxyHelper.ModeLabel(), LogKind.Detail);
                    // The signed Windows client rejects Chromium proxy switches.
                    var start = new ProcessStartInfo(executable)
                    {
                        UseShellExecute = false,
                        WorkingDirectory = Path.GetDirectoryName(executable)
                    };
                    using (Process process = Process.Start(start))
                    {
                        if (process == null) throw new InvalidOperationException("无法创建 Gemini 进程。");
                        if (process.WaitForExit(2500))
                            throw new InvalidOperationException("Gemini 启动后很快退出，退出码 " + process.ExitCode + "。");
                        return process.Id;
                    }
                }
                finally { gate.ReleaseMutex(); }
            }
        }
    }
}
