# CCDT + RoxyBrowser Claude 防封全链路部署套件与分步教程

[![Twitter Contact](https://img.shields.io/badge/Twitter_%2F_X-@zixunclub-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/zixunclub)
[![Platform](https://img.shields.io/badge/Platform-Linux_%7C_Windows_%7C_macOS_%7C_iOS-0078D6?style=for-the-badge)](#)
[![iOS IPA](https://img.shields.io/badge/iOS_IPA-v1.1.0_Release-10B981?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Dgkncn/ccdt-roxy-claude-guide/releases/latest)
[![License](https://img.shields.io/badge/License-MIT-F59E0B?style=for-the-badge)](./LICENSE)

> 🐦 **有任何问题联系推特：[https://x.com/zixunclub](https://x.com/zixunclub)（`@zixunclub`）**  
> ✦ **作者 / 归属**：`nnnnbbbplus`（[@Dgkncn](https://github.com/Dgkncn)）整理与自动化脚本原创开源

一套面向 **官方 Claude Pro / Max 订阅账号长期稳用** 的全流程自动化工具箱、原生 iOS 手机端套件与保姆级教程：
将官方 Claude Code 集中运行在你自己的 Linux 服务器上，通过加密反向隧道操作你的多台电脑（Windows / macOS / 内网无公网主机），配合 **iPhone / iPad 原生封装客户端（`CCDT-iOS.ipa`）** 随时随地通过 2FA 秒解接管会话，同时通过 **Roxy 指纹浏览器开放 API** 在本机一键生成与远程服务器**同时区、同地域、同家宽出口 IP、屏蔽中文字体特征**的干净浏览器环境完成网页登录与 OAuth 授权。

> [!TIP]
> **🆕 `v1.1.0` 最新更新说明（新增 iOS 手机端 `CCDT-iOS.ipa`）**：
> - **服务凭据一次输入、永久保存**：首次填入 64 位 `PROXY_TOKEN` 后加密存入 **iOS 系统钥匙串（Keychain）**（含免费自签环境沙盒兜底），杀后台、重启手机或空闲超时后**无需再次输入长凭据**。
> - **后续仅需 6 位 2FA 极速解锁**：超时重验时仅弹出原生单手 6 格数字面板，支持**一键读取剪贴板自动填充并提交**，输满 6 位瞬间进入。
> - **自签证书自动信任 + iPhone 屏幕深度适配**：原生支持 `https://IP:端口` 自签 TLS 证书首次指纹绑定（TOFU）零告警；消除 iOS 点击聊天框自动放大页面问题，避让灵动岛与底部横条安全区，右侧附带可上下拖拽的快捷悬浮球。
> - 📦 **直接下载 `.ipa` 安装包**：[**前往 Releases 下载 `CCDT-iOS.ipa`**](https://github.com/Dgkncn/ccdt-roxy-claude-guide/releases/latest) ｜ 📘 [**查看完整更新说明 (`CHANGELOG.md`)**](./CHANGELOG.md) ｜ 📱 [**阅读手机端安装教程**](./docs/06-第五步-手机端iOS客户端安装与使用教程.md)

---

## 📖 目录导航

- [🆕 版本更新说明（Changelog）](./CHANGELOG.md)
- [一、前提准备说明（服务器配置 / 所需软件 / 四大风控标准）](#一前提准备说明服务器配置--所需软件--四大风控标准)
- [二、开源借鉴与致谢出处（Attribution & Credits）](#二开源借鉴与致谢出处attribution--credits)
- [三、全景脑图与开源教程图（一眼看懂三步双分支）](#三全景脑图与开源教程图一眼看懂三步双分支)
- [四、分步快速执行与手机端客户端索引](#四三步快速执行与分步教程索引)
- [📱 第五步（可选）：iPhone / iPad 原生封装客户端（CCDT-iOS.ipa）](#第五步可选iphone--ipad-原生封装客户端ccdt-iosipa)
- [五、仓库目录结构](#五仓库目录结构)
- [六、⚠️ 核心防封注意事项](#六️-核心防封注意事项)
- [🛠️ 常见问题与排错（实测踩坑记录）](./docs/05-常见问题与排错-实测踩坑记录.md)
- [📬 联系方式与问题反馈](#-联系方式与问题反馈-contact--links)

---

## 一、前提准备说明（服务器配置 / 所需软件 / 四大风控标准）

### 1. 远程 Linux 服务器配置要求

| 配置项 | 最低要求 | 推荐配置与说明 |
| :--- | :--- | :--- |
| **操作系统** | Ubuntu 22.04+ / Debian 12+ / Armbian 13+ | 推荐 **Debian 12/13** 或 **Ubuntu 24.04 LTS**（6.x 内核支持 Landlock 安全隔离） |
| **CPU 与架构** | 1 核 `x86_64`（或 `arm64`） | 代码编译与测试均在你本机执行，服务端仅运行 Claude Code 控制层，低配小机即可 |
| **内存与 Swap** | **1 GB 物理内存 + 1 GB Swap** | 单个活跃会话约占 300 MB；1 GB 小机型脚本会自动写入 `PROXY_MAX_RUNS='1'` 防爆内存；2 GB+ 可多并发 |
| **磁盘与端口** | 剩余磁盘 `>= 5 GB`；仅开放 **1 个 TCP 端口** | 默认控制端口为 `8787/TCP`，本机客户端全部主动向外连接，被控电脑无需公网 IP 或端口映射 |
| **出口 IP 选择** | 方案 2A：原生家宽 VPS / 海外家里云<br>方案 2B：普通高速机房 VPS + **静态住宅家宽代理** | 若服务器自身是机房 IP（如常见廉价 VPS），无需换机器，在第二步挂载一条 `>=90` 分的静态家宽 ISP 代理即可实现“高速中转 + 纯净家宽落地” |

### 2. 本机电脑（Windows / macOS）所需软件

1. **操作系统**：Windows 10 / 11（x64）或 macOS 12 Monterey 及以上（Apple Silicon / Intel）。
2. **RoxyBrowser 指纹浏览器**（免费版即可，自带免费独立窗口额度与本地 OpenAPI）：
   - 官方下载：[https://roxybrowser.com/zh/download](https://roxybrowser.com/zh/download)
   - 安装登录账号后，在客户端左侧菜单点击 **【API】** ➔ 开启 **【API 接口状态】** 开关，即可查看你的 `API 密钥` 与端口（默认 `50000`）。
3. **Node.js 运行时（免手动安装）**：
   - 第二步安装 `ccdt` 客户端时，安装包已自带独立 Node.js 运行时；第三步脚本会自动检测并直接复用 `ccdt` 内置的 Node，开箱即用。

### 3. 四大 Claude 登录环境核验金标准

本项目所有检测脚本与自检窗口均严格围绕以下 4 条实战标准构建：

1. **[ip.net.coffee/claude/](https://ip.net.coffee/claude/)**：信任评分 **`>= 90` 分**，且原生属性为 **住宅家宽（`Residential = true, Datacenter = false`）**。
2. **DNS 与 WebRTC 零泄漏**：`claude.ai` 与默认出口路由一致，无国内/港澳递归 DNS 抢答，浏览器 WebRTC 不暴露本机局域网或真实公网 IP（全绿）。
3. **[ping0.cc](https://ping0.cc/)**：IP 类型显示为**家庭宽带**，风控纯净度与 **AI 适用性均为绿色**。
4. **[fuck-claude.com](https://fuck-claude.com/zh/)**：客户端环境中国特征风控分 **`< 30` 分**（本套件内置 CJK 中文字体探测屏蔽扩展，可将中文 Windows/Mac 压至 **`1～2 / 100` 理论极限低分**）。

---

## 二、开源借鉴与致谢出处（Attribution & Credits）

本教程与自动化脚本套件站在以下优秀开源项目与社区经验的肩膀上构建，特此致谢：

- **远程隧道与多端会话核心引擎**：[**`sun168567/cc-desk-tunnel`**](https://github.com/sun168567/cc-desk-tunnel)（作者 [@sun168567](https://github.com/sun168567)，Apache License 2.0）—— 提供了不修改官方 Claude Code 本体、经加密反向隧道操作多台内网电脑的完整服务端与 `ccdt` 客户端实现。
- **指纹浏览器本地自动化接口规范**：[**`roxybrowserlabs/local-API`**](https://github.com/roxybrowserlabs/local-API) 与 [**`roxybrowserlabs/roxybrowser-mcp-server`**](https://github.com/roxybrowserlabs/roxybrowser-mcp-server) —— 提供了 RoxyBrowser OpenAPI 3.0 的工作空间、代理与浏览器指纹参数标准。
- **隔离与自检防护设计**：[**`Lee-xeo/Claude-Cage`**](https://github.com/Lee-xeo/Claude-Cage)（MIT License）—— 第四步 v3 借鉴了它的防护思路：凭据不进入运行环境、DNS 经代理走 DoH、默认禁止访问宿主机与局域网、11 项必过自检与“默认断网、自检通过才放行”，以及多家出口 / 地理位置服务交叉核对。本仓库按“远程服务器 + Docker”的架构用 bash / python3 标准库重新实现，未复制其代码。
- **环境检测站点与社区防封经验**：感谢 `ip.net.coffee`、`ping0.cc`、`fuck-claude.com` 提供的免费检测工具，以及 [**LinuxDo 开源社区**](https://linux.do/) 众多开发者关于真实家宽环境对齐、原生 CLI 调用与 5 小时窗口保护的实践分享。

---

## 三、全景脑图与开源教程图（一眼看懂三步双分支）

### 1. 高清三步全链路开源架构脑图

<p align="center">
  <img src="./assets/workflow-mindmap.svg" alt="Claude + CC-Desk-Tunnel + Roxy 指纹浏览器三步全景脑图" width="100%" />
</p>

> 📘 **详细脑图文字拆解说明文档**：请阅读 [**docs/00-全流程脑图与架构总览.md**](./docs/00-全流程脑图与架构总览.md)

### 2. Mermaid 完整交互决策流程图

```mermaid
flowchart TD
    Start(["准备远程 Linux 服务器 + 本机 Windows / macOS"]) --> Step1["第一步：运行 01-check-server.sh\n扫描硬件/MAC指纹/IP信任分/家宽属性/DNS/环境分\n在 Linux 终端输出报告并缓存原始基线"]
    Step1 --> Judge{"服务器原生环境是否满足\n>=90分真家宽 & 环境分<30?"}

    Judge -- "满足 (分支 2A)" --> S2A_Preview["打印【2A 原生达标汇总预览表格】\n可选开启服务器轻量带密代理 (供 3.1 用)"]
    S2A_Preview --> S2A_Gate{"交互确认：下一步?"}
    S2A_Gate -- "确认下一步" --> S2A_Run["对齐系统时区 + 部署 cc-desk-tunnel & ccdt\n输出连接三要素 + 服务器代理串 IP:端口:账号:密码"]

    Judge -- "不满足 (分支 2B)" --> S2B_Input["输入框填写购买的静态家宽 (IP:端口:账号:密码)\n打印字段解析预览确认"]
    S2B_Input --> S2B_Retest["挂静态代理在 Linux 重测并打印双列对比表：\n【原始服务器直连结果】 vs 【挂静态家宽后结果】"]
    S2B_Retest --> S2B_Gate{"交互确认：下一步 / 换IP重测?"}
    S2B_Gate -- "换代理 (r)" --> S2B_Input
    S2B_Gate -- "确认下一步" --> S2B_Run["对齐静态IP时区 + 三层全链路绑定代理 (含SOCKS5桥)\n部署 cc-desk-tunnel & ccdt 并输出连接三要素"]

    S2A_Run --> LocalClient["本机运行安装脚本 (Win .ps1 / Mac .sh)\n输入三要素表格预览确认 -> 自动安装并登录 ccdt"]
    S2B_Run --> LocalClient

    LocalClient --> Step3["第三步：运行 03-roxy-claude-auth (Win / Mac)\n填入 Roxy API 密钥与端口，选择对应场景"]
    Step3 -- "场景 3.1 (原生满足机)" --> M31["粘贴 2A 输出的远程服务器代理串\n自动同步服务器时区/地域/英文环境"]
    Step3 -- "场景 3.2 (挂静态家宽机)" --> M32["粘贴购买的同款静态家宽代理串\n自动同步静态 IP 时区/地域/英文环境"]

    M31 --> RoxyOpen["预览确认下一步 -> 调用 Roxy API 创建并打开窗口\n自动注入 CJK 字体探测屏蔽扩展 + WebRTC 替换"]
    M32 --> RoxyOpen
    RoxyOpen --> Tabs["自动打开 4 个窗口自检与登录：\nip.net.coffee | ping0.cc | fuck-claude.com | claude.ai\n登录 Claude 后配合本机 ccdt 粘贴 OAuth 链接完成授权"]
```

### 3. Linux 终端双列对比表格预览与四窗自检示意图

<p align="center">
  <img src="./assets/terminal-preview-demo.svg" alt="第二步分支2B原始与挂静态家宽双列对比表格预览" width="100%" />
</p>

<p align="center">
  <img src="./assets/roxy-4tabs-guide.svg" alt="第三步Roxy指纹窗口四站自检与授权核对图" width="100%" />
</p>

---

## 四、三步快速执行与分步教程索引

你可以克隆本仓库到本地，也可以直接在对应终端按下面的一键命令分步运行：

### 第一步：检测远程 Linux 服务器环境
📘 **详细图文教程**：[**docs/01-第一步-检测远程服务器环境教程.md**](./docs/01-第一步-检测远程服务器环境教程.md)

在远程 Linux 服务器 SSH 终端执行：
```bash
curl -fsSLO https://raw.githubusercontent.com/Dgkncn/ccdt-roxy-claude-guide/main/scripts/linux/01-check-server.sh
bash 01-check-server.sh
```

---

### 第二步：表格预览确认 + 部署服务端与本机客户端
📘 **详细图文教程**：[**docs/02-第二步-部署服务端与本机客户端教程.md**](./docs/02-第二步-部署服务端与本机客户端教程.md)

**1. 远程 Linux 服务器端执行（自动识别走 2A 达标预览直装，或走 2B 填静态家宽双列对比预览后安装）：**
```bash
curl -fsSLO https://raw.githubusercontent.com/Dgkncn/ccdt-roxy-claude-guide/main/scripts/linux/02-deploy-server.sh
sudo bash 02-deploy-server.sh
```

**2. 本机电脑端安装配对 `ccdt`（Windows / macOS 二选一）：**

- **Windows 端（PowerShell）**：
  ```powershell
  Invoke-WebRequest -Uri "https://raw.githubusercontent.com/Dgkncn/ccdt-roxy-claude-guide/main/scripts/windows/02-install-client.ps1" -OutFile "02-install-client.ps1"
  powershell -ExecutionPolicy Bypass -File .\02-install-client.ps1
  ```
- **macOS 端（Terminal）**：
  ```bash
  curl -fsSLO https://raw.githubusercontent.com/Dgkncn/ccdt-roxy-claude-guide/main/scripts/macos/02-install-client.sh
  bash 02-install-client.sh
  ```

---

### 第三步：本机 Roxy 指纹窗口自动对齐 + 四站自检 + 登录授权
📘 **详细图文教程**：[**docs/03-第三步-Roxy指纹窗口自检与Claude授权教程.md**](./docs/03-第三步-Roxy指纹窗口自检与Claude授权教程.md)

将本仓库克隆或下载解压到你的本机（Windows 或 macOS），打开 RoxyBrowser 并启用左侧【API】开关后运行：

- **Windows 端**：直接双击运行 `scripts\windows\启动第三步-Roxy指纹窗口配置.bat`（或在 PowerShell 运行 `scripts\windows\03-roxy-claude-auth.ps1`）。
- **macOS 端**：
  ```bash
  git clone https://github.com/Dgkncn/ccdt-roxy-claude-guide.git
  cd ccdt-roxy-claude-guide
  bash scripts/macos/03-roxy-claude-auth.sh
  ```

---

### 第四步（强烈推荐）：代理存活监测与零泄漏自动熔断守护（Kill-Switch）
📘 **详细图文教程**：[**docs/04-第四步-代理存活监测与防漏IP熔断守护教程.md**](./docs/04-第四步-代理存活监测与防漏IP熔断守护教程.md)

<p align="center">
  <img src="./assets/killswitch-guard-flow.svg" alt="第四步双保险零泄漏熔断守护架构图" width="100%" />
</p>

防止静态家宽代理突发断线或上游换脏 IP 时暴露服务器真实机房 IP（**内核 `DOCKER-USER` 独立链防直连硬锁（先挂新锁再删旧锁、开机先于 Docker 加锁、网桥变化自动迁移）+ 断线立即切断全部 Claude 连接 + 模式 2 原 IP 自动自愈 + 可选交互配置 Telegram 机器人报警**）。

**v3 新增**（借鉴 [Claude-Cage](https://github.com/Lee-xeo/Claude-Cage) 的防护设计）：
- **`ccdt-egress` 无凭据出口**：宿主机上的转发服务持有代理账号密码，容器只拿到 `http://<网关>:3128`，读不到凭据，也无法绕过它直连上游。
- **DNS 经静态出口走 DoH**：容器的 DNS 不再由宿主机用机房 IP 发出；AAAA 返回空，`.local` / `.internal` 返回 NXDOMAIN。
- **宿主机隔离**：容器只能访问出口转发与 SSH，访问不到 x-ui、frps、nps 等宿主机服务；被拦截的连接写入内核日志（`ccdt-guard blocked`）。
- **11 项自检 + 检测报告**：出站约束、代理、DNS、出口一致性（6 家出口 + 3 家地理位置交叉核对）、时区语言、宿主隔离、断网保护、UDP、IPv6 等；报告绑定当前配置、24 小时有效。`--gate enforce` 时自检不通过外网保持关闭。

```bash
curl -fsSLO https://raw.githubusercontent.com/Dgkncn/ccdt-roxy-claude-guide/main/scripts/linux/04-setup-proxy-guard.sh
sudo bash 04-setup-proxy-guard.sh            # 默认 --gate warn：自检只报警
sudo ccdt-guard report                        # 查看 11 项自检报告
```

---

### 第五步（可选）：iPhone / iPad 原生封装客户端（`CCDT-iOS.ipa`）
📘 **详细图文教程**：[**docs/06-第五步-手机端iOS客户端安装与使用教程.md**](./docs/06-第五步-手机端iOS客户端安装与使用教程.md) ｜ 📦 **安装包下载**：[**GitHub Releases (`CCDT-iOS.ipa`)**](https://github.com/Dgkncn/ccdt-roxy-claude-guide/releases/latest)

针对出门在外使用手机随时查看思考过程、审批操作或直接调度远程会话的场景，本仓库 [`ios/`](./ios/) 目录内置了基于 **SwiftUI + `WKWebView` + iOS `Keychain`** 原生编译的 **`CCDT-iOS.ipa`**（支持 iOS 16.0+）：

- **凭据永久持久化**：首次填入一次 64 位 `PROXY_TOKEN` 服务凭据即加密保存在系统钥匙串（带免费自签沙盒兜底），以后**永远无需重输长凭据**；
- **6 位 2FA 极速解锁**：桌面端开启「Web 访问 + 两步验证」后，手机空闲超时重登只需输入或**一键粘贴 6 位动态码**即可秒进；
- **自签证书零拦截 & 手机屏幕适配**：自动绑定自签 HTTPS 证书 SHA-256 指纹（TOFU），消除点击聊天框页面自动放大抖动，适配灵动岛/底部安全区与右侧可拖动悬浮菜单；
- **全渠道安装支持**：内置 `ldid` 伪签与权限声明，支持 **巨魔（TrollStore）直接永久安装**，也支持 **爱思助手 / Sideloadly / AltStore / 个人开发者证书签名安装**。

---

## 五、仓库目录结构

```text
ccdt-roxy-claude-guide/
├── README.md                                          # 仓库主页：前提说明、更新公告、脑图与快速命令
├── CHANGELOG.md                                       # 版本更新说明 (含 v1.1.0 手机端 iOS IPA 更新详情)
├── LICENSE                                            # MIT 开源许可协议
├── .gitattributes                                     # 跨平台换行符保护 (.sh/.swift 锁定 LF, .ps1/.bat 锁定 CRLF)
├── .github/workflows/
│   └── build-ios-ipa.yml                              # GitHub Actions macOS-15 Xcode 自动构建 CCDT-iOS.ipa 流水线
├── assets/
│   ├── workflow-mindmap.svg                           # 开源教程图 1：三步双分支全链路脑图
│   ├── terminal-preview-demo.svg                      # 开源教程图 2：2B 原始 vs 静态家宽终端对比预览图
│   ├── roxy-4tabs-guide.svg                           # 开源教程图 3：Roxy 四标签页自检与授权核对图
│   └── killswitch-guard-flow.svg                      # 开源教程图 4：双保险零泄漏熔断守护架构图
├── docs/
│   ├── 00-全流程脑图与架构总览.md                     # 架构与各分支路径详细说明
│   ├── 01-第一步-检测远程服务器环境教程.md            # 第一步教程
│   ├── 02-第二步-部署服务端与本机客户端教程.md        # 第二步教程（含 Linux / Windows / macOS）
│   ├── 03-第三步-Roxy指纹窗口自检与Claude授权教程.md  # 第三步教程（含 3.1 / 3.2、账号密码登录与授权）
│   ├── 04-第四步-代理存活监测与防漏IP熔断守护教程.md  # 第四步教程（v3：无凭据出口、宿主隔离、11 项自检、TG 报警）
│   ├── 05-常见问题与排错-实测踩坑记录.md              # 实测踩坑记录：本机 TUN、跨境超时、误熔断、DNS 旁路等
│   └── 06-第五步-手机端iOS客户端安装与使用教程.md     # 第五步教程：CCDT-iOS.ipa 安装、钥匙串持久化与 2FA 解锁
├── ios/                                               # iPhone / iPad 原生封装客户端源码 (SwiftUI + Keychain + WKWebView)
│   ├── project.yml                                    # XcodeGen 工程定义文件
│   ├── CCDTClient/                                    # SwiftUI 源码、钥匙串存储、TOFU 证书绑定、移动端适配与图标
│   └── scripts/build-ipa.sh                           # 一键编译并生成 ldid 伪签 CCDT-iOS.ipa 脚本
└── scripts/
    ├── linux/
    │   ├── 01-check-server.sh                         # 第一步：Linux 服务器全维度只读检测脚本
    │   ├── 02-deploy-server.sh                        # 第二步：2A/2B 表格预览交互部署脚本
    │   └── 04-setup-proxy-guard.sh                    # 第四步：ccdt-egress + guard v3 + 11 项自检 (含出口切换与自动回滚)
    ├── windows/
    │   ├── 02-install-client.ps1                      # 第二步：Windows 本机 ccdt 安装配对脚本
    │   ├── 03-roxy-claude-auth.ps1                    # 第三步：Windows Roxy 指纹窗口创建脚本
    │   └── 启动第三步-Roxy指纹窗口配置.bat            # Windows 双击快捷启动入口
    ├── macos/
    │   ├── 02-install-client.sh                       # 第二步：macOS 本机 ccdt 安装配对脚本
    │   └── 03-roxy-claude-auth.sh                     # 第三步：macOS Roxy 指纹窗口创建脚本
    └── shared/
        ├── roxy-api-runner.mjs                        # Win/Mac 跨平台 Roxy Local API 核心驱动
        └── roxy-cjk-shield/                           # 自动挂载的 CJK 中文字体探测屏蔽扩展
            ├── manifest.json
            └── shield.js
```

---

## 六、⚠️ 核心防封注意事项

1. **网页授权与服务端运行必须保持同一出口 IP 与同时区**：切勿在中文桌面普通浏览器（暴露东八区时区、微软雅黑字库与本地 IP）直接点开 `ccdt` 的 OAuth 登录链接，务必粘贴到第三步生成的同出口 Roxy 指纹窗口内完成授权。
2. **全链路代理覆盖**：`02-deploy-server.sh` 会把静态家宽代理同时写入 `service.env`、`provider.json` 与 `~/.claude/settings.json` 三处并附带 `NO_PROXY` 回环豁免，确保首次兑换 OAuth 令牌与日常对话都走同一条家宽。运行第四步 v3 后，这三处会改为不带凭据的 `ccdt-egress` 地址，账号密码只保留在宿主机上。
3. **本机代理软件（Karing / Clash Verge / v2rayN 等）开着 TUN 时，要设两条直连**：`<服务器IP>`（否则本机 SSH 连服务器会卡住）和 `<静态代理IP>`（否则 TUN 的流量嗅探会改写发往 `claude.ai` 的连接，Roxy 窗口登录 Claude 可能不经过静态 IP）。详见 [常见问题与排错](./docs/05-常见问题与排错-实测踩坑记录.md)。
4. **首次打开 Roxy 窗口下载内核提示**：若你本机挂着翻墙软件的全局/系统代理，首次在 Roxy 拉取国内阿里云节点的 Chrome 内核可能超时；临时关一下本机系统代理，点打开下载完内核即可（指纹窗口自身独立走绑定的家宽代理）。
5. **控制 5 小时窗口使用节奏**：避免用自动化脚本连续 24 小时卡点顶满每个 5 小时窗口；日常长任务优先使用 `ccdt` 终端（交互式 CLI 计入 5 小时窗口的额度权重约为 SDK 的一半）。
6. **第四步会重启一次 cc-desk-tunnel**：首次安装 v3 时需要把容器的代理切换到 `ccdt-egress`，服务会中断约 30 秒；任何一步验证失败都会自动回滚到切换前的配置。
7. **先观察再强制，并配好报警**：自检先用默认的 `warn` 模式观察 2～3 天，确认没有误判再用 `--gate enforce`；建议配置 Telegram 报警（`sudo ccdt-guard telegram`），熔断后如果无法自动恢复，服务会一直停着，没有报警只能等你自己发现。
8. **严守服务器信任与凭据安全**：`cc-desk-tunnel` 连接期间可在已接入电脑上执行命令，请仅部署在自己独享可控的服务器上；切勿在群聊、截图或 Issue 中泄露你的 `服务凭据`、真实服务器 IP、代理账号密码或 Roxy API 密钥。

---

## 📬 联系方式与问题反馈 (Contact & Links)

- 🐦 **有问题联系推特 / X**：[https://x.com/zixunclub](https://x.com/zixunclub)（`@zixunclub`）
- 🤝 **友情链接**：[LinuxDo 开源社区 (https://linux.do/)](https://linux.do/)
- ⭐ 如果本项目对你有帮助，欢迎点个 **Star** 支持！

<div align="center">

### 📢 **有任何问题联系推特：[https://x.com/zixunclub](https://x.com/zixunclub)**

[![Twitter Follow](https://img.shields.io/badge/X%20(Twitter)-%40zixunclub-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/zixunclub)

</div>
