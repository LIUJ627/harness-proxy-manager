using System;
using System.Diagnostics;
using System.IO;

namespace ChatGPTProxyManager
{
    internal static class AntigravityLauncher
    {
        public const string ExecutableName = "Antigravity.exe";
        private static readonly object LaunchLock = new object();

        public static string LogDirectory
        {
            get
            {
                return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                    "Antigravity", "logs");
            }
        }

        public static string FindExecutable()
        {
            string[] folders = {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs"),
                Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86)
            };
            foreach (string folder in folders)
            {
                if (!Path.IsPathRooted(folder)) continue;
                string candidate = Path.Combine(folder, "antigravity", ExecutableName);
                if (File.Exists(candidate)) return candidate;
            }
            return "";
        }

        internal static ProcessStartInfo CreateStartInfo(string path, Uri proxy)
        {
            string url = proxy.GetLeftPart(UriPartial.Authority);
            var start = new ProcessStartInfo(path,
                "--proxy-server=" + url + " --proxy-bypass-list=localhost;127.0.0.1;[::1]");
            start.WorkingDirectory = Path.GetDirectoryName(path);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            ProxyEndpoint.SetProcessEnvironment(start, proxy);
            return start;
        }

        public static int Launch(string path, Uri proxy)
        {
            if (!Path.IsPathRooted(path) || !File.Exists(path) ||
                !string.Equals(Path.GetFileName(path), ExecutableName, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("找不到 Antigravity.exe，请选择实际安装位置。");
            }

            lock (LaunchLock)
            {
                EnsureNotRunning();
                if (!NetUtil.IsListening(proxy.DnsSafeHost, proxy.Port, 1200))
                    throw new InvalidOperationException("代理端口 " + proxy.Authority + " 无法连接。请检查 Clash 的 HTTP 或混合端口。");

                using (Process process = Process.Start(CreateStartInfo(path, proxy)))
                {
                    if (process == null)
                        throw new InvalidOperationException("未能创建 Antigravity 进程。");
                    if (process.WaitForExit(2500))
                        throw new InvalidOperationException("Antigravity 启动后很快退出，退出码 " + process.ExitCode + "。请查看应用日志。");
                    return process.Id;
                }
            }
        }

        private static void EnsureNotRunning()
        {
            int session;
            using (var current = Process.GetCurrentProcess()) session = current.SessionId;
            Process[] running = Process.GetProcessesByName("Antigravity");
            try
            {
                foreach (Process process in running)
                {
                    if (!process.HasExited && process.SessionId == session)
                        throw new InvalidOperationException("Antigravity 已在运行。如需应用新的代理配置，请从托盘完全退出后再启动。");
                }
            }
            finally
            {
                foreach (Process process in running) process.Dispose();
            }
        }
    }
}
