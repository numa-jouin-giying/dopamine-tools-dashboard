@tool
extends VBoxContainer

signal tasks_requested
signal start_requested
signal stop_requested
signal restart_requested

const COLOR_ALIVE := Color(0.30, 0.85, 0.35)
const COLOR_STALE := Color(0.95, 0.80, 0.20)
const COLOR_DEAD := Color(0.90, 0.25, 0.25)

var _editor_dot: Label
var _editor_text: Label
var _runner_dot: Label
var _runner_text: Label
var reviews := preload("review_dialog.gd").new()
var _task_label: Label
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

	var editor_row := HBoxContainer.new()
	_editor_dot = _make_dot()
	_editor_text = Label.new()
	editor_row.add_child(_editor_dot)
	editor_row.add_child(_editor_text)
	add_child(editor_row)

	var runner_panel := PanelContainer.new()
	runner_panel.add_theme_stylebox_override("panel", _make_runner_frame())
	var runner_box := VBoxContainer.new()
	runner_box.add_theme_constant_override("separation", 4)

	var runner_title := Label.new()
	runner_title.text = "AI Task Runner"
	runner_title.add_theme_font_size_override("font_size", 13)
	runner_box.add_child(runner_title)

	var runner_row := HBoxContainer.new()
	_runner_dot = _make_dot()
	_runner_text = Label.new()
	runner_row.add_child(_runner_dot)
	runner_row.add_child(_runner_text)
	runner_box.add_child(runner_row)

	_task_label = Label.new()
	_task_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_task_label.custom_minimum_size.x = 200
	runner_box.add_child(_task_label)

	_pid_label = Label.new()
	runner_box.add_child(_pid_label)

	var buttons := HBoxContainer.new()
	var start := Button.new()
	start.text = "Start"
	start.pressed.connect(func(): start_requested.emit())
	buttons.add_child(start)
	var stop := Button.new()
	stop.text = "Stop"
	stop.pressed.connect(func(): stop_requested.emit())
	buttons.add_child(stop)
	var restart := Button.new()
	restart.text = "Restart"
	restart.pressed.connect(func(): restart_requested.emit())
	buttons.add_child(restart)
	add_child(reviews)
	var review_button := Button.new()
	review_button.text = "質問とレビュー"
	review_button.pressed.connect(func(): reviews.popup_centered_clamped(Vector2i(780, 560)))
	buttons.add_child(review_button)
	var tasks_button := Button.new()
	tasks_button.text = "Tasks を開く"
	tasks_button.pressed.connect(func(): tasks_requested.emit())
	buttons.add_child(tasks_button)
	runner_box.add_child(buttons)

	runner_panel.add_child(runner_box)
	add_child(runner_panel)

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


func _make_dot() -> Label:
	var l := Label.new()
	l.text = "●"
	l.add_theme_font_size_override("font_size", 20)
	l.custom_minimum_size = Vector2(24, 0)
	return l


func _make_runner_frame() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = Color(1, 1, 1, 0.04)
	s.border_color = Color(0.55, 0.55, 0.60, 0.8)
	s.set_border_width_all(1)
	s.set_corner_radius_all(4)
	s.content_margin_left = 8
	s.content_margin_right = 8
	s.content_margin_top = 6
	s.content_margin_bottom = 6
	return s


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
	_update_row(_editor_dot, _editor_text, "Editor", _read_ts(_editor_hb_path()), now, stale)
	var ts := _read_ts(_runner_hb_path())
	_update_row(_runner_dot, _runner_text, "", ts, now, stale)
	_task_label.text = _task_summary(now) if ts > 0 and now - ts <= stale else "タスク状況を確認できません"
	if _managed_pid > 0:
		_pid_label.text = "Managed PID: %d" % _managed_pid
	else:
		_pid_label.text = "Managed PID: (not launched by this editor)"


func _update_row(dot: Label, text: Label, label: String, ts: float, now: float, stale: float) -> void:
	var prefix := (label + "  ") if label != "" else ""
	if ts <= 0.0:
		dot.add_theme_color_override("font_color", COLOR_DEAD)
		text.text = "%smissing" % prefix
		return
	var age := now - ts
	if age <= stale:
		dot.add_theme_color_override("font_color", COLOR_ALIVE)
		text.text = "%sage %.1fs" % [prefix, age]
	else:
		dot.add_theme_color_override("font_color", COLOR_STALE)
		text.text = "%sstale (age %.1fs)" % [prefix, age]


func _task_summary(now: float) -> String:
	var file := FileAccess.open(_runner_dir().path_join("logs/status.json"), FileAccess.READ)
	if file == null:
		return "タスク情報なし"
	var parser := JSON.new()
	if parser.parse(file.get_as_text()) != OK or not parser.data is Dictionary:
		return "タスク情報を読み取れません"
	var data: Dictionary = parser.data
	match data.get("state"):
		"idle":
			return "タスク待機中"
		"invalid":
			return "チケットの形式・IDを確認してください"
		"recovery":
			return "%s  復旧待ち" % data.get("task_id", "")
		"running":
			var phase := "Godot 検証中" if data.get("phase") == "validating" else "AI 実装中"
			var seconds := maxi(0, int(now - float(data.get("started_at", now))))
			var elapsed := "%02d:%02d" % [floori(seconds / 60.0), seconds % 60]
			var retries := int(data.get("retry_count", 0))
			var retry := "  再試行 %d 回目" % retries if retries > 0 else ""
			return "%s  %s\n%s  ·  %s  ·  %s%s" % [
				data.get("task_id", ""), data.get("title", ""),
				str(data.get("agent", "")).capitalize(), phase, elapsed, retry]
		_:
			return "タスク情報なし"
