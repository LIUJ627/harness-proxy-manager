# 安装：把编译好的程序复制到 %LOCALAPPDATA%（快捷方式指向的就是这个位置）
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'dist\AIProxyTray.exe'
if (-not (Test-Path $source)) { throw "找不到 $source，请先运行 build\build.ps1" }

$targetDir = Join-Path $env:LOCALAPPDATA 'AIProxyTray'
New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
$target = Join-Path $targetDir 'AIProxyTray.exe'

Get-Process AIProxyTray, ChatGPTProxyManager -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 600
Copy-Item $source $target -Force

Copy-Item (Join-Path $root 'README.md'), (Join-Path $root 'LICENSE') $targetDir -Force

Write-Output ("已安装: " + $target)
Write-Output "打开 AI Proxy Tray 后点击「一键开启」，即可创建或更新 ChatGPT 的代理快捷方式。"
