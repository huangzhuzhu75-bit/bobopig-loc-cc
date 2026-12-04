#!/usr/bin/env bash
# ============================================================================
# altare-pi.sh — 在 Altare 免费沙盒上装 Pi + OpenRouter（试跑 24/7 AI bot）
# 做什么：
#   1) 用官方安装脚本装 Pi（pi.dev/install.sh）
#   2) 写好默认配置：provider=openrouter，默认模型 nvidia/nemotron-3-ultra-550b-a55b:free
#   3) 让你自己在服务器上粘贴 OpenRouter API key（写入 ~/.pi/agent/auth.json，权限 600）
#   4) 自动冒烟测试一句，确认能通
# 注意：key 只在服务器上输入，不要发到任何聊天里。
# ============================================================================
set -eu

export PATH="$HOME/.pi/agent/bin:$PATH"

if ! command -v pi >/dev/null 2>&1; then
  echo "[altare-pi] 正在安装 Pi……"
  curl -fsSL https://pi.dev/install.sh | sh
  export PATH="$HOME/.pi/agent/bin:$PATH"
fi
PI="$(command -v pi)"
echo "[altare-pi] Pi 已安装：$($PI --version 2>/dev/null || echo '(version 未知)')  路径：$PI"

mkdir -p "$HOME/.pi/agent"

if [ -f "$HOME/.pi/agent/settings.json" ]; then
  cp -a "$HOME/.pi/agent/settings.json" "$HOME/.pi/agent/settings.json.bak-$(date +%Y%m%d-%H%M%S)"
  echo "[altare-pi] 已有 settings.json，已备份，将写入默认配置。"
fi
cat > "$HOME/.pi/agent/settings.json" <<'EOF'
{
  "$schema": "https://pi.dev/schemas/settings.schema.json",
  "defaultProvider": "openrouter",
  "defaultModel": "nvidia/nemotron-3-ultra-550b-a55b:free"
}
EOF
echo "[altare-pi] settings.json 已写入（默认模型 nvidia/nemotron-3-ultra-550b-a55b:free）。"

echo ""
echo "现在粘贴你的 OpenRouter API key（输入不回显，粘完按回车）："
read -r -s OPENROUTER_KEY
echo ""
[ -n "$OPENROUTER_KEY" ] || { echo "[altare-pi] key 是空的，已退出，重新跑一次脚本即可。"; exit 1; }

python3 - "$OPENROUTER_KEY" <<'PYEOF'
import json, os, sys
path = os.path.expanduser("~/.pi/agent/auth.json")
data = {}
if os.path.exists(path):
    try:
        data = json.load(open(path))
    except Exception:
        data = {}
data["openrouter"] = {"type": "api_key", "key": sys.argv[1]}
with open(path, "w") as f:
    json.dump(data, f, indent=2)
os.chmod(path, 0o600)
print("[altare-pi] auth.json 已写入（权限 600）。")
PYEOF

echo "[altare-pi] 冒烟测试（用免费模型问一句）……"
OUT="$($PI -p '只回复 pong 这四个字母，不要别的' </dev/null 2>&1 || true)"
echo "----------------------------------------------------------------------"
echo "$OUT" | tail -5
echo "----------------------------------------------------------------------"
echo "看到 pong 就是通了。这台机器可以开始 24/7 试跑了。"
echo "以后用法示例： pi -p '你的问题' </dev/null"
