"""Probe real login error paths (dead anisette server, fake Apple ID)."""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time

ENGINE = sys.argv[1]
tmp = tempfile.mkdtemp(prefix="hoshino-login-probe-")
env = dict(os.environ)
env["HOSHINO_ENGINE_DATA_DIR"] = tmp
p = subprocess.Popen([ENGINE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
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


def call(rid, method, params, timeout=200):
    p.stdin.write(json.dumps({"id": rid, "method": method, "params": params}) + "\n")
    p.stdin.flush()
    end = time.time() + timeout
    with cv:
        while rid not in resp:
            left = end - time.time()
            if left <= 0:
                return None
            cv.wait(left)
        return resp.pop(rid)


t0 = time.time()
r = call(1, "login", {"email": "hoshino.test.0000@example.com", "password": "WrongPass123!", "anisetteUrl": "https://bad.invalid"})
print("=== dead anisette server ===")
print("elapsed %.1fs" % (time.time() - t0))
print(json.dumps(r, ensure_ascii=False, indent=1)[:1600])

t0 = time.time()
r = call(2, "login", {"email": "hoshino.test.0000@example.com", "password": "WrongPass123!", "anisetteUrl": "https://ani3.stikstore.app"})
print("=== real anisette + fake Apple ID ===")
print("elapsed %.1fs" % (time.time() - t0))
print(json.dumps(r, ensure_ascii=False, indent=1)[:2500])

print("=== log lines (last 10) ===")
for l in logs[-10:]:
    print(" ", l.get("level"), l.get("message", "")[:170].replace("\n", " | "))
p.stdin.close()
try:
    p.wait(timeout=5)
except Exception:
    p.kill()
