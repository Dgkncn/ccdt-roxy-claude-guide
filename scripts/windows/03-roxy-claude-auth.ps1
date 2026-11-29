<#
.SYNOPSIS
  第三步 (Windows 端)：交互填写 Roxy API 密钥与代理，自动创建同环境指纹窗口并打开 4 个自检与登录页
  仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
  联系推特: https://x.com/zixunclub (@zixunclub) | AI 商店: https://51xueai.org
#>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
if (-not $nodeCmd) {
    # 若未装全局 Node，自动尝试复用第二步已安装的 ccdt 内置 Node 运行时！
    $ccdtNode = "$env:LOCALAPPDATA\Programs\ccdt\node.exe"
    if (Test-Path $ccdtNode) {
        $nodeExe = $ccdtNode
    } else {
        Write-Error "未检测到 Node.js！请先运行第二步安装 ccdt 客户端（自带 Node），或前往 https://nodejs.org 安装 Node.js。"
        exit 1
    }
} else {
    $nodeExe = $nodeCmd.Source
}

$runner = Join-Path $PSScriptRoot "..\shared\roxy-api-runner.mjs"
& $nodeExe $runner
