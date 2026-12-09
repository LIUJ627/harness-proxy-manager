using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text;
using System.Threading.Tasks;

namespace AIProxyTray
{
    internal sealed class TargetDefinition
    {
        public string Name;
        public string Icon;
        public string ProfileFile;
        public string DefaultEndpoint;
        public string LaunchArgument;
        public string BrowseFilter;
        public string PathLabel;
        public string ProxyLabel;
        public Uri ProbeUrl;
        public Func<string> FindExecutable;
        public Func<string, string> MigrateSavedExecutablePath;
        public Func<string, Uri, int> Launch;
        public Func<bool?> IsRunning;
        public Func<string> LogsDirectory;

        public string LaunchSummary(int pid, Uri proxy)
        {
            return "已启动 · PID " + pid + " · " + proxy.Authority;
        }
    }

    internal static class TargetApps
    {
        public static readonly TargetDefinition ChatGPT = new TargetDefinition
        {
            Name = "ChatGPT", DefaultEndpoint = "127.0.0.1:7897",
            Icon = "M2,3 H16 V13 H8 L4,16 V13 H2 Z M5,7 H13 M5,10 H10",
            ProbeUrl = new Uri("https://chatgpt.com/"),
            IsRunning = delegate { return ProcessInSession("ChatGPT"); }
        };

        public static readonly TargetDefinition Antigravity = new TargetDefinition
        {
            Name = "Antigravity", ProfileFile = "antigravity.ini", DefaultEndpoint = "127.0.0.1:7890",
            LaunchArgument = "--launch-antigravity", BrowseFilter = "Antigravity (Antigravity.exe)|Antigravity.exe",
            PathLabel = "程序路径（留空自动查找）",
            Icon = "M2,15 L9,2 L16,15 Z M5,11 H13 M8,15 L9,11 L10,15",
            ProbeUrl = new Uri("https://daily-cloudcode-pa.googleapis.com/"),
            FindExecutable = AntigravityLauncher.FindExecutable, Launch = AntigravityLauncher.Launch,
            IsRunning = delegate { return ProcessInSession("Antigravity"); },
            LogsDirectory = delegate { return AntigravityLauncher.LogDirectory; }
        };

        public static readonly TargetDefinition Gemini = new TargetDefinition
        {
            Name = "Gemini", ProfileFile = "gemini.ini", DefaultEndpoint = "127.0.0.1:7890",
            LaunchArgument = "--launch-gemini", BrowseFilter = "Gemini Windows (Gemini.exe)|Gemini.exe",
            PathLabel = "Gemini.exe 路径（留空自动查找）",
            ProxyLabel = "Clash 混合代理地址",
            Icon = "M9,1 C9,5 12,9 17,9 C12,9 9,13 9,17 C9,13 5,9 1,9 C5,9 9,5 9,1 Z",
            ProbeUrl = new Uri("https://gemini.google.com/"),
            FindExecutable = GeminiInstallation.FindExecutable, Launch = GeminiLauncher.Launch,
            MigrateSavedExecutablePath = GeminiLauncher.MigrateSavedExecutablePath,
            IsRunning = GeminiLauncher.IsRunning,
            LogsDirectory = delegate { return GeminiProcessProxy.LogsDirectory; }
        };

        public static readonly TargetDefinition[] All = { ChatGPT, Antigravity, Gemini };

        internal static bool? ProcessInSession(string name)
        {
            try
            {
                int session;
                using (var current = Process.GetCurrentProcess()) session = current.SessionId;
                Process[] processes = Process.GetProcessesByName(name);
                try
                {
                    foreach (Process process in processes)
                        if (!process.HasExited && process.SessionId == session) return true;
                    return false;
                }
                finally
                {
                    foreach (Process process in processes) process.Dispose();
                }
            }
            catch (InvalidOperationException) { return null; }
            catch (System.ComponentModel.Win32Exception) { return null; }
        }
    }

    internal sealed class TargetProfile
    {
        private readonly TargetDefinition _target;
        public string ExecutablePath = "";
        public string ProxyAddress;

        private string SettingsFile { get { return Path.Combine(Paths.DataDir, _target.ProfileFile); } }

        public TargetProfile(TargetDefinition target)
        {
            _target = target;
            ProxyAddress = target.DefaultEndpoint;
        }

        public static TargetProfile Load(TargetDefinition target)
        {
            var profile = new TargetProfile(target);
            try
            {
                if (!File.Exists(profile.SettingsFile)) return profile;
                foreach (string line in File.ReadAllLines(profile.SettingsFile, Encoding.UTF8))
                {
                    int separator = line.IndexOf('=');
                    if (separator < 0) continue;
                    string key = line.Substring(0, separator);
                    string value = line.Substring(separator + 1);
                    if (key == "exePath") profile.ExecutablePath = value;
                    else if (key == "proxyAddress") profile.ProxyAddress = value;
                }
                if (target.MigrateSavedExecutablePath != null)
                    profile.ExecutablePath = target.MigrateSavedExecutablePath(profile.ExecutablePath);
            }
            catch (IOException ex) { LogBus.Write(target.Name + " 设置读取失败：" + ex.Message, LogKind.Warn); }
            catch (UnauthorizedAccessException ex) { LogBus.Write(target.Name + " 设置读取失败：" + ex.Message, LogKind.Warn); }
            return profile;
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

        public int Start(Uri proxy)
        {
            string path = string.IsNullOrWhiteSpace(ExecutablePath) ? _target.FindExecutable() : ExecutablePath.Trim();
            return _target.Launch(path, proxy);
        }
    }

    internal static class ProxyEndpoint
    {
        public static Uri Parse(string address)
        {
            address = (address ?? "").Trim();
            if (!address.StartsWith("http://", StringComparison.OrdinalIgnoreCase)) address = "http://" + address;
            Uri proxy;
            if (!Uri.TryCreate(address, UriKind.Absolute, out proxy) ||
                proxy.Scheme != Uri.UriSchemeHttp || proxy.HostNameType == UriHostNameType.Unknown ||
                proxy.HostNameType == UriHostNameType.Basic || proxy.UserInfo.Length != 0 ||
                proxy.AbsolutePath != "/" || proxy.Query.Length != 0 || proxy.Fragment.Length != 0 ||
                proxy.Port <= 0)
                throw new ArgumentException("请输入 HTTP 或混合端口地址，例如 127.0.0.1:7890。");
            return proxy;
        }

        public static ProcessStartInfo CreateStartInfo(string path, Uri proxy)
        {
            string url = proxy.GetLeftPart(UriPartial.Authority);
            var start = new ProcessStartInfo(path,
                "--proxy-server=" + url + " --proxy-bypass-list=localhost;127.0.0.1;[::1]")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = Path.GetDirectoryName(path)
            };
            foreach (string variable in EnvUtil.ProxyVarNames) start.EnvironmentVariables[variable] = url;
            start.EnvironmentVariables["NO_PROXY"] = "localhost,127.0.0.1,::1";
            return start;
        }
    }

    internal sealed class HttpsProbeResult
    {
        public int HttpStatus;
        public int LatencyMs;
        public string Detail;
        public bool Reached { get { return HttpStatus != 0; } }
    }

    internal static class HttpsProxyProbe
    {
        private const int TimeoutMs = 6500;

        public static HttpsProbeResult Test(Uri proxy, Uri target)
        {
            var watch = Stopwatch.StartNew();
            var result = new HttpsProbeResult();
            try
            {
                using (var client = new TcpClient())
                {
                    WaitFor(client.ConnectAsync(proxy.DnsSafeHost, proxy.Port), watch);
                    using (NetworkStream stream = client.GetStream())
                    {
                        string authority = target.Host + ":" + target.Port.ToString(CultureInfo.InvariantCulture);
                        Write(stream, "CONNECT " + authority + " HTTP/1.1\r\nHost: " + authority + "\r\n\r\n", watch);
                        int connect = ReadStatus(stream, watch);
                        if (connect != 200) throw new IOException("代理隧道返回 HTTP " + connect + "。");

                        int headerBytes = 0;
                        string line;
                        while ((line = ReadLine(stream, watch)).Length != 0)
                        {
                            headerBytes += line.Length + 2;
                            if (headerBytes > 16384) throw new IOException("代理响应头过长。");
                        }

                        using (var tls = new SslStream(stream, true))
                        {
                            Authenticate(tls, target.DnsSafeHost, watch);
                            Write(tls, "HEAD " + target.PathAndQuery + " HTTP/1.1\r\nHost: " + target.Host +
                                "\r\nConnection: close\r\nUser-Agent: AIProxyTray\r\n\r\n", watch);
                            result.HttpStatus = ReadStatus(tls, watch);
                            result.Detail = target.Host + " HTTPS 可达 · HTTP " + result.HttpStatus;
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                result.Detail = target.Host + " 探测失败：" + ex.GetBaseException().Message;
            }
            result.LatencyMs = (int)watch.ElapsedMilliseconds;
            return result;
        }

        private static void Authenticate(SslStream tls, string host, Stopwatch watch)
        {
            // Use normal certificate validation without a second network check for revocation.
            try { WaitFor(tls.AuthenticateAsClientAsync(host, null, SslProtocols.None, false), watch); }
            catch (Exception ex)
            {
                var protocolError = ex.GetBaseException() as ArgumentException;
                if (protocolError == null || protocolError.ParamName != "sslProtocolType") throw;
                // Older .NET compatibility settings reject None before starting the handshake.
                WaitFor(tls.AuthenticateAsClientAsync(host, null, SslProtocols.Tls12, false), watch);
            }
        }

        private static int Remaining(Stopwatch watch)
        {
            int left = TimeoutMs - (int)watch.ElapsedMilliseconds;
            if (left <= 0) throw new TimeoutException("代理 HTTPS 请求超时。");
            return left;
        }

        private static void WaitFor(Task task, Stopwatch watch)
        {
            if (!task.Wait(Remaining(watch))) throw new TimeoutException("代理或 TLS 握手超时。");
        }

        private static void Write(Stream stream, string message, Stopwatch watch)
        {
            byte[] bytes = Encoding.ASCII.GetBytes(message);
            stream.WriteTimeout = Remaining(watch);
            stream.Write(bytes, 0, bytes.Length);
        }

        private static int ReadStatus(Stream stream, Stopwatch watch)
        {
            string[] parts = ReadLine(stream, watch).Split(' ');
            int code;
            if (parts.Length < 2 || !parts[0].StartsWith("HTTP/", StringComparison.Ordinal) ||
                !int.TryParse(parts[1], out code) || code < 100 || code > 599)
                throw new IOException("收到无效的 HTTP 响应。");
            return code;
        }

        private static string ReadLine(Stream stream, Stopwatch watch)
        {
            var text = new StringBuilder();
            while (text.Length < 4096)
            {
                stream.ReadTimeout = Remaining(watch);
                int value = stream.ReadByte();
                if (value < 0) throw new IOException("连接在响应前关闭。");
                if (value == '\n') return text.ToString().TrimEnd('\r');
                text.Append((char)value);
            }
            throw new IOException("HTTP 响应行过长。");
        }
    }
}
