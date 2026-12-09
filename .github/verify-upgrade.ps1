$ErrorActionPreference = 'Stop'

function Assert-Check([bool]$success, [string]$message) {
    if (!$success) { throw $message }
}

$exe = Get-Item -LiteralPath .\dist\AIProxyTray.exe
Assert-Check ($exe.VersionInfo.ProductName -eq 'AI Proxy Tray') 'Wrong Windows product name'
Assert-Check ($exe.VersionInfo.FileVersion -eq '1.0.2.0') 'Wrong Windows file version'
Assert-Check ($exe.VersionInfo.ProductVersion -eq '1.0.2') 'Wrong Windows product version'
Assert-Check ($exe.VersionInfo.LegalCopyright -match 'xztsummer') 'Original author missing'
$baseData = [Environment]::GetFolderPath('LocalApplicationData')
$legacyData = Join-Path $baseData 'ChatGPTProxyManager'
$currentData = Join-Path $baseData 'AIProxyTray'
$testRoot = Join-Path $env:RUNNER_TEMP ('upgrade-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path $testRoot -ItemType Directory
$priorCodexHome = $env:CODEX_HOME
$env:CODEX_HOME = $testRoot
$dotenv = Join-Path $testRoot '.env'
$utf8 = New-Object Text.UTF8Encoding($false)
$shell = New-Object -ComObject WScript.Shell
$pathsType = [Reflection.Assembly]::LoadFrom($exe.FullName).GetType('AIProxyTray.Paths', $true)
$desktopLnk = $pathsType.GetProperty('DesktopAppLnk').GetValue($null, $null)
$managedLnk = $pathsType.GetProperty('DesktopManagedLnk').GetValue($null, $null)
$startLnk = $pathsType.GetProperty('StartMenuManagedLnk').GetValue($null, $null)

function Write-Shortcut([string]$link, [string]$target, [string]$arguments) {
    $fixtureLink = Join-Path $testRoot 'seed.lnk'
    $item = $shell.CreateShortcut($fixtureLink)
    $item.TargetPath = $target
    $item.Arguments = $arguments
    $item.Save()
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($link))
    Copy-Item -LiteralPath $fixtureLink -Destination $link
}

function Invoke-Launcher([string]$argument) {
    $proc = Start-Process -FilePath $exe.FullName -ArgumentList $argument -PassThru
    try {
        if (!$proc.WaitForExit(25000)) {
            $proc.Kill()
            throw "$argument did not complete"
        }
        Assert-Check ($proc.ExitCode -eq 0) "$argument failed with exit code $($proc.ExitCode)"
    } finally { $proc.Dispose() }
}

Assert-Check (!(Test-Path -LiteralPath $legacyData)) 'Old data test path already exists'
Assert-Check (!(Test-Path -LiteralPath $currentData)) 'New data test path already exists'
foreach ($link in @($desktopLnk, $managedLnk, $startLnk)) {
    Assert-Check (!(Test-Path -LiteralPath $link)) 'Shortcut test requires an isolated Windows runner'
}
try {
    $null = New-Item -Path (Join-Path $legacyData 'original-shortcut') -ItemType Directory
    $oldSettings = "proxyHost=127.0.0.1`nproxyPort=17890`ntheme=dark`noptAutoLaunch=0`noptTakeOverShortcut=1"
    [IO.File]::WriteAllText((Join-Path $legacyData 'settings.ini'), $oldSettings, $utf8)
    [IO.File]::WriteAllText((Join-Path $legacyData 'antigravity.ini'), "proxyAddress=127.0.0.1:18777", $utf8)
    [IO.File]::WriteAllText((Join-Path $legacyData 'gemini.ini'), "proxyAddress=127.0.0.1:18778", $utf8)

    $legacyBackup = Join-Path $legacyData 'original-shortcut\ChatGPT.lnk'
    $originalTarget = Join-Path $env:SystemRoot 'System32\notepad.exe'
    Write-Shortcut $legacyBackup $originalTarget 'fixture-original-shortcut'
    $oldLauncher = Join-Path $testRoot 'ChatGPTProxyManager.exe'
    Copy-Item -LiteralPath $exe.FullName -Destination $oldLauncher
    foreach ($link in @($desktopLnk, $managedLnk, $startLnk)) {
        Write-Shortcut $link $oldLauncher '--launch'
    }

    $manual = "MY_APP_SETTING=keep`n"
    $oldBlock = @'

# >>> Harness Proxy Manager: Codex proxy >>>
HTTP_PROXY=http://127.0.0.1:17890
HTTPS_PROXY=http://127.0.0.1:17890
ALL_PROXY=http://127.0.0.1:17890
NO_PROXY=localhost,127.0.0.1,::1
# <<< Harness Proxy Manager: Codex proxy <<<
'@
    [IO.File]::WriteAllText($dotenv, ($manual + $oldBlock), $utf8)
    Invoke-Launcher '--detect'
    foreach ($file in @('settings.ini', 'antigravity.ini', 'gemini.ini', 'original-shortcut\ChatGPT.lnk')) {
        $before = Get-FileHash -LiteralPath (Join-Path $legacyData $file)
        $after = Get-FileHash -LiteralPath (Join-Path $currentData $file)
        Assert-Check ($before.Hash -eq $after.Hash) "Configuration was not migrated byte-for-byte: $file"
    }
    $newSettingsPath = Join-Path $currentData 'settings.ini'
    $newSettings = $oldSettings.Replace('17890','17891')
    [IO.File]::WriteAllText($newSettingsPath, $newSettings, $utf8)
    Invoke-Launcher '--detect'
    Assert-Check ([IO.File]::ReadAllText($newSettingsPath) -ceq $newSettings) 'Existing configuration was overwritten'
    Write-Host 'PASS version metadata and migration of all existing launcher profiles'

    $sync = [Reflection.Assembly]::LoadFrom($exe.FullName).GetType('AIProxyTray.CodexProxyConfig', $true).GetMethod('Sync')
    Assert-Check ($sync.Invoke($null, [object[]]@([uri]'http://127.0.0.1:17891'))) 'Old Codex block was not updated'
    $active = [IO.File]::ReadAllText($dotenv)
    Assert-Check ($active.Contains('# >>> AI Proxy Tray: Codex proxy >>>')) 'New block is missing'
    Assert-Check (!$active.Contains('Harness Proxy Manager')) 'Old managed block still exists'

    Invoke-Launcher '--enable'
    foreach ($link in @($desktopLnk, $managedLnk, $startLnk)) {
        $fixtureLink = Join-Path $testRoot 'inspect.lnk'
        Copy-Item -LiteralPath $link -Destination $fixtureLink -Force
        $item = $shell.CreateShortcut($fixtureLink)
        Assert-Check ($item.TargetPath -eq $exe.FullName -and $item.Arguments -eq '--launch') 'Old shortcut target was not updated'
    }
    Invoke-Launcher '--restore'
    Assert-Check (!(Test-Path -LiteralPath $managedLnk) -and !(Test-Path -LiteralPath $startLnk)) 'Managed shortcuts were not removed'
    Assert-Check ((Get-FileHash -LiteralPath $desktopLnk).Hash -eq (Get-FileHash -LiteralPath $legacyBackup).Hash) 'Original shortcut was not restored'
    Assert-Check ([IO.File]::ReadAllText($dotenv) -ceq $manual) 'Restore changed the user dotenv entries'
    Write-Host 'PASS legacy Codex block replacement, shortcut upgrade, and scoped restore'
} finally {
    foreach ($link in @($desktopLnk, $managedLnk, $startLnk)) {
        Remove-Item -LiteralPath $link -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $legacyData, $currentData, $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    $env:CODEX_HOME = $priorCodexHome
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
}
