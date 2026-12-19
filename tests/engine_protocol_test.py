"""Protocol tests for hoshino-engine.

Usage: python engine_protocol_test.py <path-to-engine.exe> [--mock-only|--real-only]
"""
import json
import os
import queue
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

ENGINE = sys.argv[1]
MODE = sys.argv[2] if len(sys.argv) > 2 else "all"

RESULTS = []


def check(name, ok, detail=""):
    RESULTS.append((name, ok, detail))
    print(("PASS  " if ok else "FAIL  ") + name + (f"  -- {detail}" if detail else ""))


class Engine:
    def __init__(self, extra_args, data_dir):
        env = dict(os.environ)
        env["HOSHINO_ENGINE_DATA_DIR"] = data_dir
        self.p = subprocess.Popen(
            [ENGINE] + extra_args,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            env=env,
            bufsize=1,
        )
        self.events = []
        self.responses = {}
        self.cv = threading.Condition()
        self.next_id = 0
        threading.Thread(target=self._reader, daemon=True).start()
        threading.Thread(target=self._stderr, daemon=True).start()

    def _stderr(self):
        for line in self.p.stderr:
            sys.stderr.write("[engine stderr] " + line)

    def _reader(self):
        for line in self.p.stdout:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except Exception:
                sys.stderr.write("[non-json] " + line + "\n")
                continue
            with self.cv:
                if "id" in msg:
                    self.responses[msg["id"]] = msg
                else:
                    self.events.append(msg)
                self.cv.notify_all()

    def send(self, method, params=None):
        self.next_id += 1
        rid = self.next_id
        payload = json.dumps({"id": rid, "method": method, "params": params or {}})
        self.p.stdin.write(payload + "\n")
        self.p.stdin.flush()
        return rid

    def wait_response(self, rid, timeout=20):
        end = time.time() + timeout
        with self.cv:
            while rid not in self.responses:
                left = end - time.time()
                if left <= 0:
                    return None
                self.cv.wait(left)
            return self.responses.pop(rid)

    def call(self, method, params=None, timeout=20):
        return self.wait_response(self.send(method, params), timeout)

    def wait_event(self, name, timeout=15, predicate=None, after=0):
        end = time.time() + timeout
        with self.cv:
            while True:
                for e in self.events[after:]:
                    if e.get("event") == name and (predicate is None or predicate(e)):
                        return e
                left = end - time.time()
                if left <= 0:
                    return None
                self.cv.wait(left)

    def event_count(self, name):
        with self.cv:
            return sum(1 for e in self.events if e.get("event") == name)

    def close(self):
        try:
            self.p.stdin.close()
        except Exception:
            pass
        try:
            self.p.wait(timeout=5)
        except Exception:
            self.p.kill()


def make_ipa(path, bundle_id="com.test.demo", name="Demo App", version="2.3.1"):
    info = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>{bundle_id}</string>
<key>CFBundleDisplayName</key><string>{name}</string>
<key>CFBundleShortVersionString</key><string>{version}</string>
<key>CFBundleVersion</key><string>42</string>
<key>MinimumOSVersion</key><string>16.0</string>
</dict></plist>"""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("Payload/Demo.app/Info.plist", info)
        z.writestr("Payload/Demo.app/AppIcon60x60@2x.png", b"\x89PNG\r\n\x1a\n" + b"0" * 100)
        z.writestr("Payload/Demo.app/Demo", b"binary")


def run_mock(tmp):
    print("=== MOCK ENGINE ===")
    eng = Engine(["--mock"], os.path.join(tmp, "engine-mock"))
    ready = eng.wait_event("ready", 15)
    check("mock: ready event", ready is not None and ready.get("mock") is True, str(ready))

    r = eng.call("engine_info")
    check("mock: engine_info", r and r["ok"] and r["result"]["mock"] is True, str(r and r.get("result")))

    r = eng.call("list_devices")
    devs = r["result"]["devices"] if r and r["ok"] else []
    check("mock: list_devices returns 1 device", len(devs) == 1 and devs[0]["name"] == "iPhone của Aikiyo", str(devs[:1]))

    # install before login must fail with not_logged_in
    ipa = os.path.join(tmp, "Demo App.ipa")
    make_ipa(ipa)
    r = eng.call("install_ipa", {"udid": devs[0]["udid"], "path": ipa})
    check("mock: install without login -> not_logged_in", r and not r["ok"] and r["kind"] == "not_logged_in", str(r))

    # login with 2FA: wrong code then right code
    rid = eng.send("login", {"email": "aikiyo@test.dev", "password": "secret", "anisetteUrl": "https://ani3.stikstore.app"})
    ev = eng.wait_event("two_factor", 10)
    check("mock: 2FA event emitted", ev is not None, str(ev and ev["params"]["numbers"]))
    r = eng.call("two_factor_response", {"action": "submit_code", "code": "000000"})
    check("mock: two_factor_response accepted", r and r["ok"], str(r))
    ev2 = eng.wait_event("two_factor", 10, predicate=lambda e: e["params"].get("lastError"), after=eng.event_count("two_factor") - 1 if eng.event_count("two_factor") else 0)
    # after sending wrong code, a new two_factor event with lastError should arrive
    if ev2 is None:
        ev2 = eng.wait_event("two_factor", 5, predicate=lambda e: bool(e["params"].get("lastError")))
    check("mock: wrong code triggers retry with lastError", ev2 is not None, str(ev2 and ev2["params"].get("lastError")))
    r = eng.call("two_factor_response", {"action": "submit_code", "code": "123456"})
    resp = eng.wait_response(rid, 15)
    check("mock: login succeeds with 123456", resp and resp["ok"] and resp["result"]["email"] == "aikiyo@test.dev", str(resp and resp.get("result")))
    check("mock: team info returned", resp and resp["ok"] and resp["result"]["teamId"] == "ABCDE12345")

    r = eng.call("account_info")
    check("mock: account_info loggedIn", r and r["ok"] and r["result"]["loggedIn"] is True)

    # multi-team
    teams = r["result"].get("teams", []) if r and r["ok"] else []
    check("mock: account has 2 teams", len(teams) == 2 and teams[0]["teamId"] == "ABCDE12345", str([t.get("teamId") for t in teams]))
    r = eng.call("select_team", {"teamId": "HOSHINO999"})
    check("mock: select_team ok", r and r["ok"] and r["result"]["teamId"] == "HOSHINO999" and r["result"]["teamName"] == "Hoshino Studio", str(r))
    r = eng.call("account_info")
    check("mock: account_info reflects selected team", r and r["ok"] and r["result"]["teamId"] == "HOSHINO999")
    r = eng.call("select_team", {"teamId": "NOPE"})
    check("mock: select_team unknown -> error", r and not r["ok"])
    eng.call("select_team", {"teamId": "ABCDE12345"})

    # pairing
    r = eng.call("pairing_status", {"udid": devs[0]["udid"]})
    papps = r["result"]["apps"] if r and r["ok"] else []
    check("mock: pairing_status lists 3 apps", len(papps) == 3 and any(a["name"] == "SideStore" and a["placed"] is False for a in papps) and any(a["isMobile"] for a in papps), str([(a["name"], a["placed"]) for a in papps]))
    r = eng.call("pairing_place", {"udid": devs[0]["udid"]})
    check("mock: pairing_place ok", r and r["ok"] and len(r["result"]["placed"]) == 2 and all(p["ok"] for p in r["result"]["placed"]), str(r))
    r = eng.call("pairing_generate", {"udid": devs[0]["udid"]})
    check("mock: pairing_generate ok", r and r["ok"] and r["result"]["hasRppairing"] is True and r["result"]["size"] > 0)
    r = eng.call("pairing_export", {"udid": devs[0]["udid"], "dest": os.path.join(tmp, "pairing_out.plist")})
    check("mock: pairing_export ok", r and r["ok"] and r["result"]["path"].endswith("pairing_out.plist"))
    r = eng.call("mobile_provision", {"udid": devs[0]["udid"], "url": "http://192.168.1.5:8765", "token": "abc"})
    check("mock: mobile_provision ok", r and r["ok"] and r["result"]["bundleId"].startswith("com.hoshino.mobile"), str(r))

    r = eng.call("list_certs")
    check("mock: list_certs", r and r["ok"] and len(r["result"]["certs"]) == 2, str(r and len(r.get("result", {}).get("certs", []))))

    r = eng.call("list_app_ids")
    check("mock: list_app_ids", r and r["ok"] and len(r["result"]["appIds"]) == 3 and r["result"]["maxQuantity"] == 10)

    r = eng.call("check_anisette", {"url": "ani3.stikstore.app"})
    check("mock: check_anisette ok", r and r["ok"] and r["result"]["ok"] is True)
    r = eng.call("check_anisette", {"url": "bad.invalid"})
    check("mock: check_anisette bad host fails", r and r["ok"] and r["result"]["ok"] is False)

    r = eng.call("inspect_ipa", {"path": ipa})
    check("mock: inspect_ipa", r and r["ok"] and r["result"]["name"] == "Demo App", str(r and r.get("result")))

    # install with progress events
    before = eng.event_count("progress")
    rid = eng.send("install_ipa", {"udid": devs[0]["udid"], "path": ipa})
    resp = eng.wait_response(rid, 20)
    ok = resp and resp["ok"]
    res = resp["result"] if ok else {}
    check("mock: install_ipa succeeds", ok and res.get("bundleId") == "com.example.demo-app.ABCDE12345", str(res.get("bundleId")))
    check("mock: install returns expiresAt", bool(res.get("expiresAt")), str(res.get("expiresAt")))
    with eng.cv:
        prog = [e for e in eng.events[before:] if e.get("event") == "progress"]
    phases = {e["phase"] for e in prog}
    check("mock: progress events cover sign/upload/installing/done", {"sign", "upload", "installing", "done"} <= phases, str(sorted(phases)))

    r = eng.call("list_installed_apps", {"udid": devs[0]["udid"]})
    ids = [a["bundleId"] for a in r["result"]["apps"]] if r and r["ok"] else []
    check("mock: installed list contains new app", "com.example.demo-app.ABCDE12345" in ids, str(ids))

    r = eng.call("uninstall_app", {"udid": devs[0]["udid"], "bundleId": "com.example.demo-app.ABCDE12345"})
    check("mock: uninstall_app ok", r and r["ok"])
    r = eng.call("list_installed_apps", {"udid": devs[0]["udid"]})
    ids = [a["bundleId"] for a in r["result"]["apps"]] if r and r["ok"] else []
    check("mock: app removed after uninstall", "com.example.demo-app.ABCDE12345" not in ids)

    # max certs flow
    ipa_mc = os.path.join(tmp, "maxcerts-tool.ipa")
    make_ipa(ipa_mc, bundle_id="com.test.maxcerts", name="MaxCerts Tool")
    rid = eng.send("install_ipa", {"udid": devs[0]["udid"], "path": ipa_mc})
    ev = eng.wait_event("max_certs", 10)
    check("mock: max_certs event emitted", ev is not None and len(ev["certs"]) == 3, str(ev and len(ev["certs"])))
    r = eng.call("max_certs_response", {"serials": ["AAAA1111"]})
    check("mock: max_certs_response accepted", r and r["ok"])
    resp = eng.wait_response(rid, 15)
    check("mock: install continues after cert revocation", resp and resp["ok"], str(resp and resp.get("result", {}).get("bundleId")))

    # failure path
    ipa_fail = os.path.join(tmp, "failinstall-app.ipa")
    make_ipa(ipa_fail, bundle_id="com.test.failinstall", name="Fail App")
    r = eng.call("install_ipa", {"udid": devs[0]["udid"], "path": ipa_fail}, timeout=20)
    check("mock: failing install returns error", r and not r["ok"] and "ApplicationVerificationFailed" in r["error"], str(r and r.get("error")))

    r = eng.call("unknown_method_xyz")
    check("mock: unknown method error", r and not r["ok"] and r["kind"] == "unknown_method")

    r = eng.call("logout")
    check("mock: logout ok", r and r["ok"])
    r = eng.call("account_info")
    check("mock: account_info logged out", r and r["ok"] and r["result"]["loggedIn"] is False)

    eng.close()


def run_real(tmp):
    print("=== REAL ENGINE ===")
    eng = Engine([], os.path.join(tmp, "engine-real"))
    ready = eng.wait_event("ready", 20)
    check("real: ready event", ready is not None and ready.get("mock") is False, str(ready))

    r = eng.call("engine_info")
    check("real: engine_info usbmuxdOk", r and r["ok"] and r["result"]["mock"] is False and r["result"]["usbmuxdOk"] is True, str(r and r.get("result")))

    r = eng.call("list_devices", timeout=20)
    devs = r["result"]["devices"] if r and r["ok"] else None
    check("real: list_devices works (0 devices expected without iPhone)", r and r["ok"] and isinstance(devs, list), f"devices={devs}")

    ipa = os.path.join(tmp, "Real Demo.ipa")
    make_ipa(ipa, bundle_id="com.real.demo", name="Real Demo", version="3.0")
    r = eng.call("inspect_ipa", {"path": ipa})
    res = r["result"] if r and r["ok"] else {}
    check("real: inspect_ipa reads Info.plist from zip",
          res.get("bundleId") == "com.real.demo" and res.get("name") == "Real Demo" and res.get("version") == "3.0" and res.get("build") == "42" and res.get("minOs") == "16.0",
          str(res))
    check("real: inspect_ipa extracts icon", bool(res.get("iconBase64")), f"len={len(res.get('iconBase64') or '')}")

    bad = os.path.join(tmp, "not-an-ipa.ipa")
    with open(bad, "wb") as f:
        f.write(b"this is not a zip")
    r = eng.call("inspect_ipa", {"path": bad})
    check("real: inspect_ipa rejects non-zip", r and not r["ok"] and r["kind"] == "invalid_ipa", str(r and r.get("error")))

    r = eng.call("install_ipa", {"udid": "nope", "path": ipa})
    check("real: install without login -> not_logged_in", r and not r["ok"] and r["kind"] == "not_logged_in", str(r))

    r = eng.call("check_anisette", {"url": "ani3.stikstore.app"}, timeout=25)
    res = r["result"] if r and r["ok"] else {}
    check("real: check_anisette stikstore", res.get("ok") is True and res.get("status") == 200, str(res))

    r = eng.call("check_anisette", {"url": "new.ani.sidestore.io"}, timeout=25)
    res = r["result"] if r and r["ok"] else {}
    check("real: check_anisette sidestore (reachable or reported down)", r and r["ok"] and isinstance(res.get("ok"), bool), str(res))

    r = eng.call("list_installed_apps", {"udid": "00000000-0000000000000000"})
    check("real: list_installed_apps for missing device -> error", r and not r["ok"] and r["kind"] in ("no_device", "device_coms", "usbmuxd"), str(r and (r.get("kind"), r.get("error", "")[:120])))

    eng.close()


def main():
    tmp = tempfile.mkdtemp(prefix="hoshino-engine-test-")
    print("temp:", tmp)
    if MODE in ("all", "mock"):
        run_mock(tmp)
    if MODE in ("all", "real"):
        run_real(tmp)
    failed = [r for r in RESULTS if not r[1]]
    print("-" * 60)
    print(f"RESULT: {'ALL PASS' if not failed else str(len(failed)) + ' FAILED'} ({len(RESULTS)} checks)")
    sys.exit(0 if not failed else 2)


if __name__ == "__main__":
    main()
