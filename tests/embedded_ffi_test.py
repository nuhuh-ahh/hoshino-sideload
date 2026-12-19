#!/usr/bin/env python3
"""Test the embedded engine C ABI (engine/src/ffi.rs) through the shared library.

Usage:
  python tests/embedded_ffi_test.py <path-to-hoshino_engine.dll> [pairing.plist]

The DLL is produced by `cargo build --release` on Windows (cdylib target); the
same FFI symbols are linked statically into Hoshino Mobile on iOS.
"""
import ctypes
import json
import os
import shutil
import sys
import tempfile
import threading
import time

SINK = ctypes.CFUNCTYPE(None, ctypes.c_char_p)

lines = []
cond = threading.Condition()


def sink(raw: bytes) -> None:
    text = raw.decode("utf-8", "replace")
    with cond:
        lines.append(text)
        cond.notify_all()


def wait_for(pred, timeout=10.0):
    end = time.time() + timeout
    with cond:
        while True:
            for i, raw in enumerate(lines):
                try:
                    obj = json.loads(raw)
                except Exception:
                    continue
                if pred(obj):
                    lines.pop(i)
                    return obj
            left = end - time.time()
            if left <= 0:
                return None
            cond.wait(left)


class Core:
    def __init__(self, lib_path: str, data_dir: str):
        self.lib = ctypes.CDLL(lib_path)
        self.lib.hoshino_core_version.restype = ctypes.c_char_p
        self.lib.hoshino_core_init.argtypes = [ctypes.c_char_p, SINK]
        self.lib.hoshino_core_init.restype = ctypes.c_int
        self.lib.hoshino_core_call.argtypes = [ctypes.c_char_p]
        self.lib.hoshino_core_call.restype = ctypes.c_int
        self.cb = SINK(sink)
        self.next_id = 1
        rc = self.lib.hoshino_core_init(data_dir.encode(), self.cb)
        assert rc == 0, f"init rc={rc}"
        ready = wait_for(lambda o: o.get("event") == "ready")
        assert ready and ready.get("embedded") is True, f"no ready event: {lines}"
        self.version = self.lib.hoshino_core_version().decode()

    def call(self, method, params=None, timeout=15.0):
        rid = self.next_id
        self.next_id += 1
        req = json.dumps({"id": rid, "method": method, "params": params or {}})
        rc = self.lib.hoshino_core_call(req.encode())
        assert rc == 0, f"call rc={rc}"
        return wait_for(lambda o: o.get("id") == rid, timeout)


passed = 0
failed = 0


def check(name, cond_, detail=""):
    global passed, failed
    if cond_:
        passed += 1
        print(f"PASS  {name}" + (f"  -- {detail}" if detail else ""))
    else:
        failed += 1
        print(f"FAIL  {name}" + (f"  -- {detail}" if detail else ""))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    lib_path = os.path.abspath(sys.argv[1])
    pairing = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else ""
    data_dir = tempfile.mkdtemp(prefix="hoshino-ffi-")
    try:
        core = Core(lib_path, data_dir)
        check("ffi: version", bool(core.version), core.version)

        r = core.call("engine_info")
        res = (r or {}).get("result", {})
        check("ffi: engine_info ok", bool(r and r.get("ok")), str(r)[:120])
        check("ffi: engine_info reports PC mode", res.get("onDevice") is False, str(res.get("onDevice")))

        r = core.call("ondevice_status")
        res = (r or {}).get("result", {})
        check("ffi: ondevice_status inactive before init", res.get("active") is False)
        check("ffi: ondevice_status includes VPN profile", "Endpoint = 127.0.0.1:51820" in (res.get("vpnConfig") or ""))

        r = core.call("ondevice_init", {"pairingPath": os.path.join(data_dir, "missing.plist")})
        check("ffi: ondevice_init missing pairing fails", bool(r and r.get("ok") is False), str(r)[:100])

        if pairing:
            r = core.call("ondevice_init", {"pairingPath": pairing, "startVpn": True})
            res = (r or {}).get("result", {})
            check("ffi: ondevice_init ok", bool(r and r.get("ok")), str(r)[:160])
            check("ffi: ondevice_init udid", len(res.get("udid", "")) > 10, res.get("udid", ""))
            check("ffi: ondevice_init tunnel ip", res.get("deviceIp") == "10.7.0.1", res.get("deviceIp", ""))
            check("ffi: ondevice_init vpn responder running", res.get("vpnRunning") is True, str(res.get("vpnRunning")))

            r = core.call("engine_info")
            res = (r or {}).get("result", {})
            check("ffi: engine_info reports on-device mode", res.get("onDevice") is True)

            r = core.call("ondevice_status")
            res = (r or {}).get("result", {})
            check("ffi: ondevice_status active", res.get("active") is True and res.get("vpnRunning") is True)

            r = core.call("pairing_generate", {"udid": res.get("udid", "")})
            check("ffi: pairing_generate blocked on device", bool(r and r.get("ok") is False and r.get("kind") == "not_supported"), str(r)[:120])

            r = core.call("list_devices", timeout=20)
            res = (r or {}).get("result", {})
            devs = res.get("devices") or []
            check("ffi: list_devices returns local device", bool(r and r.get("ok")) and len(devs) == 1 and devs[0].get("connectionType") == "OnDevice", str(devs)[:160])
        else:
            print("SKIP  pairing-dependent checks (no pairing file argument)")
        print("-" * 60)
        print(f"RESULT: {'ALL PASS' if failed == 0 else str(failed) + ' FAILED'} ({passed} checks)")
        sys.exit(0 if failed == 0 else 1)
    finally:
        shutil.rmtree(data_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
