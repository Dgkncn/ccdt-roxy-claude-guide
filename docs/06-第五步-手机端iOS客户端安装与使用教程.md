# 第五步（可选）：iPhone / iPad 原生封装客户端（`CCDT-iOS.ipa`）安装与使用教程

[![Twitter Contact](https://img.shields.io/badge/Twitter_%2F_X-@zixunclub-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/zixunclub)

> 🐦 **有任何问题联系推特：[https://x.com/zixunclub](https://x.com/zixunclub)（`@zixunclub`）**  
> ✦ **作者 / 归属**：`nnnnbbbplus`（[@Dgkncn](https://github.com/Dgkncn)）

---

## 一、为什么需要独立的 iOS `.ipa` 客户端？

离开电脑在外时，如果直接用手机浏览器访问 CC Desk Tunnel 的 Web 端，通常会遇到三个明显痛点：

1. **每次会话空闲超时都要重输 64 位长服务凭据**：服务端默认带有空闲超时保护，一旦超时，手机网页端必须同时重新粘贴 64 位 `PROXY_TOKEN` 服务凭据 + 6 位动态验证码，操作繁琐。
2. **自签名 HTTPS 证书告警与断流**：直接通过 `https://<服务器IP>:8787` 访问默认自签名证书时，手机浏览器容易反复拦截或中断 `wss://` 实时对话流。
3. **手机小屏点击输入框自动放大页面**：iOS 浏览器在输入控件字号小于 `16px` 时会自动放大整个视口，导致顶栏飞走、打字体验割裂。

为此，本仓库提供基于 **SwiftUI + `WKWebView` + iOS 系统钥匙串（`Keychain`）** 原生编译打包的 **`CCDT-iOS.ipa`** 客户端（源码位于 [`ios/`](../ios/)）：

- **凭据一次输入、永久保存**：首次配置后，`PROXY_TOKEN` 加密存入 iOS 系统钥匙串（同时内置沙盒容器自动兜底，兼容无钥匙串权限组的免费自签环境），杀后台或重启手机均不会丢失。
- **后续仅需输入 6 位 2FA 动态码**：会话有效期内秒进对话界面；空闲过期需重验时，自动弹出原生单手 **6 格数字解锁面板**（长凭据后台自动带入），支持系统验证码填充、**一键读取剪贴板自动登录**，按完第 6 位数字瞬间解锁进入。
- **自签 TLS 证书 TOFU 指纹锁定**：首次连接自动记录并绑定服务端证书 SHA-256 指纹，零浏览器安全弹窗，`wss://` 实时思考流稳定在线。
- **iPhone 屏幕与手势深度适配**：消除点击输入框自动缩放、避让灵动岛/刘海与底部横条安全区、代码块独立横向顺滑滚动，并在右侧提供可上下拖拽的半透明快捷悬浮球（刷新界面 / 手动锁定回 2FA / 修改服务器与凭据）。

---

## 二、服务端前置设置（1 分钟开启）

1. 在电脑上打开已连接的 **CC Desk Tunnel 桌面客户端 ➔ 设置 ➔ Web 访问（浏览器访问）**；
2. 打开 **【启用 Web 访问】** 开关；
3. **强烈建议开启【两步验证（TOTP）】**：点击设置两步验证，用 iPhone 自带「密码」App 或 Google / Microsoft Authenticator 扫描二维码绑定 6 位动态码；
4. *（可选安全加固）*：可填写一个自定义的 **【服务端访问路径】**（例如 `/my-secret-entry`），其他未授权路径将直接返回 `404`。

---

## 三、下载与安装 `CCDT-iOS.ipa`（支持 iOS 16.0+）

前往本仓库 **[Releases 页面](../../releases)** 下载最新版的 **`CCDT-iOS.ipa`**：

### 方式 A：巨魔商店（TrollStore）永久直装
安装包已通过 `ldid` 注入伪签与钥匙串权限声明：
1. 在 iPhone 上下载 `CCDT-iOS.ipa`；
2. 分享并选择在 **TrollStore** 中打开，点击 **Install** 即可永久安装，无 7 天过期限制。

### 方式 B：常规自签安装（Sideloadly / AltStore / SideStore / 爱思助手 / 证书签名器）
1. 在电脑端打开 **Sideloadly**、**AltStore** 或 **爱思助手（工具箱 ➔ IPA 签名）**（或手机端证书签名工具）；
2. 拖入下载好的 `CCDT-iOS.ipa`，使用你的个人 Apple ID 或 `.p12` 开发者证书签名并安装到手机；
3. 若使用免费个人 Apple ID 签名，首次打开前在手机 **设置 ➔ 通用 ➔ VPN 与设备管理** 中信任对应开发者描述文件即可。

---

## 四、首次配置与日常 2FA 秒解流程

1. **首次打开 App（仅需一次）**：
   - **服务端访问地址**：填入 `https://<你的服务器IP>:8787`（若设置了自定义路径则填 `https://<你的服务器IP>:8787/<自定义路径>`，支持点右上角「粘贴地址」）；
   - **服务凭据**：点击 **「一键粘贴凭据」** 填入服务端部署时生成的 64 位 `PROXY_TOKEN`；
   - **两步验证动态码**：填入验证器当前的 6 位数字（支持「粘贴验证码」）；
   - 点击 **「保存凭据并登录」** —— 验证通过后凭据即永久保存。
2. **日常打开与超时解锁**：
   - 未超时状态下：点开桌面图标直接进入完整会话界面；
   - 空闲超时后：自动弹出 **「安全验证解锁」** 卡片（顶部绿色提示 *“✓ 服务凭据已从 iOS 钥匙串自动加载”*），直接输入 6 位动态码或点 **「一键粘贴 6 位动态码并登录」** 即可秒进。
3. **右侧悬浮球快捷菜单**：
   - 进入界面后右侧有一枚半透明盾牌悬浮按钮（可按住上下拖动位置避开视线），点开可随时执行 **刷新界面**、**锁定（回 2FA 验证页）** 或 **服务器与凭据设置**（如服务器重签过 TLS 证书，也可在设置页点「重置此服务器证书信任」）。

---

## 📬 联系方式与问题反馈 (Contact & Links)

- 🐦 **有问题联系推特 / X**：[https://x.com/zixunclub](https://x.com/zixunclub)（`@zixunclub`）
- 🤝 **友情链接**：[LinuxDo 开源社区 (https://linux.do/)](https://linux.do/)
- ⭐ 如果本项目对你有帮助，欢迎点个 **Star** 支持！

<div align="center">

### 📢 **有任何问题联系推特：[https://x.com/zixunclub](https://x.com/zixunclub)**

[![Twitter Follow](https://img.shields.io/badge/X%20(Twitter)-%40zixunclub-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/zixunclub)

</div>
