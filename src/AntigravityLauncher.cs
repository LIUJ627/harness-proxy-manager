using System;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace ChatGPTProxyManager
{
    internal sealed class AntigravitySettings
    {
        public string ExecutablePath = "";
        public string ProxyAddress = "127.0.0.1:7890";

        private static string SettingsFile
        {
            get { return Path.Combine(Paths.DataDir, "antigravity.ini"); }
        }

        public static AntigravitySettings Load()
        {
            var settings = new AntigravitySettings();
            try
            {
                if (!File.Exists(SettingsFile)) return settings;
                foreach (string line in File.ReadAllLines(SettingsFile, Encoding.UTF8))
                {
                    int separator = line.IndexOf('=');
                    if (separator < 0) continue;
                    string key = line.Substring(0, separator);
                    string value = line.Substring(separator + 1);
                    if (key == "exePath") settings.ExecutablePath = value;
                    if (key == "proxyAddress") settings.ProxyAddress = value;
                }
            }
            catch (IOException ex)
            {
                LogBus.Write("读取 Antigravity 设置失败：" + ex.Message, LogKind.Warn);
            }
            catch (UnauthorizedAccessException ex)
            {
                LogBus.Write("读取 Antigravity 设置失败：" + ex.Message, LogKind.Warn);
            }
            return settings;
        }

        public void Save()
        {
            Directory.CreateDirectory(Paths.DataDir);
            string temporaryFile = SettingsFile + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllLines(temporaryFile, new[] {
                    "exePath=" + ExecutablePath,
                    "proxyAddress=" + ProxyAddress
                }, Encoding.UTF8);
                if (File.Exists(SettingsFile)) File.Replace(temporaryFile, SettingsFile, null);
                else File.Move(temporaryFile, SettingsFile);
            }
            finally
            {
                if (File.Exists(temporaryFile)) File.Delete(temporaryFile);
            }
        }
    }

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

        public static Uri ParseProxy(string address)
        {
            address = address.Trim();
            if (!address.StartsWith("http://", StringComparison.OrdinalIgnoreCase))
                address = "http://" + address;

            Uri proxy;
            if (!Uri.TryCreate(address, UriKind.Absolute, out proxy) ||
                proxy.Scheme != Uri.UriSchemeHttp || proxy.HostNameType == UriHostNameType.Unknown ||
                proxy.HostNameType == UriHostNameType.Basic || proxy.UserInfo.Length != 0 ||
                proxy.AbsolutePath != "/" || proxy.Query.Length != 0 || proxy.Fragment.Length != 0 ||
                proxy.Port <= 0)
            {
                throw new ArgumentException("请输入 HTTP 或混合端口地址，例如 127.0.0.1:7890。");
            }
            return proxy;
        }

        public static bool IsProxyListening(Uri proxy)
        {
            return NetUtil.IsListening(proxy.DnsSafeHost, proxy.Port, 1200);
        }

        internal static ProcessStartInfo CreateStartInfo(string path, Uri proxy)
        {
            string url = proxy.GetLeftPart(UriPartial.Authority);
            var start = new ProcessStartInfo(path,
                "--proxy-server=" + url + " --proxy-bypass-list=localhost;127.0.0.1;[::1]");
            start.WorkingDirectory = Path.GetDirectoryName(path);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.EnvironmentVariables["HTTP_PROXY"] = url;
            start.EnvironmentVariables["HTTPS_PROXY"] = url;
            start.EnvironmentVariables["ALL_PROXY"] = url;
            start.EnvironmentVariables["NO_PROXY"] = "localhost,127.0.0.1,::1";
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
                if (!IsProxyListening(proxy))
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
