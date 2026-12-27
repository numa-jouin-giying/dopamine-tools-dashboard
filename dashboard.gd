@tool
extends VBoxContainer

signal start_requested
signal stop_requested
signal restart_requested

var _editor_hb_label: Label
var _runner_hb_label: Label
var _pid_label: Label
var _editor_timer: Timer
var _poll_timer: Timer
var _managed_pid: int = -1


func _ready() -> void:
	custom_minimum_size = Vector2(0, 140)
	add_theme_constant_override("separation", 4)

	var title := Label.new()
	title.text = "Dopamine Tools Dashboard"
	title.add_theme_font_size_override("font_size", 16)
	add_child(title)

	_editor_hb_label = Label.new()
	_runner_hb_label = Label.new()
	_pid_label = Label.new()
	add_child(_editor_hb_label)
	add_child(_runner_hb_label)
	add_child(_pid_label)

	var buttons := HBoxContainer.new()
	var start := Button.new()
	start.text = "Start Runner"
	start.pressed.connect(func(): start_requested.emit())
	buttons.add_child(start)
	var stop := Button.new()
	stop.text = "Stop Runner"
	stop.pressed.connect(func(): stop_requested.emit())
	buttons.add_child(stop)
	var restart := Button.new()
	restart.text = "Restart Runner"
	restart.pressed.connect(func(): restart_requested.emit())
	buttons.add_child(restart)
	add_child(buttons)

	_editor_timer = Timer.new()
	var interval := float(ProjectSettings.get_setting("dopamine_tools/heartbeat_interval_seconds"))
	_editor_timer.wait_time = max(1.0, interval)
	_editor_timer.timeout.connect(_write_editor_heartbeat)
	add_child(_editor_timer)
	_editor_timer.start()

	_poll_timer = Timer.new()
	_poll_timer.wait_time = 2.0
	_poll_timer.timeout.connect(_refresh)
	add_child(_poll_timer)
	_poll_timer.start()

	_write_editor_heartbeat()
	_refresh()


func set_managed_pid(pid: int) -> void:
	_managed_pid = pid
	if _pid_label:
		_refresh()


func _runner_dir() -> String:
	return str(ProjectSettings.get_setting("dopamine_tools/runner_path")).strip_edges()


func _editor_hb_path() -> String:
	var dir := _runner_dir()
	if dir == "":
		return ""
	return dir.path_join("logs/editor-heartbeat")


func _runner_hb_path() -> String:
	var dir := _runner_dir()
	if dir == "":
		return ""
	return dir.path_join("logs/heartbeat")


func _write_editor_heartbeat() -> void:
	var path := _editor_hb_path()
	if path == "":
		return
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return
	f.store_string("%f\n" % Time.get_unix_time_from_system())
	f.close()


func _read_ts(path: String) -> float:
	if path == "" or not FileAccess.file_exists(path):
		return -1.0
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1.0
	return f.get_as_text().strip_edges().to_float()


func _refresh() -> void:
	var stale := float(ProjectSettings.get_setting("dopamine_tools/stale_after_seconds"))
	var now := Time.get_unix_time_from_system()
	_editor_hb_label.text = "Editor: %s" % _status(_read_ts(_editor_hb_path()), now, stale)
	_runner_hb_label.text = "Runner: %s" % _status(_read_ts(_runner_hb_path()), now, stale)
	if _managed_pid > 0:
		_pid_label.text = "Managed PID: %d" % _managed_pid
	else:
		_pid_label.text = "Managed PID: (not launched by this editor)"


func _status(ts: float, now: float, stale: float) -> String:
	if ts <= 0.0:
		return "missing"
	var age := now - ts
	if age <= stale:
		return "ALIVE (age=%.1fs)" % age
	return "STALE (age=%.1fs)" % age
