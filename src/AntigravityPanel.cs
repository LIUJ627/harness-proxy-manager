using System;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace ChatGPTProxyManager
{
    internal sealed class AntigravityPanel
    {
        private readonly Window _owner;
        private readonly TextBox _executable;
        private readonly TextBox _proxyAddress;
        private readonly Button _browse;
        private readonly Button _test;
        private readonly Button _launch;
        private readonly TextBlock _status;

        public AntigravityPanel(Window owner)
        {
            _owner = owner;
            _executable = (TextBox)owner.FindName("AntigravityExecutablePath");
            _proxyAddress = (TextBox)owner.FindName("AntigravityProxyAddress");
            _browse = (Button)owner.FindName("AntigravityBrowse");
            _test = (Button)owner.FindName("AntigravityTestProxy");
            _launch = (Button)owner.FindName("AntigravityLaunch");
            _status = (TextBlock)owner.FindName("AntigravityStatus");

            AntigravitySettings settings = AntigravitySettings.Load();
            _executable.Text = string.IsNullOrWhiteSpace(settings.ExecutablePath)
                ? AntigravityLauncher.FindExecutable() : settings.ExecutablePath;
            _proxyAddress.Text = settings.ProxyAddress;
            ShowPathState();
            _browse.Click += OnBrowse;
            _test.Click += async delegate { await Run(false); };
            _launch.Click += async delegate { await Run(true); };
            ((Button)owner.FindName("AntigravityOpenLogs")).Click += OnOpenLogs;
        }

        private void OnBrowse(object sender, RoutedEventArgs e)
        {
            var picker = new OpenFileDialog
            {
                Filter = "Antigravity (Antigravity.exe)|Antigravity.exe",
                FileName = _executable.Text,
                CheckFileExists = true
            };
            if (picker.ShowDialog(_owner) == true)
            {
                _executable.Text = picker.FileName;
                ShowPathState();
            }
        }

        private void ShowPathState()
        {
            if (File.Exists(_executable.Text))
                SetStatus("程序路径已就绪。", "TextSecondary");
            else
                SetStatus("请选择 Antigravity.exe 的安装路径。", "Warning");
        }

        private void SetStatus(string text, string brush)
        {
            _status.Text = text;
            _status.SetResourceReference(TextBlock.ForegroundProperty, brush);
        }

        private async Task Run(bool launch)
        {
            SetBusy(true);
            SetStatus(launch ? "正在启动 Antigravity…" : "正在检测代理端口…", "TextSecondary");
            try
            {
                string path = _executable.Text.Trim();
                if (launch && path.Length == 0)
                {
                    path = AntigravityLauncher.FindExecutable();
                    _executable.Text = path;
                }

                Uri proxy = AntigravityLauncher.ParseProxy(_proxyAddress.Text);
                var settings = new AntigravitySettings
                {
                    ExecutablePath = path,
                    ProxyAddress = proxy.Authority
                };
                try { settings.Save(); }
                catch (Exception ex)
                {
                    LogBus.Write("保存 Antigravity 设置失败：" + ex.Message, LogKind.Warn);
                }

                if (launch)
                {
                    int pid = await Task.Run(delegate { return AntigravityLauncher.Launch(path, proxy); });
                    SetStatus("已启动 Antigravity（PID " + pid + "），代理 " + proxy.Authority, "Success");
                    LogBus.Write(_status.Text, LogKind.Success);
                }
                else
                {
                    bool listening = await Task.Run(delegate { return AntigravityLauncher.IsProxyListening(proxy); });
                    SetStatus("代理端口 " + proxy.Authority + (listening ? " 可连接。" : " 无法连接，请检查 Clash。"),
                        listening ? "Success" : "Warning");
                }
            }
            catch (Exception ex)
            {
                SetStatus(ex.Message, "Danger");
                LogBus.Write("Antigravity：" + ex.Message, LogKind.Warn);
            }
            finally
            {
                SetBusy(false);
            }
        }

        private void SetBusy(bool busy)
        {
            _executable.IsEnabled = _proxyAddress.IsEnabled = _browse.IsEnabled =
                _test.IsEnabled = _launch.IsEnabled = !busy;
        }

        private void OnOpenLogs(object sender, RoutedEventArgs e)
        {
            try
            {
                string path = AntigravityLauncher.LogDirectory;
                if (!Directory.Exists(path))
                {
                    SetStatus("Antigravity 日志目录尚未建立。", "TextSecondary");
                    return;
                }
                using (Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })) { }
            }
            catch (Exception ex)
            {
                SetStatus("打开 Antigravity 日志失败：" + ex.Message, "Danger");
            }
        }
    }
}
