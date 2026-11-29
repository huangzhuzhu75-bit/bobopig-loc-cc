#!/usr/bin/env bash
# =============================================================================
# RakSmart 东京 VPS 一键配置脚本 v1（Ubuntu 24.04 / root 运行）
#
# 做什么：
# 1. 装基础工具 + fail2ban + 自动安全更新
# 2. fail2ban 保护 SSH（端口 24347，封 1 小时，最多试 5 次）
# 3. 官方脚本安装 Xray-core 最新稳定版
# 4. 在服务器本地随机生成全部凭据（UUID / REALITY 密钥 / shortId / HY2 密码）
# 5. 实测 7 个日本大站，自动挑一个 TLS1.3 + H2 + 证书对得上、延迟最低的
# 作为 REALITY 的目标站（dest）——不用苹果/微软/谷歌/亚马逊域名
# 6. 配 Xray：VLESS + REALITY + Vision，监听 443
# 7. 装 Hysteria2：UDP 36712，自签证书 + 混淆，作为应急线路
# 8. ufw 防火墙：只放行 SSH / 443 / 36712
# 9. 全部凭据存到 /root/node-credentials.txt（权限 600）
# 10. 最后打印 vless:// 和 hysteria2:// 分享链接，手机导入即可用
#
# 注意：
# - XHTTP + CDN 主线这次不配：域名还没切到 Cloudflare。XHTTP 的 UUID 已经
# 先生成好存在凭据文件里，下次配 CDN 时直接用，不用换。
# - 不关 SSH 密码登录、不改 SSH 端口（24347），避免把自己锁在外面。
# - 脚本可重复运行：已生成的凭据会复用，不会每次换一套。
# - 所有密钥都在服务器本地生成，脚本里没有任何写死的秘密。
# =============================================================================

set -u
export DEBIAN_FRONTEND=noninteractive

# ---------- 固定参数 ----------
SERVER_IP="107.149.105.103" # 服务器公网 IP（分享链接用）
SSH_PORT="24347" # SSH 端口（不改）
REALITY_PORT="443" # REALITY 监听端口
HY2_PORT="36712" # Hysteria2 监听 UDP 端口
CREDS_FILE="/root/node-credentials.txt"
XRAY_CONFIG="/usr/local/etc/xray/config.json"
HY2_DIR="/etc/hysteria"
HY2_CONFIG="${HY2_DIR}/config.yaml"
FALLBACK_DEST="www.yahoo.co.jp"

# REALITY 目标站候选（日本大站，逐个实测后选延迟最低的合格者）
DEST_CANDIDATES=(
"www.yahoo.co.jp"
"www.rakuten.co.jp"
"www.jreast.co.jp"
"www.ntt.com"
"www.softbank.jp"
"www.kddi.com"
"www.docomo.ne.jp"
)

# ---------- 小工具 ----------
log() { echo -e "\n\033[1;36m==> $*\033[0m";}
ok() { echo -e "\033[1;32m[OK]\033[0m $*";}
warn() { echo -e "\033[1;33m[警告]\033[0m $*";}
die() { echo -e "\033[1;31m[错误]\033[0m $*" >&2; exit 1;}

[ "$(id -u)" = "0" ] || die "请用 root 运行本脚本。"
ok "开始配置：$(hostname) / $(. /etc/os-release && echo "$PRETTY_NAME")"

# =============================================================================
# 1. 基础软件 + 自动安全更新
# =============================================================================
log "1/9 安装基础软件并开启自动安全更新"
apt-get update -y
apt-get install -y curl unzip ufw fail2ban unattended-upgrades openssl

# 开启 unattended-upgrades（只打安全补丁，系统默认策略）
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
systemctl enable unattended-upgrades >/dev/null 2>&1 || true
systemctl restart unattended-upgrades >/dev/null 2>&1 || true
ok "基础软件就绪，自动安全更新已开启"

# =============================================================================
# 2. fail2ban：保护 SSH
# =============================================================================
log "2/9 配置 fail2ban（SSH 爆破防护）"
mkdir -p /etc/fail2ban/jail.d
cat > /etc/fail2ban/jail.d/sshd.local <<EOF
[sshd]
enabled = true
port = ${SSH_PORT}
bantime = 1h
maxretry = 5
EOF
systemctl enable fail2ban >/dev/null 2>&1 || true
systemctl restart fail2ban || warn "fail2ban 启动失败，请稍后手动检查"
ok "fail2ban sshd jail 已启用（端口 ${SSH_PORT}，maxretry 5，bantime 1h）"

# =============================================================================
# 3. 安装 Xray-core（官方脚本，最新稳定版）
# =============================================================================
log "3/9 安装 Xray-core"
if command -v xray >/dev/null 2>&1; then
ok "Xray 已存在：$(xray version | head -n1)，跳过安装"
else
bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install \
|| die "Xray 安装失败，请检查网络后重跑脚本"
ok "Xray 安装完成：$(xray version | head -n1)"
fi

# =============================================================================
# 4. 生成 / 复用凭据（全部在服务器本地随机生成）
# =============================================================================
log "4/9 生成凭据"
gen_uuid() { cat /proc/sys/kernel/random/uuid;}

if [ -f "$CREDS_FILE" ]; then
# 复用已有凭据，保证重复运行不换钥匙
UUID_REALITY=$(grep '^UUID_REALITY=' "$CREDS_FILE" | cut -d= -f2)
UUID_XHTTP=$(grep '^UUID_XHTTP=' "$CREDS_FILE" | cut -d= -f2)
REALITY_PRIV=$(grep '^REALITY_PRIVATE_KEY=' "$CREDS_FILE" | cut -d= -f2)
REALITY_PUB=$(grep '^REALITY_PUBLIC_KEY=' "$CREDS_FILE" | cut -d= -f2)
SHORT_ID=$(grep '^SHORT_ID=' "$CREDS_FILE" | cut -d= -f2)
HY2_PASSWORD=$(grep '^HY2_PASSWORD=' "$CREDS_FILE" | cut -d= -f2)
HY2_OBFS=$(grep '^HY2_OBFS_PASSWORD=' "$CREDS_FILE" | cut -d= -f2)
ok "检测到已有凭据文件，复用原有凭据"
fi

[ -n "${UUID_REALITY:-}" ] || UUID_REALITY=$(gen_uuid)
[ -n "${UUID_XHTTP:-}" ] || UUID_XHTTP=$(gen_uuid)

if [ -z "${REALITY_PRIV:-}" ] || [ -z "${REALITY_PUB:-}" ]; then
# xray x25519 输出格式跨版本略有差异，按行首关键字抓取冒号后的值
X25519_OUT=$(xray x25519)
REALITY_PRIV=$(echo "$X25519_OUT" | grep -i 'private' | head -n1 | sed 's/^[^:]*:[[:space:]]*//')
REALITY_PUB=$(echo "$X25519_OUT" | grep -i 'public' | head -n1 | sed 's/^[^:]*:[[:space:]]*//')
# 兜底：按行号取（第 1 行私钥、第 2 行公钥）
[ -n "$REALITY_PRIV" ] || REALITY_PRIV=$(echo "$X25519_OUT" | sed -n '1p' | sed 's/^[^:]*:[[:space:]]*//')
[ -n "$REALITY_PUB" ] || REALITY_PUB=$(echo "$X25519_OUT" | sed -n '2p' | sed 's/^[^:]*:[[:space:]]*//')
fi
[ -n "$REALITY_PRIV" ] && [ -n "$REALITY_PUB" ] || die "REALITY 密钥生成失败"

[ -n "${SHORT_ID:-}" ] || SHORT_ID=$(openssl rand -hex 4) # 8 位 hex
[ -n "${HY2_PASSWORD:-}" ] || HY2_PASSWORD=$(openssl rand -hex 12) # hex 避免链接转义问题
[ -n "${HY2_OBFS:-}" ] || HY2_OBFS=$(openssl rand -hex 12)
ok "凭据已生成（REALITY UUID / XHTTP UUID / x25519 密钥对 / shortId / HY2 密码）"

# =============================================================================
# 5. REALITY 目标站自动优选（实测 TLS1.3 / H2 / 证书 / 延迟）
# =============================================================================
log "5/9 实测候选目标站，挑选 REALITY dest"

check_dest() {
# $1 = hostname；输出一行结论；全局变量：R_TLS R_H2 R_CERT R_CDN R_LAT R_IP
local host="$1" sclient cert subj issuer san lat
R_TLS="no"; R_H2="no"; R_CERT="no"; R_CDN="no"; R_LAT=""; R_IP=""

R_IP=$(getent hosts "$host" | awk 'NR==1{print $1}')
[ -n "$R_IP" ] || { echo "DNS 解析失败"; return;}

sclient=$(echo | timeout 10 openssl s_client -connect "${host}:443" -servername "$host" \
-tls1_3 -alpn h2 2>/dev/null)
[ -n "$sclient" ] || { echo "TLS 连接失败"; return;}

echo "$sclient" | grep -q "TLSv1.3" && R_TLS="yes"
echo "$sclient" | grep -q "ALPN protocol: h2" && R_H2="yes"

cert=$(echo "$sclient" | sed -n '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p' | head -n 40)
if [ -n "$cert" ]; then
subj=$(echo "$cert" | openssl x509 -noout -subject 2>/dev/null)
issuer=$(echo "$cert" | openssl x509 -noout -issuer 2>/dev/null)
san=$(echo "$cert" | openssl x509 -noout -ext subjectAltName 2>/dev/null || true)
# 证书必须对得上这个域名（SAN 里有本名或通配父域名，或 CN 一致）
if echo "$san" | grep -q "DNS:${host}" \
|| echo "$san" | grep -q "DNS:\*\.\${host#www\.}" \
|| echo "$san" | grep -q "DNS:\*.${host#www.}" \
|| echo "$subj" | grep -q "CN[[:space:]]*=[[:space:]]*${host}"; then
R_CERT="yes"
fi
# 证书签发方/主体带公共 CDN 特征则标记（借 CDN 的站容易被当跳板/露馅）
if echo "${subj} ${issuer}" | grep -qiE "cloudflare|akamai|fastly|cloudfront|incapsula|sucuri"; then
R_CDN="yes"
fi
fi

# TCP 连接延迟（curl 的 time_connect 只算 TCP 建连）
lat=$(curl -s -o /dev/null --connect-timeout 5 -w '%{time_connect}' "https://${host}/" 2>/dev/null || echo "")
[ -n "$lat" ] && R_LAT=$(awk -v t="$lat" 'BEGIN{printf "%d", t*1000}')
echo "完成"
}

printf "\n%-22s %-8s %-6s %-6s %-7s %-6s %-8s %s\n" "候选站" "解析IP" "TLS1.3" "H2" "证书" "公共CDN" "延迟ms" "结论"
BEST_DEST=""; BEST_LAT=999999999
for host in "${DEST_CANDIDATES[@]}"; do
check_dest "$host" >/dev/null
verdict="跳过"
if [ "$R_TLS" = "yes" ] && [ "$R_H2" = "yes" ] && [ "$R_CERT" = "yes" ] && [ "$R_CDN" = "no" ] && [ -n "$R_LAT" ]; then
verdict="合格"
if [ "$R_LAT" -lt "$BEST_LAT" ]; then BEST_LAT=$R_LAT; BEST_DEST=$host; fi
fi
printf "%-22s %-8s %-6s %-6s %-7s %-6s %-8s %s\n" \
"$host" "${R_IP:-—}" "$R_TLS" "$R_H2" "$R_CERT" "$R_CDN" "${R_LAT:-—}" "$verdict"
done

if [ -z "$BEST_DEST" ]; then
warn "！！没有候选站通过全部检查，回退到 ${FALLBACK_DEST}，请人工复核！！"
BEST_DEST="$FALLBACK_DEST"
fi
DEST="$BEST_DEST"
ok "选定 REALITY 目标站：${DEST}（延迟 ${BEST_LAT}ms 量级，以上表为准）"

# =============================================================================
# 6. Xray 配置：VLESS + REALITY + Vision（443）
# =============================================================================
log "6/9 写入 Xray 配置并启动"
mkdir -p "$(dirname "$XRAY_CONFIG")"
# 先备份旧配置，方便回滚
[ -f "$XRAY_CONFIG" ] && cp -a "$XRAY_CONFIG" "${XRAY_CONFIG}.bak.$(date +%Y%m%d%H%M%S)" || true

cat > "$XRAY_CONFIG" <<EOF
{
"log": { "loglevel": "warning"},
"inbounds": [
{
"tag": "reality-in",
"listen": "0.0.0.0",
"port": ${REALITY_PORT},
"protocol": "vless",
"settings": {
"clients": [
{ "id": "${UUID_REALITY}", "flow": "xtls-rprx-vision"}
],
"decryption": "none"
},
"streamSettings": {
"network": "tcp",
"security": "reality",
"realitySettings": {
"show": false,
"dest": "${DEST}:443",
"xver": 0,
"serverNames": ["${DEST}"],
"privateKey": "${REALITY_PRIV}",
"shortIds": ["${SHORT_ID}" ]
}
},
"sniffing": { "enabled": true, "destOverride": ["http", "tls"]}
}
],
"outbounds": [
{ "protocol": "freedom", "tag": "direct"},
{ "protocol": "blackhole", "tag": "block"}
]
}
EOF

xray run -test -config "$XRAY_CONFIG" || die "Xray 配置校验失败，未启动服务"
systemctl enable xray >/dev/null 2>&1 || true
systemctl restart xray || die "Xray 启动失败，用 journalctl -u xray 查看日志"
ok "Xray 已启动（REALITY 监听 ${REALITY_PORT}，dest=${DEST}）"

# =============================================================================
# 7. Hysteria2：应急线路（UDP 36712，自签证书 + salamander 混淆）
# =============================================================================
log "7/9 安装并配置 Hysteria2"
if ! command -v hysteria >/dev/null 2>&1; then
curl -fsSL https://get.hy2.sh/ | bash || die "Hysteria2 安装失败"
fi
mkdir -p "$HY2_DIR"

# 自签证书：CN/SAN 用选定的目标站域名（只是外观对齐，客户端用 insecure=1）
if [ ! -f "${HY2_DIR}/server.crt" ]; then
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
-keyout "${HY2_DIR}/server.key" -out "${HY2_DIR}/server.crt" \
-days 3650 -subj "/CN=${DEST}" -addext "subjectAltName=DNS:${DEST}" 2>/dev/null \
|| die "HY2 自签证书生成失败"
fi
if id hysteria >/dev/null 2>&1; then
chown hysteria:hysteria "${HY2_DIR}/server.crt" "${HY2_DIR}/server.key" || true
chmod 644 "${HY2_DIR}/server.crt"; chmod 600 "${HY2_DIR}/server.key"
fi

cat > "$HY2_CONFIG" <<EOF
listen::${HY2_PORT}

tls:
cert: ${HY2_DIR}/server.crt
key: ${HY2_DIR}/server.key

auth:
type: password
password: ${HY2_PASSWORD}

obfs:
type: salamander
salamander:
password: ${HY2_OBFS}

masquerade:
type: proxy
proxy:
url: https://${DEST}
rewriteHost: true
EOF

systemctl enable hysteria-server >/dev/null 2>&1 || true
systemctl restart hysteria-server || warn "Hysteria2 启动失败，用 journalctl -u hysteria-server 查看日志"
ok "Hysteria2 已配置（UDP ${HY2_PORT}，伪装 https://${DEST}）"

# =============================================================================
# 8. ufw 防火墙：默认拒绝，只放行必要端口
# =============================================================================
log "8/9 配置 ufw 防火墙"
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
ufw allow "${SSH_PORT}/tcp" comment 'SSH' >/dev/null
ufw allow "${REALITY_PORT}/tcp" comment 'REALITY' >/dev/null
ufw allow "${HY2_PORT}/udp" comment 'Hysteria2' >/dev/null
ufw --force enable >/dev/null
ok "ufw 已启用：放行 ${SSH_PORT}/tcp、${REALITY_PORT}/tcp、${HY2_PORT}/udp"

# =============================================================================
# 9. 保存凭据文件（600 权限）
# =============================================================================
log "9/9 保存凭据到 ${CREDS_FILE}"
cat > "$CREDS_FILE" <<EOF
# RakSmart 东京节点凭据（脚本生成于 $(date '+%Y-%m-%d %H:%M:%S %Z')，勿外传）
SERVER_IP=${SERVER_IP}
SSH_PORT=${SSH_PORT}
REALITY_PORT=${REALITY_PORT}
UUID_REALITY=${UUID_REALITY}
UUID_XHTTP=${UUID_XHTTP}
REALITY_PRIVATE_KEY=${REALITY_PRIV}
REALITY_PUBLIC_KEY=${REALITY_PUB}
SHORT_ID=${SHORT_ID}
REALITY_DEST=${DEST}
HY2_PORT=${HY2_PORT}
HY2_PASSWORD=${HY2_PASSWORD}
HY2_OBFS_PASSWORD=${HY2_OBFS}
EOF
chmod 600 "$CREDS_FILE"
ok "凭据已保存（chmod 600）"

# =============================================================================
# 汇总输出：分享链接 + 服务验证
# =============================================================================
VLESS_LINK="vless://${UUID_REALITY}@${SERVER_IP}:${REALITY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${DEST}&fp=chrome&pbk=${REALITY_PUB}&sid=${SHORT_ID}&type=tcp#RakSmart-REALITY"
HY2_LINK="hysteria2://${HY2_PASSWORD}@${SERVER_IP}:${HY2_PORT}?obfs=salamander&obfs-password=${HY2_OBFS}&insecure=1#RakSmart-HY2"

echo ""
echo "======================================================================"
echo " 配置完成汇总"
echo "======================================================================"
echo " 目标站 dest: ${DEST}"
echo " 凭据文件: ${CREDS_FILE}（含 XHTTP 预留 UUID，下次配 CDN 用）"
echo ""
echo "手机客户端导入下面这条："
echo "${VLESS_LINK}"
echo ""
echo ""
echo "${HY2_LINK}"
echo ""
echo "---------------------------- 服务状态 ----------------------------"
for svc in xray hysteria-server fail2ban unattended-upgrades; do
printf "%-20s %s\n" "$svc" "$(systemctl is-active $svc 2>/dev/null || echo unknown)"
done
echo ""
echo "---------------------------- 监听端口 ----------------------------"
ss -tulnp 2>/dev/null | grep -E ":(${SSH_PORT}|${REALITY_PORT}|${HY2_PORT})[[:space:]]" || \
warn "未看到预期监听端口，请用 ss -tulnp 全量检查"
echo ""
echo "======================================================================"
echo " 完成。提醒：节点链接不要外发；SSH 密码登录仍保留，VNC 是最后入口。"
echo "======================================================================"
