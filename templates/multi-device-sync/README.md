# sing-box 多端配置同步模板（脱敏版）

单源规则 `rules/shared_rules.json` + 平台覆写层 `overlays/*.json` + 本机私有节点
`local/nodes.local.json`（gitignore、0600）→ 编译出 macos / ipad / android / windows
四端配置，并自动跑 `sing-box check`（0 errors / 0 warnings 才算通过）。

## 快速开始

```bash
cp local/nodes.example.json local/nodes.local.json
chmod 600 local/nodes.local.json
# 编辑 nodes.local.json：替换所有 YOUR_* 占位值为你自己的节点信息（服务器/UUID/公钥/HY2 密码），
# 并在 rules/shared_rules.json 里对齐 node_order / provider_groups 的 tag，或增删节点。
python3 scripts/build_all.py            # 自动找 /Library/.../sing-box 或 PATH 中的 sing-box 并校验
ls -l out/                               # sing-box-{macos,ipad,android,windows}.json（0600）
```

## 目录

| 路径 | 说明 |
|---|---|
| `rules/shared_rules.json` | 唯一规则真源（也可先看 `shared_rules.example.json`，两者同构） |
| `overlays/{macos,ipad,android,windows}.json` | 平台差异：macOS `system` 栈 + MTU 9000 + `127.0.0.1:20124` 原生 API；iPad 50MB 瘦身（空 `cache_file.path`、无 API）；Android / Windows |
| `local/nodes.example.json` | 占位节点示例，复制为 `nodes.local.json` 后填真值 |
| `scripts/build_all.py` | 合成 + 校验；`--nodes` / `--out-dir` / `--sing-box` / `--no-check` |
| `scripts/apply_macos.sh` | macOS 安全生效：读本机 Keychain 密钥编译 → 备份 → 原子安装（root 0600）→ 通知 Helper 重载 |
| `.github/workflows/sync-kv.yml` | push `main` 后云端编译校验；配齐 Cloudflare Secrets 时同步 `profile:*` 到 KV，未配则优雅跳过上传 |

## 安全红线

- `local/nodes.local.json`、生成的 `out/`、备份 `*.bak` 永不入库（见 `.gitignore`）。
- 仓库内零密钥：节点 UUID/密码/公钥只存在于本机 0600 文件或 GitHub Secret `NODES_LOCAL_JSON`。
- Tailscale 后缀在模板里是占位 `your-tailnet.ts.net`，请改成你自己的 tailnet 名或留空数组。

更完整的建仓与云同步步骤见主仓库 `docs/MULTI_DEVICE_SYNC.md`。
