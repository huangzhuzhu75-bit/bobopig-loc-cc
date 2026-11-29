#!/usr/bin/env python3
# URnetwork 日本提供者出口筛选（在 RakSmart 服务器上运行）
# 免费层只许 1 个活动代理，本脚本逐个轮换：删当前 -> 按提供者新建 -> 测出口。
# 最后自动恢复为最初的 Inzai 提供者。API key 从 /root/urnetwork-api.env 读。
import json, subprocess, sys, time, urllib.request, urllib.error

ENV_FILE = "/root/urnetwork-api.env"
API = "https://api.bringyour.com"

PROVIDERS = [
    ("Sapporo",  "01a1fb9d-0e54-572a-3b98-3efeb5d54355"),
    ("Kano",     "01996512-a531-4a9f-a863-f2ae492e16a2"),
    ("JP-A",     "01a19191-f7a6-c70e-395c-61786c5ba76b"),
    ("Tokyo-A",  "01a22153-92aa-53c5-ca44-f7033d6bb25a"),
    ("Yagisawa", "01a0908e-9635-ce26-14df-9c2498ca0dd8"),
    ("Tokyo-B",  "01a1ea18-c726-a0f0-de58-5771832a8321"),
    ("JP-B",     "01a1bd6c-8858-49b3-23c5-4fc05b0f0218"),
    ("Inzai-B",  "01a201d2-601e-adc7-7253-2a563342c8bc"),
]
ORIGINAL = ("Inzai-orig", "01a17807-b7dd-b16b-7e21-0ec26ec54148")

def load_key():
    for line in open(ENV_FILE):
        line = line.strip()
        if line.startswith("UR_API_KEY="):
            return line.split("=", 1)[1].strip()
    raise SystemExit("urnetwork-api.env 里没有 UR_API_KEY")

KEY = load_key()

def api(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(API + path, data=data, method=method,
        headers={"Authorization": f"Bearer {KEY}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        try:
            return json.loads(e.read().decode())
        except Exception:
            return {"error": {"message": f"HTTP {e.code}"}}
    except Exception as e:
        return {"error": {"message": str(e)[:200]}}

def current_client_id():
    b = api("GET", "/network/proxies")
    clients = b.get("clients", []) if isinstance(b, dict) else []
    return clients[0].get("client_id") if clients else None

def remove_current():
    cid = current_client_id()
    if cid:
        api("POST", "/network/remove-client", {"client_id": cid})
        time.sleep(3)

def create_pinned(provider_id, label):
    body = {"description": f"screen-{label}", "device_spec": "curl",
            "proxy_config": {"initial_device_state": {"location": {"connect_location_id": {"client_id": provider_id}}}}}
    for attempt in range(3):
        b = api("POST", "/network/auth-client", body)
        err = (b or {}).get("error") if isinstance(b, dict) else {"message": "bad response"}
        if not err:
            return True, ""
        time.sleep(10)
    return False, json.dumps(err, ensure_ascii=False)[:200]

def endpoint():
    for _ in range(6):
        b = api("GET", "/network/proxies")
        clients = b.get("clients", []) if isinstance(b, dict) else []
        if clients:
            pc = clients[0].get("proxy_client") or {}
            if pc.get("auth_token"):
                return pc["proxy_host"], pc["socks_proxy_port"], pc["auth_token"]
        time.sleep(5)
    return None

def test_exit(host, port, token):
    url = "http://ip-api.com/json/?fields=query,country,city,isp,as,proxy,hosting"
    proxy = f"{token}:x@{host}:{port}"
    for _ in range(6):
        p = subprocess.run(["curl", "-s", "--max-time", "25", "--socks5-hostname", proxy, url],
                           capture_output=True, text=True)
        try:
            return json.loads(p.stdout)
        except Exception:
            time.sleep(5)
    return None

def main():
    print("=== URnetwork 日本提供者出口筛选 ===", flush=True)
    rows = []
    for label, pid in PROVIDERS:
        print(f"--- {label} ({pid[:8]}) 处理中...", flush=True)
        remove_current()
        ok, err = create_pinned(pid, label)
        if not ok:
            print(f"[{label}] 新建失败：{err}", flush=True)
            rows.append((label, "create failed"))
            continue
        ep = endpoint()
        if not ep:
            print(f"[{label}] 拿不到代理端点", flush=True)
            rows.append((label, "no endpoint"))
            continue
        r = test_exit(*ep)
        if not r:
            print(f"[{label}] 出口测试超时（提供者可能不在线）", flush=True)
            rows.append((label, "test timeout"))
            continue
        line = (f"[{label}] exit={r.get('query')} | {r.get('country')}/{r.get('city')} | "
                f"isp={r.get('isp')} | as={r.get('as')} | proxy={r.get('proxy')} hosting={r.get('hosting')}")
        print(line, flush=True)
        rows.append((label, json.dumps(r, ensure_ascii=False)))
    print("--- 恢复原始 Inzai 提供者...", flush=True)
    remove_current()
    ok, err = create_pinned(ORIGINAL[1], ORIGINAL[0])
    print("恢复结果：", "OK" if ok else f"失败 {err}", flush=True)
    print("=== 筛选完成，汇总 ===", flush=True)
    for label, res in rows:
        print(label, "=>", res, flush=True)

if __name__ == "__main__":
    main()
