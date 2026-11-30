#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# ==============================================================================
# 第四步：代理存活监测 + Linux 内核防漏锁 + 自动切断/自愈守护脚本 (Kill-Switch)
#   • 第一层：iptables DOCKER-USER 独立链白名单 + ip6tables 阻断 (开机在 Docker 之前加锁；网桥变化自动迁移；换锁时先挂新锁再删旧锁)
#   • 第二层：ccdt-proxy-guard Systemd 守护进程 (监测断连与出口 IP 漂移，立即切断 Claude；默认模式 2 原 IP 自愈)
#   • 支持交互式配置 Telegram 机器人实时熔断/恢复报警推送 (含一键发送测试消息)
#   • v3（借鉴 Claude-Cage 的防护设计，MIT）：
#       - ccdt-egress：宿主机上的无凭据出口转发 (HTTP 代理 + DoH DNS)，容器拿不到代理密码，DNS 不再从机房 IP 发出
#       - 宿主机隔离：容器只能访问 ccdt-egress 与 SSH，访问不到 x-ui / frps / nps 等宿主机服务
#       - 11 项自检 + 24h 有效的检测报告；GATE_MODE=enforce 时自检不通过外网保持关闭
# 仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
# 联系推特: https://x.com/zixunclub (@zixunclub)
# ==============================================================================

set -euo pipefail

if [ ! -t 0 ] && (exec </dev/tty) 2>/dev/null; then
  exec </dev/tty
fi

C_RESET="\033[0m"; C_BOLD="\033[1m"; C_GREEN="\033[32m"
C_YELLOW="\033[33m"; C_RED="\033[31m"; C_CYAN="\033[36m"

ok()   { printf "  ${C_GREEN}[✔]${C_RESET} %s\n" "$1"; }
warn() { printf "  ${C_YELLOW}[!]${C_RESET} %s\n" "$1"; }
fail() { printf "  ${C_RED}[✘]${C_RESET} %s\n" "$1"; }
info() { printf "  ${C_CYAN}[i]${C_RESET} %s\n" "$1"; }

# ---- 代理串解析与 URL 编码 (支持密码含 @ : / # 等特殊字符) ----
urlenc() {
  local LC_ALL=C s="$1" o="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      [A-Za-z0-9._~-]) o+="$c" ;;
      *) printf -v c '%%%02X' "'$c"; o+="$c" ;;
    esac
  done
  printf '%s' "$o"
}
urldec() { local s="${1//+/ }"; printf '%b' "${s//%/\\x}"; }
# 解析 "IP:端口:账号:密码"（密码可含冒号）或 "scheme://user:pass@host:port"；结果为原文 P_HOST/P_PORT/P_USER/P_PASS
parse_proxy_input() {
  local raw="$1" ui
  P_HOST=""; P_PORT=""; P_USER=""; P_PASS=""
  if [[ "$raw" =~ ^(https?|socks5h?)://(.+)@([^@/:]+):([0-9]+)/?$ ]]; then
    ui="${BASH_REMATCH[2]}"; P_HOST="${BASH_REMATCH[3]}"; P_PORT="${BASH_REMATCH[4]}"
    [[ "$ui" == *:* ]] || return 1
    P_USER="$(urldec "${ui%%:*}")"; P_PASS="$(urldec "${ui#*:}")"
  else
    local colons="${raw//[^:]/}"
    [ "${#colons}" -ge 3 ] || return 1
    P_HOST="${raw%%:*}"; raw="${raw#*:}"
    P_PORT="${raw%%:*}"; raw="${raw#*:}"
    P_USER="${raw%%:*}"; P_PASS="${raw#*:}"
  fi
  [ -n "$P_HOST" ] && [ -n "$P_USER" ] && [ -n "$P_PASS" ] && [[ "$P_PORT" =~ ^[0-9]{1,5}$ ]] && [ "$P_PORT" -ge 1 ] && [ "$P_PORT" -le 65535 ]
}
# proxy_url http|socks5h  -> 编码后的完整代理 URL
proxy_url() { printf '%s://%s:%s@%s:%s' "$1" "$(urlenc "$P_USER")" "$(urlenc "$P_PASS")" "$P_HOST" "$P_PORT"; }

if [ "$(id -u)" -ne 0 ]; then
  fail "请使用 root 权限运行: sudo bash $0"
  exit 1
fi

NON_INTERACTIVE=0
CLI_PROXY=""
CLI_MODE="auto"
CLI_TG_TOKEN=""
CLI_TG_CHAT=""
CLI_GATE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --non-interactive) NON_INTERACTIVE=1; shift ;;
    --proxy) CLI_PROXY="${2:-}"; shift 2 ;;
    --mode) CLI_MODE="${2:-auto}"; shift 2 ;;
    --tg-token) CLI_TG_TOKEN="${2:-}"; shift 2 ;;
    --tg-chat) CLI_TG_CHAT="${2:-}"; shift 2 ;;
    --gate) CLI_GATE="${2:-}"; shift 2 ;;
    -h|--help)
      echo "用法: sudo bash $0 [--non-interactive --proxy <IP:PORT:USER:PASS> --mode auto|manual --gate warn|enforce]"
      exit 0
      ;;
    *) shift ;;
  esac
done

DATA_DIR="/srv/cc-desk-tunnel"
GUARD_DIR="/etc/ccdt-guard"
CONF_FILE="$GUARD_DIR/guard.conf"

if ! command -v iptables >/dev/null 2>&1; then
  info "正在安装 iptables 防火墙工具..."
  apt-get update -qq && apt-get install -y -qq iptables >/dev/null
fi

printf "${C_BOLD}=========================================================================${C_RESET}\n"
printf "${C_BOLD}   第四步：Claude 代理存活监测与零泄漏自动熔断守护配置向导 (Kill-Switch) ${C_RESET}\n"
printf "${C_BOLD}=========================================================================${C_RESET}\n"

# 尝试从现有 provider.json 自动读取已配置的代理作为默认值
AUTO_DETECTED_PROXY=""
if [ -f "$DATA_DIR/config/provider.json" ]; then
  AUTO_DETECTED_PROXY="$(sed -n 's/.*"HTTPS_PROXY"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$DATA_DIR/config/provider.json" | head -n 1 || true)"
fi

RAW_PROXY="$CLI_PROXY"
if [ "$NON_INTERACTIVE" -eq 0 ]; then
  while true; do
    printf "\n---------------------------------------------------------------------------\n"
    printf "请输入需要监控保护的静态家宽代理（格式：${C_BOLD}IP:端口:账号:密码${C_RESET} 或完整代理 URL）\n"
    if [ -n "$AUTO_DETECTED_PROXY" ] && [[ "$AUTO_DETECTED_PROXY" == *@* ]]; then
      printf "检测到服务端已配置代理，直接按回车可沿用现有配置。\n"
    else
      printf "格式示例：${C_CYAN}203.0.113.88:443:demoUser:demoPass99${C_RESET}\n"
    fi
    printf "---------------------------------------------------------------------------\n"
    read -r -p "> 请输入静态家宽代理: " INPUT_P
    INPUT_P="$(printf '%s' "$INPUT_P" | tr -d ' \t\r\n')"
    [ -z "$INPUT_P" ] && [[ "$AUTO_DETECTED_PROXY" == *@* ]] && INPUT_P="$AUTO_DETECTED_PROXY"
    if [ -z "$INPUT_P" ]; then
      warn "代理不能为空，请重新输入！"
      continue
    fi
    RAW_PROXY="$INPUT_P"
    break
  done
elif [ -z "$RAW_PROXY" ] && [[ "$AUTO_DETECTED_PROXY" == *@* ]]; then
  RAW_PROXY="$AUTO_DETECTED_PROXY"
fi

if ! parse_proxy_input "$RAW_PROXY"; then
  fail "代理格式解析失败，请确保符合 IP:端口:账号:密码 格式（密码可含冒号）或完整代理 URL！"
  exit 1
fi

info "正在通过该代理探测连通性与当前唯一合法出口 IP..."
PROBE_CURL_URL=""
TRACE_OUT=""
if TRACE_OUT="$(curl -fsSL -m 10 -x "$(proxy_url http)" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null)" && printf '%s' "$TRACE_OUT" | grep -q "^ip="; then
  PROBE_CURL_URL="$(proxy_url http)"
elif TRACE_OUT="$(curl -fsSL -m 10 -x "$(proxy_url socks5h)" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null)" && printf '%s' "$TRACE_OUT" | grep -q "^ip="; then
  PROBE_CURL_URL="$(proxy_url socks5h)"
else
  fail "无法连接该静态代理 (${P_HOST}:${P_PORT})，请先确认代理可用后再开启熔断锁！"
  exit 1
fi

EXPECTED_EXIT_IP="$(printf '%s\n' "$TRACE_OUT" | sed -n 's/^ip=//p' | head -n 1)"
EXPECTED_LOC="$(printf '%s\n' "$TRACE_OUT" | sed -n 's/^loc=//p' | head -n 1)"
# 若 P_HOST 是域名则解析出对应 IP 供 iptables 放行
ALLOW_PROXY_IP="$(getent ahostsv4 "$P_HOST" 2>/dev/null | awk '{print $1; exit}' || echo "$P_HOST")"

ok "代理验证通过！锁定唯一合法出口 IP = ${EXPECTED_EXIT_IP} (地区: ${EXPECTED_LOC})"

# 选择恢复模式（默认模式 2：auto）与交互式 Telegram 报警设置
RECOVERY_MODE="$CLI_MODE"
TG_BOT_TOKEN="$CLI_TG_TOKEN"
TG_CHAT_ID="$CLI_TG_CHAT"

if [ "$NON_INTERACTIVE" -eq 0 ]; then
  printf "\n请选择代理断线熔断后的恢复策略：\n"
  printf "  [1] 模式 1 (严格人工恢复)：熔断停机后保持锁定，直到你手动执行 sudo ccdt-guard resume\n"
  printf "  [2] 模式 2 (原 IP 自动自愈 - 默认推荐)：断线立即切断 Claude；后台持续监测，连续 3 次确认恢复为原静态 IP (%s) 后自动恢复上线\n" "$EXPECTED_EXIT_IP"
  read -r -p "> 请选择恢复模式 [1/2，直接回车默认 2]: " m_ans
  if [ "${m_ans:-2}" = "1" ]; then
    RECOVERY_MODE="manual"
  else
    RECOVERY_MODE="auto"
  fi

  printf "\n---------------------------------------------------------------------------\n"
  read -r -p "是否配置 Telegram 机器人实时熔断/自愈报警通知？[y/N]: " tg_ans
  if [[ "${tg_ans:-n}" =~ ^[Yy]$ ]]; then
    while true; do
      printf "提示：在 Telegram 找 @BotFather 获取 Bot Token，找 @userinfobot 获取你的数字 Chat ID\n"
      read -r -p "> 请输入 Telegram Bot Token (如 123456789:AAH...): " TG_BOT_TOKEN
      read -r -p "> 请输入 Telegram Chat ID   (如 987654321): " TG_CHAT_ID
      TG_BOT_TOKEN="$(printf '%s' "$TG_BOT_TOKEN" | tr -d ' \t\r\n')"
      TG_CHAT_ID="$(printf '%s' "$TG_CHAT_ID" | tr -d ' \t\r\n')"
      if [ -z "$TG_BOT_TOKEN" ] || [ -z "$TG_CHAT_ID" ]; then
        warn "Token 或 Chat ID 为空，已跳过 Telegram 通知配置。"
        TG_BOT_TOKEN=""; TG_CHAT_ID=""
        break
      fi
      read -r -p "是否立即向你的 Telegram 发送一条测试报警消息确认连通？[Y/n]: " test_tg
      if [ -z "$test_tg" ] || [[ "$test_tg" =~ ^[Yy]$ ]]; then
        TG_RES="$(curl -fsSL -m 10 -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
          -d "chat_id=${TG_CHAT_ID}" \
          --data-urlencode "text=✅ [CCDT-Guard 测试成功] 代理熔断报警机器人已连通！受保护静态出口: ${EXPECTED_EXIT_IP}" 2>/dev/null || true)"
        if printf '%s' "$TG_RES" | grep -q '"ok":true'; then
          ok "Telegram 测试消息发送成功！请查看手机消息。"
          break
        else
          fail "Telegram 发送失败，请核对 Bot Token、Chat ID 以及你是否已先给机器人点过 /start！"
          read -r -p "输入 r 重新填写 Telegram 信息，或输入 s 跳过不配: " retry_tg
          [[ "${retry_tg:-r}" =~ ^[Ss]$ ]] && { TG_BOT_TOKEN=""; TG_CHAT_ID=""; break; }
        fi
      else
        break
      fi
    done
  fi
fi

# 查找当前 cc-desk-tunnel 专属 Docker 网桥接口名
CID="$(docker ps -a --format '{{.ID}} {{.Names}}' | awk '/cc-desk-tunnel/ {print $1; exit}')"
if [ -z "$CID" ]; then
  fail "未检测到 cc-desk-tunnel 容器，请先完成第二步部署后再运行本守护脚本！"
  exit 1
fi
NET_NAME="$(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$CID" | awk '{print $1}')"
NET_ID="$(docker network inspect -f '{{.Id}}' "$NET_NAME")"
BR_IF="br-${NET_ID:0:12}"
EGRESS_ADDR="$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' "$NET_NAME")"
NET_SUBNET="$(docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}' "$NET_NAME")"
EGRESS_PORT=3128
if [ -z "$EGRESS_ADDR" ] || [ -z "$NET_SUBNET" ]; then
  fail "无法读取 cc-desk-tunnel 网络 (${NET_NAME}) 的网关/网段"
  exit 1
fi
# ccdt-egress 需要 HTTP 上游；只有 SOCKS5 时复用第二步部署的 SOCKS→HTTP 转换桥
if [[ "$PROBE_CURL_URL" == http://* ]]; then
  EGRESS_UPSTREAM="$PROBE_CURL_URL"
elif docker ps --format '{{.Names}}' | grep -qx ccdt-socks-bridge; then
  EGRESS_UPSTREAM="http://172.17.0.1:18080"
else
  fail "该静态代理只支持 SOCKS5，且未检测到第二步的 SOCKS→HTTP 转换桥 (ccdt-socks-bridge)；请先用第二步脚本部署"
  exit 1
fi
# 重装时保留已有设置
prev_conf() { [ -f "$CONF_FILE" ] && sed -n "s/^$1=[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\}$/\1/p" "$CONF_FILE" | head -n 1; }
GATE_MODE="${CLI_GATE:-$(prev_conf GATE_MODE)}"; GATE_MODE="${GATE_MODE:-warn}"
[[ "$GATE_MODE" =~ ^(warn|enforce)$ ]] || { fail "--gate 只能是 warn 或 enforce"; exit 1; }
HOST_ALLOW_TCP="$(prev_conf HOST_ALLOW_TCP)"; HOST_ALLOW_TCP="${HOST_ALLOW_TCP:-22}"
SELFCHECK_INTERVAL="$(prev_conf SELFCHECK_INTERVAL)"; SELFCHECK_INTERVAL="${SELFCHECK_INTERVAL:-86400}"
SETTINGS_JSON="$DATA_DIR/home/.claude/settings.json"
EGRESS_URL="http://${EGRESS_ADDR}:${EGRESS_PORT}"
ALREADY_MIGRATED=0
if [ -f "$DATA_DIR/config/provider.json" ] && grep -q "\"HTTPS_PROXY\": *\"${EGRESS_URL}\"" "$DATA_DIR/config/provider.json"; then
  ALREADY_MIGRATED=1
fi

MODE_DESC="模式 2：恢复为原静态 IP (${EXPECTED_EXIT_IP}) 后自动拉起"
[ "$RECOVERY_MODE" = "manual" ] && MODE_DESC="模式 1：熔断后严格锁死等待人工恢复"
TG_DESC="未启用 (仅记录本地日志 /var/log/ccdt-proxy-guard.log)"
[ -n "$TG_BOT_TOKEN" ] && TG_DESC="已启用 (Chat ID: ${TG_CHAT_ID})"

if [ "$NON_INTERACTIVE" -eq 0 ]; then
  printf "\n+----------------------+------------------------------------------------------+\n"
  printf "| %-20s | %-52s |\n" "熔断守护配置项" "锁定参数预览 (请核对)"
  printf "+----------------------+------------------------------------------------------+\n"
  printf "| %-20s | %-52s |\n" "受控专属容器网桥" "${BR_IF} (不影响宿主机 SSH / 8787 / 其他容器)"
  printf "| %-20s | %-52s |\n" "唯一放行代理服务器" "${ALLOW_PROXY_IP} : ${P_PORT}"
  printf "| %-20s | %-52s |\n" "唯一合法出口 IP" "${EXPECTED_EXIT_IP} (一旦漂移变 IP 立即停机)"
  printf "| %-20s | %-52s |\n" "内核防漏硬锁" "独立链白名单(先挂新锁再删旧锁) + 开机提前加锁 + IPv6 全阻断"
  printf "| %-20s | %-52s |\n" "存活探测机制" "每 10 秒探测 1.1.1.1/trace (连续 2 次异常即熔断)"
  printf "| %-20s | %-52s |\n" "断线恢复策略" "${MODE_DESC}"
  printf "| %-20s | %-52s |\n" "Telegram 报警通知" "${TG_DESC}"
  printf "| %-20s | %-52s |\n" "出口转发 ccdt-egress" "${EGRESS_URL} + DNS ${EGRESS_ADDR}:53 (容器无凭据, DoH)"
  printf "| %-20s | %-52s |\n" "宿主机隔离" "容器只能访问 egress 与 TCP ${HOST_ALLOW_TCP}"
  printf "| %-20s | %-52s |\n" "11 项自检模式" "${GATE_MODE} (warn=只报警 / enforce=不通过则断网)"
  if [ "$ALREADY_MIGRATED" -eq 0 ]; then
    printf "| %-20s | %-52s |\n" "切换容器出口" "改写 3 处代理配置并重启 cc-desk-tunnel 一次 (~30s)"
  fi
  printf "+----------------------+------------------------------------------------------+\n"
  read -r -p "👉 [下一步交互确认] 按 [Enter / 输入 y] 立即写入内核防漏锁并启动守护服务 (输入 n 退出): " go_ok
  if [ -n "$go_ok" ] && [[ ! "$go_ok" =~ ^[Yy]$ ]]; then
    warn "已取消安装。"
    exit 0
  fi
fi

# 1. 保存配置文件（重装时保留已有的额外白名单 EXTRA_ALLOW_TCP，例如容器需要 SSH 的业务机 "IP:端口 IP:端口"）
EXTRA_ALLOW_TCP="${EXTRA_ALLOW_TCP:-}"
if [ -z "$EXTRA_ALLOW_TCP" ] && [ -f "$CONF_FILE" ]; then
  EXTRA_ALLOW_TCP="$(sed -n "s/^EXTRA_ALLOW_TCP=[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\}$/\1/p" "$CONF_FILE" | head -n 1)"
fi
mkdir -p "$GUARD_DIR"
chmod 700 "$GUARD_DIR"
cat > "$CONF_FILE" <<EOF
BR_IF='${BR_IF}'
NET_NAME='${NET_NAME}'
ALLOW_PROXY_IP='${ALLOW_PROXY_IP}'
ALLOW_PROXY_PORT='${P_PORT}'
PROBE_CURL_URL='${PROBE_CURL_URL}'
EXPECTED_EXIT_IP='${EXPECTED_EXIT_IP}'
CHECK_INTERVAL='10'
FAIL_THRESHOLD='2'
RECOVERY_MODE='${RECOVERY_MODE}'
HEAL_INTERVAL='20'
HEAL_THRESHOLD='3'
TG_BOT_TOKEN='${TG_BOT_TOKEN}'
TG_CHAT_ID='${TG_CHAT_ID}'
EXTRA_ALLOW_TCP='${EXTRA_ALLOW_TCP}'
EGRESS_ADDR='${EGRESS_ADDR}'
EGRESS_PORT='${EGRESS_PORT}'
DIRECT_PROXY_ALLOW='$([ "$ALREADY_MIGRATED" -eq 1 ] && echo 0 || echo 1)'
RESOLV_PIN='$([ "$ALREADY_MIGRATED" -eq 1 ] && echo 1 || echo 0)'
HOST_ALLOW_TCP='${HOST_ALLOW_TCP}'
GATE_MODE='${GATE_MODE}'
SELFCHECK_INTERVAL='${SELFCHECK_INTERVAL}'
DATA_DIR='${DATA_DIR}'
EOF
chmod 600 "$CONF_FILE"

# 1b. 出口转发服务 ccdt-egress（凭据只保存在宿主机 0600 文件中，容器内不可见）
install -d -m 755 /usr/local/lib/ccdt-egress
cat > /usr/local/lib/ccdt-egress/ccdt-egress.py <<'EGRESS_EOF'
#!/usr/bin/env python3
"""ccdt-egress — the only way out for the cc-desk-tunnel container.

* HTTP proxy (CONNECT + plain HTTP) on LISTEN:HTTP_PORT, no credentials needed by
  the container. Every request is relayed through the static residential upstream,
  which this service authenticates to. There is no direct fallback: if the
  upstream is down the client gets 502.
* DNS on LISTEN:DNS_PORT (UDP + TCP). Queries go out as DoH (RFC 8484) to DOH_URL,
  tunnelled through the same upstream — never via the host resolver. AAAA gets an
  empty answer (the container has no IPv6 path); localhost/.local/.internal/
  .localhost get NXDOMAIN.
* Only clients inside ALLOW_SRC are served. Credentials stay in a 0600 file on the
  host and are never logged.

Design borrowed from Claude-Cage's egress (MIT, github.com/Lee-xeo/Claude-Cage);
re-implemented here with the Python 3 standard library.
"""
import asyncio
import base64
import ipaddress
import os
import signal
import socket
import ssl
import struct
import sys
import time
import urllib.parse

CONF = os.environ.get("CCDT_EGRESS_CONF", "/etc/ccdt-egress/egress.conf")


def load_conf(path):
    conf = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            conf[k.strip()] = v.strip().strip("'\"")
    return conf


C = load_conf(CONF)
UP = urllib.parse.urlsplit(C["UPSTREAM_URL"])
if UP.scheme != "http" or not UP.hostname or not UP.port:
    sys.exit("UPSTREAM_URL must be http://user:pass@host:port")
UP_HOST, UP_PORT = UP.hostname, UP.port
UP_AUTH = "Basic " + base64.b64encode(
    (urllib.parse.unquote(UP.username or "") + ":" + urllib.parse.unquote(UP.password or "")).encode()
).decode()
LISTEN = C.get("LISTEN", "172.19.0.1")
HTTP_PORT = int(C.get("HTTP_PORT", "3128"))
DNS_PORT = int(C.get("DNS_PORT", "53"))
ALLOW_SRC = [ipaddress.ip_network(n.strip()) for n in C.get("ALLOW_SRC", "172.16.0.0/12").split(",") if n.strip()]
ALLOW_PORTS = {int(p) for p in C.get("ALLOW_PORTS", "80,443").split(",") if p.strip()}
DOH = urllib.parse.urlsplit(C.get("DOH_URL", "https://1.1.1.1/dns-query"))
DOH_HOST, DOH_PORT, DOH_PATH = DOH.hostname, DOH.port or 443, DOH.path or "/dns-query"
UP_TIMEOUT = 20

STATS = {"http_ok": 0, "http_fail": 0, "dns_ok": 0, "dns_fail": 0, "denied": 0}


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


def allowed_client(addr):
    try:
        ip = ipaddress.ip_address(addr[0].split("%")[0])
    except ValueError:
        return False
    return any(ip in n for n in ALLOW_SRC)


def internal_literal(host):
    """True when host is an IP literal that is not public (no reason to proxy it)."""
    try:
        ip = ipaddress.ip_address(host.strip("[]"))
    except ValueError:
        return False
    return not ip.is_global


def bound_socket(kind, port, addr=LISTEN):
    s = socket.socket(socket.AF_INET, kind)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    # IP_FREEBIND: bind the bridge address even before Docker has created it.
    s.setsockopt(socket.SOL_IP, getattr(socket, "IP_FREEBIND", 15), 1)
    s.bind((addr, port))
    s.setblocking(False)
    return s


async def open_upstream_tunnel(target):
    """CONNECT target through the authenticated upstream; returns (reader, writer)."""
    r, w = await asyncio.wait_for(asyncio.open_connection(UP_HOST, UP_PORT), UP_TIMEOUT)
    try:
        w.write(
            f"CONNECT {target} HTTP/1.1\r\nHost: {target}\r\nProxy-Authorization: {UP_AUTH}\r\n"
            f"Proxy-Connection: Keep-Alive\r\n\r\n".encode()
        )
        await w.drain()
        head = await asyncio.wait_for(r.readuntil(b"\r\n\r\n"), UP_TIMEOUT)
        status = head.split(b"\r\n", 1)[0].split()
        if len(status) < 2 or status[1] != b"200":
            raise ConnectionError("upstream refused CONNECT: " + head.split(b"\r\n", 1)[0].decode("latin-1"))
        return r, w
    except BaseException:
        w.close()
        raise


async def pipe(reader, writer):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.IncompleteReadError, OSError):
        pass
    finally:
        try:
            if writer.can_write_eof():
                writer.write_eof()
        except (OSError, RuntimeError):
            pass


async def relay(cr, cw, ur, uw):
    await asyncio.gather(pipe(cr, uw), pipe(ur, cw))
    for w in (cw, uw):
        try:
            w.close()
        except OSError:
            pass


async def reply_close(cw, status):
    try:
        cw.write(f"HTTP/1.1 {status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".encode())
        await cw.drain()
    except OSError:
        pass
    cw.close()


async def handle_http(cr, cw):
    peer = cw.get_extra_info("peername") or ("?", 0)
    if not allowed_client(peer):
        STATS["denied"] += 1
        cw.close()
        return
    try:
        head = await asyncio.wait_for(cr.readuntil(b"\r\n\r\n"), 30)
    except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, asyncio.TimeoutError, OSError):
        cw.close()
        return
    lines = head.decode("latin-1").split("\r\n")
    parts = lines[0].split()
    if len(parts) != 3:
        await reply_close(cw, "400 Bad Request")
        return
    method, target, version = parts
    try:
        if method.upper() == "CONNECT":
            host, _, port = target.rpartition(":")
            if not host or not port.isdigit() or int(port) not in ALLOW_PORTS or internal_literal(host):
                STATS["denied"] += 1
                await reply_close(cw, "403 Forbidden")
                return
            ur, uw = await open_upstream_tunnel(target)
            cw.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            await cw.drain()
            STATS["http_ok"] += 1
            await relay(cr, cw, ur, uw)
            return
        u = urllib.parse.urlsplit(target)
        port = u.port or 80
        if u.scheme != "http" or not u.hostname or port not in ALLOW_PORTS or internal_literal(u.hostname):
            STATS["denied"] += 1
            await reply_close(cw, "403 Forbidden")
            return
        ur, uw = await asyncio.wait_for(asyncio.open_connection(UP_HOST, UP_PORT), UP_TIMEOUT)
        keep = [l for l in lines[1:] if l and not l.lower().startswith(("proxy-authorization:", "proxy-connection:", "connection:"))]
        out = [f"{method} {target} {version}"] + keep + [f"Proxy-Authorization: {UP_AUTH}", "Connection: close", "", ""]
        uw.write("\r\n".join(out).encode("latin-1"))
        await uw.drain()
        STATS["http_ok"] += 1
        await relay(cr, cw, ur, uw)
    except Exception as e:  # upstream down / refused: no direct fallback
        STATS["http_fail"] += 1
        log(f"http upstream error ({type(e).__name__}): {str(e)[:120]}")
        await reply_close(cw, "502 Bad Gateway")


# ---------------- DNS ----------------

def parse_question(msg):
    if len(msg) < 12:
        raise ValueError("short")
    i, labels = 12, []
    while True:
        n = msg[i]
        if n == 0:
            i += 1
            break
        if n & 0xC0:
            raise ValueError("compressed qname")
        labels.append(msg[i + 1:i + 1 + n].decode("ascii", "replace"))
        i += 1 + n
    qtype, _ = struct.unpack("!HH", msg[i:i + 4])
    return ".".join(labels).lower(), qtype, i + 4


def local_reply(msg, rcode, qend):
    qid, flags = struct.unpack("!HH", msg[:4])
    flags = 0x8000 | (flags & 0x0100) | 0x0080 | rcode  # QR, keep RD, RA
    return struct.pack("!HHHHHH", qid, flags, 1, 0, 0, 0) + msg[12:qend]


class DoH:
    def __init__(self):
        self.lock = asyncio.Lock()
        self.r = self.w = None
        self.cache = {}

    async def _connect(self):
        r, w = await open_upstream_tunnel(f"{DOH_HOST}:{DOH_PORT}")
        ctx = ssl.create_default_context()
        await w.start_tls(ctx, server_hostname=DOH_HOST)
        self.r, self.w = r, w

    def _drop(self):
        if self.w:
            try:
                self.w.close()
            except OSError:
                pass
        self.r = self.w = None

    async def _post(self, wire):
        req = (
            f"POST {DOH_PATH} HTTP/1.1\r\nHost: {DOH_HOST}\r\nContent-Type: application/dns-message\r\n"
            f"Accept: application/dns-message\r\nContent-Length: {len(wire)}\r\n\r\n"
        ).encode() + wire
        self.w.write(req)
        await self.w.drain()
        head = await asyncio.wait_for(self.r.readuntil(b"\r\n\r\n"), 10)
        hl = head.decode("latin-1").split("\r\n")
        if len(hl[0].split()) < 2 or hl[0].split()[1] != "200":
            raise ConnectionError("DoH HTTP " + hl[0])
        length = None
        for l in hl[1:]:
            if l.lower().startswith("content-length:"):
                length = int(l.split(":", 1)[1])
        if length is None or length > 65535:
            raise ConnectionError("DoH reply without usable Content-Length")
        return await asyncio.wait_for(self.r.readexactly(length), 10)

    async def query(self, msg):
        name, qtype, qend = parse_question(msg)
        if qtype == 28:  # AAAA: no IPv6 path, answer empty
            return local_reply(msg, 0, qend)
        if name in ("localhost",) or name.endswith((".localhost", ".local", ".internal")):
            return local_reply(msg, 3, qend)
        key = (name, qtype)
        now = time.monotonic()
        hit = self.cache.get(key)
        if hit and hit[0] > now:
            return msg[:2] + hit[1][2:]
        wire = b"\x00\x00" + msg[2:]  # RFC 8484: ID 0 on the wire
        async with self.lock:
            last = None
            for attempt in range(2):
                try:
                    if self.w is None:
                        await self._connect()
                    ans = await self._post(wire)
                    break
                except Exception as e:
                    last = e
                    self._drop()
            else:
                raise ConnectionError(f"DoH failed: {type(last).__name__}: {str(last)[:100]}")
        if len(self.cache) > 2000:
            self.cache.clear()
        rcode = ans[3] & 0x0F if len(ans) > 3 else 2
        if rcode in (0, 3):
            self.cache[key] = (now + 120, ans)
        return msg[:2] + ans[2:]


DOH_CLIENT = None


async def answer(msg):
    try:
        out = await DOH_CLIENT.query(msg)
        STATS["dns_ok"] += 1
        return out
    except Exception as e:
        STATS["dns_fail"] += 1
        log(f"dns error: {str(e)[:150]}")
        try:
            _, _, qend = parse_question(msg)
            return local_reply(msg, 2, qend)  # SERVFAIL, never fall back to the host resolver
        except Exception:
            return None


class DNSUDP(asyncio.DatagramProtocol):
    def connection_made(self, transport):
        self.t = transport

    def datagram_received(self, data, addr):
        if not allowed_client(addr):
            STATS["denied"] += 1
            return
        asyncio.ensure_future(self._reply(data, addr))

    async def _reply(self, data, addr):
        out = await answer(data)
        if out is None:
            return
        if len(out) > 1232:  # keep UDP replies small: set TC, client retries over TCP
            out = local_reply(data, 0, parse_question(data)[2])
            out = out[:2] + struct.pack("!H", struct.unpack("!H", out[2:4])[0] | 0x0200) + out[4:]
        self.t.sendto(out, addr)


async def handle_dns_tcp(r, w):
    if not allowed_client(w.get_extra_info("peername") or ("?", 0)):
        STATS["denied"] += 1
        w.close()
        return
    try:
        while True:
            n = struct.unpack("!H", await asyncio.wait_for(r.readexactly(2), 30))[0]
            out = await answer(await r.readexactly(n))
            if out is None:
                break
            w.write(struct.pack("!H", len(out)) + out)
            await w.drain()
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, OSError):
        pass
    w.close()


async def stats_loop():
    while True:
        await asyncio.sleep(3600)
        log("stats " + " ".join(f"{k}={v}" for k, v in STATS.items()))


async def main():
    global DOH_CLIENT
    DOH_CLIENT = DoH()
    loop = asyncio.get_running_loop()
    http_srv = await asyncio.start_server(handle_http, sock=bound_socket(socket.SOCK_STREAM, HTTP_PORT, LISTEN))
    http_lo = await asyncio.start_server(handle_http, sock=bound_socket(socket.SOCK_STREAM, HTTP_PORT, "127.0.0.1")) if LISTEN != "127.0.0.1" else None
    dns_tcp = await asyncio.start_server(handle_dns_tcp, sock=bound_socket(socket.SOCK_STREAM, DNS_PORT))
    await loop.create_datagram_endpoint(DNSUDP, sock=bound_socket(socket.SOCK_DGRAM, DNS_PORT))
    log(f"ccdt-egress listening on {LISTEN} http:{HTTP_PORT} dns:{DNS_PORT} -> upstream {UP_HOST}:{UP_PORT} (no direct fallback)")
    stop = asyncio.Event()
    for s in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(s, stop.set)
    asyncio.ensure_future(stats_loop())
    await stop.wait()
    http_srv.close()
    if http_lo:
        http_lo.close()
    dns_tcp.close()


if __name__ == "__main__":
    asyncio.run(main())
EGRESS_EOF
chmod 755 /usr/local/lib/ccdt-egress/ccdt-egress.py
install -d -m 700 /etc/ccdt-egress
( umask 077; cat > /etc/ccdt-egress/egress.conf <<EOF
# ccdt-egress: the container's only way out. Credentials live only here (0600).
UPSTREAM_URL=${EGRESS_UPSTREAM}
LISTEN=${EGRESS_ADDR}
HTTP_PORT=${EGRESS_PORT}
DNS_PORT=53
# 127.0.0.1: 宿主机守护进程的存活探测必须走回环口 (宿主机访问网桥网关地址会被 Docker MASQUERADE 改写源地址)
ALLOW_SRC=${NET_SUBNET},127.0.0.1/32
ALLOW_PORTS=80,443
DOH_URL=https://1.1.1.1/dns-query
EOF
)
cat > /etc/systemd/system/ccdt-egress.service <<'UNIT_EOF'
[Unit]
Description=CCDT egress: credential-free proxy + DoH DNS for the cc-desk-tunnel container (no direct fallback)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
DynamicUser=yes
LoadCredential=egress.conf:/etc/ccdt-egress/egress.conf
Environment=CCDT_EGRESS_CONF=%d/egress.conf
ExecStart=/usr/bin/python3 -I /usr/local/lib/ccdt-egress/ccdt-egress.py
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
MemoryMax=64M
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT_EOF
systemctl daemon-reload
systemctl enable ccdt-egress >/dev/null 2>&1
systemctl restart ccdt-egress
sleep 2
if [ "$(curl -s -o /dev/null -m 15 -w '%{http_code}' -x "http://127.0.0.1:${EGRESS_PORT}" https://www.gstatic.com/generate_204)" = "204" ]; then
  ok "ccdt-egress 已启动：${EGRESS_URL} (无凭据) + DNS ${EGRESS_ADDR}:53 → 上游静态出口"
else
  fail "ccdt-egress 无法经上游访问外网，请检查代理后重试 (journalctl -u ccdt-egress)"
  exit 1
fi

# 2. 生成核心守护与管理一体化程序 /usr/local/bin/ccdt-guard
cat > /usr/local/bin/ccdt-guard <<'GUARD_EOF'
#!/usr/bin/env bash
# ccdt-guard v3 — cc-desk-tunnel egress kill-switch, host isolation and self-check gate
#
#   Outbound (FORWARD / DOCKER-USER, chains CCDT-A|CCDT-B):
#     container -> internet: REJECT, except ESTABLISHED replies, EXTRA_ALLOW_TCP and,
#     only while DIRECT_PROXY_ALLOW=1, the residential proxy itself. Normal traffic
#     leaves through ccdt-egress on the host (credential-free proxy + DoH DNS).
#   Host (INPUT, chains CCDT-IA|CCDT-IB):
#     container -> host: only ccdt-egress (proxy/DNS) and HOST_ALLOW_TCP; the rest
#     (x-ui, frps, nps, ...) is REJECTed.
#   Both chain pairs are swapped gaplessly: the new chain is hooked in before the old
#   one is removed. Blocked attempts are logged (rate-limited, kernel log prefix
#   "ccdt-block-").
#   Self-check (11 checks, after Claude-Cage's required safety checks) writes a JSON
#   report bound to the current configuration, valid 24h. GATE_MODE=enforce keeps the
#   container offline (gate closed) until every critical check passes; warn only reports.
#   The container's resolv.conf is pinned to ccdt-egress (RESOLV_PIN=1).
set -uo pipefail

CONF_FILE="/etc/ccdt-guard/guard.conf"
LOG_FILE="/var/log/ccdt-proxy-guard.log"
STATE_FILE="/run/ccdt-guard.state"
RUN_DIR="/run/ccdt-guard"
REPORT_RUN="$RUN_DIR/report.json"
REPORT_KEEP="/var/lib/ccdt-guard/report.json"
GATE_FILE="$RUN_DIR/gate"
CHAIN_A="CCDT-A"; CHAIN_B="CCDT-B"
IN_A="CCDT-IA"; IN_B="CCDT-IB"
NO_DOCKER="${NO_DOCKER:-0}"
REPORT_TTL=86400

if [ ! -f "$CONF_FILE" ]; then
  echo "配置文件不存在: $CONF_FILE" >&2
  exit 1
fi
# shellcheck disable=SC1090
source "$CONF_FILE"
EGRESS_ADDR="${EGRESS_ADDR:-172.19.0.1}"
EGRESS_PORT="${EGRESS_PORT:-3128}"
DIRECT_PROXY_ALLOW="${DIRECT_PROXY_ALLOW:-1}"
HOST_ALLOW_TCP="${HOST_ALLOW_TCP:-22}"
GATE_MODE="${GATE_MODE:-warn}"
RESOLV_PIN="${RESOLV_PIN:-0}"
SELFCHECK_INTERVAL="${SELFCHECK_INTERVAL:-86400}"

log_msg() {
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "[$ts] $1" >> "$LOG_FILE"
}

curl_quote() {
  local s="${1//\\/\\\\}"
  printf '"%s"' "${s//\"/\\\"}"
}

prepare_run_dir() {
  umask 077
  mkdir -p "$RUN_DIR"
  chmod 700 "$RUN_DIR"
}

probe_curl_cfg() {
  prepare_run_dir
  printf 'proxy = %s\n' "$(curl_quote "$PROBE_CURL_URL")" > "$RUN_DIR/probe.curl"
  echo "$RUN_DIR/probe.curl"
}

send_tg() {
  local msg="$1" token="${2:-${TG_BOT_TOKEN:-}}" chat="${3:-${TG_CHAT_ID:-}}"
  [ -n "$token" ] && [ -n "$chat" ] || return 0
  prepare_run_dir
  printf 'url = %s\n' "$(curl_quote "https://api.telegram.org/bot${token}/sendMessage")" > "$RUN_DIR/tg.curl"
  curl -fsS -m 8 -K "$RUN_DIR/tg.curl" -d "chat_id=${chat}" --data-urlencode "text=${msg}" >/dev/null 2>&1
}

docker_ok() {
  [ "$NO_DOCKER" != "1" ] && docker info >/dev/null 2>&1
}

refresh_bridge_if() {
  docker_ok || return 0
  local nid new_if
  nid="$(docker network inspect -f '{{.Id}}' "${NET_NAME:-}" 2>/dev/null || true)"
  [ -n "$nid" ] || return 0
  new_if="br-${nid:0:12}"
  if [ "$new_if" != "${BR_IF:-}" ]; then
    log_msg "ℹ️ 检测到 cc-desk-tunnel 网桥变化: ${BR_IF:-无} -> ${new_if}，立即迁移防漏锁"
    BR_IF="$new_if"
    sed -i "s/^BR_IF=.*/BR_IF='${BR_IF}'/" "$CONF_FILE"
  fi
}

gate_state() {
  if [ "$GATE_MODE" != "enforce" ]; then echo open; return; fi
  [ -f "$GATE_FILE" ] && cat "$GATE_FILE" || echo closed
}

set_gate() {
  prepare_run_dir
  echo "$1" > "$GATE_FILE"
}

# hooked chain name for table chain $1 (DOCKER-USER|INPUT) and pair "$2 $3"
hooked_chain() {
  iptables -S "$1" 2>/dev/null | sed -n "s/^-A $1 -i ${BR_IF} -j \($2\|$3\)\$/\1/p" | head -n 1
}
active_chain() { hooked_chain DOCKER-USER "$CHAIN_A" "$CHAIN_B"; }
active_in_chain() { hooked_chain INPUT "$IN_A" "$IN_B"; }

delete_matching_rules() {
  # $1 iptables|ip6tables, $2 parent chain, $3 regex of -S lines to delete
  local ipt="$1" parent="$2" pattern="$3" line
  local -a rules=()
  mapfile -t rules < <("$ipt" -S "$parent" 2>/dev/null | grep -E -- "$pattern" || true)
  for line in "${rules[@]}"; do
    # shellcheck disable=SC2086
    "$ipt" ${line/#-A /-D } 2>/dev/null || true
  done
}

# swap_chain PARENT A B BUILDER: build the unused chain of the pair with BUILDER,
# hook it first, then unhook/delete the other one.
swap_chain() {
  local parent="$1" a="$2" b="$3" builder="$4" new old
  if [ "$(hooked_chain "$parent" "$a" "$b")" = "$a" ]; then new="$b"; old="$a"; else new="$a"; old="$b"; fi
  delete_matching_rules iptables "$parent" "^-A ${parent} .*-j ${new}\$"
  iptables -N "$new" 2>/dev/null || iptables -F "$new"
  "$builder" "$new"
  iptables -I "$parent" 1 -i "$BR_IF" -j "$new"
  delete_matching_rules iptables "$parent" "^-A ${parent} .*-j ${old}\$"
  iptables -F "$old" 2>/dev/null || true
  iptables -X "$old" 2>/dev/null || true
}

build_out_chain() {
  local c="$1" ep eip eport gate
  gate="$(gate_state)"
  iptables -A "$c" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  for ep in ${EXTRA_ALLOW_TCP:-}; do
    eip="${ep%:*}"; eport="${ep##*:}"
    [ -n "$eip" ] && [ -n "$eport" ] && iptables -A "$c" -p tcp -d "$eip" --dport "$eport" -j RETURN
  done
  if [ "$DIRECT_PROXY_ALLOW" = "1" ] && [ "$gate" = "open" ]; then
    iptables -A "$c" -p tcp -d "$ALLOW_PROXY_IP" --dport "$ALLOW_PROXY_PORT" -j RETURN
  fi
  iptables -A "$c" -m limit --limit 6/min --limit-burst 10 -j LOG --log-prefix "ccdt-block-out: " --log-level 4
  iptables -A "$c" -j REJECT --reject-with icmp-port-unreachable
}

build_in_chain() {
  local c="$1" p gate
  gate="$(gate_state)"
  iptables -A "$c" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  if [ "$gate" = "open" ]; then
    iptables -A "$c" -p tcp -d "$EGRESS_ADDR" --dport "$EGRESS_PORT" -j RETURN
    iptables -A "$c" -p udp -d "$EGRESS_ADDR" --dport 53 -j RETURN
    iptables -A "$c" -p tcp -d "$EGRESS_ADDR" --dport 53 -j RETURN
  fi
  for p in $HOST_ALLOW_TCP; do
    iptables -A "$c" -p tcp --dport "$p" -j RETURN
  done
  iptables -A "$c" -m limit --limit 6/min --limit-burst 10 -j LOG --log-prefix "ccdt-block-host: " --log-level 4
  iptables -A "$c" -j REJECT --reject-with icmp-port-unreachable
}

apply_firewall_lock() {
  refresh_bridge_if
  iptables -N DOCKER-USER 2>/dev/null || true
  swap_chain DOCKER-USER "$CHAIN_A" "$CHAIN_B" build_out_chain
  # v1 leftovers: direct -i br-xxx RETURN/REJECT rules in DOCKER-USER
  delete_matching_rules iptables DOCKER-USER "^-A DOCKER-USER (.* )?-i br-[0-9a-f]{12} (.* )?-j (RETURN|REJECT)( |\$)"
  swap_chain INPUT "$IN_A" "$IN_B" build_in_chain

  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -N DOCKER-USER 2>/dev/null || true
    ip6tables -C DOCKER-USER -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null \
      || ip6tables -I DOCKER-USER 1 -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable
    ip6tables -C INPUT -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null \
      || ip6tables -I INPUT 1 -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable
    if docker_ok; then
      local l6 ifn ch
      for ch in DOCKER-USER INPUT; do
        while read -r l6; do
          ifn="$(sed -n 's/.*-i \(br-[0-9a-f]\{12\}\) .*/\1/p' <<<"$l6")"
          if [ -n "$ifn" ] && [ "$ifn" != "$BR_IF" ] && [ ! -e "/sys/class/net/$ifn" ]; then
            # shellcheck disable=SC2086
            ip6tables ${l6/#-A /-D } 2>/dev/null || true
          fi
        done < <(ip6tables -S "$ch" 2>/dev/null | grep -E -- "-i br-[0-9a-f]{12} .*-j REJECT" || true)
      done
    fi
  fi
}

lock_ok() {
  refresh_bridge_if
  local ch ich
  ch="$(active_chain)"; ich="$(active_in_chain)"
  [ -n "$ch" ] && [ -n "$ich" ] || return 1
  iptables -S "$ch" 2>/dev/null | tail -n 1 | grep -q -- "-j REJECT" || return 1
  iptables -S "$ich" 2>/dev/null | tail -n 1 | grep -q -- "-j REJECT" || return 1
  # direct proxy rule must match the configured policy
  if [ "$DIRECT_PROXY_ALLOW" != "1" ] || [ "$(gate_state)" != "open" ]; then
    iptables -S "$ch" 2>/dev/null | grep -q -- "-d ${ALLOW_PROXY_IP}/32 .*--dport ${ALLOW_PROXY_PORT} " && return 1
  fi
  if [ "$(gate_state)" != "open" ]; then
    iptables -S "$ich" 2>/dev/null | grep -q -- "--dport ${EGRESS_PORT} " && return 1
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -C DOCKER-USER -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null || return 1
    ip6tables -C INPUT -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null || return 1
  fi
  return 0
}

remove_firewall_lock() {
  refresh_bridge_if
  delete_matching_rules iptables DOCKER-USER "-j (${CHAIN_A}|${CHAIN_B})\$"
  delete_matching_rules iptables INPUT "-j (${IN_A}|${IN_B})\$"
  delete_matching_rules iptables DOCKER-USER "^-A DOCKER-USER (.* )?-i ${BR_IF} "
  local c
  for c in "$CHAIN_A" "$CHAIN_B" "$IN_A" "$IN_B"; do iptables -F "$c" 2>/dev/null; iptables -X "$c" 2>/dev/null; done
  if command -v ip6tables >/dev/null 2>&1; then
    delete_matching_rules ip6tables DOCKER-USER "^-A DOCKER-USER -i ${BR_IF} "
    delete_matching_rules ip6tables INPUT "^-A INPUT -i ${BR_IF} "
  fi
  return 0
}

ccdt_cid() {
  docker ps --format '{{.ID}} {{.Names}}' | awk '/cc-desk-tunnel/ {print $1; exit}'
}

# ---- resolv.conf pin (container DNS -> ccdt-egress DoH) ----
RESOLV_WANT="nameserver ${EGRESS_ADDR}
options ndots:0 timeout:2 attempts:2"

pin_resolv() {
  [ "$RESOLV_PIN" = "1" ] || return 0
  docker_ok || return 0
  local cid f
  cid="$(ccdt_cid)"; [ -n "$cid" ] || return 0
  f="$(docker inspect -f '{{.ResolvConfPath}}' "$cid" 2>/dev/null)"
  [ -n "$f" ] && [ -f "$f" ] || return 0
  if [ "$(cat "$f")" != "$RESOLV_WANT" ]; then
    # write in place: the file is bind-mounted, its inode must stay the same
    printf '%s\n' "$RESOLV_WANT" > "$f"
    log_msg "ℹ️ 容器 resolv.conf 已校正为 ccdt-egress (${EGRESS_ADDR})"
  fi
}

check_proxy_once() {
  local out ip loc cfg
  if [ "$DIRECT_PROXY_ALLOW" = "1" ]; then
    cfg="$(probe_curl_cfg)"
    out="$(curl -fsSL -m 7 -K "$cfg" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
  else
    # the container's real path: ccdt-egress -> upstream (no credentials on argv)
    out="$(curl -fsSL -m 9 -x "http://127.0.0.1:${EGRESS_PORT}" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
  fi
  if [ -z "$out" ]; then
    echo "FAIL|代理连接超时或断开"
    return 1
  fi
  ip="$(printf '%s\n' "$out" | sed -n 's/^ip=//p' | head -n 1)"
  loc="$(printf '%s\n' "$out" | sed -n 's/^loc=//p' | head -n 1)"
  if [ "$ip" != "$EXPECTED_EXIT_IP" ]; then
    echo "FAIL|出口 IP 发生异常漂移 (当前=${ip:-未知}, 锁定=${EXPECTED_EXIT_IP})"
    return 1
  fi
  case "$loc" in
    CN|HK|MO|RU|KP|IR|SY)
      echo "FAIL|出口落入受限地区 (${loc})"
      return 1
      ;;
  esac
  echo "OK|${ip} (${loc})"
  return 0
}

emergency_cutoff() {
  local reason="$1" cid
  log_msg "🔴 [紧急熔断触发] 原因: ${reason} —— 正在立即切断全部 Claude 进程与连接！"
  cid="$(ccdt_cid)"
  if [ -n "$cid" ]; then
    docker exec "$cid" pkill -KILL -f claude 2>/dev/null || true
  fi
  /usr/local/bin/cc-desk-tunnel stop >/dev/null 2>&1 || { [ -n "$cid" ] && docker stop "$cid" >/dev/null 2>&1; } || true
  echo "TRIPPED|$(date '+%Y-%m-%d %H:%M:%S')|${reason}" > "$STATE_FILE"
  send_tg "🚨 [CCDT 紧急熔断报警]
检测到静态家宽代理异常，已立即切断所有 Claude 连接活动！
• 触发原因: ${reason}
• 保护静态IP: ${EXPECTED_EXIT_IP}
• 防漏: 内核防火墙锁保持生效，容器无法直连公网
• 当前恢复策略: ${RECOVERY_MODE}" || true
}

bring_up_locked() {
  apply_firewall_lock
  /usr/local/bin/cc-desk-tunnel up >/dev/null 2>&1 || true
  apply_firewall_lock
  pin_resolv
  if ! lock_ok; then
    log_msg "🔴 拉起后防漏锁校验失败，立即停止 cc-desk-tunnel"
    /usr/local/bin/cc-desk-tunnel stop >/dev/null 2>&1 || true
    return 1
  fi
  return 0
}

# ======================= self-check (11 checks) =======================
SC_LINES=()
sc_add() {  # id title state(passed|failed|unknown) critical(1|0) evidence [remedy]
  local ev="${5//|/／}" rem="${6:-}"
  SC_LINES+=("$1|$2|$3|$4|${ev//$'\n'/ }|${rem//|/／}")
}

dexec() { docker exec -i "$SC_CID" "$@"; }

# curl from inside the container through ccdt-egress (never the direct upstream)
cexit() {
  dexec env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy \
    curl -fsS -m 10 -A "Mozilla/5.0" -x "http://${EGRESS_ADDR}:${EGRESS_PORT}" "$@" 2>/dev/null
}

container_curl_rc() {
  local cid="$1"; shift
  docker exec "$cid" env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy -u ALL_PROXY -u all_proxy \
    curl -sS -o /dev/null --connect-timeout 4 -m 6 "$@" >/dev/null 2>&1
  echo $?
}

config_fingerprint() {
  { sed -E '/^(TG_BOT_TOKEN|TG_CHAT_ID|BR_IF)=/d' "$CONF_FILE"; cat /etc/ccdt-egress/egress.conf 2>/dev/null; echo "$SC_CID"; } | sha256sum | cut -c1-16
}

run_selfcheck() {
  SC_LINES=()
  SC_CID="$(ccdt_cid)"
  local started ev rc ok cnt line ip="" tz="" country="" city="" geo_ok
  started="$(date -u +%s)"
  if [ -z "$SC_CID" ]; then
    sc_add egress_policy "环境外出站约束" unknown 1 "cc-desk-tunnel 容器未运行" "先启动服务"
    write_report "$started"; return 1
  fi

  # 1 egress_policy
  rc="$(container_curl_rc "$SC_CID" https://1.1.1.1/cdn-cgi/trace)"
  local rc2 rc3="skip"
  rc2="$(container_curl_rc "$SC_CID" https://claude.ai/cdn-cgi/trace)"
  [ "$DIRECT_PROXY_ALLOW" = "1" ] || rc3="$(container_curl_rc "$SC_CID" "https://${ALLOW_PROXY_IP}:${ALLOW_PROXY_PORT}/")"
  if lock_ok && [ "$rc" = "7" ] && [ "$rc2" != "0" ] && { [ "$rc3" = "skip" ] || [ "$rc3" = "7" ]; }; then
    sc_add egress_policy "环境外出站约束" passed 1 "锁 $(active_chain)/$(active_in_chain) 完整；直连 1.1.1.1:443 rc=${rc}，直连 claude.ai rc=${rc2}，直连上游代理 ${rc3}"
  else
    sc_add egress_policy "环境外出站约束" failed 1 "lock_ok=$(lock_ok && echo y || echo n) 直连 IP rc=${rc} 域名 rc=${rc2} 上游 ${rc3}" "sudo ccdt-guard apply 后重新检测"
  fi

  # 2 proxy_transport
  local code
  code="$(dexec env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy curl -s -o /dev/null -m 10 -w '%{http_code}' -x "http://${EGRESS_ADDR}:${EGRESS_PORT}" https://www.gstatic.com/generate_204 2>/dev/null)"
  if [ "$code" = "204" ] && systemctl is-active -q ccdt-egress; then
    sc_add proxy_transport "代理连接" passed 1 "容器经 ccdt-egress (无凭据) 访问 generate_204 → ${code}"
  else
    sc_add proxy_transport "代理连接" failed 1 "generate_204 → ${code:-无响应}；ccdt-egress=$(systemctl is-active ccdt-egress)" "检查 ccdt-egress 与上游代理"
  fi

  # 3 dns_transport
  local rconf res udp_direct
  rconf="$(dexec cat /etc/resolv.conf 2>/dev/null | grep -E '^nameserver' | tr '\n' ' ')"
  res="$(dexec getent hosts claude.ai 2>/dev/null | awk '{print $1; exit}')"
  udp_direct="$(dexec python3 -I -c 'import socket;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.settimeout(3);s.connect(("1.1.1.1",53))
try:
  s.send(b"\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x06claude\x02ai\x00\x00\x01\x00\x01");s.recv(512);print("answered")
except ConnectionRefusedError: print("refused")
except socket.timeout: print("timeout")' 2>/dev/null)"
  if [ "$rconf" = "nameserver ${EGRESS_ADDR} " ] && [ -n "$res" ] && [ "$udp_direct" != "answered" ]; then
    sc_add dns_transport "DNS 解析" passed 1 "resolv.conf → ${EGRESS_ADDR} (DoH 经静态出口)；claude.ai → ${res}；直连 1.1.1.1:53 ${udp_direct}"
  else
    sc_add dns_transport "DNS 解析" failed 1 "resolv.conf=[${rconf}] 解析=${res:-失败} 直连 DNS=${udp_direct:-?}" "确认 RESOLV_PIN=1 且 ccdt-egress 运行"
  fi

  # 11 exit_consistency (needed by 4 for the timezone)
  local -a seen=()
  local u out svc_ok=0 svc_bad=0
  for u in https://ipv4.icanhazip.com/ https://checkip.amazonaws.com/ https://whatismyip.akamai.com/ https://1.1.1.1/cdn-cgi/trace https://api.ipify.org/ https://ipv4.geojs.io/v1/ip; do
    out="$(cexit "$u")"
    if [[ "$u" == *cdn-cgi/trace ]]; then ip="$(sed -n 's/^ip=//p' <<<"$out")"; else ip="$(grep -E -o '^([0-9]{1,3}\.){3}[0-9]{1,3}' <<<"$out" | head -n 1)"; fi
    if [ -z "$ip" ]; then seen+=("${u#https://}=失败"); continue; fi
    seen+=("${u#https://}=${ip}")
    if [ "$ip" = "$EXPECTED_EXIT_IP" ]; then svc_ok=$((svc_ok + 1)); else svc_bad=$((svc_bad + 1)); fi
  done
  local -a geos=()
  local g cc cnt_cc=0 bad_geo="" tzs=""
  for g in "ipwho.is/${EXPECTED_EXIT_IP}" "api.ip.sb/geoip/${EXPECTED_EXIT_IP}" "get.geojs.io/v1/ip/geo/${EXPECTED_EXIT_IP}.json" "ipwhois.app/json/${EXPECTED_EXIT_IP}" "ipapi.co/${EXPECTED_EXIT_IP}/json/"; do
    out="$(cexit "https://$g" | python3 -I -c 'import sys,json
try:
  d=json.load(sys.stdin); tz=d.get("timezone"); tz=tz.get("id") if isinstance(tz,dict) else tz
  c=(d.get("country_code") or "").upper()
  print(c, (d.get("city") or "-").replace(" ","_"), tz or "-")
except Exception: pass' 2>/dev/null)"
    [ -n "$out" ] || { geos+=("${g%%/*}=失败"); continue; }
    read -r cc city tz <<<"$out"
    geos+=("${g%%/*}=${cc}/${city}/${tz}")
    [ -n "$cc" ] || continue
    cnt_cc=$((cnt_cc + 1))
    [ -z "${country:-}" ] && country="$cc"
    [ "$cc" != "$country" ] && bad_geo="国家不一致"
    case "$cc" in CN|HK|MO) bad_geo="出口落入中国大陆/港澳 (${cc})";; esac
    [ "$tz" != "-" ] && tzs+="${tz} "
  done
  GEO_TZ="$(tr ' ' '\n' <<<"$tzs" | grep -v '^$' | sort | uniq -c | sort -rn | awk 'NR==1{print $2}')"
  ev="出口 ${svc_ok}/6 一致: ${seen[*]}；地理: ${geos[*]}"
  if [ "$svc_bad" -eq 0 ] && [ "$svc_ok" -ge 4 ] && [ "$cnt_cc" -ge 2 ] && [ -z "$bad_geo" ]; then
    sc_add exit_consistency "出口 IP 与地区" passed 1 "$ev"
  else
    sc_add exit_consistency "出口 IP 与地区" failed 1 "${bad_geo:-出口一致=${svc_ok} 不一致=${svc_bad} 地理有效来源=${cnt_cc}}；$ev" "检查静态代理出口是否漂移"
  fi

  # 4 guest_settings
  # cc-desk-tunnel reads TZ/LANG from service.env (service) and provider.json (Claude runs)
  local ctz ptz htz clang svc="${DATA_DIR:-/srv/cc-desk-tunnel}/config"
  ctz="$(sed -n "s/^TZ='\{0,1\}\([^']*\)'\{0,1\}$/\1/p" "$svc/service.env" 2>/dev/null | tail -n 1)"
  clang="$(sed -n "s/^LANG='\{0,1\}\([^']*\)'\{0,1\}$/\1/p" "$svc/service.env" 2>/dev/null | tail -n 1)"
  ptz="$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1])).get("env",{}).get("TZ",""))' "$svc/provider.json" 2>/dev/null)"
  htz="$(timedatectl show -p Timezone --value 2>/dev/null)"
  if [ -n "$GEO_TZ" ] && [ "$ctz" = "$GEO_TZ" ] && [ "$ptz" = "$GEO_TZ" ] && [ "$htz" = "$GEO_TZ" ] && [[ "$clang" == en_* ]]; then
    sc_add guest_settings "系统时区与语言" passed 1 "出口时区 ${GEO_TZ}；service.env TZ=${ctz}；provider.json TZ=${ptz}；宿主机 ${htz}；LANG=${clang}"
  else
    sc_add guest_settings "系统时区与语言" failed 1 "出口时区=${GEO_TZ:-未知} service.env=${ctz:-无} provider.json=${ptz:-无} 宿主机=${htz} LANG=${clang:-无}" "把 service.env / provider.json 的 TZ 与 timedatectl 设为出口时区"
  fi

  # 5 / 6 not applicable on the server
  sc_add browser_settings "浏览器时区与语言" unknown 0 "服务器端无浏览器；由本机 Roxy 窗口自检 (第三步 4 个自检页) 负责"
  sc_add filesystem_boundary "项目目录共享" unknown 0 "cc-desk-tunnel 不共享目录，命令经执行通道直接在你的电脑上运行；由其审批模式约束"

  # 7 management_boundary: every host TCP listener other than egress/HOST_ALLOW_TCP must be unreachable
  local port reach="" blocked=0 allowed_re
  allowed_re="^(${EGRESS_PORT}|53|${HOST_ALLOW_TCP// /|})\$"
  for port in $(ss -lntH 2>/dev/null | awk '{print $4}' | grep -E -v '^(127\.|\[::1\])' | sed 's/.*://' | sort -un); do
    [[ "$port" =~ $allowed_re ]] && continue
    if dexec timeout 3 bash -c "</dev/tcp/${EGRESS_ADDR}/${port}" 2>/dev/null; then reach+="${port} "; else blocked=$((blocked + 1)); fi
  done
  if [ -z "$reach" ]; then
    sc_add management_boundary "宿主管理接口隔离" passed 1 "宿主机其余 ${blocked} 个监听端口从容器均不可达；仅放行 egress ${EGRESS_PORT}/53 与 ${HOST_ALLOW_TCP}"
  else
    sc_add management_boundary "宿主管理接口隔离" failed 1 "容器仍可访问宿主机端口: ${reach}" "sudo ccdt-guard apply"
  fi

  # 8 fail_closed
  # the daemon must be running AND not tripped, and its own liveness probe must work
  local gstate probe
  gstate="$(cut -d'|' -f1 "$STATE_FILE" 2>/dev/null)"
  probe="$(check_proxy_once || true)"
  if systemctl is-active -q ccdt-proxy-guard && systemctl is-enabled -q ccdt-guard-lock && lock_ok && [ "$rc" = "7" ] \
     && [ "$gstate" != "TRIPPED" ] && [[ "$probe" == OK* ]]; then
    sc_add fail_closed "代理故障断网" passed 1 "守护=active 状态=${gstate:-?} 存活探测=${probe#*|} 开机加锁=enabled 出站链尾 REJECT；ccdt-egress 无直连回退"
  else
    sc_add fail_closed "代理故障断网" failed 1 "守护=$(systemctl is-active ccdt-proxy-guard) 状态=${gstate:-?} 存活探测=${probe} 开机加锁=$(systemctl is-enabled ccdt-guard-lock 2>/dev/null)" "守护熔断或探测路径不通：查看 ccdt-guard logs，必要时 ccdt-guard resume"
  fi

  # 9 udp_policy
  local udp_pub
  udp_pub="$(dexec python3 -I -c 'import socket;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.settimeout(3);s.connect(("8.8.8.8",53))
try:
  s.send(b"\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x06google\x03com\x00\x00\x01\x00\x01");s.recv(512);print("answered")
except ConnectionRefusedError: print("refused")
except socket.timeout: print("timeout")' 2>/dev/null)"
  if [ "$udp_pub" = "refused" ] || [ "$udp_pub" = "timeout" ]; then
    sc_add udp_policy "UDP 出站约束" passed 1 "容器 UDP → 8.8.8.8:53 ${udp_pub}"
  else
    sc_add udp_policy "UDP 出站约束" failed 1 "容器 UDP → 8.8.8.8:53 ${udp_pub:-未知}" "sudo ccdt-guard apply"
  fi

  # 10 ipv6_policy
  if ip6tables -C DOCKER-USER -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null \
     && ! dexec sh -c 'grep -v -E "^(fe80|0{31}1)" /proc/net/if_inet6 2>/dev/null | grep -q .'; then
    sc_add ipv6_policy "IPv6 出站约束" passed 1 "容器无全局 IPv6；网桥 IPv6 转发 REJECT；DNS 对 AAAA 返回空"
  else
    sc_add ipv6_policy "IPv6 出站约束" failed 1 "IPv6 规则缺失或容器拥有全局 IPv6" "sudo ccdt-guard apply"
  fi

  # informational: community reputation (never gates)
  local score
  score="$(cexit -H 'Referer: https://ip.net.coffee/claude/' "https://ip.net.coffee/api/iprisk/${EXPECTED_EXIT_IP}" | python3 -I -c 'import sys,json
try:
  d=json.load(sys.stdin); print(d.get("trust_score"), "residential" if d.get("isResidential") else "non-residential")
except Exception: pass' 2>/dev/null)"
  sc_add third_party_reputation "第三方 IP 信誉 (参考)" unknown 0 "ip.net.coffee: ${score:-未取得}；ping0.cc / fuck-claude 需浏览器，见 Roxy 自检页"

  write_report "$started"
}

write_report() {
  local started="$1" fp
  prepare_run_dir
  mkdir -p "$(dirname "$REPORT_KEEP")"
  fp="$(config_fingerprint)"
  printf '%s\n' "${SC_LINES[@]}" | python3 -I -c '
import sys, json, time
started, fp, cid, mode = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
checks = []
for line in sys.stdin.read().splitlines():
    if not line: continue
    i, t, s, c, e, r = (line.split("|") + [""] * 6)[:6]
    checks.append({"id": i, "title": t, "state": s, "critical": c == "1", "evidence": e, "remedy": r})
crit = [c for c in checks if c["critical"]]
ok = bool(crit) and all(c["state"] == "passed" for c in crit) and len(crit) >= 9
print(json.dumps({"policy": "ccdt-selfcheck/1", "created_at": started, "expires_at": started + 86400,
    "configuration": fp, "container": cid, "gate_mode": mode, "passed": ok, "checks": checks}, ensure_ascii=False, indent=1))
' "$started" "$fp" "${SC_CID:-}" "$GATE_MODE" > "$REPORT_RUN.tmp" && mv -f "$REPORT_RUN.tmp" "$REPORT_RUN" && cp -f "$REPORT_RUN" "$REPORT_KEEP"
  report_valid
}

report_valid() {
  # 0 when the latest report passed, is not expired and matches the current configuration
  [ -f "$REPORT_RUN" ] || return 1
  SC_CID="$(ccdt_cid)"
  python3 -I -c '
import sys, json, time
d = json.load(open(sys.argv[1]))
ok = d.get("passed") and time.time() < d.get("expires_at", 0) and d.get("configuration") == sys.argv[2]
sys.exit(0 if ok else 1)' "$REPORT_RUN" "$(config_fingerprint)"
}

print_report() {
  local f="$REPORT_RUN"
  [ -f "$f" ] || f="$REPORT_KEEP"
  [ -f "$f" ] || { echo "暂无自检报告，运行: sudo ccdt-guard selfcheck"; return 1; }
  python3 -I -c '
import sys, json, time
d = json.load(open(sys.argv[1]))
icon = {"passed": "✔", "failed": "✘", "unknown": "–"}
print("================ CCDT 自检报告 (%s) ================" % d["policy"])
print("  时间 %s  有效至 %s  配置 %s  模式 %s" % (time.strftime("%m-%d %H:%M", time.localtime(d["created_at"])),
      time.strftime("%m-%d %H:%M", time.localtime(d["expires_at"])), d["configuration"], d["gate_mode"]))
for c in d["checks"]:
    tag = "必过" if c["critical"] else "参考"
    print("  %s [%s] %-14s %s" % (icon.get(c["state"], "?"), tag, c["title"], c["evidence"][:220]))
    if c["state"] != "passed" and c.get("remedy"): print("        → %s" % c["remedy"])
print("  结果: %s" % ("全部必过项通过" if d["passed"] else "存在未通过的必过项"))
' "$f"
}

# open/close the gate and re-apply chains
gate_to() {
  local want="$1" now
  now="$(gate_state)"
  set_gate "$want"
  [ "$now" = "$want" ] && return 0
  apply_firewall_lock
  if [ "$want" = "open" ]; then log_msg "🟢 自检通过，外网放行 (gate open)"; else log_msg "🔒 自检未通过/无有效报告，外网保持关闭 (gate closed)"; fi
}

selfcheck_and_gate() {
  if run_selfcheck; then
    [ "$GATE_MODE" = "enforce" ] && gate_to open
    log_msg "✅ 自检通过 (${GATE_MODE})"
    return 0
  fi
  local failed
  failed="$(python3 -I -c 'import json,sys;d=json.load(open(sys.argv[1]));print("、".join(c["title"] for c in d["checks"] if c["critical"] and c["state"]!="passed"))' "$REPORT_RUN" 2>/dev/null)"
  log_msg "⚠️ 自检未通过 (${GATE_MODE}): ${failed}"
  [ "$GATE_MODE" = "enforce" ] && gate_to closed
  send_tg "⚠️ [CCDT 自检未通过] ${failed} (模式 ${GATE_MODE})" || true
  return 1
}

run_daemon() {
  [ "$GATE_MODE" = "enforce" ] && ! report_valid && set_gate closed
  apply_firewall_lock
  pin_resolv
  log_msg "✅ ccdt-proxy-guard v3 守护启动 (网桥=${BR_IF}, 锁定出口=${EXPECTED_EXIT_IP}, 模式=${RECOVERY_MODE}, 自检=${GATE_MODE}, 直连上游=${DIRECT_PROXY_ALLOW})"
  echo "HEALTHY|$(date '+%Y-%m-%d %H:%M:%S')|${EXPECTED_EXIT_IP}" > "$STATE_FILE"

  local fail_count=0 heal_count=0 tripped=0 res status detail
  local next_sc backoff=15 now
  next_sc=$(( $(date +%s) + 20 ))

  while true; do
    if ! lock_ok; then
      log_msg "⚠️ 防漏锁缺失/不符合当前策略或网桥已变化，重新加锁 (网桥=${BR_IF})"
      apply_firewall_lock
    fi
    pin_resolv

    now="$(date +%s)"
    if [ "$tripped" -eq 0 ] && [ "$now" -ge "$next_sc" ]; then
      if selfcheck_and_gate; then
        next_sc=$(( now + SELFCHECK_INTERVAL )); backoff=15
      elif [ "$GATE_MODE" = "enforce" ]; then
        # offline until it passes: retry 15, 30, 60, 120, 240, then every 300 s
        next_sc=$(( now + backoff )); backoff=$(( backoff * 2 )); [ "$backoff" -gt 300 ] && backoff=300
      else
        # warn mode stays online: re-check hourly, do not hammer the geo services
        next_sc=$(( now + 3600 ))
      fi
    fi

    res="$(check_proxy_once || true)"
    status="${res%%|*}"
    detail="${res#*|}"

    if [ "$tripped" -eq 0 ]; then
      if [ "$status" = "OK" ]; then
        fail_count=0
        echo "HEALTHY|$(date '+%Y-%m-%d %H:%M:%S')|${detail}" > "$STATE_FILE"
      else
        fail_count=$((fail_count + 1))
        log_msg "⚠️ 代理探测异常 (${fail_count}/${FAIL_THRESHOLD}): ${detail}"
        if [ "$fail_count" -ge "${FAIL_THRESHOLD:-2}" ]; then
          emergency_cutoff "$detail"
          tripped=1
          heal_count=0
        fi
      fi
      sleep "${CHECK_INTERVAL:-10}"
    else
      if [ "${RECOVERY_MODE:-auto}" = "auto" ]; then
        if [ "$status" = "OK" ]; then
          heal_count=$((heal_count + 1))
          log_msg "🔄 代理恢复探测通过 (${heal_count}/${HEAL_THRESHOLD}): ${detail}"
          if [ "$heal_count" -ge "${HEAL_THRESHOLD:-3}" ]; then
            log_msg "🟢 连续 ${HEAL_THRESHOLD} 次确认原静态家宽 (${EXPECTED_EXIT_IP}) 恢复正常，正在自动拉起 cc-desk-tunnel..."
            if bring_up_locked; then
              tripped=0
              fail_count=0
              next_sc=$(( $(date +%s) + 20 ))
              echo "HEALTHY|$(date '+%Y-%m-%d %H:%M:%S')|${detail}" > "$STATE_FILE"
              send_tg "🟢 [CCDT 自动恢复通知]
静态家宽代理已连续 ${HEAL_THRESHOLD} 次通过原 IP 校验 (${detail})，cc-desk-tunnel 服务已自动恢复上线！" || true
            fi
            heal_count=0
          fi
        else
          heal_count=0
        fi
      fi
      sleep "${HEAL_INTERVAL:-20}"
    fi
  done
}

run_test_leak() {
  echo "================ 零泄漏防直连拦截演练 (Live Leak Test v3) ================"
  apply_firewall_lock
  local cid fail=0 out ip rc
  cid="$(ccdt_cid)"
  if [ -z "$cid" ]; then
    echo "当前 cc-desk-tunnel 容器未运行，请先启动容器再测试。"
    return 1
  fi
  echo "[测试 1] 正常路径：容器经 ccdt-egress (无凭据) 访问 claude.ai，出口必须是 ${EXPECTED_EXIT_IP}"
  out="$(docker exec "$cid" env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy curl -fsS -m 12 -x "http://${EGRESS_ADDR}:${EGRESS_PORT}" "https://claude.ai/cdn-cgi/trace" 2>/dev/null || true)"
  ip="$(printf '%s\n' "$out" | sed -n 's/^ip=//p' | head -n 1)"
  if [ "$ip" = "$EXPECTED_EXIT_IP" ]; then echo "  -> ✔ 出口 ${ip} ($(printf '%s\n' "$out" | sed -n 's/^loc=//p'))"; else echo "  -> ✘ 出口异常: ${ip:-无响应}"; fail=1; fi

  echo "[测试 2] 去掉代理按域名直连 claude.ai，必须失败"
  rc="$(container_curl_rc "$cid" https://claude.ai/cdn-cgi/trace)"
  if [ "$rc" != "0" ]; then echo "  -> ✔ 直连失败 (rc=${rc}；7=内核拒绝，6=域名在锁内无法直连解析)"; else echo "  -> ✘ 直连成功，存在泄漏！"; fail=1; fi

  echo "[测试 3] 去掉代理按 IP 直连 1.1.1.1:443 (绕过 DNS)，必须被内核拒绝 (rc=7)"
  rc="$(container_curl_rc "$cid" https://1.1.1.1/cdn-cgi/trace)"
  if [ "$rc" = "7" ]; then echo "  -> ✔ 连接被拒 (rc=7)"; else echo "  -> ✘ 未按预期被拒 (rc=${rc})"; fail=1; fi

  if [ "$DIRECT_PROXY_ALLOW" != "1" ]; then
    echo "[测试 3b] 绕过 ccdt-egress 直连上游代理 ${ALLOW_PROXY_IP}:${ALLOW_PROXY_PORT}，必须被拒"
    rc="$(container_curl_rc "$cid" "https://${ALLOW_PROXY_IP}:${ALLOW_PROXY_PORT}/")"
    if [ "$rc" = "7" ]; then echo "  -> ✔ 连接被拒 (rc=7)"; else echo "  -> ✘ 未按预期被拒 (rc=${rc})"; fail=1; fi
  fi

  echo "[测试 4] IPv6 旁路"
  if docker exec "$cid" sh -c 'grep -v -E "^(fe80|0{31}1)" /proc/net/if_inet6 2>/dev/null | grep -q .' 2>/dev/null; then
    rc="$(container_curl_rc "$cid" -6 "https://[2606:4700:4700::1111]/cdn-cgi/trace")"
    if [ "$rc" != "0" ]; then echo "  -> ✔ IPv6 直连失败 (rc=${rc})"; else echo "  -> ✘ IPv6 直连成功，存在旁路！"; fail=1; fi
  else
    echo "  -> ✔ 容器没有全局 IPv6 地址，且网桥 IPv6 转发已 REJECT"
  fi

  if [ -n "${EXTRA_ALLOW_TCP:-}" ]; then
    echo "[测试 5] 白名单业务机 SSH 端口仍可达 (只验证 TCP 握手)"
    local ep
    for ep in $EXTRA_ALLOW_TCP; do
      if docker exec "$cid" timeout 6 bash -c "</dev/tcp/${ep%:*}/${ep##*:}" 2>/dev/null; then echo "  -> ✔ ${ep}"; else echo "  -> ⚠ ${ep} 不可达 (检查对端或白名单)"; fi
    done
  fi

  echo "[测试 6] 锁结构：$(lock_ok && echo "✔ 出站 ${BR_IF} -> $(active_chain)，宿主 -> $(active_in_chain)，IPv6 REJECT" || { echo '✘ 锁结构不完整'; false; })" || fail=1
  echo "======================================================================="
  [ "$fail" -eq 0 ] && echo "结果：全部通过" || echo "结果：存在失败项，请检查！"
  return "$fail"
}

case "${1:-status}" in
  daemon)
    run_daemon
    ;;
  apply)
    apply_firewall_lock
    pin_resolv
    lock_ok && echo "✔ 防漏锁已应用: ${BR_IF} -> 出站 $(active_chain) / 宿主 $(active_in_chain) (gate $(gate_state))" || { echo "✘ 防漏锁应用后校验失败"; exit 1; }
    ;;
  boot-lock)
    # runs before docker.service: never touch the docker CLI here
    NO_DOCKER=1
    [ "$GATE_MODE" = "enforce" ] && set_gate closed
    apply_firewall_lock
    log_msg "🔒 开机提前加锁完成 (网桥=${BR_IF}, 链=$(active_chain)/$(active_in_chain), gate=$(gate_state))"
    ;;
  selfcheck)
    selfcheck_and_gate; rc=$?
    print_report
    exit "$rc"
    ;;
  report)
    print_report
    ;;
  blocked)
    journalctl -k --no-pager -n "${2:-30}" -g 'ccdt-block-' -o short-iso 2>/dev/null | sed -E 's/ (MAC|LEN|TOS|PREC|TTL|ID|DF|WINDOW|RES|URGP|SYN)=?[^ ]*//g'
    ;;
  status)
    echo "================ CCDT 代理存活与零泄漏熔断状态 (v3) ================"
    echo "  • 守护服务状态 : $(systemctl is-active ccdt-proxy-guard 2>/dev/null || echo inactive)"
    echo "  • 出口转发服务 : $(systemctl is-active ccdt-egress 2>/dev/null || echo inactive) (${EGRESS_ADDR}:${EGRESS_PORT} + DNS:53)"
    echo "  • 开机提前加锁 : $(systemctl is-enabled ccdt-guard-lock 2>/dev/null || echo 未安装)"
    echo "  • 锁定唯一出口 : ${EXPECTED_EXIT_IP} (上游 ${ALLOW_PROXY_IP}:${ALLOW_PROXY_PORT}，容器直连上游=${DIRECT_PROXY_ALLOW})"
    echo "  • 额外白名单   : ${EXTRA_ALLOW_TCP:-无}；容器可访问宿主端口: egress + ${HOST_ALLOW_TCP}"
    echo "  • 断线恢复模式 : ${RECOVERY_MODE}"
    echo "  • 自检模式     : ${GATE_MODE} (gate $(gate_state))；报告: $(report_valid && echo '有效且通过' || echo '无效/未通过/过期')"
    if [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ]; then echo "  • Telegram报警 : 已启用 (Chat: ${TG_CHAT_ID})"
    else echo "  • Telegram报警 : 未启用"; fi
    if lock_ok; then
      echo "  • 内核防漏硬锁 : ✔ 已激活 (网桥 ${BR_IF} -> 出站 $(active_chain) / 宿主 $(active_in_chain))"
    else
      echo "  • 内核防漏硬锁 : ✘ 未激活或与当前策略不符"
    fi
    [ -f "$STATE_FILE" ] && echo "  • 最近巡检记录 : $(cat "$STATE_FILE")"
    echo "  • 当前实时探测 : $(check_proxy_once || true)"
    echo "==================================================================="
    ;;
  test-leak)
    run_test_leak
    ;;
  resume)
    echo "正在重新检测静态代理状态..."
    RES="$(check_proxy_once || true)"
    if [[ "$RES" == OK* ]]; then
      bring_up_locked || { echo "❌ 拉起后防漏锁校验失败，已重新停止服务"; exit 1; }
      systemctl restart ccdt-proxy-guard
      echo "✅ 代理校验通过 (${RES#*|})，已恢复启动 cc-desk-tunnel 并重置守护状态！"
    else
      echo "❌ 代理当前仍未恢复正常 (${RES#*|})，拒绝启动以保护账号安全！"
      exit 1
    fi
    ;;
  logs)
    tail -n 40 "$LOG_FILE" 2>/dev/null || echo "暂无日志"
    ;;
  telegram)
    read -r -p "请输入新的 Telegram Bot Token (留空清除): " nt
    read -r -p "请输入新的 Telegram Chat ID   (留空清除): " nc
    nt="$(printf '%s' "$nt" | tr -d ' \t\r\n')"; nc="$(printf '%s' "$nc" | tr -d ' \t\r\n')"
    if [ -n "$nt" ] && ! [[ "$nt" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then echo "❌ Bot Token 格式不对 (应为 数字:字母数字)"; exit 1; fi
    if [ -n "$nc" ] && ! [[ "$nc" =~ ^-?[0-9]+$ ]]; then echo "❌ Chat ID 应为纯数字 (群组为负数)"; exit 1; fi
    sed -i '/^TG_BOT_TOKEN=/d;/^TG_CHAT_ID=/d' "$CONF_FILE"
    printf "TG_BOT_TOKEN='%s'\nTG_CHAT_ID='%s'\n" "$nt" "$nc" >> "$CONF_FILE"
    systemctl restart ccdt-proxy-guard
    echo "✅ Telegram 报警设置已更新并重启守护进程！"
    if [ -n "$nt" ] && [ -n "$nc" ]; then
      if send_tg "✅ [CCDT-Guard] Telegram 报警配置已更新生效！锁定出口: ${EXPECTED_EXIT_IP}" "$nt" "$nc"; then echo "已发送测试通知到 Telegram。"; else echo "⚠ 测试消息发送失败：确认已先给机器人发过 /start，且 Chat ID 正确。"; fi
    fi
    ;;
  disable-lock)
    systemctl stop ccdt-proxy-guard 2>/dev/null || true
    remove_firewall_lock
    echo "⚠️ 已停止守护服务并移除容器网桥直连与宿主访问限制 (开机提前加锁仍启用，重启后会恢复锁；彻底关闭: systemctl disable ccdt-guard-lock)。"
    ;;
  *)
    echo "用法: sudo ccdt-guard {status|selfcheck|report|blocked|test-leak|apply|resume|logs|telegram|disable-lock}"
    ;;
esac
GUARD_EOF
chmod 755 /usr/local/bin/ccdt-guard

# 3. 注册并启动 Systemd 常驻服务
cat > /etc/systemd/system/ccdt-proxy-guard.service <<'SVC_EOF'
[Unit]
Description=CCDT Zero-Leak Proxy Watchdog & Kill-Switch Guard
After=network-online.target docker.service
Wants=network-online.target docker.service

[Service]
Type=simple
ExecStart=/usr/local/bin/ccdt-guard daemon
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVC_EOF

cat > /etc/systemd/system/ccdt-guard-lock.service <<'LOCK_EOF'
[Unit]
Description=CCDT leak lock applied before Docker starts (cc-desk-tunnel bridge)
After=netfilter-persistent.service local-fs.target
Before=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/ccdt-guard boot-lock

[Install]
WantedBy=multi-user.target docker.service
LOCK_EOF

# 安全切换顺序：先停旧守护进程（停止时防火墙规则保留，锁不中断）-> 新版本先挂新锁再删旧锁 -> 启动新守护进程
systemctl stop ccdt-proxy-guard 2>/dev/null || true
/usr/local/bin/ccdt-guard apply
systemctl daemon-reload
systemctl enable ccdt-guard-lock.service >/dev/null 2>&1
systemctl enable --now ccdt-proxy-guard
sleep 2

# 4. 切换容器出口：代理配置 → 无凭据 ccdt-egress，DNS → DoH，然后关闭容器直连上游 (任一步失败自动回滚)
migrate_to_egress() {
  local B CID
  B="/root/ccdt-guard-backup-switch-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$B"
  cp -a "$DATA_DIR/config/service.env" "$DATA_DIR/config/provider.json" "$CONF_FILE" "$B/" || { fail "备份失败，未做任何修改"; return 1; }
  [ -f "$SETTINGS_JSON" ] && cp -a "$SETTINGS_JSON" "$B/settings.json"
  rollback() {
    fail "切换失败，正在回滚：$1"
    cp -a "$B/service.env" "$B/provider.json" "$DATA_DIR/config/"
    [ -f "$B/settings.json" ] && cp -a "$B/settings.json" "$SETTINGS_JSON"
    cp -a "$B/guard.conf" "$CONF_FILE"
    /usr/local/bin/cc-desk-tunnel restart >/dev/null 2>&1
    /usr/local/bin/ccdt-guard apply >/dev/null 2>&1
    systemctl start ccdt-proxy-guard
    warn "已恢复为切换前的配置 (备份: $B)"
    return 1
  }
  sed -i -E "s#^(HTTPS_PROXY|HTTP_PROXY|https_proxy|http_proxy)=.*#\1='${EGRESS_URL}'#; s#^(NO_PROXY|no_proxy)=.*#\1='127.0.0.1,localhost'#" "$DATA_DIR/config/service.env"
  local f
  for f in "$DATA_DIR/config/provider.json" "$SETTINGS_JSON"; do
    [ -f "$f" ] || continue
    python3 -I - "$f" "$EGRESS_URL" <<'PY' || { rollback "改写 $f 失败"; return 1; }
import json, os, sys
p, egress = sys.argv[1], sys.argv[2]
st = os.stat(p)
d = json.load(open(p))
env = d.setdefault("env", {})
for k in ("HTTPS_PROXY", "HTTP_PROXY"):
    env[k] = egress
env["NO_PROXY"] = "127.0.0.1,localhost"
tmp = p + ".tmp"
with open(tmp, "w") as fh:
    json.dump(d, fh, indent=2, ensure_ascii=False); fh.write("\n")
os.chown(tmp, st.st_uid, st.st_gid); os.chmod(tmp, st.st_mode & 0o777)
os.replace(tmp, p)
PY
  done
  if grep -q "@" <(grep -h -i -E "_proxy" "$DATA_DIR/config/service.env" "$DATA_DIR/config/provider.json" "$SETTINGS_JSON" 2>/dev/null); then
    rollback "改写后配置中仍含代理凭据"; return 1
  fi
  sed -i "s|^RESOLV_PIN=.*|RESOLV_PIN='1'|" "$CONF_FILE"
  systemctl stop ccdt-proxy-guard
  info "正在重启 cc-desk-tunnel 以使用 ccdt-egress (约 30 秒)..."
  /usr/local/bin/cc-desk-tunnel restart >/dev/null 2>&1 || { rollback "cc-desk-tunnel 重启失败"; return 1; }
  /usr/local/bin/ccdt-guard apply >/dev/null 2>&1 || { rollback "加锁失败"; return 1; }
  CID="$(docker ps --format '{{.ID}} {{.Names}}' | awk '/cc-desk-tunnel/ {print $1; exit}')"
  [ -n "$CID" ] || { rollback "容器未运行"; return 1; }
  if docker exec "$CID" sh -c 'cat /proc/[0-9]*/environ 2>/dev/null | tr "\0" "\n" | grep -i "^https\?_proxy="' | grep -q "@"; then
    rollback "容器内仍有进程携带代理凭据"; return 1
  fi
  /usr/local/bin/ccdt-guard test-leak >/dev/null 2>&1 || { rollback "防漏演练未通过 (保留直连上游时)"; return 1; }
  sed -i "s|^DIRECT_PROXY_ALLOW=.*|DIRECT_PROXY_ALLOW='0'|" "$CONF_FILE"
  /usr/local/bin/ccdt-guard apply >/dev/null 2>&1 || { rollback "关闭直连上游后加锁失败"; return 1; }
  /usr/local/bin/ccdt-guard test-leak >/dev/null 2>&1 || { rollback "关闭直连上游后防漏演练未通过"; return 1; }
  # 守护进程必须先运行、且存活探测正常，自检的“代理故障断网”一项才会通过
  systemctl start ccdt-proxy-guard
  sleep 15
  [ "$(cut -d'|' -f1 /run/ccdt-guard.state 2>/dev/null)" = "HEALTHY" ] || { rollback "守护进程存活探测未通过"; return 1; }
  /usr/local/bin/ccdt-guard selfcheck >/dev/null 2>&1 || { rollback "11 项自检未通过 (详情: ccdt-guard report)"; return 1; }
  ok "容器出口已切换为 ccdt-egress：无凭据、DNS 走 DoH、禁止直连上游 (备份: $B)"
}

if [ "$ALREADY_MIGRATED" -eq 0 ]; then
  migrate_to_egress || exit 1
else
  info "容器已在使用 ccdt-egress，跳过出口切换"
fi

printf "\n"
/usr/local/bin/ccdt-guard status
printf "\n"
/usr/local/bin/ccdt-guard test-leak
printf "\n"
/usr/local/bin/ccdt-guard selfcheck
