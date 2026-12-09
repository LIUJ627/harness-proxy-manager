using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace AIProxyTray
{
    public sealed class TargetCard : INotifyPropertyChanged
    {
        internal readonly TargetDefinition Definition;
        private string _endpoint, _executable;
        private string _activity;
        private bool _busy, _selected;
        private bool? _running, _reachable;
        private string _probe = "未测试", _latency = "—";

        internal TargetCard(TargetDefinition definition, string endpoint, string executable)
        {
            Definition = definition;
            _endpoint = endpoint;
            _executable = executable;
            _activity = definition.UsesSystemRouting ? "启动沿用当前系统网络。代理地址用于 HTTPS 测试。" : "";
        }

        public string Name { get { return Definition.Name; } }
        public string Icon { get { return Definition.Icon; } }
        public string PathLabel { get { return Definition.PathLabel; } }
        public string ProxyLabel { get { return Definition.UsesSystemRouting ? "HTTPS 测试代理地址" : "HTTP 代理地址"; } }
        public bool HasAppLogs { get { return Definition.LogsDirectory != null; } }
        public string LaunchLabel { get { return "启动 " + Name; } }
        public string ConfigureLabel { get { return "配置 " + Name; } }
        public string Endpoint
        {
            get { return _endpoint; }
            set
            {
                if (!Set(ref _endpoint, value, "Endpoint")) return;
                SetProbe(null, "未测试", null);
            }
        }

        public string Executable
        {
            get { return _executable; }
            set { Set(ref _executable, value, "Executable"); }
        }

        public string Activity
        {
            get { return _activity; }
            internal set { Set(ref _activity, value, "Activity"); }
        }

        public bool Selected
        {
            get { return _selected; }
            internal set { Set(ref _selected, value, "Selected"); }
        }

        public bool Available { get { return !_busy; } }
        internal bool Busy
        {
            get { return _busy; }
            set { if (Set(ref _busy, value, "Busy")) Notify("Available"); }
        }

        public bool? Running
        {
            get { return _running; }
            internal set { if (Set(ref _running, value, "Running")) Notify("RunText"); }
        }

        public string RunText { get { return _running.HasValue ? (_running.Value ? "运行中" : "未运行") : "待检测"; } }
        public bool? Reachable { get { return _reachable; } }
        public string Probe { get { return _probe; } }
        public string Latency { get { return _latency; } }

        internal void SetProbe(bool? reachable, string summary, int? latency)
        {
            Set(ref _reachable, reachable, "Reachable");
            Set(ref _probe, summary, "Probe");
            Set(ref _latency, latency.HasValue ? latency.Value + " ms" : "—", "Latency");
        }

        public event PropertyChangedEventHandler PropertyChanged;

        private bool Set<T>(ref T field, T value, string name)
        {
            if (EqualityComparer<T>.Default.Equals(field, value)) return false;
            field = value;
            Notify(name);
            return true;
        }

        private void Notify(string name)
        {
            var handler = PropertyChanged;
            if (handler != null) handler(this, new PropertyChangedEventArgs(name));
        }
    }

    internal sealed class AppDashboard
    {
        private enum ProfileAction { Save, Probe, Launch }

        private sealed class StatusSnapshot
        {
            public string Endpoint;
            public bool? Listening;
            public bool? Running;
        }

        private readonly Window _window;
        private readonly Action _launchChatGpt;
        private readonly Action<string> _notify;
        private readonly FrameworkElement _chatPage, _profilePage;
        private readonly TextBlock _headerAddress, _serviceText, _systemProxy;
        private readonly Ellipse _serviceDot;
        private readonly TextBox _chatHost, _chatPort;
        private readonly DispatcherTimer _timer;
        private readonly TargetCard[] _cards;
        private TargetCard _selected;
        private bool _refreshing, _closed;

        public AppDashboard(Window window, Settings settings, Action launchChatGpt, Action<string> notify)
        {
            _window = window;
            _launchChatGpt = launchChatGpt;
            _notify = notify;
            _chatPage = Find<FrameworkElement>("ChatGptPage");
            _profilePage = Find<FrameworkElement>("TargetProfilePage");
            _headerAddress = Find<TextBlock>("DashboardEndpoint");
            _serviceText = Find<TextBlock>("ProxyServiceState");
            _serviceDot = Find<Ellipse>("ProxyServiceDot");
            _systemProxy = Find<TextBlock>("GlobalProxyState");
            _chatHost = Find<TextBox>("TxtHost");
            _chatPort = Find<TextBox>("TxtPort");
            _cards = new TargetCard[TargetApps.All.Length];
            for (int i = 0; i < _cards.Length; i++)
            {
                TargetDefinition target = TargetApps.All[i];
                TargetProfile profile = target.Launch == null ? null : TargetProfile.Load(target);
                _cards[i] = new TargetCard(target, profile == null ? settings.Endpoint : profile.ProxyAddress,
                    profile == null ? "" : profile.ExecutablePath);
                _cards[i].PropertyChanged += CardChanged;
            }

            var list = Find<ItemsControl>("TargetCards");
            list.ItemsSource = _cards;
            list.AddHandler(ButtonBase.ClickEvent, new RoutedEventHandler(OnCardAction));
            _chatHost.TextChanged += delegate { UpdateChatEndpoint(); };
            _chatPort.TextChanged += delegate { UpdateChatEndpoint(); };
            Find<Button>("BtnRefreshTargets").Click += async delegate { await Refresh(); };
            Find<Button>("TargetBrowse").Click += delegate { Browse(); };
            Find<Button>("TargetSave").Click += async delegate { await RunProfile(_selected, ProfileAction.Save); };
            Find<Button>("TargetProbe").Click += async delegate { await RunProfile(_selected, ProfileAction.Probe); };
            Find<Button>("TargetOpenLogs").Click += delegate { OpenLogs(); };

            _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            _timer.Tick += async delegate { await Refresh(); };
            Select(_cards[0]);
        }

        private T Find<T>(string name) where T : class { return (T)_window.FindName(name); }

        public void SetChatGptBusy(bool busy) { _cards[0].Busy = busy; }

        public void SetChatGptProbe(string endpoint, ProxyTestResult result)
        {
            if (_cards[0].Endpoint != endpoint) return;
            _cards[0].SetProbe(result.ConnectOk, result.ConnectOk ? "CONNECT 已通" : "CONNECT 失败", result.LatencyMs);
        }

        public void Start()
        {
            if (_timer.IsEnabled) return;
            _timer.Start();
            RefreshNow();
        }

        public void Stop()
        {
            _closed = true;
            _timer.Stop();
        }

        public void AddTrayActions(Forms.ContextMenuStrip menu)
        {
            var entries = new List<Forms.ToolStripMenuItem>();
            foreach (TargetCard card in _cards)
            {
                TargetCard target = card;
                var item = new Forms.ToolStripMenuItem();
                item.Click += delegate { _window.Dispatcher.BeginInvoke(new Action(async delegate { await Launch(target); })); };
                entries.Add(item);
                menu.Items.Add(item);
            }
            UpdateTrayLabels(entries);
            menu.Opening += delegate
            {
                UpdateTrayLabels(entries);
                _window.Dispatcher.BeginInvoke(new Action(async delegate
                {
                    await Refresh();
                    if (!menu.IsDisposed) UpdateTrayLabels(entries);
                }));
            };
        }

        private void UpdateTrayLabels(List<Forms.ToolStripMenuItem> entries)
        {
            for (int i = 0; i < _cards.Length; i++)
            {
                string action = _cards[i].Definition.UsesSystemRouting ? "打开 " : "通过代理打开 ";
                entries[i].Text = action + _cards[i].Name + "  ·  " + _cards[i].RunText;
                entries[i].Enabled = _cards[i].Available;
            }
        }

        private void Select(TargetCard card)
        {
            if (_selected != null) _selected.Selected = false;
            _selected = card;
            card.Selected = true;
            bool legacy = card.Definition.Launch == null;
            _chatPage.Visibility = legacy ? Visibility.Visible : Visibility.Collapsed;
            _profilePage.Visibility = legacy ? Visibility.Collapsed : Visibility.Visible;
            _profilePage.DataContext = legacy ? null : card;
            Find<RowDefinition>("AppDetailsRow").Height = legacy ? new GridLength(1, GridUnitType.Star) : new GridLength(232);
            Find<RowDefinition>("AppLogRow").Height = legacy ? new GridLength(132) : new GridLength(1, GridUnitType.Star);
            UpdateHeader(null);
            if (_timer != null && _timer.IsEnabled) RefreshNow();
        }

        private void CardChanged(object sender, PropertyChangedEventArgs args)
        {
            if (args.PropertyName == "Endpoint" && ReferenceEquals(sender, _selected)) UpdateHeader(null);
        }

        private void UpdateChatEndpoint()
        {
            string host = _chatHost.Text.Trim();
            _cards[0].Endpoint = (host.Length == 0 ? "127.0.0.1" : host) + ":" + _chatPort.Text.Trim();
        }

        private async void OnCardAction(object sender, RoutedEventArgs args)
        {
            var button = args.OriginalSource as Button;
            var card = button == null ? null : button.DataContext as TargetCard;
            if (card == null) return;
            if ((string)button.Tag == "Configure") Select(card);
            else if ((string)button.Tag == "Launch") await Launch(card);
        }

        private async Task Launch(TargetCard card)
        {
            if (card.Busy) return;
            if (card.Definition.Launch == null) _launchChatGpt();
            else await RunProfile(card, ProfileAction.Launch);
        }

        private async Task RunProfile(TargetCard card, ProfileAction action)
        {
            if (card == null || card.Busy) return;
            card.Busy = true;
            card.Activity = action == ProfileAction.Launch ? "正在启动…" :
                (action == ProfileAction.Probe ? "正在通过代理访问 " + card.Definition.ProbeUrl.Host + "…" : "正在保存…");
            try
            {
                Uri proxy = action == ProfileAction.Launch && card.Definition.UsesSystemRouting
                    ? null : ProxyEndpoint.Parse(card.Endpoint);
                var profile = new TargetProfile(card.Definition)
                {
                    ExecutablePath = (card.Executable ?? "").Trim(),
                    ProxyAddress = proxy == null ? card.Endpoint : proxy.Authority
                };
                try
                {
                    await Task.Run(delegate { profile.Save(); });
                    card.Endpoint = profile.ProxyAddress;
                }
                catch (Exception ex)
                {
                    if (action == ProfileAction.Save) throw;
                    LogBus.Write(card.Name + " 配置保存失败：" + ex.GetBaseException().Message, LogKind.Warn);
                }
                if (action == ProfileAction.Launch)
                {
                    int pid = await Task.Run(delegate { return profile.Start(proxy); });
                    card.Running = true;
                    card.Activity = card.Definition.LaunchSummary(pid, proxy);
                    LogBus.Write(card.Name + " " + card.Activity, LogKind.Success);
                }
                else if (action == ProfileAction.Probe)
                {
                    HttpsProbeResult result = await Task.Run(delegate { return HttpsProxyProbe.Test(proxy, card.Definition.ProbeUrl); });
                    card.SetProbe(result.Reached, result.Reached ? "HTTPS 可达" : "HTTPS 失败", result.LatencyMs);
                    string activity = result.Reached ? card.Definition.ProbeUrl.Host + " HTTPS 可达" : result.Detail;
                    if (card.Definition.UsesSystemRouting) activity += "\nGemini 启动使用 Windows 当前网络。";
                    card.Activity = activity;
                    LogBus.Write(card.Name + " " + result.Detail, result.Reached ? LogKind.Success : LogKind.Warn);
                }
                else card.Activity = "配置已保存。";
            }
            catch (Exception ex)
            {
                card.Activity = ex.GetBaseException().Message;
                LogBus.Write(card.Name + "：" + card.Activity, LogKind.Warn);
                if (action == ProfileAction.Launch && !_window.IsVisible) _notify(card.Name + "：" + card.Activity);
            }
            finally
            {
                card.Busy = false;
                RefreshNow();
            }
        }

        private void Browse()
        {
            var picker = new OpenFileDialog
            {
                Filter = _selected.Definition.BrowseFilter,
                FileName = _selected.Executable,
                CheckFileExists = true
            };
            if (picker.ShowDialog(_window) == true) _selected.Executable = picker.FileName;
        }

        private void OpenLogs()
        {
            string path = _selected.Definition.LogsDirectory();
            if (!Directory.Exists(path))
            {
                _selected.Activity = "应用日志目录尚未建立。";
                return;
            }
            try { using (Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })) { } }
            catch (Exception ex) { _selected.Activity = ex.Message; }
        }

        private async void RefreshNow() { await Refresh(); }

        private async Task Refresh()
        {
            if (_refreshing || _closed) return;
            _refreshing = true;
            try
            {
                var snapshot = new StatusSnapshot[_cards.Length];
                for (int i = 0; i < snapshot.Length; i++)
                    snapshot[i] = new StatusSnapshot { Endpoint = _cards[i].Endpoint };
                string system = await Task.Run(delegate
                {
                    var ports = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
                    for (int i = 0; i < snapshot.Length; i++)
                    {
                        snapshot[i].Running = _cards[i].Definition.IsRunning();
                        Uri proxy;
                        try { proxy = ProxyEndpoint.Parse(snapshot[i].Endpoint); }
                        catch (ArgumentException) { continue; }
                        bool listening;
                        if (!ports.TryGetValue(proxy.Authority, out listening))
                            ports[proxy.Authority] = listening = NetUtil.IsListening(proxy.DnsSafeHost, proxy.Port, 500);
                        snapshot[i].Listening = listening;
                    }
                    return SystemProxyHelper.ModeLabel();
                });
                if (_closed) return;
                _systemProxy.Text = system;
                for (int i = 0; i < snapshot.Length; i++)
                {
                    if (!_cards[i].Busy) _cards[i].Running = snapshot[i].Running;
                    if (ReferenceEquals(_cards[i], _selected) && _selected.Endpoint == snapshot[i].Endpoint)
                        UpdateHeader(snapshot[i].Listening);
                }
            }
            catch (Exception ex) { LogBus.Write("刷新应用状态失败：" + ex.GetBaseException().Message, LogKind.Warn); }
            finally { _refreshing = false; }
        }

        private void UpdateHeader(bool? listening)
        {
            _headerAddress.Text = _selected.Name + "  ·  " + _selected.Endpoint;
            string service = _selected.Definition.UsesSystemRouting ? "探测端口" : "代理服务";
            _serviceText.Text = service + (listening.HasValue ? (listening.Value ? " 开" : " 关") : " 待检测");
            _serviceDot.HorizontalAlignment = listening == true ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            _serviceDot.SetResourceReference(Shape.FillProperty, listening == true ? "Success" : listening == false ? "Warning" : "Neutral");
        }
    }
}
