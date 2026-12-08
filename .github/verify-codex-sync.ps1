$ErrorActionPreference = 'Stop'

function Assert-Check([bool]$condition, [string]$message) {
    if (!$condition) { throw $message }
}

$managerExe = (Get-Item .\dist\ChatGPTProxyManager.exe).FullName
$assembly = [Reflection.Assembly]::LoadFrom($managerExe)
$syncType = $assembly.GetType('ChatGPTProxyManager.CodexProxyConfig', $true)
$settingsType = $assembly.GetType('ChatGPTProxyManager.Settings', $true)
$launchMethod = $assembly.GetType('ChatGPTProxyManager.Operations', $true).GetMethod('LaunchNow')
$syncMethod = $syncType.GetMethod('Sync')
$restoreMethod = $syncType.GetMethod('Restore')
$utf8 = New-Object Text.UTF8Encoding($false)
$fixtureRoot = Join-Path $env:RUNNER_TEMP ('codex sync ' + [guid]::NewGuid().ToString('N'))
$fixtureRoot += ' ' + [char]0x6d4b + [char]0x8bd5
$null = New-Item -ItemType Directory -Path $fixtureRoot
$originalCodexHome = $env:CODEX_HOME
$originalCapturePath = $env:HPM_CODEX_FIXTURE_CAPTURE
$env:CODEX_HOME = $fixtureRoot
$env:HPM_CODEX_FIXTURE_CAPTURE = Join-Path $fixtureRoot 'capture.txt'
$envFile = Join-Path $fixtureRoot '.env'
$localAppData = [Environment]::GetFolderPath('LocalApplicationData')
$appDirectory = Join-Path $localAppData 'Programs\ChatGPT'
$chatGptExe = Join-Path $appDirectory 'ChatGPT.exe'
$settingsDirectory = Join-Path $localAppData 'ChatGPTProxyManager'
$settingsFile = Join-Path $settingsDirectory 'settings.ini'
$proxyKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$proxyValues = @('ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL', 'AutoDetect')
$proxyVariables = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY')
$beforeProxy = Get-ItemProperty -LiteralPath $proxyKey
$beforeUser = @{}
$beforeProcess = @{}
foreach ($key in $proxyVariables) {
    $beforeUser[$key] = [Environment]::GetEnvironmentVariable($key, 'User')
    $beforeProcess[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
}

function Assert-ProxyState {
    $actualProxy = Get-ItemProperty -LiteralPath $proxyKey
    foreach ($key in $proxyValues) {
        Assert-Check ($actualProxy.$key -ceq $beforeProxy.$key) "System proxy changed: $key"
    }
    foreach ($key in $proxyVariables) {
        Assert-Check ([Environment]::GetEnvironmentVariable($key, 'User') -ceq $beforeUser[$key]) "User environment changed: $key"
        Assert-Check ([Environment]::GetEnvironmentVariable($key, 'Process') -ceq $beforeProcess[$key]) "Caller environment changed: $key"
    }
}

function Invoke-Manager([string]$argument) {
    $manager = Start-Process -FilePath $managerExe -ArgumentList $argument -PassThru
    try {
        if (!$manager.WaitForExit(35000)) {
            $manager.Kill()
            throw "$argument did not finish in time"
        }
        Assert-Check ($manager.ExitCode -eq 0) "$argument returned $($manager.ExitCode)"
    } finally { $manager.Dispose() }
}

function Write-Settings([int]$port) {
    [IO.File]::WriteAllLines($settingsFile, [string[]]@(
        'proxyHost=127.0.0.1', "proxyPort=$port", 'optAutoLaunch=1',
        'optTakeOverShortcut=0', 'optSetEnvVars=1', 'optSystemProxyFrame=1'
    ), $utf8)
}

function Verify-FixtureLaunch([int]$port) {
    $capture = Get-Content -LiteralPath $env:HPM_CODEX_FIXTURE_CAPTURE -Encoding utf8
    Assert-Check ($capture -contains "--proxy-server=http://127.0.0.1:$port") 'Wrong Chromium launch proxy'
    Assert-Check ($capture -contains "child-HTTPS_PROXY=http://127.0.0.1:$port") 'Wrong child process proxy'
    foreach ($key in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')) {
        Assert-Check ($capture -contains "$key=http://127.0.0.1:$port") "Codex $key was not written before activation"
    }
    $childPid = ($capture | Where-Object { $_ -like 'fixture-pid=*' } | Select-Object -First 1).Substring(12)
    return [int]$childPid
}

function Stop-Fixture {
    Get-Process -Name ChatGPT -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $chatGptExe } | ForEach-Object {
            $_.Kill()
            [void]$_.WaitForExit(5000)
        }
}

$existing = "EXISTING=$([char]0x4fdd)$([char]0x7559)`nNO_PROXY=intranet.test`nHTTPS_PROXY=http://127.0.0.1:7777"
$listeners = @()
$settingsBackup = if (Test-Path -LiteralPath $settingsFile) { [IO.File]::ReadAllBytes($settingsFile) }
$createdFixture = $false
try {
    Assert-Check (!(Test-Path -LiteralPath $chatGptExe)) 'The runner already has the fixture executable path'
    Assert-Check (!(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue)) 'ChatGPT is already running on the runner'
    $null = New-Item -ItemType Directory -Path $appDirectory, $settingsDirectory -Force
    Add-Type -OutputAssembly $chatGptExe -OutputType WindowsApplication -ReferencedAssemblies 'System.Windows.Forms.dll', 'System.Drawing.dll' -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows.Forms;

public class ChatGptLaunchFixture {
    [STAThread]
    public static void Main(string[] args) {
        var lines = new List<string>(args);
        using (var process = Process.GetCurrentProcess()) {
            lines.Add("fixture-pid=" + process.Id);
        }
        lines.Add("child-HTTPS_PROXY=" + Environment.GetEnvironmentVariable("HTTPS_PROXY"));
        lines.AddRange(File.ReadAllLines(Path.Combine(Environment.GetEnvironmentVariable("CODEX_HOME"), ".env")));
        File.WriteAllLines(Environment.GetEnvironmentVariable("HPM_CODEX_FIXTURE_CAPTURE"), lines, Encoding.UTF8);
        using (var window = new Form { Text = "ChatGPT launch fixture", Width = 400, Height = 300 }) {
            Application.Run(window);
        }
    }
}
'@
    $createdFixture = $true

    foreach ($index in @(0, 1)) {
        $listener = New-Object -TypeName Net.Sockets.TcpListener -ArgumentList @([Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $listeners += $listener
    }
    $firstPort = $listeners[0].LocalEndpoint.Port
    $secondPort = $listeners[1].LocalEndpoint.Port
    $firstUri = [uri]"http://127.0.0.1:$firstPort"
    $secondUri = [uri]"http://127.0.0.1:$secondPort"

    Assert-Check (!$restoreMethod.Invoke($null, $null)) 'Restore created a missing .env'
    Write-Settings $firstPort
    Invoke-Manager '--launch'
    $firstPid = Verify-FixtureLaunch $firstPort
    Assert-ProxyState
    Stop-Fixture
    Invoke-Manager '--restore'
    Assert-Check ([IO.File]::ReadAllText($envFile) -eq '') 'Restore left a managed proxy entry'
    Write-Host 'PASS shortcut launch created a missing .env before ChatGPT started'

    [IO.File]::WriteAllText($envFile, $existing, $utf8)
    Invoke-Manager '--enable'
    $firstPid = Verify-FixtureLaunch $firstPort
    $firstContents = [IO.File]::ReadAllText($envFile)
    Assert-Check ($firstContents.StartsWith($existing, [StringComparison]::Ordinal)) 'A user dotenv entry was rewritten'
    Assert-Check (!$syncMethod.Invoke($null, [object[]]@($firstUri))) 'Same endpoint rewrote .env'
    Assert-ProxyState
    Write-Host 'PASS one-click enable ignored legacy global proxy settings and preserved user entries'

    Write-Settings $secondPort
    $settings = $settingsType.GetMethod('Load').Invoke($null, $null)
    Assert-Check ($launchMethod.Invoke($null, [object[]]@($settings))) 'Running instance did not request a restart'
    Assert-Check ($null -ne (Get-Process -Id $firstPid -ErrorAction SilentlyContinue)) 'Changing ports stopped an active session'
    Assert-Check (!$syncMethod.Invoke($null, [object[]]@($secondUri))) 'Running launch did not persist the next port'
    Stop-Fixture
    Invoke-Manager '--launch'
    [void](Verify-FixtureLaunch $secondPort)
    Invoke-Manager '--launch'
    $secondContents = [IO.File]::ReadAllText($envFile)
    Assert-Check (([regex]::Matches($secondContents,'>>> Harness Proxy Manager: Codex proxy >>>').Count -eq 1) -and
        $secondContents.Contains("HTTPS_PROXY=http://127.0.0.1:$secondPort")) 'Port change did not replace just the managed block'
    Assert-ProxyState
    Write-Host 'PASS port change preserved a live session and applied the new port on next start'

    [IO.File]::AppendAllText($envFile, 'ADDED_AFTER=keep', $utf8)
    Stop-Fixture
    Invoke-Manager '--restore'
    Assert-Check ([IO.File]::ReadAllText($envFile) -ceq "$existing`nADDED_AFTER=keep") 'Restore changed user configuration'
    Assert-ProxyState
    Write-Host 'PASS restore kept existing proxy values and edits after the managed block'
} finally {
    if ($createdFixture) {
        Stop-Fixture
        Invoke-Manager '--restore'
        Remove-Item -LiteralPath $chatGptExe -Force
    }
    foreach ($listener in $listeners) { $listener.Stop() }
    if ($null -ne $settingsBackup) { [IO.File]::WriteAllBytes($settingsFile, $settingsBackup) }
    elseif (Test-Path -LiteralPath $settingsFile) { Remove-Item -LiteralPath $settingsFile }
    $env:CODEX_HOME = $originalCodexHome
    $env:HPM_CODEX_FIXTURE_CAPTURE = $originalCapturePath
    Remove-Item -LiteralPath $fixtureRoot -Recurse -Force
}
