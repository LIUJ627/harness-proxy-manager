using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Management;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

namespace ChatGPTProxyManager
{
    internal static class GeminiLauncher
    {
        private sealed class BrowserProcess
        {
            public int Id;
            public string Proxy;
        }

        public static string FindBrowser()
        {
            foreach (string executable in new[] { "msedge.exe", "chrome.exe" })
            {
                foreach (RegistryKey root in new[] { Registry.CurrentUser, Registry.LocalMachine })
                {
                    using (RegistryKey key = root.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\" + executable))
                    {
                        string found = key == null ? null : key.GetValue(null) as string;
                        if (IsBrowser(found)) return found;
                    }
                }

                string suffix = executable == "msedge.exe" ? @"Microsoft\Edge\Application" : @"Google\Chrome\Application";
                foreach (Environment.SpecialFolder folder in new[] {
                    Environment.SpecialFolder.ProgramFilesX86, Environment.SpecialFolder.ProgramFiles,
                    Environment.SpecialFolder.LocalApplicationData })
                {
                    string location = Environment.GetFolderPath(folder);
                    if (string.IsNullOrWhiteSpace(location)) continue;
                    string found = Path.Combine(location, suffix, executable);
                    if (IsBrowser(found)) return found;
                }
            }
            return "";
        }

        private static bool IsBrowser(string path)
        {
            if (string.IsNullOrWhiteSpace(path) || !Path.IsPathRooted(path) || !File.Exists(path)) return false;
            string name = Path.GetFileName(path);
            return name.Equals("msedge.exe", StringComparison.OrdinalIgnoreCase) ||
                   name.Equals("chrome.exe", StringComparison.OrdinalIgnoreCase);
        }

        private static string ProfileDirectory(string browserName)
        {
            return Path.Combine(Paths.DataDir, "gemini-browser", Path.GetFileNameWithoutExtension(browserName).ToLowerInvariant());
        }

        internal static ProcessStartInfo CreateStartInfo(string browser, Uri proxy)
        {
            string profile = ProfileDirectory(Path.GetFileName(browser));
            string flags = "--user-data-dir=\"" + profile + "\" --proxy-server=" + proxy.GetLeftPart(UriPartial.Authority) +
                " --app=https://gemini.google.com --no-first-run --disable-background-mode";
            var start = new ProcessStartInfo(browser, flags)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = Path.GetDirectoryName(browser)
            };
            ProxyEndpoint.SetProcessEnvironment(start, proxy);
            return start;
        }

        public static int Launch(string browser, Uri proxy)
        {
            if (!IsBrowser(browser))
                throw new InvalidOperationException("找不到 Edge 或 Chrome。请安装浏览器，或在配置中选择其 EXE。");
            browser = Path.GetFullPath(browser);
            if (!NetUtil.IsListening(proxy.DnsSafeHost, proxy.Port, 1200))
                throw new InvalidOperationException("代理端口 " + proxy.Authority + " 无法连接。");

            string expectedProxy = proxy.GetLeftPart(UriPartial.Authority);
            using (var gate = new Mutex(false, @"Local\HarnessProxyManager.GeminiLaunch"))
            {
                try
                {
                    if (!gate.WaitOne(5000)) throw new InvalidOperationException("Gemini 正在启动，请稍后再试。");
                }
                catch (AbandonedMutexException) { }
                try
                {
                    string name = Path.GetFileName(browser);
                    BrowserProcess active = FindProfileProcess(name);
                    if (active != null && !string.Equals(active.Proxy, expectedProxy, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("该 Gemini 浏览器仍使用先前的代理。关闭 Gemini 窗口后再应用新的代理地址。");

                    Directory.CreateDirectory(ProfileDirectory(name));
                    using (Process process = Process.Start(CreateStartInfo(browser, proxy)))
                    {
                        if (process == null) throw new InvalidOperationException("无法启动 Gemini 浏览器。");
                        if (!process.WaitForExit(2200)) return process.Id;

                        // Chromium 把同一专用资料的启动请求转交给已有实例后，新进程会正常退出。
                        if (process.ExitCode == 0)
                        {
                            active = FindProfileProcess(name);
                            if (active != null && string.Equals(active.Proxy, expectedProxy, StringComparison.OrdinalIgnoreCase))
                                return active.Id;
                        }
                        throw new InvalidOperationException("Gemini 浏览器提前退出，退出码 " + process.ExitCode + "。");
                    }
                }
                finally { gate.ReleaseMutex(); }
            }
        }

        public static bool? IsRunning()
        {
            try { return FindProfileProcess("msedge.exe") != null || FindProfileProcess("chrome.exe") != null; }
            catch (ManagementException) { return null; }
            catch (COMException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
        }

        private static BrowserProcess FindProfileProcess(string name)
        {
            int session;
            using (var current = Process.GetCurrentProcess()) session = current.SessionId;
            string profile = ProfileDirectory(name);
            string query = "SELECT ProcessId, CommandLine FROM Win32_Process WHERE SessionId = " + session +
                " AND Name = '" + name + "'";
            using (var search = new ManagementObjectSearcher(query))
            using (ManagementObjectCollection processes = search.Get())
            {
                foreach (ManagementBaseObject process in processes)
                using (process)
                {
                    string command = process["CommandLine"] as string;
                    if (string.IsNullOrEmpty(command)) continue;
                    string[] args = SplitCommandLine(command);
                    if (GetSwitch(args, "--type") != null) continue;
                    string candidate = GetSwitch(args, "--user-data-dir");
                    if (string.Equals(candidate, profile, StringComparison.OrdinalIgnoreCase))
                        return new BrowserProcess { Id = Convert.ToInt32(process["ProcessId"]), Proxy = GetSwitch(args, "--proxy-server") };
                }
            }
            return null;
        }

        internal static string GetSwitch(string[] args, string name)
        {
            for (int i = 1; i < args.Length; i++)
            {
                if (args[i].StartsWith(name + "=", StringComparison.OrdinalIgnoreCase))
                    return args[i].Substring(name.Length + 1);
                if (args[i].Equals(name, StringComparison.OrdinalIgnoreCase))
                    return i + 1 < args.Length ? args[i + 1] : "";
            }
            return null;
        }

        private static string[] SplitCommandLine(string command)
        {
            int count;
            IntPtr buffer = CommandLineToArgvW(command, out count);
            if (buffer == IntPtr.Zero) return new string[0];
            try
            {
                var args = new string[count];
                for (int i = 0; i < count; i++)
                    args[i] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(buffer, i * IntPtr.Size));
                return args;
            }
            finally { LocalFree(buffer); }
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr CommandLineToArgvW(string command, out int count);

        [DllImport("kernel32.dll")]
        private static extern IntPtr LocalFree(IntPtr memory);
    }
}
