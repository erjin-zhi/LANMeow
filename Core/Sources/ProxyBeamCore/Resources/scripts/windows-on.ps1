# {{PRODUCT_NAME}}：把这台电脑的系统代理指向 {{HOST}}。
# 取消代理：{{OFF_COMMAND}}
& {
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { Write-Host '这条命令只适用于 Windows。'; return }

$PbHost = {{HOST}}
$PbHttpPort = {{HTTP_PORT}}
$PbSocksPort = {{SOCKS_PORT}}
$PbPacUrl = {{PAC_URL}}
$PbMode = {{MODE}}
$PbBypass = {{BYPASS}}
$PbOffCommand = {{OFF_COMMAND}}

{{COMMON}}

# 第一次运行时备份原有设置；已有备份就保留（那才是最初的设置）
if (-not (Test-Path $PbBackup)) {
  New-Item -ItemType Directory -Force -Path $PbDir | Out-Null
  Get-PbCurrent | ConvertTo-Json | Set-Content -Path $PbBackup -Encoding UTF8
}

if ($PbMode -eq 'pac') {
  $target = [ordered]@{ ProxyEnable = 0; ProxyServer = ''; ProxyOverride = $PbBypass; AutoConfigURL = $PbPacUrl }
} else {
  $target = [ordered]@{ ProxyEnable = 1; ProxyServer = "$($PbHost):$PbHttpPort"; ProxyOverride = $PbBypass; AutoConfigURL = '' }
}

if (-not (Set-PbProxy $target)) {
  Write-Host '代理没有设置成功（InternetSetOption 调用失败）。' -ForegroundColor Red
  return
}

$now = Get-PbCurrent
if ($PbMode -eq 'pac') {
  $ok = $now.AutoConfigURL -eq $PbPacUrl
} else {
  $ok = ($now.ProxyEnable -eq 1) -and ($now.ProxyServer -eq $target.ProxyServer)
}
if (-not $ok) {
  Write-Host '设置已提交，但读回来和预期不一致，请到「设置 → 网络和 Internet → 代理」检查。' -ForegroundColor Yellow
}

Write-Host ''
if ($PbMode -eq 'pac') {
  Write-Host "已设置自动代理（PAC）：$PbPacUrl" -ForegroundColor Green
} else {
  Write-Host "已设置系统代理：$($PbHost):$PbHttpPort" -ForegroundColor Green
}
Write-Host '浏览器和大多数程序会立即生效；只对当前用户有效，没有修改 WinHTTP（部分系统服务使用）。'
Write-Host ''
Write-Host '命令行工具不读系统代理，需要的话在当前 PowerShell 窗口执行：'
if ($PbHttpPort) {
  Write-Host "  `$env:HTTP_PROXY='http://$($PbHost):$PbHttpPort'; `$env:HTTPS_PROXY='http://$($PbHost):$PbHttpPort'"
}
if ($PbSocksPort) {
  Write-Host "  `$env:ALL_PROXY='socks5h://$($PbHost):$PbSocksPort'"
}
Write-Host ''
Write-Host "取消代理：$PbOffCommand"
}
