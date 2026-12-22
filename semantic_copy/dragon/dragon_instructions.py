"""dragon_instructions.py - Dragon's standing operating instructions, added to every Hermes turn.

Dragon runs with no tools and --ignore-rules, so it cannot open files: anything it must know at every start has to
be in the prompt. The owner's instructions live next to this module in dragon_instructions/ (shipped with Dragon's
code, so both installed copies carry them):

  dragon_instructions/*.md            instructions, read in name order (keep them short: they ride on every turn)
  dragon_instructions/reference/      longer documents Dragon reads himself when needed (dragon_retrieval 'contract')

They are read on every turn, so an edit applies at Dragon's next reply without a restart. A missing directory, an
unreadable file or a total over MAX_INSTRUCTIONS_BYTES gives an UNAVAILABLE block naming the reason, never a
partial or substituted text.
"""
from __future__ import annotations

from pathlib import Path

INSTRUCTIONS_DIR = Path(__file__).resolve().parent / "dragon_instructions"
# Everything here is sent on every turn; anything longer belongs in reference/ and is read on request.
MAX_INSTRUCTIONS_BYTES = 8 * 1024
_CLOSERS = ("</DRAGON_OPERATING_INSTRUCTIONS",)


def _read(root: Path) -> list[tuple[str, str]]:
    if not root.is_dir():
        raise ValueError(f"instructions directory {root} is missing")
    guides = [(p.name, p.read_text(encoding="utf-8")) for p in sorted(root.glob("*.md"))]
    if not guides:
        raise ValueError(f"no instruction files (*.md) in {root}")
    for name, text in guides:
        if any(c in text for c in _CLOSERS):
            raise ValueError(f"{name} contains a block closing tag")
    return guides


def _unavailable(reason: str) -> str:
    return ("<DRAGON_OPERATING_INSTRUCTIONS>\nSTATUS=UNAVAILABLE\n"
            f"REASON={reason}\n"
            "Your standing construction instructions could not be loaded for this turn. Say so if the owner asks "
            "about construction, and do not describe construction contracts from memory.\n"
            "</DRAGON_OPERATING_INSTRUCTIONS>")


def format_block(root: Path = INSTRUCTIONS_DIR) -> str:
    try:
        guides = _read(root)
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        return _unavailable(f"{type(exc).__name__}: {exc}")
    parts = ["<DRAGON_OPERATING_INSTRUCTIONS>",
             "PROVENANCE=OWNER_STANDING_INSTRUCTIONS",
             "These are the owner's standing instructions for your role. They apply on every turn."]
    parts += [f"## file {name}\n{text.rstrip()}" for name, text in guides]
    parts.append("</DRAGON_OPERATING_INSTRUCTIONS>")
    block = "\n\n".join(parts)
    size = len(block.encode("utf-8"))
    if size > MAX_INSTRUCTIONS_BYTES:
        return _unavailable(f"instructions are {size} bytes, over the {MAX_INSTRUCTIONS_BYTES}-byte limit")
    return block
