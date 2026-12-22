"""Dragon-side (proposer) half of EngAInOS editor-edit authorization.

EngAIn: tier1/engainos/authority/editor_edit_authority.py. Foundry side:
addons/hermes_editor/edit_authority_client.gd.

This module never executes anything and never decides anything. It:
  * registers each [EDITOR_REQUEST] Dragon emits as an EngAIn proposal,
    before it is published to the Foundry outbox;
  * renders the proposal card the human reviews: the complete instruction,
    the exact reference to approve it, and what approval does to the current
    Revert Last Edit opportunity. The card is fixed text, so the model can
    neither omit nor reword the warning;
  * recognises a CONVERSATIONAL_ACCEPT only from the human's own typed
    input, deterministically, before any Hermes call. The input must name
    the exact proposal (`accept <code>` or `accept <proposal_id>`), that
    proposal's card must have been displayed by this adapter, and the request
    must have arrived through the live conversation path (the HUD input box:
    a call-contract request with a fresh message_received perception capture;
    see hermes_session_adapter._is_live_conversation_input), and it must carry
    the HUD's human_input_attestation: the game's signature over exactly the
    typed text. This adapter forwards that signature and the text; it holds no
    key that could make one, and EngAIn verifies it and parses the text itself.
    A bare "yes", "okay" or "proceed" approves nothing, and Dragon's own output
    is never parsed for approval;
  * records, at approval, the content digest of every file in the grant's
    scope (scope_entries/scope_digest, identical to EngAIn's
    editor_edit_authority.scope_digest and Foundry's edit_authority_client.gd),
    so Foundry refuses to run if anything in scope changed in between.

Enabled only when ENGAIN_EDIT_APPROVAL_CONFIG names a config file. Unset,
the adapter behaves byte-for-byte as before.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import re
import secrets
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any

CONFIG_ENV = "ENGAIN_EDIT_APPROVAL_CONFIG"
CONFIG_KEYS = frozenset({"authority_url", "client_id", "key_file", "installation_id", "project_id", "workspace_root"})
EXCLUDED_DIR_NAMES = frozenset({".git", ".godot", ".hermes_scratch"})  # same as hermes_bridge.gd's fingerprint walk
CHANNEL = "CONVERSATIONAL_ACCEPT"
HTTP_TIMEOUT_S = 5.0
_URL = re.compile(r"^http://127\.0\.0\.1:[0-9]{1,5}$")
_PROPOSAL_ID = r"dragonreq_[0-9]{8}_[0-9]{6}_[0-9a-f]{8}"
_CONFIRMATION = re.compile(
    rf"^\s*(accept|approve|reject)\s+(?:proposal\s+)?({_PROPOSAL_ID}|[0-9a-f]{{8}})\s*[.!]?\s*$", re.IGNORECASE)


@dataclass(frozen=True)
class EditApprovalConfig:
    authority_url: str
    client_id: str
    secret: bytes
    installation_id: str
    project_id: str
    workspace_root: Path


@dataclass(frozen=True)
class Confirmation:
    action: str      # "accept" | "reject"
    reference: str   # 8-hex code or full proposal id, lowercase


def load_config(environ: dict[str, str] | None = None) -> EditApprovalConfig | None:
    """None when not configured. A named but unusable config raises ValueError (fail closed)."""
    env = os.environ if environ is None else environ
    path = env.get(CONFIG_ENV, "").strip()
    if not path:
        return None
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(data, dict) or set(data) != CONFIG_KEYS:
        raise ValueError(f"edit approval config must contain exactly {sorted(CONFIG_KEYS)}")
    if not isinstance(data["authority_url"], str) or not _URL.fullmatch(data["authority_url"]):
        raise ValueError("authority_url must be http://127.0.0.1:<port> (loopback only)")
    secret = bytes.fromhex(Path(data["key_file"]).read_text(encoding="ascii").strip())
    if len(secret) != 32:
        raise ValueError("transport key must be 32 bytes")
    workspace = Path(data["workspace_root"])
    if not workspace.is_absolute() or not workspace.is_dir():
        raise ValueError("workspace_root must be an existing absolute directory (the tree Foundry edits)")
    return EditApprovalConfig(data["authority_url"], data["client_id"], secret, data["installation_id"],
                              data["project_id"], workspace)


def parse_confirmation(player_input: str) -> Confirmation | None:
    match = _CONFIRMATION.fullmatch(player_input or "")
    if match is None:
        return None
    action = match.group(1).lower()
    return Confirmation("reject" if action == "reject" else "accept", match.group(2).lower())


def proposal_code(proposal_id: str) -> str:
    return proposal_id[-8:]


def body_sha256(body: str) -> str:
    return hashlib.sha256(body.encode("utf-8")).hexdigest()


def _under(path: str, entry: str) -> bool:
    return path == entry or path.startswith(entry if entry.endswith("/") else entry + "/")


def scope_entries(root: Path, writable_prefixes: list[str], protected_paths: list[str]) -> dict[str, str]:
    """{relative_path: sha256} of every file under a writable prefix or protected path (same walk as Foundry).

    Symlinks are recorded as "symlink:<target>" and never followed, as hermes_bridge.gd records them.
    """
    scope = list(writable_prefixes) + list(protected_paths)
    entries: dict[str, str] = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        links = [d for d in dirnames if (Path(dirpath) / d).is_symlink()]
        dirnames[:] = [d for d in dirnames if d not in EXCLUDED_DIR_NAMES and d not in links]
        for name in filenames + links:
            full = Path(dirpath) / name
            rel = full.relative_to(root).as_posix()
            if any(_under(rel, entry) for entry in scope):
                entries[rel] = ("symlink:" + os.readlink(full)) if full.is_symlink() else hashlib.sha256(full.read_bytes()).hexdigest()
    return entries


def scope_digest(entries: dict[str, str]) -> str:
    return hashlib.sha256("".join(f"{entries[p]}  {p}\n" for p in sorted(entries)).encode("utf-8")).hexdigest()


class EditAuthorityClient:
    def __init__(self, config: EditApprovalConfig) -> None:
        self.config = config

    def post(self, path: str, payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        """(status, body); status 0 when the authority is unreachable."""
        body = json.dumps(payload, sort_keys=True).encode("utf-8")
        timestamp = str(int(time.time()))
        nonce = secrets.token_hex(16)
        signing = "\n".join(("POST", path, timestamp, nonce, hashlib.sha256(body).hexdigest())).encode("ascii")
        headers = {
            "Content-Type": "application/json",
            "X-EngAIn-Client": self.config.client_id,
            "X-EngAIn-Timestamp": timestamp,
            "X-EngAIn-Nonce": nonce,
            "X-EngAIn-Signature": hmac.new(self.config.secret, signing, hashlib.sha256).hexdigest(),
        }
        request = urllib.request.Request(self.config.authority_url + path, data=body, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(request, timeout=HTTP_TIMEOUT_S) as response:
                return response.status, json.loads(response.read() or b"{}")
        except urllib.error.HTTPError as exc:
            try:
                return exc.code, json.loads(exc.read() or b"{}")
            except ValueError:
                return exc.code, {}
        except (urllib.error.URLError, OSError, ValueError):
            return 0, {"error": "AUTHORITY_UNREACHABLE"}

    def register(self, proposal_id: str, body: str, client_request_id: str, dragon_session_id: str,
                 mandate_id: str = "") -> tuple[int, dict[str, Any]]:
        """mandate_id: the ACTIVE standing mandate this proposal belongs to; EngAIn then authorizes it
        itself (inside that mandate's scope and budget) instead of waiting for a human accept."""
        payload = {"installation_id": self.config.installation_id, "proposal_id": proposal_id, "body": body,
                   "body_sha256": body_sha256(body), "client_request_id": client_request_id,
                   "dragon_session_id": dragon_session_id}
        if mandate_id:
            payload["mandate_id"] = mandate_id
        return self.post("/editor/proposals", payload)

    def active_mandate(self, states: tuple[str, ...] = ("ACTIVE",)) -> dict[str, Any] | None:
        """EngAIn's latest mandate when it is in `states` (default: ACTIVE, i.e. still authorizing
        edits), or None (also when EngAIn is unreachable)."""
        status, state = self.state()
        mandate = state.get("mandate") if status == 200 else None
        return mandate if isinstance(mandate, dict) and mandate.get("state") in states else None

    def complete_mandate(self, mandate_id: str, summary: str) -> tuple[int, dict[str, Any]]:
        """Dragon declares the goal reached: this can only end the mandate, never extend it."""
        return self.post("/editor/mandates/complete", {"installation_id": self.config.installation_id,
                                                       "mandate_id": mandate_id, "summary": summary})

    def state(self) -> tuple[int, dict[str, Any]]:
        return self.post("/editor/state", {"installation_id": self.config.installation_id})

    def respond(self, confirmation: Confirmation, player_input: str, client_request_id: str,
                displayed: set[str], attestation: dict[str, Any] | None = None) -> str:
        """Submit the human's typed confirmation and return the fixed text the player sees.

        `displayed`: proposal ids whose card this adapter has shown; nothing else can be approved here.
        `attestation`: the HUD's signature over exactly `player_input`; without it nothing is submitted."""
        if attestation is None:
            return ("This confirmation was not signed by the game's conversation input, so it was not submitted. "
                    "Nothing was approved or rejected.")
        status, state = self.state()
        if status != 200:
            return "EngAIn's edit authority is unavailable, so nothing was approved or rejected."
        pending = state.get("pending", [])
        matches = [p for p in pending if confirmation.reference in (p["proposal_id"], p["code"])]
        if len(matches) != 1:
            return (f"No pending proposal matches {confirmation.reference}. Nothing was approved."
                    if not matches else f"{confirmation.reference} matches more than one proposal; use the full proposal id.")
        proposal = matches[0]
        code = proposal["code"]
        if proposal["proposal_id"] not in displayed:
            return f"Proposal {code} has not been shown in this conversation, so it cannot be approved here. Nothing was approved."
        evidence = {"client_request_id": client_request_id or "unknown", "player_input": player_input,
                    "reference": confirmation.reference, "attestation": attestation}
        if confirmation.action == "reject":
            status, reply = self.post("/editor/rejections", {
                "installation_id": self.config.installation_id, "proposal_id": proposal["proposal_id"],
                "channel": CHANNEL, "evidence": evidence})
            if status == 200:
                return f"Rejected proposal {code}. It will never run. Your current Revert Last Edit opportunity is unchanged."
            return f"EngAIn refused to reject {code}: {reply.get('message', status)}"
        # The scope this proposal's grant will carry (a construction draft's is its own folder), as EngAIn reports it.
        base_scope = scope_digest(scope_entries(
            self.config.workspace_root, proposal.get("writable_path_prefixes", state.get("writable_path_prefixes", [])),
            proposal.get("protected_paths", state.get("protected_paths", []))))
        status, reply = self.post("/editor/acceptances", {
            "installation_id": self.config.installation_id, "proposal_id": proposal["proposal_id"],
            "body_sha256": proposal["body_sha256"], "channel": CHANNEL, "evidence": evidence,
            "base_scope_sha256": base_scope})
        if status == 200:
            return f"Accepted proposal {code}. EngAIn authorized it; Foundry will run exactly that instruction once."
        if reply.get("error") == "HUMAN_INPUT_UNVERIFIED":
            return f"Not approved: EngAIn could not verify that you typed this confirmation ({reply.get('message', '')})."
        if reply.get("error") == "APPROVAL_MODE_MISMATCH":
            return (f"Not approved: the approval mode is {state.get('approval_mode')}. "
                    f"Use Accept & Execute in the Foundry dock for {code}.")
        return f"EngAIn refused the approval of {code}: {reply.get('message', status)}"


def revert_notice(revert_slot: dict[str, Any] | None) -> str:
    if not revert_slot:
        return "There is no reversible edit right now; this edit would become your Revert Last Edit opportunity."
    if not revert_slot.get("revertible"):
        return (f"Your last edit {revert_slot.get('edit_id')} has no revert available; "
                "this edit would become your Revert Last Edit opportunity.")
    return (f"This edit will replace your current Revert Last Edit opportunity (edit {revert_slot.get('edit_id')}). "
            "Once it completes, that earlier edit can no longer be reverted with the button. Do you want to proceed?")


def render_mandate_card(proposal_id: str, body: str, reply: dict[str, Any], mandate: dict[str, Any]) -> str:
    code = proposal_code(proposal_id)
    return (f"Edit {reply.get('edit_index')} of {reply.get('max_edits')} under standing mandate {reply.get('mandate_id')} "
            f"({mandate.get('mode')}), authorized by EngAIn within the scope you approved — Foundry runs it now:\n"
            f"---\n{body}\n---\nProposal {code}. Stop the mandate in the Foundry dock to end it at any time.")


def render_card(proposal_id: str, body: str, state: dict[str, Any] | None) -> str:
    code = proposal_code(proposal_id)
    if state is None:
        notice = "EngAIn's revert status is unavailable right now."
        how = f"approve with `accept {code}` (CONVERSATIONAL_ACCEPT) or Accept & Execute in the dock (MANUAL_ACCEPT)"
    else:
        notice = revert_notice(state.get("revert_slot"))
        how = (f"type exactly `accept {code}`" if state.get("approval_mode") == CHANNEL
               else f"press Accept & Execute for {code} in the Foundry dock (approval mode is MANUAL_ACCEPT)")
    return (f"Proposal {code} — the complete instruction Foundry will receive if you approve it:\n"
            f"---\n{body}\n---\n{notice}\n"
            f"To approve, {how}. To decline, type `reject {code}`. Nothing runs until you approve it.")
