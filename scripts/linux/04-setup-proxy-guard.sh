#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# ==============================================================================
# 第四步：代理存活监测 + Linux 内核 0ms 防漏锁 + 自动切断/自愈守护脚本 (Kill-Switch)
#   • 第一层：iptables DOCKER-USER + ip6tables 容器专属网桥白名单硬锁 (0ms 阻断任何直连漏 IP)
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

P_HOST=""; P_PORT=""; P_USER=""; P_PASS=""
if [[ "$RAW_PROXY" =~ ^(https?|socks5h?)://([^:@]+):([^@]+)@([^:/]+):([0-9]+)$ ]]; then
  P_USER="${BASH_REMATCH[2]}"
  P_PASS="${BASH_REMATCH[3]}"
  P_HOST="${BASH_REMATCH[4]}"
  P_PORT="${BASH_REMATCH[5]}"
else
  IFS=':' read -r P_HOST P_PORT P_USER P_PASS <<< "$RAW_PROXY"
fi

if [ -z "$P_HOST" ] || [ -z "$P_PORT" ] || [ -z "${P_USER:-}" ] || [ -z "${P_PASS:-}" ]; then
  fail "代理格式解析失败，请确保符合 IP:端口:账号:密码 格式！"
  exit 1
fi

info "正在通过该代理探测连通性与当前唯一合法出口 IP..."
PROBE_CURL_URL=""
TRACE_OUT=""
if TRACE_OUT="$(curl -fsSL -m 10 -x "http://${P_USER}:${P_PASS}@${P_HOST}:${P_PORT}" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null)" && printf '%s' "$TRACE_OUT" | grep -q "^ip="; then
  PROBE_CURL_URL="http://${P_USER}:${P_PASS}@${P_HOST}:${P_PORT}"
elif TRACE_OUT="$(curl -fsSL -m 10 -x "socks5h://${P_USER}:${P_PASS}@${P_HOST}:${P_PORT}" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null)" && printf '%s' "$TRACE_OUT" | grep -q "^ip="; then
  PROBE_CURL_URL="socks5h://${P_USER}:${P_PASS}@${P_HOST}:${P_PORT}"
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
  printf "| %-20s | %-52s |\n" "内核防漏硬锁" "DOCKER-USER 出站白名单 + 阻断容器全部公网 IPv6"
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

# 1. 保存配置文件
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
EOF
chmod 600 "$CONF_FILE"

# 2. 生成核心守护与管理一体化程序 /usr/local/bin/ccdt-guard
cat > /usr/local/bin/ccdt-guard <<'GUARD_EOF'
#!/usr/bin/env bash
set -uo pipefail

CONF_FILE="/etc/ccdt-guard/guard.conf"
LOG_FILE="/var/log/ccdt-proxy-guard.log"
STATE_FILE="/run/ccdt-guard.state"

if [ ! -f "$CONF_FILE" ]; then
  echo "配置文件不存在: $CONF_FILE" >&2
  exit 1
fi
# shellcheck disable=SC1090
source "$CONF_FILE"

log_msg() {
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "[$ts] $1" | tee -a "$LOG_FILE" >/dev/null
}

send_tg() {
  local msg="$1"
  if [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ]; then
    curl -fsSL -m 8 -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
      -d "chat_id=${TG_CHAT_ID}" \
      --data-urlencode "text=${msg}" >/dev/null 2>&1 || true
  fi
}

refresh_bridge_if() {
  if [ -n "${NET_NAME:-}" ] && docker network inspect "$NET_NAME" >/dev/null 2>&1; then
    local nid
    nid="$(docker network inspect -f '{{.Id}}' "$NET_NAME" 2>/dev/null || true)"
    [ -n "$nid" ] && BR_IF="br-${nid:0:12}"
  fi
}

apply_firewall_lock() {
  refresh_bridge_if
  iptables -N DOCKER-USER 2>/dev/null || true
  # 先清理旧的同网桥规则，避免重复堆叠
  while iptables -S DOCKER-USER 2>/dev/null | grep -q -- "-i ${BR_IF} "; do
    local rule
    rule="$(iptables -S DOCKER-USER | grep -m 1 -- "-i ${BR_IF} " | sed 's/^-A /-D /')"
    # shellcheck disable=SC2086
    iptables $rule 2>/dev/null || break
  done

  # 按逆序插入 DOCKER-USER 顶部（最终执行顺序：1.已建立连接回包 -> 2.私有内网/网桥 -> 3.DNS 1.1.1.1 -> 4.唯一静态代理IP:端口 -> 5.其余公网出站一律0ms REJECT!）
  iptables -I DOCKER-USER 1 -i "$BR_IF" -j REJECT --reject-with icmp-port-unreachable
  iptables -I DOCKER-USER 1 -i "$BR_IF" -p tcp -d "$ALLOW_PROXY_IP" --dport "$ALLOW_PROXY_PORT" -j RETURN
  iptables -I DOCKER-USER 1 -i "$BR_IF" -p udp -d 1.1.1.1 --dport 53 -j RETURN
  iptables -I DOCKER-USER 1 -i "$BR_IF" -d 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,127.0.0.0/8 -j RETURN
  iptables -I DOCKER-USER 1 -i "$BR_IF" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN

  # 彻底阻断该容器网桥一切公网 IPv6 转发防旁路泄漏
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -N DOCKER-USER 2>/dev/null || true
    ip6tables -C DOCKER-USER -i "$BR_IF" -j REJECT 2>/dev/null || ip6tables -I DOCKER-USER 1 -i "$BR_IF" -j REJECT 2>/dev/null || true
  fi
}

remove_firewall_lock() {
  refresh_bridge_if
  while iptables -S DOCKER-USER 2>/dev/null | grep -q -- "-i ${BR_IF} "; do
    local rule
    rule="$(iptables -S DOCKER-USER | grep -m 1 -- "-i ${BR_IF} " | sed 's/^-A /-D /')"
    # shellcheck disable=SC2086
    iptables $rule 2>/dev/null || break
  done
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -D DOCKER-USER -i "$BR_IF" -j REJECT 2>/dev/null || true
  fi
}

check_proxy_once() {
  local out ip loc
  out="$(curl -fsSL -m 7 -x "$PROBE_CURL_URL" "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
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
  local reason="$1"
  log_msg "🔴 [紧急熔断触发] 原因: ${reason} —— 正在立即切断全部 Claude 进程与连接！"
  local cid
  cid="$(docker ps --format '{{.ID}} {{.Names}}' | awk '/cc-desk-tunnel/ {print $1; exit}')"
  if [ -n "$cid" ]; then
    docker exec "$cid" pkill -KILL -f claude 2>/dev/null || true
  fi
  /usr/local/bin/cc-desk-tunnel stop >/dev/null 2>&1 || docker stop "$cid" >/dev/null 2>&1 || true
  echo "TRIPPED|$(date '+%Y-%m-%d %H:%M:%S')|${reason}" > "$STATE_FILE"
  send_tg "🚨 [CCDT 紧急熔断报警]
检测到静态家宽代理异常，已立即切断所有 Claude 连接活动！
• 触发原因: ${reason}
• 保护静态IP: ${EXPECTED_EXIT_IP}
• 真实机房IP防漏: 内核防火墙已 100% 拦截，零泄漏
• 当前恢复策略: ${RECOVERY_MODE}"
}

run_daemon() {
  apply_firewall_lock
  log_msg "✅ ccdt-proxy-guard 守护启动 (网桥=${BR_IF}, 锁定出口=${EXPECTED_EXIT_IP}, 模式=${RECOVERY_MODE})"
  echo "HEALTHY|$(date '+%Y-%m-%d %H:%M:%S')|${EXPECTED_EXIT_IP}" > "$STATE_FILE"

  local fail_count=0
  local heal_count=0
  local tripped=0

  while true; do
    # 每次循环确保 DOCKER-USER 第一条硬锁仍在（防 Docker 重启冲掉规则）
    if ! iptables -S DOCKER-USER 2>/dev/null | grep -q -- "-i ${BR_IF} -j REJECT"; then
      apply_firewall_lock
    fi

    local res status detail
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
            apply_firewall_lock
            log_msg "🟢 连续 ${HEAL_THRESHOLD} 次确认原静态家宽 (${EXPECTED_EXIT_IP}) 恢复正常，正在自动拉起 cc-desk-tunnel..."
            /usr/local/bin/cc-desk-tunnel up >/dev/null 2>&1 || true
            tripped=0
            fail_count=0
            heal_count=0
            echo "HEALTHY|$(date '+%Y-%m-%d %H:%M:%S')|${detail}" > "$STATE_FILE"
            send_tg "🟢 [CCDT 自动恢复通知]
静态家宽代理已连续 ${HEAL_THRESHOLD} 次通过原 IP 校验 (${detail})，cc-desk-tunnel 服务已安全自动恢复上线！"
          fi
        else
          heal_count=0
        fi
      fi
      sleep "${HEAL_INTERVAL:-20}"
    fi
  done
}

case "${1:-status}" in
  daemon)
    run_daemon
    ;;
  status)
    echo "================ CCDT 代理存活与零泄漏熔断状态 ================"
    echo "  • 守护服务状态 : $(systemctl is-active ccdt-proxy-guard 2>/dev/null || echo inactive)"
    echo "  • 锁定唯一出口 : ${EXPECTED_EXIT_IP} (代理入口 ${ALLOW_PROXY_IP}:${ALLOW_PROXY_PORT})"
    echo "  • 断线恢复模式 : ${RECOVERY_MODE}"
    echo "  • Telegram报警 : $([ -n "${TG_BOT_TOKEN:-}" ] && echo "已启用 (Chat: ${TG_CHAT_ID})" || echo "未启用")"
    refresh_bridge_if
    if iptables -S DOCKER-USER 2>/dev/null | grep -q -- "-i ${BR_IF} -j REJECT"; then
      echo "  • 内核防漏硬锁 : ✔ 已激活 (网桥 ${BR_IF} 禁止一切非代理公网直连)"
    else
      echo "  • 内核防漏硬锁 : ✘ 未激活"
    fi
    [ -f "$STATE_FILE" ] && echo "  • 最近巡检记录 : $(cat "$STATE_FILE")"
    echo "  • 当前实时探测 : $(check_proxy_once || true)"
    echo "==============================================================="
    ;;
  test-leak)
    echo "================ 零泄漏防直连拦截演练 (Live Leak Test) ================"
    apply_firewall_lock
    CID="$(docker ps --format '{{.ID}} {{.Names}}' | awk '/cc-desk-tunnel/ {print $1; exit}')"
    if [ -z "$CID" ]; then
      echo "当前 cc-desk-tunnel 容器未运行，请先启动容器再测试。"
      exit 1
    fi
    echo "[测试 1] 模拟正常对话：在容器内经静态家宽代理访问 claude.ai ..."
    OUT1="$(docker exec "$CID" curl -fsSL -m 8 -x "$PROBE_CURL_URL" "https://claude.ai/cdn-cgi/trace" 2>/dev/null | grep -E '^(ip|loc)=' | tr '\n' ' ' || echo 'FAIL')"
    echo "  -> 返回结果: ${OUT1}"

    echo "[测试 2] 模拟代理失效/绕过：在容器内强行清空代理变量，尝试用真实机房 IP 直连 claude.ai ..."
    if docker exec "$CID" env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy curl -fsSL -m 4 "https://claude.ai/cdn-cgi/trace" >/dev/null 2>&1; then
      echo "  -> [✘ 警告] 直连竟然成功了，请检查防火墙规则！"
      exit 1
    else
      echo "  -> [✔ 拦截成功] 内核防火墙在 0 毫秒内直接拒绝了直连数据包 (Connection refused)，真实 IP 零泄漏！"
    fi
    echo "======================================================================="
    ;;
  resume)
    echo "正在重新检测静态代理状态..."
    RES="$(check_proxy_once || true)"
    if [[ "$RES" == OK* ]]; then
      apply_firewall_lock
      /usr/local/bin/cc-desk-tunnel up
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
    sed -i '/^TG_BOT_TOKEN=/d;/^TG_CHAT_ID=/d' "$CONF_FILE"
    echo "TG_BOT_TOKEN='${nt}'" >> "$CONF_FILE"
    echo "TG_CHAT_ID='${nc}'" >> "$CONF_FILE"
    systemctl restart ccdt-proxy-guard
    echo "✅ Telegram 报警设置已更新并重启守护进程！"
    if [ -n "$nt" ] && [ -n "$nc" ]; then
      TG_BOT_TOKEN="$nt" TG_CHAT_ID="$nc" send_tg "✅ [CCDT-Guard] Telegram 报警配置已更新生效！锁定出口: ${EXPECTED_EXIT_IP}"
      echo "已发送测试通知到 Telegram。"
    fi
    ;;
  disable-lock)
    systemctl stop ccdt-proxy-guard 2>/dev/null || true
    remove_firewall_lock
    echo "⚠️ 已停止守护服务并移除容器网桥直连限制。"
    ;;
  *)
    echo "用法: sudo ccdt-guard {status|test-leak|resume|logs|telegram|disable-lock}"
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

systemctl daemon-reload
systemctl enable --now ccdt-proxy-guard
sleep 2

printf "\n"
/usr/local/bin/ccdt-guard status
printf "\n"
/usr/local/bin/ccdt-guard test-leak
