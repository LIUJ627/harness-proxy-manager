$ErrorActionPreference = 'Stop'
$work = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'gemini-transparent-test')).FullName
$geminiSetup = Join-Path $work 'GeminiSetup.exe'
$ndisSetup = Join-Path $work 'WindowsPacketFilter.msi'
$package = Join-Path $work 'ProxiFyre.zip'

function Download([string]$Uri, [string]$Destination, [string]$Sha256) {
    curl.exe -q -fSsL --connect-timeout 12 --max-time 150 --retry 2 $Uri -o $Destination
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $Destination).Hash -ne $Sha256) { throw "Download or checksum failed: $Uri" }
}
function Publisher([string]$Path, [string]$SubjectPattern) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch $SubjectPattern) {
        throw "Unexpected signature: $($signature.Status) $($signature.SignerCertificate.Subject)"
    }
    Write-Host "Verified publisher for $([IO.Path]::GetFileName($Path)): $($signature.SignerCertificate.Subject)"
}
function Assert-ProxyOff {
    $settings = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    if ($settings.ProxyEnable -eq 1 -or $settings.AutoConfigURL) { throw 'Expected Windows system proxy and PAC to remain off' }
}

Assert-ProxyOff
Download 'https://dl.google.com/release2/Google%20DeepMind/jrago3sbw7xgrkpxfotop5dwxu_1.21.1/GeminiSetup-1.21.1_uncompressed.exe' `
    $geminiSetup 'a4d3252061de61d968e7ea4503b20dc37e1966ce2434b9243e05b4c92710bba9'
Publisher $geminiSetup '\bCN=Google LLC(?:,|$)'
$setup = Start-Process -FilePath $geminiSetup -ArgumentList '/S' -PassThru
if (!$setup.WaitForExit(90000) -or $setup.ExitCode -ne 0) { throw 'Gemini setup failed' }
$root = (Get-ItemProperty -LiteralPath 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Gemini').InstallLocation
$gemini = Join-Path $root 'app-1.21.1\Gemini.exe'
Publisher $gemini '\bCN=Google LLC(?:,|$)'

Download 'https://github.com/wiresock/ndisapi/releases/download/v3.6.2/Windows.Packet.Filter.3.6.2.1.x64.msi' `
    $ndisSetup '9c388c0b7f189f7fa98720bae2caecf7d64f30910838b80b438ecf8956b8502c'
Publisher $ndisSetup '\bCN=The Anti-Cloud Corporation(?:,|$)'
$msiLog = Join-Path $work 'packet-filter-setup.log'
$installer = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\msiexec.exe') `
    -ArgumentList ('/i "{0}" /qn /norestart /l*v "{1}"' -f $ndisSetup, $msiLog) -PassThru
if (!$installer.WaitForExit(90000) -or $installer.ExitCode -ne 0) {
    Get-Content -LiteralPath $msiLog -Tail 35
    throw "Windows Packet Filter MSI failed or needs a restart: $($installer.ExitCode)"
}
Write-Host "Driver version: $((Get-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\drivers\ndisrd.sys')).VersionInfo.FileVersion)"

Download 'https://github.com/wiresock/proxifyre/releases/download/v2.9.0/ProxiFyre-v2.9.0-x64.zip' `
    $package '8cec4cfc8517ea6439ccd6a15fa7b16ed6a67821feb4dbb3ab13f69eb5c86336'
Expand-Archive -LiteralPath $package -DestinationPath (Join-Path $work 'payload')
$engine = Get-ChildItem -LiteralPath (Join-Path $work 'payload') -Recurse -File -Filter ProxiFyre.exe | Select-Object -First 1
if (!$engine) { throw 'The official ZIP is missing the engine' }
Write-Host "Portable engine layout: $($engine.Directory.GetFiles().Name -join ', ')"

$ready = Join-Path $work 'socks.port'
$trace = Join-Path $work 'socks.log'
$python = (Get-Command python.exe).Source
$proxyScript = (Get-Item -LiteralPath .\.github\socks-fixture.py).FullName
$proxy = Start-Process -FilePath $python -ArgumentList ('"{0}" "{1}" "{2}"' -f $proxyScript, $ready, $trace) -PassThru
$task = 'AIProxyTray-TestGemini-' + [guid]::NewGuid().ToString('N')
try {
    $deadline = (Get-Date).AddSeconds(6)
    while (!(Test-Path -LiteralPath $ready) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 150 }
    $endpoint = '127.0.0.1:' + (Get-Content -LiteralPath $ready)
    $targetIPs = @(Resolve-DnsName -Name gemini.google.com -DnsOnly |
        Where-Object IPAddress | Select-Object -ExpandProperty IPAddress -Unique)
    Write-Host "Gemini shell addresses on this runner: $($targetIPs -join ', ')"
    $oldApp = Get-Process -Name Gemini, GeminiAppLauncher -ErrorAction SilentlyContinue
    $oldApp | Where-Object { $_.Path -and $_.Path.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase) } |
        Stop-Process -Force -ErrorAction SilentlyContinue
    $rule = @{
        logLevel = 'Info'; bypassLan = $true
        proxies = @(@{ appNames = @($gemini); socks5ProxyEndpoint = $endpoint; supportedProtocols = @('TCP','UDP') })
    }
    [IO.File]::WriteAllText((Join-Path $engine.DirectoryName 'app-config.json'), ($rule | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    $engineLog = Join-Path $engine.DirectoryName 'logs\logfile.txt'
    $launcher = Join-Path $work 'run-interactive.ps1'
    $out = Join-Path $work 'interactive.txt'
    $done = Join-Path $work 'done.txt'
    $program = @'
param($Engine, $Gemini, $EngineLog, $GeminiLog, $Result, $Done)
$ErrorActionPreference = 'Stop'
$helper = $null
$app = $null
try {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    $elevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    "ELEVATED=$elevated USER_INTERACTIVE=$([Environment]::UserInteractive)" | Set-Content -LiteralPath $Result
    $info = [Diagnostics.ProcessStartInfo]::new($Engine, '--allow-not-admin')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WorkingDirectory = Split-Path -Parent $Engine
    $helper = [Diagnostics.Process]::Start($info)
    $deadline = (Get-Date).AddSeconds(18)
    do {
        if ($helper.HasExited) { throw "Engine exited: $($helper.ExitCode)" }
        $ready = (Test-Path -LiteralPath $EngineLog) -and
            (Select-String -LiteralPath $EngineLog -Pattern 'ProxiFyre Service is running' -Quiet)
        if (!$ready) { Start-Sleep -Milliseconds 200 }
    } until ($ready -or (Get-Date) -gt $deadline)
    if (!$ready) { throw 'Engine failed to signal readiness' }

    $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $start = [Diagnostics.ProcessStartInfo]::new($Gemini)
    $start.UseShellExecute = $false
    $start.WorkingDirectory = Split-Path -Parent $Gemini
    foreach ($name in @('HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','NO_PROXY','NODE_USE_ENV_PROXY')) {
        $start.EnvironmentVariables.Remove($name)
    }
    $app = [Diagnostics.Process]::Start($start)
    $deadline = (Get-Date).AddSeconds(26)
    do {
        if ($app.HasExited -or $helper.HasExited) { throw 'Gemini or the proxy exited during launch' }
        $loaded = $false
        if (Test-Path -LiteralPath $GeminiLog) {
            $loaded = @((Get-Content -LiteralPath $GeminiLog -Tail 200 -Encoding UTF8) | Where-Object {
                $_.Length -gt $stamp.Length -and [string]::CompareOrdinal($_.Substring(1, $stamp.Length), $stamp) -ge 0 -and
                    $_ -match 'WebContents did-finish-load: https://gemini\.google\.com/app(?:[/?#\s]|$)'
            }).Count -gt 0
        }
        if (!$loaded) { Start-Sleep -Milliseconds 300 }
    } until ($loaded -or (Get-Date) -gt $deadline)
    "LOADED=$loaded" | Add-Content -LiteralPath $Result
} catch {
    $_.Exception.Message | Add-Content -LiteralPath $Result
} finally {
    if ($app -and !$app.HasExited) { $app.Kill() }
    if ($helper -and !$helper.HasExited) { $helper.Kill() }
    'complete' | Set-Content -LiteralPath $Done
}
'@
    Set-Content -LiteralPath $launcher -Value $program -Encoding UTF8
    $geminiLog = Join-Path $root 'logs\gemini.log'
    $arguments = '-NoProfile -NonInteractive -File "{0}" "{1}" "{2}" "{3}" "{4}" "{5}" "{6}"' -f `
        $launcher, $engine.FullName, $gemini, $engineLog, $geminiLog, $out, $done
    $action = New-ScheduledTaskAction -Execute (Get-Command powershell.exe).Source -Argument $arguments
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
    $null = Register-ScheduledTask -TaskName $task -Action $action -Principal $principal
    Start-ScheduledTask -TaskName $task
    $deadline = (Get-Date).AddSeconds(65)
    while (!(Test-Path -LiteralPath $done) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if (!(Test-Path -LiteralPath $done)) { throw "Limited interactive scheduled task did not complete: $((Get-ScheduledTask -TaskName $task).State) $((Get-ScheduledTaskInfo -TaskName $task).LastTaskResult)" }
    $result = Get-Content -LiteralPath $out
    $result | Write-Host
    $targets = @(Get-Content -LiteralPath $trace -ErrorAction SilentlyContinue | ForEach-Object { ($_ -split ' ')[1] })
    $matched = @($targets | Where-Object { $_ -eq 'gemini.google.com' -or $_ -in $targetIPs }).Count -gt 0
    Assert-ProxyOff
    if ($result -notcontains 'ELEVATED=False USER_INTERACTIVE=True' -or $result -notcontains 'LOADED=True' -or !$matched) {
        throw 'No proof that unelevated native Gemini loaded its main page through the SOCKS5 proxy'
    }
    Write-Host 'VERIFIED managed helper forwarded the native Gemini shell with both Windows processes unelevated and system proxy off'
} finally {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    Stop-Process -Id $proxy.Id -ErrorAction SilentlyContinue
    if ($engineLog -and (Test-Path -LiteralPath $engineLog)) { Get-Content -LiteralPath $engineLog -Tail 25 }
    if (Test-Path -LiteralPath $trace) { Get-Content -LiteralPath $trace -Tail 18 }
}
