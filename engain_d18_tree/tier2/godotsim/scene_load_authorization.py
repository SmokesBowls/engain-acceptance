"""Who may load a scene into the 8080 runtime (D18 repair for POST /scene/load).

The request body used to declare its own actor_id and actor_authority_tier, and the
runtime believed it. Now the request is signed with EngAIn's local signed transport
(tier1/engainos/authority/local_signed_transport.py) and the server-owned client
policy is the only source of the actor and tier: a client needs the `load` route.

Fail-closed: no policy, an empty policy or a policy naming no loader means every
scene load is refused. Secrets are minted at each start under
TRANSPORT_DIR/8080-load/ (separate from the observer's 8080/ so composing one never
rotates the other's keys).
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Mapping

from tier1.engainos.authority.local_signed_transport import (
    DEFAULT_POLICY_PATH,
    DEFAULT_TRANSPORT_DIR,
    ClientAssignment,
    SignedRequestVerifier,
    TransportAuthError,
    compose_verifier,
    load_client_policy,
)

SCENE_LOAD_PATH = "/scene/load"
SERVER_NAME = "8080-load"
SERVER_ROUTES = frozenset({"load"})
# Identity the body may no longer declare: it comes from the policy.
SELF_DECLARED_FIELDS = ("actor_id", "actor_authority_tier")


@dataclass(frozen=True)
class LoadPrincipal:
    client_id: str
    actor_id: str
    actor_authority_tier: int


class SceneLoadAuthorizer:
    def __init__(self, verifier: SignedRequestVerifier, loaders: Mapping[str, ClientAssignment]) -> None:
        if verifier is None or not loaders:
            raise ValueError("scene-load authorization requires a verifier and at least one loader")
        self._verifier = verifier
        self._loaders = dict(loaders)

    def authenticate(self, headers: Mapping[str, str], body: bytes) -> LoadPrincipal:
        """Return the policy principal for a verified request, or raise TransportAuthError (401/403)."""
        client_id = self._verifier.verify("POST", SCENE_LOAD_PATH, headers, body)
        assignment = self._loaders.get(client_id)
        if assignment is None or "load" not in assignment.routes:
            raise TransportAuthError(403, f"client '{client_id}' is not assigned the 'load' route")
        return LoadPrincipal(client_id, assignment.actor_id, assignment.actor_authority_tier)


def compose(
    *, policy_path: Path | None = None, transport_dir: Path | None = None,
) -> tuple[SceneLoadAuthorizer | None, str]:
    """Build the authorizer, or (None, reason) with no credentials written."""
    try:
        policy = load_client_policy(policy_path or DEFAULT_POLICY_PATH)
    except (OSError, ValueError) as exc:
        return None, f"client policy is invalid: {exc}"
    if not any(a.routes & SERVER_ROUTES for a in policy.values()):
        return None, "client policy assigns no scene loader (deny-all)"
    verifier, loaders = compose_verifier(policy, SERVER_ROUTES, (transport_dir or DEFAULT_TRANSPORT_DIR) / SERVER_NAME)
    return SceneLoadAuthorizer(verifier, loaders), "composed"
