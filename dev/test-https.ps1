param(
    [string]$Executable = (Join-Path $PSScriptRoot '..\dist\AIProxyTray.exe'),
    [switch]$ExpectLegacyProtocolError,
    [switch]$ForceLegacyTlsDefaults
)

$ErrorActionPreference = 'Stop'
$exePath = (Resolve-Path -LiteralPath $Executable).Path
$assembly = [Reflection.Assembly]::ReflectionOnlyLoadFrom($exePath)
$framework = $assembly.GetCustomAttributesData() |
    Where-Object { $_.AttributeType.FullName -eq 'System.Runtime.Versioning.TargetFrameworkAttribute' } |
    Select-Object -First 1

# A separate executable adopts the product's framework target. Loading the
# product directly in PowerShell would use PowerShell's TLS compatibility mode.
$attribute = ''
if ($ExpectLegacyProtocolError) {
    if ($framework) { throw 'Expected an executable without a framework target' }
} else {
    if (!$framework -or $framework.ConstructorArguments[0].Value -ne '.NETFramework,Version=v4.8') {
        throw 'The executable must target .NET Framework 4.8'
    }
    $attribute = '[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]'
}

$source = @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Threading.Tasks;

/* TargetFramework */

public static class HttpsProbeHost
{
    public static void Main(string[] args)
    {
        bool reproduceError = args.Length == 2 && args[1] == "baseline";
        if (args.Length == 2) ForceLegacyTlsDefaults();
        Assembly app = Assembly.LoadFrom(args[0]);
        var probe = app.GetType("AIProxyTray.HttpsProxyProbe", true).GetMethod("Test");
        var apps = app.GetType("AIProxyTray.TargetApps", true);
        foreach (string appName in new[] { "Antigravity", "Gemini" })
        {
            object application = apps.GetField(appName).GetValue(null);
            var target = (Uri)application.GetType().GetField("ProbeUrl").GetValue(application);
            if (!reproduceError && appName == "Antigravity" && target.Host != "daily-cloudcode-pa.googleapis.com")
                throw new InvalidOperationException("The Antigravity probe must target its conversation backend");
            Test(probe, target, reproduceError);
        }
    }

    private static void ForceLegacyTlsDefaults()
    {
        AppContext.SetSwitch("Switch.System.Net.DontEnableSystemDefaultTlsVersions", true);
        var policy = typeof(ServicePointManager).GetProperty("DisableSystemDefaultTlsVersions", BindingFlags.NonPublic | BindingFlags.Static);
        if (!(bool)policy.GetValue(null, null))
        {
            // The test runner may already override this default in its registry.
            // Simulate the older behavior only in this throwaway test process.
            typeof(ServicePointManager).GetField("s_disableSystemDefaultTlsVersions", BindingFlags.NonPublic | BindingFlags.Static)
                .SetValue(null, true);
        }
    }

    private static void Test(MethodInfo probe, Uri target, bool legacy)
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        try
        {
            var proxy = new Uri("http://127.0.0.1:" + ((IPEndPoint)listener.LocalEndpoint).Port);
            Task bridge = Task.Run(() => TunnelOneRequest(listener, target, legacy));
            object result = probe.Invoke(null, new object[] { proxy, target });
            if (!bridge.Wait(9000)) throw new IOException("Test proxy did not finish");
            int status = (int)result.GetType().GetField("HttpStatus").GetValue(result);
            string detail = (string)result.GetType().GetField("Detail").GetValue(result);
            if (legacy ? status != 0 || !detail.Contains("sslProtocolType") : status < 200 || status > 599)
                throw new InvalidOperationException(target.Host + ": " + detail);
            if (!legacy && !detail.EndsWith("HTTP " + status, StringComparison.Ordinal))
                throw new InvalidOperationException("The HTTPS probe must report the HTTP status in its details");
            Console.WriteLine(legacy ? "Reproduced sslProtocolType error: " + target.Host :
                "Verified proxy CONNECT, TLS, and HTTP " + status + ": " + target.Host);
        }
        finally { listener.Stop(); }
    }

    private static void TunnelOneRequest(TcpListener listener, Uri target, bool legacy)
    {
        using (TcpClient client = listener.AcceptTcpClient())
        using (NetworkStream downstream = client.GetStream())
        using (var reader = new StreamReader(downstream, Encoding.ASCII, false, 1024, true))
        {
            downstream.ReadTimeout = 9000;
            string expected = "CONNECT " + target.Host + ":" + target.Port + " HTTP/1.1";
            if (reader.ReadLine() != expected) throw new IOException("Unexpected CONNECT target");
            while (!string.IsNullOrEmpty(reader.ReadLine())) { }

            byte[] response = Encoding.ASCII.GetBytes("HTTP/1.1 200 Connection established\r\n\r\n");
            if (legacy)
            {
                downstream.Write(response, 0, response.Length);
                return;
            }

            using (var upstream = new TcpClient())
            {
                if (!upstream.ConnectAsync(target.DnsSafeHost, target.Port).Wait(6000))
                    throw new IOException("Timed out connecting to " + target.Host);
                using (NetworkStream upstreamStream = upstream.GetStream())
                {
                    downstream.Write(response, 0, response.Length);
                    Task.WaitAny(downstream.CopyToAsync(upstreamStream), upstreamStream.CopyToAsync(downstream), Task.Delay(9000));
                }
            }
        }
    }
}
'@

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ai-proxy-tray-https-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path $scratch -ItemType Directory
try {
    $sourcePath = Join-Path $scratch 'HttpsProbeHost.cs'
    $hostExe = Join-Path $scratch 'HttpsProbeHost.exe'
    [IO.File]::WriteAllText($sourcePath, $source.Replace('/* TargetFramework */', $attribute))
    $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    & $csc /nologo /target:exe "/out:$hostExe" $sourcePath
    if ($LASTEXITCODE -ne 0) { throw 'The HTTPS test host did not compile' }

    $probeArgs = @($exePath)
    if ($ExpectLegacyProtocolError) { $probeArgs += 'baseline' }
    elseif ($ForceLegacyTlsDefaults) { $probeArgs += 'compatibility' }
    & $hostExe @probeArgs
    if ($LASTEXITCODE -ne 0) { throw 'The HTTPS probe regression test failed' }
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
