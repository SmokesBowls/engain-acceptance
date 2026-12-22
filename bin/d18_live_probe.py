#!/usr/bin/env python3
"""D18 live probe against the isolated runtime (8790) only.

  refusals   unsigned / forged client / wrong secret / stale / self-declared tier, each with
             the runtime state compared before and after
  replay     one valid signed load, then the same bytes and headers again
Writes the reference scene document to audit/d18_scene_doc.json for the Godot probe.
Run from the scratch tree:  PYTHONPATH=. python3 <this file> refusals|replay
"""
from __future__ import annotations

import json
import secrets
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

from tier1.engainos.authority.local_signed_transport import signed_headers

RUNTIME = "http://127.0.0.1:8790"
SCENES = "http://127.0.0.1:8785"
SCENE_ID = "scene.book001.003_first_contact.scene001"
ACCEPTANCE = Path("/mnt/data-drive/engain_acceptance")
CLIENT = "acceptance-scene-loader"
KEY = ACCEPTANCE / "authority/scene_load/transport/8080-load" / f"{CLIENT}.key"


def _http(method: str, url: str, body: bytes | None = None, headers: dict | None = None) -> tuple[int, dict]:
    req = urllib.request.Request(url, data=body, method=method, headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def state() -> tuple:
    snap = _http("GET", f"{RUNTIME}/snapshot")[1]
    snap = snap.get("payload", snap)  # the live /snapshot is a protocol envelope
    if not isinstance(snap.get("scene_activation"), dict):
        raise SystemExit("probe cannot see the runtime's scene_activation; refusing to report 'unchanged'")
    scene = snap.get("scene") or {}
    return (snap.get("scene_id"), scene.get("source_scene_id"), json.dumps(snap.get("scene_activation"), sort_keys=True))


def scene_body(**extra) -> bytes:
    packet = _http("GET", f"{SCENES}/load_scene?scene_id={SCENE_ID}")[1]["data"]
    (ACCEPTANCE / "audit/d18_scene_doc.json").write_text(json.dumps(packet))
    return json.dumps({"scene": packet, "reality_mode": "DRAFT", "source_system": "d18_live_probe", **extra}).encode()


def main(mode: str) -> int:
    secret = bytes.fromhex(KEY.read_text().strip())
    sign = lambda body, **kw: signed_headers(CLIENT, secret, "POST", "/scene/load", body, **kw)
    body = scene_body()
    if mode == "refusals":
        cases = {
            "unsigned": (body, {}),
            "unknown_client": (body, signed_headers("not-in-policy", secrets.token_bytes(32), "POST", "/scene/load", body)),
            "wrong_secret": (body, signed_headers(CLIENT, secrets.token_bytes(32), "POST", "/scene/load", body)),
            "stale_timestamp": (body, sign(body, now=time.time() - 120)),
            "self_declared_tier_3": (scene_body(actor_authority_tier=3), sign(scene_body(actor_authority_tier=3))),
            "self_declared_actor": (scene_body(actor_id="dragon"), sign(scene_body(actor_id="dragon"))),
        }
        ok = True
        for name, (b, h) in cases.items():
            before = state()
            code, resp = _http("POST", f"{RUNTIME}/scene/load", b, h)
            unchanged = state() == before
            ok &= code in (400, 401, 403) and unchanged
            print(f"{name:22} {code} unchanged={unchanged} reason={resp.get('reason')!r}")
        print("state:", state())
        return 0 if ok else 1
    if mode == "replay":
        headers = sign(body)
        code, resp = _http("POST", f"{RUNTIME}/scene/load", body, headers)
        print("first   ", code, resp.get("status"), resp.get("loaded_by"))
        before = state()
        code2, resp2 = _http("POST", f"{RUNTIME}/scene/load", body, headers)
        unchanged = state() == before
        print("replayed", code2, f"unchanged={unchanged}", repr(resp2.get("reason")))
        return 0 if code == 200 and code2 == 401 and unchanged else 1
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
