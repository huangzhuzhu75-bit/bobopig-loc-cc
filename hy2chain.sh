#!/usr/bin/env bash
# =============================================================================
# RakSmart 第三条线 v3：HY2 入口 -> LinkStatic/IPRoyal SOCKS 出口（sing-box）
#
# 背景：用户网络到服务器的 TCP 443 被干扰（REALITY 连不上），但 UDP 能通
# （v1 的 Hysteria2 实测 174ms 可用）。本脚本用 sing-box 新开一条线：
# 客户端 --Hysteria2/UDP--> VPS --SOCKS5--> 日本 ISP 代理 --> 互联网
# 专门给 Claude 等认出口 IP 的服务用。
#
# 前提：
# 1. v1、v2 已跑完（/root/node-credentials.txt、/root/iproyal.env 存在）。
# 2. 安全组已放行入站 UDP 36713（没有的话本线从外网连不上，脚本照常装，
#    汇总里会提醒）。
#
# 不动现有服务：Xray（REALITY+链）与 v1 的 Hysteria2（直出应急）保持原样。
# 密码只从服务器本地文件读；新密码在服务器本地生成并存回凭据文件。
# =============================================================================

set -u

CREDS_FILE="/root/node-credentials.txt"
PROXY_ENV="/root/iproyal.env"
SB_CONFIG="/etc/sing-box/config.json"
HY2C_PORT="36713"
SERVER_IP="107.149.105.103"

log() { echo -e "\n\033[1;36m==> $*\033[0m"; }
ok() { echo -e "\033[1;32m[OK]\033[0m $*"; }
warn() { echo -e "\033[1;33m[警告]\033[0m $*"; }
die() { echo -e "\033[1;31m[错误]\033[0m $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "请用 root 运行本脚本。"
[ -f "$CREDS_FILE" ] || die "找不到 $CREDS_FILE。"
[ -f "$PROXY_ENV" ] || die "找不到 $PROXY_ENV。"

DEST=$(grep '^REALITY_DEST=' "$CREDS_FILE" | cut -d= -f2)
[ -n "$DEST" ] || die "凭据文件里没有 REALITY_DEST。"

# shellcheck disable=SC1090
. "$PROXY_ENV"
[ -n "${SOCKS_HOST:-}" ] && [ -n "${SOCKS_PORT:-}" ] && [ -n "${SOCKS_USER:-}" ] && [ -n "${SOCKS_PASS:-}" ] \
  || die "$PROXY_ENV 内容不完整。"

# ---------- 1. 复测 SOCKS 出口 ----------
log "1/4 复测 ISP 代理出口"
EXIT_JSON=$(curl -s --max-time 25 --socks5-hostname "${SOCKS_USER}:${SOCKS_PASS}@${SOCKS_HOST}:${SOCKS_PORT}" \
  "http://ip-api.com/json/?fields=query,country" 2>/dev/null || echo "")
echo "$EXIT_JSON" | grep -q "\"query\":\"${SOCKS_HOST}\"" \
  || die "SOCKS 出口复测失败（返回：$EXIT_JSON），未做任何改动。"
ok "出口正常：$SOCKS_HOST"

# ---------- 2. 生成/复用本线密码 ----------
HY2C_PASSWORD=$(grep '^HY2C_PASSWORD=' "$CREDS_FILE" | cut -d= -f2)
HY2C_OBFS=$(grep '^HY2C_OBFS_PASSWORD=' "$CREDS_FILE" | cut -d= -f2)
if [ -z "$HY2C_PASSWORD" ] || [ -z "$HY2C_OBFS" ]; then
  HY2C_PASSWORD=$(openssl rand -hex 12)
  HY2C_OBFS=$(openssl rand -hex 12)
  {
    echo "HY2C_PORT=${HY2C_PORT}"
    echo "HY2C_PASSWORD=${HY2C_PASSWORD}"
    echo "HY2C_OBFS_PASSWORD=${HY2C_OBFS}"
  } >> "$CREDS_FILE"
  chmod 600 "$CREDS_FILE"
  ok "本线密码已生成并存入凭据文件"
else
  ok "复用已有本线密码"
fi

# ---------- 3. 安装 sing-box 并写配置 ----------
log "2/4 安装 sing-box"
if ! command -v sing-box >/dev/null 2>&1; then
  curl -fsSL https://sing-box.app/install.sh | sh || die "sing-box 安装失败"
fi
ok "sing-box：$(sing-box version | head -n 1)"

log "3/4 写入配置并启动"
mkdir -p /etc/sing-box
[ -f "$SB_CONFIG" ] && cp -a "$SB_CONFIG" "${SB_CONFIG}.bak.$(date +%Y%m%d%H%M%S)" || true

# 自签证书（CN/SAN 对齐目标站，客户端用 insecure）
if [ ! -f /etc/sing-box/server.crt ] || [ ! -f /etc/sing-box/server.key ]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -keyout /etc/sing-box/server.key -out /etc/sing-box/server.crt \
    -days 3650 -subj "/CN=${DEST}" -addext "subjectAltName=DNS:${DEST}" 2>/dev/null \
    || die "自签证书生成失败"
fi

cat > "$SB_CONFIG" <<EOF
{
  "log": { "level": "warn" },
  "inbounds": [
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": ${HY2C_PORT},
      "users": [ { "name": "bobopig", "password": "${HY2C_PASSWORD}" } ],
      "obfs": { "type": "salamander", "password": "${HY2C_OBFS}" },
      "tls": {
        "enabled": true,
        "server_name": "${DEST}",
        "certificate_path": "/etc/sing-box/server.crt",
        "key_path": "/etc/sing-box/server.key"
      },
      "masquerade": { "type": "proxy", "url": "https://${DEST}", "rewrite_host": true }
    }
  ],
  "outbounds": [
    {
      "type": "socks",
      "tag": "chain-out",
      "server": "${SOCKS_HOST}",
      "server_port": ${SOCKS_PORT},
      "version": "5",
      "username": "${SOCKS_USER}",
      "password": "${SOCKS_PASS}"
    },
    { "type": "direct", "tag": "direct" }
  ],
  "route": { "final": "chain-out" }
}
EOF

sing-box check -c "$SB_CONFIG" || die "sing-box 配置校验失败，未启动。"
systemctl enable sing-box >/dev/null 2>&1 || true
systemctl restart sing-box || die "sing-box 启动失败，用 journalctl -u sing-box 查看日志。"
sleep 1
[ "$(systemctl is-active sing-box)" = "active" ] || die "sing-box 重启后不是 active。"
ss -ulnp 2>/dev/null | grep -q ":${HY2C_PORT}" || warn "ss 没看到 ${HY2C_PORT}/udp 监听，请手动复核"
ok "sing-box 已启动（HY2 入口 UDP ${HY2C_PORT}，出口 $SOCKS_HOST）"

# ---------- 4. 防火墙 + 汇总 ----------
log "4/4 防火墙放行并汇总"
ufw allow "${HY2C_PORT}/udp" comment 'HY2-Chain' >/dev/null 2>&1 || true

HY2C_LINK="hysteria2://${HY2C_PASSWORD}@${SERVER_IP}:${HY2C_PORT}?obfs=salamander&obfs-password=${HY2C_OBFS}&insecure=1#RakSmart-HY2-Chain"
echo ""
echo "======================================================================"
echo " 第三条线配置完成（HY2 入口 -> ISP 出口）"
echo "======================================================================"
echo " sing-box：active，UDP ${HY2C_PORT}"
echo " 出口：$SOCKS_HOST（日本 ISP）"
echo ""
echo "手机导入这条（或加进现有 FlClash 配置）："
echo "${HY2C_LINK}"
echo ""
echo "提醒：安全组也要放行入站 UDP ${HY2C_PORT}，否则从外网连不上。"
echo "连上后开 ip-api.com，出口应显示 ${SOCKS_HOST}。"
echo "======================================================================"
