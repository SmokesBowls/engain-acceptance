"""Local observation-only audit sink. No provider, dispatch or session operations.

All writers share a short filesystem lock. A private SQLite receipt index reserves
append offsets before writes, allowing a partial append to finish on retry without
rewriting history or duplicating a response. Only sanitized data enters the index.
"""
from __future__ import annotations

from contextlib import closing
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import tempfile
import time
from typing import Any

OUTPUTS = ("dragon_responses.txt", "dragon_latest_response.txt", "dragon_diagnostics.log", "dragon_events.jsonl",
           "dragon_conversation.md")  # both sides of every accepted turn; the player's words appear only here
CONTEXT_KEYS = {"session_id", "worker_session_id", "shared_session_id", "request_id", "client_request_id", "report_id", "event_id", "turn_id", "attempt", "source", "diagnostic"}
DETAIL_KEYS = {"status", "body", "command", "exit_code", "stdout", "stderr", "output", "error", "errors", "warnings", "message", "result_text", "execution_summary", "files_created", "files_modified", "files_deleted", "validation_result", "runtime_result", "checks", "success", "mode", "failure_code", "report_id", "request_id", "parent_message_id", "reason", "returncode", "response_sha256", "response_characters", "write_error"}


# An editor request's opening tag, with or without a dispatch token (dragon_dispatch.py).
_EDITOR_TAG = r"\[EDITOR_REQUEST(?:[ \t]+#[0-9A-Za-z]{1,64})?\]"

def audit_directory() -> Path:
    configured = os.environ.get("ENGAIN_DRAGON_AUDIT_DIR")
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    return Path(configured).expanduser() if configured else state / "engain/dragon3d/audit"


def _project_label() -> str:
    return os.environ.get("ENGAIN_DRAGON_AUDIT_PROJECT") or "godot_3d_avatar"


def conversation_turn(timestamp: str, context: dict, player: str, reply: str) -> str:
    """One readable turn: when, which project, which request; the player's words, then Dragon's."""
    turn = context.get("request_id") or context.get("report_id") or context.get("event_id") or context.get("client_request_id") or ""
    body = f"### {timestamp[:19].replace('T', ' ')} UTC · {_project_label()} · {turn}\n\n"
    if player:
        body += f"**You:** {player}\n\n"
    return body + f"**Dragon:**\n\n{reply.strip()}\n\n---\n\n"


_SECRET_VALUE = r"""(?:"[^"\n]*"|'[^'\n]*'|[^\s"',;&]+)"""
_SECRET_KEY = r"[\w.-]*(?:api[_-]?key|apikey|secret|passw(?:or)?d|credentials?|token|oauth|private[_-]?key)[\w.-]*"
_KNOWN_TOKENS = (r"sk-[A-Za-z0-9_-]{12,}", r"gh[pousr]_[A-Za-z0-9_]{16,}", r"github_pat_[A-Za-z0-9_]{20,}", r"glpat-[A-Za-z0-9_-]{20,}",
                 r"xox[abprs]-[A-Za-z0-9-]{10,}", r"AKIA[0-9A-Z]{16}", r"AIza[0-9A-Za-z_-]{35}",
                 r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+")


def _redact(text: str) -> str:
    """Export-side only (audit files and the conversation log); what Dragon receives is never altered."""
    text = re.sub(r"-----BEGIN [^-]*PRIVATE KEY-----.*?(?:-----END [^-]*PRIVATE KEY-----|\Z)", "[REDACTED]", text, flags=re.S)
    # Authorization / Proxy-Authorization headers: the scheme and the credential.
    text = re.sub(r"(?i)\b((?:proxy-)?authorization[\"']?\s*[=:]\s*)(?:(?:basic|bearer|token|digest|negotiate)\s+)?" + _SECRET_VALUE, r"\1[REDACTED]", text)
    text = re.sub(r"(?i)\bBearer\s+[^\s\"'<>]+", "Bearer [REDACTED]", text)
    # key=value, key: value, "key": "value", export KEY=value, x-api-key: value
    text = re.sub(r"(?i)\b(" + _SECRET_KEY + r"[\"']?\s*[=:]\s*)" + _SECRET_VALUE, r"\1[REDACTED]", text)
    text = re.sub(r"(?i)(--[\w-]*(?:token|passw(?:or)?d|api-?key|secret)\s+)[^\s]+", r"\1[REDACTED]", text)
    text = re.sub(r"\b(?:" + "|".join(_KNOWN_TOKENS) + r")\b", "[REDACTED]", text)
    return re.sub(r"(https?://)[^/\s:@]+:[^/\s@]+@", r"\1[REDACTED]@", text)


def clean_response(text: str) -> str:
    """Project known envelopes to final prose only; never serialize their reasoning."""
    for _ in range(4):
        candidate = text.strip()
        fenced = re.fullmatch(r"```(?:json)?[ \t]*\r?\n(.*?)\r?\n```", candidate, flags=re.S | re.I)
        if fenced and fenced.group(1).lstrip().startswith(("{", "[")):
            candidate = fenced.group(1).strip()
        if not candidate.startswith(("{", "[")):
            break
        # An editor-only directive is handled below, not treated as JSON.
        if re.match(_EDITOR_TAG, candidate):
            break
        try:
            envelope = json.loads(candidate)
        except ValueError:
            if candidate.startswith("["):
                break  # Ordinary Markdown links/bracketed prose are not envelopes.
            return ""
        if not isinstance(envelope, dict) or not isinstance(envelope.get("narrative_response"), str):
            return ""
        text = envelope["narrative_response"]
    else:
        return ""
    # A request is a closed block (as the adapter parses it); an unclosed tag counts only when it starts
    # a line (a cut-off block). Dragon naming "[EDITOR_REQUEST]" mid-sentence is prose and stays.
    text = re.sub(_EDITOR_TAG + r".*?\[/EDITOR_REQUEST\]", "", text, flags=re.S)
    text = re.sub(r"(?m)^[ \t]*" + _EDITOR_TAG + r"[\s\S]*\Z", "", text)
    text = re.sub(r"(?is)<(think|analysis|reasoning)>.*?(?:</\1>|\Z)", "", text)
    text = re.sub(r"(?m)^\s*TERMINAL_STATUS:.*(?:\n|$)", "", text)
    return _redact(text) if text.strip() else ""


def _safe_details(value: Any) -> Any:
    if isinstance(value, dict):
        return {key: _safe_details(item) for key, item in value.items() if key in DETAIL_KEYS}
    if isinstance(value, (list, tuple)):
        return [_safe_details(item) for item in value]
    if isinstance(value, str):
        return clean_response(value)
    if value is None or isinstance(value, (bool, int, float)):
        return value
    return None


def _identity(context: dict) -> str:
    identity = {key: context[key] for key in ("session_id", "shared_session_id", "source") if key in context}
    for key in ("report_id", "request_id", "event_id", "client_request_id"):
        if context.get(key):
            identity[key] = context[key]
            return json.dumps(identity, sort_keys=True)
    raise ValueError("accepted response lacks correlation identity")


class AuditWriter:
    def __init__(self, directory: Path):
        self.directory = directory.expanduser().resolve()
        project = Path(__file__).resolve().parent
        if self.directory.is_relative_to(project):
            raise ValueError("audit directory must be outside application source")

    def _append_pending(self, row) -> None:
        path = self.directory / row["stream"]
        data = row["body"].encode("utf-8")
        descriptor = os.open(path, os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        try:
            size = os.fstat(descriptor).st_size
            offset = row["offset"]
            if size < offset or size > offset + len(data):
                raise OSError("audit stream changed outside writer")
            existing = os.pread(descriptor, size - offset, offset)
            if existing != data[:len(existing)]:
                raise OSError("audit append recovery content mismatch")
            remaining = memoryview(data)[len(existing):]
            while remaining:
                written = os.write(descriptor, remaining)
                if written <= 0:
                    raise OSError("audit short write")
                remaining = remaining[written:]
            os.fsync(descriptor)
        finally:
            os.close(descriptor)

    def _recover(self, db) -> None:
        for row in db.execute("SELECT * FROM projections WHERE done=0 ORDER BY seq").fetchall():
            if row["offset"] is None:
                offset = (self.directory / row["stream"]).stat().st_size
                db.execute("UPDATE projections SET offset=? WHERE seq=?", (offset, row["seq"]))
                db.commit()
                row = db.execute("SELECT * FROM projections WHERE seq=?", (row["seq"],)).fetchone()
            self._append_pending(row)
            db.execute("UPDATE projections SET done=1 WHERE seq=?", (row["seq"],))
            db.commit()
        latest = db.execute("SELECT text FROM responses ORDER BY seq DESC LIMIT 1").fetchone()
        if latest is not None:
            descriptor, name = tempfile.mkstemp(prefix=".latest-", dir=self.directory)
            try:
                with os.fdopen(descriptor, "w", encoding="utf-8", newline="") as handle:
                    handle.write(latest["text"])
                    handle.flush()
                    os.fsync(handle.fileno())
                os.replace(name, self.directory / "dragon_latest_response.txt")
                directory_fd = os.open(self.directory, os.O_RDONLY | os.O_DIRECTORY)
                try:
                    os.fsync(directory_fd)
                finally:
                    os.close(directory_fd)
            finally:
                Path(name).unlink(missing_ok=True)

    def record(self, event: dict, clean_text: str, player_text: str = "") -> bool:
        self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        lock_fd = os.open(self.directory / ".dragon_audit.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        with os.fdopen(lock_fd, "r+") as lock:
            deadline = time.monotonic() + 1.0
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise TimeoutError("audit lock busy")
                    time.sleep(0.01)
            for name in (*OUTPUTS, ".dragon_audit.sqlite3"):
                fd = os.open(self.directory / name, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
                os.fchmod(fd, 0o600)
                os.close(fd)
            with closing(sqlite3.connect(self.directory / ".dragon_audit.sqlite3", timeout=1)) as db:
                db.row_factory = sqlite3.Row
                db.executescript("CREATE TABLE IF NOT EXISTS responses(seq INTEGER PRIMARY KEY, identity TEXT UNIQUE, text TEXT NOT NULL); CREATE TABLE IF NOT EXISTS events(identity TEXT PRIMARY KEY); CREATE TABLE IF NOT EXISTS projections(seq INTEGER PRIMARY KEY, stream TEXT NOT NULL, body TEXT NOT NULL, offset INTEGER, done INTEGER DEFAULT 0);")
                self._recover(db)
                is_response = event["event_type"] == "response_accepted" and bool(clean_text)
                identity = _identity(event["context"]) if is_response else None
                if is_response and db.execute("SELECT 1 FROM responses WHERE identity=?", (identity,)).fetchone():
                    return False
                canonical = {key: value for key, value in event.items() if key != "timestamp"}
                event_id = hashlib.sha256(json.dumps(canonical, sort_keys=True, ensure_ascii=False).encode()).hexdigest()
                if db.execute("SELECT 1 FROM events WHERE identity=?", (event_id,)).fetchone():
                    return False
                event["event_id"] = event_id
                line = json.dumps(event, ensure_ascii=False, sort_keys=True, allow_nan=False) + "\n"
                with db:
                    db.execute("INSERT INTO events VALUES (?)", (event_id,))
                    if is_response:
                        db.execute("INSERT INTO responses(identity,text) VALUES (?,?)", (identity, clean_text))
                        db.execute("INSERT INTO projections(stream,body) VALUES (?,?)", ("dragon_responses.txt", clean_text + "\n\n────────────────────────────────────────\n\n"))
                        db.execute("INSERT INTO projections(stream,body) VALUES (?,?)", ("dragon_conversation.md", conversation_turn(event["timestamp"], event["context"], player_text, clean_text)))
                    db.execute("INSERT INTO projections(stream,body) VALUES (?,?)", ("dragon_events.jsonl", line))
                    diagnostic = "{} {} context={} details={}\n".format(event["timestamp"], event["event_type"], json.dumps(event["context"], ensure_ascii=False), json.dumps(event["details"], ensure_ascii=False))
                    db.execute("INSERT INTO projections(stream,body) VALUES (?,?)", ("dragon_diagnostics.log", diagnostic))
                self._recover(db)
                return is_response


def record_event(event_type: str, context=None, details=None, *, text=None, player_input=None, directory=None) -> dict:
    # Fail closed: if sanitizing or writing fails, nothing unsanitized is kept, returned or logged.
    clean_text = player_text = ""
    try:
        # Allowlist before opening any file: never persist a full model envelope.
        context = {key: _redact(value) if isinstance(value, str) else value for key, value in (context or {}).items() if key in CONTEXT_KEYS and isinstance(value, (str, bool, int))}
        clean_text = clean_response(text) if isinstance(text, str) and not context.get("diagnostic") else ""
        try:
            # The player's message travels with the reply it prompted; it never enters events or diagnostics.
            player_text = _redact(player_input).strip() if isinstance(player_input, str) and clean_text else ""
        except Exception:
            player_text = ""  # a message whose redaction failed is dropped, never written raw
        if event_type == "response_accepted" and not clean_text:
            event_type = "response_excluded"
        safe_details = _safe_details(details if isinstance(details, dict) else {})
        assert isinstance(safe_details, dict)
        if clean_text:
            safe_details.update(response_sha256=hashlib.sha256(clean_text.encode()).hexdigest(), response_characters=len(clean_text))
        event = {"schema": "engain.dragon_audit.v1", "timestamp": datetime.now(timezone.utc).isoformat(), "event_type": event_type, "context": context, "details": safe_details}
        new_response = AuditWriter(Path(directory) if directory is not None else audit_directory()).record(event, clean_text, player_text)
        return {"ok": True, "new_response": new_response, "clean_text": clean_text, "player_text": player_text}
    except Exception as exc:
        # No exception message, provider output, conversation text, path payload, or credentials.
        print(f"DRAGON_AUDIT_WARNING: local audit write failed ({type(exc).__name__}); conversation unchanged", file=sys.stderr, flush=True)
        return {"ok": False, "new_response": False, "clean_text": clean_text, "player_text": player_text, "error": type(exc).__name__}


def main() -> int:
    try:
        args = sys.argv[1:]
        if args[:1] == ["--installation"] and len(args) == 3:
            # A manifest installation audits into its own directory, never the source's.
            import dragon_installation
            installation = dragon_installation.load(Path(args[1]))
            os.environ["ENGAIN_DRAGON_AUDIT_DIR"] = str(installation.audit_dir)
            os.environ["ENGAIN_DRAGON_AUDIT_PROJECT"] = installation.project_id
            args = args[2:]
        if args != ["--stdin"]:
            raise ValueError("audit helper accepts one JSON line on stdin")
        data = json.loads(sys.stdin.readline())
        result = record_event(data["event_type"], data.get("context"), data.get("details"), text=data.get("text"), player_input=data.get("player_input"))
    except Exception:
        result = {"ok": False, "new_response": False, "clean_text": "", "error": "invalid_audit_event"}
    print(json.dumps(result, ensure_ascii=False), flush=True)
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
