#!/usr/bin/env node
/**
 * 第三步核心驱动 (Windows & macOS 通用)：
 *   通过 RoxyBrowser Local API 自动创建与远程 Linux 服务器一致环境（时区、语言文字、地域、代理 IP）的指纹窗口，
 *   自动注入中文字体探测屏蔽扩展，并自动打开 4 个自检与登录授权窗口。
 *
 * 支持两种模式:
 *   • 模式 1 (场景 3.1): 针对原生环境满足的远程服务器 -> 挂远程服务器 IP 代理
 *   • 模式 2 (场景 3.2): 针对挂静态家宽的远程服务器   -> 挂购买的同款静态家宽 IP 代理
 *
 * 仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
 * 联系推特: https://x.com/zixunclub (@zixunclub)
 */

import readline from 'node:readline/promises';
import { stdin as input, stdout as output } from 'node:process';
import { execFileSync, execFile } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SHIELD_EXT_DIR = path.resolve(__dirname, 'roxy-cjk-shield');
const IS_MAC = process.platform === 'darwin';

// RoxyBrowser 附录标准时区映射表
const ROXY_TZ_MAP = {
  'America/Los_Angeles': 'GMT-08:00 America/Los_Angeles',
  'America/Vancouver': 'GMT-08:00 America/Vancouver',
  'America/Denver': 'GMT-07:00 America/Denver',
  'America/Phoenix': 'GMT-07:00 America/Phoenix',
  'America/Chicago': 'GMT-06:00 America/Chicago',
  'America/New_York': 'GMT-05:00 America/New_York',
  'America/Toronto': 'GMT-05:00 America/Toronto',
  'America/Sao_Paulo': 'GMT-03:00 America/Sao_Paulo',
  'Europe/London': 'GMT+00:00 Europe/London',
  'Europe/Dublin': 'GMT+00:00 Europe/Dublin',
  'Europe/Paris': 'GMT+01:00 Europe/Paris',
  'Europe/Berlin': 'GMT+01:00 Europe/Berlin',
  'Europe/Amsterdam': 'GMT+01:00 Europe/Amsterdam',
  'Europe/Frankfurt': 'GMT+01:00 Europe/Berlin',
  'Asia/Singapore': 'GMT+08:00 Asia/Singapore',
  'Asia/Tokyo': 'GMT+09:00 Asia/Tokyo',
  'Asia/Seoul': 'GMT+09:00 Asia/Seoul',
  'Australia/Sydney': 'GMT+10:00 Australia/Sydney',
};

function parseProxyInput(raw) {
  // 支持 "IP:端口:账号:密码"（密码可含冒号）或 "scheme://user:pass@host:port"（URL 内需已编码）
  const s = raw.trim();
  let r = null;
  const urlMatch = s.match(/^(https?|socks5h?):\/\/(.+)@([^@/:]+):(\d+)\/?$/i);
  if (urlMatch) {
    const ui = urlMatch[2];
    const i = ui.indexOf(':');
    if (i < 0) return null;
    try {
      r = {
        protoHint: urlMatch[1].toUpperCase().startsWith('SOCKS') ? 'SOCKS5' : 'HTTP',
        user: decodeURIComponent(ui.slice(0, i)),
        pass: decodeURIComponent(ui.slice(i + 1)),
        host: urlMatch[3],
        port: urlMatch[4],
      };
    } catch { return null; }
  } else {
    const parts = s.split(':');
    if (parts.length < 4) return null;
    const [host, port, user, ...rest] = parts;
    r = { protoHint: '', host, port, user, pass: rest.join(':') };
  }
  const portNum = Number(r.port);
  if (!r.host || !r.user || !r.pass || !Number.isInteger(portNum) || portNum < 1 || portNum > 65535) return null;
  return r;
}

// 拼接给 curl 用的代理 URL：账号密码必须编码，否则含 @ : / # 时会被解析错
function proxyUrl(scheme, p) {
  return `${scheme}://${encodeURIComponent(p.user)}:${encodeURIComponent(p.pass)}@${p.host}:${p.port}`;
}

function curlViaProxy(proxyUrl, targetUrl, extraHeaders = []) {
  const curlBin = process.platform === 'win32' ? 'curl.exe' : 'curl';
  const args = ['-fsSL', '-m', '10', '-x', proxyUrl];
  for (const h of extraHeaders) args.push('-H', h);
  args.push(targetUrl);
  try {
    return execFileSync(curlBin, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch {
    return '';
  }
}

// 异步 curl：多家检测服务并行请求，缩短等待
function curlAsync(proxyUrl, targetUrl, extraHeaders = [], timeoutSec = 10) {
  const curlBin = process.platform === 'win32' ? 'curl.exe' : 'curl';
  const args = ['-fsSL', '-m', String(timeoutSec), '-A', 'Mozilla/5.0', '-x', proxyUrl];
  for (const h of extraHeaders) args.push('-H', h);
  args.push(targetUrl);
  return new Promise((resolve) => {
    execFile(curlBin, args, { encoding: 'utf8', windowsHide: true }, (err, stdout) => resolve(err ? '' : String(stdout).trim()));
  });
}

// 出口 IP 探测服务（分属 Cloudflare / AWS / Akamai / ipify / GeoJS 等不同运营商，一家被封不影响判断）
// 设计参考 Claude-Cage (MIT, github.com/Lee-xeo/Claude-Cage) 的多来源出口核对
const EXIT_SERVICES = [
  ['icanhazip', 'https://ipv4.icanhazip.com/'],
  ['amazonaws', 'https://checkip.amazonaws.com/'],
  ['akamai', 'https://whatismyip.akamai.com/'],
  ['cf-trace', 'https://1.1.1.1/cdn-cgi/trace'],
  ['ipify', 'https://api.ipify.org/'],
  ['geojs', 'https://ipv4.geojs.io/v1/ip'],
];
// 地理位置：前三家为主，后三家仅在主服务不足 2 家时补充（ipwhois.app / ipapi.co 常对住宅 IP 限速）
const GEO_PRIMARY = [
  ['ipwho.is', (ip) => `https://ipwho.is/${ip}`],
  ['ip.sb', (ip) => `https://api.ip.sb/geoip/${ip}`],
  ['geojs', (ip) => `https://get.geojs.io/v1/ip/geo/${ip}.json`],
];
const GEO_BACKUP = [
  ['ip-api', (ip) => `http://ip-api.com/json/${ip}?fields=countryCode,city,timezone`],
  ['ipwhois.app', (ip) => `https://ipwhois.app/json/${ip}`],
  ['ipapi.co', (ip) => `https://ipapi.co/${ip}/json/`],
];
const BLOCKED_COUNTRIES = new Set(['CN', 'HK', 'MO']);

function parseIp(svc, body) {
  const m = svc === 'cf-trace' ? body.match(/^ip=([0-9.]+)$/m) : body.match(/^\s*((?:\d{1,3}\.){3}\d{1,3})\s*$/);
  return m ? m[1] : '';
}

function parseGeo(body) {
  try {
    const d = JSON.parse(body);
    let tz = d.timezone;
    if (tz && typeof tz === 'object') tz = tz.id;
    const cc = String(d.country_code || d.countryCode || '').toUpperCase();
    if (!/^[A-Z]{2}$/.test(cc)) return null;
    return { cc, city: d.city || '', tz: typeof tz === 'string' ? tz : '' };
  } catch {
    return null;
  }
}

function majority(values) {
  const count = new Map();
  for (const v of values) if (v) count.set(v, (count.get(v) || 0) + 1);
  let best = '', n = 0;
  for (const [v, c] of count) if (c > n) { best = v; n = c; }
  return best;
}

// 多来源出口核对：至少 4 家出口服务有结果且全部等于 exitIp；地理位置至少 2 家国家一致且不在中国大陆 / 港澳
async function multiSourceCheck(curlProxy, exitIp) {
  // 第一轮并行；跨境链路较慢时并发请求容易超时，失败的服务再逐个重试一次（判断规则不放宽）
  const exits = await Promise.all(EXIT_SERVICES.map(async ([svc, url]) => ({ svc, url, ip: parseIp(svc, await curlAsync(curlProxy, url)) })));
  for (const e of exits) if (!e.ip) e.ip = parseIp(e.svc, await curlAsync(curlProxy, e.url, [], 15));
  const answered = exits.filter((e) => e.ip);
  const mismatched = answered.filter((e) => e.ip !== exitIp);

  const geoOf = async (list) => {
    const res = await Promise.all(list.map(async ([svc, url]) => ({ svc, url, ...(parseGeo(await curlAsync(curlProxy, url(exitIp))) || {}) })));
    for (let i = 0; i < res.length; i++) {
      if (!res[i].cc) res[i] = { svc: res[i].svc, url: res[i].url, ...(parseGeo(await curlAsync(curlProxy, res[i].url(exitIp), [], 15)) || {}) };
    }
    return res;
  };
  let geos = await geoOf(GEO_PRIMARY);
  if (geos.filter((g) => g.cc).length < 2) geos = geos.concat(await geoOf(GEO_BACKUP));
  const valid = geos.filter((g) => g.cc);
  const country = majority(valid.map((g) => g.cc));
  const tz = majority(valid.filter((g) => g.cc === country).map((g) => g.tz));
  const city = majority(valid.filter((g) => g.cc === country).map((g) => g.city));

  const problems = [];
  if (answered.length < 4) problems.push(`出口探测只有 ${answered.length}/6 家返回结果（至少需要 4 家）`);
  if (mismatched.length) problems.push(`出口 IP 不一致：${mismatched.map((e) => `${e.svc}=${e.ip}`).join('、')}（应为 ${exitIp}）`);
  if (valid.length < 2) problems.push(`地理位置只有 ${valid.length} 家返回结果（至少需要 2 家）`);
  if (new Set(valid.map((g) => g.cc)).size > 1) problems.push(`各家地理位置国家不一致：${valid.map((g) => `${g.svc}=${g.cc}`).join('、')}`);
  if (BLOCKED_COUNTRIES.has(country)) problems.push(`出口位于 ${country}（中国大陆 / 港澳出口禁止使用）`);
  if (!tz) problems.push('无法确定出口时区');

  return {
    ok: problems.length === 0,
    problems,
    exitSummary: `${answered.length - mismatched.length}/6 一致` + (answered.length < 6 ? `（${6 - answered.length} 家无响应）` : ''),
    geoSummary: valid.map((g) => `${g.svc}=${g.cc}/${g.city || '-'}`).join(' ') || '无',
    country, city, tz,
  };
}

async function probeProxyAndGeo(p) {
  const candidates = p.protoHint === 'SOCKS5'
    ? [['SOCKS5', proxyUrl('socks5h', p)], ['HTTP', proxyUrl('http', p)]]
    : [['HTTP', proxyUrl('http', p)], ['SOCKS5', proxyUrl('socks5h', p)]];

  for (const [category, curlProxy] of candidates) {
    const trace = curlViaProxy(curlProxy, 'https://claude.ai/cdn-cgi/trace');
    const ipMatch = trace.match(/^ip=(.+)$/m);
    if (!ipMatch) continue;
    const exitIp = ipMatch[1].trim();
    const check = await multiSourceCheck(curlProxy, exitIp);

    // 社区信誉分只作参考，不参与放行判断
    let trustScore = '未知', isRes = '未知';
    const riskRaw = await curlAsync(curlProxy, `https://ip.net.coffee/api/iprisk/${exitIp}`, ['Referer: https://ip.net.coffee/claude/']);
    if (riskRaw) {
      try {
        const r = JSON.parse(riskRaw);
        if (r.trust_score !== undefined && r.trust_score !== null) trustScore = `${r.trust_score} / 100`;
        if (r.isResidential !== undefined) isRes = r.isResidential ? '住宅家宽 ISP' : '机房/非住宅';
      } catch {}
    }
    return { ok: true, category, exitIp, country: check.country, city: check.city, ianaTz: check.tz, trustScore, isRes, check };
  }
  // claude.ai 不通时，再用 IP 目标试一次：IP 能通而域名不通，多半是本机代理软件的 TUN 在按域名嗅探并改写连接
  for (const [, curlProxy] of candidates) {
    if (/^ip=/m.test(curlViaProxy(curlProxy, 'https://1.1.1.1/cdn-cgi/trace'))) return { ok: false, reason: 'domain-rewritten' };
  }
  return { ok: false, reason: 'unreachable' };
}

async function roxyRequest(baseUrl, token, method, apiPath, data = {}) {
  const qs = method === 'GET'
    ? new URLSearchParams(Object.entries(data).filter(([, v]) => v !== undefined && v !== '').map(([k, v]) => [k, String(v)])).toString()
    : '';
  const url = qs ? `${baseUrl}${apiPath}?${qs}` : `${baseUrl}${apiPath}`;
  const res = await fetch(url, {
    method,
    headers: { 'Content-Type': 'application/json', token },
    body: method === 'POST' ? JSON.stringify(data) : undefined,
  });
  return res.json();
}

async function readBackProfile(baseUrl, token, workspaceId, dirId, want) {
  const out = { checked: [], mismatch: [], unreadable: [], note: '' };
  let res;
  try {
    res = await roxyRequest(baseUrl, token, 'GET', '/browser/detail', { workspaceId, dirId });
  } catch (e) {
    out.note = `接口调用失败: ${e.message}`;
    return out;
  }
  if (!res || res.code !== 0 || !res.data) {
    out.note = `接口返回 ${res ? res.code : '空'}`;
    return out;
  }
  const d = Array.isArray(res.data.rows) ? res.data.rows[0] || {} : res.data;
  const pi = d.proxyInfo || {};
  const fi = d.fingerInfo || {};
  const cmp = (label, got, exp) => {
    if (exp === undefined || exp === '') return;
    if (got === undefined || got === null || got === '') { out.unreadable.push(label); return; }
    if (String(got) === String(exp)) out.checked.push(`${label}=${got}`);
    else out.mismatch.push(`${label}: Roxy 中为 ${got}，应为 ${exp}`);
  };
  cmp('代理地址', pi.host, want.host);
  cmp('代理端口', pi.port, want.port);
  cmp('时区', fi.timeZone, want.timeZone);
  cmp('语言', fi.language, want.language);
  if (!out.checked.length && !out.mismatch.length) out.note = '接口未返回代理 / 时区 / 语言字段';
  return out;
}

async function main() {
  const rl = readline.createInterface({ input, output });
  console.log('=========================================================================');
  console.log('   第三步：Roxy 指纹窗口自动对齐环境 + 自动开四窗自检与 Claude 授权工具  ');
  console.log(`   当前本机系统: ${IS_MAC ? 'macOS' : 'Windows'}  |  已内置 CJK 中文字体探测屏蔽扩展`);
  console.log('=========================================================================');
  console.log('准备工作：请确保已打开 RoxyBrowser 客户端并登录，左侧【API】已开启开关。\n');

  let token = process.env.ROXY_API_KEY || '';
  const tokPrompt = token
    ? `> 请输入 Roxy API 密钥 [直接回车使用已保存的 ${token.slice(0, 4)}****${token.slice(-4)}]: `
    : '> 请输入 Roxy API 密钥 (左侧【API】页面复制): ';
  const tokInput = (await rl.question(tokPrompt)).trim();
  if (tokInput) token = tokInput;
  if (!token) {
    console.error('❌ API 密钥不能为空！');
    rl.close();
    process.exit(1);
  }

  const defPort = process.env.ROXY_API_PORT || '50000';
  const portInput = (await rl.question(`> 请输入 Roxy API 端口 [直接回车默认 ${defPort}]: `)).trim();
  const port = Number(portInput || defPort);
  const baseUrl = `http://127.0.0.1:${port}`;

  // 校验 Roxy API 连通性
  let health;
  try {
    health = await roxyRequest(baseUrl, token, 'GET', '/health');
  } catch (e) {
    console.error(`❌ 无法连接本机 RoxyBrowser API (${baseUrl}/health): ${e.message}`);
    console.error('请确认 RoxyBrowser 客户端已打开，且左侧【API】开关处于开启状态！');
    rl.close();
    process.exit(1);
  }
  if (health.code !== 0) {
    console.error('❌ Roxy API 鉴权失败，请检查 API 密钥是否正确:', JSON.stringify(health));
    rl.close();
    process.exit(1);
  }
  console.log('✅ RoxyBrowser API 连接与鉴权成功！\n');

  console.log('请选择你的远程 Linux 服务器对应的环境模式：');
  console.log('  [1] 场景 3.1：服务器原生环境达标 (挂第 2A 步生成的【远程服务器 IP 代理串】)');
  console.log('  [2] 场景 3.2：服务器挂了静态家宽 (挂第 2B 步购买的【同款静态家宽 IP 代理串】)');
  const modeAns = (await rl.question('> 请选择模式 [1 或 2，默认 2]: ')).trim() || '2';
  const isMode1 = modeAns === '1';

  let parsed = null;
  let geo = null;
  while (true) {
    console.log('\n-------------------------------------------------------------------------');
    console.log(isMode1
      ? '请输入第 2A 步远程服务器输出的代理串（标准格式：服务器IP:端口:账号:密码）'
      : '请输入你购买的静态家宽代理串（标准格式：IP:端口:账号:密码）');
    console.log('格式示例：203.0.113.88:443:demoUser:demoPass99');
    console.log('-------------------------------------------------------------------------');
    const rawProxy = (await rl.question('> 请输入代理信息: ')).trim();
    parsed = parseProxyInput(rawProxy);
    if (!parsed) {
      console.log('  [!] 格式解析失败！请按 IP:端口:账号:密码 四段格式输入。');
      continue;
    }

    const maskPass = parsed.pass.length > 4
      ? `${parsed.pass.slice(0, 2)}****${parsed.pass.slice(-2)} (共 ${parsed.pass.length} 位)`
      : `**** (共 ${parsed.pass.length} 位)`;

    console.log('\n  [代理字段解析预览]');
    console.log(`  • 代理地址 (Host) : ${parsed.host}`);
    console.log(`  • 代理端口 (Port) : ${parsed.port}`);
    console.log(`  • 代理账号 (User) : ${parsed.user}`);
    console.log(`  • 代理密码 (Pass) : ${maskPass}`);
    console.log('  正在通过该代理自动探测出口地域、时区与纯净度评分...');

    geo = await probeProxyAndGeo(parsed);
    if (!geo.ok) {
      if (geo.reason === 'domain-rewritten') {
        console.log('  [✘] 经该代理用 IP 能访问，但访问 claude.ai 被重置。');
        console.log('      这通常是本机代理软件 (Karing / Clash Verge / v2rayN 等) 开着 TUN 并按域名嗅探，把发往静态代理的连接改写了。');
        console.log(`      处理：在代理软件里把静态代理 IP (${parsed.host}) 设为直连 / 加入 TUN 排除，或关闭“嗅探覆盖目标”后重试。`);
        console.log('      不处理的话，Roxy 窗口里登录 claude.ai 也可能不经过静态 IP。');
      } else {
        console.log('  [✘] 代理连通探测失败！无法经该代理访问 claude.ai，请核对地址、端口、账号密码或防火墙。');
      }
      const retry = (await rl.question('  按 [Enter / r] 重新输入，或输入 n 退出: ')).trim();
      if (/^n$/i.test(retry)) { rl.close(); process.exit(0); }
      continue;
    }

    const roxyTz = ROXY_TZ_MAP[geo.ianaTz] || '';
    const tzDisplay = roxyTz || `${geo.ianaTz || '自动跟随代理 IP 时区'}`;
    const winOsLabel = IS_MAC ? 'macOS (匹配本机渲染引擎)' : 'Windows 11 (匹配本机渲染引擎)';
    const profileName = isMode1
      ? `Claude-3.1-ServerSync-${geo.exitIp}`
      : `Claude-3.2-StaticISP-${geo.exitIp}`;

    console.log('\n+----------------------+----------------------------------------------------+');
    console.log('| 指纹窗口配置项       | 自动对齐预览值 (与远程 Linux 服务端环境保持一致)   |');
    console.log('+----------------------+----------------------------------------------------+');
    console.log(`| 窗口名称             | ${profileName}`);
    console.log(`| 对应业务场景         | ${isMode1 ? '3.1 挂远程服务器 IP 代理' : '3.2 挂同款静态家宽 IP 代理'}`);
    console.log(`| 模拟系统内核         | ${winOsLabel} + 最新 Chrome 内核`);
    console.log(`| 代理协议与出口 IP    | ${geo.category} -> ${geo.exitIp} (${geo.country} / ${geo.city})`);
    console.log(`| 出口多来源核对       | ${geo.check.ok ? '✔' : '✘'} 6 家出口服务 ${geo.check.exitSummary}`);
    console.log(`| 地理位置多来源核对   | ${geo.check.geoSummary}`);
    console.log(`| 信任评分与属性(参考) | ip.net.coffee: ${geo.trustScore} | ${geo.isRes}`);
    console.log(`| 同步锁定时区         | ${tzDisplay}`);
    console.log('| 锁定语言与文字       | en-US (美式英语界面与请求头)                       |');
    console.log('| 高危特征消除加固     | 挂载 CJK 中文字体屏蔽扩展 + WebRTC 替换 + 随机 MAC |');
    console.log('| 启动自动打开 4 窗口  | ip.net.coffee | ping0.cc | fuck-claude | claude.ai |');
    console.log('+----------------------+----------------------------------------------------+');

    if (!geo.check.ok) {
      console.log('\n  [✘] 多来源出口核对未通过，不创建指纹窗口（避免用错误的时区 / 地区登录 Claude）：');
      for (const pr of geo.check.problems) console.log(`      • ${pr}`);
      const again = (await rl.question('  按 [Enter / r] 重新输入或重试，输入 n 退出: ')).trim();
      if (/^n$/i.test(again)) { rl.close(); process.exit(1); }
      continue;
    }
    const confirm = (await rl.question('👉 [下一步交互确认] 按 [Enter / y] 立即创建并打开该指纹窗口 (输入 r 重填 | 输入 n 退出): ')).trim();
    if (/^r$/i.test(confirm)) continue;
    if (/^n$/i.test(confirm)) { console.log('已取消退出。'); rl.close(); process.exit(0); }
    parsed.profileName = profileName;
    parsed.roxyTz = roxyTz;
    break;
  }

  rl.close();

  // 获取 workspaceId
  const wsRes = await roxyRequest(baseUrl, token, 'GET', '/browser/workspace', { page_index: 1, page_size: 15 });
  if (wsRes.code !== 0 || !wsRes.data?.rows?.length) {
    console.error('❌ 获取 Roxy 工作空间失败:', JSON.stringify(wsRes));
    process.exit(1);
  }
  const workspaceId = wsRes.data.rows[0].id;

  // 检查同名窗口防重复创建
  let dirId = null;
  const listRes = await roxyRequest(baseUrl, token, 'GET', '/browser/list_v3', { workspaceId, page_index: 1, page_size: 50 });
  if (listRes.code === 0 && Array.isArray(listRes.data?.rows)) {
    const found = listRes.data.rows.find((r) => r.windowName === parsed.profileName);
    if (found) dirId = found.dirId;
  }

  const fingerInfo = {
    isLanguageBaseIp: false,
    language: 'en-US',
    isDisplayLanguageBaseIp: false,
    displayLanguage: 'en-US',
    isTimeZone: parsed.roxyTz ? false : true,
    ...(parsed.roxyTz ? { timeZone: parsed.roxyTz } : {}),
    isPositionBaseIp: true,
    position: 1,
    stopOpenNet: true,       // 代理断网时直接禁止打开浏览器窗口
    stopOpenIP: true,        // 代理出口 IP 发生变化时禁止打开窗口
    stopOpenPosition: true,  // 代理出口国家/地区变化时禁止打开窗口
    fontType: true,
    webRTC: 0,
    canvas: true,
    webGL: true,
    audioContext: true,
    clientRects: true,
    deviceInfo: true,
    deviceNameSwitch: true,
    macInfo: true,
    hardwareConcurrent: '8',
    deviceMemory: '8',
    portScanProtect: true,
    startupParam: `--load-extension=${SHIELD_EXT_DIR}`,
  };

  const payload = {
    workspaceId,
    windowName: parsed.profileName,
    coreType: 'Chrome',
    useLatestCore: 1,
    os: IS_MAC ? 'macOS' : 'Windows',
    ...(IS_MAC ? {} : { osVersion: '11' }),
    searchEngine: 'Google',
    defaultOpenUrl: [
      'https://ip.net.coffee/claude/',
      'https://ping0.cc/',
      'https://fuck-claude.com/zh/',
      'https://claude.ai/login',
    ],
    windowRemark: `与远程 Linux 服务端同步 | ${geo.exitIp} (${geo.country}/${geo.city}) | ${geo.ianaTz}`,
    proxyInfo: {
      proxyMethod: 'custom',
      proxyCategory: geo.category,
      ipType: 'IPV4',
      host: parsed.host,
      port: String(parsed.port),
      proxyUserName: parsed.user,
      proxyPassword: parsed.pass,
      checkChannel: 'IP-API',
    },
    fingerInfo,
  };

  if (dirId) {
    await roxyRequest(baseUrl, token, 'POST', '/browser/close', { dirId }).catch(() => {});
    const mdf = await roxyRequest(baseUrl, token, 'POST', '/browser/mdf', { ...payload, dirId });
    if (mdf.code !== 0) {
      console.error('❌ 更新窗口失败:', JSON.stringify(mdf));
      process.exit(1);
    }
    console.log(`✅ 已更新同名指纹窗口 [${parsed.profileName}] (dirId = ${dirId})`);
  } else {
    const cr = await roxyRequest(baseUrl, token, 'POST', '/browser/create', payload);
    if (cr.code !== 0) {
      console.error('❌ 创建窗口失败:', JSON.stringify(cr));
      process.exit(1);
    }
    dirId = cr.data?.dirId || cr.data?.id || cr.data;
    console.log(`✅ 已创建指纹窗口 [${parsed.profileName}] (dirId = ${dirId})`);
  }

  // 回读窗口配置，确认 Roxy 实际保存的代理 / 时区 / 语言与预期一致（对应服务器自检的“浏览器时区与语言”一项）
  const rb = await readBackProfile(baseUrl, token, workspaceId, dirId, {
    host: parsed.host, port: String(parsed.port), timeZone: parsed.roxyTz, language: 'en-US',
  });
  if (rb.mismatch.length) {
    console.error('❌ 回读窗口配置与预期不一致，未自动打开窗口：');
    for (const m of rb.mismatch) console.error(`   • ${m}`);
    console.error('   请在 Roxy 中检查该窗口的代理、时区与语言设置后再打开。');
    process.exit(1);
  }
  console.log(rb.checked.length
    ? `✅ 回读窗口配置一致：${rb.checked.join('，')}${rb.unreadable.length ? `\n   ⚠️ Roxy 接口不返回${rb.unreadable.join('、')}，请在打开后的 fuck-claude.com 标签页核对浏览器时区为 ${geo.ianaTz || '出口时区'}、语言为 en-US` : ''}`
    : `⚠️ 无法回读窗口配置（${rb.note}），请在 Roxy 中目视核对代理、时区与语言`);

  console.log('🚀 正在启动指纹浏览器并自动打开 4 个自检与登录标签页...');
  const openRes = await roxyRequest(baseUrl, token, 'POST', '/browser/open', {
    dirId,
    args: [`--load-extension=${SHIELD_EXT_DIR}`],
  });
  if (openRes.code !== 0) {
    console.warn('⚠️ 启动提示 (若首次打开提示下载内核失败，请先暂时关闭本机翻墙系统代理，在 Roxy 列表点【打开】直连下载完 Chrome 内核即可):', JSON.stringify(openRes));
  } else {
    console.log('\n=========================================================================');
    console.log('🎉 指纹浏览器已成功弹出并打开 4 个窗口！最后一步完成 Claude 授权：');
    console.log('  1. 先看前 3 个标签页确认：ip.net.coffee (>=90全绿)、ping0.cc (绿)、fuck-claude (<30)');
    console.log('  2. 在第 4 个标签页 (claude.ai/login) 登录你的 Claude 账号');
    console.log('  3. 在本机终端进入项目目录运行: ccdt');
    console.log('  4. 复制终端打印的 https://claude.ai/oauth/authorize?... 链接粘贴进该指纹窗口点 Authorize，把授权码粘回终端即可！');
    console.log('=========================================================================\n');
  }
}

main().catch((err) => {
  console.error('❌ 运行出错:', err);
  process.exit(1);
});
