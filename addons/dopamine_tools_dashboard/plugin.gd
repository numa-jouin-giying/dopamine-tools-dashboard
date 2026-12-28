@tool
extends EditorPlugin

const Dashboard := preload("dashboard.gd")

const SETTINGS := [
	{"name": "dopamine_tools/runner_path", "type": TYPE_STRING, "hint": PROPERTY_HINT_GLOBAL_DIR, "default": ""},
	{"name": "dopamine_tools/python_bin", "type": TYPE_STRING, "hint": PROPERTY_HINT_GLOBAL_FILE, "default": ""},
	{"name": "dopamine_tools/stale_after_seconds", "type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": "1.0,3600.0,1.0,or_greater", "default": 30.0},
	{"name": "dopamine_tools/heartbeat_interval_seconds", "type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": "1.0,300.0,1.0,or_greater", "default": 5.0},
	{"name": "dopamine_tools/auto_start_runner", "type": TYPE_BOOL, "default": true},
]

const TaskBoard := preload("task_board.gd")
var _board: TaskBoard
var _dashboard: Dashboard
var _runner_pid: int = -1


func _has_main_screen() -> bool:
	return true


func _get_plugin_name() -> String:
	return "Tasks"


func _get_plugin_icon() -> Texture2D:
	return EditorInterface.get_base_control().get_theme_icon("GraphEdit", "EditorIcons")


func _make_visible(enabled: bool) -> void:
	if _board:
		_board.visible = enabled


func _enter_tree() -> void:
	_register_settings()
	_dashboard = Dashboard.new()
	_dashboard.name = "Dopamine Tools"
	_dashboard.tasks_requested.connect(func(): EditorInterface.set_main_screen_editor(_get_plugin_name()))
	_dashboard.start_requested.connect(_start_runner)
	_dashboard.stop_requested.connect(_stop_runner)
	_dashboard.restart_requested.connect(_restart_runner)
	add_control_to_bottom_panel(_dashboard, "Dopamine Tools")
	_dashboard.set_managed_pid(_runner_pid)
	_board = TaskBoard.new()
	_board.hide()
	_board.review_requested.connect(_dashboard.reviews.open_task)
	_dashboard.reviews.visibility_changed.connect(_board.refresh)
	EditorInterface.get_editor_main_screen().add_child(_board)
	if bool(ProjectSettings.get_setting("dopamine_tools/auto_start_runner")):
		_start_runner()


func _exit_tree() -> void:
	_stop_runner()
	if _board:
		_board.queue_free()
		_board = null
	if _dashboard:
		remove_control_from_bottom_panel(_dashboard)
		_dashboard.queue_free()
		_dashboard = null


func _register_settings() -> void:
	var dirty := false
	for info in SETTINGS:
		var key: String = info["name"]
		var default_value = info["default"]
		if not ProjectSettings.has_setting(key):
			ProjectSettings.set_setting(key, default_value)
			dirty = true
		ProjectSettings.set_initial_value(key, default_value)
		var prop := {"name": key, "type": info["type"]}
		if info.has("hint"):
			prop["hint"] = info["hint"]
		if info.has("hint_string"):
			prop["hint_string"] = info["hint_string"]
		ProjectSettings.add_property_info(prop)
	if dirty:
		ProjectSettings.save()


func _runner_dir() -> String:
	return str(ProjectSettings.get_setting("dopamine_tools/runner_path")).strip_edges()


func _python_bin() -> String:
	var p: String = str(ProjectSettings.get_setting("dopamine_tools/python_bin")).strip_edges()
	if p != "":
		return p
	var dir := _runner_dir()
	if dir == "":
		return "python3"
	return dir.path_join(".venv/bin/python")


func _runner_already_alive() -> bool:
	var dir := _runner_dir()
	if dir == "":
		return false
	var hb := dir.path_join("logs/heartbeat")
	if not FileAccess.file_exists(hb):
		return false
	var f := FileAccess.open(hb, FileAccess.READ)
	if f == null:
		return false
	var ts := f.get_as_text().strip_edges().to_float()
	if ts <= 0.0:
		return false
	var stale := float(ProjectSettings.get_setting("dopamine_tools/stale_after_seconds"))
	return Time.get_unix_time_from_system() - ts <= stale


func _start_runner() -> void:
	if _runner_pid > 0:
		return
	var dir := _runner_dir()
	if dir == "":
		push_warning("dopamine_tools/runner_path is not set")
		return
	if _runner_already_alive():
		print("[dopamine_tools] runner already alive, skipping start")
		return
	var python := _python_bin()
	var pid := OS.create_process(python, [dir.path_join("runner.py"), "--watch"])
	if pid > 0:
		_runner_pid = pid
		print("[dopamine_tools] runner started pid=%d" % pid)
	else:
		push_warning("Failed to start runner (python=%s, dir=%s)" % [python, dir])
	if _dashboard:
		_dashboard.set_managed_pid(_runner_pid)


func _stop_runner() -> void:
	if _runner_pid > 0:
		OS.kill(_runner_pid)
		print("[dopamine_tools] runner stopped pid=%d" % _runner_pid)
		_runner_pid = -1
		_clear_runner_heartbeat()
	if _dashboard:
		_dashboard.set_managed_pid(_runner_pid)


func _clear_runner_heartbeat() -> void:
	var dir := _runner_dir()
	if dir == "":
		return
	var hb := dir.path_join("logs/heartbeat")
	if FileAccess.file_exists(hb):
		DirAccess.remove_absolute(hb)


func _restart_runner() -> void:
	_stop_runner()
	_start_runner()
