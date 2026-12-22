# Hermes Editor (SAFE/REVIEW + temporary direct-write trial)

A real Hermes agent seated inside the Godot editor. This is the "editor
Dragon" — the third embodiment alongside the 2D and 3D runtime dragons —
built as a clean-start addon, using `addons/godot_ollama_task_performer/`
only as the reference for *how to make the seat* (bottom-dock
registration pattern), not as an architectural template. Nothing here
inherits that addon's operation allowlist, JSON command contract, or
read-only sandboxing — Hermes keeps its own native tool-calling (file
read/write, shell, search, tests), exactly as it has outside the editor.

## First milestone scope — what this proves and what it doesn't

```text
Godot Editor
    ↓
Hermes bottom dock
    ↓
real Hermes agent process
    ↓
cwd = current Godot project
    ↓
type message
    ↓
Hermes answers in dock
```

That, and only that. Deliberately **not** done in this pass:

- **EngAIn shared continuity (`:8767`)** — this dock talks to Hermes
  directly, the same way `hermes_session_adapter.py` does for the 2D/3D
  bodies' default path. Wiring the editor Dragon into
  `presence_authority_server.py`'s `/dispatch` (so it shares one
  `shared_session_id` with the other two bodies) is the deliberate next
  step, postponed until this milestone is proven by hand.
- **Hermes coding-tool exposure beyond what Hermes already does on its
  own** — there is no operation registry here at all, so this isn't
  "exposing" tools the way the Ollama addon did; Hermes simply has
  whatever it always has (file/shell/search/test) because nothing
  constrains it.

**Live-editor milestone: PROVEN, by hand, 2026-08-21.** The plugin
loads in a real Godot editor session, the "Hermes" dock appears, a real
Hermes session starts, and a real reply arrives through the dock. A
real cwd-reliability investigation (below) also confirmed Hermes's
native shell tool genuinely executes and reports the correct project
directory — 8/8 real runs across both `engain_avatar` and
`godot_engain_3d_avatar`, once a capable default model was configured
(see "Model reliability" below). Logic this addon's own code is
responsible for (command construction, output parsing, safe message
delivery, safe-mode enforcement — see `test_hermes_bridge_logic.gd`) is
covered by a real, executed test suite in addition to the live-editor
proof.

### Model reliability — a real finding, not a bridge defect

During the first live-editor pass, asking Hermes "what directory are
you in?" produced inconsistent answers, and a follow-up request to run
`pwd` via the shell tool sometimes returned only the *text* `pwd`
instead of executing it. This looked like a launch-boundary bug and was
investigated as one first — the bridge's own `cd` mechanism was
independently verified correct via a synthetic stand-in before any code
was touched. The actual cause: `~/.hermes/config.yaml`'s default model
was a small local `qwen3.5` (via Ollama), which was unreliable at tool
calling — sometimes narrating a shell command as text instead of
running it, sometimes reporting a plausible-but-wrong cwd. Configuring
`hermes config set model.provider openai-codex` /
`model.default gpt-5.6-sol` fixed it completely — 5/5 identical runs,
zero code changes to this bridge. **If Hermes in this dock seems to
"not really do anything," check `hermes status`'s reported model before
suspecting this addon.**

## Security note — read before changing how a message reaches Hermes

`OS.execute()` in this Godot build performs its own shell-style
expansion (`$VAR`, `` `cmd` ``, `$(cmd)`) on **every element of its
`arguments` array**, before the target process ever runs. Verified
directly during this addon's own development, not assumed: a literal
`$HOME` argument came back substituted, and a literal backtick-wrapped
command was actually *executed*. That makes passing a player-typed
message straight through as a CLI argument a real command-injection
vector — not a theoretical one — and no amount of manual shell-quoting
on this addon's own side fixes it, because Godot's expansion happens on
the raw argument string *before* any bash of ours ever sees it.

The fix, implemented in `hermes_bridge.gd` and proven by
`test_hermes_bridge_logic.gd`'s end-to-end adversarial test: the
message never enters `OS.execute()`'s `arguments` array. It's written
to a plain temp file (`FileAccess` — no shell involvement, file content
is never touched by the expansion pass). A wrapper script — built
entirely from plugin-controlled strings (cwd, hermes path, temp paths;
never the message) — reads that file via `cat` inside its own single,
real bash parse. `OS.execute()` then runs *that script* with an
**empty** arguments array, so there is nothing left for Godot's own
expansion to find.

If this bridge is ever rewritten to pass content through `OS.execute()`
differently, re-run (or extend) `test_hermes_bridge_logic.gd`'s
adversarial check before trusting it.

## Write modes

SAFE/REVIEW remains the durable safety boundary. Hermes has full
read/search/shell/test access, but every proposed change goes to
`.hermes_scratch/`, mirroring the live path for human review.

`DIRECT WRITE — TEMPORARY LIVE TRIAL` is temporarily available for the
explicitly authorized Editor Dragon maturity experiment. While selected,
its per-turn preamble supersedes earlier scratch-only instructions in the
resumed session and permits the requested edit to land in the live project.
It does not authorize commit, push, unrelated cleanup, or unrelated project
settings. The selector starts in DIRECT WRITE for this experiment; select
SAFE/REVIEW immediately after the planned trivial edits.

The mode boundary and audit are explicit:

1. **The selected mode's preamble is sent on EVERY turn**, not once at
   session start, so the active authority cannot fade out of a long or
   resumed conversation.
2. **A real SHA-256 content fingerprint of the entire live tree**
   (excluding `.hermes_scratch/` and `.git/`) is captured before and
   after every turn. Any changed, created, or deleted path is surfaced as
   a hard violation in SAFE/REVIEW or as a neutral `DIRECT WRITE AUDIT`
   during the temporary live trial. See `_capture_tree_fingerprint()` /
   `diff_tree_fingerprints()` in `hermes_bridge.gd`.

**Correction (review, after the first implementation)**: the original
mechanism compared `git status --porcelain` *lines* before/after a
turn, flagging only newly-appearing lines. This had a real, proven
blind spot: a file that was already dirty (`M file.gd`) or already
untracked (`?? notes.txt`) *before* the turn produces the *identical*
status line after the turn even if its actual content changed — `git
status` classifies dirty/clean, not "did this turn touch it." Proven
with two real, executed regressions (an already-dirty tracked file and
an already-untracked file, both silently overwritable) before the fix
was written — not reasoned about, demonstrated. Real per-file content
hashing is now the authority; `git status` output is retained only as
an optional, non-authoritative human-display helper
(`diff_live_tree_changes()`).

This does **not** structurally prevent a write the way OS-level
sandboxing would — Hermes keeps real shell access, and a determined
agent could still write outside the scratch dir. What it does do: make
every turn self-check against real file content and make a violation
impossible to miss.

`.hermes_scratch/` and its `.gitignore` entry are set up **once, at
plugin activation** (`hermes_dock.gd`'s `_ready()`), not on every turn —
the bridge itself does not quietly mutate the live repository as a side
effect of every message sent, since that would be an unstated exception
to this whole mode's own "proposals only" contract.

## Process/thread teardown — proven, not assumed (2026-08-21)

Three distinct teardown scenarios were investigated for real before
Phase 1 was called complete, per review: "Stop works" and "the plugin
tears down cleanly" are not the same claim, and neither should be
trusted without evidence. See `live_teardown_proof.gd` (spawns each
case as a genuinely separate `godot --headless` subprocess and asserts
on real stdout/stderr, wall-clock timing, and process survival) and the
three `_teardown_case*.gd` files it drives.

**Case 1 — a normal completed turn, then the dock is torn down.**
Before this investigation, this silently printed Godot's own `A Thread
object is being destroyed without its completion having been realized`
warning on every single ordinary use — nothing in the bridge ever
explicitly joined a thread once its work was done, only when a *new*
turn was about to start. Fixed: `hermes_bridge.gd` now has a
`_notification(NOTIFICATION_PREDELETE)` handler that calls
`_thread.wait_to_finish()` whenever the bridge is destroyed. For an
already-finished thread this returns instantly. **GREEN.**

**Case 2 — Stop pressed during an active turn.** Confirmed directly,
not assumed: **Stop does not kill the process.** There is no
cooperative cancellation for a synchronous `OS.execute()` call, and no
PID is exposed to signal — pressing Stop only sets a flag that
discards the eventual result; the real `hermes`/wrapper-script process
was observed still running immediately after Stop was pressed, and ran
to its own natural completion regardless. This is the accepted, honest
behavior for Phase 1 (matching the sibling `godot_ollama_task_
performer` addon's own `run_scene` "proof-of-launch only" precedent) —
not a bug, and not silently reinterpreted into something it isn't. Once
the process finishes naturally, the same PREDELETE fix above ensures a
later teardown is still clean. **GREEN.**

**Case 3 — the dock is torn down while a turn is GENUINELY still in
flight** (the real consequence of closing the editor, or disabling this
plugin, mid-turn). This is the case that actually mattered. Before the
fix: freeing the bridge Node while its background thread was still
alive orphaned that thread — Godot does not auto-join a still-running
thread on destruction, it only warns. The orphaned thread then ran to
its own natural completion (the real, still-in-progress `OS.execute()`
call) with `self` already destroyed, and crashed with `Cannot call
method 'call_deferred' on a previously freed instance` the moment
`_run_hermes()` reached its own final line — a guaranteed, reproducible
error on every real "close the editor while Hermes is still answering"
sequence. Reproduced directly, twice, before any fix was written.

**Fix and its honest cost**: the same `NOTIFICATION_PREDELETE` handler
blocks until the thread's function body has actually returned, *before*
allowing the object to be destroyed — this was deliberately chosen over
killing the wrapper/Hermes child process, since (per instruction) doing
that without first knowing the exact process tree it creates risks
leaving one half of that tree orphaned while killing the other.
Blocking is also consistent with Stop's own already-established
philosophy: let the real work finish, never try to kill it. **The
consequence is real and worth knowing**: closing the editor (or
disabling this plugin) while a turn is genuinely in flight makes
teardown *wait* for that turn to finish — proven directly, including a
wall-clock timing assertion (`live_teardown_proof.gd`'s own Case 3)
that this is a genuine block, not a skipped no-op. Since a real Hermes
turn has been observed taking well over two minutes end-to-end in this
project, closing the editor at the wrong moment can mean a visibly
frozen editor for that long — not a crash, not data loss, but not
instant either. No timeout/fallback exists yet; not added here per
instruction not to introduce further process-killing logic without more
research. **GREEN**, with this cost documented rather than hidden.

## Workspace, staging and the credential boundary (2026-11-07)

**Workspace (what a Foundry turn can see).** Every turn runs in bubblewrap with an
allowlist filesystem: the OS programs and libraries (`/usr`, CA certificates, a few
`/etc` files), this Godot project, the EngAIn checkout and the Trixel3.2D checkout
EngAIn's bridge uses (`development_roots`, read-only), Hermes's launcher, code and
Python runtime (`sandbox_ro_paths`, read-only), `.hermes_scratch/` and Foundry's own
Hermes profile (writable). Nothing else exists inside the turn: no other part of
`$HOME` (`~/.ssh`, `~/.config`, `~/.claude`, Dragon's `~/.hermes`), no other project,
no Dragon mailbox. EngAIn's `runtime/` (transport secrets, ledgers, session journals,
mailboxes) is masked. No network except the egress allowlist.

- READ: any development root, without a grant.
- PROPOSE: write a proposal under `.hermes_scratch/` naming the root, files, scope and effect.
- WRITE: only inside the project paths of an EngAIn grant, after human approval.
  Writes to EngAIn or Trixel3.2D files are not possible (grants are project-relative).
- DENY: everything not listed above.

**Staged edits.** An authorized edit runs against a private copy of the grant's writable
prefixes (`.godot/foundry_stage/<edit_id>/`, `edit_stage.gd`). Afterwards the copy must
contain only plain files and directories (a symlink, FIFO, socket, device or hard link
refuses the edit), must stay in scope, and every live file it changes must still hold its
pre-turn bytes. Only then are the changes installed (same-directory rename with
rollback). A failed turn applies nothing. The receipt, and so Revert Last Edit, covers
exactly the installed paths: human edits made during the turn are never attributed to
Foundry and never reverted. Change detection and Revert never follow symlinks.

**What the signatures prove under the current single-OS-user design.**

- *Human-input attestation* (game HUD, `edit_attest`): some process that could read the
  human-input key file signed exactly this text, request id, time and nonce for this
  installation, within 185 s, once. It cannot have come from a Foundry turn (the key is
  not mounted, there is no network, and the PID namespace is private), and Dragon's
  proposer key cannot produce it. It does **not** prove that a human typed the text,
  which human, or that the HUD was not driven by a script. Any unsandboxed program
  running as the same OS user can read the key file (0600 protects against other users
  only) and sign anything.
- *Approver signature* (dock buttons, `edit_approve`): the editor process signed it.
  The editor also holds the executor key, and it runs every `@tool` script and plugin in
  the project, so a click is not proof of a human either. Corollary: a grant whose
  writable prefixes include editor-executed code (`*.gd` with `@tool`, plugins,
  autoloads, `project.godot`) would let an edit run code inside the process that holds
  the approver key. Keep such paths out of `writable_path_prefixes`.
- Neither key is independent proof of human presence.

**Stronger boundary (same EngAIn bindings, no new actor or tier).** Move the
`human_input` and `approver` secrets out of every process Foundry or Dragon can
influence: a small signer running as a separate OS user (e.g. `engain-human`) that
owns the key directory and signs only after an out-of-band human gesture. Examples are
a native confirmation dialog it draws itself, an OS authentication prompt (polkit), or
a FIDO2 security-key touch. The HUD and dock ask it over a unix socket (peer credentials
checked) and never see the keys. EngAIn's verification is unchanged.

## Known limitations

- **Linux-only as written.** The temp-file/wrapper-script approach uses
  `/bin/bash` explicitly. A Windows build of this dock would need a
  separate code path — not exercised anywhere in this project.
- **No native `cwd` parameter exists on Godot's `OS.execute()`/
  `OS.create_process()`** in this engine version (confirmed by
  enumerating `OS`'s own method list at runtime) — the wrapper script's
  own `cd` is the only way this addon achieves the right working
  directory for Hermes's file/shell tools.
- **No streaming.** Each turn is one blocking `hermes chat -Q -q "..."`
  call in a background thread; there is no live token-by-token display.
- **Closing the editor mid-turn blocks until Hermes finishes** — see
  "Process/thread teardown" above. No bounded timeout exists yet.

## Runtime restart during editor work

When the editor was opened by the canonical `launch_dragon3d.sh`, this dock
shows **Restart Composed Runtime**. Save scene/resource edits, then use that
control instead of Play/F6. It asks the outer launcher to replace only the
composed-runtime sibling, preserving this editor process and its native Hermes
session.

The dock does not start presence authority, the mailbox worker, or the game.
It runs `restart_dragon3d_runtime.sh` with no user-controlled arguments; that
helper validates the inherited exact launcher PID and project root, then sends
the restart request to that launcher. If the editor was opened bare or the
launcher has exited, the operation fails closed and reports that the canonical
launcher is required.

## Installation

Same as the sibling addon: place at `res://addons/hermes_editor/`, then
**Project > Project Settings > Plugins**, enable "Hermes Editor". A
"Hermes" dock appears in the bottom panel.

## Verifying the fixes independently

```bash
cd <this project's root>
godot --headless --check-only -s addons/hermes_editor/<any .gd file>   # syntax
godot --headless -s addons/hermes_editor/test_hermes_bridge_logic.gd   # real, executed logic + injection-safety + safe-mode-audit proof
godot --headless -s addons/hermes_editor/live_teardown_proof.gd        # real, subprocess-based process/thread teardown proof
```

None of those open the editor UI or call a real Hermes/LLM — they prove
the plumbing, not the seat itself. The live-editor milestone (a human
opening the real Godot editor and getting a real reply) was verified by
hand, separately — see above.

## Work modes: SINGLE_TASK, FULL_SCENE, ENTIRE_GAME (2026-11-08)

The dock's **Work mode** selector picks how much one human approval covers. EngAIn owns every
mode (`tier1/engainos/authority/editor_edit_authority.py`); Dragon observes and directs, Foundry
executes and reports, and neither can approve, widen, extend or renew anything.

| Mode | One approval covers | Where Foundry writes | Ends when |
|---|---|---|---|
| SINGLE_TASK | one proposal (Accept & Execute, or `accept <code>`) | the policy's writable prefixes in this project | after that edit |
| FULL_SCENE | a standing mandate: goal, one scene folder, max edits, hours | that folder in this project | budget used, expiry, Dragon's `[MANDATE_COMPLETE]`, or Stop |
| ENTIRE_GAME | a standing mandate: goal, max edits, hours | `<workspace_root>/<ws_id>/game/`, a separate Godot project | same, then an optional promotion |

**The mandate state machine (EngAIn).** `create_mandate` (approver key only; the edit policy
must list the mode in `mandate_modes`) → `ACTIVE`. While `ACTIVE`, each proposal Dragon
registers with the mandate is authorized by EngAIn at registration (channel `MANDATE`), one at a
time, with the mandate's scope and the policy's protected paths, a grant that never outlives the
mandate, and the usual single consume. The last edit of the budget makes it `EXHAUSTED`. Stop
(`revoke_mandate`, approver) → `REVOKED`; Dragon's `[MANDATE_COMPLETE]` (`complete_mandate`,
proposer) → `COMPLETED`; the expiry → `EXPIRED`; an outcome reporting changes outside the scope
→ `REVOKED`. Ending voids every unconsumed grant. Only one mandate is `ACTIVE` per installation,
and once the budget is used Dragon's further requests are ordinary proposals that wait for a human.

**The loop.** After every iteration the report to Dragon carries the change list, the sandboxed
test result and a fresh observation (`foundry_test_runner.gd`), plus EngAIn's view of the
mandate (goal, scope, budget used) and the instruction to stay within that goal. EngAIn's
continuity builder renders all of it into Dragon's next turn. When the loop has been settled for
`mandate_idle_wakeup_s` (default 300 s) — no turn running, no grant pending, no proposal waiting
for a human, no unread report in Dragon's inbox, no check-in in progress — the dock sends a
check-in with a fresh observation, at most 3 in a row without a new proposal.

**Nothing Foundry writes runs in this editor.** The test and observation run in a separate
headless Godot inside the same allowlist sandbox as a turn, over a throwaway overlay of the tree
(no network, no keys, no `$HOME`; the host tree is never written). The old unsandboxed post-edit
validation spawn is gone. In this project (SINGLE_TASK, FULL_SCENE) the stage refuses any change
the editor could execute (`edit_stage.editor_code_reason`: scripts, native code, binary
resources, `addons/`, project settings, and scenes or resources that embed a script or reference
one not already in the project). Such work belongs in ENTIRE_GAME.

**Promotion.** An ENTIRE_GAME workspace copied from this project can be promoted back after its
mandate ends: Review lists exactly the changed files inside the policy's writable prefixes,
flags editor-executable ones, and refuses if this project changed a file since the copy. The
human approves that exact manifest (`create_promotion`); editor-executable files need their own
checkbox and EngAIn refuses them otherwise. The promotion grant is consumed once against the
reviewed project state, the bytes are verified and installed with a receipt, and Revert Last
Edit can undo it. A game built from an empty or foreign seed is its own project: nothing is
written back.

**Dragon wakes on its own.** Dragon's adapter delivers an unread report in its own serialized
turn, without a player message, in both dispatch modes (local mode used to wait for the player).
It never runs while the player's own reply is unread or another worker holds the session. The
dock never adds a check-in on top of an unread report; if one stays unread for the idle period it
says so once in the transcript (Dragon's worker is probably not running) and makes no Hermes call.

**Freshness.** Every observation has `observation_id`, `observed_at`, `phase` (`post_edit` or
`checkin`), `root`, and `world_sha256` (a digest of the structural tree). Each report adds
`report_id`, the `edit_id` for a post-edit observation, `previous_observation_id` (the last one
Dragon was sent for the same tree) and `world_changed`, so Dragon can tell the pre-edit world
from the post-edit result.

**Screenshots.** With `observation_display` = `auto` (default) and Xvfb installed, or `xephyr`
(opt-in: a nested window opens on this desktop for a few seconds), a fourth sandboxed step renders
the scene with software GL (Mesa llvmpipe; no GPU device enters the sandbox) into a private X
server whose socket alone is bound in, and keeps one PNG per observation in Dragon's coordination
lane (`observations/<observation_id>.png`, last 50 kept) with its sha256. In local dispatch mode
Dragon's adapter attaches it as the turn's image only if the path, PNG signature and sha256
verify. Continuity dispatch carries no image: EngAIn's builder names the file and says it is not
attached. Without a display server the observation stays structural and says so.

**Limits.** Goal adherence beyond scope and budget is not mechanically enforced: Dragon is told the
goal on every turn, every proposal is in EngAIn's audit log, and Stop ends the mandate.
