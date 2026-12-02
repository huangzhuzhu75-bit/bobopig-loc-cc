#!/usr/bin/env bash
# =============================================================================
# RakSmart 恶意域名规则集补丁 v5（Ubuntu 24.04 / root 运行）
#
# 背景：gf.sh 里 SagerNet 的 geosite-malware/phishing.srs 地址 404（官方没
# 发布这两个分类），所以恶意/钓鱼域名集当时没装上，其余拦截都已生效。
#
# 本补丁改用 URLhaus 恶意域名名单（abuse.ch 维护、malware-filter 项目
# 每 12 小时镜像更新的纯域名版；官方 hostfile 地址已下线 410）：在服务
# 器本地把名单编成 sing-box 规则集
# badlist.srs，给 hy2-gf（女友）和 hy2-in（机主）两条链式线都加上拦截。
# 她的 DNS 本来就走 AdGuard 过滤解析，钓鱼域名在解析层另有覆盖。
#
# 安全设计：改配置前备份；sing-box 校验不过自动回滚；名单下载失败就停，
# 不动现有配置。可重复运行（规则不叠加，名单每次重新拉最新）。
# =============================================================================

set -u

SB_CONFIG="/etc/sing-box/config.json"
SB_RULES_DIR="/etc/sing-box/rules"
LIST_URL="https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-domains.txt"
TS="$(date +%Y%m%d%H%M%S)"

log() { echo -e "\n\033[1;36m==> $*\033[0m"; }
ok() { echo -e "\033[1;32m[OK]\033[0m $*"; }
die() { echo -e "\033[1;31m[错误]\033[0m $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "请用 root 运行本脚本。"
[ -f "$SB_CONFIG" ] || die "找不到 $SB_CONFIG。"
command -v sing-box >/dev/null 2>&1 || die "没有 sing-box。"
command -v python3 >/dev/null 2>&1 || die "没有 python3。"

# ---------- 1. 拉名单并编译规则集 ----------
log "1/3 下载 URLhaus 恶意域名名单并编译"
mkdir -p "$SB_RULES_DIR"
TMPD=$(mktemp -d)
curl -fsSL --max-time 60 -o "$TMPD/hostfile.txt" "$LIST_URL" \
  || die "名单下载失败，未做任何改动。"
python3 - "$TMPD" <<'PYEOF' || die "名单解析失败，未做任何改动。"
import json, re, sys

tmpd = sys.argv[1]
domains = set()
with open(tmpd + "/hostfile.txt", encoding="utf-8", errors="ignore") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) >= 2 and parts[0] in ("127.0.0.1", "0.0.0.0"):
            d = parts[1]
        elif len(parts) == 1:
            d = parts[0]
        else:
            continue
        d = d.strip().lower().rstrip(".")
        if d and d not in ("localhost",) and "." in d and re.match(r"^[a-z0-9._-]+$", d):
            domains.add(d)
domains = sorted(domains)
if len(domains) < 100:
    raise SystemExit("名单域名数异常（%d），放弃" % len(domains))
src = {"version": 1, "rules": [{"domain_suffix": domains}]}
with open(tmpd + "/badlist.json", "w") as f:
    json.dump(src, f)
print("domains:", len(domains))
PYEOF
sing-box rule-set compile -o "${SB_RULES_DIR}/badlist.srs" "$TMPD/badlist.json" \
  || die "规则集编译失败，未改配置。"
ok "规则集已生成：${SB_RULES_DIR}/badlist.srs"

# ---------- 2. 写入 sing-box 配置 ----------
log "2/3 给 hy2-gf / hy2-in 加 badlist 拦截规则"
cp -a "$SB_CONFIG" "${SB_CONFIG}.bak.badlist.${TS}"
python3 - <<'PYEOF' || die "配置改写失败（python 报错），原配置未动。"
import json

path = "/etc/sing-box/config.json"
cfg = json.load(open(path))
route = cfg.setdefault("route", {})

rs = [r for r in route.get("rule_set", []) if r.get("tag") != "badlist"]
rs.append({"type": "local", "tag": "badlist", "format": "binary",
           "path": "/etc/sing-box/rules/badlist.srs"})
route["rule_set"] = rs

rules = [r for r in route.get("rules", []) if r.get("rule_set") != ["badlist"]]
new = [
    {"inbound": ["hy2-gf"], "rule_set": ["badlist"], "action": "reject"},
    {"inbound": ["hy2-in"], "rule_set": ["badlist"], "action": "reject"},
]
route["rules"] = new + rules

json.dump(cfg, open(path, "w"), indent=2, ensure_ascii=False)
print("sing-box config updated")
PYEOF
if ! sing-box check -c "$SB_CONFIG" >/dev/null 2>&1; then
  cp -a "${SB_CONFIG}.bak.badlist.${TS}" "$SB_CONFIG"
  die "sing-box 配置校验失败，已回滚，服务未动。"
fi
systemctl restart sing-box || { cp -a "${SB_CONFIG}.bak.badlist.${TS}" "$SB_CONFIG"; systemctl restart sing-box; die "sing-box 重启失败，已回滚。"; }
sleep 1
[ "$(systemctl is-active sing-box)" = "active" ] || { cp -a "${SB_CONFIG}.bak.badlist.${TS}" "$SB_CONFIG"; systemctl restart sing-box; die "sing-box 重启后不是 active，已回滚。"; }
ok "sing-box 已重启，badlist 拦截生效（hy2-gf + hy2-in）"

# ---------- 3. 汇总 ----------
log "3/3 汇总"
rm -rf "$TMPD"
echo "======================================================================"
echo " 恶意域名规则集补丁完成"
echo "======================================================================"
echo " 名单来源：URLhaus 恶意域名（malware-filter 镜像，约 1.9 万条），已编译为本地规则集"
echo " 生效范围：女友 hy2-gf + 机主 hy2-in（链式线）"
echo " 其余拦截（Claude/Gemini、BT、25/挖矿端口）此前已生效，不受影响"
echo " 名单更新：重跑本脚本即可拉最新名单"
echo "======================================================================"
