#!/usr/bin/env bash
# RakSmart 女友 REALITY 补链脚本 v6（2026-12-02）
# 背景：gf.sh(v4) 只给她的 REALITY 加了用户和拦截规则，出口仍是直出
# （VPS 机房 IP），且没有过滤 DNS。本脚本补上：
#   1. Xray 新增 socks 出口 chain-out（读 /root/iproyal.env，与 sing-box 同一出口）
#   2. 路由：user=gf 的 53 端口流量 -> dns-adguard(94.140.14.14 过滤 DNS)
#   3. 路由：user=gf 的其余流量 -> chain-out（住宅 IP 出口）
#   规则插在她已有的三条 block 规则之后，只匹配 user=gf，
#   机主(me)的规则和线路、sing-box 一律不动。她客户端零改动。
# 幂等；改前备份；xray -test 不过或重启后非 active 自动回滚。
set -euo pipefail
XRAY_CONFIG=/usr/local/etc/xray/config.json
ENV_FILE=/root/iproyal.env
TS=$(date +%Y%m%d%H%M%S)
die(){ echo "ERROR: $*" >&2; exit 1; }
[ -f "$XRAY_CONFIG" ] || die "找不到 $XRAY_CONFIG"
[ -f "$ENV_FILE" ] || die "找不到 $ENV_FILE"
set -a; . "$ENV_FILE"; set +a
: "${SOCKS_HOST:?SOCKS_HOST 缺失}" "${SOCKS_PORT:?SOCKS_PORT 缺失}" "${SOCKS_USER:?SOCKS_USER 缺失}" "${SOCKS_PASS:?SOCKS_PASS 缺失}"
export SOCKS_HOST SOCKS_PORT SOCKS_USER SOCKS_PASS
cp -a "$XRAY_CONFIG" "${XRAY_CONFIG}.bak.gfchain.${TS}"
python3 - <<'PYEOF' || { cp -a "$(ls -t /usr/local/etc/xray/config.json.bak.gfchain.* | head -1)" "$XRAY_CONFIG"; die "python 改写失败，已回滚，服务未动。"; }
import json, os
path = "/usr/local/etc/xray/config.json"
cfg = json.load(open(path))

# 前置校验：她的 client（email=gf）必须存在
found = False
for ib in cfg.get("inbounds", []):
    if ib.get("tag") == "reality-in":
        found = any(c.get("email") == "gf" for c in ib.get("settings", {}).get("clients", []))
if not found:
    raise SystemExit("找不到 email=gf 的 client，先跑 gf.sh")

# 出口：chain-out(socks) + dns-adguard(dns)
obs = cfg.setdefault("outbounds", [])
tags = [o.get("tag") for o in obs]
if "chain-out" not in tags:
    obs.append({
        "tag": "chain-out", "protocol": "socks",
        "settings": {"servers": [{
            "address": os.environ["SOCKS_HOST"],
            "port": int(os.environ["SOCKS_PORT"]),
            "users": [{"user": os.environ["SOCKS_USER"], "pass": os.environ["SOCKS_PASS"]}],
        }]},
    })
if "dns-adguard" not in tags:
    obs.append({
        "tag": "dns-adguard", "protocol": "dns",
        "settings": {"address": "94.140.14.14", "port": 53},
    })

# 路由：先删旧的 gf 链式规则（幂等），再插到她最后一条 block 规则之后
rules = cfg.setdefault("routing", {}).setdefault("rules", [])
rules = [r for r in rules
         if not (r.get("user") == ["gf"] and r.get("outboundTag") in ("chain-out", "dns-adguard"))]
dns_rule = {"type": "field", "user": ["gf"], "port": "53", "outboundTag": "dns-adguard"}
chain_rule = {"type": "field", "user": ["gf"], "outboundTag": "chain-out"}
idx = 0
for i, r in enumerate(rules):
    if r.get("user") == ["gf"]:
        idx = i + 1
rules[idx:idx] = [dns_rule, chain_rule]
cfg["routing"]["rules"] = rules
json.dump(cfg, open(path, "w"), indent=2, ensure_ascii=False)
print("xray config updated: gf REALITY -> chain-out + AdGuard DNS")
PYEOF
if ! xray run -test -config "$XRAY_CONFIG" >/dev/null 2>&1; then
  cp -a "${XRAY_CONFIG}.bak.gfchain.${TS}" "$XRAY_CONFIG"
  die "Xray 配置校验失败，已回滚，服务未动。"
fi
systemctl restart xray || { cp -a "${XRAY_CONFIG}.bak.gfchain.${TS}" "$XRAY_CONFIG"; systemctl restart xray; die "Xray 重启失败，已回滚。"; }
sleep 1
[ "$(systemctl is-active xray)" = "active" ] || { cp -a "${XRAY_CONFIG}.bak.gfchain.${TS}" "$XRAY_CONFIG"; systemctl restart xray; die "Xray 重启后不是 active，已回滚。"; }
echo "DONE v6: 她 REALITY 已改链式出口 + 过滤DNS；她客户端不用动，继续连 GF-REALITY 即可"
