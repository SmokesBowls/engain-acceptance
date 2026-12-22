"""The operational dispatch boundary: which of Dragon's blocks EngAIn carries out.

Dragon writes plain text. Some of it is markup that makes EngAIn do something ([ENGAIN_READ], [ENGAIN_DO],
[EDITOR_REQUEST], [MANDATE_COMPLETE]); the same markup also appears in his examples, quotations and specifications.
The boundary is explicit and fails closed:

  * every provider call carries a fresh one-time DISPATCH_TOKEN in its prompt (format_block);
  * a block is operational only when it is opened with exactly that call's token: [ENGAIN_DO #<token>];
  * a block without a token is an example and is never run;
  * a block with any other token (a stale one from history, a guessed one) is never run, and is reported;
  * even with the right token, a block is run only from operational position: at the start of its own line,
    outside code fences and quotes, with a well-formed envelope, and as the only such block in the reply.
    Anything else is refused with its reason (REASONS), so a quoted or replayed block cannot become an operation;
  * a reply produced by a prompt that carried no token (for example a command prepared elsewhere, or the
    continuity path) has no operational blocks at all.

The adapter reads the token from the exact command it sent (token_in_command), so the token Dragon saw is the only
one honoured. Every dispatcher (the read/action loop and the editor-request / mandate-complete extraction) uses
find() here; there is no other path from Dragon's text to an operation.
"""

from __future__ import annotations

import re
import secrets
from dataclasses import dataclass
from typing import Iterable

KINDS = ("ENGAIN_READ", "ENGAIN_DO", "EDITOR_REQUEST", "MANDATE_COMPLETE")
TOKEN_HEX = 12
_TOKEN = re.compile(rf"DISPATCH_TOKEN=(?P<token>[0-9a-f]{{{TOKEN_HEX}}})\n")
_BLOCK = re.compile(r"\[(?P<kind>ENGAIN_READ|ENGAIN_DO|EDITOR_REQUEST|MANDATE_COMPLETE)"
                    r"(?:[ \t]+#(?P<token>[0-9A-Za-z]{1,64}))?\]"
                    r"\s*(?P<body>.*?)\s*\[/(?P=kind)\]", re.DOTALL)


_OPENER = re.compile(r"\[(?P<kind>ENGAIN_READ|ENGAIN_DO|EDITOR_REQUEST|MANDATE_COMPLETE)(?:[ \t]+#(?P<token>[0-9A-Za-z]{1,64}))?\]")
_FENCE = re.compile(r"^[ \t]{0,3}(```|~~~)", re.MULTILINE)
REASONS = {
    "token": "its token is not this reply's DISPATCH_TOKEN (a stale, copied or guessed token)",
    "quoted": "it carries this reply's token but sits in quoted or illustrative text (inside a code fence, a quote, "
              "indented, or after other text on its line); an operation starts at the beginning of its own line",
    "multiple": "this reply holds more than one block with its token; send exactly one operation per reply",
    "malformed": "its envelope is malformed (no matching closing tag, or another block or a token line inside it)",
}


@dataclass(frozen=True)
class Block:
    kind: str
    token: str | None
    body: str
    start: int
    end: int
    reason: str = ""        # why a refused block was not run (a REASONS key)


@dataclass(frozen=True)
class Found:
    operational: Block | None   # the one block opened with the current token in operational position, if any
    refused: tuple[Block, ...]  # blocks never run: another token, or this token in a non-operational position
    examples: int               # blocks without a token: text, never run


def new_token() -> str:
    return secrets.token_hex(TOKEN_HEX // 2)


def format_block(token: str) -> str:
    return ("<DISPATCH_BOUNDARY>\n"
            f"DISPATCH_TOKEN={token}\n"
            "Only a block you open with this reply's token is carried out:\n"
            f"[ENGAIN_READ #{token}], [ENGAIN_DO #{token}], [EDITOR_REQUEST #{token}] or [MANDATE_COMPLETE #{token}],\n"
            "each closed as usual ([/ENGAIN_READ], [/ENGAIN_DO], [/EDITOR_REQUEST], [/MANDATE_COMPLETE]).\n"
            "The token is valid for this one reply. A block without it, or with any other token, is never run: write\n"
            "examples, quotations and specifications without a token. Never copy a token from earlier messages.\n"
            "</DISPATCH_BOUNDARY>")


def token_in_command(command: Iterable[str]) -> str | None:
    """The DISPATCH_TOKEN in the prompt actually sent; None when there is not exactly one."""
    found = {m.group("token") for arg in command for m in _TOKEN.finditer(str(arg))}
    return found.pop() if len(found) == 1 else None


def _fenced(text: str) -> list[tuple[int, int]]:
    """Spans inside fenced code blocks (an unclosed fence runs to the end)."""
    marks = [m.start() for m in _FENCE.finditer(text)]
    return [(marks[i], marks[i + 1] if i + 1 < len(marks) else len(text)) for i in range(0, len(marks), 2)]


def _quoted(text: str, at: int, fences: list[tuple[int, int]]) -> bool:
    line_start = text.rfind("\n", 0, at) + 1
    return at != line_start or any(a <= at < b for a, b in fences)


def find(text: str, token: str | None, kinds: tuple[str, ...]) -> Found:
    """Sort the blocks of the given kinds in `text` into the operational one, refused ones and examples.

    A token alone never makes text operational. The block must also start its own line, outside code fences and
    quotes; its body must not hold another block or a DISPATCH_TOKEN line; and it must be the only such block in
    the reply, across every kind. Otherwise nothing in the reply runs, and the refused blocks carry their reason."""
    fences = _fenced(text)
    candidates, refused, examples, covered = [], [], 0, []
    for m in _BLOCK.finditer(text):
        covered.append((m.start(), m.end()))
        block = Block(m.group("kind"), m.group("token"), m.group("body"), m.start(), m.end())
        if block.token is None:
            examples += m.group("kind") in kinds
            continue
        if token is None or block.token != token:
            reason = "token"
        elif _OPENER.search(block.body) or "DISPATCH_TOKEN" in block.body:
            reason = "malformed"
        elif _quoted(text, block.start, fences):
            reason = "quoted"
        else:
            candidates.append(block)
            continue
        refused.append(Block(block.kind, block.token, block.body, block.start, block.end, reason))
    for m in _OPENER.finditer(text):      # an opener with the current token that no complete block accounts for
        if token is not None and m.group("token") == token and not any(a <= m.start() < b for a, b in covered):
            refused.append(Block(m.group("kind"), token, "", m.start(), m.end(), "malformed"))
    if len(candidates) > 1 or (candidates and any(b.token == token and b.reason == "malformed" for b in refused)):
        refused += [Block(b.kind, b.token, b.body, b.start, b.end, "multiple") for b in candidates]
        candidates = []
    operational = candidates[0] if candidates and candidates[0].kind in kinds else None
    return Found(operational, tuple(sorted((b for b in refused if b.kind in kinds), key=lambda b: b.start)), examples)


def describe(refused: Iterable[Block]) -> str:
    """One line per reason, for Dragon and the audit: what was not run and why."""
    counts: dict[str, int] = {}
    for b in refused:
        counts[b.reason or "token"] = counts.get(b.reason or "token", 0) + 1
    return " ".join(f"{n} block(s) not run: {REASONS[r]}." for r, n in counts.items())


def strip(text: str, blocks: Iterable[Block]) -> str:
    """`text` without the given blocks (used for refused blocks, which must not reach the player as live markup)."""
    out, at = [], 0
    for b in sorted(blocks, key=lambda b: b.start):
        out.append(text[at:b.start])
        at = b.end
    out.append(text[at:])
    return "".join(out).strip()
