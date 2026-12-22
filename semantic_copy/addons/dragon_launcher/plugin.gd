@tool
extends EditorPlugin

## Editor toolbar control: "Launch Dragon" + a status line. Independent of every other
## plugin (in particular the Hermes Editor / Foundry dock): it only calls the project's
## own Dragon launcher through dragon_launcher.gd. Nothing runs at editor start except
## building the button; the editor stays fully usable with Dragon and EngAIn offline.

const Launcher := preload("dragon_launcher.gd")
const REFRESH_SEC := 3.0

var _row: HBoxContainer
var _button: Button
var _status: Label
var _timer: Timer
var _started_pid := 0
var _last_message := ""


func _enter_tree() -> void:
	_row = HBoxContainer.new()
	_button = Button.new()
	_button.text = "Launch Dragon"
	_button.tooltip_text = "Starts res://dragon/launch_dragon_installation.sh (Dragon's own launcher). Requires the shared presence coordinator; never edits the project."
	_button.pressed.connect(_on_launch_pressed)
	_row.add_child(_button)
	_status = Label.new()
	_row.add_child(_status)
	add_control_to_container(CONTAINER_TOOLBAR, _row)
	_timer = Timer.new()
	_timer.wait_time = REFRESH_SEC
	_timer.timeout.connect(_refresh)
	_row.add_child(_timer)
	_timer.start()
	_refresh()


func _exit_tree() -> void:
	if is_instance_valid(_row):
		remove_control_from_container(CONTAINER_TOOLBAR, _row)
		_row.queue_free()
	_row = null


func _on_launch_pressed() -> void:
	var result: Dictionary = Launcher.launch(_started_pid)
	if result["launched"]:
		_started_pid = int(result["pid"])
	_last_message = String(result["message"])
	_refresh()


## File reads only (no network): whether Dragon is running, without launching anything.
func _refresh() -> void:
	if _started_pid > 0 and not OS.is_process_running(_started_pid):
		_started_pid = 0
		_last_message = "Dragon's launcher exited."
	var info: Dictionary = Launcher.inspect()
	var running := int(info["running_pid"])
	_button.disabled = not info["ok"] or (_started_pid > 0)   # never offer a duplicate launch
	if running > 0:
		_status.text = "Dragon running (pid %d)" % running
	elif not _last_message.is_empty():
		_status.text = _last_message
	else:
		_status.text = "Dragon offline" if info["ok"] else String(info["message"])
	_status.tooltip_text = _status.text
