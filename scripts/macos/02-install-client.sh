#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# ==============================================================================
# 第二步 (macOS 本机端)：交互预览确认 + 一键安装并配对连接远程 ccdt 服务端
# 仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
# 联系推特: https://x.com/zixunclub (@zixunclub) | AI 商店: https://51xueai.org
# ==============================================================================

set -euo pipefail

if [ ! -t 0 ] && (exec </dev/tty) 2>/dev/null; then
  exec </dev/tty
fi

C_RESET="\033[0m"; C_BOLD="\033[1m"; C_GREEN="\033[32m"; C_YELLOW="\033[33m"; C_CYAN="\033[36m"

printf "${C_BOLD}=======================================================================${C_RESET}\n"
printf "${C_BOLD}   第二步 (macOS 本机端)：安装 ccdt 客户端并绑定远程 Linux 服务端       ${C_RESET}\n"
printf "${C_BOLD}=======================================================================${C_RESET}\n"
printf "请准备好远程 Linux 服务器部署完成时输出的【客户端连接三要素】：\n"

while true; do
  printf "\n-----------------------------------------------------------------------\n"
  printf "1. 服务地址示例 : wss://198.51.100.20:8787/ws\n"
  read -r -p "> 请输入服务地址 (Service URL): " SRV_URL
  SRV_URL="$(printf '%s' "$SRV_URL" | tr -d ' \t\r\n')"

  printf "2. 证书指纹示例 : AA:BB:CC:DD:... (若使用正规域名证书可留空)\n"
  read -r -p "> 请输入证书指纹 (Fingerprint): " SRV_FP
  SRV_FP="$(printf '%s' "$SRV_FP" | tr -d ' \t\r\n')"

  printf "3. 服务凭据示例 : 64位随机字符串\n"
  read -r -p "> 请输入服务凭据 (Service Token): " SRV_TOK
  SRV_TOK="$(printf '%s' "$SRV_TOK" | tr -d ' \t\r\n')"

  if [ -z "$SRV_URL" ] || [ -z "$SRV_TOK" ]; then
    printf "  ${C_YELLOW}[!] 服务地址与服务凭据不能为空，请重新填写！${C_RESET}\n"
    continue
  fi

  TLEN="${#SRV_TOK}"
  if [ "$TLEN" -gt 8 ]; then
    TOK_MASK="${SRV_TOK:0:4}****${SRV_TOK:$((TLEN-4)):4} (共 ${TLEN} 位)"
  else
    TOK_MASK="****"
  fi

  printf "\n+------------------+--------------------------------------------------------+\n"
  printf "| %-16s | %-54s |\n" "配置项" "输入预览 (请核对)"
  printf "+------------------+--------------------------------------------------------+\n"
  printf "| %-16s | %-54s |\n" "服务地址" "$SRV_URL"
  printf "| %-16s | %-54s |\n" "证书指纹" "${SRV_FP:-(域名 CA 校验)}"
  printf "| %-16s | %-54s |\n" "服务凭据" "$TOK_MASK"
  printf "+------------------+--------------------------------------------------------+\n"

  read -r -p "👉 [下一步交互确认] 按 [Enter / y] 开始安装并登录 ccdt (输入 r 重填 | 输入 n 退出): " ANS
  if [[ "${ANS:-y}" =~ ^[Rr]$ ]]; then continue; fi
  if [[ "${ANS:-y}" =~ ^[Nn]$ ]]; then printf "已取消退出。\n"; exit 0; fi
  break
done

printf "\n${C_CYAN}[1/2] 正在下载并安装最新版 macOS ccdt 终端客户端...${C_RESET}\n"
curl -fsSL https://github.com/sun168567/cc-desk-tunnel/releases/latest/download/install-ccdt.sh | sh
export PATH="$HOME/.local/bin:$PATH"

printf "\n${C_CYAN}[2/2] 正在连接远程服务端完成免密配对认证...${C_RESET}\n"
if [ -n "$SRV_FP" ]; then
  printf '%s\n' "$SRV_TOK" | "$HOME/.local/bin/ccdt" login "$SRV_URL" --fingerprint "$SRV_FP"
else
  printf '%s\n' "$SRV_TOK" | "$HOME/.local/bin/ccdt" login "$SRV_URL"
fi

printf "\n${C_GREEN}=======================================================================${C_RESET}\n"
printf "${C_GREEN}✅ macOS 本机 ccdt 已安装并成功绑定远程服务器！${C_RESET}\n"
printf "${C_CYAN}提示：新开终端即可直接输入 ccdt；接下来请执行【第三步：Roxy 指纹窗口创建与授权】。${C_RESET}\n"
printf "${C_GREEN}=======================================================================${C_RESET}\n\n"
