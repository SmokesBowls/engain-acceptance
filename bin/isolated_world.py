#!/usr/bin/env python3
"""Isolated EngAIn world services for the disposable acceptance installation.

Serves the scratch Stageroom (never the production one) through the real 8765
SceneRequestHandler and the real 8080 RuntimeHTTPHandler, on the acceptance
ports below. No AP router, no Trixel32D authority, no editor-edit route, no
vault config writes: those stay with production launch_engine/sim_runtime.

Scene loads (D18) are authorized only by the acceptance-only client policy below:
a signed request from a client it assigns the 'load' route. Its principal is a
disposable test binding, not a canonical actor or an ID Machine assignment.

Run from the scratch code tree (never the production repo):
  cd /mnt/data-drive/engain_acceptance/engain_d18_tree && PYTHONPATH=. python3 <this file>
"""
from __future__ import annotations

import os
import sys
import threading
from http.server import HTTPServer, ThreadingHTTPServer
from pathlib import Path

SCENE_PORT = 8785    # stands in for 8765
RUNTIME_PORT = 8790  # stands in for 8080
STAGEROOM = Path("/mnt/data-drive/engain_acceptance/stageroom")
PRODUCTION_PORTS = {8765, 8080, 8090}
ACCEPTANCE = Path("/mnt/data-drive/engain_acceptance")
LOAD_POLICY = ACCEPTANCE / "authority/scene_load/client_policy.json"
LOAD_TRANSPORT_DIR = ACCEPTANCE / "authority/scene_load/transport"  # keys land in <this>/8080-load/


def main() -> int:
    assert not {SCENE_PORT, RUNTIME_PORT} & PRODUCTION_PORTS
    if not (STAGEROOM / "output/chapterroom/scene_packets").is_dir():
        print(f"[isolated] missing scratch Stageroom {STAGEROOM}", file=sys.stderr)
        return 2
    # The presentation-observation intake stays uncomposed (no flag), as in production by default.
    os.environ.pop("TRIXEL32D_LIVE_ROUTE", None)
    os.environ.pop("ENGAIN_EDITOR_AUTHORIZATION", None)

    from tier1.engainos.bridgeroom import scene_server
    from tier1.engainos.bridgeroom.scene_loader import SceneLoader
    from tier2.godotsim.http_handlers import RuntimeHTTPHandler
    from tier2.godotsim.runtime_core import EngAInRuntime
    from tier2.godotsim import scene_load_authorization

    code_root = Path(scene_load_authorization.__file__).resolve().parents[2]
    if ACCEPTANCE not in code_root.parents:
        print(f"[isolated] refusing: code root {code_root} is not inside {ACCEPTANCE}", file=sys.stderr)
        return 2

    scene_server.SceneRequestHandler.loader = SceneLoader(stageroom_root=STAGEROOM)
    scene_server.SceneRequestHandler.msg_handler = None
    scene_server.SceneRequestHandler.trixel32d_authority = None
    scene_server.SceneRequestHandler.editor_edit_route = None
    scenes = HTTPServer(("127.0.0.1", SCENE_PORT), scene_server.SceneRequestHandler)

    runtime = EngAInRuntime()
    RuntimeHTTPHandler.runtime = runtime
    RuntimeHTTPHandler.presentation_intake = None
    RuntimeHTTPHandler.scene_load_authorizer, load_reason = scene_load_authorization.compose(
        policy_path=LOAD_POLICY, transport_dir=LOAD_TRANSPORT_DIR)
    print(f"[isolated] code root {code_root}; scene-load authorization: {load_reason}", flush=True)
    ThreadingHTTPServer.daemon_threads = True
    sim = ThreadingHTTPServer(("127.0.0.1", RUNTIME_PORT), RuntimeHTTPHandler)

    threading.Thread(target=scenes.serve_forever, daemon=True).start()
    print(f"[isolated] scenes 127.0.0.1:{SCENE_PORT} runtime 127.0.0.1:{RUNTIME_PORT} stageroom={STAGEROOM}", flush=True)
    try:
        sim.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        scenes.shutdown()
        sim.server_close()
        runtime.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
