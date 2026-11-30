#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# ==============================================================================
# 第四步：代理存活监测 + Linux 内核防漏锁 + 自动切断/自愈守护脚本 (Kill-Switch)
#   • 第一层：iptables DOCKER-USER 独立链白名单 + ip6tables 阻断 (开机在 Docker 之前加锁；网桥变化自动迁移；换锁时先挂新锁再删旧锁)
#   • 第二层：ccdt-proxy-guard Systemd 守护进程 (监测断连与出口 IP 漂移，立即切断 Claude；默认模式 2 原 IP 自愈)
#   • 支持交互式配置 Telegram 机器人实时熔断/恢复报警推送 (含一键发送测试消息)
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

while [ $# -gt 0 ]; do
  case "$1" in
    --non-interactive) NON_INTERACTIVE=1; shift ;;
    --proxy) CLI_PROXY="${2:-}"; shift 2 ;;
    --mode) CLI_MODE="${2:-auto}"; shift 2 ;;
    --tg-token) CLI_TG_TOKEN="${2:-}"; shift 2 ;;
    --tg-chat) CLI_TG_CHAT="${2:-}"; shift 2 ;;
    -h|--help)
      echo "用法: sudo bash $0 [--non-interactive --proxy <IP:PORT:USER:PASS> --mode auto|manual]"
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
    if [ -n "$AUTO_DETECTED_PROXY" ] && [[ "$AUTO_DETECTED_PROXY" != *"172.17.0.1"* ]]; then
      printf "检测到服务端已配置代理，直接按回车可沿用现有配置。\n"
    else
      printf "格式示例：${C_CYAN}203.0.113.88:443:demoUser:demoPass99${C_RESET}\n"
    fi
    printf "---------------------------------------------------------------------------\n"
    read -r -p "> 请输入静态家宽代理: " INPUT_P
    INPUT_P="$(printf '%s' "$INPUT_P" | tr -d ' \t\r\n')"
    [ -z "$INPUT_P" ] && [ -n "$AUTO_DETECTED_PROXY" ] && INPUT_P="$AUTO_DETECTED_PROXY"
    if [ -z "$INPUT_P" ]; then
      warn "代理不能为空，请重新输入！"
      continue
    fi
    RAW_PROXY="$INPUT_P"
    break
  done
elif [ -z "$RAW_PROXY" ] && [ -n "$AUTO_DETECTED_PROXY" ]; then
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
EOF
chmod 600 "$CONF_FILE"

# 2. 生成核心守护与管理一体化程序 /usr/local/bin/ccdt-guard
cat > /usr/local/bin/ccdt-guard <<'GUARD_EOF'
#!/usr/bin/env bash
# ccdt-guard v2 — cc-desk-tunnel proxy watchdog + zero-leak kill-switch
#   • Lock rules live in their own chain (CCDT-A / CCDT-B). Re-locking builds the
#     other chain, hooks it in FIRST, then removes the old one, so there is never a
#     moment without a REJECT in place.
#   • The bridge name is re-resolved every loop; if the Docker network is recreated
#     the new bridge is locked within one check interval and the name is saved for
#     the boot-time lock.
#   • `boot-lock` runs before docker.service (ccdt-guard-lock.service) so the lock
#     exists before any container can start after a reboot.
#   • Proxy / Telegram secrets are passed to curl through 0600 config files under
#     /run/ccdt-guard, never on the command line.
set -uo pipefail

CONF_FILE="/etc/ccdt-guard/guard.conf"
LOG_FILE="/var/log/ccdt-proxy-guard.log"
STATE_FILE="/run/ccdt-guard.state"
RUN_DIR="/run/ccdt-guard"
CHAIN_A="CCDT-A"
CHAIN_B="CCDT-B"
NO_DOCKER="${NO_DOCKER:-0}"

if [ ! -f "$CONF_FILE" ]; then
  echo "配置文件不存在: $CONF_FILE" >&2
  exit 1
fi
# shellcheck disable=SC1090
source "$CONF_FILE"

log_msg() {
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "[$ts] $1" >> "$LOG_FILE"
}

curl_quote() {
  # escape for a double-quoted value in a curl config file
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

active_chain() {
  iptables -S DOCKER-USER 2>/dev/null | sed -n "s/^-A DOCKER-USER -i ${BR_IF} -j \(CCDT-[AB]\)$/\1/p" | head -n 1
}

delete_matching_rules() {
  # $1 = iptables|ip6tables, $2 = extended regex of rule lines (iptables -S format) to delete
  local ipt="$1" pattern="$2" line
  local -a rules=()
  mapfile -t rules < <("$ipt" -S DOCKER-USER 2>/dev/null | grep -E -- "$pattern" || true)
  for line in "${rules[@]}"; do
    # shellcheck disable=SC2086
    "$ipt" ${line/#-A /-D } 2>/dev/null || true
  done
}

apply_firewall_lock() {
  refresh_bridge_if
  iptables -N DOCKER-USER 2>/dev/null || true

  local new old
  if [ "$(active_chain)" = "$CHAIN_A" ]; then new="$CHAIN_B"; old="$CHAIN_A"; else new="$CHAIN_A"; old="$CHAIN_B"; fi
  # If $new is still hooked anywhere (stale bridge / odd state), unhook it before
  # flushing so we never empty a chain that is in use. Whatever lock is currently
  # active ($old or the legacy v1 rules) keeps protecting meanwhile.
  delete_matching_rules iptables "^-A DOCKER-USER .*-j ${new}\$"

  # 1) build the new chain completely
  iptables -N "$new" 2>/dev/null || iptables -F "$new"
  iptables -A "$new" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  iptables -A "$new" -d 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,127.0.0.0/8 -j RETURN
  iptables -A "$new" -p udp -d 1.1.1.1 --dport 53 -j RETURN
  iptables -A "$new" -p tcp -d "$ALLOW_PROXY_IP" --dport "$ALLOW_PROXY_PORT" -j RETURN
  local ep eip eport
  for ep in ${EXTRA_ALLOW_TCP:-}; do
    eip="${ep%:*}"; eport="${ep##*:}"
    [ -n "$eip" ] && [ -n "$eport" ] && iptables -A "$new" -p tcp -d "$eip" --dport "$eport" -j RETURN
  done
  iptables -A "$new" -j REJECT --reject-with icmp-port-unreachable

  # 2) hook it in at the very top BEFORE removing anything
  iptables -I DOCKER-USER 1 -i "$BR_IF" -j "$new"

  # 3) remove the old chain hook(s) and legacy v1 direct rules (any bridge)
  delete_matching_rules iptables "^-A DOCKER-USER .*-j ${old}\$"
  delete_matching_rules iptables "^-A DOCKER-USER (.* )?-i br-[0-9a-f]{12} (.* )?-j (RETURN|REJECT)( |\$)"
  iptables -F "$old" 2>/dev/null || true
  iptables -X "$old" 2>/dev/null || true

  # 4) IPv6: the bridge gets no public IPv6 at all
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -N DOCKER-USER 2>/dev/null || true
    ip6tables -C DOCKER-USER -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null \
      || ip6tables -I DOCKER-USER 1 -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable
    if docker_ok; then
      local l6 ifn
      while read -r l6; do
        ifn="$(sed -n 's/.*-i \(br-[0-9a-f]\{12\}\) .*/\1/p' <<<"$l6")"
        if [ -n "$ifn" ] && [ "$ifn" != "$BR_IF" ] && [ ! -e "/sys/class/net/$ifn" ]; then
          # shellcheck disable=SC2086
          ip6tables ${l6/#-A /-D } 2>/dev/null || true
        fi
      done < <(ip6tables -S DOCKER-USER 2>/dev/null | grep -E -- "-i br-[0-9a-f]{12} .*-j REJECT" || true)
    fi
  fi
}

lock_ok() {
  refresh_bridge_if
  local ch
  ch="$(active_chain)"
  [ -n "$ch" ] || return 1
  iptables -S "$ch" 2>/dev/null | tail -n 1 | grep -q -- "-j REJECT" || return 1
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -C DOCKER-USER -i "$BR_IF" -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null || return 1
  fi
  return 0
}

remove_firewall_lock() {
  refresh_bridge_if
  delete_matching_rules iptables "-j (${CHAIN_A}|${CHAIN_B})\$"
  delete_matching_rules iptables "^-A DOCKER-USER (.* )?-i ${BR_IF} "
  local c
  for c in "$CHAIN_A" "$CHAIN_B"; do iptables -F "$c" 2>/dev/null; iptables -X "$c" 2>/dev/null; done
  command -v ip6tables >/dev/null 2>&1 && delete_matching_rules ip6tables "^-A DOCKER-USER -i ${BR_IF} "
  return 0
}

check_proxy_once() {
  local out ip loc cfg
  cfg="$(probe_curl_cfg)"
  out="$(curl -fsSL -m 7 -K "$cfg" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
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

ccdt_cid() {
  docker ps --format '{{.ID}} {{.Names}}' | awk '/cc-desk-tunnel/ {print $1; exit}'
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
  # lock before and immediately after (re)starting, in case the network was recreated
  apply_firewall_lock
  /usr/local/bin/cc-desk-tunnel up >/dev/null 2>&1 || true
  apply_firewall_lock
  if ! lock_ok; then
    log_msg "🔴 拉起后防漏锁校验失败，立即停止 cc-desk-tunnel"
    /usr/local/bin/cc-desk-tunnel stop >/dev/null 2>&1 || true
    return 1
  fi
  return 0
}

run_daemon() {
  apply_firewall_lock
  log_msg "✅ ccdt-proxy-guard v2 守护启动 (网桥=${BR_IF}, 锁定出口=${EXPECTED_EXIT_IP}, 模式=${RECOVERY_MODE})"
  echo "HEALTHY|$(date '+%Y-%m-%d %H:%M:%S')|${EXPECTED_EXIT_IP}" > "$STATE_FILE"

  local fail_count=0 heal_count=0 tripped=0
  local res status detail

  while true; do
    if ! lock_ok; then
      log_msg "⚠️ 防漏锁缺失或网桥已变化，重新加锁 (网桥=${BR_IF})"
      apply_firewall_lock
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

container_curl_rc() {
  # $1 cid, rest = curl args; prints curl exit code
  local cid="$1"; shift
  docker exec "$cid" env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy -u ALL_PROXY -u all_proxy \
    curl -sS -o /dev/null --connect-timeout 4 -m 6 "$@" >/dev/null 2>&1
  echo $?
}

run_test_leak() {
  echo "================ 零泄漏防直连拦截演练 (Live Leak Test v2) ================"
  apply_firewall_lock
  local cid fail=0 out ip rc
  cid="$(ccdt_cid)"
  if [ -z "$cid" ]; then
    echo "当前 cc-desk-tunnel 容器未运行，请先启动容器再测试。"
    return 1
  fi

  echo "[测试 1] 正常路径：容器内经静态家宽代理访问 claude.ai，出口必须是 ${EXPECTED_EXIT_IP}"
  # proxy config goes in on stdin (curl -K -), so the credentials never appear in argv
  out="$(printf 'proxy = %s\n' "$(curl_quote "$PROBE_CURL_URL")" | docker exec -i "$cid" curl -fsS -m 10 -K - "https://claude.ai/cdn-cgi/trace" 2>/dev/null || true)"
  ip="$(printf '%s\n' "$out" | sed -n 's/^ip=//p' | head -n 1)"
  if [ "$ip" = "$EXPECTED_EXIT_IP" ]; then echo "  -> ✔ 出口 ${ip} ($(printf '%s\n' "$out" | sed -n 's/^loc=//p'))"; else echo "  -> ✘ 出口异常: ${ip:-无响应}"; fail=1; fi

  echo "[测试 2] 去掉代理按域名直连 claude.ai，必须被内核拒绝 (curl 退出码 7)"
  rc="$(container_curl_rc "$cid" https://claude.ai/cdn-cgi/trace)"
  if [ "$rc" = "7" ]; then echo "  -> ✔ 连接被拒 (rc=7)"; else echo "  -> ✘ 未按预期被拒 (rc=${rc}；0=直连成功即泄漏，6=仅 DNS 失败不能证明被拦)"; fail=1; fi

  echo "[测试 3] 去掉代理按 IP 直连 1.1.1.1:443 (绕过 DNS)，必须被内核拒绝"
  rc="$(container_curl_rc "$cid" https://1.1.1.1/cdn-cgi/trace)"
  if [ "$rc" = "7" ]; then echo "  -> ✔ 连接被拒 (rc=7)"; else echo "  -> ✘ 未按预期被拒 (rc=${rc})"; fail=1; fi

  echo "[测试 4] IPv6 旁路"
  if docker exec "$cid" sh -c 'grep -v -E "^(fe80|0000000000000000000000000000000)" /proc/net/if_inet6 2>/dev/null | grep -q .' 2>/dev/null; then
    rc="$(container_curl_rc "$cid" -6 https://[2606:4700:4700::1111]/cdn-cgi/trace)"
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

  echo "[测试 6] 锁结构：$(lock_ok && echo "✔ ${BR_IF} -> $(active_chain)，链尾 REJECT，IPv6 REJECT" || { echo '✘ 锁结构不完整'; false; })" || fail=1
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
    lock_ok && echo "✔ 防漏锁已应用: ${BR_IF} -> $(active_chain)" || { echo "✘ 防漏锁应用后校验失败"; exit 1; }
    ;;
  boot-lock)
    # runs before docker.service: never touch the docker CLI here
    NO_DOCKER=1
    apply_firewall_lock
    log_msg "🔒 开机提前加锁完成 (网桥=${BR_IF}, 链=$(active_chain))"
    ;;
  status)
    echo "================ CCDT 代理存活与零泄漏熔断状态 (v2) ================"
    echo "  • 守护服务状态 : $(systemctl is-active ccdt-proxy-guard 2>/dev/null || echo inactive)"
    echo "  • 开机提前加锁 : $(systemctl is-enabled ccdt-guard-lock 2>/dev/null || echo 未安装)"
    echo "  • 锁定唯一出口 : ${EXPECTED_EXIT_IP} (代理入口 ${ALLOW_PROXY_IP}:${ALLOW_PROXY_PORT})"
    echo "  • 额外白名单   : ${EXTRA_ALLOW_TCP:-无}"
    echo "  • 断线恢复模式 : ${RECOVERY_MODE}"
    if [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ]; then echo "  • Telegram报警 : 已启用 (Chat: ${TG_CHAT_ID})"
    elif [ -n "${TG_BOT_TOKEN:-}" ]; then echo "  • Telegram报警 : ✘ 未生效 (已填 Token 但缺 Chat ID，运行 ccdt-guard telegram 补齐)"
    else echo "  • Telegram报警 : 未启用"; fi
    if lock_ok; then
      echo "  • 内核防漏硬锁 : ✔ 已激活 (网桥 ${BR_IF} -> $(active_chain))"
    else
      echo "  • 内核防漏硬锁 : ✘ 未激活或不完整"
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
    echo "⚠️ 已停止守护服务并移除容器网桥直连限制 (开机提前加锁仍启用，重启后会恢复锁；彻底关闭: systemctl disable ccdt-guard-lock)。"
    ;;
  *)
    echo "用法: sudo ccdt-guard {status|test-leak|apply|resume|logs|telegram|disable-lock}"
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

printf "\n"
/usr/local/bin/ccdt-guard status
printf "\n"
/usr/local/bin/ccdt-guard test-leak
