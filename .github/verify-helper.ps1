$ErrorActionPreference = 'Stop'
$work = (New-Item -ItemType Directory -Path (Join-Path $env:ProgramData ('AIProxyTray-RouteTest-' + [guid]::NewGuid().ToString('N')))).FullName
$testFiles = (New-Item -ItemType Directory -Path (Join-Path $work 'test-user')).FullName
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

Download 'https://github.com/wiresock/ndisapi/releases/download/v3.6.2/Windows.Packet.Filter.3.6.2.1.x64.msi' `
    $ndisSetup '9c388c0b7f189f7fa98720bae2caecf7d64f30910838b80b438ecf8956b8502c'
Publisher $ndisSetup '\bCN=The Anti-Cloud Corporation(?:,|$)'
Download 'https://github.com/wiresock/proxifyre/releases/download/v2.9.0/ProxiFyre-v2.9.0-x64.zip' `
    $package '8cec4cfc8517ea6439ccd6a15fa7b16ed6a67821feb4dbb3ab13f69eb5c86336'
Expand-Archive -LiteralPath $package -DestinationPath (Join-Path $testFiles 'payload')
$engine = Get-ChildItem -LiteralPath $testFiles -Recurse -File -Filter ProxiFyre.exe | Select-Object -First 1
if (!$engine) { throw 'The official ZIP is missing the engine' }
Write-Host "Portable engine layout: $($engine.Directory.GetFiles().Name -join ', ')"

$archive = Join-Path $work 'mihomo.zip'
Download 'https://github.com/MetaCubeX/mihomo/releases/download/v1.19.34/mihomo-windows-amd64-v1.19.34.zip' `
    $archive 'f6b855de8722781caea62686f0301f89625fc558d48c1103ffdd98dad7f7f488'
Expand-Archive -LiteralPath $archive -DestinationPath (Join-Path $work 'mihomo')
$core = Get-ChildItem -LiteralPath (Join-Path $work 'mihomo') -Recurse -File -Filter 'mihomo*.exe' | Select-Object -First 1

$msiLog = Join-Path $work 'packet-filter-setup.log'
$installer = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\msiexec.exe') `
    -ArgumentList ('/i "{0}" /qn /norestart /l*v "{1}"' -f $ndisSetup, $msiLog) -PassThru
if (!$installer.WaitForExit(90000) -or $installer.ExitCode -ne 0) {
    Get-Content -LiteralPath $msiLog -Tail 35
    throw "Windows Packet Filter MSI failed or needs a restart: $($installer.ExitCode)"
}
Write-Host "Driver version: $((Get-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\drivers\ndisrd.sys')).VersionInfo.FileVersion)"
$limit = (Get-Date).AddSeconds(45)
do {
    $status = curl.exe -q -sI --noproxy '*' --connect-timeout 3 --max-time 6 -o NUL -w '%{http_code}' 'https://gemini.google.com/'
    if ($status -ne '000' -and $LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 1
} while ((Get-Date) -lt $limit)
if (!$status -or $status -eq '000') {
    Get-NetAdapter | Select-Object Name, Status, InterfaceDescription
    throw 'The runner did not regain ordinary DNS and HTTPS access after the driver install'
}
Write-Host "Baseline HTTPS after driver installation: $status"

$coreConfig = Join-Path $work 'config.yaml'
@'
mixed-port: 7890
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: info
ipv6: true
sniffer:
  enable: true
  parse-pure-ip: true
  override-destination: true
  sniff:
    TLS:
      ports: [443]
    QUIC:
      ports: [443]
rules:
  - MATCH,DIRECT
'@ | Set-Content -LiteralPath $coreConfig -Encoding ascii
$trace = Join-Path $work 'mihomo.log'
$coreError = Join-Path $work 'mihomo-error.log'
$proxy = Start-Process -FilePath $core.FullName -ArgumentList ('-d "{0}" -f "{1}"' -f $work, $coreConfig) `
    -RedirectStandardOutput $trace -RedirectStandardError $coreError -PassThru
$accountName = 'aptr' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$ruleGroup = 'AI Proxy Tray Windows Test ' + $accountName
$user = $null
$identity = $null
$launched = $null
try {
    $deadline = (Get-Date).AddSeconds(6)
    do {
        $listen = @(Get-NetTCPConnection -OwningProcess $proxy.Id -LocalPort 7890 -State Listen -ErrorAction SilentlyContinue).Count -gt 0
        if (!$listen) { Start-Sleep -Milliseconds 150 }
    } until ($listen -or $proxy.HasExited -or (Get-Date) -gt $deadline)
    if (!$listen) { throw 'Mihomo mixed port did not open' }
    $endpoint = '127.0.0.1:7890'
    $targetIPs = @(Resolve-DnsName -Name gemini.google.com -DnsOnly |
        Where-Object IPAddress | Select-Object -ExpandProperty IPAddress -Unique)
    Write-Host "Gemini shell IPv4/IPv6 addresses resolved on runner: $($targetIPs -join ', ')"
    $password = ConvertTo-SecureString ('Z1!' + [guid]::NewGuid().ToString('N')) -AsPlainText -Force
    $user = New-LocalUser -Name $accountName -Password $password
    Add-LocalGroupMember -SID ([Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')) -Member $user
    $identity = [System.Management.Automation.PSCredential]::new(($env:COMPUTERNAME + '\' + $user.Name), $password)
    & (Join-Path $env:SystemRoot 'System32\icacls.exe') $testFiles /grant ('*' + $user.SID.Value + ':(OI)(CI)M') | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant the disposable test user access to its fixture directory' }

    foreach ($protocol in @('TCP','UDP')) {
        # Reproduce the official installer program-specific inbound filter in this disposable runner.
        $null = New-NetFirewallRule -DisplayName "$ruleGroup $protocol" -Group $ruleGroup -Program $engine.FullName `
            -Direction Inbound -Protocol $protocol -Action Allow -Profile Any -EdgeTraversalPolicy Block
    }
    $engineLog = Join-Path $engine.DirectoryName 'logs\logfile.txt'
    $launcher = Join-Path $testFiles 'run-interactive.ps1'
    $out = Join-Path $testFiles 'interactive.txt'
    $done = Join-Path $testFiles 'done.txt'
    $program = @'
param($Engine, $GeminiInstaller, $EngineLog, $Endpoint, $Result, $Done)
$ErrorActionPreference = 'Stop'
$helper = $null
$app = $null
try {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    $elevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    "ELEVATED=$elevated USER_INTERACTIVE=$([Environment]::UserInteractive)" | Set-Content -LiteralPath $Result
    if ($elevated -or ![Environment]::UserInteractive) { throw 'The fixture must run as an unelevated interactive user' }
    $settings = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    if ($settings.ProxyEnable -eq 1 -or $settings.AutoConfigURL) { throw 'Unexpected Windows proxy in the test user profile' }
    $setup = Start-Process -FilePath $GeminiInstaller -ArgumentList '/S' -PassThru
    if (!$setup.WaitForExit(45000) -or $setup.ExitCode -ne 0) { throw 'Per-user Gemini setup failed' }
    $root = (Get-ItemProperty -LiteralPath 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Gemini').InstallLocation
    $Gemini = Join-Path $root 'app-1.21.1\Gemini.exe'
    $GeminiLog = Join-Path $root 'logs\gemini.log'
    if ((Get-AuthenticodeSignature -LiteralPath $Gemini).Status -ne 'Valid') { throw 'Signed Gemini app missing' }
    Get-Process -Name Gemini, GeminiAppLauncher -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase) } |
        Stop-Process -Force -ErrorAction SilentlyContinue
    $rule = @{
        logLevel = 'Debug'; bypassLan = $true
        proxies = @(@{ appNames = @((Join-Path (Split-Path -Parent $Gemini) '**\Gemini.exe'))
            socks5ProxyEndpoint = $Endpoint; supportedProtocols = @('TCP','UDP') })
    }
    [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $Engine) 'app-config.json'), ($rule | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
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
    if (Test-Path -LiteralPath $GeminiLog) {
        Get-Content -LiteralPath $GeminiLog -Tail 160 | Where-Object { $_ -match 'did-fail-load|did-finish-load|Loading Gemini shell' } |
            Select-Object -Last 8 | Add-Content -LiteralPath $Result
    }
} catch {
    $_.Exception.Message | Add-Content -LiteralPath $Result
} finally {
    if ($app -and !$app.HasExited) { $app.Kill() }
    if ($helper -and !$helper.HasExited) { $helper.Kill() }
    'complete' | Set-Content -LiteralPath $Done
}
'@
    Set-Content -LiteralPath $launcher -Value $program -Encoding UTF8
    $arguments = '-NoProfile -NonInteractive -File "{0}" "{1}" "{2}" "{3}" "{4}" "{5}" "{6}"' -f `
        $launcher, $engine.FullName, $geminiSetup, $engineLog, $endpoint, $out, $done
    $launched = Start-Process -FilePath (Get-Command powershell.exe).Source -ArgumentList $arguments `
        -Credential $identity -LoadUserProfile -WorkingDirectory $testFiles -PassThru
    $deadline = (Get-Date).AddSeconds(95)
    while (!(Test-Path -LiteralPath $done) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if (!(Test-Path -LiteralPath $done)) { throw "Unelevated runner did not complete: $($launched.HasExited)" }
    $result = Get-Content -LiteralPath $out
    $result | Write-Host
    $addresses = @('gemini.google.com') + $targetIPs
    $matched = $false
    foreach ($addr in $addresses) {
        $matched = $matched -or (Select-String -LiteralPath $trace -SimpleMatch -Pattern ("$addr" + ':443') -Quiet)
    }
    Assert-ProxyOff
    if ($result -notcontains 'ELEVATED=False USER_INTERACTIVE=True' -or $result -notcontains 'LOADED=True' -or !$matched) {
        throw 'No proof that unelevated native Gemini loaded its main page through the SOCKS5 proxy'
    }
    Write-Host 'VERIFIED managed helper forwarded the native Gemini shell with both Windows processes unelevated and system proxy off'
} finally {
    if ($launched -and !$launched.HasExited) { $launched.Kill() }
    if ($proxy -and !$proxy.HasExited) { $proxy.Kill() }
    if ($engineLog -and (Test-Path -LiteralPath $engineLog)) { Get-Content -LiteralPath $engineLog -Tail 25 }
    if (Test-Path -LiteralPath $trace) { Get-Content -LiteralPath $trace -Tail 18 }
    if (Test-Path -LiteralPath $coreError) { Get-Content -LiteralPath $coreError -Tail 12 }
    Remove-NetFirewallRule -Group $ruleGroup -ErrorAction SilentlyContinue
    if ($user) { Remove-LocalUser -SID $user.SID -ErrorAction SilentlyContinue }
}
