#requires -Version 5.1
#requires -RunAsAdministrator
param(
    [ValidateRange(1, 65535)][int]$Port = 7890,
    [string]$DriverMsi,
    [string]$EngineZip
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'Use 64-bit Windows PowerShell on Windows x64.'
}
$destination = Join-Path $env:ProgramFiles 'AIProxyTray Gemini Forwarder'
$firewallGroup = 'AI Proxy Tray Gemini Forwarder'
$utf8 = [Text.UTF8Encoding]::new($false)

function Get-VerifiedFile($source, $uri, $path, $hash, $publisher) {
    if ($source) { Copy-Item -LiteralPath $source -Destination $path }
    else {
        Invoke-WebRequest -UseBasicParsing -Uri $uri -Proxy "http://127.0.0.1:$Port" -TimeoutSec 90 -OutFile $path
    }
    if ($hash -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $hash) { throw "SHA256 mismatch for $uri" }
    if ($publisher) {
        $signature = Get-AuthenticodeSignature -LiteralPath $path
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch $publisher) {
            throw "Signature check failed for $uri ($($signature.Status))."
        }
    }
}

function Install-Prerequisite($path, $arguments) {
    $installer = Start-Process -FilePath $path -ArgumentList $arguments -PassThru -Wait
    if ($installer.ExitCode -in @(1641, 3010)) { throw 'Windows needs to restart to finish preparing the driver. Restart and run this script again.' }
    if ($installer.ExitCode -ne 0) { throw "Installation returned code $($installer.ExitCode)." }
}

function Write-RoutingProfile($directory) {
    $profile = @{
        logLevel = 'Info'; bypassLan = $true
        proxies = @(@{
            appNames = @('Gemini.exe')
            socks5ProxyEndpoint = "127.0.0.1:$Port"
            supportedProtocols = @('TCP', 'UDP')
        })
    }
    [IO.File]::WriteAllText((Join-Path $directory 'app-config.json'), ($profile | ConvertTo-Json -Depth 5), $utf8)
    [IO.File]::WriteAllText((Join-Path $directory 'proxy-port.txt'), [string]$Port, $utf8)
}

$gate = [Threading.Mutex]::new($false, 'Global\AIProxyTray.GeminiForwarderSetup')
$locked = $false
$stage = $null
$installedHere = $false
$installedRules = @()
try {
    try { $locked = $gate.WaitOne(3000) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'Another Gemini forwarder setup is running.' }
    if (Get-Process -Name Gemini, ProxiFyre -ErrorAction SilentlyContinue) {
        throw 'Exit Gemini and any active ProxiFyre instance before preparing the forwarder.'
    }
    if (Test-Path -LiteralPath $destination) {
        $existing = Get-Item -LiteralPath $destination -Force
        $owner = (Get-Acl -LiteralPath $destination).GetOwner([Security.Principal.SecurityIdentifier]).Value
        if (($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $owner -notin @('S-1-5-32-544', 'S-1-5-18') -or
            !(Test-Path -LiteralPath (Join-Path $destination 'proxy-port.txt'))) { throw "Unrecognized existing folder: $destination" }
        foreach ($name in @('app-config.json','proxy-port.txt')) {
            if ((Get-Item -LiteralPath (Join-Path $destination $name) -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Unexpected reparse point in forwarder configuration: $name"
            }
        }
        Write-RoutingProfile $destination
        Write-Host "Gemini forwarder configured for 127.0.0.1:$Port."
        return
    }

    # Stage executable files and privileged installer inputs under an administrator-owned ACL.
    $admins = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($admins)
    foreach ($entry in @(@('S-1-5-18','FullControl'), @('S-1-5-32-544','FullControl'), @('S-1-5-32-545','ReadAndExecute'), @('S-1-3-4','ReadPermissions'))) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($entry[0]),
            [Security.AccessControl.FileSystemRights]$entry[1], 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    $stage = Join-Path $env:ProgramFiles ('AIProxyTray-Gemini-Setup-' + [guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($stage, $acl)
    $payload = Join-Path $stage 'forwarder'
    $zip = Join-Path $stage 'ProxiFyre.zip'
    Get-VerifiedFile $EngineZip 'https://github.com/wiresock/proxifyre/releases/download/v2.9.0/ProxiFyre-v2.9.0-x64.zip' `
        $zip '8cec4cfc8517ea6439ccd6a15fa7b16ed6a67821feb4dbb3ab13f69eb5c86336' $null
    Expand-Archive -LiteralPath $zip -DestinationPath $payload
    $engine = Get-ChildItem -LiteralPath $payload -Recurse -File -Filter ProxiFyre.exe | Select-Object -First 1
    if (!$engine) { throw 'ProxiFyre.exe is missing from the verified archive.' }

    $driver = Get-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\drivers\ndisrd.sys') -ErrorAction SilentlyContinue
    $driverReady = $driver -and $driver.VersionInfo.FileMajorPart -eq 3 -and
        ($driver.VersionInfo.FileMinorPart -gt 6 -or ($driver.VersionInfo.FileMinorPart -eq 6 -and $driver.VersionInfo.FileBuildPart -ge 1)) -and
        (Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\NDISRD')
    if (!$driverReady) {
        $msi = Join-Path $stage 'WindowsPacketFilter.msi'
        Get-VerifiedFile $DriverMsi 'https://github.com/wiresock/ndisapi/releases/download/v3.6.2/Windows.Packet.Filter.3.6.2.1.x64.msi' `
            $msi '9c388c0b7f189f7fa98720bae2caecf7d64f30910838b80b438ecf8956b8502c' '\bCN=The Anti-Cloud Corporation(?:,|$)'
    }

    $minimumRuntime = [version]'14.44.35211.0'
    $needsRuntime = @('msvcp140.dll','msvcp140_atomic_wait.dll','vcruntime140.dll','vcruntime140_1.dll') | Where-Object {
        $file = Get-Item -LiteralPath (Join-Path ([Environment]::SystemDirectory) $_) -ErrorAction SilentlyContinue
        !$file -or [version](('{0}.{1}.{2}.{3}' -f $file.VersionInfo.FileMajorPart, $file.VersionInfo.FileMinorPart,
            $file.VersionInfo.FileBuildPart, $file.VersionInfo.FilePrivatePart)) -lt $minimumRuntime
    }
    if ($needsRuntime) {
        $runtime = Join-Path $stage 'vc_redist.x64.exe'
        Get-VerifiedFile $null 'https://aka.ms/vc14/vc_redist.x64.exe' $runtime $null '\bCN=Microsoft Corporation(?:,|$)'
        Install-Prerequisite $runtime '/install /quiet /norestart'
    }
    if (!$driverReady) {
        Install-Prerequisite (Join-Path ([Environment]::SystemDirectory) 'msiexec.exe') ('/i "{0}" /passive /norestart' -f $msi)
    }

    $engineDir = $engine.DirectoryName
    Set-Acl -LiteralPath $engineDir -AclObject $acl
    @'
<?xml version="1.0" encoding="utf-8"?>
<nlog xmlns="http://www.nlog-project.org/schemas/NLog.xsd" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <targets>
    <target name="file" xsi:type="File" fileName="${specialfolder:folder=LocalApplicationData}/AIProxyTray/GeminiProxyLogs/forwarder-${processid}.log" />
  </targets>
  <rules><logger name="*" minlevel="Info" writeTo="file" /></rules>
</nlog>
'@ | Set-Content -LiteralPath (Join-Path $engineDir 'NLog.config') -Encoding UTF8
    [IO.Directory]::Move($engineDir, $destination)
    $installedHere = $true
    foreach ($protocol in @('TCP', 'UDP')) {
        $ruleName = "AIProxyTray-Gemini-Forwarder-$protocol"
        $null = New-NetFirewallRule -Name $ruleName -DisplayName "$firewallGroup ($protocol)" -Group $firewallGroup `
            -Program (Join-Path $destination 'ProxiFyre.exe') -Direction Inbound -Protocol $protocol `
            -Action Allow -Profile Any -EdgeTraversalPolicy Block
        $installedRules += $ruleName
    }
    Write-RoutingProfile $destination
    Write-Host "Gemini forwarder ready on 127.0.0.1:$Port. Start AI Proxy Tray as a normal user."
} catch {
    foreach ($ruleName in $installedRules) { Remove-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue }
    if ($installedHere) { Remove-Item -LiteralPath $destination -Recurse -Force -ErrorAction SilentlyContinue }
    throw
} finally {
    if ($stage -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    if ($locked) { $gate.ReleaseMutex() }
    $gate.Dispose()
}
