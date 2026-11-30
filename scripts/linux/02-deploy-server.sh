#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# ==============================================================================
# 第二步 (Linux 服务端)：预览对比交互确认 + 自动部署 CC-Desk-Tunnel & ccdt
#   • 分支 2A (原生达标)：打印达标汇总预览表 -> 交互确认下一步 -> 部署服务端 + 可选开服务器带密代理(供3.1用)
#   • 分支 2B (原生不达标)：输入框填静态家宽(解析预览) -> Linux 重测 -> 打印【原始 vs 代理双列对比表】 -> 交互确认下一步 -> 全链路绑定部署
# 仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
# 联系推特: https://x.com/zixunclub (@zixunclub)
# ==============================================================================

set -euo pipefail

# 支持通过 curl | sudo bash 管道执行时仍从终端读取交互输入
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
  fail "请使用 root 权限运行本脚本: sudo bash $0"
  exit 1
fi

json_str() {
  printf '%s' "$1" | tr -d '\r\n' | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}
json_raw() {
  printf '%s' "$1" | tr -d '\r\n' | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\([^,}[:space:]]*\).*/\1/p" | head -n 1
}

# 内置指标采集函数（可在无外部文件时独立完成原始检测与代理复测）
probe_metrics() {
  local proxy_arg="${1:-}"
  local out_file="${2:-/tmp/claude_probe.env}"
  local c_args=()
  [ -n "$proxy_arg" ] && c_args=(-x "$proxy_arg")

  local trace ip loc risk_json score is_res is_dc abuser isp ctype country city iptz systz env_risk mem_mb avail_mb qual
  trace="$(curl -fsSL -m 10 "${c_args[@]}" "https://claude.ai/cdn-cgi/trace" 2>/dev/null || true)"
  ip="$(printf '%s\n' "$trace" | sed -n 's/^ip=//p' | head -n 1)"
  loc="$(printf '%s\n' "$trace" | sed -n 's/^loc=//p' | head -n 1)"

  score=0; is_res="false"; is_dc="true"; abuser="unknown"; isp="unknown"; ctype="unknown"
  country=""; city=""; iptz=""

  if [ -n "$ip" ]; then
    risk_json="$(curl -fsSL -m 10 "${c_args[@]}" -H "Referer: https://ip.net.coffee/claude/" "https://ip.net.coffee/api/iprisk/${ip}" 2>/dev/null || true)"
    score="$(json_raw "$risk_json" "trust_score")"
    [ -z "$score" ] || [ "$score" = "null" ] && score=0
    is_res="$(json_raw "$risk_json" "isResidential")"
    is_dc="$(json_raw "$risk_json" "is_datacenter")"
    abuser="$(json_str "$risk_json" "abuser_score")"
    isp="$(json_str "$risk_json" "company_name")"
    ctype="$(json_str "$risk_json" "company_type")"
    country="$(json_str "$risk_json" "country")"
    city="$(json_str "$risk_json" "city")"
    iptz="$(json_str "$risk_json" "timezone")"
    if [ -z "$iptz" ]; then
      local ipapi
      ipapi="$(curl -fsSL -m 8 "${c_args[@]}" "http://ip-api.com/json/${ip}?fields=country,city,timezone,isp" 2>/dev/null || true)"
      country="$(json_str "$ipapi" "country")"
      city="$(json_str "$ipapi" "city")"
      iptz="$(json_str "$ipapi" "timezone")"
      isp="$(json_str "$ipapi" "isp")"
    fi
  fi

  systz="$(timedatectl show -p Timezone --value 2>/dev/null || echo "UTC")"
  env_risk=5
  case "$systz" in
    Asia/Shanghai|Asia/Urumqi|Asia/Chongqing|Asia/Harbin|PRC) env_risk=$((env_risk + 25)) ;;
    Asia/Hong_Kong|Asia/Macau|Asia/Taipei) env_risk=$((env_risk + 15)) ;;
  esac
  [ "$(date +%z 2>/dev/null || true)" = "+0800" ] && env_risk=$((env_risk + 14))
  case "$(printf '%s' "${LC_ALL:-${LANG:-en_US.UTF-8}}" | tr 'A-Z' 'a-z')" in
    zh_cn*|zh-cn*|*hans*) env_risk=$((env_risk + 30)) ;;
    zh*) env_risk=$((env_risk + 15)) ;;
  esac

  mem_mb="$(awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 1024)"
  avail_mb="$(awk '/MemAvailable:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 512)"

  qual=0
  case "$loc" in
    CN|HK|MO|RU|KP|IR|SY|"") qual=0 ;;
    *)
      if [ "${score:-0}" -ge 90 ] 2>/dev/null && [ "$is_res" = "true" ] && [ "$env_risk" -lt 30 ]; then
        qual=1
      fi
      ;;
  esac

  cat > "$out_file" <<EOF
CHK_IP='${ip:-连接失败}'
CHK_LOC='${loc:-?}'
CHK_COUNTRY='${country:-?}'
CHK_CITY='${city:-?}'
CHK_ISP='${isp:-?}'
CHK_COMPANY_TYPE='${ctype:-?}'
CHK_TRUST_SCORE='${score:-0}'
CHK_RESIDENTIAL='${is_res:-false}'
CHK_DATACENTER='${is_dc:-true}'
CHK_ABUSER_SCORE='${abuser:-?}'
CHK_IP_TZ='${iptz:-UTC}'
CHK_SYS_TZ='${systz:-UTC}'
CHK_ENV_RISK='${env_risk:-5}'
CHK_MEM_MB='${mem_mb}'
CHK_AVAIL_MB='${avail_mb}'
CHK_QUALIFIED='${qual}'
EOF
  chmod 600 "$out_file" 2>/dev/null || true
}

# 检查并按需安装 Docker
ensure_docker() {
  if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
    warn "检测到当前服务器尚未安装 Docker 或 Docker Compose v2。"
    read -r -p "是否立即调用 Docker 官方脚本自动安装？[Y/n]: " ans
    if [ -z "$ans" ] || [[ "$ans" =~ ^[Yy]$ ]]; then
      curl -fsSL https://get.docker.com | sh
      systemctl enable --now docker
    else
      fail "已取消安装 Docker，无法部署服务端。"
      exit 1
    fi
  fi
  systemctl start docker 2>/dev/null || true
}

# 核心部署函数：安装 cc-desk-tunnel + 服务端 ccdt + 可选绑定上游代理或开启本机带密代理
deploy_ccdt_stack() {
  local target_tz="$1"
  local upstream_http_proxy="$2"     # 为空表示 2A 直连；非空表示 2B 绑定上游 HTTP 代理
  local enable_server_proxy="$3"     # 1 表示 2A 开启本机带密代理供 3.1 Roxy 浏览器使用
  local server_proxy_port="$4"

  ensure_docker

  if [ -n "$target_tz" ] && [ "$target_tz" != "UTC" ] && [ "$target_tz" != "?" ]; then
    info "正在将服务器系统时区对齐至: ${target_tz} ..."
    timedatectl set-timezone "$target_tz" 2>/dev/null || true
  fi

  local repo="sun168567/cc-desk-tunnel"
  local target="/opt/cc-desk-tunnel"
  local data_dir="/srv/cc-desk-tunnel"
  local pub_ip
  pub_ip="$(curl -4 -fsSL -m 8 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}')"

  local tmp_dir
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' EXIT

  if [ ! -f "$target/deploy/manage.sh" ]; then
    info "正在从 GitHub 下载并校验最新版 cc-desk-tunnel 服务端程序包..."
    curl -fsSL "https://github.com/$repo/releases/latest/download/SHA256SUMS" -o "$tmp_dir/SHA256SUMS"
    local archive ver
    archive="$(awk '$2 ~ /^cc-desk-tunnel-server-[0-9]+\.[0-9]+\.[0-9]+\.tar\.gz$/ { print $2 }' "$tmp_dir/SHA256SUMS" | head -n 1)"
    ver="${archive#cc-desk-tunnel-server-}"; ver="${ver%.tar.gz}"
    curl -fsSL "https://github.com/$repo/releases/download/v$ver/$archive" -o "$tmp_dir/$archive"
    (cd "$tmp_dir" && grep "  $archive\$" SHA256SUMS | sha256sum -c - >/dev/null)
    mkdir -p "$target"
    tar -xzf "$tmp_dir/$archive" -C "$target" --no-same-owner
    ok "服务端程序包 v${ver} 校验并解压完成"
  fi

  if [ ! -f "$data_dir/config/service.env" ]; then
    bash "$target/deploy/manage.sh" init --host "$pub_ip" --data "$data_dir"
  fi

  local env_file="$data_dir/config/service.env"
  sed -i '/^HTTPS_PROXY=/d;/^HTTP_PROXY=/d;/^NO_PROXY=/d;/^https_proxy=/d;/^http_proxy=/d;/^no_proxy=/d;/^TZ=/d;/^LANG=/d;/^PROXY_MAX_RUNS=/d' "$env_file"

  local mem_now
  mem_now="$(awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 2048)"
  if [ "$mem_now" -lt 1800 ]; then
    echo "PROXY_MAX_RUNS='1'" >> "$env_file"
  fi
  echo "TZ='${target_tz:-UTC}'" >> "$env_file"
  echo "LANG='en_US.UTF-8'" >> "$env_file"

  local uid_gid
  uid_gid="$(stat -c '%u:%g' "$data_dir/config/provider.json")"

  if [ -n "$upstream_http_proxy" ]; then
    cat >> "$env_file" <<EOF
HTTPS_PROXY='${upstream_http_proxy}'
HTTP_PROXY='${upstream_http_proxy}'
https_proxy='${upstream_http_proxy}'
http_proxy='${upstream_http_proxy}'
NO_PROXY='127.0.0.1,localhost,172.17.0.1,github.com,api.github.com,objects.githubusercontent.com,ghcr.io'
no_proxy='127.0.0.1,localhost,172.17.0.1,github.com,api.github.com,objects.githubusercontent.com,ghcr.io'
EOF
    cat > "$data_dir/config/provider.json" <<EOF
{
  "env": {
    "HTTPS_PROXY": "${upstream_http_proxy}",
    "HTTP_PROXY": "${upstream_http_proxy}",
    "NO_PROXY": "127.0.0.1,localhost,172.17.0.1",
    "TZ": "${target_tz:-UTC}",
    "LANG": "en_US.UTF-8"
  }
}
EOF
    mkdir -p "$data_dir/home/.claude"
    cp "$data_dir/config/provider.json" "$data_dir/home/.claude/settings.json"
    chown -R "$uid_gid" "$data_dir/home/.claude"
    chmod 0700 "$data_dir/home/.claude"
    chmod 0600 "$data_dir/home/.claude/settings.json"
  else
    cat > "$data_dir/config/provider.json" <<EOF
{
  "env": {
    "TZ": "${target_tz:-UTC}",
    "LANG": "en_US.UTF-8"
  }
}
EOF
  fi
  chown "$uid_gid" "$data_dir/config/provider.json"
  chmod 0600 "$data_dir/config/provider.json"

  info "正在拉取镜像并启动 cc-desk-tunnel 服务容器..."
  bash "$target/deploy/manage.sh" up
  bash "$target/deploy/manage.sh" restart
  sleep 3

  info "正在安装并自动配对服务端命令行工具 ccdt ..."
  curl -fsSL "https://github.com/$repo/releases/latest/download/install-ccdt.sh" | sh
  export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
  ln -sf "$HOME/.local/bin/ccdt" /usr/local/bin/ccdt 2>/dev/null || true

  local summary_out srv_url srv_fp srv_tok
  summary_out="$(bash "$target/deploy/manage.sh" summary)"
  srv_url="$(printf '%s\n' "$summary_out" | awk '/服务地址|Service URL/ {print $NF; exit}')"
  srv_fp="$(printf '%s\n' "$summary_out" | awk '/证书指纹|Fingerprint/ {print $NF; exit}')"
  srv_tok="$(sed -n "s/^PROXY_TOKEN='\(.*\)'$/\1/p" "$env_file")"
  if [ -n "$srv_fp" ] && [ -n "$srv_tok" ]; then
    printf '%s\n' "$srv_tok" | ccdt login "wss://127.0.0.1:8787/ws" --fingerprint "$srv_fp" >/dev/null 2>&1 || true
  fi

  # 若 2A 选择开启本机带密 HTTP 代理供 3.1 Roxy 浏览器使用：复用已下载镜像的 Node 启动轻量鉴权代理
  local roxy_server_proxy_str=""
  if [ "$enable_server_proxy" = "1" ]; then
    local p_user p_pass cc_img
    p_user="roxy$(LC_ALL=C tr -dc 'a-zA-Z0-9' </dev/urandom | head -c 6)"
    p_pass="$(LC_ALL=C tr -dc 'a-zA-Z0-9' </dev/urandom | head -c 14)"
    cc_img="$(docker ps --format '{{.Image}}' | grep 'cc-desk-tunnel' | head -n 1)"
    mkdir -p /opt/ccdt-roxy-proxy
    cat > /opt/ccdt-roxy-proxy/proxy.mjs <<'MJS'
import http from 'node:http';
import net from 'node:net';
import dns from 'node:dns/promises';
import crypto from 'node:crypto';
// 3.1 场景：供本机 Roxy 指纹浏览器使用的带密 HTTP 代理（出口 = 本服务器 IP）
//  • 只放行 80 / 443 端口
//  • 先解析目标，拒绝私网 / 回环 / 链路本地 / 元数据地址，防止经代理访问宿主机内部服务 (x-ui、frps 面板等)
//  • 可选 P_ALLOW_SRC="1.2.3.4,5.6.7.8" 只允许指定来源 IP 使用
const USER = process.env.P_USER;
const PASS = process.env.P_PASS;
const PORT = Number(process.env.P_PORT || 38080);
const ALLOW_SRC = (process.env.P_ALLOW_SRC || '').split(',').map((s) => s.trim()).filter(Boolean);
const EXPECTED = Buffer.from('Basic ' + Buffer.from(`${USER}:${PASS}`).toString('base64'));
const okAuth = (req) => {
  const got = Buffer.from(String(req.headers['proxy-authorization'] || ''));
  return got.length === EXPECTED.length && crypto.timingSafeEqual(got, EXPECTED);
};
const okSrc = (sock) => {
  if (!ALLOW_SRC.length) return true;
  const ip = String(sock.remoteAddress || '').replace(/^::ffff:/, '');
  return ALLOW_SRC.includes(ip);
};
const ALLOWED_PORTS = new Set([80, 443]);
function isBlockedIp(ip) {
  ip = ip.replace(/^::ffff:/, '');
  if (net.isIPv4(ip)) {
    const [a, b] = ip.split('.').map(Number);
    return a === 0 || a === 10 || a === 127 || (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254) ||
      (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 198 && (b === 18 || b === 19)) || a >= 224;
  }
  const l = ip.toLowerCase();
  return l === '::' || l === '::1' || l.startsWith('fc') || l.startsWith('fd') || l.startsWith('fe8') || l.startsWith('fe9') ||
    l.startsWith('fea') || l.startsWith('feb') || l.startsWith('ff');
}
async function resolveSafe(host, port) {
  if (!ALLOWED_PORTS.has(port)) throw new Error('port not allowed');
  const h = host.replace(/^\[|\]$/g, '');
  const addrs = net.isIP(h) ? [{ address: h }] : await dns.lookup(h, { all: true });
  if (!addrs.length || addrs.some((x) => isBlockedIp(x.address))) throw new Error('destination not allowed');
  return addrs[0].address;
}
const server = http.createServer(async (req, res) => {
  if (!okSrc(req.socket)) return req.socket.destroy();
  if (!okAuth(req)) {
    res.writeHead(407, { 'Proxy-Authenticate': 'Basic realm="roxy"' });
    return res.end('Proxy Auth Required');
  }
  let u, addr;
  try {
    u = new URL(req.url);
    if (u.protocol !== 'http:') throw new Error('scheme not allowed');
    addr = await resolveSafe(u.hostname, Number(u.port || 80));
  } catch {
    res.writeHead(403); return res.end('Forbidden');
  }
  const headers = { ...req.headers, host: u.host };
  delete headers['proxy-authorization'];
  const up = http.request({ host: addr, port: u.port || 80, path: u.pathname + u.search, method: req.method, headers }, (r) => {
    res.writeHead(r.statusCode || 502, r.headers);
    r.pipe(res);
  });
  up.on('error', () => res.end());
  req.pipe(up);
});
server.on('connect', async (req, clientSocket, head) => {
  clientSocket.on('error', () => {});
  if (!okSrc(clientSocket)) return clientSocket.destroy();
  if (!okAuth(req)) {
    clientSocket.write('HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="roxy"\r\n\r\n');
    return clientSocket.destroy();
  }
  const idx = req.url.lastIndexOf(':');
  const host = req.url.slice(0, idx);
  const port = Number(req.url.slice(idx + 1));
  let addr;
  try { addr = await resolveSafe(host, port); } catch {
    clientSocket.write('HTTP/1.1 403 Forbidden\r\n\r\n');
    return clientSocket.destroy();
  }
  const up = net.connect(port, addr, () => {
    clientSocket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
    if (head && head.length) up.write(head);
    up.pipe(clientSocket);
    clientSocket.pipe(up);
  });
  up.on('error', () => clientSocket.destroy());
  clientSocket.on('close', () => up.destroy());
});
server.listen(PORT, '0.0.0.0', () => console.log(`Auth proxy listening on ${PORT}`));
MJS
    docker rm -f ccdt-roxy-auth-proxy >/dev/null 2>&1 || true
    docker run -d --name ccdt-roxy-auth-proxy --restart unless-stopped \
      -p "${server_proxy_port}:${server_proxy_port}" \
      -e P_USER="$p_user" -e P_PASS="$p_pass" -e P_PORT="$server_proxy_port" -e P_ALLOW_SRC="${ROXY_PROXY_ALLOW_SRC:-}" \
      -v /opt/ccdt-roxy-proxy/proxy.mjs:/proxy.mjs:ro \
      --entrypoint node "$cc_img" /proxy.mjs >/dev/null
    roxy_server_proxy_str="${pub_ip}:${server_proxy_port}:${p_user}:${p_pass}"
  fi

  printf "\n${C_GREEN}=========================================================================${C_RESET}\n"
  printf "${C_BOLD}🎉 服务端 CC-Desk-Tunnel 与 ccdt 部署成功！请保存以下连接信息：${C_RESET}\n"
  printf "${C_GREEN}=========================================================================${C_RESET}\n"
  printf "  • 服务地址   : %s\n" "${srv_url:-wss://${pub_ip}:8787/ws}"
  printf "  • 证书指纹   : %s\n" "${srv_fp:-请运行 sudo cc-desk-tunnel summary 查看}"
  printf "  • 服务凭据   : %s\n" "${srv_tok:-请运行 sudo cc-desk-tunnel summary 查看}"
  printf "  • 需放行端口 : 8787/TCP"
  [ -n "$roxy_server_proxy_str" ] && printf " 以及 %s/TCP (供 3.1 Roxy 浏览器代理连接)" "$server_proxy_port"
  printf "\n"
  if [ -n "$roxy_server_proxy_str" ]; then
    printf "\n  ${C_CYAN}[供第三步 3.1 本机 Roxy 脚本直接粘贴的服务器代理串]${C_RESET}\n"
    printf "  👉 ${C_BOLD}%s${C_RESET}\n" "$roxy_server_proxy_str"
  fi
  printf "${C_GREEN}=========================================================================${C_RESET}\n\n"
}

# 启动 SOCKS5 -> 本地 Docker 网桥 HTTP 转换器（当用户买的静态代理只支持 SOCKS5 时自动启用）
start_socks5_to_http_bridge() {
  local s_host="$1" s_port="$2" s_user="$3" s_pass="$4"
  info "检测到该静态代理仅支持 SOCKS5，正在本机 Docker 网桥 (172.17.0.1:18080) 启动 HTTP 协议转换桥..."
  mkdir -p /opt/ccdt-socks-bridge
  cat > /opt/ccdt-socks-bridge/bridge.py <<'PY'
import os, socket, struct, threading, select
SHOST = os.environ["S_HOST"]
SPORT = int(os.environ["S_PORT"])
SUSER = os.environ.get("S_USER", "")
SPASS = os.environ.get("S_PASS", "")

def socks5_connect(dst_host, dst_port):
    s = socket.create_connection((SHOST, SPORT), timeout=15)
    if SUSER:
        s.sendall(b"\x05\x02\x00\x02")
    else:
        s.sendall(b"\x05\x01\x00")
    ver, method = s.recv(2)
    if method == 2:
        u, p = SUSER.encode(), SPASS.encode()
        s.sendall(b"\x01" + bytes([len(u)]) + u + bytes([len(p)]) + p)
        if s.recv(2)[1] != 0:
            raise RuntimeError("SOCKS5 auth failed")
    elif method != 0:
        raise RuntimeError("SOCKS5 method unsupported")
    hb = dst_host.encode()
    s.sendall(b"\x05\x01\x00\x03" + bytes([len(hb)]) + hb + struct.pack(">H", dst_port))
    resp = s.recv(4)
    if resp[1] != 0:
        raise RuntimeError("SOCKS5 connect failed")
    atyp = resp[3]
    if atyp == 1: s.recv(6)
    elif atyp == 3: s.recv(s.recv(1)[0] + 2)
    elif atyp == 4: s.recv(18)
    return s

def relay(a, b):
    try:
        while True:
            r, _, _ = select.select([a, b], [], [], 120)
            if not r: break
            for sock in r:
                data = sock.recv(16384)
                if not data: return
                (b if sock is a else a).sendall(data)
    except Exception:
        pass
    finally:
        a.close(); b.close()

def handle(c):
    try:
        buf = b""
        while b"\r\n\r\n" not in buf and len(buf) < 16384:
            chunk = c.recv(4096)
            if not chunk: c.close(); return
            buf += chunk
        head, rest = buf.split(b"\r\n\r\n", 1)
        line = head.split(b"\r\n")[0].decode()
        method, target, _ = line.split(" ", 2)
        if method.upper() == "CONNECT":
            host, port = target.split(":")
            up = socks5_connect(host, int(port))
            c.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            if rest: up.sendall(rest)
            relay(c, up)
        else:
            from urllib.parse import urlsplit
            u = urlsplit(target)
            up = socks5_connect(u.hostname, u.port or 80)
            path = (u.path or "/") + (("?" + u.query) if u.query else "")
            rebuilt = f"{method} {path} HTTP/1.1\r\n".encode() + b"\r\n".join(head.split(b"\r\n")[1:]) + b"\r\n\r\n" + rest
            up.sendall(rebuilt)
            relay(c, up)
    except Exception:
        c.close()

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", 18080))
srv.listen(128)
while True:
    cli, _ = srv.accept()
    threading.Thread(target=handle, args=(cli,), daemon=True).start()
PY
  docker rm -f ccdt-socks-bridge >/dev/null 2>&1 || true
  docker run -d --name ccdt-socks-bridge --restart unless-stopped \
    -p 172.17.0.1:18080:18080 \
    -e S_HOST="$s_host" -e S_PORT="$s_port" -e S_USER="$s_user" -e S_PASS="$s_pass" \
    -v /opt/ccdt-socks-bridge/bridge.py:/bridge.py:ro \
    python:3.12-alpine python3 /bridge.py >/dev/null
}

# ==============================================================================
# 主流程开始：读取或执行原始服务器基线扫描
# ==============================================================================
printf "${C_BOLD}=========================================================================${C_RESET}\n"
printf "${C_BOLD}   第二步：CC-Desk-Tunnel & ccdt 预览对比交互部署向导 (Linux 服务端)     ${C_RESET}\n"
printf "${C_BOLD}=========================================================================${C_RESET}\n"

BASELINE_ENV="/tmp/claude_server_baseline.env"
if [ ! -f "$BASELINE_ENV" ]; then
  info "正在扫描当前远程服务器的原始环境基线..."
  probe_metrics "" "$BASELINE_ENV"
fi

# shellcheck disable=SC1090
source "$BASELINE_ENV"
ORIG_IP="$CHK_IP"
ORIG_COUNTRY="$CHK_COUNTRY"
ORIG_CITY="$CHK_CITY"
ORIG_ISP="$CHK_ISP"
ORIG_SCORE="$CHK_TRUST_SCORE"
ORIG_RES="$CHK_RESIDENTIAL"
ORIG_DC="$CHK_DATACENTER"
ORIG_ABUSER="$CHK_ABUSER_SCORE"
ORIG_IP_TZ="$CHK_IP_TZ"
ORIG_SYS_TZ="$CHK_SYS_TZ"
ORIG_ENV_RISK="$CHK_ENV_RISK"
ORIG_MEM="$CHK_MEM_MB"
ORIG_AVAIL="$CHK_AVAIL_MB"
ORIG_QUAL="$CHK_QUALIFIED"

# ==============================================================================
# 分支路由判断：2A (原生达标) vs 2B (不达标挂静态家宽)
# ==============================================================================
if [ "$ORIG_QUAL" = "1" ]; then
  printf "\n${C_GREEN}检测到当前服务器自身环境满足全部 Claude 直登标准 (进入分支 2A)${C_RESET}\n"
  printf "+----------------------+----------------------------------------------------+\n"
  printf "| %-20s | %-50s |\n" "检测项目" "当前服务器实测结果与部署预览"
  printf "+----------------------+----------------------------------------------------+\n"
  printf "| %-20s | %-50s |\n" "出口 IP 地址" "${ORIG_IP} (${ORIG_COUNTRY} / ${ORIG_CITY})"
  printf "| %-20s | %-50s |\n" "ip.net.coffee 信任分" "${ORIG_SCORE} / 100  [>=90 达标]"
  printf "| %-20s | %-50s |\n" "IP 原生属性" "住宅家宽 ISP (Residential=true, Datacenter=false)"
  printf "| %-20s | %-50s |\n" "历史滥用评分" "${ORIG_ABUSER}"
  printf "| %-20s | %-50s |\n" "本地环境风控分" "${ORIG_ENV_RISK} / 100  [<30 达标]"
  printf "| %-20s | %-50s |\n" "拟自动对齐时区" "${ORIG_IP_TZ} (当前系统: ${ORIG_SYS_TZ})"
  printf "| %-20s | %-50s |\n" "内存与并发策略" "${ORIG_MEM} MB (可用 ${ORIG_AVAIL} MB)"
  printf "| %-20s | %-50s |\n" "ping0.cc 复核链接" "https://ping0.cc/ip/${ORIG_IP}"
  printf "+----------------------+----------------------------------------------------+\n"

  ENABLE_SRV_PROXY="0"
  SRV_PROXY_PORT="38080"
  read -r -p "是否同时在本服务器开启轻量带密代理，供第 3.1 步本机 Roxy 指纹窗口复用本机 IP？[Y/n]: " p_ans
  if [ -z "$p_ans" ] || [[ "$p_ans" =~ ^[Yy]$ ]]; then
    ENABLE_SRV_PROXY="1"
    read -r -p "请输入服务器代理监听端口 [直接回车默认 38080]: " custom_p
    [ -n "${custom_p:-}" ] && SRV_PROXY_PORT="$custom_p"
  fi

  printf "\n"
  read -r -p "👉 [下一步交互确认] 以上表格预览核对无误，按 [Enter / 输入 y] 开始部署 ccdt (输入 n 取消退出): " go_next
  if [ -n "$go_next" ] && [[ ! "$go_next" =~ ^[Yy]$ ]]; then
    warn "已取消部署，未对系统做任何更改。"
    exit 0
  fi

  deploy_ccdt_stack "$ORIG_IP_TZ" "" "$ENABLE_SRV_PROXY" "$SRV_PROXY_PORT"
  exit 0
fi

# ==============================================================================
# 分支 2B：原始环境不满足 -> 交互框填购买的静态家宽 -> 解析预览 -> 前后双列对比表 -> 下一步部署
# ==============================================================================
warn "当前服务器原始 IP (${ORIG_IP}) 信任分为 ${ORIG_SCORE}/100 (Residential=${ORIG_RES})，未达 >=90 真家宽标准，自动进入【分支 2B：挂载静态家宽代理】。"

while true; do
  printf "\n---------------------------------------------------------------------------\n"
  printf "请输入你购买的静态家宽代理信息（标准四段格式：${C_BOLD}IP:端口:账号:密码${C_RESET}）\n"
  printf "格式示例：${C_CYAN}203.0.113.88:443:demoUser:demoPass99${C_RESET}\n"
  printf "---------------------------------------------------------------------------\n"
  read -r -p "> 请输入静态家宽代理: " RAW_PROXY
  RAW_PROXY="$(printf '%s' "$RAW_PROXY" | tr -d ' \t\r\n')"

  if [ -z "$RAW_PROXY" ]; then
    warn "输入不能为空，请重新输入。"
    continue
  fi

  if ! parse_proxy_input "$RAW_PROXY"; then
    fail "格式解析失败！请按 IP:端口:账号:密码 填写（密码可含冒号），或填完整代理 URL。"
    continue
  fi

  PASS_LEN="${#P_PASS}"
  if [ "$PASS_LEN" -gt 4 ]; then
    MASK_PASS="${P_PASS:0:2}****${P_PASS:$((PASS_LEN-2)):2} (共 ${PASS_LEN} 位)"
  else
    MASK_PASS="**** (共 ${PASS_LEN} 位)"
  fi

  printf "\n${C_BOLD}[输入字段解析预览 - 请核对]${C_RESET}\n"
  printf "  • 代理地址 (Host) : %s\n" "$P_HOST"
  printf "  • 代理端口 (Port) : %s\n" "$P_PORT"
  printf "  • 代理账号 (User) : %s\n" "$P_USER"
  printf "  • 代理密码 (Pass) : %s\n" "$MASK_PASS"

  read -r -p "确认使用以上代理参数连接并执行对比测试？[Enter/y 开始测试 | r 重新输入 | n 退出]: " pre_ok
  if [[ "${pre_ok:-y}" =~ ^[Rr]$ ]]; then
    continue
  elif [[ "${pre_ok:-y}" =~ ^[Nn]$ ]]; then
    warn "已退出，未修改任何系统设置。"
    exit 0
  fi

  info "正在探测静态代理支持的协议类型 (HTTP / SOCKS5)..."
  WORK_PROTO=""
  TEST_CURL_PROXY=""
  if curl -fsSL -m 10 -x "$(proxy_url http)" "https://claude.ai/cdn-cgi/trace" 2>/dev/null | grep -q "^ip="; then
    WORK_PROTO="HTTP"
    TEST_CURL_PROXY="$(proxy_url http)"
    ok "探测成功：该静态代理原生支持 HTTP 协议！"
  elif curl -fsSL -m 10 -x "$(proxy_url socks5h)" "https://claude.ai/cdn-cgi/trace" 2>/dev/null | grep -q "^ip="; then
    WORK_PROTO="SOCKS5"
    TEST_CURL_PROXY="$(proxy_url socks5h)"
    ok "探测成功：该静态代理支持 SOCKS5 协议 (部署时将自动配置本机 HTTP 转换桥)！"
  else
    fail "代理连接失败！无法通过 ${P_HOST}:${P_PORT} 访问 claude.ai，请核对 IP、端口、账号密码或代理有效期。"
    continue
  fi

  info "正在通过静态代理在 Linux 服务器运行完整复测并生成报告..."
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" 2>/dev/null && pwd || pwd)"
  PROXY_ENV="/tmp/claude_proxy_retest.env"
  if [ -f "$SCRIPT_DIR/01-check-server.sh" ]; then
    bash "$SCRIPT_DIR/01-check-server.sh" --proxy "$TEST_CURL_PROXY" --save-env "$PROXY_ENV"
  else
    probe_metrics "$TEST_CURL_PROXY" "$PROXY_ENV"
  fi

  # shellcheck disable=SC1090
  source "$PROXY_ENV"
  NEW_IP="$CHK_IP"
  NEW_COUNTRY="$CHK_COUNTRY"
  NEW_CITY="$CHK_CITY"
  NEW_ISP="$CHK_ISP"
  NEW_SCORE="$CHK_TRUST_SCORE"
  NEW_RES="$CHK_RESIDENTIAL"
  NEW_ABUSER="$CHK_ABUSER_SCORE"
  NEW_IP_TZ="$CHK_IP_TZ"
  NEW_ENV_RISK="$CHK_ENV_RISK"
  NEW_QUAL="$CHK_QUALIFIED"

  ORIG_TYPE_TXT="机房/非家宽 (Res=${ORIG_RES})"
  [ "$ORIG_RES" = "true" ] && ORIG_TYPE_TXT="住宅家宽 ISP"
  NEW_TYPE_TXT="机房/非家宽 (Res=${NEW_RES})"
  [ "$NEW_RES" = "true" ] && NEW_TYPE_TXT="住宅家宽 ISP (达标)"

  SCORE_DIFF=$((NEW_SCORE - ORIG_SCORE))
  [ "$SCORE_DIFF" -ge 0 ] && DIFF_TXT="+${SCORE_DIFF} 分" || DIFF_TXT="${SCORE_DIFF} 分"

  printf "\n${C_BOLD}================ [分支 2B] 原始服务器 vs 挂载静态家宽 检测对比预览表 ================${C_RESET}\n"
  printf "+--------------------+------------------------------+------------------------------+--------------------+\n"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "检测指标" "原始服务器直连 (修改前)" "挂载静态家宽后 (修改后)" "对比状态"
  printf "+--------------------+------------------------------+------------------------------+--------------------+\n"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "Claude 出口 IP" "$ORIG_IP" "$NEW_IP" "已切换静态出口"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "归属地区/城市" "${ORIG_COUNTRY}/${ORIG_CITY}" "${NEW_COUNTRY}/${NEW_CITY}" "地域已锁定"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "ip.net.coffee 评分" "${ORIG_SCORE} / 100" "${NEW_SCORE} / 100" "${DIFF_TXT}"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "IP 原生属性" "$ORIG_TYPE_TXT" "$NEW_TYPE_TXT" "Res=${NEW_RES}"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "历史滥用评分" "${ORIG_ABUSER}" "${NEW_ABUSER}" "越低越安全"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "系统与目标时区" "${ORIG_SYS_TZ}" "${NEW_IP_TZ}" "部署自动对齐"
  printf "| %-18s | %-28s | %-28s | %-18s |\n" "本地环境风控分" "${ORIG_ENV_RISK} / 100" "${NEW_ENV_RISK} / 100" "<30 极低风险"
  printf "+--------------------+------------------------------+------------------------------+--------------------+\n"
  printf "  • 修改前 ping0.cc 核验: https://ping0.cc/ip/%s\n" "$ORIG_IP"
  printf "  • 修改后 ping0.cc 核验: https://ping0.cc/ip/%s\n" "$NEW_IP"

  if [ "$NEW_QUAL" != "1" ]; then
    warn "注意：当前测试的静态代理评分 (${NEW_SCORE}/100) 或家宽属性 (Residential=${NEW_RES}) 仍未完全达到 >=90 真家宽标准！"
  else
    ok "恭喜！挂载该静态家宽后各项核心风控指标均已达标！"
  fi

  printf "\n"
  read -r -p "👉 [下一步交互确认] 按 [Enter / 输入 y] 进入下一步部署 ccdt 并绑定此代理 (输入 r 更换代理重测 | 输入 n 取消退出): " next_act
  if [[ "${next_act:-y}" =~ ^[Rr]$ ]]; then
    continue
  elif [[ "${next_act:-y}" =~ ^[Nn]$ ]]; then
    warn "已取消部署，未改动系统。"
    exit 0
  fi

  ensure_docker
  FINAL_HTTP_PROXY=""
  if [ "$WORK_PROTO" = "HTTP" ]; then
    FINAL_HTTP_PROXY="$(proxy_url http)"
  else
    start_socks5_to_http_bridge "$P_HOST" "$P_PORT" "$P_USER" "$P_PASS"
    FINAL_HTTP_PROXY="http://172.17.0.1:18080"
  fi

  deploy_ccdt_stack "$NEW_IP_TZ" "$FINAL_HTTP_PROXY" "0" "0"
  printf "  ${C_CYAN}[供第三步 3.2 本机 Roxy 脚本粘贴的同款静态家宽代理串]${C_RESET}\n"
  printf "  👉 ${C_BOLD}%s:%s:%s:%s${C_RESET}\n\n" "$P_HOST" "$P_PORT" "$P_USER" "$P_PASS"
  break
done
