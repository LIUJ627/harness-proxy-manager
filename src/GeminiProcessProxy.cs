using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace AIProxyTray
{
    internal static class GeminiProcessProxy
    {
        public const string WorkerArgument = "--gemini-proxy-worker";
        private const string EngineLogVariable = "AIPROXYTRAY_GEMINI_ENGINE_LOG";
        private static readonly string InstallDirectory = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "AIProxyTray Gemini Forwarder");

        public static string LogsDirectory { get { return Path.Combine(Paths.DataDir, "GeminiProxyLogs"); } }

        public static int Launch(string executable, Uri proxy)
        {
            if (proxy.Host != "127.0.0.1" && !string.Equals(proxy.Host, "localhost", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Gemini 需要 127.0.0.1 上的 Clash 混合端口。");

            string port = proxy.Port.ToString(CultureInfo.InvariantCulture);
            Directory.CreateDirectory(LogsDirectory);
            string launchId = Guid.NewGuid().ToString("N");
            string reply = ReplyPath(launchId);
            var start = new ProcessStartInfo(Paths.ExePath, WorkerArgument + " " + launchId + " " + port + " \"" + executable + "\"")
            {
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using (Process worker = Process.Start(start))
            {
                if (worker == null) throw new InvalidOperationException("无法创建 Gemini 转发进程。");
                var timeout = Stopwatch.StartNew();
                while (!File.Exists(reply))
                {
                    if (worker.HasExited && !File.Exists(reply))
                        throw new InvalidOperationException("Gemini 转发进程已退出，退出码 " + worker.ExitCode + "。");
                    if (timeout.ElapsedMilliseconds >= 25000)
                    {
                        if (!worker.HasExited) worker.Kill();
                        throw new TimeoutException("准备 Gemini 进程代理超时。");
                    }
                    Thread.Sleep(100);
                }
                string value = File.ReadAllText(reply, Encoding.UTF8);
                File.Delete(reply);
                int pid;
                if (int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out pid) && pid > 0) return pid;
                throw new InvalidOperationException(value);
            }
        }

        public static int RunWorker(string launchId, string portText, string executable)
        {
            Guid session;
            if (!Guid.TryParseExact(launchId, "N", out session)) return 1;
            string reply = ReplyPath(session.ToString("N"));
            bool accepted = false;
            try
            {
                int port;
                if (!int.TryParse(portText, NumberStyles.None, CultureInfo.InvariantCulture, out port) || port < 1 || port > 65535 ||
                    !Path.IsPathRooted(executable) || !File.Exists(executable) ||
                    !string.Equals(Path.GetFileName(executable), GeminiInstallation.ExecutableName, StringComparison.OrdinalIgnoreCase))
                    throw new ArgumentException("Gemini 启动参数无效。");
                using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
                {
                    if (new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator))
                        throw new InvalidOperationException("请以普通用户运行 AI Proxy Tray 的 Gemini 进程代理。");
                }

                string enginePath = Path.Combine(InstallDirectory, "ProxiFyre.exe");
                string portFile = Path.Combine(InstallDirectory, "proxy-port.txt");
                if (!File.Exists(enginePath) || !File.Exists(portFile))
                    throw new InvalidOperationException("首次使用请以管理员运行随附的 Prepare-GeminiProxy.ps1，准备 Gemini 转发组件。");
                if (!string.Equals(File.ReadAllText(portFile).Trim(), portText, StringComparison.Ordinal))
                    throw new InvalidOperationException("填写的端口与已准备的 Gemini 混合端口不同。请使用已准备的端口，或退出 Gemini 后重新运行准备脚本。");
                if (GeminiLauncher.IsRunning() == true) throw new InvalidOperationException("请从 Gemini 的托盘完全退出后再启动。");
                Process[] engines = Process.GetProcessesByName("ProxiFyre");
                try
                {
                    if (engines.Length > 0) throw new InvalidOperationException("检测到转发组件正在使用中。请退出现有 Gemini 或停止已有的 ProxiFyre 后重试。");
                }
                finally { foreach (Process engine in engines) engine.Dispose(); }
                VerifySocksPort(port);

                Directory.CreateDirectory(LogsDirectory);
                string log = Path.Combine(LogsDirectory, "forwarder-" + launchId + ".log");
                var start = new ProcessStartInfo(enginePath, "--allow-not-admin")
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WorkingDirectory = InstallDirectory
                };
                start.EnvironmentVariables[EngineLogVariable] = log;
                using (SafeFileHandle job = CreateWorkerJob())
                using (Process engine = Process.Start(start))
                {
                    if (engine == null) throw new InvalidOperationException("无法启动 Gemini 转发组件。");
                    if (!AssignProcessToJobObject(job, engine.Handle))
                    {
                        var error = new Win32Exception(Marshal.GetLastWin32Error());
                        if (!engine.HasExited) engine.Kill();
                        throw error;
                    }
                    WaitForEngine(engine, portText, log);
                    LogBus.Write("Gemini 转发就绪，正在启动原生客户端。", LogKind.Detail);
                    using (Process app = Process.Start(new ProcessStartInfo(executable)
                    {
                        UseShellExecute = false,
                        WorkingDirectory = Path.GetDirectoryName(executable)
                    }))
                    {
                        if (app == null) throw new InvalidOperationException("无法创建 Gemini 进程。");
                        if (app.WaitForExit(2000)) throw new InvalidOperationException("Gemini 启动后退出，退出码 " + app.ExitCode + "。");
                        if (engine.HasExited)
                        {
                            if (!app.HasExited) app.Kill();
                            throw new InvalidOperationException("Gemini 转发组件在启动期间退出。请查看组件日志。");
                        }
                        LogBus.Write("Gemini 进程转发已启动 · SOCKS5 127.0.0.1:" + portText, LogKind.Success);
                        WriteReply(reply, app.Id.ToString(CultureInfo.InvariantCulture));
                        accepted = true;
                        while (!app.WaitForExit(1000))
                        {
                            if (engine.HasExited)
                            {
                                LogBus.Write("Gemini 进程转发已中断。请退出 Gemini 后重新启动。", LogKind.Warn);
                                return 1;
                            }
                        }
                        while (GeminiLauncher.IsRunning() == true && !engine.HasExited) Thread.Sleep(500);
                    }
                }
                return 0;
            }
            catch (Exception ex)
            {
                LogBus.Write("Gemini 进程代理：" + ex.GetBaseException().Message, LogKind.Warn);
                if (!accepted) WriteReply(reply, ex.GetBaseException().Message);
                return 1;
            }
        }

        private static string ReplyPath(string launchId)
        {
            return Path.Combine(LogsDirectory, launchId + ".result");
        }

        private static void WriteReply(string path, string value)
        {
            string temporary = path + ".tmp";
            File.WriteAllText(temporary, value, new UTF8Encoding(false));
            File.Move(temporary, path);
        }

        private static void VerifySocksPort(int port)
        {
            try
            {
                using (var client = new TcpClient())
                {
                    if (!client.ConnectAsync("127.0.0.1", port).Wait(2500)) throw new TimeoutException();
                    using (NetworkStream stream = client.GetStream())
                    {
                        stream.ReadTimeout = 2500;
                        stream.WriteTimeout = 2500;
                        stream.Write(new byte[] { 5, 1, 0 }, 0, 3);
                        if (stream.ReadByte() == 5 && stream.ReadByte() == 0) return;
                    }
                }
            }
            catch (Exception ex)
            {
                Exception error = ex.GetBaseException();
                if (!(error is IOException) && !(error is SocketException) && !(error is TimeoutException)) throw;
            }
            throw new InvalidOperationException("Clash 的 127.0.0.1:" + port + " 需要开启无需认证的 SOCKS5 混合端口。");
        }

        private static void WaitForEngine(Process engine, string port, string log)
        {
            string route = "Successfully associated Gemini.exe to 127.0.0.1:" + port + " SOCKS5 proxy";
            var watch = Stopwatch.StartNew();
            while (watch.ElapsedMilliseconds < 10000)
            {
                if (engine.HasExited) throw new InvalidOperationException("Gemini 转发组件退出，退出码 " + engine.ExitCode + "。请检查驱动和组件日志。");
                if (File.Exists(log))
                {
                    try
                    {
                        using (var file = File.Open(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                        using (var reader = new StreamReader(file, Encoding.UTF8))
                        {
                            string contents = reader.ReadToEnd();
                            if (contents.Contains(route) && contents.Contains("SOCKS5 Local Router instance started successfully")) return;
                        }
                    }
                    catch (IOException) { }
                }
                Thread.Sleep(150);
            }
            throw new TimeoutException("转发组件尚未确认 Gemini 的 SOCKS5 规则。请查看组件日志。");
        }

        private static SafeFileHandle CreateWorkerJob()
        {
            SafeFileHandle job = CreateJobObject(IntPtr.Zero, null);
            var limits = new ExtendedJobLimits();
            limits.Basic.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            if (!job.IsInvalid && SetInformationJobObject(job, 9, ref limits, (uint)Marshal.SizeOf(typeof(ExtendedJobLimits)))) return job;
            var error = new Win32Exception(Marshal.GetLastWin32Error());
            job.Dispose();
            throw error;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct BasicJobLimits
        {
            public long ProcessTime, JobTime;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSet, MaximumWorkingSet;
            public uint ProcessLimit;
            public UIntPtr Affinity;
            public uint Priority, Scheduling;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct ExtendedJobLimits
        {
            public BasicJobLimits Basic;
            public ulong ReadOperations, WriteOperations, OtherOperations, ReadBytes, WriteBytes, OtherBytes;
            public UIntPtr ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateJobObject(IntPtr attributes, string name);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetInformationJobObject(SafeFileHandle job, int informationClass, ref ExtendedJobLimits limits, uint length);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool AssignProcessToJobObject(SafeFileHandle job, IntPtr process);
    }
}
