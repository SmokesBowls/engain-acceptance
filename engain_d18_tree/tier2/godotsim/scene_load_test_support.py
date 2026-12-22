"""Test-only signed scene loader for runtime HTTP tests (D18).

Installs a SceneLoadAuthorizer built from an in-memory policy on RuntimeHTTPHandler and
returns a function that signs /scene/load bodies. Never reads or writes a policy file.
"""

from __future__ import annotations

import secrets
from typing import Callable

from tier1.engainos.authority.local_signed_transport import (
    ClientAssignment, SignedRequestVerifier, signed_headers,
)
from tier2.godotsim.scene_load_authorization import SCENE_LOAD_PATH, SceneLoadAuthorizer

TEST_LOADER = "test-scene-loader"


def install_test_loader(handler_cls, *, actor_authority_tier: int = 1,
                        actor_id: str = "test.scene_loader") -> Callable[[bytes], dict[str, str]]:
    secret = secrets.token_bytes(32)
    handler_cls.scene_load_authorizer = SceneLoadAuthorizer(
        SignedRequestVerifier({TEST_LOADER: secret}),
        {TEST_LOADER: ClientAssignment(actor_id, actor_authority_tier, frozenset({"load"}))},
    )
    return lambda body: signed_headers(TEST_LOADER, secret, "POST", SCENE_LOAD_PATH, body)
