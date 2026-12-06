# 更新说明 (Changelog)

[![Twitter Contact](https://img.shields.io/badge/Twitter_%2F_X-@zixunclub-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/zixunclub)

> 🐦 **有任何问题联系推特：[https://x.com/zixunclub](https://x.com/zixunclub)（`@zixunclub`）**  
> ✦ **作者 / 归属**：`nnnnbbbplus`（[@Dgkncn](https://github.com/Dgkncn)）

---

## [v1.1.0] - 2026-12-06 — 新增 iOS 原生封装客户端 (`CCDT-iOS.ipa`) 与移动端深度适配

### ✨ 新增功能 (New Features)
- **新增 iOS / iPadOS 原生封装客户端（`CCDT-iOS.ipa`，支持 iOS 16.0+）**：
  - 源码合入 [`ios/`](./ios/) 目录，支持通过 GitHub Actions `macos-15` Xcode 自动编译打包，预编译安装包同步发布至本仓库 **[Releases](../../releases)**。
  - **服务凭据永久持久化**：首次输入 64 位 `PROXY_TOKEN` 服务凭据后自动加密存入 **iOS 系统钥匙串（Keychain）**（含免费自签环境沙盒自动兜底），杀后台、重启手机或服务端空闲超时后均无需再次输入长凭据。
  - **仅需 6 位 2FA 动态码极速解锁**：会话过期或手动锁屏后，自动拦截原网页登录框并弹出原生单手 **6 格数字解锁面板**，支持系统验证码填充、**一键读取剪贴板并自动提交**，输满 6 位数字瞬间恢复会话。
  - **自签 HTTPS 证书 TOFU 指纹自动信任**：在 `URLSession` 与 `WKWebView` 双层实现首次连接自动绑定服务端 TLS 证书 SHA-256 指纹，直连 `https://IP:端口` 自签名证书零弹窗拦截，`wss://` WebSocket 实时流稳定不断线。
  - **iPhone 移动端专属交互与视觉适配**：
    - 锁定视口并强制输入区字号 `>= 16px`，彻底解决 iOS 点击聊天输入框页面自动放大跳动问题；
    - 适配 iPhone 灵动岛 / 刘海屏与底部 Home 横条安全区；
    - 宽代码块独立横向触控滚动，不撑破消息气泡；
    - 右侧内置可上下自由拖拽的半透明悬浮球（支持一键刷新界面、手动锁定回 2FA 验证页、修改服务器地址或更新凭据）；支持点击 `+` 直接选手机相册或拍照上传分析。
  - **全安装渠道兼容**：内置 `ldid` 伪签与权限声明，既支持 **巨魔（TrollStore）直接永久安装**，也支持 **爱思助手 / Sideloadly / AltStore / 个人开发者证书签名安装**。
- **新增手机端完整图文说明文档**：[`docs/06-第五步-手机端iOS客户端安装与使用教程.md`](./docs/06-第五步-手机端iOS客户端安装与使用教程.md)。

---

## [v1.0.2] - 2026-11-30 — 第四步守护进程 v3、Roxy 多源交叉校验与实测排错指南

### 🛡️ 安全与稳定性升级
- **`ccdt-guard` v3 + `ccdt-egress` 无凭据隔离**：代理账号密码仅保存在宿主机 `0600` 配置中，容器内仅使用无凭据本地网关 + DoH 加密 DNS，彻底阻断容器内进程读取代理凭据或绕过代理直连；增加宿主机 `127.0.0.1` 回环健康探测兼容，防止命中 Docker `POSTROUTING MASQUERADE` 引发误熔断。
- **第三步 Roxy 6 源出口核对与本机 TUN 域名嗅探诊断**：创建指纹窗口前并行核对 6 家出口 IP 与多源地理位置一致性，回读窗口配置确认，并在本机代理软件 TUN 嗅探改写 `claude.ai` 连接时给出明确直连规则修复提示。
- **新增实测排错手册**：[`docs/05-常见问题与排错-实测踩坑记录.md`](./docs/05-常见问题与排错-实测踩坑记录.md)。

---

## 📬 联系方式与问题反馈 (Contact & Links)

- 🐦 **有问题联系推特 / X**：[https://x.com/zixunclub](https://x.com/zixunclub)（`@zixunclub`）
- 🤝 **友情链接**：[LinuxDo 开源社区 (https://linux.do/)](https://linux.do/)
- ⭐ 如果本项目对你有帮助，欢迎点个 **Star** 支持！

<div align="center">

### 📢 **有任何问题联系推特：[https://x.com/zixunclub](https://x.com/zixunclub)**

[![Twitter Follow](https://img.shields.io/badge/X%20(Twitter)-%40zixunclub-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/zixunclub)

</div>
