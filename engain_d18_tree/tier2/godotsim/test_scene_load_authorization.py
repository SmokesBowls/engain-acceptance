"""D18: POST /scene/load is authorized by a signed client the server policy assigns 'load'.

The actor and tier come only from that policy. Unsigned, forged, replayed, stale,
unassigned and self-escalating requests are refused and leave the runtime unchanged.
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import secrets
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

from tier1.engainos.aproom import canon
from tier1.engainos.authority.local_signed_transport import (
    DEFAULT_POLICY_PATH, ClientAssignment, SignedRequestVerifier, load_client_policy, signed_headers,
)
from tier2.godotsim import scene_load_authorization as sla
from tier2.godotsim.http_handlers import RuntimeHTTPHandler
from tier2.godotsim.runtime_core import EngAInRuntime

LOADER, FINALIZER, OBSERVER = "acceptance-scene-loader", "acceptance-finalizer", "acceptance-observer"
POLICY = {"contract": "engainos.local_client_policy.v1", "clients": {
    LOADER: {"actor_id": "acceptance.test.scene_loader", "actor_authority_tier": 1, "routes": ["load"]},
    FINALIZER: {"actor_id": "acceptance.test.finalizer", "actor_authority_tier": 3, "routes": ["load"]},
    OBSERVER: {"routes": ["observe"]},
}}
SCENE_ID = "scene.901_d18_draft"
FINAL_ID = "scene.902_d18_finalized"


def _doc(scene_id: str = SCENE_ID, **extra) -> bytes:
    return json.dumps({"scene_id": scene_id, "segments": [{"text": "The tide came in."}],
                       "entities": [], "reality_mode": "DRAFT", "source_system": "test", **extra}).encode()


class TestSceneLoadAuthorization(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.policy_path = Path(cls.tmp.name) / "policy.json"
        cls.policy_path.write_text(json.dumps(POLICY))
        cls.secrets = {cid: secrets.token_bytes(32) for cid in POLICY["clients"]}
        # The verifier knows the observer too, so the 403 (authenticated but not a loader) path is reachable.
        cls.authorizer = sla.SceneLoadAuthorizer(SignedRequestVerifier(cls.secrets),
                                                 load_client_policy(cls.policy_path))
        with contextlib.redirect_stdout(io.StringIO()):
            cls.runtime = EngAInRuntime()
        RuntimeHTTPHandler.runtime = cls.runtime
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), RuntimeHTTPHandler)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.url = f"http://127.0.0.1:{cls.server.server_address[1]}/scene/load"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        RuntimeHTTPHandler.scene_load_authorizer = None
        with contextlib.redirect_stdout(io.StringIO()):
            cls.runtime.shutdown()
        cls.tmp.cleanup()

    def setUp(self):
        RuntimeHTTPHandler.scene_load_authorizer = self.authorizer

    def _post(self, body: bytes, headers: dict[str, str] | None = None) -> tuple[int, dict]:
        req = urllib.request.Request(self.url, data=body, method="POST",
                                     headers={"Content-Type": "application/json", **(headers or {})})
        try:
            with contextlib.redirect_stdout(io.StringIO()), urllib.request.urlopen(req, timeout=10) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read())

    def _signed(self, client: str, body: bytes, **kw) -> dict[str, str]:
        return signed_headers(client, self.secrets[client], "POST", sla.SCENE_LOAD_PATH, body, **kw)

    def _state(self):
        snap = self.runtime.snapshot
        return (snap.get("scene_id"), json.dumps(snap.get("scene_activation"), sort_keys=True),
                self.runtime.scene_load_seq, len(snap.get("entities") or {}))

    def assertRefused(self, status: int, body: bytes, headers=None) -> dict:
        before = self._state()
        code, response = self._post(body, headers)
        self.assertEqual(code, status, response)
        self.assertEqual(response.get("error"), "governance_rejected")
        self.assertEqual(self._state(), before, "a refused load must not change runtime state")
        return response

    # ── refused ──
    def test_unsigned_is_refused(self):
        self.assertRefused(401, _doc())

    def test_wrong_secret_is_refused(self):
        body = _doc()
        forged = signed_headers(LOADER, secrets.token_bytes(32), "POST", sla.SCENE_LOAD_PATH, body)
        self.assertRefused(401, body, forged)

    def test_body_altered_after_signing_is_refused(self):
        headers = self._signed(LOADER, _doc())
        self.assertRefused(401, _doc(scene_id="scene.903_d18_swapped"), headers)

    def test_stale_timestamp_is_refused(self):
        body = _doc()
        self.assertRefused(401, body, self._signed(LOADER, body, now=time.time() - 120))

    def test_replayed_request_is_refused(self):
        body = _doc()
        headers = self._signed(LOADER, body)
        self.assertEqual(self._post(body, headers)[0], 200)
        self.assertIn("already used", self.assertRefused(401, body, headers)["reason"])

    def test_authenticated_client_without_load_route_is_refused(self):
        body = _doc()
        self.assertRefused(403, body, self._signed(OBSERVER, body))

    def test_no_composed_policy_refuses_everything(self):
        RuntimeHTTPHandler.scene_load_authorizer = None
        body = _doc()
        self.assertIn("deny-all", self.assertRefused(403, body, self._signed(LOADER, body))["reason"])

    def test_self_declared_tier_is_refused_not_believed(self):
        body = _doc(actor_authority_tier=3)
        self.assertRefused(400, body, self._signed(LOADER, body))

    def test_self_declared_actor_is_refused(self):
        body = _doc(actor_id="someone.else")
        self.assertRefused(400, body, self._signed(LOADER, body))

    def test_finalized_scene_needs_policy_tier_3(self):
        canon.create_scene(FINAL_ID)
        canon.imbue_scene(FINAL_ID)
        canon.finalize_scene(FINAL_ID, violations_ok=True)
        self.addCleanup(canon._global_canon.scenes.pop, FINAL_ID, None)
        body = _doc(scene_id=FINAL_ID)
        self.assertIn("FINALIZED", self.assertRefused(403, body, self._signed(LOADER, body))["reason"])
        code, response = self._post(body, self._signed(FINALIZER, body))
        self.assertEqual((code, response["loaded_by"]["actor_authority_tier"]), (200, 3), response)

    # ── authorized ──
    def test_policy_loader_loads_a_draft_scene_at_tier_1(self):
        body = _doc()
        before_seq = self.runtime.scene_load_seq
        code, response = self._post(body, self._signed(LOADER, body))
        self.assertEqual(code, 200, response)
        self.assertEqual(response["loaded_by"], {"client_id": LOADER, "actor_id": "acceptance.test.scene_loader",
                                                 "actor_authority_tier": 1, "source": "client_policy"})
        self.assertEqual(self.runtime.snapshot["scene_id"], SCENE_ID)
        self.assertEqual(self.runtime.scene_load_seq, before_seq + 1)


class TestComposition(unittest.TestCase):
    def test_production_policy_composes_no_loader(self):
        with tempfile.TemporaryDirectory() as tmp:
            authorizer, reason = sla.compose(policy_path=DEFAULT_POLICY_PATH, transport_dir=Path(tmp))
            self.assertIsNone(authorizer)
            self.assertIn("deny-all", reason)
            self.assertEqual(os.listdir(tmp), [], "a deny-all composition writes no credentials")

    def test_missing_policy_is_deny_all(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertIsNone(sla.compose(policy_path=Path(tmp) / "absent.json", transport_dir=Path(tmp))[0])

    def test_loader_keys_are_minted_owner_only_beside_not_over_the_observer(self):
        with tempfile.TemporaryDirectory() as tmp:
            policy = Path(tmp) / "policy.json"
            policy.write_text(json.dumps(POLICY))
            authorizer, reason = sla.compose(policy_path=policy, transport_dir=Path(tmp) / "t")
            self.assertEqual(reason, "composed")
            key_dir = Path(tmp) / "t" / sla.SERVER_NAME
            self.assertEqual(sorted(p.name for p in key_dir.iterdir()), [f"{FINALIZER}.key", f"{LOADER}.key"])
            self.assertEqual(os.stat(key_dir / f"{LOADER}.key").st_mode & 0o777, 0o600)
            self.assertFalse((Path(tmp) / "t" / "8080").exists(), "the observer's key directory is untouched")

    def test_tier_0_and_actorless_loaders_are_rejected_by_the_policy(self):
        with tempfile.TemporaryDirectory() as tmp:
            for entry in ({"actor_id": "x", "actor_authority_tier": 0, "routes": ["load"]}, {"routes": ["load"]}):
                policy = Path(tmp) / "p.json"
                policy.write_text(json.dumps({"contract": POLICY["contract"], "clients": {"bad-loader": entry}}))
                authorizer, reason = sla.compose(policy_path=policy, transport_dir=Path(tmp) / "t")
                self.assertIsNone(authorizer)
                self.assertIn("invalid", reason)


if __name__ == "__main__":
    unittest.main()
