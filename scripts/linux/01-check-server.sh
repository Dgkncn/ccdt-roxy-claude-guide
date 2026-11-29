#!/usr/bin/env bash
# 若误用 sh 调用则自动切换为 bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# ==============================================================================
# 第一步：远程 Linux 服务器环境 / IP 纯净度 / 网卡 MAC 指纹只读检测脚本
# 仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
# 联系推特: https://x.com/zixunclub (@zixunclub) | AI 商店: https://51xueai.org
# ==============================================================================

set -u

PROXY_URL="${CLAUDE_CHECK_PROXY:-}"
SAVE_ENV_FILE="/tmp/claude_server_baseline.env"

while [ $# -gt 0 ]; do
  case "$1" in
    -p|--proxy)
      PROXY_URL="${2:-}"
      SAVE_ENV_FILE="/tmp/claude_proxy_test.env"
      shift 2
      ;;
    --save-env)
      SAVE_ENV_FILE="${2:-/tmp/claude_server_baseline.env}"
      shift 2
      ;;
    -h|--help)
      echo "用法: bash $0 [--proxy <http://user:pass@ip:port|socks5h://...>]"
      exit 0
      ;;
    *)
      echo "未知参数: $1 (使用 --help 查看说明)"
      exit 1
      ;;
  esac
done

if [ -t 1 ]; then
  C_RESET="\033[0m"; C_BOLD="\033[1m"; C_GREEN="\033[32m"
  C_YELLOW="\033[33m"; C_RED="\033[31m"; C_CYAN="\033[36m"
else
  C_RESET=""; C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""
fi

ok()   { printf "  ${C_GREEN}[通过]${C_RESET} %s\n" "$1"; }
warn() { printf "  ${C_YELLOW}[警告]${C_RESET} %s\n" "$1"; }
fail() { printf "  ${C_RED}[风险]${C_RESET} %s\n" "$1"; }
info() { printf "  ${C_CYAN}[信息]${C_RESET} %s\n" "$1"; }
sec()  { printf "\n${C_BOLD}=== %s ===${C_RESET}\n" "$1"; }

json_str() {
  printf '%s' "$1" | tr -d '\r\n' | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}
json_raw() {
  printf '%s' "$1" | tr -d '\r\n' | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\([^,}[:space:]]*\).*/\1/p" | head -n 1
}

CURL_PROXY_ARGS=()
[ -n "$PROXY_URL" ] && CURL_PROXY_ARGS=(-x "$PROXY_URL")

http_get() {
  local url="$1"; shift
  curl -fsSL -m 10 "${CURL_PROXY_ARGS[@]}" "$@" "$url" 2>/dev/null || true
}

classify_mac_oui() {
  local mac_lc
  mac_lc="$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr '-' ':')"
  local prefix="${mac_lc:0:8}"
  local second_hex="${mac_lc:1:1}"
  case "$prefix" in
    52:54:00) echo "QEMU/KVM 虚拟网卡" ;;
    00:0c:29|00:50:56|00:05:69) echo "VMware 虚拟网卡" ;;
    00:15:5d) echo "Hyper-V 虚拟网卡" ;;
    08:00:27|0a:00:27) echo "VirtualBox 虚拟网卡" ;;
    00:16:3e) echo "Xen 虚拟网卡" ;;
    bc:24:11) echo "Proxmox VE 虚拟网卡" ;;
    02:42:ac*) echo "Docker 容器网桥" ;;
    00:1c:42) echo "Parallels 虚拟网卡" ;;
    *)
      case "$second_hex" in
        2|6|a|e) echo "本地管理/云平台虚拟或随机 MAC (LAA)" ;;
        *)       echo "物理硬件厂商 OUI (真实网卡特征)" ;;
      esac
      ;;
  esac
}

printf "${C_BOLD}======================================================================${C_RESET}\n"
printf "${C_BOLD}   第一步：远程服务器 Claude 风控标准 & CC-Desk-Tunnel 环境检测       ${C_RESET}\n"
printf "${C_BOLD}======================================================================${C_RESET}\n"
[ -n "$PROXY_URL" ] && info "当前指定代理出口复测模式"

# 1. 硬件与系统检查
sec "1. 服务器硬件与 CC-Desk-Tunnel 部署兼容性"
OS_TYPE="$(uname -s)"
ARCH="$(uname -m)"
KERNEL="$(uname -r)"
CCDT_READY=1

if [ "$OS_TYPE" = "Linux" ]; then
  OS_NAME="$(grep -E '^PRETTY_NAME=' /etc/os-release 2>/dev/null | cut -d= -f2- | tr -d '"' || uname -sr)"
  CPU_CORES="$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)"
  VIRT="$(systemd-detect-virt 2>/dev/null || echo "unknown")"
  MEM_TOTAL_MB="$(awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)"
  MEM_AVAIL_MB="$(awk '/MemAvailable:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)"
  SWAP_TOTAL_MB="$(awk '/SwapTotal:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)"
else
  OS_NAME="$OS_TYPE $(sw_vers -productVersion 2>/dev/null || true)"
  CPU_CORES="$(sysctl -n hw.ncpu 2>/dev/null || echo 1)"
  VIRT="physical"
  MEM_BYTES="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
  MEM_TOTAL_MB=$((MEM_BYTES / 1024 / 1024))
  MEM_AVAIL_MB="$MEM_TOTAL_MB"
  SWAP_TOTAL_MB=0
fi
DISK_FREE_GB="$(df -Pk / 2>/dev/null | awk 'NR==2 {print int($4/1024/1024)}' || echo 0)"

info "系统环境 : $OS_NAME ($ARCH, Kernel: $KERNEL)"
info "CPU/虚拟化: ${CPU_CORES} 核 | 虚拟化: ${VIRT}"
info "内存/磁盘 : 总计 ${MEM_TOTAL_MB} MB (可用 ${MEM_AVAIL_MB} MB) | Swap: ${SWAP_TOTAL_MB} MB | 剩余磁盘: ${DISK_FREE_GB} GB"

case "$ARCH" in
  x86_64|amd64) ok "CPU 架构 ($ARCH)：原生完整支持" ;;
  aarch64|arm64) ok "CPU 架构 ($ARCH)：支持预构建镜像与 ccdt" ;;
  *) warn "CPU 架构 ($ARCH)：非主流架构，可能需源码构建"; CCDT_READY=0 ;;
esac

if [ "$MEM_TOTAL_MB" -ge 1800 ]; then
  ok "物理内存充足 (${MEM_TOTAL_MB} MB)"
elif [ "$MEM_TOTAL_MB" -ge 900 ]; then
  warn "小内存机型 (${MEM_TOTAL_MB} MB)：部署时将自动设置 PROXY_MAX_RUNS='1' 保护内存"
else
  warn "内存低于 900 MB (${MEM_TOTAL_MB} MB)：建议仅运行轻量 ccdt 客户端或增加 Swap"
fi

if [ "$DISK_FREE_GB" -ge 5 ]; then
  ok "磁盘空间充足 (剩余 ${DISK_FREE_GB} GB)"
else
  fail "磁盘剩余不足 5 GB (${DISK_FREE_GB} GB)"
  CCDT_READY=0
fi

if command -v docker >/dev/null 2>&1; then
  ok "已安装 Docker: $(docker --version 2>/dev/null | head -n 1)"
else
  warn "尚未安装 Docker (第二步部署脚本将引导安装)"
fi

if command -v ss >/dev/null 2>&1 && ss -tln 2>/dev/null | grep -qE ':8787[[:space:]]'; then
  info "端口状态 : TCP 8787 已有监听服务 (可能已部署 cc-desk-tunnel)"
else
  ok "端口状态 : 默认控制端口 TCP 8787 空闲可用"
fi

# 2. 网卡 MAC 与 IPv6 硬件泄漏
sec "2. 网卡 MAC 地址与虚拟化指纹检测"
if [ -d /sys/class/net ]; then
  for devpath in /sys/class/net/*; do
    dev="$(basename "$devpath")"
    [ "$dev" = "lo" ] && continue
    mac="$(cat "$devpath/address" 2>/dev/null || true)"
    state="$(cat "$devpath/operstate" 2>/dev/null || echo "unknown")"
    if [ -n "$mac" ] && [ "$mac" != "00:00:00:00:00:00" ]; then
      info "网卡 ${dev} (${state}) -> MAC: ${mac}  [$(classify_mac_oui "$mac")]"
    fi
  done
fi

# 3. 出口 IP 与 Claude 四大风控指标
sec "3. 出口 IP 纯净度与 Claude 登录标准检测"
CLAUDE_TRACE="$(http_get "https://claude.ai/cdn-cgi/trace")"
CF_TRACE="$(http_get "https://1.1.1.1/cdn-cgi/trace")"
CLAUDE_IP="$(printf '%s\n' "$CLAUDE_TRACE" | sed -n 's/^ip=//p' | head -n 1)"
CLAUDE_LOC="$(printf '%s\n' "$CLAUDE_TRACE" | sed -n 's/^loc=//p' | head -n 1)"
CLAUDE_COLO="$(printf '%s\n' "$CLAUDE_TRACE" | sed -n 's/^colo=//p' | head -n 1)"
CF_IP="$(printf '%s\n' "$CF_TRACE" | sed -n 's/^ip=//p' | head -n 1)"
IPV6_OUT="$(curl -6 -fsSL -m 5 "${CURL_PROXY_ARGS[@]}" "https://api64.ipify.org" 2>/dev/null || true)"

TRUST_SCORE=0
IS_RESIDENTIAL="false"
IS_DATACENTER="true"
ABUSER_SCORE="unknown"
BLACKLIST_HIT="0"
IP_COUNTRY=""
IP_CITY=""
IP_ISP=""
COMPANY_TYPE=""
IP_TZ=""
RESTRICTED_LOC=0

if [ -z "$CLAUDE_IP" ]; then
  fail "无法连接 https://claude.ai/cdn-cgi/trace，请检查网络连通性！"
else
  info "Claude 出口 IP : ${CLAUDE_IP} (地区: ${CLAUDE_LOC}, CF 节点: ${CLAUDE_COLO})"
  if [ -n "$CF_IP" ] && [ "$CF_IP" != "$CLAUDE_IP" ]; then
    warn "分流出口不一致: 1.1.1.1=${CF_IP} vs claude.ai=${CLAUDE_IP}"
  else
    ok "出口路由一致: 默认出口与 claude.ai 出口均为 ${CLAUDE_IP}"
  fi

  case "$CLAUDE_LOC" in
    CN|HK|MO|RU|KP|IR|SY)
      RESTRICTED_LOC=1
      fail "出口处于 Anthropic 受限封锁地区 (${CLAUDE_LOC})！"
      ;;
    *)
      ok "出口国家/地区 (${CLAUDE_LOC}) 在官方支持范围内"
      ;;
  esac

  if [ -n "$IPV6_OUT" ] && printf '%s' "$IPV6_OUT" | grep -qi ':.*ff:fe'; then
    warn "公网 IPv6 (${IPV6_OUT}) 含 ff:fe (EUI-64)，会暴露网卡真实 MAC 地址"
  fi

  IPRISK_JSON="$(http_get "https://ip.net.coffee/api/iprisk/${CLAUDE_IP}" -H "Referer: https://ip.net.coffee/claude/")"
  TRUST_SCORE="$(json_raw "$IPRISK_JSON" "trust_score")"
  IS_DATACENTER="$(json_raw "$IPRISK_JSON" "is_datacenter")"
  IS_RESIDENTIAL="$(json_raw "$IPRISK_JSON" "isResidential")"
  IS_PROXY="$(json_raw "$IPRISK_JSON" "is_proxy")"
  IS_VPN="$(json_raw "$IPRISK_JSON" "is_vpn")"
  IS_TOR="$(json_raw "$IPRISK_JSON" "is_tor")"
  IS_ABUSER="$(json_raw "$IPRISK_JSON" "is_abuser")"
  COMPANY_TYPE="$(json_str "$IPRISK_JSON" "company_type")"
  IP_ISP="$(json_str "$IPRISK_JSON" "company_name")"
  ASN_NUM="$(json_raw "$IPRISK_JSON" "asn")"
  ABUSER_SCORE="$(json_str "$IPRISK_JSON" "abuser_score")"
  IP_COUNTRY="$(json_str "$IPRISK_JSON" "country")"
  IP_CITY="$(json_str "$IPRISK_JSON" "city")"
  IP_TZ="$(json_str "$IPRISK_JSON" "timezone")"

  if [ -z "$IP_TZ" ]; then
    IPAPI_JSON="$(http_get "http://ip-api.com/json/${CLAUDE_IP}?fields=country,city,timezone,isp")"
    IP_COUNTRY="$(json_str "$IPAPI_JSON" "country")"
    IP_CITY="$(json_str "$IPAPI_JSON" "city")"
    IP_TZ="$(json_str "$IPAPI_JSON" "timezone")"
    IP_ISP="$(json_str "$IPAPI_JSON" "isp")"
  fi

  info "IP 归属与运营商: ${IP_COUNTRY} / ${IP_CITY} | ${IP_ISP:-未知} (AS${ASN_NUM:-?}, 类型: ${COMPANY_TYPE:-?})"
  info "历史滥用评分   : ${ABUSER_SCORE:-未知}"

  if [ -n "$TRUST_SCORE" ] && [ "$TRUST_SCORE" != "null" ] && [ "$TRUST_SCORE" -ge 90 ] 2>/dev/null; then
    ok "[标准1] ip.net.coffee 信任分: ${TRUST_SCORE} / 100 (>= 90 达标)"
  elif [ -n "$TRUST_SCORE" ] && [ "$TRUST_SCORE" != "null" ]; then
    fail "[标准1] ip.net.coffee 信任分: ${TRUST_SCORE} / 100 (未达 90 分标准)"
  else
    TRUST_SCORE=0
    warn "[标准1] ip.net.coffee 暂未返回评分"
  fi

  if [ "$IS_RESIDENTIAL" = "true" ] && [ "$IS_DATACENTER" = "false" ]; then
    ok "IP 原生属性    : 住宅家宽 ISP (Residential=true, Datacenter=false)"
  else
    fail "IP 原生属性    : 机房/非住宅 IP (Residential=${IS_RESIDENTIAL:-false}, Datacenter=${IS_DATACENTER:-true})"
  fi

  if [ "$IS_VPN" = "true" ] || [ "$IS_PROXY" = "true" ] || [ "$IS_TOR" = "true" ] || [ "$IS_ABUSER" = "true" ]; then
    BLACKLIST_HIT="1"
    fail "黑名单标记告警 : VPN=${IS_VPN} Proxy=${IS_PROXY} Tor=${IS_TOR} Abuser=${IS_ABUSER}"
  else
    ok "黑名单标记检查 : 全部清白 (无 VPN/Proxy/Tor/Abuser 标记)"
  fi

  info "[标准3] ping0.cc 纯净度复核直链: https://ping0.cc/ip/${CLAUDE_IP}"
fi

# DNS 泄漏检查
RAND_HEX="$(LC_ALL=C tr -dc 'a-f0-9' </dev/urandom 2>/dev/null | head -c 12 || date +%s)"
EDNS_JSON="$(http_get "http://${RAND_HEX}.edns.ip-api.com/json")"
DNS_GEO="$(printf '%s' "$EDNS_JSON" | tr -d '\r\n' | sed -n 's/.*"geo"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
DNS_IP="$(printf '%s' "$EDNS_JSON" | tr -d '\r\n' | sed -n 's/.*"ip"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
DNS_LEAK=0
if [ -n "$DNS_IP" ]; then
  if printf '%s' "$DNS_GEO" | grep -qiE 'China|Hong Kong|Macau'; then
    DNS_LEAK=1
    fail "[标准2] DNS 泄漏告警: 递归 DNS (${DNS_IP} - ${DNS_GEO}) 暴露中国大陆/港澳！"
  else
    ok "[标准2] DNS 出口检查: ${DNS_IP} (${DNS_GEO})，无国内泄漏"
  fi
elif [ -r /etc/resolv.conf ]; then
  NS_LIST="$(awk '/^nameserver/ {print $2}' /etc/resolv.conf | paste -sd ',' -)"
  info "[标准2] 系统配置 DNS: ${NS_LIST:-未知}"
fi

# 4. 本地环境特征评分 (<30 达标)
sec "4. 本地环境特征风控评分 (对齐 fuck-claude.com，目标 < 30)"
ENV_RISK=5
SYS_TZ="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
[ -z "$SYS_TZ" ] && [ -L /etc/localtime ] && SYS_TZ="$(readlink /etc/localtime | sed 's|.*/zoneinfo/||')"
[ -z "$SYS_TZ" ] && SYS_TZ="${TZ:-UTC}"

case "$SYS_TZ" in
  Asia/Shanghai|Asia/Urumqi|Asia/Chongqing|Asia/Harbin|PRC)
    ENV_RISK=$((ENV_RISK + 25))
    fail "系统时区为大陆时区 (${SYS_TZ}) [+25 分]" ;;
  Asia/Hong_Kong|Asia/Macau|Asia/Taipei)
    ENV_RISK=$((ENV_RISK + 15))
    warn "系统时区为港澳台时区 (${SYS_TZ}) [+15 分]" ;;
  *)
    ok "系统时区检查: ${SYS_TZ} [+0 分]" ;;
esac

if [ -n "$IP_TZ" ] && [ "$SYS_TZ" != "$IP_TZ" ]; then
  warn "时区与出口 IP 不一致: 当前=${SYS_TZ}，出口归属地=${IP_TZ} (第二步部署将自动对齐)"
elif [ -n "$IP_TZ" ]; then
  ok "时区与出口 IP 归属地完全一致 (${SYS_TZ})"
fi

UTC_OFFSET="$(date +%z 2>/dev/null || echo "")"
[ "$UTC_OFFSET" = "+0800" ] && { ENV_RISK=$((ENV_RISK + 14)); warn "UTC 偏移为 +0800 [+14 分]"; } || ok "UTC 偏移检查: ${UTC_OFFSET} [+0 分]"

CUR_LANG="${LC_ALL:-${LANG:-en_US.UTF-8}}"
case "$(printf '%s' "$CUR_LANG" | tr 'A-Z' 'a-z')" in
  zh_cn*|zh-cn*|*hans*) ENV_RISK=$((ENV_RISK + 30)); fail "语言为简体中文 (${CUR_LANG}) [+30 分]" ;;
  zh*) ENV_RISK=$((ENV_RISK + 15)); warn "语言含中文 (${CUR_LANG}) [+15 分]" ;;
  *) ok "系统语言检查: ${CUR_LANG} [+0 分]" ;;
esac

if command -v fc-list >/dev/null 2>&1; then
  CN_FONTS="$(fc-list : family 2>/dev/null | grep -iE 'Microsoft YaHei|SimSun|SimHei|DengXian|PingFang SC|Noto Sans CJK SC|WenQuanYi|HarmonyOS' | head -n 2 | tr '\n' ' ' || true)"
  [ -n "$CN_FONTS" ] && { ENV_RISK=$((ENV_RISK + 20)); warn "检测到中文字体库 (${CN_FONTS}) [+20 分]"; } || ok "中文字体检查: 未检出简体字库 [+0 分]"
else
  ok "中文字体检查: 纯净无字库 [+0 分]"
fi

if [ "$ENV_RISK" -lt 30 ]; then
  ok "[标准4] 本地环境风控估算分: ${ENV_RISK} / 100 (< 30 达标)"
else
  fail "[标准4] 本地环境风控估算分: ${ENV_RISK} / 100 (>= 30 超标)"
fi

# 判定是否原生达标
QUALIFIED=0
if [ "$RESTRICTED_LOC" -eq 0 ] && [ "$DNS_LEAK" -eq 0 ] && [ "$BLACKLIST_HIT" -eq 0 ] \
   && [ "${TRUST_SCORE:-0}" -ge 90 ] 2>/dev/null && [ "$IS_RESIDENTIAL" = "true" ] && [ "$ENV_RISK" -lt 30 ]; then
  QUALIFIED=1
fi

# 写入结构化快照文件，供第二步 02-deploy-server.sh 直接读取生成对比表格
cat > "$SAVE_ENV_FILE" <<EOF
CHK_IP='${CLAUDE_IP:-unknown}'
CHK_LOC='${CLAUDE_LOC:-unknown}'
CHK_COUNTRY='${IP_COUNTRY:-unknown}'
CHK_CITY='${IP_CITY:-unknown}'
CHK_ISP='${IP_ISP:-unknown}'
CHK_COMPANY_TYPE='${COMPANY_TYPE:-unknown}'
CHK_TRUST_SCORE='${TRUST_SCORE:-0}'
CHK_RESIDENTIAL='${IS_RESIDENTIAL:-false}'
CHK_DATACENTER='${IS_DATACENTER:-true}'
CHK_ABUSER_SCORE='${ABUSER_SCORE:-unknown}'
CHK_BLACKLIST='${BLACKLIST_HIT:-0}'
CHK_IP_TZ='${IP_TZ:-UTC}'
CHK_SYS_TZ='${SYS_TZ:-UTC}'
CHK_ENV_RISK='${ENV_RISK:-5}'
CHK_MEM_MB='${MEM_TOTAL_MB:-0}'
CHK_AVAIL_MB='${MEM_AVAIL_MB:-0}'
CHK_QUALIFIED='${QUALIFIED}'
EOF
chmod 600 "$SAVE_ENV_FILE" 2>/dev/null || true

sec "5. 第一步最终判定与下一步指引"
if [ "$QUALIFIED" -eq 1 ]; then
  ok "判定结果：【服务器原生环境满足标准 (走分支 2A)】"
  info "下一步执行部署脚本，预览达标表格确认后即可直接安装 ccdt："
  printf "    ${C_GREEN}sudo bash 02-deploy-server.sh${C_RESET}\n\n"
else
  warn "判定结果：【服务器原生环境不满足直登标准 (走分支 2B：挂载静态家宽代理)】"
  info "请准备一条 >=90 分的静态家宽代理 (格式 IP:端口:账号:密码)，运行第二步脚本进行挂代理重测对比与部署："
  printf "    ${C_YELLOW}sudo bash 02-deploy-server.sh${C_RESET}\n\n"
fi
