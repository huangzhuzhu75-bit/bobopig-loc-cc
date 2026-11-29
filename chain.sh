#!/usr/bin/env bash
# =============================================================================
# RakSmart 节点链式配置脚本 v2（Ubuntu 24.04 / root 运行）
#
# 做什么：给已配好的 Xray REALITY 线路加链式出口——
# 客户端 -> VPS(REALITY 入口) -> IPRoyal 日本 ISP 代理(出口) -> 互联网
# 即：入口走 VPS，出口只走 IPRoyal 的日本住宅 IP。
#
# 前提：
# 1. v1 脚本已跑完（/root/node-credentials.txt 存在，Xray 在运行）。
# 2. /root/iproyal.env 已创建，含四行（权限 600）：
#      SOCKS_HOST=103.23.131.209
#      SOCKS_PORT=443
#      SOCKS_USER=xxxxxxxx
#      SOCKS_PASS=xxxxxxxx
#    本脚本不含任何密码；密码只从上面这个服务器本地文件读。
#
# 流程：
# 1. 先从服务器直连测 IPRoyal 代理（SOCKS5 优先，其次 HTTP），
#    确认出口 IP 就是目标 IP 才继续；测不通就停，不动现有配置。
# 2. 备份现有 Xray 配置，写入带链式出口的新配置，校验后重启。
# 3. Hysteria2 应急线保持直出（出口是 VPS IP），本次不动。
# =============================================================================

set -u

CREDS_FILE="/root/node-credentials.txt"
PROXY_ENV="/root/iproyal.env"
XRAY_CONFIG="/usr/local/etc/xray/config.json"

log() { echo -e "\n\033[1;36m==> $*\033[0m"; }
ok() { echo -e "\033[1;32m[OK]\033[0m $*"; }
warn() { echo -e "\033[1;33m[警告]\033[0m $*"; }
die() { echo -e "\033[1;31m[错误]\033[0m $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "请用 root 运行本脚本。"
[ -f "$CREDS_FILE" ] || die "找不到 $CREDS_FILE，v1 脚本还没跑过。"
[ -f "$PROXY_ENV" ] || die "找不到 $PROXY_ENV，请先按脚本头部说明创建它（四行：SOCKS_HOST/PORT/USER/PASS）。"

# ---------- 读凭据 ----------
UUID_REALITY=$(grep '^UUID_REALITY=' "$CREDS_FILE" | cut -d= -f2)
REALITY_PRIV=$(grep '^REALITY_PRIVATE_KEY=' "$CREDS_FILE" | cut -d= -f2)
SHORT_ID=$(grep '^SHORT_ID=' "$CREDS_FILE" | cut -d= -f2)
DEST=$(grep '^REALITY_DEST=' "$CREDS_FILE" | cut -d= -f2)
[ -n "$UUID_REALITY" ] && [ -n "$REALITY_PRIV" ] && [ -n "$DEST" ] || die "凭据文件不完整，无法重建配置。"

# shellcheck disable=SC1090
. "$PROXY_ENV"
[ -n "${SOCKS_HOST:-}" ] && [ -n "${SOCKS_PORT:-}" ] && [ -n "${SOCKS_USER:-}" ] && [ -n "${SOCKS_PASS:-}" ] \
  || die "$PROXY_ENV 内容不完整（需要 SOCKS_HOST/PORT/USER/PASS 四项）。"

# ---------- 1. 直连测代理 ----------
log "1/3 测试 IPRoyal 代理连通性（目标出口 $SOCKS_HOST）"
PROTO=""
EXIT_JSON=$(curl -s --max-time 25 --socks5-hostname "${SOCKS_USER}:${SOCKS_PASS}@${SOCKS_HOST}:${SOCKS_PORT}" \
  "http://ip-api.com/json/?fields=query,country" 2>/dev/null || echo "")
if echo "$EXIT_JSON" | grep -q "\"query\":\"${SOCKS_HOST}\""; then
  PROTO="socks"
  ok "SOCKS5 可用，出口 IP = $SOCKS_HOST"
else
  EXIT_JSON=$(curl -s --max-time 25 -x "http://${SOCKS_USER}:${SOCKS_PASS}@${SOCKS_HOST}:${SOCKS_PORT}" \
    "http://ip-api.com/json/?fields=query,country" 2>/dev/null || echo "")
  if echo "$EXIT_JSON" | grep -q "\"query\":\"${SOCKS_HOST}\""; then
    PROTO="http"
    ok "HTTP 代理可用，出口 IP = $SOCKS_HOST"
  fi
fi
[ -n "$PROTO" ] || die "SOCKS5 和 HTTP 两种方式都测不通，或出口 IP 不对（返回：$EXIT_JSON）。未改动任何配置。"
echo "代理协议：$PROTO，原始返回：$EXIT_JSON"

# ---------- 2. 写新配置 ----------
log "2/3 写入带链式出口的 Xray 配置"
[ -f "$XRAY_CONFIG" ] && cp -a "$XRAY_CONFIG" "${XRAY_CONFIG}.bak.$(date +%Y%m%d%H%M%S)" || true

if [ "$PROTO" = "socks" ]; then
  CHAIN_OUTBOUND=$(cat <<EOF2
{
      "protocol": "socks",
      "tag": "chain-iproyal",
      "settings": {
        "servers": [
          {
            "address": "${SOCKS_HOST}",
            "port": ${SOCKS_PORT},
            "users": [ { "user": "${SOCKS_USER}", "pass": "${SOCKS_PASS}" } ]
          }
        ]
      }
    }
EOF2
)
else
  CHAIN_OUTBOUND=$(cat <<EOF2
{
      "protocol": "http",
      "tag": "chain-iproyal",
      "settings": {
        "servers": [
          {
            "address": "${SOCKS_HOST}",
            "port": ${SOCKS_PORT},
            "users": [ { "user": "${SOCKS_USER}", "pass": "${SOCKS_PASS}" } ]
          }
        ]
      }
    }
EOF2
)
fi

cat > "$XRAY_CONFIG" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "tag": "reality-in",
      "listen": "0.0.0.0",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "${UUID_REALITY}", "flow": "xtls-rprx-vision" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${DEST}:443",
          "xver": 0,
          "serverNames": [ "${DEST}" ],
          "privateKey": "${REALITY_PRIV}",
          "shortIds": [ "${SHORT_ID}" ]
        }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls" ] }
    }
  ],
  "outbounds": [
    ${CHAIN_OUTBOUND},
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "routing": {
    "rules": [
      { "type": "field", "inboundTag": [ "reality-in" ], "outboundTag": "chain-iproyal" }
    ]
  }
}
EOF

xray run -test -config "$XRAY_CONFIG" || die "Xray 配置校验失败，已保留备份，未重启服务。"
systemctl restart xray || die "Xray 重启失败，用 journalctl -u xray 查看日志。"
sleep 1
[ "$(systemctl is-active xray)" = "active" ] || die "Xray 重启后不是 active 状态。"
ok "Xray 已重启，REALITY 流量出口 = IPRoyal $SOCKS_HOST（协议 $PROTO）"

# ---------- 3. 汇总 ----------
log "3/3 汇总"
echo "======================================================================"
echo " 链式配置完成"
echo "======================================================================"
echo " 入口：VPS 107.149.105.103:443（REALITY，dest=$DEST）"
echo " 出口：IPRoyal $SOCKS_HOST（$PROTO，日本 ISP）"
echo " HY2 应急线：未改动，仍为直出（出口是 VPS IP）"
echo " 客户端链接不变：还是 v1 的那条 vless:// 链接，无需重新导入"
echo ""
echo " 最后验证（在手机上做）：连上节点后打开 ip-api.com 或直接开 Claude，"
echo " 出口 IP 应显示为 $SOCKS_HOST。"
echo "======================================================================"
