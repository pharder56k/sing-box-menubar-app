# AGENT_SETUP — AI Agent 安装与配置手册（sing-box 1.14+ / SingBoxMenuBar）

> 本文档供在本机运行的 AI 编程 Agent（Claude Code / Codex / Antigravity / Cursor / Orca 等）
> 按步骤执行。目标：在陌生 Mac 上装好 SingBoxMenuBar + 自备 sing-box 1.14+ 配置，
> 并闭环验收。英文用户可对照 README_EN.md 的提示词块触发本流程。

## 0. 安全护栏（必须遵守，先读）

1. **先确认、后动手**：涉及 `sudo`、安装/卸载系统级代理或守护进程、修改系统 DNS
   （`networksetup` / `/etc/resolver`）、替换 `/Library/...` 下的系统配置、
   停止任何已运行的 sing-box/TUN 进程之前，**必须停下来向用户取得明确确认**，
   并说明将执行什么、影响范围、可回滚手段。
2. **改前必备份、生效前必校验**：修改任何 `config.json` / `cache.db` / launchd plist 前，
   先留带时间戳备份（如 `config.json.bak-YYYYMMDD-HHMMSS`，0600）；
   配置改动必须先跑 `sing-box check -c <file>`（要求 0 errors、0 warnings）才允许安装。
3. **密钥零外泄**：严禁把节点服务器/UUID/密码/公钥、订阅内容、Keychain 中的
   API 密钥写入 Git 仓库、日志、shell 历史回显或对话输出。需要展示时只显示
   「已设置（长度 N）」一类脱敏信息。API 密钥只进 macOS Keychain
   （service `com.harder.sing-box-menubar`）或 0600 本机文件。
4. **禁止双核心**：任何时刻确认本机只有一个 sing-box TUN 核心在跑；
   发现外部 GUI.for.SingBox / Clash / Mihomo 的 TUN 进程时，先停下报告冲突，
   不要自行强杀（除非用户确认）。
5. **回环铁律**：sing-box 官方 API 只允许 `127.0.0.1` / `localhost` / `::1`
   （默认 `http://127.0.0.1:20124`），严禁 `0.0.0.0` 暴露。

## 1. 只读前置探测（先跑这些命令，不要改任何东西）

```bash
uname -m                                   # 期望 arm64（Apple Silicon）
sw_vers                                    # macOS >= 14 (Sonoma #)
lsof -nP -iTCP:20124 -sTCP:LISTEN          # 20124 是否被占用（占用者可能是已跑的 sing-box）
lsof -nP -iTCP:20122 -sTCP:LISTEN          # mixed 入站是否被占
ps aux | grep -i '[s]ing-box'              # 已有核心进程？属于哪个 GUI 客户端？
ifconfig utun                              # 是否已有 TUN 网卡在跑
scutil --dns | head -n 60                  # 当前 resolver #1 是谁（是否被 Tailscale 劫持）
ls /Applications | grep -iE 'tailscale|lulu|clash|mihomo|singbox|sing-box'
pgrep -lf -i 'tailscale|lulu'              # Tailscale / LuLu 是否在运行
command -v sing-box && sing-box version    # 已有核心及版本（需要 >= 1.14）
ls -ld "/Library/Application Support/sing-box-menubar" 2>/dev/null   # 托管环境是否已装机
```

探测结论先向用户汇报：架构/OS 是否达标、20124 是否被占、是否有双 TUN 风险、
Tailscale/LuLu 是否存在及其 DNS 是否已劫持。任一硬冲突未解决前，停在第 2 步之前。

## 2. Path A — 单机快速安装（推荐，约 3 分钟）

### 2.1 安装 App（二选一，优先 Homebrew）

```bash
# 方式 ① Homebrew Cask（推荐）
brew tap pharder56k/tap && brew install --cask sing-box-menubar

# 方式 ② GitHub Releases DMG（校验 sha256 后拖入 /Applications）
# 下载 SingBoxMenuBar-<ver>.dmg 与同名 .sha256 到 ~/Downloads 后：
shasum -a 256 ~/Downloads/SingBoxMenuBar-<ver>.dmg   # 与 .sha256 文件逐字核对
```

> [!IMPORTANT]
> App 为 ad-hoc 签名、无 Apple 公证。首次打开若提示「已损坏 / 无法验证开发者」，
> 先执行 `xattr -dr com.apple.quarantine /Applications/SingBoxMenuBar.app`
> 解除 quarantine，再打开 App。不要建议用户关闭全局 Gatekeeper。

### 2.2 首次启动与装机向导（这一步需要用户本人操作）

1. 打开 SingBoxMenuBar。若面板提示「尚未初始化 sing-box 托管环境」，
   点「一键安装并开启 TUN…」，由用户本人输入管理员密码（Agent 不要代输密码、
   不要读取密码）。向导会安装 `SingBoxHelper` 与 sing-box 核心到
   `/Library/Application Support/sing-box-menubar/`。
2. 引导用户导入/确认自己的 sing-box 1.14+ 配置：配置必须包含 TUN 入站与
   `services: [{type: "api", listen: "127.0.0.1", listen_port: 20124, secret: ...}]`。
   没有现成配置时，引导用户走第 3 节 Path B 模板生成一份，或从
   `templates/multi-device-sync/` 复制示例后替换节点。
3. 在 App「设置 → 连接与密钥」中确认 API 地址 `http://127.0.0.1:20124`，
   将 `config.json` 中 API 的 `secret` 写入 Keychain（App 内输入即可），
   点「测试连接」应成功。

### 2.3 打开核心

在面板开启电源开关（TUN 模式会自动托管系统 DNS；也可切到「系统代理」互斥接管）。
Agent 侧不要直接 `kill`/`launchctl` 核心，启停一律走 App/Helper。

## 3. Path B — 进阶多设备 Git + GitHub Actions + Cloudflare KV 同步

适合多台设备共用一份规则、且 iPad/安卓要一键更新订阅的用户。完整手把手步骤见
[docs/MULTI_DEVICE_SYNC.md](MULTI_DEVICE_SYNC.md)；要点如下：

1. 把 `templates/multi-device-sync/` 整目录复制为你的**私有**仓库
   （不要 fork 到公开仓库），`chmod 600` 保存 `local/nodes.local.json`
   （从 `nodes.example.json` 复制后填真值，永不入库）。
2. 本地干跑校验（四端 0 errors / 0 warnings）：
   `python3 scripts/build_all.py --sing-box <sing-box 路径>`
   （默认自动找托管核心或 PATH 中的 sing-box）。
3. 在 GitHub 私有库配置 Secrets：`NODES_LOCAL_JSON`（本机 nodes.local.json 内容）；
   可选 `CF_ACCOUNT_ID` / `CF_API_TOKEN` / `CF_KV_NAMESPACE_ID`
   （配齐才往 Cloudflare KV 同步 `profile:ipad` / `profile:android` /
   `profile:windows`，未配则 CI 只校验不上传，优雅跳过）。
4. 桌面端生效：在本机跑模板的 `scripts/apply_macos.sh`
   （校验 → 备份 → 原子安装 root 0600 → 通知 Helper 重载），
   或在 SingBoxMenuBar「设置 → 订阅流量/配置同步」绑定该本地仓库后安全拉取。
5. 移动端：在 SFI（iPad）/ SFA（安卓）里把订阅地址指向你的 KV 分发入口，点一次「更新订阅」。

## 4. 闭环验收命令（装完必须跑，逐项汇报）

```bash
# ① Helper 与核心运行态
ls -l /var/run/com.harder.sing-box-helper.sock
sudo launchctl print system/com.harder.sing-box-daemon 2>/dev/null | head -n 20
ps aux | grep -i '[s]ing-box'                 # 恰好 1 个 TUN 核心进程
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:20124/dashboard/   # REST/页面侧存活（401 是正常鉴权表现）
# ② TUN 路由与 DNS
route -n get example.com | grep -E 'interface|gateway'
scutil --dns | grep -E 'resolver #1|nameserver\[0\]' | head
dig +short example.com && dig +short www.google.com   # 应能解析且走预期出口
curl -s https://www.gstatic.com/generate_204 -o /dev/null -w '%{http_code}\n'   # 期望 204
# ③ 无冲突复查（与第 1 步探测对比）
lsof -nP -iTCP:20124 -sTCP:LISTEN
pgrep -lf -i 'tailscale|lulu'                 # 两者开着时 sing-box 仍应正常解析（见故障表第 2/3 项）
```

验收标准：Helper socket 在、进程仅此一份核心、TUN 路由生效、DNS 解析无污染、
Tailscale/LuLu 在场时仍可正常上网。任一不过，先查第 5 节，再向用户汇报证据与建议，
不要擅自改系统配置「试试看」。

## 5. 常见故障自查表

| 症状 | 先查什么 | 处理 |
|---|---|---|
| 首次打开提示「已损坏 / 无法验证开发者」 | App 是否 ad-hoc 签名未公证 | `xattr -dr com.apple.quarantine /Applications/SingBoxMenuBar.app` 后重开；只对这一个 App 操作 |
| 域名全解析到 Tailscale 的 `100.x` 或解析变慢/污染 | `scutil --dns` 的 resolver #1 是否为 Tailscale | `Tailscale set --accept-dns=false` + 在 `/etc/resolver/ts.net` 单独给 `ts.net` 指定 `100.100.100.100`（需 sudo，先向用户确认） |
| 能 ping 通 IP 但域名全打不开（装了 LuLu） | LuLu 是否拦截了 sing-box 的 UDP DNS 委派 | 在 LuLu 勾选 **Allow DNS Traffic**，并放行 SingBoxMenuBar 与 sing-box 核心出站 |
| 开了 TUN 后路由器 DHCP 下发的私网 DNS 绕过、个别内网域名异常 | `scutil --dns` 里是否有私网 resolver 抢先 | 确认 TUN 模式下系统 DNS 已被 App 托管到 sing-box fakeip/上游；停用核心时应自动还原，异常时重启核心再查 |
| 域名型 DoH 上游导致核心启动失败/卡住 | 配置中 DoH 服务器是域名而非 IP 且无 bootstrap 时核心无法先解析域名 | 把 DoH 家庭上游改为 IP 形式（如 `223.5.5.5`），或加独立 bootstrap DNS 服务器后重跑 `sing-box check` |
| 面板提示「外部 sing-box 进程冲突」 | `ps aux \| grep sing-box` 看 PID 归属 | 先彻底退出 Clash/Mihomo/GUI.for.SingBox 等另一 TUN 客户端，再由本 App 启动（双 TUN 必冲突） |
| Dashboard 打不开 / 测试连接失败 | 20124 是否被占、Keychain 密钥是否与 `config.json` 的 secret 一致、地址是否只填回环 | 看 `lsof -iTCP:20124`；在 App 内重填密钥后点「测试连接」；切勿改监听为 `0.0.0.0` |

## 6. 给 Agent 的收尾要求

- 向用户汇报：探测结论、走了 Path A 还是 B、验收命令逐项结果、还剩什么需要用户本人点
  （如装机向导密码、Keychain 填密钥）。
- 汇报中不得复述任何密钥、UUID、节点服务器地址；只说「已配置」。
- 若中途因冲突停下，明确写清冲突对象与建议下一步，等用户确认后再继续。
