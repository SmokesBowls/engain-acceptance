"""Dragon's action catalog: the [ENGAIN_DO] operations, mapped onto the existing signed edit-authority routes.

Step 2 of EngAIn docs/architecture/DELEGATED_AUTHORITY_PLAN_2026-12-21.md. Dragon gets no new credential: every
operation runs through his adapter's proposer client (route edit_propose: /editor/proposals, /editor/state,
/editor/mandates/complete, /editor/drafts/*; see EngAIn docs/architecture/DRAGON_DRAFTS_SPEC_2026-12-21.md). Who accepts is decided by EngAIn, never here:
  * no active mandate: the proposal waits for the owner (MANUAL_ACCEPT in the dock, or `accept <code>` typed in the
    conversation input under CONVERSATIONAL_ACCEPT);
  * an ACTIVE mandate the owner issued: EngAIn authorizes it inside the mandate's scope and budget.
Foundry (executor) runs an authorized grant; nothing here executes anything.

This module is pure: it parses nothing from the network and calls nothing. The adapter
(hermes_session_adapter.HermesSessionAdapter._serve_dragon_action) does the calls and the audit.
"""

from __future__ import annotations

import hashlib
import json
import re
from typing import Any

OPS = ("help", "edit_status", "propose_edit", "complete_mandate", "create_draft", "patch_draft", "check_draft",
       "get_draft", "list_drafts", "diff_draft", "suspend_draft", "archive_draft", "restore_draft",
       "propose_construction")
# The authority's own body limit is 16 KiB (editor_edit_authority.MAX_BODY_BYTES); stay under it with the wrapper.
MAX_INSTRUCTION_BYTES = 15 * 1024
REQUEST_ID = re.compile(r"^[A-Za-z0-9_.:-]{8,80}$")

HELP = """[ENGAIN_DO] operations (each one is a signed request under Dragon's own identity; EngAIn decides acceptance):
  {"op": "edit_status"}                                approval mode, standing mandate, pending proposals, drafts
  {"op": "propose_edit", "instruction": "..."}         one instruction for Foundry (same as [EDITOR_REQUEST])
  {"op": "complete_mandate", "summary": "..."}         declare the standing mandate's goal reached (ends it)
Construction drafts (kept in EngAInOS across turns and restarts; never canon):
  {"op": "create_draft", "check": "full"} + '---' + record YAML      revision 1; check is optional (spatial|full)
  {"op": "patch_draft", "draft": "draft_...", "if_revision": 1, "if_sha256": "...", "ops": [...], "check": "full"}
        ops: test | replace | add | remove, path = JSON array: "key", {"id": v}, {"where": {"k": v}},
        {"index": n, "expect_id": v}, final "-" appends; path [] with replace = the whole record
        removing citations also needs "evidence_removal": {"refs": [...], "reason": "..."}
  {"op": "check_draft", "draft": "...", "revision": 2, "sha256": "...", "level": "full"}
  {"op": "get_draft", "draft": "...", "revision": 2}    YAML, receipts, checks, history (revision optional: head)
  {"op": "list_drafts"}                                 active drafts ("state": SUSPENDED | ARCHIVED for the others)
  {"op": "diff_draft", "draft": "...", "from": 1, "to": 3}
  {"op": "suspend_draft" | "archive_draft" | "restore_draft", "draft": "...", "reason": "..."}
        suspend = set aside for now; archive = finished with it. Both keep every revision, check and receipt;
        restore_draft makes it active again. Only the owner can delete a draft permanently.
  {"op": "propose_construction", "draft": "...", "revision": 3, "sha256": "...", "validation_id": "check_...",
   "slug": "name", "assumptions": ["..."]}             only a revision whose full check passed; EngAInOS writes the file
Any mutating op may carry "request_id" (8-80 of A-Z a-z 0-9 _ . : -): repeating it returns the first result.
One proposal per turn. Nothing runs until it is authorized: by the owner, or by EngAIn inside an active mandate."""

# op -> (route, {Dragon's field: EngAInOS field}, required fields, mutating)
DRAFT_OPS: dict[str, tuple[str, dict[str, str], tuple[str, ...], bool]] = {
    "create_draft": ("/editor/drafts", {"record_yaml": "content", "check": "check"}, ("record_yaml",), True),
    "patch_draft": ("/editor/drafts/patch", {"draft": "draft_id", "if_revision": "if_revision", "if_sha256": "if_sha256",
                                             "ops": "ops", "check": "check", "evidence_removal": "evidence_removal"},
                    ("draft", "if_revision", "if_sha256", "ops"), True),
    "check_draft": ("/editor/drafts/check", {"draft": "draft_id", "revision": "revision", "sha256": "content_sha256",
                                             "level": "level"}, ("draft", "revision", "sha256"), True),
    "get_draft": ("/editor/drafts/get", {"draft": "draft_id", "revision": "revision"}, ("draft",), False),
    "list_drafts": ("/editor/drafts/list", {"state": "state"}, (), False),
    "diff_draft": ("/editor/drafts/diff", {"draft": "draft_id", "from": "from_revision", "to": "to_revision",
                                           "format": "format"}, ("draft", "from", "to"), False),
    "suspend_draft": ("/editor/drafts/suspend", {"draft": "draft_id", "reason": "reason"}, ("draft",), True),
    "archive_draft": ("/editor/drafts/archive", {"draft": "draft_id", "reason": "reason"}, ("draft",), True),
    "restore_draft": ("/editor/drafts/restore", {"draft": "draft_id", "reason": "reason"}, ("draft",), True),
}
PROPOSE_FIELDS = {"draft": "draft_id", "revision": "revision", "sha256": "content_sha256",
                  "validation_id": "validation_id", "slug": "slug", "assumptions": "assumptions"}


class ActionRefused(Exception):
    """The operation was not carried out; the message says why, for Dragon."""


def refusal(op: str, status: int, reply: dict[str, Any]) -> ActionRefused:
    """EngAInOS's refusal, with its suggested next step (in Dragon's op vocabulary) when it gave one. The step is
    shown, never run: Dragon decides whether to send it."""
    text = f"EngAInOS refused {op} ({status}) {reply.get('error', '')}: {reply.get('message', '')}".rstrip(": ")
    nxt = reply.get("next_action")
    if isinstance(nxt, dict):
        step = {"op": nxt.get("op"), **{k: v for k, v in nxt.items() if k not in ("op", "note")}}
        text += "\nsuggested next step (not run): " + json.dumps(step, ensure_ascii=False)
    if isinstance(reply.get("required_inputs"), list):
        text += "\nyou must supply: " + ", ".join(str(x) for x in reply["required_inputs"])
    return ActionRefused(text)


def summarize_state(state: dict[str, Any]) -> str:
    """/editor/state as plain lines for Dragon (bodies of pending proposals are not repeated)."""
    lines = [f"approval_mode: {state.get('approval_mode')}",
             f"writable_path_prefixes: {', '.join(state.get('writable_path_prefixes') or []) or 'none'}",
             f"protected_paths: {', '.join(state.get('protected_paths') or []) or 'none'}"]
    mandate = state.get("mandate")
    if isinstance(mandate, dict):
        lines.append("mandate: " + ", ".join(f"{k}={mandate.get(k)}" for k in (
            "mandate_id", "mode", "state", "goal", "writable_path_prefixes", "edits_authorized", "max_edits", "expires_at")
            if k in mandate))
    else:
        lines.append("mandate: none (every proposal waits for the owner)")
    pending = state.get("pending") or []
    lines.append(f"pending proposals: {len(pending)}")
    lines += [f"  {p.get('code')} {p.get('proposal_id')} ({len(str(p.get('body', '')).encode('utf-8'))} bytes)"
              for p in pending[:20]]
    slot = state.get("revert_slot")
    lines.append(f"revert_slot: {slot.get('edit_id') if isinstance(slot, dict) else 'none'}")
    return "\n".join(lines)


def instruction(request: dict[str, Any]) -> str:
    """propose_edit: the instruction is "instruction", or the attachment after '---'."""
    text = request.get("instruction")
    if text is None:
        text = request.get("record_yaml")
    if not isinstance(text, str) or not text.strip():
        raise ActionRefused("propose_edit needs a non-empty \"instruction\" (or the instruction after a '---' line)")
    text = text.strip()
    if len(text.encode("utf-8")) > MAX_INSTRUCTION_BYTES:
        raise ActionRefused(f"the instruction is over {MAX_INSTRUCTION_BYTES} bytes")
    return text


def _fields(request: dict[str, Any], mapping: dict[str, str], required: tuple[str, ...], op: str) -> dict[str, Any]:
    unknown = sorted(set(request) - set(mapping) - {"op", "request_id"})
    if unknown:
        raise ActionRefused(f"{op} does not take {', '.join(unknown)}; send {{\"op\": \"help\"}} for the fields")
    missing = [k for k in required if request.get(k) in (None, "")]
    if missing:
        raise ActionRefused(f"{op} needs {', '.join(missing)}"
                            + (" (the record YAML after a '---' line)" if "record_yaml" in missing else ""))
    return {mapping[k]: v for k, v in request.items() if k in mapping}


def request_id(request: dict[str, Any], session_id: str, body: str) -> str:
    """Dragon's request_id, or one derived from his session and the exact request: resending the same block replays
    EngAInOS's first answer instead of doing it twice."""
    rid = request.get("request_id")
    if rid is not None:
        if not isinstance(rid, str) or not REQUEST_ID.fullmatch(rid):
            raise ActionRefused("request_id must be 8-80 characters of A-Z a-z 0-9 _ . : -")
        return rid
    return "auto_" + hashlib.sha256(f"{session_id}\n{body}".encode("utf-8")).hexdigest()[:40]


def draft_call(request: dict[str, Any], installation_id: str, rid: str) -> tuple[str, dict[str, Any]]:
    """(route, signed payload) for a draft op."""
    op = request["op"]
    route, mapping, required, mutating = DRAFT_OPS[op]
    payload = {"installation_id": installation_id, **_fields(request, mapping, required, op)}
    if op == "create_draft":
        payload["format"] = "yaml_record"
    if op == "check_draft":
        payload.setdefault("level", "full")
    if mutating:
        payload["request_id"] = rid
    return route, payload


def propose_fields(request: dict[str, Any]) -> dict[str, Any]:
    fields = _fields(request, PROPOSE_FIELDS, tuple(PROPOSE_FIELDS), "propose_construction")
    if not isinstance(fields["assumptions"], list):
        raise ActionRefused("assumptions must be a list of one-line strings")
    return fields


def format_reply(op: str, reply: dict[str, Any]) -> str:
    """EngAInOS's answer for Dragon: the YAML of get_draft as YAML, everything else as JSON."""
    reply = dict(reply)
    yaml_text = reply.pop("yaml", None)
    text = f"{op} ok\n" + json.dumps(reply, indent=1, ensure_ascii=False)
    check = reply.get("check") if isinstance(reply.get("check"), dict) else None
    if check and check.get("status") == "ok" and check.get("level") == "full" and reply.get("draft_id"):
        step = {"op": "propose_construction", "draft": reply["draft_id"], "revision": check["n"],
                "sha256": check["content_sha256"], "validation_id": check["validation_id"],
                "slug": "<lower_words>", "assumptions": ["<one line each>"]}
        text += "\nsuggested next step (not run): " + json.dumps(step, ensure_ascii=False)
    return text + (f"\n--- revision {reply.get('revision')} (yaml-render-v1) ---\n{yaml_text}" if yaml_text else "")
