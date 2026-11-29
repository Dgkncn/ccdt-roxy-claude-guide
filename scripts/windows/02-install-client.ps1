<#
.SYNOPSIS
  第二步 (Windows 本机端)：交互预览确认 + 一键安装并配对连接远程 ccdt 服务端
  仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
  联系推特: https://x.com/zixunclub (@zixunclub) | AI 商店: https://51xueai.org
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

Write-Host "=======================================================================" -ForegroundColor Cyan
Write-Host "   第二步 (Windows 本机端)：安装 ccdt 客户端并绑定远程 Linux 服务端     " -ForegroundColor Cyan
Write-Host "=======================================================================" -ForegroundColor Cyan
Write-Host "请准备好刚才远程 Linux 服务器部署完成时输出的【客户端连接三要素】：" -ForegroundColor Gray

while ($true) {
    Write-Host "`n-----------------------------------------------------------------------"
    Write-Host "1. 服务地址示例 : wss://198.51.100.20:8787/ws" -ForegroundColor DarkGray
    $srvUrl = (Read-Host "> 请输入服务地址 (Service URL)").Trim()

    Write-Host "2. 证书指纹示例 : AA:BB:CC:DD:... (64位十六进制含冒号；若为正规域名证书可留空)" -ForegroundColor DarkGray
    $srvFp  = (Read-Host "> 请输入证书指纹 (Fingerprint)").Trim()

    Write-Host "3. 服务凭据示例 : 64位随机字符串" -ForegroundColor DarkGray
    $srvTok = (Read-Host "> 请输入服务凭据 (Service Token)").Trim()

    if ([string]::IsNullOrEmpty($srvUrl) -or [string]::IsNullOrEmpty($srvTok)) {
        Write-Host "  [!] 服务地址与服务凭据不能为空，请重新填写！" -ForegroundColor Yellow
        continue
    }

    $tokMask = if ($srvTok.Length -gt 8) { $srvTok.Substring(0, 4) + "****" + $srvTok.Substring($srvTok.Length - 4) + " (共 $($srvTok.Length) 位)" } else { "****" }

    Write-Host "`n+------------------+--------------------------------------------------------+" -ForegroundColor White
    Write-Host ("| {0,-16} | {1,-54} |" -f "配置项", "输入预览 (请核对)") -ForegroundColor White
    Write-Host "+------------------+--------------------------------------------------------+" -ForegroundColor White
    Write-Host ("| {0,-16} | {1,-54} |" -f "服务地址", $srvUrl)
    Write-Host ("| {0,-16} | {1,-54} |" -f "证书指纹", $(if ($srvFp) { $srvFp } else { "(使用域名 CA 校验)" }))
    Write-Host ("| {0,-16} | {1,-54} |" -f "服务凭据", $tokMask)
    Write-Host "+------------------+--------------------------------------------------------+" -ForegroundColor White

    $ans = (Read-Host "👉 [下一步交互确认] 按 [Enter / y] 开始下载安装并登录 ccdt (输入 r 重填 | 输入 n 退出)").Trim()
    if ($ans -match "^[Rr]$") { continue }
    if ($ans -match "^[Nn]$") { Write-Host "已取消退出。" -ForegroundColor Yellow; exit 0 }
    break
}

Write-Host "`n[1/2] 正在下载并安装最新版 Windows ccdt 终端客户端..." -ForegroundColor Cyan
irm https://github.com/sun168567/cc-desk-tunnel/releases/latest/download/install-ccdt.ps1 | iex

$ccdtCmd = "$env:LOCALAPPDATA\Programs\ccdt\ccdt.cmd"
if (-not (Test-Path $ccdtCmd)) {
    $found = Get-Command ccdt -ErrorAction SilentlyContinue
    if ($found) { $ccdtCmd = $found.Source }
}

Write-Host "`n[2/2] 正在连接远程服务端完成免密配对认证..." -ForegroundColor Cyan
if ($srvFp -ne "") {
    $srvTok | & $ccdtCmd login $srvUrl --fingerprint $srvFp
} else {
    $srvTok | & $ccdtCmd login $srvUrl
}

Write-Host "`n=======================================================================" -ForegroundColor Green
Write-Host "✅ Windows 本机 ccdt 已安装并成功绑定远程服务器！" -ForegroundColor Green
Write-Host "现在请继续执行【第三步：生成同环境 Roxy 指纹窗口并完成 Claude 网页授权】。" -ForegroundColor Cyan
Write-Host "=======================================================================`n" -ForegroundColor Green
