"""Probe the v1.1 engine features: teams, pairing status/generate/place, mobile_provision."""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time

ENGINE = sys.argv[1]
MODE = sys.argv[2] if len(sys.argv) > 2 else "real"
tmp = tempfile.mkdtemp(prefix="hoshino-pairing-probe-")
env = dict(os.environ)
env["HOSHINO_ENGINE_DATA_DIR"] = tmp
args = [ENGINE] + (["--mock"] if MODE == "mock" else [])
p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                     text=True, encoding="utf-8", env=env, bufsize=1)
resp = {}
cv = threading.Condition()
logs = []


def reader():
    for line in p.stdout:
        try:
            m = json.loads(line)
        except Exception:
            continue
        with cv:
            if "id" in m:
                resp[m["id"]] = m
            elif m.get("event") == "log":
                logs.append(m)
            cv.notify_all()


threading.Thread(target=reader, daemon=True).start()
rid = 0


def call(method, params=None, timeout=120):
    global rid
    rid += 1
    my = rid
    p.stdin.write(json.dumps({"id": my, "method": method, "params": params or {}}) + "\n")
    p.stdin.flush()
    end = time.time() + timeout
    with cv:
        while my not in resp:
            left = end - time.time()
            if left <= 0:
                return {"ok": False, "error": "timeout", "kind": "timeout"}
            cv.wait(left)
        return resp.pop(my)


def show(title, r, limit=1800):
    print(f"=== {title} ===")
    s = json.dumps(r, ensure_ascii=False)
    print(s[:limit])


r = call("list_devices", timeout=25)
devs = r["result"]["devices"] if r.get("ok") else []
print("devices:", [(d["udid"], d["name"], d["productVersion"], d["trusted"]) for d in devs])

if MODE == "mock":
    r = call("login", {"email": "aikiyo@test.dev", "password": "secret", "anisetteUrl": "https://ani3.stikstore.app"})
    # mock login needs 2FA
    if not r.get("ok"):
        print("login result:", json.dumps(r, ensure_ascii=False)[:200])

if devs:
    udid = devs[0]["udid"]
    r = call("pairing_status", {"udid": udid}, timeout=60)
    show("pairing_status", r, 2500)
    r = call("pairing_generate", {"udid": udid}, timeout=90)
    show("pairing_generate", r, 600)
    if r.get("ok"):
        path = r["result"].get("path")
        if path and os.path.exists(path):
            print("pairing file size on disk:", os.path.getsize(path))
    r = call("pairing_status", {"udid": udid}, timeout=60)
    show("pairing_status (after generate)", {"ok": r.get("ok"), "result": {"cachedRppairing": r.get("result", {}).get("cachedRppairing")}})

print("=== logs (last 8) ===")
for l in logs[-8:]:
    print(" ", l.get("level"), l.get("message", "")[:180].replace("\n", " | "))
p.stdin.close()
try:
    p.wait(timeout=5)
except Exception:
    p.kill()
