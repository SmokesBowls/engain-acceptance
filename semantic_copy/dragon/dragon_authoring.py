"""authoring_context: one bounded read that gathers what Dragon needs before writing an environment record.

It composes the existing reads in dragon_retrieval and adds no parser, index or authority of its own:
  * Codex records and their linked entities ........ codex_list / codex_record (lines of the record as written)
  * manuscript evidence ............................. the Lexicon ledger in the Codex vault (Index/_lexicon_ledger:
                                                      stable word ids, per-chapter occurrences, chapter sha256)
                                                      locates the lines; chapter text is read as `chapter` reads it
                                                      and cited the same way (<file>@<sha256>#L<n>)
  * Mettaext extraction leads ....................... extraction (stage2 environment / locations), unreviewed
  * contract sections and versions .................. contract (sha256 = version; headings with line numbers)
  * construction capabilities ....................... the sandboxed validator's `capabilities`
  * existing drafts and their open gaps ............. EngAInOS /editor/drafts (through the adapter's proposer
                                                      client, passed in as `drafts`); never read from anywhere else
  * unresolved construction gaps .................... the construction_gaps lines of the matching records/drafts
  * example references .............................. the Codex environment records that carry a construction
Every section is capped; the whole answer stays within dragon_retrieval.MAX_RESULT_BYTES. Each section ends with
the exact follow-up read for more. Nothing here writes anything.
"""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any, Callable

import dragon_retrieval as dr

SECTION_BYTES = 2800
STOP = {"the", "of", "in", "and", "a", "an", "at", "on", "to", "env", "former"}
LEXICON = ("Index", "_lexicon_ledger")
MAX_EVIDENCE_LINES = 12


def _words(name: str) -> list[str]:
    return [w for w in re.findall(r"[a-z0-9]+", name.lower()) if w not in STOP and len(w) > 2]


def _score(text: str, words: list[str]) -> int:
    low = text.lower()
    return sum(1 for w in words if w in low)


def _cap(lines: list[str], more: str) -> str:
    out, size = [], 0
    for line in lines:
        if size + len(line) + 1 > SECTION_BYTES:
            out.append(f"(cut at {SECTION_BYTES} bytes) {more}")
            return "\n".join(out)
        out.append(line)
        size += len(line) + 1
    return "\n".join(out + ([more] if more else []))


def _gaps(text: str) -> list[str]:
    """The construction_gaps entries of a record or draft, one line each. An entry is a {consumer, missing} map
    written flow-style (`- {consumer: x, missing: y}`) or block-style (`- consumer: x` + indented `missing: y`)."""
    out: list[str] = []
    inside, indent, item_indent = False, 0, None
    for line in text.split("\n"):
        stripped = line.lstrip()
        depth = len(line) - len(stripped)
        if not inside:
            if stripped.startswith("construction_gaps:"):
                inside, indent = True, depth
            continue
        if not stripped:
            continue
        if depth <= indent and not stripped.startswith("- "):
            break
        if stripped.startswith("- ") and (item_indent is None or depth <= item_indent):
            item_indent = depth
            out.append(stripped[2:].strip())
        elif out:
            out[-1] += "; " + stripped
    return [g.strip("{}")[:300] for g in out]


# ── sections ─────────────────────────────────────────────────────────────────

def _records(config: dict[str, Any], words: list[str]) -> tuple[str, list[str], list[str], list[tuple[str, str]]]:
    vault = dr._root(config, "codex_vault")
    folders = [d for d in dr._entries(vault, dirs=True) if not d.startswith("_") and d != "Index"]
    hits = []
    for folder in folders:
        for name in dr._entries(vault / folder, dirs=False):
            if name.endswith(".md") and _score(name, words):
                hits.append((_score(name, words), folder, name[:-3]))
    hits.sort(key=lambda h: (-h[0], h[1], h[2]))
    need = max(1, (len(words) + 1) // 2)
    lines, sources, gaps, matched = [], [], [], []
    for score, folder, title in hits[:8]:
        if score < need:
            continue
        text, _ = dr._op_codex_record(config, {"folder": folder, "title": title})
        sha = dr._read_text(vault / folder / (title + ".md"))[1]
        sources.append(f"codex:{folder}/{title}.md@{sha}")
        matched.append((folder, title))
        body = text.split("\n", 1)[1] if "\n" in text else ""
        keep = [re.sub(r"^\[\d+\] ", "", l) for l in body.split("\n")
                if re.match(r"^\[\d+\] (id|location|category|construction|connected_[a-z]+|canon_status):", l)]
        lines.append(f"- {folder}/{title} (sha256 {sha[:16]}): " + "; ".join(k[:160] for k in keep[:8]))
        gaps += [f"{folder}/{title}: {g}" for g in _gaps("\n".join(re.sub(r"^\[\d+\] ", "", l) for l in body.split("\n")))]
    if not lines:
        lines = ["- no Codex record matches; this would be a new record"]
    return (_cap(lines, 'more: {"op": "codex_record", "folder": "<folder>", "title": "<title>"}'),
            sources, gaps, matched)


def _lexicon_evidence(config: dict[str, Any], words: list[str], chapter: str | None) -> tuple[str, list[str], str | None]:
    """Lexicon: which chapters and lines name the environment's rarest word; then the manuscript lines themselves."""
    ledger = dr._root(config, "codex_vault").joinpath(*LEXICON)
    if not (ledger / "counts.tsv").is_file():
        return "- the Lexicon ledger is not in this Codex vault; use search", [], chapter
    rows = {}
    with open(ledger / "counts.tsv", encoding="utf-8") as f:
        next(f)
        for row in f:
            wid, kind, key, count = row.rstrip("\n").split("\t")
            if kind == "w" and key.lower() in words:
                rows.setdefault(key.lower(), []).append((wid, key, int(count)))
    if not rows:
        return "- no Lexicon word matches", [], chapter
    ids = {wid: (key, count) for entries in rows.values() for wid, key, count in entries}
    rarest = min(ids, key=lambda i: ids[i][1])
    manifest = json.loads((ledger / "manifest.json").read_text(encoding="utf-8"))
    by_key = {c["chapter_key"]: c for c in manifest.get("chapters", [])}
    head = ["Lexicon ids (stable, provisional): " + ", ".join(f"{k}={i} ({c}x)" for i, (k, c) in sorted(ids.items()))]
    found: list[tuple[str, int]] = []
    chapters_dir = ledger / "chapters"
    for meta in manifest.get("chapters", []):             # reading order; a chapter key is "<book>/<chapter>"
        occ = chapters_dir / meta["chapter_key"] / "occurrences.tsv"
        if not occ.is_file():
            continue
        with open(occ, encoding="utf-8") as f:
            next(f)
            for row in f:
                parts = row.split("\t")
                if parts[1] == rarest:
                    found.append((meta["chapter_key"], int(parts[3])))
    lines, sources, chapters = [], [], []
    root = dr._root(config, "manuscript")
    for key, line_no in found[:MAX_EVIDENCE_LINES]:
        meta = by_key.get(key)
        if meta is None:
            continue
        path = root / meta["path"]
        text, sha = dr._read_text(path)
        stale = "" if sha == meta.get("sha256") else " (the Lexicon was built from an older text of this chapter)"
        line = text.split("\n")[line_no - 1].strip() if 0 < line_no <= text.count("\n") + 1 else ""
        lines.append(f"- {meta['path']}@{sha}#L{line_no}{stale}: {line[:240]}")
        if f"manuscript:{meta['path']}@{sha}" not in sources:
            sources.append(f"manuscript:{meta['path']}@{sha}")
        number = dr.CHAPTER_FILE.match(meta["path"].split("/")[-1])
        if number and number.group(1) not in chapters:
            chapters.append(number.group(1))
    if len(found) > MAX_EVIDENCE_LINES:
        lines.append(f"(+{len(found) - MAX_EVIDENCE_LINES} more occurrences of {ids[rarest][0]})")
    first = chapter or (chapters[0] if chapters else None)
    more = (f'more: {{"op": "chapter", "chapter": "{first}"}} or {{"op": "search", "text": "{ids[rarest][0]}"}}'
            if first else "")
    return _cap(head + (lines or [f"- the Lexicon has no occurrence of {ids[rarest][0]}"]), more), sources, first


def _extraction(config: dict[str, Any], words: list[str], chapter: str | None) -> tuple[str, list[str]]:
    if not chapter:
        return "- no chapter: give \"chapter\" for Mettaext leads", []
    lines, sources = [], []
    for kind in ("environment", "location_descriptions", "locations"):
        try:
            text, src = dr._op_extraction(config, {"kind": kind, "chapter": chapter, "to_line": 100000})
        except (dr.RetrievalError, OSError):
            continue
        sources += src
        hits = [l for l in text.split("\n")[1:] if _score(l, words)]
        lines += [f"- {kind}: {re.sub(r'^\[\d+\] ', '', h).strip()[:220]}" for h in hits[:5]]
    return _cap(lines or [f"- no Mettaext line in chapter {chapter} names it"],
                f'more (unreviewed leads): {{"op": "extraction", "kind": "environment", "chapter": "{chapter}"}}'), sources


def _contracts(config: dict[str, Any]) -> tuple[str, list[str]]:
    contracts = config.get("contracts") if isinstance(config.get("contracts"), dict) else {}
    lines, sources = [], []
    for name in sorted(contracts):
        text, sha = dr._read_text(dr._root(config, "contracts", name))
        sources.append(f"contract:{name}@{sha}")
        heads = [f"L{i}: {l.strip('# ').strip()[:70]}" for i, l in enumerate(text.split("\n"), 1) if l.startswith("## ")]
        lines.append(f"- {name} (version sha256 {sha[:16]}, {text.count(chr(10)) + 1} lines): " + "; ".join(heads))
    return _cap(lines, 'more: {"op": "contract", "name": "<name>", "from_line": <L>, "to_line": <L>}'), sources


def _capabilities(config: dict[str, Any]) -> str:
    try:
        report = dr.run_validator(config, "capabilities", {})
    except dr.RetrievalError as exc:
        return f"- unavailable: {exc}"
    flat = json.dumps({k: v for k, v in report.items() if k != "ok"}, ensure_ascii=False, separators=(",", ":"))
    cap = 2 * SECTION_BYTES                  # the known limits (what cannot be built or drawn) must not be cut
    return (flat[:cap] + ("…" if len(flat) > cap else "")
            + '\nmore: {"op": "capabilities"}')


def _examples(config: dict[str, Any], exclude: list[tuple[str, str]]) -> str:
    vault = dr._root(config, "codex_vault")
    lines = []
    for name in dr._entries(vault / "Environments", dirs=False) if (vault / "Environments").is_dir() else []:
        if not name.endswith(".md") or ("Environments", name[:-3]) in exclude:
            continue
        text, sha = dr._read_text(vault / "Environments" / name)
        m = re.search(r"^\s*construction:\s*(\S+)", text, re.MULTILINE)
        if m:
            lines.append(f"- Environments/{name[:-3]} ({m.group(1)}, sha256 {sha[:16]})")
    return _cap(lines or ["- none"], 'full example: {"op": "codex_record", "folder": "Environments", "title": "<title>"}')


# ── the operation ────────────────────────────────────────────────────────────

def authoring_context(config: dict[str, Any], args: dict[str, Any],
                      drafts: Callable[[list[str]], tuple[list[str], list[str]]] | None = None) -> tuple[str, list[str]]:
    """args: environment (its name, required), chapter (optional, e.g. "037")."""
    name = dr._str(args, "environment")
    words = _words(name)
    if not words:
        raise dr.RetrievalError("environment needs at least one distinctive word")
    chapter = str(args["chapter"]) if args.get("chapter") else None
    records, sources, gaps, matched = _records(config, words)
    evidence, ev_sources, chapter = _lexicon_evidence(config, words, chapter)
    leads, ex_sources = _extraction(config, words, chapter)
    contracts, c_sources = _contracts(config)
    if drafts is None:
        draft_lines, draft_gaps = ["- not available here (no EngAIn edit authority for this installation)"], []
    else:
        draft_lines, draft_gaps = drafts(words)
    sections = [
        f"authoring context for {name!r} (words: {', '.join(words)}); every section is bounded, follow its 'more'",
        "## 1. Codex records and linked entities\n" + records,
        "## 2. Manuscript evidence (Lexicon-located, cite exactly as shown)\n" + evidence,
        "## 3. Mettaext extraction leads (unreviewed model output)\n" + leads,
        "## 4. Contracts: sections and versions\n" + contracts,
        "## 5. Construction capabilities (sandboxed validator)\n" + _capabilities(config),
        "## 6. Your drafts for this environment (EngAInOS)\n" + _cap(draft_lines, 'more: {"op": "get_draft", "draft": "<id>"} (an [ENGAIN_DO] op)'),
        "## 7. Unresolved construction gaps\n" + _cap([f"- {g}" for g in gaps + draft_gaps] or ["- none recorded"], ""),
        "## 8. Examples (references; full text on demand)\n" + _examples(config, matched),
    ]
    text = "\n\n".join(sections)
    if len(text.encode("utf-8")) > dr.MAX_RESULT_BYTES:
        text = text.encode("utf-8")[: dr.MAX_RESULT_BYTES - 80].decode("utf-8", "ignore") + "\n(cut to the read limit)"
    return text, sources + ev_sources + ex_sources + c_sources
