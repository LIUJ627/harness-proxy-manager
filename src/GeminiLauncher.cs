using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

namespace ChatGPTProxyManager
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

        public static int Launch(string path, Uri proxy)
        {
            string executable = GeminiInstallation.ResolveExecutable(path);
            if (executable.Length == 0 && !string.IsNullOrWhiteSpace(path))
                executable = GeminiInstallation.FindExecutable();
            if (executable.Length == 0)
                throw new InvalidOperationException("未检测到 Gemini Windows 版。请安装 Gemini，或在配置中选择 Gemini.exe。");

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
                        throw new InvalidOperationException("Gemini 已在运行。要重新应用代理，请先从 Gemini 的托盘菜单退出，再启动。");
                    if (!NetUtil.IsListening(proxy.DnsSafeHost, proxy.Port, 1200))
                        throw new InvalidOperationException("代理端口 " + proxy.Authority + " 无法连接。请检查 Clash 的 HTTP 或混合端口。");

                    LogBus.Write("Gemini 启动程序：" + executable, LogKind.Detail);
                    using (Process process = Process.Start(ProxyEndpoint.CreateStartInfo(executable, proxy)))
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
