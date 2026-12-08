$ErrorActionPreference = 'Stop'
$exe = (Get-Item .\dist\ChatGPTProxyManager.exe).FullName
$hash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  ChatGPTProxyManager.exe" | Set-Content -LiteralPath .\dist\SHA256.txt -Encoding ascii
$assembly = [Reflection.Assembly]::LoadFrom($exe)
$launcher = $assembly.GetType('ChatGPTProxyManager.GeminiLauncher', $true)
$probe = $assembly.GetType('ChatGPTProxyManager.HttpsProxyProbe', $true)
$target = $assembly.GetType('ChatGPTProxyManager.TargetApps', $true).GetField('Gemini').GetValue($null)
$site = $target.GetType().GetField('ProbeUrl').GetValue($target)
$running = $launcher.GetMethod('IsRunning')
function Assert-Check([bool]$condition, [string]$message) {
    if (!$condition) { throw $message }
}

Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
public class ProbeProxy : IDisposable {
    public readonly TcpListener Listener = new TcpListener(IPAddress.Loopback, 0);
    public string Request;
    private readonly Thread worker;
    private readonly int status;
    public ProbeProxy(int status) {
        this.status = status;
        Listener.Start();
        worker = new Thread(Handle);
        worker.IsBackground = true;
        worker.Start();
    }
    private void Handle() {
        try {
            using (var tcp = Listener.AcceptTcpClient())
            using (var stream = tcp.GetStream())
            using (var reader = new StreamReader(stream, Encoding.ASCII)) {
                tcp.ReceiveTimeout = 5000;
                Request = reader.ReadLine();
                string header;
                while (!String.IsNullOrEmpty(header = reader.ReadLine())) { }
                var response = Encoding.ASCII.GetBytes("HTTP/1.1 " + status + " Proxy Test\r\n\r\n");
                stream.Write(response, 0, response.Length);
            }
        } catch (SocketException) { } catch (IOException) { }
    }
    public void Dispose() { Listener.Stop(); worker.Join(5000); }
}
'@

foreach ($response in @(407, 200)) {
    $proxy = [ProbeProxy]::new($response)
    try {
        $uri = [uri]("http://127.0.0.1:" + $proxy.Listener.LocalEndpoint.Port)
        $result = $probe.GetMethod('Test').Invoke($null, [object[]]@($uri, $site))
        Assert-Check ($proxy.Request -eq 'CONNECT gemini.google.com:443 HTTP/1.1') 'Wrong CONNECT target'
        Assert-Check (!$result.Reached -and $result.HttpStatus -eq 0) 'App probe incorrectly reported HTTPS reachability'
        Assert-Check ($result.LatencyMs -lt 9000) 'Probe did not honor its deadline'
        Write-Host "PASS proxy HTTP $response without an HTTPS response is not reachable"
    } finally { $proxy.Dispose() }
}

$fixtureFolder = ([string][char]0x6d4b) + [char]0x8bd5 + ' Custom Gemini'
$fixtureDir = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP $fixtureFolder) -Force).FullName
$fakeGemini = Join-Path $fixtureDir 'Gemini.exe'
$fakeAgi = Join-Path $fixtureDir 'Antigravity.exe'
Add-Type -OutputAssembly $fakeGemini -OutputType WindowsApplication -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;
public class DesktopFixture {
    public static void Main(string[] args) {
        string capture = Environment.GetEnvironmentVariable("HPM_TEST_CAPTURE");
        if (!String.IsNullOrEmpty(capture)) {
            var info = new StringBuilder();
            info.AppendLine("pid=" + Process.GetCurrentProcess().Id);
            info.AppendLine("cwd=" + Environment.CurrentDirectory);
            foreach (var arg in args) info.AppendLine(arg);
            foreach (var name in new[] { "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY" })
                info.AppendLine(name + "=" + Environment.GetEnvironmentVariable(name));
            File.WriteAllText(capture, info.ToString(), Encoding.UTF8);
        }
        Thread.Sleep(40000);
    }
}
'@
Copy-Item -LiteralPath $fakeGemini -Destination $fakeAgi

$localAppData = [Environment]::GetFolderPath('LocalApplicationData')
$installDir = Join-Path $fixtureDir 'Registered install in a custom folder'
$defaultDir = Join-Path $installDir 'app-1.10.0'
$olderDir = Join-Path $installDir 'app-1.9.0'
$defaultGemini = Join-Path $defaultDir 'Gemini.exe'
$olderGemini = Join-Path $olderDir 'Gemini.exe'
$shim = Join-Path $installDir 'Gemini.exe'
$uninstallKey = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Gemini'
$appPathsKey = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\Gemini.exe'
$startMenu = [Environment]::GetFolderPath('Programs')
$shortcutPath = Join-Path $startMenu 'Gemini Launcher Integration Test.lnk'
$dataDir = Join-Path $localAppData 'ChatGPTProxyManager'
$gemSettings = Join-Path $dataDir 'gemini.ini'
$agiSettings = Join-Path $dataDir 'antigravity.ini'
foreach ($file in @($defaultGemini, $gemSettings, $agiSettings, $uninstallKey, $appPathsKey, $shortcutPath)) {
    if (Test-Path -LiteralPath $file) { throw "Test requires unused fixture path: $file" }
}
foreach ($folder in @($dataDir, $defaultDir, $olderDir, $startMenu)) {
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
}
$proxyVars = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY')
$beforeProcess = @{}
$beforeUser = @{}
foreach ($var in $proxyVars) {
    $beforeProcess[$var] = [Environment]::GetEnvironmentVariable($var, 'Process')
    $beforeUser[$var] = [Environment]::GetEnvironmentVariable($var, 'User')
}
$proxyKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$beforeProxy = Get-ItemProperty -LiteralPath $proxyKey
$proxy1 = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$proxy2 = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$proxy1.Start()
$proxy2.Start()
$gemEndpoint = "127.0.0.1:$($proxy1.LocalEndpoint.Port)"
$agiEndpoint = "127.0.0.1:$($proxy2.LocalEndpoint.Port)"
$children = @()

function Invoke-Manager([string]$argument) {
    $process = Start-Process -FilePath $exe -ArgumentList $argument -PassThru
    if (!$process.WaitForExit(12000)) {
        $process.Kill()
        throw "$argument timed out"
    }
    return $process.ExitCode
}
function Assert-RecordedProxy($recorded, [string]$endpoint, [string]$directory) {
    foreach ($var in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')) {
        Assert-Check ($recorded -contains "$var=http://$endpoint") "$var was not set on child"
    }
    Assert-Check ($recorded -contains 'NO_PROXY=localhost,127.0.0.1,::1') 'Loopback environment bypass is missing'
    Assert-Check ($recorded -contains "--proxy-server=http://$endpoint") 'Desktop proxy flag is missing'
    Assert-Check ($recorded -contains '--proxy-bypass-list=localhost;127.0.0.1;[::1]') 'Desktop loopback flag is missing'
    Assert-Check ($recorded -contains "cwd=$directory") 'Unexpected desktop working directory'
    Assert-Check (@($recorded | Where-Object { $_ -match '^--(app|user-data-dir)=' }).Count -eq 0) 'Browser app arguments reached the desktop application'
}
function Assert-GeminiLaunch($recorded, [string]$directory) {
    Assert-Check ($recorded -contains "cwd=$directory") 'Wrong Gemini working directory'
    Assert-Check (@($recorded | Where-Object { $_ -match '^--(proxy|app=|user-data-dir=)' }).Count -eq 0) 'Gemini received a blocked proxy or browser switch'
    foreach ($var in $proxyVars) {
        Assert-Check ($recorded -contains "$var=$($beforeProcess[$var])") "Gemini did not inherit the existing $var"
    }
}
function Stop-Fixture([int]$processId) {
    $child = Get-Process -Id $processId -ErrorAction SilentlyContinue
    if ($null -ne $child -and $child.Path -in @($defaultGemini, $olderGemini, $fakeGemini, $fakeAgi)) {
        Stop-Process -Id $processId -Force
        [void]$child.WaitForExit(4000)
    }
}

try {
    $browserPath = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
    @("exePath=$browserPath", "proxyAddress=diagnostic address not required for native launch") | Set-Content -LiteralPath $gemSettings -Encoding utf8
    Assert-Check ((Invoke-Manager '--launch-gemini') -eq 1) 'Missing Gemini unexpectedly launched'
    Assert-Check ($running.Invoke($null, $null) -eq $false) 'Missing native process counted as running'

    Copy-Item -LiteralPath $fakeGemini -Destination $defaultGemini
    Copy-Item -LiteralPath $fakeGemini -Destination $olderGemini
    Add-Type -OutputAssembly $shim -OutputType WindowsApplication -TypeDefinition @'
public class LaunchStub {
    public static int Main() { return 2; }
}
'@
    $detector = $assembly.GetType('ChatGPTProxyManager.GeminiInstallation', $true).GetMethod('FindExecutable')
    New-Item -Path $appPathsKey -Force | Out-Null
    Set-Item -LiteralPath $appPathsKey -Value $shim
    Assert-Check ($detector.Invoke($null, $null) -eq $defaultGemini) 'App Paths failed to resolve the versioned executable'
    Remove-Item -LiteralPath $appPathsKey
    New-Item -Path $uninstallKey -Force | Out-Null
    New-ItemProperty -LiteralPath $uninstallKey -Name InstallLocation -Value $installDir | Out-Null
    $env:HPM_TEST_CAPTURE = Join-Path $fixtureDir 'gemini-default.txt'
    Assert-Check ((Invoke-Manager '--launch-gemini') -eq 0) 'Default install path or browser path migration failed'
    $gemRecord = Get-Content -LiteralPath $env:HPM_TEST_CAPTURE -Encoding utf8
    $children += [int]($gemRecord[0].Substring(4))
    Assert-GeminiLaunch $gemRecord $defaultDir
    Assert-Check ($running.Invoke($null, $null) -eq $true) 'Gemini.exe was not detected in this session'
    Assert-Check ((Invoke-Manager '--launch-gemini') -eq 1) 'Duplicate native instance was launched'
    Write-Host 'PASS missing app handling, migrated proxy, App Paths, custom install registration, version order, and duplicate guard'

    $env:HPM_TEST_CAPTURE = Join-Path $fixtureDir 'antigravity.txt'
    @("exePath=$fakeAgi", "proxyAddress=$agiEndpoint") | Set-Content -LiteralPath $agiSettings -Encoding utf8
    Assert-Check ((Invoke-Manager '--launch-antigravity') -eq 0) 'Antigravity could not start after Gemini'
    $agiRecord = Get-Content -LiteralPath $env:HPM_TEST_CAPTURE -Encoding utf8
    $children += [int]($agiRecord[0].Substring(4))
    Assert-RecordedProxy $agiRecord $agiEndpoint $fixtureDir
    Assert-Check ($running.Invoke($null, $null) -eq $true) 'Antigravity launch interrupted Gemini'

    Stop-Fixture $children[0]
    Assert-Check ($running.Invoke($null, $null) -eq $false) 'Antigravity counted as Gemini'
    $env:HPM_TEST_CAPTURE = Join-Path $fixtureDir 'gemini-custom.txt'
    @("exePath=$fakeGemini", "proxyAddress=diagnostic address not required for native launch") | Set-Content -LiteralPath $gemSettings -Encoding utf8
    Assert-Check ((Invoke-Manager '--launch-gemini') -eq 0) 'Gemini failed with a custom Unicode path while Antigravity ran'
    $gemRecord = Get-Content -LiteralPath $env:HPM_TEST_CAPTURE -Encoding utf8
    $children += [int]($gemRecord[0].Substring(4))
    Assert-GeminiLaunch $gemRecord $fixtureDir
    Assert-Check ($null -ne (Get-Process -Id $children[1] -ErrorAction SilentlyContinue)) 'Gemini launch stopped Antigravity'
    Write-Host 'PASS native Gemini launch with a diagnostic-only endpoint, Unicode path, and both launch orders'

    foreach ($var in $proxyVars) {
        Assert-Check ([Environment]::GetEnvironmentVariable($var, 'Process') -ceq $beforeProcess[$var]) "Parent $var changed"
        Assert-Check ([Environment]::GetEnvironmentVariable($var, 'User') -ceq $beforeUser[$var]) "User $var changed"
    }
    $after = Get-ItemProperty -LiteralPath $proxyKey
    foreach ($property in @('ProxyEnable','ProxyServer','ProxyOverride','AutoConfigURL')) {
        Assert-Check ($after.$property -ceq $beforeProxy.$property) "System proxy value $property changed"
    }
    Write-Host 'PASS user environment and system proxy were preserved'
} finally {
    foreach ($processId in $children) { Stop-Fixture $processId }
    foreach ($file in @($defaultGemini, $gemSettings, $agiSettings)) { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
    foreach ($reg in @($uninstallKey, $appPathsKey)) { Remove-Item -LiteralPath $reg -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $shortcutPath -ErrorAction SilentlyContinue
    Remove-Item Env:\HPM_TEST_CAPTURE -ErrorAction SilentlyContinue
    $proxy1.Stop()
    $proxy2.Stop()
}

