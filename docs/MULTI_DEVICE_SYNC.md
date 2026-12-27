# 多设备配置同步指南（基于脱敏模板建你的私有配置库）

本指南教你基于主仓库 [`templates/multi-device-sync/`](../templates/multi-device-sync/)
建立**你自己私有的** sing-box 配置仓库：本地编译四端配置（macOS / iPad / 安卓 / Windows），
用 `sing-box check` 把关，并可选地通过 GitHub Actions + Cloudflare KV
让 iPad/安卓一键更新订阅。模板已 100% 脱敏（无任何真实节点、域名与密钥），照做即可。

> 前提：本机已装 SingBoxMenuBar（单机模式见 [README](../README.md) 快速上手）
> 与一份 sing-box 1.14+ 核心。同步解决的是「规则改一处、多端一起生效」，
> 不是密钥分发 —— 节点凭据永远只待在你本机的 0600 文件里。

## 1. 建立你的私有仓库

```bash
# 把模板目录完整复制出来（不要直接改模板本身）
cp -R templates/multi-device-sync ~/sing-box-config
cd ~/sing-box-config
git init -b main
git add -A && git commit -m "init: multi-device sing-box config template"
gh repo create sing-box-config --private --source=. --push   # 或在网页上建私有库再 push
```

私有库的 `.gitignore` 已强忽略 `local/nodes.local.json`、`out/`、`*.bak`、`cache.db` 等，
先确认 `git status` 里没有任何 `local/` 下的真文件才提交。

## 2. 填入你的真实节点（只落本机，永不入库）

```bash
cp local/nodes.example.json local/nodes.local.json
chmod 600 local/nodes.local.json
```

编辑 `local/nodes.local.json`，替换全部占位：

- `YOUR_SERVER_DOMAIN_OR_IP`、`YOUR_UUID`、`YOUR_PUBLIC_KEY`、`YOUR_HY2_PASSWORD`、
  SNI 域名等换成你自己的 VLESS Reality / Hysteria2 节点信息；
- 若你增删了节点，同步修改 `rules/shared_rules.json` 里的 `node_order`
  （叶子节点编译顺序）与可选的 `provider_groups`（自动测速分组），tag 必须与
  `nodes.local.json` 中 `nodes[].tag` 一一对应；
- Tailscale 后缀：模板里是占位 `your-tailnet.ts.net`（位于
  `shared_rules.json` 的 `tailscale_suffixes`）。换成你自己的 tailnet 名，
  或留空则只用通用的 `ts.net` 后缀分流；个人主机名逐个加进 `tailscale_hostnames`（默认空）。

安全提醒：`nodes.local.json` 等同明文节点凭据，权限保持 0600（目录 0700），
不要发给任何人、不要贴进 Issue/日志。

## 3. 本地编译并逐端校验

```bash
python3 scripts/build_all.py
# 或指定核心与节点文件：
python3 scripts/build_all.py --nodes local/nodes.local.json \
  --sing-box "/Library/Application Support/sing-box-menubar/core/bin/sing-box"
```

输出在 `out/sing-box-{macos,ipad,android,windows}.json`（0600）。
要求四端全部 `[OK] ... 0 errors, 0 warnings`；builder 内置护栏会拒绝含
`auth_key` 的产物，iPad 还会强制 50MB 瘦身约束（空 `cache_file.path`、无 API 服务、
规则集必须二进制 `.srs`）。

macOS 端位直接生效（先备份、`sing-box check`、原子安装 root 0600、通知 Helper 重载）：

```bash
./scripts/apply_macos.sh   # 会读取本机 Keychain 的 API 密钥编译，密钥不落盘、不回显
```

## 4. 云端自动校验与 KV 分发（可选）

模板已带 `.github/workflows/sync-kv.yml`：push 的 `main` 或手动触发后，
CI 会下载指定版本 sing-box，编译 ipad/android/windows 三端并跑 `sing-box check`。

在你的私有库 **Settings → Secrets and variables → Actions** 配置：

| Secret | 必填 | 说明 |
|---|---|---|
| `NODES_LOCAL_JSON` | 是 | 本机 `local/nodes.local.json` 的全文（CI 编译用，绝不要改成明文提交） |
| `CF_ACCOUNT_ID` | 可选 | Cloudflare Account ID |
| `CF_API_TOKEN` | 可选 | 具备目标 KV Write 权限的 Token |
| `CF_KV_NAMESPACE_ID` | 可选 | 你的 KV Namespace ID |

配齐后三个 `CF_*`，CI 会把通过校验的产物原子同步到 KV 键
`profile:ipad` / `profile:android`（以及变量 `SYNC_WINDOWS_KV=true` 时的
`profile:windows`）；未配时只做校验、优雅跳过上传。注意产物里同样零密钥
（Tailscale `auth_key` 会被 builder 剥离），但仍建议 KV 只放你自己的命名空间。

## 5. 在 SingBoxMenuBar 里绑定本地仓库（多台 Mac 同步）

1. 在第二台 Mac 上同样 `git clone` 你的私有仓库并准备好本机 `local/nodes.local.json`
   （各 Mac 的 Keychain API 密钥互不相同，这是刻意的）。
2. 打开 SingBoxMenuBar「设置 → 订阅流量 / 配置同步」，填入本地仓库路径
   （例如 `~/sing-box-config`，留空则功能关闭、默认空配置不报错）。
3. 点「检查状态」看分支与远端差异；「安全拉取」只做 `git pull --ff-only`；
   「校验并推送」会先跑 `sing-box check`，通过后才 `git push`。

## 6. 移动端一键更新

在 iPad 的 SFI / 安卓的 SFA 里，把订阅更新指向你 KV 分发后的入口
（Worker/订阅地址由你按所用分发方式配置），点一次「更新订阅」即可拿到云端刚编译通过的配置。
若没有配 KV，也可以把 `out/` 里对应端的 JSON 通过你自己的方式分发导入。

## 7. 日常改规则的流程

1. 改 `rules/shared_rules.json`（唯一真源）→ 本地 `python3 scripts/build_all.py` 全端校验。
2. macOS 先跑 `./scripts/apply_macos.sh` 本机生效验证。
3. `git commit && git push`，其余 Mac 用「安全拉取」，移动端等云端 Action 或手动更新订阅。
