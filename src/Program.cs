// AI Proxy Tray - 入口（普通模式打开界面；--launch 模式静默带代理启动 ChatGPT）
using System;
using System.Windows;

// The standalone csc build has no project file to emit the framework target.
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8", FrameworkDisplayName = ".NET Framework 4.8")]
[assembly: System.Reflection.AssemblyTitle(AIProxyTray.AppConstants.ProductName)]
[assembly: System.Reflection.AssemblyProduct(AIProxyTray.AppConstants.ProductName)]
[assembly: System.Reflection.AssemblyVersion(AIProxyTray.AppConstants.Version + ".0")]
[assembly: System.Reflection.AssemblyFileVersion(AIProxyTray.AppConstants.Version + ".0")]
[assembly: System.Reflection.AssemblyInformationalVersion(AIProxyTray.AppConstants.Version)]
[assembly: System.Reflection.AssemblyCopyright("Copyright (c) 2026 xztsummer")]

namespace AIProxyTray
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            try
            {
                return RunCore(args);
            }
            catch (Exception ex)
            {
                ReportCrash(ex);
                MessageBox.Show("程序启动失败：" + ex.Message + "\n\n详细信息已写入：\n" + Paths.DataDir + "\\crash.log",
                    AppConstants.ProductName, MessageBoxButton.OK, MessageBoxImage.Error);
                return 1;
            }
        }

        private static void ReportCrash(Exception ex)
        {
            try
            {
                System.IO.Directory.CreateDirectory(Paths.DataDir);
                string text = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + ex.ToString() + "\r\n\r\n";
                System.IO.File.AppendAllText(Paths.DataDir + "\\crash.log", text);
            }
            catch { }
        }

        private static int RunCore(string[] args)
        {
            if (args.Length == 4 && string.Equals(args[0], GeminiProcessProxy.WorkerArgument, StringComparison.Ordinal))
                return GeminiProcessProxy.RunWorker(args[1], args[2], args[3]);

            bool launchMode = false;
            bool enableMode = false;
            bool restoreMode = false;
            bool testMode = false;
            bool detectMode = false;
            foreach (string arg in args)
            {
                if (string.Equals(arg, "--launch", StringComparison.OrdinalIgnoreCase)) launchMode = true;
                else if (string.Equals(arg, "--enable", StringComparison.OrdinalIgnoreCase)) enableMode = true;
                else if (string.Equals(arg, "--restore", StringComparison.OrdinalIgnoreCase)) restoreMode = true;
                else if (string.Equals(arg, "--test", StringComparison.OrdinalIgnoreCase)) testMode = true;
                else if (string.Equals(arg, "--detect", StringComparison.OrdinalIgnoreCase)) detectMode = true;
            }

            Paths.ImportPreviousSettings();
            Settings settings = Settings.Load();

            foreach (TargetDefinition target in TargetApps.All)
            {
                if (target.LaunchArgument != null &&
                    Array.Exists(args, arg => string.Equals(arg, target.LaunchArgument, StringComparison.OrdinalIgnoreCase)))
                    return RunExternalTarget(target);
            }

            // 命令行模式（便于脚本调用与自动化验证）
            if (enableMode)
            {
                LogBus.Write("=== 命令行一键开启 ===", LogKind.Info);
                Operations.Enable(settings);
                return 0;
            }
            if (restoreMode)
            {
                LogBus.Write("=== 命令行一键还原 ===", LogKind.Info);
                Operations.Restore(false);
                return 0;
            }
            if (testMode)
            {
                LogBus.Write("=== 命令行代理测试 " + settings.Endpoint + " ===", LogKind.Info);
                ProxyTestResult result = ProxyTester.Test(settings.ProxyHost, settings.ProxyPort);
                LogBus.Write((result.ConnectOk ? "通过：" : "未通过：") + result.Detail, result.ConnectOk ? LogKind.Success : LogKind.Error);
                return result.ConnectOk ? 0 : 2;
            }
            if (detectMode)
            {
                DetectResult detect = Detector.Run(settings);
                LogBus.Write("=== 命令行环境检测 ===", LogKind.Info);
                LogBus.Write("ChatGPT: " + (detect.App == null ? "未找到" : detect.App.VersionText + " (" + detect.App.InstallPath + ")"), LogKind.Info);
                LogBus.Write("代理端口 " + settings.Endpoint + ": " + (detect.PortListening ? "监听中 (" + detect.PortOwnerName + ")" : "未监听"), LogKind.Info);
                LogBus.Write("系统代理: " + (detect.SystemProxyEnabled ? "已开启" : "已关闭") + "，TUN: " + (detect.TunAdapters.Count > 0 ? string.Join("、", detect.TunAdapters.ToArray()) : "未启用"), LogKind.Info);
                LogBus.Write("Codex .env: " + (detect.CodexProxyUrl ?? "待同步"), LogKind.Info);
                LogBus.Write("快捷方式: 管理快捷方式=" + ((detect.ManagedDesktopLnk ? 1 : 0) + (detect.ManagedStartMenuLnk ? 1 : 0)) + "/2，桌面接管=" + detect.DesktopTakenOver, LogKind.Info);
                LogBus.Write("运行状态: " + (detect.AppRunning ? (detect.AppRunningWithProxy ? "运行中（带代理参数）" : "运行中（未检测到代理参数）") : "未运行"), LogKind.Info);
                return 0;
            }

            if (launchMode)
            {
                string error = TryLaunch(settings);
                if (error == null) return 0;
                // 启动条件不满足时打开主界面，把原因显示清楚
                return RunManager(settings, error);
            }
            return RunManager(settings, null);
        }

        private static int RunExternalTarget(TargetDefinition target)
        {
            try
            {
                TargetProfile profile = TargetProfile.Load(target);
                Uri proxy = ProxyEndpoint.Parse(profile.ProxyAddress);
                int pid = profile.Start(proxy);
                LogBus.Write(target.Name + " " + target.LaunchSummary(pid, proxy), LogKind.Success);
                return 0;
            }
            catch (Exception ex)
            {
                LogBus.Write(target.Name + " 启动失败：" + ex.GetBaseException().Message, LogKind.Error);
                return 1;
            }
        }

        private static string TryLaunch(Settings settings)
        {
            try
            {
                if (Operations.LaunchNow(settings))
                    MessageBox.Show(Operations.RestartToApply, AppConstants.ProductName,
                        MessageBoxButton.OK, MessageBoxImage.Information);
                return null;
            }
            catch (Exception ex)
            {
                LogBus.Write("启动失败：" + ex.Message, LogKind.Error);
                return ex.Message;
            }
        }

        private static int RunManager(Settings settings, string startupWarning)
        {
            var application = new Application();
            application.ShutdownMode = ShutdownMode.OnMainWindowClose;
            application.DispatcherUnhandledException += delegate(object s, System.Windows.Threading.DispatcherUnhandledExceptionEventArgs e)
            {
                LogBus.Write("界面异常：" + e.Exception.Message, LogKind.Error);
                MessageBox.Show(e.Exception.Message, AppConstants.ProductName, MessageBoxButton.OK, MessageBoxImage.Error);
                e.Handled = true;
            };
            var controller = new MainWindowController(settings, startupWarning);
            application.Run(controller.Window);
            return 0;
        }
    }
}
