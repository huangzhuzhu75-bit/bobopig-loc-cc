#!/usr/bin/env bash
# ============================================================================
# direct-domains.sh (v7) — 把 soundgasm.net / hotaudio.net 改走 VPS 直出
#
# 背景：这两个站在连接层把住宅出口 43.246.197.72 拒了（TLS 握手被断开，
#   浏览器报 ERR_CONNECTION_CLOSED / “不支持安全连接”）。网站本身正常，
#   拦截规则里也没有它们。改法：只让这两个域名从 VPS 自己的 IP
#   (107.149.105.103) 直出，不走住宅链，其余流量（包括 Claude）完全不动。
#
# 改动范围：
#   - Xray (/usr/local/etc/xray/config.json)：routing.rules 最前面加一条
#     domain 规则 -> outbound "direct"。REALITY 入口（本人 + 女友）都生效。
#   - sing-box (/etc/sing-box/config.json)：route.rules 最前面加一条
#     domain_suffix 规则 -> outbound "direct"。HY2-Chain 入口都生效。
#
# 安全：改前备份两个配置；改后用 xray run -test / sing-box check 校验，
#   校验或重启失败自动恢复备份并重启，脚本以非 0 退出。
# 幂等：重复运行只保留一份规则。
# 注意：以后重跑 chain.sh（Xray 配置会被重写）或 gf.sh（sing-box 规则会被
#   重建）之后，需要再跑一次本脚本。
# ============================================================================
set -u

XRAY_CONFIG="/usr/local/etc/xray/config.json"
SB_CONFIG="/etc/sing-box/config.json"
TS="$(date +%Y%m%d-%H%M%S)"

log() { echo "[direct-domains] $*"; }
die() { echo "[direct-domains] 错误：$*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "请用 root 运行。"
[ -f "$XRAY_CONFIG" ] || die "找不到 $XRAY_CONFIG"
[ -f "$SB_CONFIG" ] || die "找不到 $SB_CONFIG"
command -v python3 >/dev/null || die "没有 python3。"

cp -a "$XRAY_CONFIG" "${XRAY_CONFIG}.bak-direct-${TS}" || die "备份 Xray 配置失败。"
cp -a "$SB_CONFIG" "${SB_CONFIG}.bak-direct-${TS}" || die "备份 sing-box 配置失败。"
log "已备份：${XRAY_CONFIG}.bak-direct-${TS} / ${SB_CONFIG}.bak-direct-${TS}"

rollback() {
  log "出错，正在回滚……"
  cp -a "${XRAY_CONFIG}.bak-direct-${TS}" "$XRAY_CONFIG"
  cp -a "${SB_CONFIG}.bak-direct-${TS}" "$SB_CONFIG"
  systemctl restart xray 2>/dev/null
  systemctl restart sing-box 2>/dev/null
  die "已回滚到改动前的配置，服务已按旧配置重启。"
}

python3 - "$XRAY_CONFIG" "$SB_CONFIG" <<'PYEOF' || rollback
import json, sys

xray_path, sb_path = sys.argv[1], sys.argv[2]
DOMAINS = ["soundgasm.net", "hotaudio.net"]

# ---- Xray ----
with open(xray_path) as f:
    cfg = json.load(f)
rules = cfg.setdefault("routing", {}).setdefault("rules", [])
rules = [r for r in rules
         if not (isinstance(r.get("domain"), list)
                 and any("soundgasm.net" in d for d in r["domain"]))]
rules.insert(0, {
    "type": "field",
    "domain": ["domain:" + d for d in DOMAINS],
    "outboundTag": "direct",
})
cfg["routing"]["rules"] = rules
with open(xray_path, "w") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
print("[direct-domains] Xray 规则已写入（REALITY 入口 -> direct）")

# ---- sing-box ----
with open(sb_path) as f:
    cfg = json.load(f)
route = cfg.setdefault("route", {})
rules = route.setdefault("rules", [])
rules = [r for r in rules
         if not (isinstance(r.get("domain_suffix"), list)
                 and "soundgasm.net" in r["domain_suffix"])]
rules.insert(0, {"domain_suffix": DOMAINS, "outbound": "direct"})
route["rules"] = rules
cfg["route"] = route
with open(sb_path, "w") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
print("[direct-domains] sing-box 规则已写入（HY2 入口 -> direct）")
PYEOF

xray run -test -config "$XRAY_CONFIG" >/dev/null 2>&1 || rollback
log "Xray 配置校验通过。"
sing-box check -c "$SB_CONFIG" >/dev/null 2>&1 || rollback
log "sing-box 配置校验通过。"

systemctl restart xray || rollback
systemctl restart sing-box || rollback
sleep 1
[ "$(systemctl is-active xray)" = "active" ] || rollback
[ "$(systemctl is-active sing-box)" = "active" ] || rollback

echo "======================================================================"
echo " 完成：soundgasm.net / hotaudio.net 已改走 VPS 直出 (107.149.105.103)"
echo " Xray 与 sing-box 均已重启且状态 active。"
echo " 其他所有流量不变，仍走住宅出口 43.246.197.72。"
echo ""
echo " 验证：连上节点（任意一条线）打开这两个站，能开即生效。"
echo " 若还是打不开，说明这两个站连 VPS 的机房 IP 也拒，那就只能："
echo " hotaudio 关节点直连试；soundgasm 暂时没办法（不值得为它换住宅出口）。"
echo "======================================================================"
