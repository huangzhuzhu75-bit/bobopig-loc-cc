#!/usr/bin/env bash
# =============================================================================
# RakSmart 女友专用账号 v4（Ubuntu 24.04 / root 运行）
#
# 做什么：给女朋友单独开一套凭据，跟机主的完全分开，随时可单独撤销：
#   线路一：REALITY(443) 新增一个 UUID（email=gf），仍走链式 ISP 出口
#   线路二：sing-box 新增 HY2 入口 UDP 36714（用户 gf），走同一个链式出口
#   v1 的 HY2 直出应急线（36712）不开给她，那是机主救急用的。
#
# 只对她的流量生效的拦截（机主流量不受任何影响）：
#   1. Claude / Gemini 全套域名 —— 防她的 AI 账号与机主同 IP 关联
#   2. BT/PT 协议 —— 协议级拦截，防 IP 被滥用投诉/拉黑
#   3. 25 端口 + 常见挖矿池端口 —— 防她设备中毒后拿出口发垃圾邮件/挖矿
#   4. 恶意软件/钓鱼域名集（SagerNet 维护，下载成功才启用）—— 她设备回连
#      木马服务器时直接断掉，既保护她也保护出口 IP
#   5. 她的 DNS 走 AdGuard 过滤解析（拦恶意域名），机主仍走 1.1.1.1
#
# 机主本人同样加防护（2026-12-01 用户确认，他也要挡 BT）：
#   BT 协议、25/挖矿端口、恶意/钓鱼域名集（仅链式线，REALITY 线只加
#   BT+端口）；不挡任何 AI 站，DNS 保持 1.1.1.1 不过滤。全部改动都在
#   服务器端，机主的客户端 YAML / 链接不需要改。
#
# 安全设计：改配置前先备份；Xray / sing-box 校验不过自动回滚，不影响现有
# 三条线。凭据只存服务器 /root/gf-credentials.txt（600），脚本可重复运行
# （凭据复用、规则不叠加）。注意：以后重跑 chain.sh / hy2chain.sh 换出口后，
# 需要再跑一次本脚本，她的账号会被那两个脚本的整表重写冲掉。
#
# 前提：v1/v2/v3 已跑完；安全组需放行入站 UDP 36714（Muse 那边同步在加）。
# =============================================================================

set -u

CREDS_FILE="/root/node-credentials.txt"
GF_CREDS="/root/gf-credentials.txt"
XRAY_CONFIG="/usr/local/etc/xray/config.json"
SB_CONFIG="/etc/sing-box/config.json"
SB_RULES_DIR="/etc/sing-box/rules"
GF_HY2_PORT="36714"
SERVER_IP="107.149.105.103"
TS="$(date +%Y%m%d%H%M%S)"

log() { echo -e "\n\033[1;36m==> $*\033[0m"; }
ok() { echo -e "\033[1;32m[OK]\033[0m $*"; }
warn() { echo -e "\033[1;33m[警告]\033[0m $*"; }
die() { echo -e "\033[1;31m[错误]\033[0m $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "请用 root 运行本脚本。"
[ -f "$CREDS_FILE" ] || die "找不到 $CREDS_FILE，v1 还没跑过。"
[ -f "$XRAY_CONFIG" ] || die "找不到 $XRAY_CONFIG。"
[ -f "$SB_CONFIG" ] || die "找不到 $SB_CONFIG，v3 还没跑过。"
command -v python3 >/dev/null 2>&1 || die "没有 python3，无法安全改 JSON 配置。"

DEST=$(grep '^REALITY_DEST=' "$CREDS_FILE" | cut -d= -f2)
HY2C_OBFS=$(grep '^HY2C_OBFS_PASSWORD=' "$CREDS_FILE" | cut -d= -f2)
UUID_REALITY=$(grep '^UUID_REALITY=' "$CREDS_FILE" | cut -d= -f2)
[ -n "$DEST" ] && [ -n "$HY2C_OBFS" ] && [ -n "$UUID_REALITY" ] || die "凭据文件缺 REALITY_DEST / HY2C_OBFS_PASSWORD / UUID_REALITY。"
export UUID_REALITY

# ---------- 1. 生成/复用她的凭据 ----------
log "1/5 生成或复用女友凭据"
if [ -f "$GF_CREDS" ]; then
  GF_UUID=$(grep '^GF_UUID=' "$GF_CREDS" | cut -d= -f2)
  GF_HY2_PASSWORD=$(grep '^GF_HY2_PASSWORD=' "$GF_CREDS" | cut -d= -f2)
fi
if [ -z "${GF_UUID:-}" ] || [ -z "${GF_HY2_PASSWORD:-}" ]; then
  GF_UUID=$(cat /proc/sys/kernel/random/uuid)
  GF_HY2_PASSWORD=$(openssl rand -hex 12)
  {
    echo "GF_UUID=${GF_UUID}"
    echo "GF_HY2_PASSWORD=${GF_HY2_PASSWORD}"
    echo "GF_HY2_PORT=${GF_HY2_PORT}"
  } > "$GF_CREDS"
  chmod 600 "$GF_CREDS"
  ok "新凭据已生成并存入 $GF_CREDS"
else
  ok "复用已有凭据（$GF_CREDS）"
fi
export GF_UUID GF_HY2_PASSWORD GF_HY2_PORT HY2C_OBFS DEST

# ---------- 2. 下载恶意域名规则集（失败不中断） ----------
log "2/5 下载恶意/钓鱼域名规则集"
mkdir -p "$SB_RULES_DIR"
RULESETS_OK=""
for name in malware phishing; do
  if curl -fsSL --max-time 30 -o "${SB_RULES_DIR}/geosite-${name}.srs" \
      "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-${name}.srs" \
      && [ -s "${SB_RULES_DIR}/geosite-${name}.srs" ]; then
    RULESETS_OK="${RULESETS_OK} ${name}"
    ok "规则集 ${name} 已下载"
  else
    rm -f "${SB_RULES_DIR}/geosite-${name}.srs"
    warn "规则集 ${name} 下载失败，跳过（其余拦截照常）"
  fi
done
export RULESETS_OK

# ---------- 3. Xray：加她的 UUID + 拦截规则 ----------
log "3/5 更新 Xray（REALITY 加 gf 用户 + 拦截规则）"
cp -a "$XRAY_CONFIG" "${XRAY_CONFIG}.bak.gf.${TS}"
python3 - <<'PYEOF' || die "Xray 配置改写失败（python 报错），原配置未动。"
import json, os

path = "/usr/local/etc/xray/config.json"
cfg = json.load(open(path))

gf_uuid = os.environ["GF_UUID"]
ai_domains = [
    "anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com",
    "gemini.google.com", "aistudio.google.com", "ai.google.dev",
    "generativelanguage.googleapis.com", "bard.google.com",
]

# 确保有 block 出口
tags = [o.get("tag") for o in cfg.get("outbounds", [])]
if "block" not in tags:
    cfg["outbounds"].append({"protocol": "blackhole", "tag": "block"})

# 给 reality-in 加她的 client（已有则跳过），并给机主的 client 标 email=me
# （email 只是服务器端标签，机主客户端链接/YAML 完全不用改）
for ib in cfg["inbounds"]:
    if ib.get("tag") == "reality-in":
        clients = ib["settings"].setdefault("clients", [])
        if not any(c.get("email") == "gf" for c in clients):
            clients.append({"id": gf_uuid, "flow": "xtls-rprx-vision", "email": "gf"})
        for c in clients:
            if c.get("id") == os.environ["UUID_REALITY"] and not c.get("email"):
                c["email"] = "me"
        break
else:
    raise SystemExit("找不到 reality-in 入站")

# 拦截规则放最前面（删掉旧的 gf/me 规则防叠加）
rules = [r for r in cfg.get("routing", {}).get("rules", [])
         if r.get("user") not in (["gf"], ["me"])]
gf_rules = [
    {"type": "field", "user": ["gf"], "protocol": ["bittorrent"], "outboundTag": "block"},
    {"type": "field", "user": ["gf"], "port": "25,3333,4444,5555,7777,8333,14444", "outboundTag": "block"},
    {"type": "field", "user": ["gf"],
     "domain": ["domain:" + d for d in ai_domains], "outboundTag": "block"},
]
me_rules = [
    {"type": "field", "user": ["me"], "protocol": ["bittorrent"], "outboundTag": "block"},
    {"type": "field", "user": ["me"], "port": "25,3333,4444,5555,7777,8333,14444", "outboundTag": "block"},
]
cfg["routing"]["rules"] = gf_rules + me_rules + rules

json.dump(cfg, open(path, "w"), indent=2, ensure_ascii=False)
print("xray config updated")
PYEOF
if ! xray run -test -config "$XRAY_CONFIG" >/dev/null 2>&1; then
  cp -a "${XRAY_CONFIG}.bak.gf.${TS}" "$XRAY_CONFIG"
  die "Xray 配置校验失败，已回滚，服务未动。"
fi
systemctl restart xray || { cp -a "${XRAY_CONFIG}.bak.gf.${TS}" "$XRAY_CONFIG"; systemctl restart xray; die "Xray 重启失败，已回滚。"; }
sleep 1
[ "$(systemctl is-active xray)" = "active" ] || { cp -a "${XRAY_CONFIG}.bak.gf.${TS}" "$XRAY_CONFIG"; systemctl restart xray; die "Xray 重启后不是 active，已回滚。"; }
ok "Xray 已更新：REALITY 新增 gf 用户，拦截规则生效"

# ---------- 4. sing-box：加她的 HY2 入口 + 拦截规则 + 过滤 DNS ----------
log "4/5 更新 sing-box（HY2-Chain 加 gf 入口 UDP ${GF_HY2_PORT}）"
cp -a "$SB_CONFIG" "${SB_CONFIG}.bak.gf.${TS}"
python3 - <<'PYEOF' || die "sing-box 配置改写失败（python 报错），原配置未动。"
import json, os

path = "/etc/sing-box/config.json"
cfg = json.load(open(path))

gf_pass = os.environ["GF_HY2_PASSWORD"]
gf_port = int(os.environ["GF_HY2_PORT"])
obfs = os.environ["HY2C_OBFS"]
dest = os.environ["DEST"]
rulesets = os.environ.get("RULESETS_OK", "").split()

ai_suffixes = [
    "anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com",
    "gemini.google.com", "aistudio.google.com", "ai.google.dev",
    "generativelanguage.googleapis.com", "bard.google.com",
]
mining_ports = [25, 3333, 4444, 5555, 7777, 8333, 14444]

# 她的入站（已有则先删，防叠加）
cfg["inbounds"] = [i for i in cfg.get("inbounds", []) if i.get("tag") != "hy2-gf"]
cfg["inbounds"].append({
    "type": "hysteria2",
    "tag": "hy2-gf",
    "listen": "::",
    "listen_port": gf_port,
    "users": [{"name": "gf", "password": gf_pass}],
    "obfs": {"type": "salamander", "password": obfs},
    "tls": {
        "enabled": True,
        "server_name": dest,
        "certificate_path": "/etc/sing-box/server.crt",
        "key_path": "/etc/sing-box/server.key",
    },
    "masquerade": {"type": "proxy", "url": "https://" + dest, "rewrite_host": True},
})

# 拦截规则放最前面（删掉旧的 hy2-gf / hy2-in 规则防叠加）
route = cfg.setdefault("route", {})
old = [r for r in route.get("rules", [])
       if r.get("inbound") not in (["hy2-gf"], ["hy2-in"])]
gf_rules = [
    {"inbound": ["hy2-gf"], "protocol": ["bittorrent"], "action": "reject"},
    {"inbound": ["hy2-gf"], "port": mining_ports, "action": "reject"},
    {"inbound": ["hy2-gf"], "domain_suffix": ai_suffixes, "action": "reject"},
]
me_rules = [
    {"inbound": ["hy2-in"], "protocol": ["bittorrent"], "action": "reject"},
    {"inbound": ["hy2-in"], "port": mining_ports, "action": "reject"},
]
if rulesets:
    gf_rules.append({"inbound": ["hy2-gf"], "rule_set": rulesets, "action": "reject"})
    me_rules.append({"inbound": ["hy2-in"], "rule_set": rulesets, "action": "reject"})
route["rules"] = gf_rules + me_rules + old

# 规则集声明（只声明下载成功的）
rs = [r for r in route.get("rule_set", []) if r.get("tag") not in ("malware", "phishing")]
for name in rulesets:
    rs.append({"type": "local", "tag": name, "format": "binary",
               "path": "/etc/sing-box/rules/geosite-%s.srs" % name})
if rs:
    route["rule_set"] = rs
elif "rule_set" in route:
    del route["rule_set"]

# DNS：她的走 AdGuard 过滤解析，机主仍走 1.1.1.1，都经链式出口出去
cfg["dns"] = {
    "servers": [
        {"type": "https", "tag": "filtering", "server": "94.140.14.14", "detour": "chain-out"},
        {"type": "https", "tag": "default", "server": "1.1.1.1", "detour": "chain-out"},
    ],
    "rules": [
        {"inbound": ["hy2-gf"], "action": "route", "server": "filtering"},
    ],
    "final": "default",
}

json.dump(cfg, open(path, "w"), indent=2, ensure_ascii=False)
print("sing-box config updated")
PYEOF
if ! sing-box check -c "$SB_CONFIG" >/dev/null 2>&1; then
  cp -a "${SB_CONFIG}.bak.gf.${TS}" "$SB_CONFIG"
  die "sing-box 配置校验失败，已回滚，服务未动（把报错截图发我看）。"
fi
systemctl restart sing-box || { cp -a "${SB_CONFIG}.bak.gf.${TS}" "$SB_CONFIG"; systemctl restart sing-box; die "sing-box 重启失败，已回滚。"; }
sleep 1
[ "$(systemctl is-active sing-box)" = "active" ] || { cp -a "${SB_CONFIG}.bak.gf.${TS}" "$SB_CONFIG"; systemctl restart sing-box; die "sing-box 重启后不是 active，已回滚。"; }
ss -ulnp 2>/dev/null | grep -q ":${GF_HY2_PORT}" || warn "ss 没看到 ${GF_HY2_PORT}/udp 监听，请手动复核"
ok "sing-box 已更新：hy2-gf 入口 UDP ${GF_HY2_PORT} 监听中"

# ---------- 5. 防火墙 + 汇总 ----------
log "5/5 防火墙放行并汇总"
ufw allow "${GF_HY2_PORT}/udp" comment 'HY2-Chain-GF' >/dev/null 2>&1 || true

echo ""
echo "======================================================================"
echo " 女友专用账号配置完成（把下面整段贴回给 Muse 生成她的 yaml）"
echo "======================================================================"
echo "GF_UUID=${GF_UUID}"
echo "GF_HY2_PASSWORD=${GF_HY2_PASSWORD}"
echo "GF_HY2_PORT=${GF_HY2_PORT}"
echo "SERVER_IP=${SERVER_IP}"
echo "RULESETS=${RULESETS_OK:-none}"
echo "----------------------------------------------------------------------"
echo " 她能用的线：REALITY(443, 新 UUID) + HY2-Chain(UDP ${GF_HY2_PORT})"
echo " 已拦截（仅她的流量）：Claude/Gemini 域名、BT 协议、25 与挖矿端口"
echo " 恶意/钓鱼域名集：${RULESETS_OK:-未启用（下载失败）}"
echo " 她的 DNS：AdGuard 过滤解析（拦恶意域名）"
echo " 机主防护：BT、25/挖矿端口已挡（两条线）；恶意/钓鱼域名集覆盖链式线；"
echo " 不挡 AI 站，DNS 仍 1.1.1.1；机主客户端 YAML/链接不用改。"
echo " 提醒：安全组也要放行入站 UDP ${GF_HY2_PORT}（Muse 那边在同步加）。"
echo " 撤销方法：删 /root/gf-credentials.txt 后重跑 chain.sh + hy2chain.sh，"
echo " 或让 Muse 出一个撤销脚本。"
echo "======================================================================"
