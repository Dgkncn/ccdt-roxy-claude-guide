# 第三步教程：Roxy 指纹窗口自动对齐、四窗自检与 Claude 登录授权（Windows & macOS）

为了避免在本机普通浏览器点开登录授权链接时暴露国内东八区时区、微软雅黑等中文字体以及不一致的代理 IP，第三步通过 **RoxyBrowser 本地 API** 一键创建与远程 Linux 服务器环境完全对齐的独立指纹窗口，并自动打开 4 个窗口完成自检与授权。

<p align="center">
  <img src="../assets/roxy-4tabs-guide.svg" alt="Roxy四窗自检与授权说明图" width="100%" />
</p>

---

## 一、运行前准备（1 分钟）

1. 在你本机（Windows 或 macOS）安装并打开 [**RoxyBrowser 指纹浏览器**](https://roxybrowser.com/zh/download)，注册并登录账号。
2. 在 RoxyBrowser 左侧菜单栏点击 **【API】** ➔ 打开 **【API 接口状态】** 开关：
   - 复制页面显示的 **API 密钥（Token）**；
   - 确认端口号（默认为 `50000`；建议关闭底部的“允许局域网访问”，仅保留本机调用更安全）。
3. 将本仓库下载或克隆到本机：
   ```bash
   git clone https://github.com/Dgkncn/ccdt-roxy-claude-guide.git
   cd ccdt-roxy-claude-guide
   ```

---

## 二、运行第三步自动建窗脚本（支持双场景 3.1 与 3.2）

- **Windows 用户**：直接双击运行 `scripts\windows\启动第三步-Roxy指纹窗口配置.bat`（或在 PowerShell 运行 `scripts\windows\03-roxy-claude-auth.ps1`）。
- **macOS 用户**：在终端执行：
  ```bash
  bash scripts/macos/03-roxy-claude-auth.sh
  ```

### 交互流程说明

1. **填写 Roxy API 信息**：按提示粘贴刚才复制的 `API 密钥`，端口直接回车使用默认 `50000`。
2. **选择你的远程服务器对应模式**：
   - **选 `[1]`（场景 3.1：针对环境满足的服务器）**：粘贴第 `2A` 步服务器输出的 `服务器IP:端口:账号:密码` 代理串，让指纹浏览器直接走远程服务器 IP 出站。
   - **选 `[2]`（场景 3.2：针对挂静态家宽的服务器）**：粘贴你在第 `2B` 步购买并绑定的**同一条静态家宽代理串** `IP:端口:账号:密码`，让指纹浏览器与远程服务器共用同一个静态家宽出口。
3. **核对【指纹窗口配置预览表】并确认下一步**：
   - 脚本会先通过该代理实测连通性，自动查出该 IP 的精确归属城市、信任分与 IANA 时区（如 `GMT-08:00 America/Los_Angeles` 或 `GMT+09:00 Asia/Tokyo`），打印完整预览表。
   - 按 **回车（或输入 `y`）** 确认下一步，脚本即刻调用 Roxy API 创建窗口、自动挂载 `roxy-cjk-shield` 中文字体探测屏蔽扩展，并自动弹出浏览器窗口！

> **首次打开内核下载提示**：若你电脑开着翻墙软件的「系统代理」，首次拉取 Roxy 的 Chrome 内核包可能因绕行海外代理而超时报错。此时只需把本机翻墙软件的系统代理临时关掉 15 秒，在 Roxy 列表点【打开】用国内宽带直连秒下完内核即可（指纹窗口内部独立绑定了你的家宽代理，不依赖本机系统代理）。

---

### 建窗前的多来源出口核对（自动）

脚本在创建窗口之前，会经你填写的代理同时请求以下服务，**任何一项不满足就拒绝建窗**，避免用错误的时区或地区去登录 Claude：

| 核对项 | 使用的服务 | 通过条件 |
|---|---|---|
| 出口 IP | `icanhazip`、`checkip.amazonaws.com`、`whatismyip.akamai.com`、`1.1.1.1/cdn-cgi/trace`、`api.ipify.org`、`geojs.io` | 至少 4 家有结果，且全部等于 `claude.ai` 看到的出口 IP |
| 地理位置 | 主：`ipwho.is`、`api.ip.sb`、`geojs.io`；备用：`ip-api.com`、`ipwhois.app`、`ipapi.co` | 至少 2 家国家一致，且不是中国大陆 / 港澳；窗口时区取多数结果 |
| 信誉分（参考） | `ip.net.coffee` | 只显示，不参与判断 |

这套核对与服务器第四步的自检使用同一组服务和规则（设计参考 [Claude-Cage](https://github.com/Lee-xeo/Claude-Cage)），本机窗口和服务器的结论因此一致。

### 建窗后的配置回读（自动）

窗口创建或更新后，脚本会从 Roxy 读回窗口的实际配置：**代理地址和端口与预期不一致时，不会自动打开窗口**。Roxy 的窗口详情接口不返回时区和语言，脚本会提示你在打开后的 `fuck-claude.com` 标签页上目视核对。

---

## 三、核对自动打开的 4 个窗口，并完成 Claude 账号授权

指纹浏览器弹出后，会自动加载好 4 个标签页，按从左到右顺序操作：

### 1. 前 3 个标签页：10 秒快速自检
- **标签页 1 (`ip.net.coffee/claude/`)**：确认显示的出口 IP 与远程服务器一致，评分 **`>= 90`**，且 DNS 与 WebRTC 全部为绿色。
- **标签页 2 (`ping0.cc/`)**：若出现真人验证框手点一下，确认 IP 类型为**家庭宽带**、纯净度与 **AI 适用性为绿色**。
- **标签页 3 (`fuck-claude.com/zh/`)**：点击检测，确认 `已安装中文字体` 已变为 **`+0 (none detected)`**，总风控分仅为 **`1～2 / 100`**（注：Windows `+2` / Mac `+1` 为该站写死的系统基础底分，已是纯正美版真机的理论最低极限分）。

### 2. 第 4 个标签页 (`claude.ai/login`)：只有账号和密码怎么登录并授权 `ccdt`？

1. **先在该标签页登录你的 Claude 网页账号**：
   - **如果是 Gmail 谷歌账号**：点击 **`Continue with Google`**，输入谷歌账号与密码完成登录。
   - **如果是 Outlook / 普通邮箱账号**：在 `claude.ai` 输入邮箱点继续后，官方会向邮箱发送 **6 位登录验证码** —— 直接在**同一个 Roxy 指纹窗口**新建一个标签页打开对应网页邮箱（用你的邮箱密码登录）取出 6 位验证码填回即可。
2. **在本机终端启动 `ccdt` 获取授权链接**：
   - 打开你电脑的终端，先新建并进入一个自己的工作目录（**切勿在 `C:\Windows\System32` 系统目录下直接运行**）：
     - **Windows (兼容 PowerShell 5.1 / 7)**：
       ```powershell
       mkdir "$HOME\my-project" -Force
       cd "$HOME\my-project"
       ccdt
       ```
     - **macOS / Linux (Terminal)**：
       ```bash
       mkdir -p ~/my-project
       cd ~/my-project
       ccdt
       ```
   - 首次提示是否信任目录时按回车选 **`Yes, I trust this folder`**；进入登录引导（或输入 `/login`）选第 1 项 **`Claude account with subscription`**。
   - **复制**终端打印出的授权链接（或在终端直接按键盘字母 `c` 一键复制链接，**切勿直接左键点开系统默认浏览器！**）。
3. **粘贴至 Roxy 指纹窗口点击 `Authorize`**：
   - 切回刚才已登录 Claude 的 **Roxy 指纹窗口**，新建标签页粘贴该授权链接回车，点击 **`Authorize`**。
   - 复制网页给出的 **Authentication Code（格式为 `xxx#state`）**，粘回本机终端 `Paste code here if prompted >` 后面（正常粘贴会显示出字符）并按回车 —— 看到登录成功即全部完成！
   > ⚠️ **Windows 旧版 PowerShell 粘贴没反应 / 不显示字符怎么办？**  
   > 如果你用的是传统蓝底 `Windows PowerShell` 窗口（`conhost.exe`），进入 Claude 全屏界面后会开启终端鼠标追踪与 Raw 模式，导致 **`Ctrl + V` 和窗口内鼠标右键均无法粘贴**。  
   > **解决办法**：鼠标右键点击窗口**最顶部的白色标题栏**（或按 `Alt + Space`）→ 选择 **`编辑(E)` → `粘贴(P)`**，看到授权码出现在 `>` 后面后再按 `Enter` 回车即可！（日常推荐用系统自带的 `Windows Terminal` 终端，支持 `Ctrl + Shift + V` 直接粘贴。）

---

## 四、日常高频使用速查

完成一次授权后，登录态已持久化保存在远程 Linux 服务器上，后续日常开发无需再开浏览器：

```bash
ccdt                  # 在当前项目目录打开或继续最近的 Claude Code 会话（最省 5h 额度）
ccdt new "新任务"     # 在当前目录开启新会话
ccdt -r               # 方向键选择历史会话接续对话
ccdt usage            # 查看 5 小时与每周额度剩余比例及重置时间
ccdt online           # 让无界面的机器后台保持在线供跨设备调用
```
