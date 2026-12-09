$ErrorActionPreference = 'Stop'
$work = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'gemini-mihomo')).FullName
$targetHost = 'gemini.google.com'

function Get-VerifiedDownload([string]$Uri, [string]$Destination, [string]$Sha256) {
    curl.exe -q --fail --silent --show-error --location --connect-timeout 12 --max-time 120 --retry 2 $Uri -o $Destination
    if ($LASTEXITCODE -ne 0) { throw "Download failed: $Uri" }
    if ((Get-FileHash -LiteralPath $Destination).Hash -ne $Sha256) { throw "SHA256 mismatch: $Uri" }
}

function Assert-GoogleSignature([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '\bCN=Google LLC(?:,|$)') {
        throw "Unexpected Gemini signature: $($signature.Status)"
    }
}

function Assert-SystemProxyOff {
    $settings = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    if ($settings.ProxyEnable -eq 1 -or $settings.AutoConfigURL) { throw 'Windows system proxy or PAC is enabled' }
}

function Stop-Gemini {
    Get-Process -Name Gemini, GeminiAppLauncher -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase) } |
        Stop-Process -Force -ErrorAction SilentlyContinue
}

Assert-SystemProxyOff
$installer = Join-Path $work 'GeminiSetup.exe'
Get-VerifiedDownload 'https://dl.google.com/release2/Google%20DeepMind/jrago3sbw7xgrkpxfotop5dwxu_1.21.1/GeminiSetup-1.21.1_uncompressed.exe' `
    $installer 'a4d3252061de61d968e7ea4503b20dc37e1966ce2434b9243e05b4c92710bba9'
Assert-GoogleSignature $installer
$setup = Start-Process -FilePath $installer -ArgumentList '/S' -PassThru
if (!$setup.WaitForExit(90000) -or $setup.ExitCode -ne 0) { throw 'Gemini installation failed' }
$root = (Get-ItemProperty -LiteralPath 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Gemini').InstallLocation
$appExe = Join-Path $root 'app-1.21.1\Gemini.exe'
$appLog = Join-Path $root 'logs\gemini.log'
Assert-GoogleSignature $appExe
Stop-Gemini

$archive = Join-Path $work 'mihomo.zip'
Get-VerifiedDownload 'https://github.com/MetaCubeX/mihomo/releases/download/v1.19.34/mihomo-windows-amd64-v1.19.34.zip' `
    $archive 'f6b855de8722781caea62686f0301f89625fc558d48c1103ffdd98dad7f7f488'
Expand-Archive -LiteralPath $archive -DestinationPath $work
$coreExe = (Get-ChildItem -LiteralPath $work -Filter 'mihomo*.exe' -File -Recurse | Select-Object -First 1).FullName
if (!$coreExe) { throw 'Mihomo executable missing' }

$ready = Join-Path $work 'port.txt'
$trace = Join-Path $work 'connect.txt'
$proxyScript = (Get-Item -LiteralPath .\.github\trace-connect.py).FullName
$proxy = Start-Process -FilePath (Get-Command python.exe).Source -ArgumentList ('"{0}" "{1}" "{2}"' -f $proxyScript, $ready, $trace) -PassThru
$core = $null
$stdout = Join-Path $work 'mihomo.log'
$stderr = Join-Path $work 'mihomo.error.log'
try {
    $deadline = (Get-Date).AddSeconds(6)
    while (!(Test-Path -LiteralPath $ready) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    $port = [int](Get-Content -LiteralPath $ready)
    $routeAddresses = @(Resolve-DnsName -Name $targetHost -Type A -DnsOnly | Where-Object IPAddress |
        Select-Object -ExpandProperty IPAddress -Unique)
    if ($routeAddresses.Count -eq 0) { throw 'Gemini has no IPv4 DNS address' }
    $routes = ($routeAddresses | ForEach-Object { "    - $_/32" }) -join "`n"
    # Limit the runner's temporary interface routes to the Gemini web shell addresses.
    $yaml = @"
mode: rule
allow-lan: false
log-level: info
ipv6: false
find-process-mode: always
tun:
  enable: true
  stack: gvisor
  auto-route: true
  auto-detect-interface: true
  strict-route: false
  dns-mode: disabled
  route-address:
$routes
sniffer:
  enable: true
  parse-pure-ip: true
  override-destination: true
  sniff:
    TLS:
      ports: [443]
proxies:
  - name: TestProxy
    type: http
    server: 127.0.0.1
    port: $port
rules:
  - PROCESS-NAME,Gemini.exe,TestProxy
  - MATCH,DIRECT
"@
    $config = Join-Path $work 'config.yaml'
    Set-Content -LiteralPath $config -Value $yaml -Encoding ascii
    & $coreExe -d $work -f $config -t
    if ($LASTEXITCODE -ne 0) { throw 'Mihomo config validation failed' }
    $core = Start-Process -FilePath $coreExe -ArgumentList ('-d "{0}" -f "{1}"' -f $work, $config) `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
    $deadline = (Get-Date).AddSeconds(15)
    while (!(Select-String -LiteralPath $stdout -Pattern '(?i)tun.+listening' -Quiet -ErrorAction SilentlyContinue)) {
        if ($core.HasExited -or (Get-Date) -gt $deadline) { throw 'Mihomo TUN did not start' }
        Start-Sleep -Milliseconds 250
    }

    Assert-SystemProxyOff
    $since = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $start = [Diagnostics.ProcessStartInfo]::new($appExe)
    $start.UseShellExecute = $false
    $start.WorkingDirectory = Split-Path -Parent $appExe
    foreach ($variable in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY')) {
        $start.EnvironmentVariables.Remove($variable)
    }
    $app = [Diagnostics.Process]::Start($start)
    if ($app.WaitForExit(2500)) { throw "Gemini exited with $($app.ExitCode)" }
    $deadline = (Get-Date).AddSeconds(30)
    do {
        $connect = Test-Path -LiteralPath $trace
        if ($connect) { $connect = Select-String -LiteralPath $trace -Pattern ' gemini\.google\.com$' -Quiet }
        $routed = Select-String -LiteralPath $stdout -Pattern 'gemini\.google\.com:443.*match ProcessName\(Gemini\.exe\).*TestProxy' -Quiet
        $loaded = $false
        if (Test-Path -LiteralPath $appLog) {
            $loaded = @(Get-Content -LiteralPath $appLog -Tail 200 -Encoding UTF8 | Where-Object {
                $_.Length -gt $since.Length -and [string]::CompareOrdinal($_.Substring(1, $since.Length), $since) -ge 0 -and
                    $_ -match 'WebContents did-finish-load: https://gemini\.google\.com/app(?:[/?#\s]|$)'
            }).Count -gt 0
        }
        if ($connect -and $routed -and $loaded) { break }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    Assert-SystemProxyOff
    Write-Host "GEMINI_APP process_rule=$routed forwarded_connect=$connect remote_shell_loaded=$loaded system_proxy=off"
    if (!$routed -or !$connect -or !$loaded) { throw 'The Gemini shell route was not verified' }
} finally {
    Stop-Gemini
    if ($core -and !$core.HasExited) { $core.Kill(); [void]$core.WaitForExit(5000) }
    if (Test-Path -LiteralPath $stdout) { Get-Content -LiteralPath $stdout -Tail 30 }
    if ((Test-Path -LiteralPath $stderr) -and (Get-Item -LiteralPath $stderr).Length) { Get-Content -LiteralPath $stderr -Tail 12 }
    if (Test-Path -LiteralPath $trace) { Get-Content -LiteralPath $trace -Tail 15 }
    Stop-Process -Id $proxy.Id -ErrorAction SilentlyContinue
}
