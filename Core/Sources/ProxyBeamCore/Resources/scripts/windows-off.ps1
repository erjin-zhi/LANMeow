# {{PRODUCT_NAME}}：取消代理，恢复设置之前的状态。
& {
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { Write-Host '这条命令只适用于 Windows。'; return }

{{COMMON}}

if (Test-Path $PbBackup) {
  $saved = Get-Content -Path $PbBackup -Raw -Encoding UTF8 | ConvertFrom-Json
  $state = [ordered]@{
    ProxyEnable   = [int]$saved.ProxyEnable
    ProxyServer   = [string]$saved.ProxyServer
    ProxyOverride = [string]$saved.ProxyOverride
    AutoConfigURL = [string]$saved.AutoConfigURL
  }
  if (Set-PbProxy $state) {
    Remove-Item -Path $PbBackup -Force
    Write-Host '已恢复到设置代理之前的状态。' -ForegroundColor Green
  } else {
    Write-Host '恢复没有成功（InternetSetOption 调用失败）。' -ForegroundColor Red
  }
  return
}

# 没有备份：关掉手动代理；自动配置脚本只在指向 {{PRODUCT_NAME}} 时才清掉
$state = Get-PbCurrent
$state.ProxyEnable = 0
if ($state.AutoConfigURL -like '*{{PAC_MARK_RAW}}*') { $state.AutoConfigURL = '' }
if (Set-PbProxy $state) {
  Write-Host '没有找到备份，已关闭系统代理。' -ForegroundColor Green
} else {
  Write-Host '关闭代理没有成功（InternetSetOption 调用失败）。' -ForegroundColor Red
}
}
