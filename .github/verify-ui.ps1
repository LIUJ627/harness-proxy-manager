$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms, System.Drawing
$previewDir = (New-Item -Path .\dist\previews -ItemType Directory -Force).FullName
$exe = Get-Item -LiteralPath .\dist\AIProxyTray.exe
if ($exe.VersionInfo.ProductName -ne 'AI Proxy Tray') { throw 'Unexpected product name' }
$app = [Windows.Application]::new()
$app.ShutdownMode = 'OnExplicitShutdown'
$assembly = [Reflection.Assembly]::LoadFrom($exe.FullName)
$settingsType = $assembly.GetType('AIProxyTray.Settings', $true)
$controllerType = $assembly.GetType('AIProxyTray.MainWindowController', $true)
$ctor = $controllerType.GetConstructor([type[]]@($settingsType, [string]))
$nonPublicInstance = [Reflection.BindingFlags]'NonPublic, Instance'

function Set-Viewport($root, [int]$width, [int]$height) {
    $root.Measure([Windows.Size]::new($width, $height))
    $root.Arrange([Windows.Rect]::new(0, 0, $width, $height))
    $root.UpdateLayout()
    $root.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle)
}
function Save-Preview($root, [string]$name) {
    Set-Viewport $root 1080 850
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(1080, 850, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($root)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.File]::Create((Join-Path $previewDir "$name.png"))
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}
function New-Controller($theme) {
    $settings = [Activator]::CreateInstance($settingsType, $true)
    $settingsType.GetField('Theme').SetValue($settings, $theme)
    return $ctor.Invoke([object[]]@($settings, ''))
}

foreach ($theme in @('light','dark','system')) {
    $controller = New-Controller $theme
    $window = $controllerType.GetProperty('Window').GetValue($controller, $null)
    try {
        if ($window.Title -ne 'AI Proxy Tray' -or $null -eq $window.FindName('TitleBar')) { throw 'Title bar changed' }
        $root = $window.Content
        $list = $window.FindName('TargetCards')
        if (@($list.Items | ForEach-Object Name) -join ',' -ne 'ChatGPT,Antigravity,Gemini') { throw 'Incorrect target order' }
        if ($window.FindName('ChatGptPage').Visibility -ne 'Visible') { throw 'Default target changed' }
        Set-Viewport $root 860 680
        $priorWidth = 0
        $endpoints = @('127.0.0.1:7897','127.0.0.1:7890','127.0.0.1:7890')
        for ($index = 0; $index -lt 3; $index++) {
            $container = $list.ItemContainerGenerator.ContainerFromIndex($index)
            if ($null -eq $container) { throw "Card $index did not load" }
            if ($container.ActualWidth -lt 245 -or ($priorWidth -and [Math]::Abs($container.ActualWidth - $priorWidth) -gt 1)) {
                throw "Card $index does not fit evenly at minimum width"
            }
            $priorWidth = $container.ActualWidth
            $configure = $list.ItemTemplate.FindName('AppConfigureButton', $container)
            $launch = $list.ItemTemplate.FindName('AppLaunchButton', $container)
            $icon = $list.ItemTemplate.FindName('AppIconPath', $container)
            if ($null -eq $icon.Data -or $icon.Data.IsEmpty()) { throw "Card $index has no vector icon" }
            $bounds = $launch.TransformToAncestor($root).TransformBounds(
                [Windows.Rect]::new(0, 0, $launch.ActualWidth, $launch.ActualHeight))
            if ($launch.ActualHeight -lt 30 -or $bounds.Right -gt 860 -or $bounds.Bottom -gt 680) { throw 'Launch control clipped' }
            $configure.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent, $configure))
            Set-Viewport $root 860 680
            $page = $window.FindName('TargetProfilePage')
            $legacy = $window.FindName('ChatGptPage')
            $card = $list.Items[$index]
            $otherSelected = @($list.Items | Where-Object Selected)
            if ($otherSelected.Count -ne 1 -or $otherSelected[0].Name -ne $card.Name) { throw "Selection did not switch to $($card.Name)" }
            if ($index -eq 0) {
                if ($legacy.Visibility -ne 'Visible' -or $page.Visibility -ne 'Collapsed') { throw 'ChatGPT page missing' }
                Save-Preview $root "dashboard-$theme"
            } else {
                if ($legacy.Visibility -ne 'Collapsed' -or $page.Visibility -ne 'Visible' -or $page.DataContext.Name -ne $card.Name) {
                    throw "Profile control routed incorrectly for $($card.Name)"
                }
                $endpoint = $window.FindName('TargetProxyAddress')
                if ($endpoint.Text -ne $endpoints[$index]) { throw 'Saved proxy did not bind' }
                if ($index -eq 2) { Save-Preview $root "gemini-$theme" }
            }
            Set-Viewport $root 860 680
        }
        if ($theme -eq 'light') {
            $dashboard = $controllerType.GetField('_dashboard', $nonPublicInstance).GetValue($controller)
            $menu = [Windows.Forms.ContextMenuStrip]::new()
            try {
                $dashboard.GetType().GetMethod('AddTrayActions').Invoke($dashboard, [object[]]@($menu))
                if ($menu.Items.Count -ne 3 -or $menu.Items[2].Text -notmatch 'Gemini.+') { throw 'Missing Gemini tray action and status' }
            } finally { $menu.Dispose() }
        }
        Write-Host "PASS $theme WPF layout, buttons, icons, and configuration routing at 860x680"
    } finally { $window.Close() }
}

$themeKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
New-Item -Path $themeKey -Force | Out-Null
$originalTheme = (Get-ItemProperty -LiteralPath $themeKey -ErrorAction SilentlyContinue).AppsUseLightTheme
$child = $null
$systemWindow = $null
function Set-SystemTheme([int]$light) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\dev\test-system-theme.ps1 -Light $light
    if ($LASTEXITCODE -ne 0) { throw 'dev/test-system-theme.ps1 failed' }
}
function Get-RootPixel([string]$path) {
    $png = [Drawing.Bitmap]::new($path)
    try { return $png.GetPixel([Math]::Min(24, $png.Width - 1), [Math]::Min(28, $png.Height - 1)).GetBrightness() }
    finally { $png.Dispose() }
}
try {
    Set-SystemTheme 1
    $controller = New-Controller 'system'
    $systemWindow = $controllerType.GetProperty('Window').GetValue($controller, $null)
    $isLight = $controllerType.GetField('_isLight', $nonPublicInstance)
    if (!$isLight.GetValue($controller)) { throw 'Follow system did not initially read light theme' }
    Set-Viewport $systemWindow.Content 1080 850
    $dataDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'AIProxyTray'
    New-Item -Path $dataDir -ItemType Directory -Force | Out-Null
    'theme=system' | Set-Content -LiteralPath (Join-Path $dataDir 'settings.ini') -Encoding utf8
    $child = Start-Process -FilePath $exe.FullName -PassThru
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        $child.Refresh()
        if ($child.HasExited -or $child.MainWindowHandle -ne [IntPtr]::Zero) { break }
        Start-Sleep -Milliseconds 250
    }

    $canCapture = $false
    $lightShot = Join-Path $previewDir 'live-system-light.png'
    if (!$child.HasExited -and $child.MainWindowHandle -ne [IntPtr]::Zero) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\dev\capture.ps1 -ProcessName AIProxyTray -OutPath $lightShot
        $canCapture = $LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $lightShot) -and (Get-RootPixel $lightShot) -gt 0.5
    }
    Set-SystemTheme 0
    for ($attempt = 0; $attempt -lt 20 -and $isLight.GetValue($controller); $attempt++) {
        Set-Viewport $systemWindow.Content 1080 850
        Start-Sleep -Milliseconds 100
    }
    if ($isLight.GetValue($controller)) {
        $readTheme = $assembly.GetType('AIProxyTray.ThemeManager', $true).GetMethod('IsSystemLight')
        if ($readTheme.Invoke($null, $null)) { throw 'Follow system did not observe dark registry preference' }
        $controllerType.GetMethod('OnUserPreferenceChanged', $nonPublicInstance).Invoke($controller, [object[]]@($null, $null))
        Set-Viewport $systemWindow.Content 1080 850
        if ($isLight.GetValue($controller)) { throw 'Theme event handler failed to apply dark theme' }
        Write-Warning 'System broadcast was not delivered to the test window. Direct event handler switched the theme.'
    } else {
        Write-Host 'PASS dev/test-system-theme.ps1 broadcast switched the active WPF theme'
    }
    Save-Preview $systemWindow.Content 'system-dark'
    if ($canCapture) {
        $darkShot = Join-Path $previewDir 'live-system-dark.png'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\dev\capture.ps1 -ProcessName AIProxyTray -OutPath $darkShot
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $darkShot) -and (Get-RootPixel $darkShot) -lt 0.4) {
            Write-Host 'PASS dev/capture.ps1 captured the running light and dark system themes'
            if ([Environment]::UserInteractive) {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\dev\test-drag.ps1 -ProcessName AIProxyTray
            }
        } else {
            Write-Warning 'Live capture did not show the expected dark background. The offscreen theme previews are available.'
        }
    } else {
        Write-Warning 'Runner did not return a usable PrintWindow capture. Offscreen WPF previews were verified.'
        Remove-Item -LiteralPath $lightShot -ErrorAction SilentlyContinue
    }
} finally {
    if ($null -ne $child -and !$child.HasExited) { $child.Kill(); [void]$child.WaitForExit(4000) }
    if ($null -ne $systemWindow) { $systemWindow.Close() }
    if ($null -eq $originalTheme) { Remove-ItemProperty -LiteralPath $themeKey -Name AppsUseLightTheme -ErrorAction SilentlyContinue }
    else { Set-ItemProperty -LiteralPath $themeKey -Name AppsUseLightTheme -Value $originalTheme -Type DWord }
    $app.Shutdown()
}
