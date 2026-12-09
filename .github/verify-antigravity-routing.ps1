$ErrorActionPreference = 'Stop'
$download = 'https://storage.googleapis.com/antigravity-public/antigravity-hub/2.39.0-6460267027103744/windows-x64/Antigravity-x64.exe'
$work = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'antigravity-routing')).FullName
$installer = Join-Path $work 'Antigravity-x64.exe'

function Assert-GoogleSignature([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '\bCN=Google LLC(?:,|$)') {
        throw "Could not validate the Google LLC signature for $([IO.Path]::GetFileName($Path)): $($signature.Status)"
    }
}

curl.exe -q --fail --silent --show-error --location --retry 2 --max-time 120 --output $installer $download
if ($LASTEXITCODE -ne 0) { throw 'Google Antigravity download failed' }
Assert-GoogleSignature $installer
$setup = Start-Process -FilePath $installer -ArgumentList '/S' -PassThru
if (!$setup.WaitForExit(90000) -or $setup.ExitCode -ne 0) { throw 'Antigravity silent setup did not complete' }

$tray = (Get-Item -LiteralPath .\dist\AIProxyTray.exe).FullName
$assembly = [Reflection.Assembly]::LoadFrom($tray)
$path = $assembly.GetType('AIProxyTray.AntigravityLauncher', $true).GetMethod('FindExecutable').Invoke($null, @())
if (!$path -or !(Test-Path -LiteralPath $path)) { throw 'AI Proxy Tray did not discover the Windows installation' }
Assert-GoogleSignature $path
$actualVersion = (Get-Item -LiteralPath $path).VersionInfo.ProductVersion
if ($actualVersion -notmatch '^2\.39\.0(?:\.0)?$') { throw "Tested a different Antigravity version: $actualVersion" }
Write-Host "Version ${actualVersion}: signed app automatically detected"
Get-Process -Name Antigravity -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $path } | Stop-Process -Force

$settings = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
if ($settings.ProxyEnable -eq 1 -or $settings.AutoConfigURL) { throw 'Expected no explicit OS proxy on the test runner' }
Write-Host 'OS proxy and PAC are unset'
$ready = Join-Path $work 'port.txt'
$trace = Join-Path $work 'connect.txt'
$proxyScript = (Get-Item -LiteralPath .\.github\trace-connect.py).FullName
$proxy = Start-Process -FilePath (Get-Command python.exe).Source -ArgumentList ('"{0}" "{1}" "{2}"' -f $proxyScript, $ready, $trace) -PassThru
try {
    $deadline = (Get-Date).AddSeconds(6)
    while (!(Test-Path -LiteralPath $ready) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    $port = [int](Get-Content -LiteralPath $ready)
    $data = Join-Path $env:LOCALAPPDATA 'AIProxyTray'
    $null = New-Item -ItemType Directory -Force -Path $data
    "proxyAddress=127.0.0.1:$port" | Set-Content -LiteralPath (Join-Path $data 'antigravity.ini') -Encoding ASCII
    $launch = Start-Process -FilePath $tray -ArgumentList '--launch-antigravity' -PassThru
    if (!$launch.WaitForExit(15000) -or $launch.ExitCode -ne 0) { throw 'AI Proxy Tray could not launch Antigravity' }

    $owners = @{}
    $deadline = (Get-Date).AddSeconds(20)
    do {
        Get-NetTCPConnection -RemoteAddress 127.0.0.1 -RemotePort $port -ErrorAction SilentlyContinue |
            ForEach-Object {
                $process = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
                if ($process) { $owners[[int]$_.LocalPort] = $process.ProcessName }
            }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)

    $app = @(Get-CimInstance Win32_Process -Filter "Name = 'Antigravity.exe'" | Where-Object {
        $_.ExecutablePath -eq $path -and $_.CommandLine -match "--proxy-server=http://127\.0\.0\.1:$port(?:\s|$)"
    })
    if ($app.Count -eq 0) { throw 'No running app with the configured Chromium proxy' }
    Write-Host 'Antigravity accepted the configured Chromium proxy at startup'

    $logs = Join-Path $env:APPDATA 'Antigravity\logs'
    $main = Get-Content -LiteralPath (Join-Path $logs 'main.log') -Raw
    $hub = $main -match 'https://127\.0\.0\.1:(\d+)'
    if ($hub) { Write-Host 'Main log reported a loopback hub address' }
    $hosts = [regex]::Matches($main, 'https://([a-z0-9.-]+\.googleapis\.com)(?=[ /:\r\n]|$)') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    foreach ($networkHost in $hosts) { Write-Host "Configured backend host: $networkHost" }

    if (Test-Path -LiteralPath $trace) {
        Get-Content -LiteralPath $trace | ForEach-Object {
            $source, $networkHost = $_ -split ' ', 2
            $owner = $owners[[int]$source]
            if (!$owner) { $owner = 'process not sampled' }
            Write-Host "Observed proxy CONNECT from $owner to $networkHost"
        }
    } else { Write-Host 'No public requests traversed the proxy before sign-in' }

    foreach ($networkHost in @('generativelanguage.googleapis.com','daily-cloudcode-pa.googleapis.com','cloudcode-pa.googleapis.com','oauth2.googleapis.com')) {
        curl.exe -q -sS -I -x "http://127.0.0.1:$port" --noproxy example.invalid --connect-timeout 5 --max-time 12 -o NUL -w "$networkHost CONNECT=%{http_connect} HTTPS=%{http_code}`n" "https://$networkHost/"
    }
} finally {
    Stop-Process -Id $proxy.Id -ErrorAction SilentlyContinue
}
