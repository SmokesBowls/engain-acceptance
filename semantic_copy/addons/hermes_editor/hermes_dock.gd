@tool
extends Control

## hermes_dock.gd - The Hermes Editor dock's visible interface only:
## transcript, input, send, status/stop. Owns no Hermes process logic —
## all of that lives in hermes_bridge.gd; this file wires UI events to
## it and renders whatever it reports back. Built procedurally (no
## .tscn) so there is no separate scene resource to keep in sync with
## this script — see plugin.gd for why that's a safe substitution here.

var editor_interface: Object  # set by plugin.gd, matching godot_ollama_task_performer/assist_dock.gd's own convention

const HermesBridgeScript := preload("res://addons/hermes_editor/hermes_bridge.gd")
const LifecycleProbe := preload("res://addons/hermes_editor/_lifecycle_probe.gd")
const EditReceiptStore := preload("res://addons/hermes_editor/edit_receipt_store.gd")
const EditStage := preload("res://addons/hermes_editor/edit_stage.gd")
const EditAuthority := preload("res://addons/hermes_editor/edit_authority_client.gd")
const FoundryWorkspace := preload("res://addons/hermes_editor/foundry_workspace.gd")
const FoundryInstallation := preload("res://addons/hermes_editor/foundry_installation.gd")
const WORK_MODES := ["SINGLE_TASK", "FULL_SCENE", "ENTIRE_GAME"]
const MAX_IDLE_CHECKINS := 3  # consecutive check-ins without a new proposal before the dock stops waking Dragon
const WORKSPACES_PATH := "user://foundry_workspaces.json"  # workspace_id -> {container, source}

var _bridge: Node
var _foundry: Dictionary = {}  # foundry.project.json installation (FoundryInstallation.current()), {} when absent
var _busy: bool = false
var _temporary_trial_ui_applied: bool = false

var _transcript: TextEdit
var _input: LineEdit
var _send_button: Button
var _stop_button: Button
var _status_label: Label
var _model_input: LineEdit
var _provider_input: LineEdit
var _mode_selector: OptionButton
var _restart_runtime_button: Button
var _receipts_list: VBoxContainer
var _dragon_requests_list: VBoxContainer
var _dragon_request_rows: Dictionary = {}  # outbox path (String) -> row Control
var _pending_dragon_request: Dictionary = {}  # {} when no coordination turn is in flight
var _pending_dragon_request_path: String = ""
var _dragon_poll_accumulator_sec: float = 0.0

# EngAIn editor-edit authorization (edit_authority_client.gd). {} = not
# configured: no Dragon proposal can execute from this dock at all. Both
# approval modes end in _try_execute_grant() -> _process_dragon_coordination_request().
var _approval: Dictionary = {}
var _approval_public_key: CryptoKey = null
var _approval_mode: String = ""
var _approval_selector: OptionButton
var _authority_available: bool = false
var _pending_grant: Dictionary = {}  # verified grant fields of the authorized turn in flight
var _reported_once: Dictionary = {}  # warning key -> true, so a 1 s poll never floods the transcript
var _dragon_requests_label: Label
var _scope: Dictionary = {}  # writable_path_prefixes / protected_paths of this installation, from EngAIn state
# The single "Revert Last Edit" opportunity: only the newest operation that
# changed files. Older receipts stay on disk as audit evidence only.
var _revert_slot: Dictionary = {}
# --- standing mandates (FULL_SCENE / ENTIRE_GAME): EngAIn owns them; this is the dock's view ---
var _mandate: Dictionary = {}          # EngAIn's latest mandate view for this installation ({} = none)
var _promotion_state: Dictionary = {}  # EngAIn's latest promotion view
var _pending_count: int = 0            # proposals waiting for a human accept
var _mandate_modes: Array = []         # the modes EngAIn's edit policy permits for this installation
var _work_mode_selector: OptionButton
var _mandate_panel: VBoxContainer
var _goal_input: TextEdit
var _scope_input: LineEdit
var _source_selector: OptionButton
var _source_path_input: LineEdit
var _workspace_name_input: LineEdit
var _max_edits_input: SpinBox
var _hours_input: SpinBox
var _approve_mandate_button: Button
var _stop_mandate_button: Button
var _review_promotion_button: Button
var _approve_promotion_button: Button
var _promotion_editor_code: CheckBox
var _mandate_status: Label
var _mandate_confirm: ConfirmationDialog
var _settled_since_msec: int = -1
var _checkins_without_progress: int = 0
## The last observation sent to Dragon (HermesBridge.link_observation), so the next report can name
## it and say whether the world changed since.
var _last_observation_ref: Dictionary = {}
## When a report Dragon has not read yet was first seen in its inbox, and whether that was said.
var _unread_since_msec: int = -1
var _unread_noted: bool = false
var _observation_running: bool = false
var _checkin_reason: String = ""
var _promotion: Dictionary = {}        # {promotion_id, manifest_sha256, entries, container} approved in this dock

# DISABLED (2026-09-14) — the automatic mtime-triggered call to
# _experimental_reload_edited_scene_via_api() that used to be armed and
# polled from here was proven unsafe, not merely unproven: a real live
# turn (amber_cube_probe_08) showed every project write finished cleanly
# BEFORE the call, the call itself returned normally, and Godot's editor
# still SIGABRTed moments later during its own asynchronous post-reload
# reconciliation. See that day's receipt for the full before/after mtime
# and Hermes-transcript triangulation. The arming/polling machinery
# (baseline mtime, poll accumulator, fired-this-turn flag) is removed
# entirely rather than left dormant, so nothing can silently re-trigger
# it. _experimental_reload_edited_scene_via_api() itself is left in
# place, disabled and clearly marked — see its own doc — as a record of
# what was tried, not as something to re-enable without a different
# mechanism. Editor/Main.tscn synchronization after a DIRECT_WRITE edit
# is treated as a separate, open problem, not solved by this file.
const _EXPERIMENTAL_RELOAD_SCENE_PATH := "res://scenes/Main.tscn"
const _DRAGON_POLL_INTERVAL_SEC := 1.0
const _DIRECT_WRITE_DISABLED_TEXT := "DIRECT WRITE — disabled (live edits run only as EngAIn-authorized proposals)"

# Additional recipient (Phase 0, human-relayed) — see hermes_bridge.gd's
# format_report_for_chatgpt_dragon() doc. Holds the most recent formatted
# block so the copy button always copies exactly what was last appended
# to the transcript, without re-deriving it from the (already-filed) report.
var _last_chatgpt_dragon_report: String = ""
var _copy_chatgpt_report_button: Button


func _ready() -> void:
	_dock_trace("_ready: begin")
	_build_ui()
	_bridge = HermesBridgeScript.new()
	add_child(_bridge)
	_bridge.turn_finished.connect(_on_turn_finished)
	_bridge.observation_finished.connect(_on_checkin_observation)
	# Install-time-only scratch setup (creates .hermes_scratch/, adds it
	# to .gitignore) — runs once here, when the plugin activates, NOT
	# per-turn inside the bridge. See hermes_bridge.gd's own doc on
	# _ensure_scratch_setup() for why this was moved out of _run_hermes().
	HermesBridgeScript._ensure_scratch_setup(HermesBridgeScript.project_root())
	_ensure_temporary_trial_ui()
	_restore_revert_slot()
	_init_approval(EditAuthority.load_config())
	_apply_foundry_installation()
	_dock_trace("_ready: end (bridge_id=%d)" % _bridge.get_instance_id())


## INSTRUMENTATION — routes every dock trace line through one place so
## dock_id is on EVERY line. pid is added by LifecycleProbe.trace()
## itself.
func _dock_trace(event: String) -> void:
	LifecycleProbe.trace("dock_id=%d | %s" % [get_instance_id(), event])


## See _lifecycle_probe.gd. Answers, for the dock Control itself (not
## the bridge Node — see hermes_bridge.gd's own _notification()),
## whether an external Main.tscn reload ever frees, exits, or unparents
## this dock.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_dock_trace("_notification: NOTIFICATION_PREDELETE")
	elif what == NOTIFICATION_EXIT_TREE:
		_dock_trace("_notification: NOTIFICATION_EXIT_TREE")
	elif what == NOTIFICATION_UNPARENTED:
		_dock_trace("_notification: NOTIFICATION_UNPARENTED")


func _process(delta: float) -> void:
	# Existing editor docks survive script hot reload. Upgrade the old,
	# disabled DIRECT WRITE row in place so the bridge node — and its
	# in-memory Hermes session_id — do not have to be destroyed/recreated.
	if not _temporary_trial_ui_applied and not _busy:
		_ensure_temporary_trial_ui()

	# Phase 1 sideband coordination lane: cheap, throttled discovery poll
	# of the shared outbox (see hermes_bridge.gd's own "Phase 1 sideband
	# coordination lane" block). Discovery is non-destructive — a request
	# only leaves the outbox once a human has actually executed it (see
	# _process_dragon_coordination_request()) — so polling repeatedly is
	# safe; _dragon_request_rows just prevents re-adding a row for one
	# already shown.
	_dragon_poll_accumulator_sec += delta
	if _dragon_poll_accumulator_sec >= _DRAGON_POLL_INTERVAL_SEC:
		_dragon_poll_accumulator_sec = 0.0
		if _approval_active():
			_poll_authority()
			_tick_mandate_idle()
		else:
			for entry in HermesBridgeScript.list_pending_dragon_requests():
				var path: String = entry["path"]
				if not _dragon_request_rows.has(path):
					_add_dragon_request_row(entry["request"], path)

	# The mtime-triggered automatic call to
	# _experimental_reload_edited_scene_via_api() that used to live here
	# was removed 2026-09-14 -- proven unsafe, not just unproven. See
	# that function's own doc and that day's receipt.


## Typed DIRECT WRITE turns are disabled: live project edits run only as
## EngAIn-authorized, sandboxed Dragon proposals (_try_execute_grant()).
## Also upgrades a hot-reloaded dock that still shows the old live-trial row.
func _ensure_temporary_trial_ui() -> void:
	if _mode_selector == null or _mode_selector.item_count < 2:
		return
	_mode_selector.set_item_text(1, _DIRECT_WRITE_DISABLED_TEXT)
	_mode_selector.set_item_disabled(1, true)
	_mode_selector.disabled = false
	var callback := Callable(self, "_on_mode_selected")
	if not _mode_selector.item_selected.is_connected(callback):
		_mode_selector.item_selected.connect(callback)
	_mode_selector.select(0)
	_temporary_trial_ui_applied = true
	_on_mode_selected(0)


func _build_ui() -> void:
	var root := VBoxContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.custom_minimum_size = Vector2(0, 280)
	add_child(root)

	# Explicit, reversible mode indicator. DIRECT WRITE is temporarily
	# enabled for a user-authorized maturity experiment; SAFE/REVIEW stays
	# available so the safety boundary can be restored immediately.
	var mode_row := HBoxContainer.new()
	root.add_child(mode_row)
	var mode_label := Label.new()
	mode_label.text = "Mode:"
	mode_row.add_child(mode_label)
	_mode_selector = OptionButton.new()
	_mode_selector.add_item("SAFE / REVIEW — proposals only, in .hermes_scratch/", 0)
	_mode_selector.add_item(_DIRECT_WRITE_DISABLED_TEXT, 1)
	_mode_selector.set_item_disabled(1, true)
	_mode_selector.select(0)
	_mode_selector.item_selected.connect(_on_mode_selected)
	_mode_selector.tooltip_text = "Typed turns are SAFE/REVIEW only (proposals in .hermes_scratch/). Live edits run only through an EngAIn-authorized Dragon proposal. Per-turn fingerprints remain as an audit trail."
	mode_row.add_child(_mode_selector)

	var config_row := HBoxContainer.new()
	root.add_child(config_row)

	var model_label := Label.new()
	model_label.text = "Model:"
	config_row.add_child(model_label)
	_model_input = LineEdit.new()
	_model_input.placeholder_text = "(hermes default)"
	_model_input.custom_minimum_size = Vector2(200, 0)
	config_row.add_child(_model_input)

	var provider_label := Label.new()
	provider_label.text = "Provider:"
	config_row.add_child(provider_label)
	_provider_input = LineEdit.new()
	_provider_input.placeholder_text = "(hermes default)"
	_provider_input.custom_minimum_size = Vector2(160, 0)
	config_row.add_child(_provider_input)

	_restart_runtime_button = Button.new()
	_restart_runtime_button.text = "Restart Composed Runtime"
	_restart_runtime_button.tooltip_text = "Save scene changes, then replace only the canonical launcher's composed-runtime child. The editor and Hermes session stay open; Play/F6 remains non-authoritative."
	_restart_runtime_button.pressed.connect(_on_restart_runtime_pressed)
	config_row.add_child(_restart_runtime_button)

	_transcript = TextEdit.new()
	_transcript.editable = false
	_transcript.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_transcript.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_transcript.custom_minimum_size = Vector2(0, 200)
	root.add_child(_transcript)

	# Mechanical, one-time revert per DIRECT_WRITE edit — see
	# edit_receipt_store.gd. Deliberately its own row per edit, not a
	# chat message: pressing it never sends anything to Hermes.
	var receipts_label := Label.new()
	receipts_label.text = "Revert Last Edit (single level, no agent involved; older receipts are audit evidence only):"
	root.add_child(receipts_label)

	var receipts_scroll := ScrollContainer.new()
	receipts_scroll.custom_minimum_size = Vector2(0, 90)
	receipts_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(receipts_scroll)

	_receipts_list = VBoxContainer.new()
	_receipts_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	receipts_scroll.add_child(_receipts_list)

	# Phase 1 sideband coordination lane. Human-confirm only, deliberately
	# — see hermes_bridge.gd's own list_pending_dragon_requests()/
	# write_editor_report() doc and _process_dragon_coordination_request()
	# below. A pending Dragon request never runs on its own; it only ever
	# runs because a human pressed this button, and it always runs as
	# DIRECT_WRITE — the request body itself never selects or escalates
	# authority mode.
	_dragon_requests_label = Label.new()
	_dragon_requests_label.text = "Pending Dragon requests (execution needs EngAIn edit authorization):"
	root.add_child(_dragon_requests_label)

	var dragon_requests_scroll := ScrollContainer.new()
	dragon_requests_scroll.custom_minimum_size = Vector2(0, 90)
	dragon_requests_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(dragon_requests_scroll)

	_dragon_requests_list = VBoxContainer.new()
	_dragon_requests_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dragon_requests_scroll.add_child(_dragon_requests_list)

	# Additional recipient (Phase 0, human-relayed) — see hermes_bridge.gd's
	# format_report_for_chatgpt_dragon() doc. Disabled until a coordinated
	# edit has actually produced a report; copies to the OS clipboard so it
	# can be pasted straight into the ChatGPT "avatar dragon" tab.
	_copy_chatgpt_report_button = Button.new()
	_copy_chatgpt_report_button.text = "Copy last report for ChatGPT Dragon"
	_copy_chatgpt_report_button.disabled = true
	_copy_chatgpt_report_button.tooltip_text = "Copies the most recent Editor->Dragon status block to the clipboard for pasting into the ChatGPT avatar-dragon conversation. No automated channel to that conversation exists yet — this is a manual handoff."
	_copy_chatgpt_report_button.pressed.connect(_on_copy_chatgpt_report_pressed)
	root.add_child(_copy_chatgpt_report_button)

	var input_row := HBoxContainer.new()
	input_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(input_row)

	_input = LineEdit.new()
	_input.placeholder_text = "Message Hermes... (native tools: files, shell, search, tests — proposals go to .hermes_scratch/)"
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.text_submitted.connect(func(_new_text: String) -> void: _on_send_pressed())
	input_row.add_child(_input)

	_send_button = Button.new()
	_send_button.text = "Send"
	_send_button.pressed.connect(_on_send_pressed)
	input_row.add_child(_send_button)

	_stop_button = Button.new()
	_stop_button.text = "Stop"
	_stop_button.disabled = true
	_stop_button.tooltip_text = "Discards the reply when it arrives. Cannot forcibly kill the Hermes process (see hermes_bridge.gd's request_stop() doc)."
	_stop_button.pressed.connect(_on_stop_pressed)
	input_row.add_child(_stop_button)

	_status_label = Label.new()
	root.add_child(_status_label)


func _on_send_pressed() -> void:
	if _busy:
		return
	var message := _input.text.strip_edges()
	if message.is_empty():
		return
	_append_transcript("you: " + message)
	_input.text = ""
	_busy = true
	_send_button.disabled = true
	_stop_button.disabled = false
	_mode_selector.disabled = true
	_status_label.text = "Waiting for Hermes..."
	var selected_mode := HermesBridgeScript.MODE_SAFE_REVIEW  # typed DIRECT WRITE is disabled; see _ensure_temporary_trial_ui()
	# Typed turns run in the same sandbox as authorized edits (nothing writable but
	# .hermes_scratch/); without a usable config the bridge refuses the turn.
	_bridge.send(
		message,
		_model_input.text.strip_edges(),
		_provider_input.text.strip_edges(),
		selected_mode,
		EditAuthority.conversation_sandbox(_approval) if _approval_active() else {}
	)


func _on_mode_selected(_index: int) -> void:
	if _mode_selector.get_selected_id() == 1:
		_input.placeholder_text = "Message Hermes... (TEMPORARY DIRECT WRITE: edits land in the live project)"
		_status_label.text = "⚠ DIRECT WRITE LIVE TRIAL armed. Live edits are enabled; fingerprints remain as audit evidence."
	else:
		_input.placeholder_text = "Message Hermes... (SAFE/REVIEW: proposals go to .hermes_scratch/)"
		_status_label.text = "SAFE/REVIEW restored. Proposals only; live edits are violations."


func _on_stop_pressed() -> void:
	if not _pending_grant.is_empty():
		# An authorized edit is always reported to EngAIn: discard its staged changes instead of its result.
		_bridge.request_abort_apply()
		_status_label.text = "Stopping: this authorized edit's staged changes will be discarded and reported as failed."
		_stop_button.disabled = true
		return
	_bridge.request_stop()
	_status_label.text = "Discarding the in-flight reply when it returns (process keeps running — see Stop's tooltip)."
	_stop_button.disabled = true


func _on_restart_runtime_pressed() -> void:
	var helper_path := ProjectSettings.globalize_path("res://restart_dragon3d_runtime.sh")
	var output: Array = []
	var exit_code := OS.execute(helper_path, PackedStringArray(), output, true)
	var detail := ""
	for line: Variant in output:
		detail += String(line)
	detail = detail.strip_edges()
	if exit_code == 0:
		_status_label.text = "Composed runtime restart requested. Editor and Hermes session remain open."
	else:
		_status_label.text = "Restart unavailable: " + (detail if not detail.is_empty() else "helper exited %d" % exit_code)


## foundry.project.json present: Foundry's own profile, its provider/model selection (pre-filled in the boxes) and
## its saved session association (resumed). The bridge refuses every turn while this reports an error.
func _apply_foundry_installation() -> void:
	if not FoundryInstallation.present():
		return
	_foundry = FoundryInstallation.current()
	var why := String(_foundry["error"])
	if why.is_empty():
		why = FoundryInstallation.approval_error(_approval, _foundry)
	if not why.is_empty():
		_foundry["error"] = why
		_status_label.text = "⚠ Foundry: " + why
		return
	_bridge.hermes_profile = String(_foundry["hermes_profile"])
	_model_input.text = String(_foundry["model"])
	_provider_input.text = String(_foundry["provider"])
	# The installed selection is authoritative; change it with foundry_provision.py, not here.
	_model_input.editable = false
	_provider_input.editable = false
	_model_input.tooltip_text = "Foundry's installed model (foundry_provision.py changes it)"
	_provider_input.tooltip_text = "Foundry's installed provider (foundry_provision.py changes it)"
	_bridge.session_id = String(_foundry["session_id"])
	_status_label.text = "Foundry: %s/%s, %s" % [_foundry["provider"], _foundry["model"],
		("resuming session " + String(_foundry["session_id"])) if not String(_foundry["session_id"]).is_empty() else "new session on first turn"]


func _on_turn_finished(result: Dictionary) -> void:
	# The session association belongs to the project (.engain/foundry/session.json), not the editor process.
	var session_err := FoundryInstallation.record_turn(_foundry, result)
	if not session_err.is_empty():
		_append_transcript("⚠ Foundry session association not saved: " + session_err)
	_busy = false
	_send_button.disabled = false
	_stop_button.disabled = true
	_mode_selector.disabled = false

	# Safe-mode audit — checked FIRST and regardless of success/error,
	# since a live-tree violation matters even on an otherwise-failed
	# turn. This is the "not just being told" enforcement: an automated
	# check against real `git status`, not trust in Hermes's own
	# compliance. See hermes_bridge.gd's diff_live_tree_changes().
	var changes: PackedStringArray = result.get("live_tree_changes", PackedStringArray())
	var turn_mode := String(result.get("mode", HermesBridgeScript.MODE_SAFE_REVIEW))
	var direct_turn := turn_mode == HermesBridgeScript.MODE_DIRECT_WRITE
	var safety_violation := not direct_turn and not changes.is_empty()
	if direct_turn and not changes.is_empty():
		var audit := "DIRECT WRITE AUDIT — live project changes observed this turn:\n"
		for change in changes:
			audit += "    " + String(change) + "\n"
		audit += "  Review this list against the exact request before restarting the runtime."
		_append_transcript(audit)
		# An experimental automatic reload_scene_from_path() call used to
		# be wired here, then moved to an earlier mtime-triggered poll,
		# then removed entirely (2026-09-14) once that earlier call site
		# was shown to survive its own invocation but be followed by a
		# Godot-internal SIGABRT moments later. See
		# _experimental_reload_edited_scene_via_api()'s own doc.
	elif safety_violation:
		var warning := "⚠ SAFETY VIOLATION — live project file(s) changed outside .hermes_scratch/ this turn:\n"
		for v in changes:
			warning += "    " + String(v) + "\n"
		warning += "  Review with `git diff` / `git status` before trusting anything else this session did."
		_append_transcript(warning)
	if direct_turn and not (String(result.get("apply_status", "")) in ["", "applied", "no_changes"]):
		var refusal := "EDIT NOT APPLIED (%s) — %s. The live project was not changed by this edit." % [
			String(result["apply_status"]), String(result.get("apply_reason", ""))]
		for path in result.get("apply_conflicts", []):
			refusal += "\n    changed during the turn: " + String(path)
		for line in result.get("staged_changes", []):
			refusal += "\n    staged (discarded): " + String(line)
		_append_transcript(refusal)
	elif not result.get("safety_check_available", false):
		_append_transcript("⚠ Live-tree fingerprint audit unavailable this turn — changes were NOT verified. Check manually.")

	var edit_id := String(result.get("edit_id", ""))
	if not edit_id.is_empty():
		var receipt_state := String(result.get("edit_receipt_state", ""))
		# Any operation that changed files (failed ones included) becomes the
		# single revert opportunity; one that changed nothing has no edit_id
		# and leaves the current opportunity alone.
		_set_revert_slot(edit_id, result.get("edit_receipt_paths", []), receipt_state, String(result.get("target_root", "")))
		if receipt_state == "ERROR":
			_append_transcript("⚠ Edit receipt for %s could not be fully backed up — Revert is unavailable for this edit. Inspect changes manually (git diff / git status)." % edit_id)

	if not _pending_grant.is_empty():
		var finished_grant := _pending_grant
		_pending_grant = {}
		_report_edit_outcome(finished_grant, result)

	# Phase 1 sideband coordination lane: if this turn was executed via
	# _process_dragon_coordination_request(), file the Editor report
	# regardless of whether the turn succeeded or failed — the report's
	# whole job is to say what happened, including a failure, and Dragon
	# should hear about a failure just as much as a success. Captured and
	# cleared here, unconditionally, before either branch below returns.
	if not _pending_dragon_request.is_empty():
		var completed_request := _pending_dragon_request
		var completed_path := _pending_dragon_request_path
		_pending_dragon_request = {}
		_pending_dragon_request_path = ""
		# Built once, then written to the proven dragon3d<->Editor lane AND
		# formatted for the separate ChatGPT relay below, so a real
		# headless-validation spawn (inside build_editor_report()) never
		# runs twice for one edit.
		if not String(completed_request.get("_mandate_id", "")).is_empty():
			result["mandate"] = _mandate.duplicate(true)
		var report := HermesBridgeScript.build_editor_report(completed_request, result)
		_last_observation_ref = HermesBridgeScript.link_observation(report, _last_observation_ref)
		var write_err := HermesBridgeScript.write_report_dict(report)
		# Foundry shares no code with Dragon: it no longer writes into Dragon's audit log
		# (formerly preload("res://scripts/DragonAudit.gd")). The report itself goes to Dragon's inbox.
		if write_err != OK:
			_append_transcript("⚠ Could not file the Editor report back to Dragon (error %d) — the edit itself is unaffected, but Dragon will not hear about it this turn." % write_err)
		HermesBridgeScript.mark_dragon_request_handled(completed_path)
		var entry: Variant = _dragon_request_rows.get(completed_path)
		if typeof(entry) == TYPE_DICTIONARY:
			var row: Control = entry.get("row")
			if row != null and is_instance_valid(row):
				row.queue_free()
		_dragon_request_rows.erase(completed_path)
		_append_transcript("[editor→dragon] report filed for: " + String(completed_request.get("body", "")))

		# Additional recipient (Phase 0, human-relayed) — does not affect
		# the dragon3d<->Editor lane above in any way. See
		# format_report_for_chatgpt_dragon()'s own doc for why this is a
		# copy-paste handoff rather than an automated push.
		_last_chatgpt_dragon_report = HermesBridgeScript.format_report_for_chatgpt_dragon(report)
		_append_transcript(_last_chatgpt_dragon_report)
		_copy_chatgpt_report_button.disabled = false

	if not result.get("success", false):
		_append_transcript("[error] " + String(result.get("error", "unknown error")))
		_status_label.text = "SAFETY VIOLATION + error — see transcript." if safety_violation else "Error — see transcript."
		return

	_append_transcript("hermes: " + String(result.get("response", "")))
	var sid := String(result.get("session_id", ""))
	var base_status := "Ready. session=%s" % sid if not sid.is_empty() else "Ready. (no session_id reported this turn)"
	if safety_violation:
		_status_label.text = "⚠ SAFETY VIOLATION last turn — " + base_status
	elif direct_turn:
		_status_label.text = "DIRECT WRITE trial turn complete — " + base_status
	else:
		_status_label.text = base_status


func _on_copy_chatgpt_report_pressed() -> void:
	if _last_chatgpt_dragon_report.is_empty():
		return
	DisplayServer.clipboard_set(_last_chatgpt_dragon_report)
	_status_label.text = "Copied last Editor report to clipboard for ChatGPT Dragon."


func _append_transcript(line: String) -> void:
	_transcript.text += line + "\n\n"
	_transcript.set_caret_line(_transcript.get_line_count())


## DISABLED (2026-09-14) — PROVEN UNSAFE FOR THIS WORKFLOW, DO NOT RE-ENABLE
## the automatic mtime-triggered call this function used to receive
## without first finding a genuinely different mechanism. See
## _lifecycle_probe.gd's own doc and that day's design notes/receipts on
## the composed-editor SIGSEGV/SIGABRT-on-external-reload investigation
## for the full history. Kept in place, uncalled, as a record of what was
## tried and why it was rejected — not as something to wire back in.
##
## Decisive result (amber_cube_probe_08, 2026-09-14): triangulated via
## both raw filesystem mtimes and Hermes's own exported session
## transcript — every real project write (creating the new scene,
## patching Main.tscn) finished BEFORE this call fired; nothing changed
## afterward; this call itself returned normally
## ("reload_scene_from_path returned normally" is the last thing logged);
## and Godot's editor process still SIGABRTed moments later, during its
## own asynchronous post-reload reconciliation (confirmed by a
## `.godot/editor/*-editstate-*.cfg` write one second after the return,
## exactly the kind of internal engine bookkeeping a reload triggers).
## The "reloading while Hermes might still be writing" theory this
## function's own doc originally flagged as an open, accepted risk is
## therefore RULED OUT as the cause — the crash happens even when the
## write is already fully complete and stable on disk. The API avoids
## aborting synchronously inside the call (unlike the human "Reload from
## disk" dialog, which never returns at all), but something in Godot's
## own follow-on reconciliation is not survivable either way. Editor/
## Main.tscn synchronization after a live DIRECT_WRITE edit is an open
## problem this function does not solve; treat it separately, not by
## calling this again automatically.
##
## Question this function itself was written to answer, nothing broader:
## does calling
## EditorInterface.reload_scene_from_path() ourselves safely bring the
## already-open Main.tscn current WITHOUT going through the crash-
## correlated path (Godot's own async EditorFileSystem external-change
## detection -> the human-facing "Reload from disk" dialog -> the human
## accepting it)?
##
## History of call sites tried, in order — each ruled out by a real live
## crash, not by reasoning alone:
## 1. From _on_turn_finished(), which only runs once the ENTIRE (possibly
##    multi-minute) Hermes turn returns. Live-caught (load_probe_probe_
##    diamond_05-era test): Godot's own external-change dialog already
##    appeared while the request still said WORKING — the actual file
##    write happens deep inside the still-running background-thread
##    subprocess call, long before _on_turn_finished() ever fires. This
##    call site could never win the race against Godot's own async
##    detection.
## 2. Moved to a _process() poll watching Main.tscn's own mtime while a
##    DIRECT_WRITE turn was still in flight, firing the instant a change
##    was observed — deliberately accepting, as an open question, that
##    Hermes might still be actively writing when it fired. Live-caught
##    (amber_cube_probe_08): this call itself returned normally, ALL
##    project writes had already finished before it fired (proven via
##    both filesystem mtimes and Hermes's own exported session
##    transcript — see this function's own header comment above), and
##    Godot's editor still SIGABRTed moments later. This resolved the
##    open question from attempt 2: mid-write timing was not the cause.
## Both call sites removed. No third call site has been tried.
func _experimental_reload_edited_scene_via_api() -> void:
	if editor_interface == null:
		LifecycleProbe.trace("experimental_reload: editor_interface is null, skipping")
		return
	LifecycleProbe.trace("experimental_reload: about to call reload_scene_from_path(res://scenes/Main.tscn)")
	editor_interface.reload_scene_from_path("res://scenes/Main.tscn")
	LifecycleProbe.trace("experimental_reload: reload_scene_from_path returned normally")


## One row per DIRECT_WRITE turn that actually touched the live tree.
## The button is mechanical (EditReceiptStore.revert()) — pressing it
## never sends anything to Hermes and never runs a model.
func _add_edit_receipt_row(edit_id: String, paths: Array) -> void:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var summary := Label.new()
	summary.text = "%s — %d path(s) changed" % [edit_id, paths.size()]
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(summary)

	var revert_button := Button.new()
	revert_button.text = "Revert Last Edit"
	revert_button.tooltip_text = "Mechanical, one-time restore of the exact pre-edit bytes of the most recent edit. No prompt, no model. Restores project files only: never runtime state, the open editor scene, Hermes memory or filed reports. Refuses automatically if anything touched these paths since."
	revert_button.pressed.connect(func() -> void: _on_revert_pressed(edit_id, summary, revert_button))
	row.add_child(revert_button)

	_receipts_list.add_child(row)


func _on_revert_pressed(edit_id: String, summary_label: Label, button: Button) -> void:
	button.disabled = true
	# Never revert through a symlink: the receipt store's checks would follow it out of the project.
	var root := String(_revert_slot.get("root", "")) if String(_revert_slot.get("edit_id", "")) == edit_id else ""
	root = root if not root.is_empty() else HermesBridgeScript.project_root()
	var unsafe := EditStage.revert_guard(root, EditReceiptStore.load_receipt(edit_id).get("paths", []))
	var result: Dictionary = EditReceiptStore.revert(edit_id, root) if unsafe.is_empty() else {
		"ok": false, "status": "refused_mismatch", "affected_paths": PackedStringArray([unsafe]),
		"message": "Revert refused: a receipt path is unsafe or reached through a symlink. Nothing was touched."}
	var status := String(result.get("status", ""))
	var message := String(result.get("message", ""))
	var affected: PackedStringArray = result.get("affected_paths", PackedStringArray())
	if not affected.is_empty():
		message += "\n    " + "\n    ".join(affected)
	_append_transcript("[revert %s] %s" % [edit_id, message])
	if _approval_active():
		# Audit only: a revert never restores an authorization or re-enables a proposal.
		var reported := EditAuthority.post(_approval, "/editor/outcomes", {
			"installation_id": _approval["installation_id"], "kind": "revert", "edit_id": edit_id, "status": status})
		if int(reported["status"]) != 200:
			_append_transcript("⚠ Revert outcome could not be reported to EngAIn (%d)." % int(reported["status"]))

	match status:
		"reverted":
			summary_label.text += "  — reverted"
			button.text = "Reverted"
			_status_label.text = "Reverted edit %s." % edit_id
			_revert_slot = {}
			EditAuthority.save_revert_slot(_revert_slot)
			_render_revert_slot()
		"failed_unrecoverable":
			summary_label.text += "  — ERROR, manual review needed"
			button.text = "Error — see transcript"
			_status_label.text = "⚠ Revert of %s could not fully recover — see transcript." % edit_id
		_:
			# refused_mismatch / refused_missing / refused_state /
			# refused_prepare_failed / failed_recovered — receipt stays
			# AVAILABLE, so the button stays usable.
			button.disabled = false
			button.text = "Revert Last Edit"
			_status_label.text = message.split("\n")[0]


## One row per pending Dragon coordination request discovered in the
## shared outbox. The Execute button is the ONLY thing that ever triggers
## _process_dragon_coordination_request() in Phase 1 — nothing here
## auto-runs a Dragon request.
##
## _dragon_request_rows[path] holds {row, summary, button, idle_text} —
## not just the row Control — so both the click handler below and
## _reset_dragon_request_row() can update/restore the row precisely
## without hunting through get_children().
##
## The Execute button is kept and is the MANUAL_ACCEPT path: pressing it
## sends an acceptance to EngAIn and never runs anything itself. Execution
## happens only in _try_execute_grant(), for MANUAL and CONVERSATIONAL
## acceptances alike. The row shows the complete instruction Foundry will
## receive, so the human reviews exactly what is approved.
func _add_dragon_request_row(request: Dictionary, path: String, proposal: Dictionary = {}) -> void:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var summary := Label.new()
	var body := String(request.get("body", ""))
	var preview := (
		"Dragon proposal %s — complete instruction for Foundry:\n%s" % [String(proposal.get("code", "")), body]
		if not proposal.is_empty()
		else "Dragon: " + (body if body.length() <= 120 else body.substr(0, 117) + "...")
	)
	summary.text = preview
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	row.add_child(summary)

	var execute_button := Button.new()
	execute_button.text = "Accept & Execute"
	execute_button.disabled = true
	row.add_child(execute_button)

	var reject_button: Button = null
	if not proposal.is_empty():
		reject_button = Button.new()
		reject_button.text = "Reject"
		reject_button.tooltip_text = "Rejects this proposal in EngAIn. It can never run afterwards; the current Revert Last Edit opportunity is unchanged."
		reject_button.pressed.connect(func() -> void: _on_reject_pressed(request, path, proposal))
		row.add_child(reject_button)

	_dragon_requests_list.add_child(row)
	_dragon_request_rows[path] = {
		"row": row, "summary": summary, "button": execute_button, "idle_text": preview,
		"reject": reject_button, "proposal": proposal, "accepted": false,
	}

	if proposal.is_empty():
		execute_button.tooltip_text = "Not executable: this dock has no EngAIn edit authorization configured (%s)." % EditAuthority.CONFIG_ENV
		return
	execute_button.pressed.connect(func() -> void: _on_accept_pressed(request, path, proposal))
	_refresh_accept_buttons()


func _reset_dragon_request_row(path: String) -> void:
	var entry: Variant = _dragon_request_rows.get(path)
	if typeof(entry) != TYPE_DICTIONARY:
		return
	var button: Button = entry.get("button")
	var summary: Label = entry.get("summary")
	if button != null and is_instance_valid(button):
		button.text = "Accept & Execute"
		entry["accepted"] = false
		_refresh_accept_buttons()
	if summary != null and is_instance_valid(summary):
		summary.text = String(entry.get("idle_text", summary.text))


## Reusable processing operation: Phase 1 calls this from the Execute
## button above; a future auto-run path calls exactly this same function
## with no human click in between. Human confirmation is a temporary
## Phase-1 trigger, not part of the message protocol — everything this
## function does is identical either way.
##
## Reuses the existing send()/turn_finished path rather than duplicating
## it: this is exactly the same call _on_send_pressed() makes, just with
## the message body and mode sourced from a Dragon request instead of the
## input field. mode is an explicit caller-supplied argument — never read
## from `request` — so a Dragon request can never choose or escalate its
## own authority mode.
func _process_dragon_coordination_request(request: Dictionary, path: String, mode: String, sandbox: Dictionary = {}) -> void:
	if _busy or not _pending_dragon_request.is_empty():
		_append_transcript("⚠ Dragon request ignored: a turn is already in flight. Try again once it finishes.")
		_reset_dragon_request_row(path)
		return
	var body := String(request.get("body", ""))
	if body.is_empty():
		_append_transcript("⚠ Dragon request has an empty body; refusing to execute.")
		_reset_dragon_request_row(path)
		return
	_pending_dragon_request = request
	_pending_dragon_request_path = path
	_append_transcript("[dragon→editor] " + body)
	_busy = true
	_send_button.disabled = true
	_stop_button.disabled = false
	_mode_selector.disabled = true
	_status_label.text = "⏳ Processing Dragon coordination request (DIRECT_WRITE)... a real Hermes turn can take a few minutes."
	_bridge.send(body, _model_input.text.strip_edges(), _provider_input.text.strip_edges(), mode, sandbox)


# --- Revert Last Edit (single level) --------------------------------------

## root: the tree the edit landed in ("" = this project; a workspace for ENTIRE_GAME).
func _set_revert_slot(edit_id: String, paths: Array, receipt_state: String, root: String = "") -> void:
	_revert_slot = {"edit_id": edit_id, "paths": paths, "revertible": receipt_state == "AVAILABLE", "root": root}
	if not EditAuthority.save_revert_slot(_revert_slot):
		_append_transcript("⚠ Could not persist the Revert Last Edit pointer; it will not survive an editor restart.")
	_render_revert_slot()


func _restore_revert_slot() -> void:
	var slot := EditAuthority.load_revert_slot()
	if not slot.is_empty() and bool(slot.get("revertible", false)):
		var receipt := EditReceiptStore.load_receipt(String(slot.get("edit_id", "")))
		if String(receipt.get("state", "")) != "AVAILABLE":
			slot = {}  # already reverted or unusable: no history to fall back to
	_revert_slot = slot
	_render_revert_slot()


func _render_revert_slot() -> void:
	for child in _receipts_list.get_children():
		_receipts_list.remove_child(child)
		child.queue_free()
	if _revert_slot.is_empty():
		var none := Label.new()
		none.text = "No reversible edit."
		_receipts_list.add_child(none)
	elif bool(_revert_slot.get("revertible", false)):
		_add_edit_receipt_row(String(_revert_slot["edit_id"]), _revert_slot.get("paths", []))
	else:
		var unavailable := Label.new()
		unavailable.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		unavailable.text = "Last edit %s changed %d path(s) but could not be backed up — no revert available. Inspect manually (git diff / git status)." % [
			String(_revert_slot.get("edit_id", "")), (_revert_slot.get("paths", []) as Array).size()]
		_receipts_list.add_child(unavailable)


# --- EngAIn editor-edit authorization -------------------------------------

func _approval_active() -> bool:
	return not _approval.is_empty() and not _approval.has("error")


func _report_once(key: String, line: String) -> void:
	if not _reported_once.has(key):
		_reported_once[key] = true
		_append_transcript(line)


func _init_approval(config: Dictionary) -> void:
	_approval = config
	if config.is_empty():
		return
	if config.has("error"):
		_status_label.text = "⚠ EngAIn edit authorization misconfigured — nothing can execute: " + String(config["error"])
		return
	_dragon_requests_label.text = "Dragon proposals awaiting approval (EngAIn-authorized, sandboxed):"
	if _bridge != null:
		_bridge.hermes_profile = String(config["hermes_profile"])  # every Foundry turn, typed or authorized
	var mode_row := HBoxContainer.new()
	var label := Label.new()
	label.text = "Approval:"
	mode_row.add_child(label)
	_approval_selector = OptionButton.new()
	_approval_selector.add_item("MANUAL_ACCEPT — click Accept & Execute", 0)
	_approval_selector.add_item("CONVERSATIONAL_ACCEPT — tell Dragon: accept <code>", 1)
	_approval_selector.tooltip_text = "How a proposal is accepted. Changing this never approves a pending proposal; both modes run through the same EngAIn authorization."
	_approval_selector.item_selected.connect(_on_approval_mode_selected)
	mode_row.add_child(_approval_selector)
	var root := get_child(0)
	root.add_child(mode_row)
	root.move_child(mode_row, 1)
	_build_mandate_ui(root)
	_poll_authority()


func _ensure_public_key() -> bool:
	if _approval_public_key != null:
		return true
	var reply := EditAuthority.post(_approval, "/editor/public_key", {})
	if int(reply["status"]) == 200:
		_approval_public_key = EditAuthority.load_public_key(String(reply["body"].get("public_key_pem", "")))
	return _approval_public_key != null


func _poll_authority() -> void:
	var reply := EditAuthority.post(_approval, "/editor/state", {"installation_id": _approval["installation_id"]})
	if int(reply["status"]) != 200 or not _ensure_public_key():
		_authority_available = false
		_approval_public_key = null  # an authority restart rotates the key; fetch it again when it is back
		_status_label.text = "⚠ EngAIn edit authority unavailable (%d) — nothing can execute." % int(reply["status"])
		_refresh_accept_buttons()
		return
	_authority_available = true
	var state: Dictionary = reply["body"]
	_scope = {"writable_path_prefixes": state.get("writable_path_prefixes", []), "protected_paths": state.get("protected_paths", [])}
	_apply_approval_mode(String(state.get("approval_mode", "")))
	_pending_count = (state.get("pending", []) as Array).size()
	_mandate_modes = state.get("mandate_modes", [])
	_update_mandate_view(state.get("mandate"), state.get("promotion"))
	var pending := {}
	for entry in state.get("pending", []):
		pending[String(entry["proposal_id"])] = entry
	var shown := {}
	for entry in HermesBridgeScript.list_pending_dragon_requests():
		var request: Dictionary = entry["request"]
		var proposal_id := String(request.get("message_id", ""))
		var path: String = entry["path"]
		if not pending.has(proposal_id):
			continue
		if String(pending[proposal_id]["body_sha256"]) != EditAuthority.sha256_text(String(request.get("body", ""))):
			_report_once("bytes:" + proposal_id, "⚠ Outbox request %s differs from the proposal registered in EngAIn; it is not shown or executable." % proposal_id)
			continue
		shown[path] = true
		if not _dragon_request_rows.has(path):
			_add_dragon_request_row(request, path, pending[proposal_id])
	for path in _dragon_request_rows.keys():
		if not shown.has(path) and path != _pending_dragon_request_path:
			_remove_dragon_request_row(path)
	_refresh_accept_buttons()
	if _busy or not _pending_grant.is_empty():
		return
	var grants := EditAuthority.post(_approval, "/editor/grants/pickup", {"installation_id": _approval["installation_id"]})
	if int(grants["status"]) != 200:
		return
	for signed in grants["body"].get("grants", []):
		if _try_execute_grant(signed):
			return
	for signed in grants["body"].get("promotions", []):
		if _try_execute_promotion(signed):
			return


func _apply_approval_mode(mode: String) -> void:
	if not EditAuthority.APPROVAL_MODES.has(mode):
		return
	_approval_mode = mode
	if _approval_selector != null:
		_approval_selector.select(EditAuthority.APPROVAL_MODES.find(mode))  # select() does not emit item_selected


func _on_approval_mode_selected(index: int) -> void:
	var wanted: String = EditAuthority.APPROVAL_MODES[index]
	if wanted != _approval_mode and _authority_available:
		var reply := EditAuthority.post(_approval["approver"], "/editor/approval_mode", {
			"installation_id": _approval["installation_id"], "mode": wanted, "previous_mode": _approval_mode})
		if int(reply["status"]) == 200:
			_approval_mode = String(reply["body"].get("approval_mode", _approval_mode))
			_status_label.text = "Approval mode is now %s. No pending proposal was approved by this change." % _approval_mode
		else:
			_append_transcript("⚠ EngAIn refused the approval-mode change: %s" % String(reply["body"].get("message", reply["status"])))
	_apply_approval_mode(_approval_mode)
	_refresh_accept_buttons()


func _refresh_accept_buttons() -> void:
	for path in _dragon_request_rows.keys():
		var entry: Dictionary = _dragon_request_rows[path]
		var button: Button = entry.get("button")
		if button == null or not is_instance_valid(button) or (entry.get("proposal", {}) as Dictionary).is_empty():
			continue
		var manual := _approval_mode == "MANUAL_ACCEPT"
		button.disabled = not (_authority_available and manual and not _busy and not bool(entry.get("accepted", false)))
		button.tooltip_text = (
			"Sends a MANUAL_ACCEPT for exactly this instruction to EngAIn. Foundry runs it only after EngAIn issues a one-time grant."
			if manual
			else "Approval mode is CONVERSATIONAL_ACCEPT: tell Dragon `accept %s`." % String(entry["proposal"].get("code", ""))
		)


func _remove_dragon_request_row(path: String) -> void:
	var entry: Variant = _dragon_request_rows.get(path)
	if typeof(entry) == TYPE_DICTIONARY:
		var row: Control = entry.get("row")
		if row != null and is_instance_valid(row):
			row.queue_free()
	_dragon_request_rows.erase(path)


func _on_accept_pressed(request: Dictionary, path: String, proposal: Dictionary) -> void:
	var entry: Dictionary = _dragon_request_rows.get(path, {})
	var reply := EditAuthority.post(_approval["approver"], "/editor/acceptances", {  # the human's approver key, never the executor's
		"installation_id": _approval["installation_id"], "proposal_id": String(proposal["proposal_id"]),
		"body_sha256": EditAuthority.sha256_text(String(request.get("body", ""))),  # the bytes shown in this row
		"channel": "MANUAL_ACCEPT", "evidence": {"dock_instance_id": "dock_%d" % get_instance_id()},
		# the scope this proposal's grant will carry, as EngAIn reports it (a construction draft's is its own folder)
		"base_scope_sha256": _current_scope_digest(proposal.get("writable_path_prefixes", _scope.get("writable_path_prefixes", [])),
			proposal.get("protected_paths", _scope.get("protected_paths", [])))})
	if int(reply["status"]) == 200:
		entry["accepted"] = true
		_status_label.text = "Accepted %s. Foundry runs it when EngAIn's grant arrives." % String(proposal.get("code", ""))
	else:
		_append_transcript("⚠ EngAIn refused the acceptance of %s: %s" % [String(proposal["proposal_id"]), String(reply["body"].get("message", reply["status"]))])
	_refresh_accept_buttons()


func _on_reject_pressed(request: Dictionary, path: String, proposal: Dictionary) -> void:
	var reply := EditAuthority.post(_approval["approver"], "/editor/rejections", {
		"installation_id": _approval["installation_id"], "proposal_id": String(proposal["proposal_id"]),
		"channel": "MANUAL_ACCEPT", "evidence": {"dock_instance_id": "dock_%d" % get_instance_id()}})
	if int(reply["status"]) == 200:
		HermesBridgeScript.mark_dragon_request_handled(path)
		_remove_dragon_request_row(path)
		_append_transcript("[rejected] " + String(request.get("body", "")))
	else:
		_append_transcript("⚠ EngAIn refused the rejection: %s" % String(reply["body"].get("message", reply["status"])))


func _find_outbox_request(proposal_id: String) -> Dictionary:
	for entry in HermesBridgeScript.list_pending_dragon_requests():
		if String(entry["request"].get("message_id", "")) == proposal_id:
			return entry
	return {}


## The one execution path for an approved proposal, whichever mode accepted it.
## Returns true when a turn was started.
func _try_execute_grant(signed: Dictionary) -> bool:
	var preview: Variant = JSON.parse_string(String(signed.get("grant_json", "")))
	if typeof(preview) != TYPE_DICTIONARY:
		return false
	var grant_id := String(preview.get("grant_id", ""))
	var proposal_id := String(preview.get("proposal_id", ""))
	if grant_id.is_empty() or EditAuthority.is_burned(grant_id):
		return false
	var found := _find_outbox_request(proposal_id)
	if found.is_empty():
		_report_once("missing:" + grant_id, "⚠ Approved proposal %s has no outbox request in this dock; not executing." % proposal_id)
		return false
	var check := EditAuthority.verify_grant(_approval_public_key, signed, _approval, String(found["request"].get("body", "")))
	if not check["ok"]:
		_report_once("refused:" + grant_id, "⚠ Grant for %s refused: %s" % [proposal_id, check["reason"]])
		return false
	var fields: Dictionary = check["fields"]
	var target := _grant_target(fields)
	if target.has("error"):
		_report_once("target:" + grant_id, "⚠ Grant for %s refused: %s" % [proposal_id, target["error"]])
		return false
	if not EditAuthority.burn(grant_id):  # persisted before consume: a restart can never reuse it
		_report_once("burn:" + grant_id, "⚠ Could not record grant %s as used; not executing." % grant_id)
		return false
	# Optimistic concurrency: EngAIn compares this with the digest recorded at approval and
	# refuses (proposal becomes stale) if anything in scope changed, e.g. a manual edit.
	var current := _current_scope_digest(fields["writable_path_prefixes"], fields["protected_paths"], String(target.get("target_root", "")))
	var consumed := EditAuthority.post(_approval, "/editor/consume", {
		"installation_id": _approval["installation_id"], "grant_id": grant_id, "proposal_id": proposal_id,
		"body_sha256": fields["body_sha256"], "current_scope_sha256": current})
	if int(consumed["status"]) != 200:
		_append_transcript("⚠ EngAIn refused to consume the grant for %s: %s" % [proposal_id, String(consumed["body"].get("message", consumed["status"]))])
		return false
	_pending_grant = fields
	_append_transcript("[authorized via %s] executing approved proposal %s" % [String(fields["channel"]), proposal_id])
	var entry: Variant = _dragon_request_rows.get(found["path"])
	if typeof(entry) == TYPE_DICTIONARY and is_instance_valid(entry["button"]):
		entry["button"].disabled = true
		entry["button"].text = "Running..."
		entry["summary"].text = "⏳ WORKING — " + String(entry["idle_text"])
	var sandbox := EditAuthority.sandbox_for(fields, _approval)
	sandbox.merge(target, true)
	found["request"]["_authorized_proposal"] = proposal_id  # dock-local marker: never sent to Foundry or Dragon
	if not String(fields.get("mandate_id", "")).is_empty():
		_checkins_without_progress = 0
		found["request"]["_mandate_id"] = String(fields["mandate_id"])  # dock-local marker: never sent to Foundry or Dragon
	_process_dragon_coordination_request(found["request"], found["path"], HermesBridgeScript.MODE_DIRECT_WRITE, sandbox)
	return true


func _report_edit_outcome(grant: Dictionary, result: Dictionary) -> void:
	var changes := EditAuthority.parse_changes(result.get("live_tree_changes", PackedStringArray()))
	var violations := EditAuthority.scope_violations(changes, grant)  # installed changes: empty by construction
	violations.append_array(PackedStringArray(result.get("stage_violations", [])))
	var changed_paths: Array = []
	for change in changes:
		changed_paths.append(String(change["path"]))
	if not violations.is_empty():
		_append_transcript("⚠ SCOPE VIOLATION in authorized edit %s (refused, nothing applied):\n    %s" % [
			String(grant["proposal_id"]), "\n    ".join(violations)])
	var reply := EditAuthority.post(_approval, "/editor/outcomes", {
		"installation_id": _approval["installation_id"], "kind": "edit", "proposal_id": grant["proposal_id"],
		"grant_id": grant["grant_id"], "edit_id": String(result.get("edit_id", "")),
		"turn_ok": bool(result.get("success", false)), "receipt_state": String(result.get("edit_receipt_state", "")),
		"changed_paths": changed_paths, "scope_violations": Array(violations)})
	if int(reply["status"]) != 200:
		_append_transcript("⚠ Edit outcome could not be recorded in EngAIn (%d): %s" % [int(reply["status"]), String(reply["body"].get("message", ""))])


func _current_scope_digest(writable_prefixes: Array, protected_paths: Array, root: String = "") -> String:
	return EditAuthority.scope_digest(HermesBridgeScript._capture_tree_fingerprint(root if not root.is_empty() else HermesBridgeScript.project_root()),
		writable_prefixes, protected_paths)


# --- Work modes: SINGLE_TASK / FULL_SCENE / ENTIRE_GAME --------------------
#
# SINGLE_TASK is the per-proposal approval above. FULL_SCENE and ENTIRE_GAME are standing
# mandates that EngAIn owns (editor_edit_authority.create_mandate): the human approves the
# mode, goal, scope, edit budget and duration once, here, with the approver key; EngAIn then
# authorizes each Dragon proposal of that mandate itself, one at a time, inside that scope only,
# until the budget, the expiry, Dragon's [MANDATE_COMPLETE] or this dock's Stop ends it. Nothing
# here can widen, extend or renew a mandate. Each iteration's report to Dragon carries the
# change, the sandboxed test result and a fresh observation (foundry_test_runner.gd); when the
# loop has been settled for mandate_idle_wakeup_s (default 300 s: no turn running, no grant,
# no proposal waiting for a human, no report Dragon has not read, no check-in in progress),
# the dock wakes Dragon with a fresh observation, at most MAX_IDLE_CHECKINS times in a row.
# ENTIRE_GAME builds in an isolated workspace (foundry_workspace.gd) that this editor never
# loads; its files reach this project only through a separately approved promotion.

func _build_mandate_ui(root: Node) -> void:
	_mandate_panel = VBoxContainer.new()
	root.add_child(_mandate_panel)
	root.move_child(_mandate_panel, 2)
	var row := HBoxContainer.new()
	_mandate_panel.add_child(row)
	var label := Label.new()
	label.text = "Work mode:"
	row.add_child(label)
	_work_mode_selector = OptionButton.new()
	_work_mode_selector.add_item("SINGLE_TASK — approve every edit", 0)
	_work_mode_selector.add_item("FULL_SCENE — standing mandate for one scene folder", 1)
	_work_mode_selector.add_item("ENTIRE_GAME — standing mandate, built in an isolated workspace", 2)
	_work_mode_selector.item_selected.connect(func(_i: int) -> void: _refresh_mandate_controls())
	row.add_child(_work_mode_selector)
	_mandate_status = Label.new()
	_mandate_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_mandate_panel.add_child(_mandate_status)
	_goal_input = TextEdit.new()
	_goal_input.placeholder_text = "The goal, in your words (Dragon must stay within it)"
	_goal_input.custom_minimum_size = Vector2(0, 60)
	_mandate_panel.add_child(_goal_input)
	var bounds := HBoxContainer.new()
	_mandate_panel.add_child(bounds)
	_scope_input = LineEdit.new()
	_scope_input.placeholder_text = "scene folder, e.g. scenes/courtyard/"
	_scope_input.custom_minimum_size = Vector2(220, 0)
	bounds.add_child(_scope_input)
	_source_selector = OptionButton.new()
	_source_selector.add_item("New empty game", 0)
	_source_selector.add_item("Copy of this project", 1)
	_source_selector.add_item("Copy of the project at path:", 2)
	bounds.add_child(_source_selector)
	_source_path_input = LineEdit.new()
	_source_path_input.placeholder_text = "/absolute/path/to/project"
	_source_path_input.custom_minimum_size = Vector2(200, 0)
	bounds.add_child(_source_path_input)
	_workspace_name_input = LineEdit.new()
	_workspace_name_input.placeholder_text = "game name"
	bounds.add_child(_workspace_name_input)
	var limits := HBoxContainer.new()
	_mandate_panel.add_child(limits)
	var edits_label := Label.new()
	edits_label.text = "Max edits:"
	limits.add_child(edits_label)
	_max_edits_input = SpinBox.new()
	_max_edits_input.min_value = 1
	_max_edits_input.max_value = 500
	_max_edits_input.value = 20
	limits.add_child(_max_edits_input)
	var hours_label := Label.new()
	hours_label.text = "Hours:"
	limits.add_child(hours_label)
	_hours_input = SpinBox.new()
	_hours_input.min_value = 0.25
	_hours_input.max_value = 24
	_hours_input.step = 0.25
	_hours_input.value = 2
	limits.add_child(_hours_input)
	_approve_mandate_button = Button.new()
	_approve_mandate_button.text = "Approve standing mandate…"
	_approve_mandate_button.pressed.connect(_on_approve_mandate_pressed)
	limits.add_child(_approve_mandate_button)
	_stop_mandate_button = Button.new()
	_stop_mandate_button.text = "Stop mandate"
	_stop_mandate_button.tooltip_text = "Revokes the mandate in EngAIn now. An edit already running is discarded and reported as failed."
	_stop_mandate_button.pressed.connect(_on_stop_mandate_pressed)
	limits.add_child(_stop_mandate_button)
	var promo := HBoxContainer.new()
	_mandate_panel.add_child(promo)
	_review_promotion_button = Button.new()
	_review_promotion_button.text = "Review promotion into this project"
	_review_promotion_button.pressed.connect(_on_review_promotion_pressed)
	promo.add_child(_review_promotion_button)
	_promotion_editor_code = CheckBox.new()
	_promotion_editor_code.visible = false
	promo.add_child(_promotion_editor_code)
	_approve_promotion_button = Button.new()
	_approve_promotion_button.text = "Approve promotion"
	_approve_promotion_button.disabled = true
	_approve_promotion_button.pressed.connect(_on_approve_promotion_pressed)
	promo.add_child(_approve_promotion_button)
	_mandate_confirm = ConfirmationDialog.new()
	_mandate_confirm.title = "Approve standing mandate"
	_mandate_confirm.confirmed.connect(_create_mandate)
	add_child(_mandate_confirm)
	_refresh_mandate_controls()


func _selected_work_mode() -> String:
	return WORK_MODES[_work_mode_selector.selected] if _work_mode_selector != null else "SINGLE_TASK"


func _mandate_live() -> bool:
	return String(_mandate.get("state", "")) in ["ACTIVE", "EXHAUSTED"]


func _update_mandate_view(mandate: Variant, promotion: Variant) -> void:
	_mandate = (mandate as Dictionary).duplicate(true) if typeof(mandate) == TYPE_DICTIONARY else {}
	_promotion_state = (promotion as Dictionary).duplicate(true) if typeof(promotion) == TYPE_DICTIONARY else {}
	_refresh_mandate_controls()


func _refresh_mandate_controls() -> void:
	if _mandate_panel == null:
		return
	var live := _mandate_live()
	if live:
		_work_mode_selector.select(WORK_MODES.find(String(_mandate.get("mode", "SINGLE_TASK"))))
	_work_mode_selector.disabled = live
	var mode := _selected_work_mode()
	var permitted := _mandate_modes
	for i in WORK_MODES.size():
		_work_mode_selector.set_item_disabled(i, i > 0 and not permitted.has(WORK_MODES[i]) and not live)
	for control in [_goal_input, _max_edits_input, _hours_input, _approve_mandate_button]:
		control.visible = mode != "SINGLE_TASK" and not live
	_scope_input.visible = mode == "FULL_SCENE" and not live
	for control in [_source_selector, _source_path_input, _workspace_name_input]:
		control.visible = mode == "ENTIRE_GAME" and not live
	_approve_mandate_button.disabled = not _authority_available or (mode == "ENTIRE_GAME" and String(_approval.get("workspace_root", "")).is_empty())
	_stop_mandate_button.visible = live
	var ended_game := not _mandate.is_empty() and not live and String(_mandate.get("mode", "")) == "ENTIRE_GAME"
	_review_promotion_button.visible = ended_game and String(_promotion_state.get("state", "")) != "COMPLETED"
	if _mandate.is_empty():
		_mandate_status.text = "No standing mandate." if mode != "SINGLE_TASK" else ""
	else:
		var left := int(_mandate.get("expires_at", 0)) - int(Time.get_unix_time_from_system())
		_mandate_status.text = "Mandate %s (%s) %s — edit %d of %d authorized%s. Goal: %s%s" % [
			String(_mandate.get("mandate_id", "")), String(_mandate.get("mode", "")), String(_mandate.get("state", "")),
			int(_mandate.get("edits_authorized", 0)), int(_mandate.get("max_edits", 0)),
			", %d min left" % maxi(left / 60, 0) if live else " (%s)" % String(_mandate.get("end_reason", "")),
			String(_mandate.get("goal", "")).left(200),
			"\n⏸ Dragon proposed nothing after %d check-ins; the mandate is still active — Stop it or talk to Dragon." % MAX_IDLE_CHECKINS
			if live and _checkins_without_progress >= MAX_IDLE_CHECKINS else ""]


func _on_approve_mandate_pressed() -> void:
	var request := _mandate_request()
	if request.has("error"):
		_append_transcript("⚠ " + String(request["error"]))
		return
	_mandate_confirm.dialog_text = ("Approve this standing mandate? EngAIn will authorize up to %d edit(s) by Dragon and "
		+ "Foundry, one at a time, without asking you again, until %s from now, inside:\n  %s\nGoal:\n%s\n\n"
		+ "Nothing outside this scope can be written. Stop mandate ends it at any time.") % [
		int(request["max_edits"]), "%.2f h" % (float(request["ttl_s"]) / 3600.0),
		"isolated workspace %s (game/)" % request["workspace_id"] if request["mode"] == "ENTIRE_GAME" else ", ".join(request["writable_path_prefixes"]),
		String(request["goal"])]
	_mandate_confirm.popup_centered()


## The exact mandate the human is approving, from the panel. {"error": ...} when incomplete.
func _mandate_request() -> Dictionary:
	var mode := _selected_work_mode()
	var goal := _goal_input.text.strip_edges()
	if mode == "SINGLE_TASK" or goal.is_empty():
		return {"error": "Choose FULL_SCENE or ENTIRE_GAME and state the goal first."}
	var request := {"installation_id": _approval["installation_id"], "mode": mode, "goal": goal,
		"max_edits": int(_max_edits_input.value), "ttl_s": clampi(int(_hours_input.value * 3600.0), 60, 86400),
		"evidence": {"dock_instance_id": "dock_%d" % get_instance_id()}}
	if mode == "FULL_SCENE":
		var folder := _scope_input.text.strip_edges()
		folder = folder if folder.ends_with("/") else folder + "/"
		if not EditAuthority.safe_relative(folder):
			return {"error": "The scene folder must be a project-relative folder such as scenes/courtyard/."}
		request.merge({"writable_path_prefixes": [folder], "workspace_id": ""})
	else:
		if String(_approval.get("workspace_root", "")).is_empty():
			return {"error": "ENTIRE_GAME needs workspace_root in the approval config."}
		var slug := _workspace_name_input.text.strip_edges().to_lower()
		var clean := ""
		for c in slug:
			clean += c if (c >= "a" and c <= "z") or (c >= "0" and c <= "9") else "_"
		request.merge({"writable_path_prefixes": ["game/"],
			"workspace_id": "ws_%s_%s" % [clean.left(40) if not clean.is_empty() else "game", "%06x" % (randi() % 0x1000000)]})
	return request


func _create_mandate() -> void:
	var request := _mandate_request()
	if request.has("error"):
		_append_transcript("⚠ " + String(request["error"]))
		return
	var source := ""
	if request["mode"] == "ENTIRE_GAME":
		source = ["", HermesBridgeScript.project_root().trim_suffix("/"), _source_path_input.text.strip_edges()][_source_selector.selected]
	var reply := EditAuthority.post(_approval["approver"], "/editor/mandates", request)  # the human's approver key
	if int(reply["status"]) != 200:
		_append_transcript("⚠ EngAIn refused the mandate: %s" % String(reply["body"].get("message", reply["status"])))
		return
	var mandate: Dictionary = reply["body"]
	if request["mode"] == "FULL_SCENE":
		# A folder that does not exist yet stays read-only in the sandbox: create exactly the approved one.
		var folder := HermesBridgeScript.project_root().trim_suffix("/").path_join(String(request["writable_path_prefixes"][0]).trim_suffix("/"))
		if EditAuthority.link_in_path(folder.get_base_dir()) or (not DirAccess.dir_exists_absolute(folder) and DirAccess.make_dir_recursive_absolute(folder) != OK):
			EditAuthority.post(_approval["approver"], "/editor/mandates/revoke", {"installation_id": _approval["installation_id"],
				"mandate_id": mandate["mandate_id"], "evidence": request["evidence"]})
			_append_transcript("⚠ The scene folder %s could not be created safely; the mandate was stopped." % folder)
			return
	if request["mode"] == "ENTIRE_GAME":
		var made := FoundryWorkspace.create(_approval["workspace_root"], String(mandate["workspace_id"]), source,
			_workspace_name_input.text.strip_edges())
		if not made["ok"]:
			EditAuthority.post(_approval["approver"], "/editor/mandates/revoke", {"installation_id": _approval["installation_id"],
				"mandate_id": mandate["mandate_id"], "evidence": request["evidence"]})
			_append_transcript("⚠ The workspace could not be created (%s); the mandate was stopped." % made["reason"])
			return
		var workspaces := EditAuthority._read_json_dict(WORKSPACES_PATH)
		workspaces.erase("_corrupt")
		workspaces[String(mandate["workspace_id"])] = {"container": made["container"], "source": source}
		EditAuthority._write_json_atomic(WORKSPACES_PATH, workspaces)
		_append_transcript("[workspace] %s: %s (%d file(s) copied%s)" % [mandate["workspace_id"], made["container"], made["copied"],
			", skipped links/special files: " + ", ".join(made["skipped"]) if not (made["skipped"] as Array).is_empty() else ""])
	_update_mandate_view(mandate, _promotion_state)
	_append_transcript("[mandate approved] %s %s — up to %d edit(s): %s" % [mandate["mandate_id"], mandate["mode"],
		int(mandate["max_edits"]), mandate["goal"]])
	_checkins_without_progress = 0
	_start_checkin("A standing mandate was approved by the human. Look at the observation and send the first [EDITOR_REQUEST].")


func _on_stop_mandate_pressed() -> void:
	if _mandate.is_empty():
		return
	var reply := EditAuthority.post(_approval["approver"], "/editor/mandates/revoke", {
		"installation_id": _approval["installation_id"], "mandate_id": _mandate["mandate_id"],
		"evidence": {"dock_instance_id": "dock_%d" % get_instance_id()}})
	if not _pending_grant.is_empty() and String(_pending_grant.get("mandate_id", "")) == String(_mandate["mandate_id"]):
		_bridge.request_abort_apply()
	if int(reply["status"]) == 200:
		_update_mandate_view(reply["body"], _promotion_state)
		_append_transcript("[mandate stopped] %s" % _mandate["mandate_id"])
	else:
		_append_transcript("⚠ EngAIn refused the Stop: %s" % String(reply["body"].get("message", reply["status"])))


## Where a mandate grant runs. {} = this project; a workspace for ENTIRE_GAME; {"error"} = refuse.
func _grant_target(fields: Dictionary) -> Dictionary:
	var mandate_id := String(fields.get("mandate_id", ""))
	if mandate_id.is_empty():
		return {}
	if String(_mandate.get("mandate_id", "")) != mandate_id or not _mandate_live():
		return {"error": "the grant names mandate %s, which this dock does not show as active" % mandate_id}
	var workspace_id := String(fields.get("workspace_id", ""))
	if workspace_id.is_empty():
		return {}
	var container := _workspace_container(workspace_id)
	if container.is_empty():
		return {"error": "workspace %s is not one this dock created" % workspace_id}
	return {"target_root": container, "test_prefix": FoundryWorkspace.GAME_DIR + "/",
		"target_label": "game workspace (isolated; the open editor never loads it; the Godot project is game/)"}


func _workspace_container(workspace_id: String) -> String:
	var entry: Variant = EditAuthority._read_json_dict(WORKSPACES_PATH).get(workspace_id, {})
	var container := String((entry as Dictionary).get("container", "")) if typeof(entry) == TYPE_DICTIONARY else ""
	var expected := FoundryWorkspace.container(String(_approval.get("workspace_root", "")), workspace_id)
	if container.is_empty() or container != expected or EditAuthority.link_in_path(container) \
			or not FileAccess.file_exists(FoundryWorkspace.game_root(container).path_join("project.godot")):
		return ""
	return container


## The mandate loop is settled: nothing is running, waiting for a human, or unread by Dragon.
func _mandate_settled() -> bool:
	if _busy or not _pending_grant.is_empty() or _observation_running or _pending_count > 0 or not _promotion.is_empty():
		return false
	return not _report_unread()


## A report is still in Dragon's inbox. Dragon's adapter delivers it in its own serialized turn
## (no player message needed); it only stays there while Dragon's worker is not running or busy.
func _report_unread() -> bool:
	var inbox := HermesBridgeScript.COORDINATION_INBOX_DIR
	if not inbox.is_empty() and DirAccess.dir_exists_absolute(inbox):
		for name in DirAccess.get_files_at(inbox):
			if name.begins_with("editor_report."):
				return true
	return false


func _tick_mandate_idle() -> void:
	var active := String(_mandate.get("state", "")) == "ACTIVE"
	var unread := active and _report_unread()
	if not unread:
		_unread_since_msec = -1
		_unread_noted = false
	elif _unread_since_msec < 0:
		_unread_since_msec = Time.get_ticks_msec()
	elif not _unread_noted and Time.get_ticks_msec() - _unread_since_msec >= int(_approval.get("mandate_idle_wakeup_s", EditAuthority.MANDATE_IDLE_WAKEUP_S)) * 1000:
		# No second check-in on top of an unread one: say it once and keep waiting.
		_unread_noted = true
		_append_transcript("⚠ Dragon has not read the last report for %d s. Its worker delivers reports on its own; check that Dragon is running." % int(_approval.get("mandate_idle_wakeup_s", 300)))
	if not active or _checkins_without_progress >= MAX_IDLE_CHECKINS or not _mandate_settled():
		_settled_since_msec = -1
		return
	var now := Time.get_ticks_msec()
	if _settled_since_msec < 0:
		_settled_since_msec = now
	elif now - _settled_since_msec >= int(_approval.get("mandate_idle_wakeup_s", EditAuthority.MANDATE_IDLE_WAKEUP_S)) * 1000:
		_start_checkin("The loop has been idle for %d s and the mandate is still active. Look at the observation and send the next [EDITOR_REQUEST], or [MANDATE_COMPLETE] if the goal is met." % int(_approval.get("mandate_idle_wakeup_s", 300)))


func _start_checkin(reason: String) -> void:
	_settled_since_msec = -1
	var root := HermesBridgeScript.project_root().trim_suffix("/")
	var scene := ""
	if String(_mandate.get("workspace_id", "")).is_empty():
		var prefix := String((_mandate.get("writable_path_prefixes", [""]) as Array)[0])
		var names := DirAccess.get_files_at(root.path_join(prefix)) if DirAccess.dir_exists_absolute(root.path_join(prefix)) else PackedStringArray()
		for name in names:
			if scene.is_empty() and name.ends_with(".tscn"):
				scene = "res://" + prefix.path_join(name)   # observe the scene being built
	else:
		var container := _workspace_container(String(_mandate["workspace_id"]))
		if container.is_empty():
			_append_transcript("⚠ Mandate check-in skipped: the workspace is missing.")
			return
		root = FoundryWorkspace.game_root(container)
	var sandbox := EditAuthority.conversation_sandbox(_approval)
	sandbox["mailbox_root"] = HermesBridgeScript.COORDINATION_ROOT.get_base_dir().get_base_dir()
	_checkin_reason = reason
	_observation_running = _bridge.observe(root, scene, sandbox)


func _on_checkin_observation(result: Dictionary) -> void:
	_observation_running = false
	if String(_mandate.get("state", "")) != "ACTIVE":
		return
	var report := HermesBridgeScript.build_checkin_report(result.get("observation", {}), _mandate, _checkin_reason)
	_last_observation_ref = HermesBridgeScript.link_observation(report, _last_observation_ref)
	if HermesBridgeScript.write_report_dict(report) != OK:
		_append_transcript("⚠ Could not deliver the mandate check-in to Dragon.")
		return
	_checkins_without_progress += 1
	_append_transcript("[editor→dragon] mandate check-in %d/%d: %s" % [_checkins_without_progress, MAX_IDLE_CHECKINS,
		String(result.get("observation", {}).get("summary", ""))])
	_refresh_mandate_controls()


# --- Promotion: an ended ENTIRE_GAME workspace into this project ----------

var _promotion_review: Dictionary = {}


func _on_review_promotion_pressed() -> void:
	_promotion_review = {}
	_approve_promotion_button.disabled = true
	_promotion_editor_code.visible = false
	if _mandate_live():
		_append_transcript("⚠ The mandate is still running: stop it or let Dragon finish before reviewing a promotion.")
		return
	var workspace_id := String(_mandate.get("workspace_id", ""))
	var container := _workspace_container(workspace_id)
	var project := HermesBridgeScript.project_root().trim_suffix("/")
	if container.is_empty():
		_append_transcript("⚠ Workspace %s is missing; nothing to promote." % workspace_id)
		return
	if String(FoundryWorkspace.load_seed(container).get("source", "")) != project:
		_append_transcript("[promotion] %s was not built from this project, so it is its own game at %s. Nothing is written back." % [
			workspace_id, FoundryWorkspace.game_root(container)])
		return
	var review := FoundryWorkspace.promotion_manifest(container, project, _scope.get("writable_path_prefixes", []),
		_scope.get("protected_paths", []))
	var lines := "[promotion review] %s → this project:" % workspace_id
	var code := 0
	for e in review["entries"]:
		lines += "\n    %s%s" % [e["path"], "  ⚠ EDITOR-EXECUTABLE (%s)" % e["reason"] if e["editor_code"] else ""]
		code += 1 if e["editor_code"] else 0
	for key in ["outside_scope", "conflicts", "deleted_in_workspace", "irregular"]:
		for path in review[key]:
			lines += "\n    not promoted (%s): %s" % [key.replace("_", " "), path]
	_append_transcript(lines)
	if not review["promotable"]:
		_append_transcript("Promotion is not possible as reviewed (nothing to copy, files changed here since the copy, or irregular files).")
		return
	_promotion_review = {"entries": review["entries"], "container": container, "mandate_id": String(_mandate["mandate_id"])}
	_promotion_editor_code.visible = code > 0
	_promotion_editor_code.button_pressed = false
	_promotion_editor_code.text = "Also promote %d editor-executable file(s) — they will run inside this editor" % code
	_approve_promotion_button.disabled = false


func _on_approve_promotion_pressed() -> void:
	if _promotion_review.is_empty():
		return
	var reply := EditAuthority.post(_approval["approver"], "/editor/promotions", {
		"installation_id": _approval["installation_id"], "mandate_id": _promotion_review["mandate_id"],
		"manifest": FoundryWorkspace.engain_manifest(_promotion_review["entries"]),
		"base_scope_sha256": _current_scope_digest(_scope.get("writable_path_prefixes", []), _scope.get("protected_paths", [])),
		"allow_editor_code": _promotion_editor_code.visible and _promotion_editor_code.button_pressed,
		"evidence": {"dock_instance_id": "dock_%d" % get_instance_id()}})
	_approve_promotion_button.disabled = true
	if int(reply["status"]) != 200:
		_append_transcript("⚠ EngAIn refused the promotion: %s" % String(reply["body"].get("message", reply["status"])))
		return
	_promotion = {"promotion_id": String(reply["body"]["promotion_id"]), "manifest_sha256": String(reply["body"]["manifest_sha256"]),
		"entries": _promotion_review["entries"], "container": _promotion_review["container"]}
	_promotion_review = {}
	_append_transcript("[promotion approved] %s — runs when EngAIn's grant arrives." % _promotion["promotion_id"])


func _try_execute_promotion(signed: Dictionary) -> bool:
	var preview: Variant = JSON.parse_string(String(signed.get("grant_json", "")))
	if typeof(preview) != TYPE_DICTIONARY or _promotion.is_empty() or _busy \
			or String(preview.get("promotion_id", "")) != String(_promotion["promotion_id"]):
		return false
	var grant_id := String(preview.get("grant_id", ""))
	var check := EditAuthority.verify_promotion_grant(_approval_public_key, signed, _approval, String(_promotion["manifest_sha256"]))
	if not check["ok"] or grant_id.is_empty() or EditAuthority.is_burned(grant_id) or not EditAuthority.burn(grant_id):
		_report_once("promotion:" + grant_id, "⚠ Promotion grant refused: %s" % String(check.get("reason", "already used")))
		return false
	var fields: Dictionary = check["fields"]
	var consumed := EditAuthority.post(_approval, "/editor/promotions/consume", {
		"installation_id": _approval["installation_id"], "grant_id": grant_id, "promotion_id": fields["promotion_id"],
		"manifest_sha256": fields["manifest_sha256"],
		"current_scope_sha256": _current_scope_digest(_scope.get("writable_path_prefixes", []), _scope.get("protected_paths", []))})
	var promotion := _promotion
	_promotion = {}
	if int(consumed["status"]) != 200:
		_append_transcript("⚠ EngAIn refused the promotion: %s" % String(consumed["body"].get("message", consumed["status"])))
		return false
	var installed := FoundryWorkspace.install_promotion(promotion["container"], HermesBridgeScript.project_root(), promotion["entries"])
	var changed: Array = (installed["installed"] as Dictionary).keys()
	changed.sort()
	var reply := EditAuthority.post(_approval, "/editor/outcomes", {
		"installation_id": _approval["installation_id"], "kind": "promotion", "promotion_id": fields["promotion_id"],
		"grant_id": grant_id, "edit_id": String(installed["edit_id"]), "ok": String(installed["status"]) == "applied",
		"receipt_state": String(installed["receipt_state"]), "changed_paths": changed})
	if not String(installed["edit_id"]).is_empty():
		_set_revert_slot(String(installed["edit_id"]), installed["receipt_paths"], String(installed["receipt_state"]))
	_append_transcript("[promotion %s] %s: %d file(s) copied into this project%s" % [fields["promotion_id"], installed["status"],
		changed.size(), "" if String(installed["status"]) == "applied" else " — " + String(installed["reason"])])
	if int(reply["status"]) != 200:
		_append_transcript("⚠ Promotion outcome could not be recorded in EngAIn (%d)." % int(reply["status"]))
	return true
