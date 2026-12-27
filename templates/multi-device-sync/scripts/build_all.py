#!/usr/bin/env python3
"""
Template: compile single-source shared rules + platform overlays + local/secret node definitions
into validated sing-box 1.14 configs for: macos, ipad, android, windows.

Security & Quality Gates:
- Zero secrets stored in Git: nodes come from gitignored `local/nodes.local.json`
  (or `--nodes` / env `NODES_LOCAL_JSON` in CI).
- Recursive `auth_key` zero-leak assertion on every compiled artifact.
- iPad 50MB Memory Guardrail assertion (binary .srs only, no API service, no process_name, empty cache_file.path).
- Strict `sing-box check` (0 errors, 0 deprecation warnings).
"""

from __future__ import annotations

import argparse
import copy
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RULES_PATH = ROOT / "rules" / "shared_rules.json"
OVERLAYS_DIR = ROOT / "overlays"
DEFAULT_NODES_PATH = ROOT / "local" / "nodes.local.json"
DEFAULT_OUT_DIR = ROOT / "out"
DEFAULT_MACOS_CORE_BIN = Path("/Library/Application Support/sing-box-menubar/core/bin/sing-box")


def has_key_recursive(obj: object, target_key: str) -> bool:
    if isinstance(obj, dict):
        if target_key in obj:
            return True
        return any(has_key_recursive(v, target_key) for v in obj.values())
    if isinstance(obj, list):
        return any(has_key_recursive(v, target_key) for v in obj)
    return False


def build_dns_servers(base_servers: list[dict], include_ts: bool) -> list[dict]:
    servers = []
    seen = set()
    for s in base_servers:
        tag = s.get("tag")
        if tag == "bootstrap":
            continue
        if not include_ts and (tag == "ts-dns" or s.get("type") == "tailscale"):
            continue
        servers.append(copy.deepcopy(s))
        seen.add(tag)

    if "ali" not in seen:
        servers.append({"tag": "ali", "type": "https", "server": "223.5.5.5"})
    if "google" not in seen:
        servers.append({"tag": "google", "type": "https", "server": "8.8.8.8", "detour": "🚀 节点选择"})
    if "fakeip" not in seen:
        servers.append({"tag": "fakeip", "type": "fakeip", "inet4_range": "198.18.0.0/15", "inet6_range": "fc00::/18"})
    if include_ts and "ts-dns" not in seen:
        # Mobile Tailscale endpoint (ts-ep) provides MagicDNS; builder only
        # emits it when local/nodes.local.json contains a tailscale endpoint.
        servers.append({"tag": "ts-dns", "type": "tailscale", "endpoint": "ts-ep", "accept_default_resolvers": False, "accept_search_domain": True})
        seen.add("ts-dns")
    if not include_ts and "ts-dns" not in seen:
        # Desktop platforms use the separate Tailscale app's local MagicDNS (never expose an auth key).
        servers.append({"tag": "ts-dns", "type": "udp", "server": "100.100.100.100"})
    return servers


def build_dns_rules(shared: dict, overlay: dict) -> list[dict]:
    include_ts = bool(overlay.get("include_tailscale_endpoint"))
    include_play = bool(overlay.get("include_play_domains"))
    rules: list[dict] = [
        {"query_type": ["HTTPS", "SVCB"], "action": "predefined", "rcode": "NOERROR"},
        {"domain_keyword": ["_dns-sd._udp"], "action": "predefined", "rcode": "NXDOMAIN"},
    ]
    if include_ts:
        rules.extend(
            [
                {"preferred_by": "ts-dns", "action": "route", "server": "ts-dns"},
                {"domain_suffix": shared.get("tailscale_suffixes", ["ts.net"]), "server": "ts-dns"},
                *([{"domain": shared["tailscale_hostnames"], "server": "ts-dns"}] if shared.get("tailscale_hostnames") else []),
            ]
        )
    else:
        rules.extend(
            [
                {"domain_suffix": shared.get("tailscale_suffixes", ["ts.net"]), "server": "ts-dns"},
                *([{"domain": shared["tailscale_hostnames"], "server": "ts-dns"}] if shared.get("tailscale_hostnames") else []),
            ]
        )

    rules.extend(
        [
            {"clash_mode": "direct", "server": "ali"},
            {"clash_mode": "global", "server": "fakeip"},
            {"domain_suffix": shared["direct_domains"], "server": "ali"},
            {"domain_keyword": ["stun"], "server": "ali"},
            {"domain_suffix": shared["custom_proxy_domains"], "server": "google"},
            {"domain_suffix": shared["microsoft_proxy_domains"], "server": "google"},
        ]
    )
    if include_play:
        rules.append({"domain_suffix": shared["android_play_domains"], "server": "google"})

    rules.extend(
        [
            {"query_type": ["A", "AAAA"], "domain_suffix": shared["ai_domains"], "server": "fakeip", "rewrite_ttl": 1},
            {"rule_set": ["GeoSite-Private", "GeoSite-CN"], "server": "ali"},
            {"rule_set": ["GeoSite-Apple-CN", "GeoSite-Google-CN"], "server": "ali"},
            {
                "action": "evaluate",
                "type": "logical",
                "mode": "and",
                "rules": [
                    {"query_type": ["A", "AAAA"]},
                    {"rule_set": "GeoLocation-!CN", "invert": True},
                ],
                "timeout": "2s",
                "server": "google",
                "client_subnet": "223.5.5.0/24",
            },
            {
                "action": "route",
                "match_response": True,
                "rule_set": "GeoIP-CN",
                "server": "ali",
            },
            {"query_type": ["A", "AAAA"], "server": "fakeip", "rewrite_ttl": 1},
        ]
    )
    return rules


def build_route_rules(shared: dict, overlay: dict) -> list[dict]:
    include_ts = bool(overlay.get("include_tailscale_endpoint"))
    include_play = bool(overlay.get("include_play_domains"))
    include_ads = bool(overlay.get("include_ads_ruleset"))

    rules: list[dict] = [
        {"action": "sniff"},
        {"protocol": "dns", "action": "hijack-dns"},
    ]
    if include_ts:
        rules.extend(
            [
                {"ip_cidr": ["100.64.0.0/10", "fd7a:115c:a1e0::/48"], "outbound": "ts-ep"},
                {"domain_suffix": shared.get("tailscale_suffixes", ["ts.net"]), "outbound": "ts-ep"},
                *([{"domain": shared["tailscale_hostnames"], "outbound": "ts-ep"}] if shared.get("tailscale_hostnames") else []),
            ]
        )
    else:
        # Desktop Tailscale app owns 100.64.0.0/10; keep tailnet traffic out of the TUN proxy.
        rules.extend(
            [
                {"ip_cidr": ["100.64.0.0/10", "fd7a:115c:a1e0::/48"], "outbound": "🎯 全球直连"},
                {"domain_suffix": shared.get("tailscale_suffixes", ["ts.net"]), "outbound": "🎯 全球直连"},
                *([{"domain": shared["tailscale_hostnames"], "outbound": "🎯 全球直连"}] if shared.get("tailscale_hostnames") else []),
            ]
        )

    rules.extend(
        [
            {"clash_mode": "direct", "outbound": "🎯 全球直连"},
            {"clash_mode": "global", "outbound": "🚀 节点选择"},
            *([{"ip_cidr": shared["private_ip_cidr"], "outbound": "🚀 节点选择"}] if shared.get("private_ip_cidr") else []),
            {"ip_is_private": True, "outbound": "🎯 全球直连"},
            {"domain_suffix": shared["direct_domains"], "outbound": "🎯 全球直连"},
            {"network": "icmp", "outbound": "🎯 全球直连"},
            {"domain_suffix": shared["custom_proxy_domains"], "outbound": "🚀 节点选择"},
            {"domain_suffix": shared["microsoft_proxy_domains"], "outbound": "🚀 节点选择"},
            {"ip_cidr": shared["custom_proxy_ip_cidr"], "outbound": "🚀 节点选择"},
            {"protocol": ["stun", "ntp"], "outbound": "🎯 全球直连"},
        ]
    )

    if include_play:
        rules.extend(
            [
                {"protocol": "quic", "package_name": ["com.android.vending"], "action": "reject"},
                {"protocol": "quic", "domain_suffix": shared["android_play_domains"], "action": "reject"},
                {"package_name": ["com.android.vending"], "outbound": "🚀 节点选择"},
                {"domain_suffix": shared["android_play_domains"], "outbound": "🚀 节点选择"},
                {"network": "tcp", "port": [5228, 5229, 5230], "outbound": "🚀 节点选择"},
            ]
        )

    if include_ads:
        rules.append({"rule_set": ["Category-Ads"], "action": "reject"})

    rules.extend(
        [
            {"rule_set": ["GeoSite-Private", "GeoSite-CN"], "outbound": "🎯 全球直连"},
            {"rule_set": ["GeoSite-Apple-CN", "GeoSite-Google-CN"], "outbound": "🎯 全球直连"},
            {"ip_cidr": shared["telegram_ip_cidr"], "outbound": "🚀 节点选择"},
            {"rule_set": ["GeoSite-OpenAI"], "outbound": "💬 OpenAI / ChatGPT"},
            {
                "rule_set": ["GeoSite-Google-Gemini", "GeoSite-Anthropic", "GeoSite-AI-!CN"],
                "outbound": "🤖 AI 专用",
            },
            {"domain_suffix": shared["ai_domains"], "outbound": "🤖 AI 专用"},
            {"rule_set": ["GeoLocation-!CN"], "outbound": "🚀 节点选择"},
            {"rule_set": ["GeoIP-CN"], "outbound": "🎯 全球直连"},
        ]
    )
    return rules


def build_outbounds(shared: dict, nodes: list[dict]) -> list[dict]:
    """Generic selector/urltest outbounds driven entirely by shared_rules.json.

    shared["node_order"] lists leaf proxy tags (present in local/nodes.local.json).
    shared["provider_groups"] (optional) groups leaves into urltest auto groups:
        [{"tag": "US-West-Auto", "nodes": ["US-West-01-Reality", "..."]}]
    With no provider_groups, the first leaf is the default.
    """
    by_tag = {n.get("tag"): n for n in nodes}
    groups = []
    for g in shared.get("provider_groups", []):
        members = [m for m in g.get("nodes", []) if m in by_tag]
        if not members:
            continue
        groups.append({
            "type": "urltest", "tag": g["tag"], "outbounds": members,
            "url": "https://www.gstatic.com/generate_204",
            "interval": "5m", "tolerance": 100, "idle_timeout": "15m",
            "interrupt_exist_connections": False,
        })
    group_tags = [g["tag"] for g in groups]
    leaf_tags = [n["tag"] for n in nodes]
    auto_tags = group_tags + leaf_tags
    first_auto = auto_tags[0] if auto_tags else "direct"
    primary_default = group_tags[0] if group_tags else first_auto
    def selector(tag, default, members):
        return {"type": "selector", "tag": tag, "default": default,
                "interrupt_exist_connections": True, "outbounds": members}
    out = [
        selector("🚀 节点选择", primary_default, auto_tags),
        selector("🤖 AI 专用", primary_default, auto_tags + ["🚀 节点选择"]),
        selector("💬 OpenAI / ChatGPT", primary_default, auto_tags + ["🤖 AI 专用", "🚀 节点选择"]),
        selector("🌐 其他", "🚀 节点选择", ["🚀 节点选择", "🎯 全球直连"] + auto_tags),
    ]
    out.extend(groups)
    out.append(selector("🎯 全球直连", "direct", ["direct"]))
    return out


def build_target_config(shared: dict, overlay: dict, local_data: dict, api_secret: str | None) -> dict:
    target = overlay["target"]
    include_ts = bool(overlay.get("include_tailscale_endpoint"))
    include_ads = bool(overlay.get("include_ads_ruleset"))

    by_tag = {ob.get("tag"): ob for ob in local_data.get("nodes", []) if isinstance(ob, dict)}
    nodes = []
    hy2_bw = shared.get("hy2_bandwidth", {})
    for tag in shared["node_order"]:
        if tag not in by_tag:
            raise RuntimeError(f"Missing required proxy node in local nodes file: {tag}")
        node = copy.deepcopy(by_tag[tag])
        node["domain_resolver"] = "ali"
        if node.get("type") == "hysteria2" and tag in hy2_bw:
            up_mbps, down_mbps = hy2_bw[tag]
            node["up_mbps"] = up_mbps
            node["down_mbps"] = down_mbps
        nodes.append(node)

    # Inbounds
    mixed_port = int(overlay.get("mixed_listen_port", 20122))
    tun_spec = overlay["tun"]
    tun_in: dict = {
        "type": "tun",
        "tag": "tun-in",
        "address": tun_spec["address"],
        "mtu": tun_spec["mtu"],
        "auto_route": tun_spec.get("auto_route", True),
        "strict_route": tun_spec.get("strict_route", True),
    }
    if tun_spec.get("stack"):
        tun_in["stack"] = tun_spec["stack"]
    if tun_spec.get("endpoint_independent_nat"):
        tun_in["endpoint_independent_nat"] = True
    if tun_spec.get("route_exclude_address"):
        tun_in["route_exclude_address"] = tun_spec["route_exclude_address"]
    if tun_spec.get("exclude_package"):
        tun_in["exclude_package"] = tun_spec["exclude_package"]
    if tun_spec.get("platform_http_proxy"):
        tun_in["platform"] = {
            "http_proxy": {
                "enabled": True,
                "server": "127.0.0.1",
                "server_port": mixed_port,
            }
        }

    inbounds = [
        {"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": mixed_port},
        tun_in,
    ]

    # Cache file
    cache_file: dict = {"enabled": True, "store_fakeip": True, "store_dns": True}
    if overlay.get("cache_file_path"):
        cache_file["path"] = overlay["cache_file_path"]

    # Rule sets
    base_url = shared["ruleset_base"]
    interval = shared["ruleset_update_interval"]
    rs_specs = list(shared["base_rule_sets"])
    if include_ads:
        rs_specs.insert(0, shared["ads_rule_set"])
    rule_sets = [
        {
            "tag": rs["tag"],
            "type": "remote",
            "format": "binary",
            "url": f"{base_url}{rs['path']}",
            "http_client": "rs-primary",
            "update_interval": interval,
        }
        for rs in rs_specs
    ]

    cfg: dict = {
        "log": {"level": "info", "timestamp": True},
        "dns": {
            "servers": build_dns_servers(local_data.get("dns_servers", []), include_ts=include_ts),
            "rules": build_dns_rules(shared, overlay),
            "final": "google",
            "strategy": "ipv4_only",
            "cache_capacity": int(overlay.get("dns_cache_capacity", 2048)),
            "optimistic": {"enabled": True},
            "reverse_mapping": True,
        },
        "inbounds": inbounds,
        "outbounds": [
            *build_outbounds(shared, nodes),
            *nodes,
            {"type": "direct", "tag": "direct", "domain_resolver": "ali"},
        ],
        "http_clients": [
            {"tag": "🚀 节点选择", "detour": "🚀 节点选择"},
            {"tag": "rs-primary", "detour": (shared.get("provider_groups") or [{}])[0].get("tag") or (shared["node_order"][0] if shared.get("node_order") else "direct")},
        ],
        "route": {
            "rule_set": rule_sets,
            "rules": build_route_rules(shared, overlay),
            "final": "🌐 其他",
            "auto_detect_interface": True,
            "default_domain_resolver": {"server": "ali"},
            "default_http_client": "🚀 节点选择",
            **({"find_process": True} if overlay.get("find_process") else {}),
        },
        "experimental": {
            "cache_file": cache_file,
        },
    }

    # Endpoints (Tailscale on mobile only)
    if include_ts and local_data.get("endpoints"):
        ep = copy.deepcopy(local_data["endpoints"][0])
        if ep.get("type") == "tailscale":
            ep.pop("auth_key", None)
            ep.pop("system_interface", None)
            ep["hostname"] = f"singbox-{target}"
            ep["state_directory"] = "tailscale"
            ep["ephemeral"] = False
            ep["listen_port"] = 41641
            ep["domain_resolver"] = {"server": "ali", "strategy": "prefer_ipv6"}
            cfg["endpoints"] = [ep]

    # Official sing-box 1.14 native API + Dashboard (desktop only, strictly loopback)
    api_cfg = overlay.get("official_api") or {}
    if api_cfg.get("enabled"):
        listen = api_cfg.get("listen", "127.0.0.1")
        if listen not in ("127.0.0.1", "localhost", "::1"):
            raise RuntimeError(f"Refusing non-loopback official API listen address: {listen}")
        service_entry: dict = {
            "type": "api",
            "tag": "official-api",
            "listen": listen,
            "listen_port": int(api_cfg.get("listen_port", 20124)),
            "dashboard": {
                "enabled": True,
                "update_interval": api_cfg.get("dashboard_update_interval", "1d"),
            },
        }
        if api_secret:
            service_entry["secret"] = api_secret
        cfg["services"] = [service_entry]

    return cfg


def enforce_guardrails(target: str, cfg: dict) -> None:
    if has_key_recursive(cfg, "auth_key"):
        raise RuntimeError(f"[{target}] Refusing build: contains sensitive 'auth_key'")
    if target == "ipad":
        if cfg.get("services"):
            raise RuntimeError("[ipad] iPad config must not include services.api")
        if (cfg.get("experimental", {}).get("cache_file") or {}).get("path"):
            raise RuntimeError("[ipad] iPad cache_file.path must be omitted for iOS sandbox")
        for rs in cfg.get("route", {}).get("rule_set", []):
            if rs.get("format") != "binary":
                raise RuntimeError(f"[ipad] Rule-set {rs.get('tag')} must use binary .srs format")
        if has_key_recursive(cfg, "process_name") or has_key_recursive(cfg, "process_path"):
            raise RuntimeError("[ipad] iPad config must not include process_name/process_path")


def find_sing_box(explicit: str | None) -> Path | None:
    if explicit:
        p = Path(explicit).expanduser()
        return p if p.exists() else None
    if DEFAULT_MACOS_CORE_BIN.exists():
        return DEFAULT_MACOS_CORE_BIN
    found = shutil.which("sing-box")
    return Path(found) if found else None


def atomic_write_0600(path: Path, cfg: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        os.chmod(tmp_name, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp_name, path)
        os.chmod(path, 0o600)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description="Build & check multi-platform sing-box configs")
    parser.add_argument("--targets", nargs="+", default=["macos", "ipad", "android", "windows"])
    parser.add_argument("--nodes", default=str(DEFAULT_NODES_PATH), help="Path to local/nodes.local.json")
    parser.add_argument("--out-dir", default=str(DEFAULT_OUT_DIR), help="Output directory (gitignored)")
    parser.add_argument("--sing-box", default=None, help="Path to sing-box binary for `check`")
    parser.add_argument("--api-secret-env", default=None, help="Env var name holding desktop API secret (never pass secret on argv)")
    parser.add_argument("--no-check", action="store_true", help="Skip sing-box check")
    args = parser.parse_args()

    shared = json.loads(RULES_PATH.read_text(encoding="utf-8"))

    env_nodes = os.environ.get("NODES_LOCAL_JSON")
    if env_nodes:
        local_data = json.loads(env_nodes)
    else:
        nodes_path = Path(args.nodes).expanduser()
        if not nodes_path.exists():
            print(f"ERROR: nodes file not found: {nodes_path}. Run scripts/extract_local_nodes.py first.", file=sys.stderr)
            return 1
        local_data = json.loads(nodes_path.read_text(encoding="utf-8"))

    api_secret = os.environ.get(args.api_secret_env) if args.api_secret_env else None
    sing_box_bin = None if args.no_check else find_sing_box(args.sing_box)
    if not args.no_check and not sing_box_bin:
        print("ERROR: sing-box binary not found for validation (pass --sing-box or --no-check)", file=sys.stderr)
        return 1

    out_dir = Path(args.out_dir).expanduser()
    for target in args.targets:
        overlay_path = OVERLAYS_DIR / f"{target}.json"
        if not overlay_path.exists():
            print(f"ERROR: unknown target overlay: {overlay_path}", file=sys.stderr)
            return 1
        overlay = json.loads(overlay_path.read_text(encoding="utf-8"))
        cfg = build_target_config(shared, overlay, local_data, api_secret=api_secret)
        enforce_guardrails(target, cfg)

        out_path = out_dir / f"sing-box-{target}.json"
        atomic_write_0600(out_path, cfg)

        if sing_box_bin:
            res = subprocess.run([str(sing_box_bin), "check", "-c", str(out_path)], capture_output=True, text=True)
            out_txt = (res.stdout + "\n" + res.stderr).strip()
            if res.returncode != 0 or out_txt:
                print(f"ERROR: sing-box check failed/warned for {target}:\n{out_txt}", file=sys.stderr)
                return 1
            print(f"[OK] {target:8s} -> {out_path.name} ({out_path.stat().st_size} bytes, 0 errors, 0 warnings)")
        else:
            print(f"[WROTE] {target:8s} -> {out_path.name}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
