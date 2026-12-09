$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$exe = (Get-Item -LiteralPath .\dist\AIProxyTray.exe).FullName
$assembly = [Reflection.Assembly]::LoadFrom($exe)
$settingsType = $assembly.GetType('AIProxyTray.Settings', $true)
$controllerType = $assembly.GetType('AIProxyTray.MainWindowController', $true)
$app = [Windows.Application]::new()
$app.ShutdownMode = 'OnExplicitShutdown'
$settings = [Activator]::CreateInstance($settingsType, $true)
$controller = $controllerType.GetConstructor([type[]]@($settingsType, [string])).Invoke([object[]]@($settings, ''))
$window = $controllerType.GetProperty('Window').GetValue($controller, $null)
$dashboard = $controllerType.GetField('_dashboard', [Reflection.BindingFlags]'NonPublic, Instance').GetValue($controller)

$work = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'tray-probe-card')).FullName
$ready = Join-Path $work 'port.txt'
$trace = Join-Path $work 'connect.txt'
$proxyScript = (Get-Item -LiteralPath .\.github\trace-connect.py).FullName
$proxy = Start-Process -FilePath (Get-Command python.exe).Source -ArgumentList ('"{0}" "{1}" "{2}"' -f $proxyScript, $ready, $trace) -PassThru
try {
    $deadline = (Get-Date).AddSeconds(6)
    while (!(Test-Path -LiteralPath $ready) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    $port = [int](Get-Content -LiteralPath $ready)
    $card = $window.FindName('TargetCards').Items[1]
    if ($card.Name -ne 'Antigravity') { throw 'Wrong target card' }
    $dashboard.GetType().GetMethod('Select', [Reflection.BindingFlags]'NonPublic, Instance').Invoke($dashboard, @($card))
    $card.Endpoint = "127.0.0.1:$port"
    $button = $window.FindName('TargetProbe')
    $button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent, $button))

    $deadline = (Get-Date).AddSeconds(12)
    do {
        $window.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle)
        if ($card.Available) { break }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)

    $positive = 'HTTPS ' + [char]0x53ef + [char]0x8fbe
    if ($card.Reachable -ne $true -or $card.Probe -ne $positive -or $card.Activity -ne "daily-cloudcode-pa.googleapis.com $positive") {
        throw "Wrong card or detail text: $($card.Probe) / $($card.Activity)"
    }
    if (!(Get-Content -LiteralPath $trace | Where-Object { $_ -match ' daily-cloudcode-pa\.googleapis\.com$' })) {
        throw 'The button did not tunnel to the conversation backend'
    }
    $managerLog = Join-Path $env:LOCALAPPDATA 'AIProxyTray\manager.log'
    $result = Get-Content -LiteralPath $managerLog -Encoding UTF8 | Where-Object { $_ -match 'Antigravity daily-cloudcode-pa\.googleapis\.com HTTPS .+HTTP [2-5][0-9]{2}$' } | Select-Object -Last 1
    if (!$result) { throw 'Antigravity HTTPS status is missing from the manager log' }
    Write-Host "Validated the probe button, reachability badge, detail text, and log: $result"
} finally {
    Stop-Process -Id $proxy.Id -ErrorAction SilentlyContinue
    $window.Close()
    $app.Shutdown()
}
