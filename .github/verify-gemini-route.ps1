$ErrorActionPreference = 'Stop'
$work = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'gemini-routing')).FullName
$installer = Join-Path $work 'GeminiSetup.exe'
$url = 'https://dl.google.com/release2/Google%20DeepMind/jrago3sbw7xgrkpxfotop5dwxu_1.21.1/GeminiSetup-1.21.1_uncompressed.exe'
curl.exe -q --fail --silent --show-error --location --connect-timeout 12 --max-time 120 --retry 2 $url -o $installer
if ($LASTEXITCODE -ne 0) { throw 'Google Gemini installer download failed' }
if ((Get-FileHash -Algorithm SHA256 -LiteralPath $installer).Hash -ne 'A4D3252061DE61D968E7EA4503B20DC37E1966CE2434B9243E05B4C92710BBA9') {
    throw 'Google Gemini installer checksum changed'
}

function Assert-GoogleSignature([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '\bCN=Google LLC(?:,|$)') {
        throw "Invalid Google signature for $([IO.Path]::GetFileName($Path)): $($signature.Status)"
    }
}

Assert-GoogleSignature $installer
$setup = Start-Process -FilePath $installer -ArgumentList '/S' -PassThru
if (!$setup.WaitForExit(90000) -or $setup.ExitCode -ne 0) { throw 'Gemini silent setup failed' }
$root = (Get-ItemProperty -LiteralPath 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Gemini').InstallLocation
$exe = Join-Path $root 'app-1.21.1\Gemini.exe'
Assert-GoogleSignature $exe
$userLog = Join-Path $env:LOCALAPPDATA 'Google\Gemini\logs\gemini.log'
$installLog = Join-Path $root 'logs\gemini.log'
$log = if (Test-Path -LiteralPath (Split-Path -Parent $installLog)) { $installLog } else { $userLog }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ProxyOptions {
    [DllImport("wininet.dll", SetLastError = true)]
    public static extern bool InternetSetOption(IntPtr internet, int option, IntPtr buffer, int length);
    public static void Refresh() {
        InternetSetOption(IntPtr.Zero, 39, IntPtr.Zero, 0);
        InternetSetOption(IntPtr.Zero, 37, IntPtr.Zero, 0);
    }
}
'@

function Stop-Gemini {
    Get-Process -Name Gemini, GeminiAppLauncher -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase) } |
        Stop-Process -Force -ErrorAction SilentlyContinue
}

function Read-ProxyTrace {
    if (Test-Path -LiteralPath $trace) { Get-Content -LiteralPath $trace }
}

function Get-ShellLoad([string]$Since) {
    if (!(Test-Path -LiteralPath $log)) { return $false }
    foreach ($line in (Get-Content -LiteralPath $log -Tail 250 -Encoding UTF8)) {
        if ($line.Length -gt $Since.Length -and [string]::CompareOrdinal($line.Substring(1, $Since.Length), $Since) -ge 0 -and
            $line -match 'WebContents did-finish-load: https://gemini\.google\.com/app(?:[/?#\s]|$)') { return $true }
    }
    return $false
}

function Test-Launch([string]$Mode) {
    $previous = @(Read-ProxyTrace).Count
    $startDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $info = New-Object System.Diagnostics.ProcessStartInfo($exe)
    $info.UseShellExecute = $false
    $info.WorkingDirectory = Split-Path -Parent $exe
    $names = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')
    foreach ($variable in $names + @('NO_PROXY', 'NODE_USE_ENV_PROXY')) { $info.EnvironmentVariables.Remove($variable) }
    if ($Mode -eq 'process-environment') {
        foreach ($variable in $names) { $info.EnvironmentVariables[$variable] = "http://127.0.0.1:$port" }
        $info.EnvironmentVariables['NO_PROXY'] = 'localhost,127.0.0.1,::1'
        $info.EnvironmentVariables['NODE_USE_ENV_PROXY'] = '1'
    }
    $app = [Diagnostics.Process]::Start($info)
    try {
        if ($app.WaitForExit(2500)) { throw "Gemini $Mode launch exited with $($app.ExitCode)" }
        $deadline = (Get-Date).AddSeconds(20)
        do {
            $requests = @(Read-ProxyTrace | Select-Object -Skip $previous)
            $p = @($requests | Where-Object { $_ -match ' gemini\.google\.com$' }).Count -gt 0
            $loaded = Get-ShellLoad -Since $startDate
            if ($Mode -eq 'system-proxy' -and $p -and $loaded) { break }
            Start-Sleep -Milliseconds 500
        } while ((Get-Date) -lt $deadline)
        foreach ($entry in $requests | Sort-Object -Unique) { Write-Host "$Mode CONNECT $entry" }
        Write-Host "$Mode gemini_proxy_connect=$p remote_shell_loaded=$loaded"
        return @($p, $loaded)
    } finally {
        Stop-Gemini
        [void]$app.WaitForExit(6000)
        $app.Dispose()
    }
}

$ready = Join-Path $work 'port.txt'
$trace = Join-Path $work 'connect.txt'
$pythonScript = (Get-Item -LiteralPath .\.github\trace-connect.py).FullName
$proxy = Start-Process -FilePath (Get-Command python.exe).Source -ArgumentList ('"{0}" "{1}" "{2}"' -f $pythonScript, $ready, $trace) -PassThru
$key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Internet Settings', $true)
$fields = @('ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL')
$saved = @{}
foreach ($name in $fields) {
    if ($key.GetValueNames() -contains $name) { $saved[$name] = @($key.GetValue($name), $key.GetValueKind($name)) }
}
try {
    $deadline = (Get-Date).AddSeconds(7)
    while (!(Test-Path -LiteralPath $ready) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    $port = [int](Get-Content -LiteralPath $ready)
    curl.exe -q -fSsI -x "http://127.0.0.1:$port" --noproxy example.invalid --max-time 12 -o NUL -w 'Configured probe CONNECT=%{http_connect} HTTPS=%{http_code}\n' 'https://gemini.google.com/'
    if ($LASTEXITCODE -ne 0) { throw 'Failed to validate the local proxy before launching Gemini' }
    Stop-Gemini

    # These changes apply only to this disposable GitHub Actions runner.
    $key.SetValue('ProxyEnable', 0, [Microsoft.Win32.RegistryValueKind]::DWord)
    $key.DeleteValue('AutoConfigURL', $false)
    [ProxyOptions]::Refresh()
    $envConnect, $envLoad = Test-Launch 'process-environment'

    $key.SetValue('ProxyServer', "127.0.0.1:$port")
    $key.SetValue('ProxyOverride', '<local>')
    $key.SetValue('ProxyEnable', 1, [Microsoft.Win32.RegistryValueKind]::DWord)
    [ProxyOptions]::Refresh()
    $sysConnect, $sysLoad = Test-Launch 'system-proxy'
    if (!$sysConnect) { throw 'Gemini did not use the Windows system proxy' }
    if (!$sysLoad) { throw 'Gemini did not finish navigating to its web shell through the system proxy' }
    Write-Host "ROUTING_RESULT process_env=$envConnect process_shell=$envLoad system_proxy=$sysConnect system_shell=$sysLoad"
} finally {
    foreach ($name in $fields) {
        if ($saved.ContainsKey($name)) { $key.SetValue($name, $saved[$name][0], $saved[$name][1]) }
        else { $key.DeleteValue($name, $false) }
    }
    $key.Dispose()
    [ProxyOptions]::Refresh()
    Stop-Gemini
    Stop-Process -Id $proxy.Id -ErrorAction SilentlyContinue
}
