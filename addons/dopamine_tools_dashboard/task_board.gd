@tool
extends VBoxContainer

signal review_requested(task_id: String)

const CRITICAL := Color("ff9a58")
const EDGE := Color("8294ad")
const STATES := {
	"running": ["実行中", Color("56d5ba")],
	"needs_input": ["要回答", Color("ffbc66")],
	"review": ["レビュー", Color("83bfff")],
	"recovery": ["復旧待ち", Color("ff8980")],
	"blocked": ["失敗", Color("ff8980")],
	"ready": ["実行待ち", Color("b2a0f7")],
	"unknown": ["稼働未確認", Color("e7c584")],
	"backlog": ["未着手", Color("b4bdca")],
	"done": ["完了", Color("8fabaa")],
}
const ACTIONS := ["needs_input", "review", "recovery", "blocked"]
const SOURCE := "res://addons/dopamine_tools_dashboard/board_data.py"
# Settings are locked while the Runner owns the ticket and after approval.
const LOCKED := ["running", "unknown", "recovery"]
const AGENTS := {"codex": "Codex", "claude": "Claude"}
const PRIORITIES := {"high": "高", "mid": "中", "low": "低"}

var status_dialog := ConfirmationDialog.new()
var status_choice := OptionButton.new()
var status_note := Label.new()
var editing := {}
var edit_dialog := ConfirmationDialog.new()
var edit_note := Label.new()
var pending_edit := {}
var refresh_pending := false
var tree := Tree.new()
var flat := false
var collapsed_ids := {}
var graph := GraphEdit.new()
var legend := Label.new()
var summary := Label.new()
var hint := Label.new()
var form := preload("create_task.gd").new()
var create_button := Button.new()
var backlog := CheckButton.new()
var template := ""
var created_id := ""
var poll_before_create := false
var completed := CheckButton.new()
var inspector := AcceptDialog.new()
var contents := TextEdit.new()
var timer := Timer.new()
var worker := Thread.new()
var rows := {}
var cards := {}
var positions := {}
var frames := []
var grouping := {}
var scale_factor := 1.0


func _ready() -> void:
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if Engine.is_editor_hint():
		scale_factor = EditorInterface.get_editor_scale()
	var bar := HBoxContainer.new()
	add_child(bar)
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	summary.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	bar.add_child(summary)
	add_child(status_dialog)
	status_dialog.dialog_hide_on_ok = false
	var options := VBoxContainer.new()
	status_dialog.add_child(options)
	options.add_child(status_choice)
	options.add_child(status_note)
	status_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_note.custom_minimum_size = Vector2(300, 62) * scale_factor
	status_choice.item_selected.connect(_describe_status)
	status_dialog.confirmed.connect(_save_status)
	add_child(form)
	form.submitted.connect(_submit_form)
	form.undo_requested.connect(_confirm_undo)
	add_child(edit_dialog)
	edit_dialog.dialog_hide_on_ok = false
	edit_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	edit_note.custom_minimum_size = Vector2(420, 120) * scale_factor
	edit_dialog.add_child(edit_note)
	edit_dialog.confirmed.connect(_save_edit)
	create_button.text = "＋ タスクを追加"
	create_button.disabled = true
	create_button.pressed.connect(_open_form)
	bar.add_child(create_button)
	backlog.button_pressed = true
	completed.button_pressed = true
	backlog.text = "未着手"
	backlog.toggled.connect(func(_value): _render())
	bar.add_child(backlog)
	completed.text = "完了も表示"
	completed.toggled.connect(func(_value): _render())
	bar.add_child(completed)
	var arrange := Button.new()
	arrange.text = "整列"
	arrange.pressed.connect(_arrange)
	bar.add_child(arrange)
	var reload := Button.new()
	reload.text = "更新"
	reload.pressed.connect(refresh)
	bar.add_child(reload)
	var key_row := HBoxContainer.new()
	add_child(key_row)
	var direction := Label.new()
	direction.text = "先行 → 後続    "
	key_row.add_child(direction)
	legend.add_theme_color_override("font_color", CRITICAL)
	legend.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	legend.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	key_row.add_child(legend)
	graph.add_theme_color_override("activity", CRITICAL)
	graph.size_flags_vertical = Control.SIZE_EXPAND_FILL
	graph.show_arrange_button = false
	graph.minimap_enabled = false
	var mode := OptionButton.new()
	mode.add_item("階層ツリー")
	mode.add_item("依存グラフ")
	mode.add_item("リスト")
	key_row.add_child(mode)
	key_row.move_child(mode, 0)
	mode.item_selected.connect(func(index):
		flat = index == 2
		tree.visible = index != 1
		graph.visible = index == 1
		direction.visible = graph.visible
		arrange.visible = graph.visible
		_render())
	graph.hide()
	arrange.hide()
	direction.hide()
	_setup_tree()
	add_child(graph)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.text = "タスクを読み込み中…"
	graph.add_child(hint)
	hint.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(inspector)
	contents.editable = false
	contents.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	inspector.add_child(contents)
	timer.wait_time = 3.0
	timer.timeout.connect(refresh)
	add_child(timer)
	visibility_changed.connect(_visibility)
	set_process(false)
	_visibility()


func _visibility() -> void:
	if is_visible_in_tree():
		timer.start()
		refresh()
	else:
		timer.stop()


func _open_form() -> void:
	var selected := []
	for key in cards:
		if cards[key].selected:
			selected.append(key)
	form.open_form(rows, selected, template)


func _edit_status(key: String) -> void:
	editing = rows[key]
	status_dialog.title = key + "  ·  " + STATES[editing.status][0] + " から変更"
	status_choice.clear()
	for target in ["backlog", "ready", "needs_input", "review", "blocked", "done"]:
		if target == editing.status or (target == "done" and editing.status != "review"):
			continue
		var index := status_choice.item_count
		status_choice.add_item(STATES[target][0] + "  (" + target + ")")
		status_choice.set_item_metadata(index, target)
	status_choice.select(-1)
	status_choice.text = "変更先を選択"
	status_dialog.get_ok_button().disabled = true
	status_dialog.get_ok_button().text = "変更する"
	status_note.text = editing.title
	status_dialog.popup_centered_clamped(Vector2i(440, 190) * scale_factor)


func _describe_status(index: int) -> void:
	var target: String = status_choice.get_item_metadata(index)
	status_dialog.get_ok_button().disabled = false
	status_dialog.get_ok_button().text = "承認画面へ" if target == "done" else "変更する"
	status_note.text = {
		"backlog": "自動実行の対象から外します。実装とログは残ります。",
		"ready": "先行タスクがすべて完了すると Runner が実行できます。",
		"needs_input": "質問とレビューで人間からの回答を待ちます。",
		"review": "検証は実行せず、承認または修正依頼を待ちます。",
		"blocked": "実行を保留します。質問とレビューから再実行できます。",
		"done": "レビュー画面で内容を確認してから承認してください。"
	}[target]


func _save_status() -> void:
	if status_choice.selected < 0:
		return
	var target: String = status_choice.get_selected_metadata()
	if target == "done":
		status_dialog.hide()
		review_requested.emit(editing.id)
		return
	var result := _write({"action": "status", "id": editing.id,
			"revision": editing.revision, "status": target}, status_note)
	if result.is_empty():
		return
	status_dialog.hide()
	if target == "backlog":
		backlog.set_pressed_no_signal(true)
	refresh_pending = worker.is_started()
	refresh()


func _write(data: Dictionary, error_label: Label) -> Dictionary:
	var dir := str(ProjectSettings.get_setting("dopamine_tools/runner_path", "")).strip_edges()
	var python := str(ProjectSettings.get_setting("dopamine_tools/python_bin", "")).strip_edges()
	if python.is_empty():
		python = dir.path_join(".venv/bin/python")
	var args := ["-B", ProjectSettings.globalize_path(SOURCE), dir,
			Marshalls.utf8_to_base64(JSON.stringify(data))]
	var output := []
	var code := OS.execute(python, args, output, true)
	var message := "".join(output).strip_edges()
	if code != 0:
		error_label.text = message.left(200) if message else "Python を起動できません"
		return {}
	var result: Variant = JSON.parse_string(message)
	if not result is Dictionary or not result.has("id"):
		error_label.text = "保存結果を確認できません。一覧を更新してください"
		return {}
	return result


func _submit_form(data: Dictionary) -> void:
	if data.get("action") not in ["edit", "reparent"]:
		_create(data)
		return
	var item: Dictionary = form.editing
	if data.action == "reparent":
		if data.parent_id == item.parent_id:
			form.error.text = "変更はありません"
			return
		_ask_edit(data, item.id + " の親タスクを変更しますか？",
				"%s → %s" % [item.parent_id if item.parent_id else "なし",
				data.parent_id if data.parent_id else "なし"], "保存する")
		return
	var lines := []
	if data.title != item.title:
		lines.append("タスク名  %s → %s" % [item.title, data.title])
	if data.spec != item.spec:
		lines.append("本文を更新")
	if data.agent != item.agent:
		lines.append("担当 AI  %s → %s" % [AGENTS[item.agent], AGENTS[data.agent]])
	if data.priority != item.priority:
		lines.append("優先度  %s → %s" % [PRIORITIES[item.priority], PRIORITIES[data.priority]])
	if data.parent_id != item.parent_id:
		lines.append("親タスク  %s → %s" % [item.parent_id if item.parent_id else "なし",
				data.parent_id if data.parent_id else "なし"])
	if data.parents != item.deps:
		lines.append("先行タスク  %s → %s" % [", ".join(item.deps) if item.deps else "なし",
				", ".join(data.parents) if data.parents else "なし"])
	if data.minutes != (item.minutes if item.minutes else 0):
		lines.append("見積  %s → %s" % [str(item.minutes) if item.minutes else "未設定",
				str(data.minutes) if data.minutes else "未設定"])
	if lines.is_empty():
		form.error.text = "変更はありません"
		return
	lines.append("")
	if data.agent != item.agent and item.status in ["needs_input", "review", "blocked"]:
		lines.append("レビュー履歴と現在の差分は新しい担当 AI に引き継がれます。")
	if item.status == "ready":
		lines.append("実行待ちのため、保存後すぐに Runner が新しい設定で開始する場合があります。")
	lines.append("変更前のチケットは Runner の logs/edits に保存され、直後なら元に戻せます。")
	_ask_edit(data, item.id + " の設定を変更しますか？", "\n".join(lines), "保存する")


func _confirm_undo(item: Dictionary) -> void:
	_ask_edit({"action": "undo", "id": item.id, "revision": item.revision},
			item.id + " の直前の編集を取り消しますか？",
			"完了状態のまま親タスクを元に戻します。" if item.status == "done" else
			"タスク名・本文・担当 AI・優先度・親タスク・先行タスク・見積を編集前に戻します。\n状態とレビュー履歴は変わりません。",
			"元に戻す")


func _ask_edit(data: Dictionary, heading: String, text: String, action: String) -> void:
	pending_edit = data
	edit_dialog.title = heading
	edit_note.text = text
	edit_dialog.get_ok_button().text = action
	edit_dialog.popup_centered_clamped(Vector2i(500, 260) * scale_factor)


func _save_edit() -> void:
	var result := _write(pending_edit, edit_note)
	if result.is_empty():
		return
	edit_dialog.hide()
	form.hide()
	summary.text = result.id + " の設定を更新しました"
	refresh_pending = worker.is_started()
	refresh()


func _edit_settings(key: String) -> void:
	form.open_edit(rows[key], rows)


func _create(data: Dictionary) -> void:
	var result := _write(data, form.error)
	if result.is_empty():
		return
	form.hide()
	poll_before_create = worker.is_started()
	created_id = result.id
	if data.status == "backlog":
		backlog.set_pressed_no_signal(true)
	for parent in data.parents:
		if rows.has(parent) and rows[parent].status == "done":
			completed.set_pressed_no_signal(true)
	summary.text = created_id + " を追加しました"
	refresh()


func refresh() -> void:
	if not is_visible_in_tree() or worker.is_started():
		return
	var dir := str(ProjectSettings.get_setting("dopamine_tools/runner_path", "")).strip_edges()
	if dir.is_empty():
		summary.text = "dopamine_tools/runner_path を設定してください"
		hint.text = summary.text
		return
	var python := str(ProjectSettings.get_setting("dopamine_tools/python_bin", "")).strip_edges()
	if python.is_empty():
		python = dir.path_join(".venv/bin/python")
	var source := ProjectSettings.globalize_path(SOURCE)
	if worker.start(_read.bind(python, source, dir)) == OK:
		set_process(true)
	else:
		summary.text = "タスクの読み込みを開始できません"


static func _read(python: String, source: String, dir: String) -> Array:
	var output := []
	var code := OS.execute(python, ["-B", source, dir], output, true)
	return [code, "".join(output).strip_edges(), dir]


func _process(_delta: float) -> void:
	if worker.is_alive():
		return
	set_process(false)
	var response: Array = worker.wait_to_finish()
	if refresh_pending:
		refresh_pending = false
		refresh()
		return
	var data: Variant = JSON.parse_string(response[1]) if response[0] == 0 else null
	if not data is Dictionary:
		create_button.disabled = true
		summary.text = "更新失敗  " + str(response[1]).left(150)
		summary.tooltip_text = response[1]
		if cards.is_empty():
			hint.text = "Runner の設定とチケットを確認してください"
		return
	summary.tooltip_text = ""
	create_button.disabled = false
	template = data.template
	legend.text = data.legend
	legend.tooltip_text = data.legend + "\n未完了の依存関係で計算。Runner の処理順や待ち時間は含みません。"
	data = data.rows
	var logs := str(response[2]).path_join("logs")
	var parser := JSON.new()
	var state: Variant = null
	if parser.parse(_read_file(logs.path_join("status.json"))) == OK:
		state = parser.data
	var ts := _read_file(logs.path_join("heartbeat")).to_float()
	var stale := float(ProjectSettings.get_setting("dopamine_tools/stale_after_seconds", 30))
	var alive := Time.get_unix_time_from_system() - ts <= stale
	for item in data.values():
		if item.status == "running":
			item.status = "unknown"
			if alive and state is Dictionary and state.get("task_id") == item.id:
				if state.get("state") in ["running", "recovery"]:
					item.status = state.state
					item.phase = state.get("phase", "")
					item.started = state.get("started_at", 0)
	if rows != data or (graph.visible and cards.is_empty()) or summary.text.begins_with("更新失敗"):
		rows = data
		_render()
	if not created_id.is_empty():
		if tree.visible and rows.has(created_id):
			var created := tree.get_root()
			while created:
				if created.get_metadata(0) == created_id:
					created.uncollapse_tree()
					created.select(0)
					tree.scroll_to_item(created)
					break
				created = created.get_next_in_tree()
			created_id = ""
		elif cards.has(created_id):
			var node: GraphNode = cards[created_id]
			node.selected = true
			graph.scroll_offset = (node.position_offset + node.size * 0.5) * graph.zoom - graph.size * 0.5
			created_id = ""
		elif not rows.has(created_id):
			# A poll started before creation can return the previous task list.
			if poll_before_create:
				poll_before_create = false
				refresh()
			else:
				created_id = ""


func _read_file(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	return file.get_as_text() if file else ""


func _exit_tree() -> void:
	if worker.is_started():
		worker.wait_to_finish()


func _arrange() -> void:
	positions.clear()
	graph.zoom = 1.0
	graph.scroll_offset = Vector2.ZERO
	_render(false)


func _render(remember := true) -> void:
	graph.clear_connections()
	for key in cards:
		var card: GraphNode = cards[key]
		if remember:
			positions[key] = card.position_offset
		graph.remove_child(card)
		card.queue_free()
	cards.clear()
	for frame in frames:
		graph.remove_child(frame)
		frame.queue_free()
	frames.clear()
	var visible_rows := {}
	var running := 0
	var waiting := 0
	for status in STATES:
		for item in rows.values():
			if item.status != status or (status == "done" and not completed.button_pressed):
				continue
			if item.get("optional", false) and not backlog.button_pressed:
				continue
			visible_rows[item.id] = item
			running += int(status == "running")
			waiting += int(status in ACTIONS)
	summary.text = "実行中 %d    対応待ち %d    表示 %d" % [running, waiting, visible_rows.size()]
	if tree.visible:
		_render_tree(visible_rows)
		return
	hint.visible = visible_rows.is_empty()
	if visible_rows.is_empty():
		hint.text = "進行中のタスクはありません"
		hint.text += "\n「＋ タスクを追加」から作成できます"
		summary.text = "表示 0 件"
	var depths := {}
	var groups := {}
	var next_grouping := {}
	for item in visible_rows.values():
		next_grouping[item.id] = item.tree_root
		if not groups.has(item.tree_root):
			groups[item.tree_root] = []
		groups[item.tree_root].append(item.id)
	if next_grouping != grouping:
		positions.clear()
		grouping = next_grouping
	var fit := positions.is_empty()
	var occupied := []
	var top := 78.0
	var roots := groups.keys()
	roots.sort()
	for key in roots:
		var frame := GraphFrame.new()
		frame.name = "Group_" + key
		frame.title = key + "  " + rows[key].title.left(32)
		frame.autoshrink_enabled = true
		graph.add_child(frame)
		frames.append(frame)
		var counts := {}
		var height := 0
		groups[key].sort()
		for id in groups[key]:
			var depth := _depth(id, visible_rows, depths, {})
			var index: int = counts.get(depth, 0)
			counts[depth] = index + 1
			height = maxi(height, index + 1)
			var pos := Vector2(48 + 352 * depth, top + 178 * index) * scale_factor
			pos = positions.get(id, pos)
			_add_card(rows[id], pos)
			graph.attach_graph_element_to_frame(id, frame.name)
			occupied.append(Rect2(pos, Vector2(300, 150) * scale_factor))
		top += height * 178 + 108
	if fit and not occupied.is_empty():
		var extent := Vector2.ZERO
		for rect in occupied:
			extent = extent.max(rect.end)
		var ratio := graph.size / (extent + Vector2(36, 36) * scale_factor)
		graph.zoom = clampf(minf(ratio.x, ratio.y), 0.62, 1.0)
		graph.scroll_offset = Vector2.ZERO
	for item in visible_rows.values():
		for dep in item.deps:
			if dep != item.id and cards.has(dep):
				graph.connect_node(dep, 0, item.id, 0)
				if dep in item.critical_parents:
					graph.set_connection_activity(dep, 0, item.id, 0, 1.0)


func _depth(key: String, items: Dictionary, depths: Dictionary, visiting: Dictionary) -> int:
	if depths.has(key):
		return depths[key]
	if visiting.has(key):
		return 0
	visiting[key] = true
	var level := 0
	for dep in items[key].deps:
		if items.has(dep):
			level = maxi(level, 1 + _depth(dep, items, depths, visiting))
	visiting.erase(key)
	depths[key] = level
	return level


func _add_card(item: Dictionary, pos: Vector2) -> void:
	var card := GraphNode.new()
	card.name = item.id
	card.title = item.id + "   " + STATES[item.status][0]
	if item.parent_id:
		card.title += "  親 " + item.parent_id
	if item.critical:
		card.title = "◆ " + card.title
		for label in card.get_titlebar_hbox().get_children():
			if label is Label:
				label.add_theme_color_override("font_color", CRITICAL)
	card.position_offset = pos
	card.custom_minimum_size.x = 276 * scale_factor
	var button := Button.new()
	button.text = item.title
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.tooltip_text = item.title
	button.tooltip_text += "\n親  " + (item.parent_id if item.parent_id else "なし")
	for child in rows.values():
		if child.parent_id == item.id:
			button.tooltip_text += "\n子  " + child.id + " " + child.title
	button.tooltip_text += "\n先行  " + (", ".join(item.deps) if item.deps else "なし")
	button.tooltip_text += "\n後続  " + (", ".join(item.children) if item.children else "なし")
	if item.minutes:
		button.tooltip_text += "\n見積  %d 分" % item.minutes
	button.custom_minimum_size.y = 44 * scale_factor
	button.pressed.connect(_open.bind(item.id))
	card.add_child(button)
	var context := Label.new()
	var action := "詳細を見る"
	if item.status in ACTIONS:
		action = "質問とレビュー"
	elif item.status == "running":
		action = "Godot 検証中" if item.phase == "validating" else "AI 実装中"
	context.text = "  %s   ·   %s" % [item.agent.capitalize(), action]
	var color: Color = STATES[item.status][1]
	context.add_theme_color_override("font_color", color)
	context.mouse_filter = Control.MOUSE_FILTER_STOP
	context.gui_input.connect(func(event):
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_open(item.id))
	var footer := HBoxContainer.new()
	context.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	context.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	context.tooltip_text = context.text
	footer.add_child(context)
	var change := Button.new()
	change.text = "状態変更"
	change.disabled = item.status in ["running", "unknown", "recovery"]
	if change.disabled:
		change.tooltip_text = "実行中は変更できません。復旧待ちはタスク名から操作してください"
	change.pressed.connect(_edit_status.bind(item.id))
	var settings := Button.new()
	settings.text = "親を変更" if item.status == "done" else "編集"
	settings.disabled = item.status in LOCKED
	settings.tooltip_text = "実行中・復旧待ちのタスクは編集できません" if settings.disabled \
			else "タスク名・本文・担当 AI・優先度・親タスク・先行タスク・見積を変更"
	if item.status == "done":
		settings.tooltip_text = "完了状態のまま親タスクを変更"
	settings.pressed.connect(_edit_settings.bind(item.id))
	footer.add_child(settings)
	footer.add_child(change)
	card.add_child(footer)
	card.set_slot(0, not item.deps.is_empty(), 0, EDGE, not item.children.is_empty(), 0, EDGE)
	graph.add_child(card)
	cards[item.id] = card


func _open(key: String) -> void:
	var item: Dictionary = rows[key]
	if item.status in ACTIONS:
		review_requested.emit(key)
		return
	inspector.title = key + "  " + STATES[item.status][0]
	contents.text = item.detail
	if item.status == "running":
		var phase := "Godot 検証中" if item.phase == "validating" else "AI 実装中"
		var elapsed := maxi(0, int(Time.get_unix_time_from_system() - item.started))
		var clock := "%02d:%02d" % [floori(elapsed / 60.0), elapsed % 60]
		contents.text = "%s  ·  %s  ·  %s\n\n%s" % [item.agent.capitalize(), phase, clock, contents.text]
	contents.scroll_vertical = 0
	inspector.popup_centered_clamped(Vector2i(680, 480))


func _setup_tree() -> void:
	tree.columns = 3
	tree.hide_root = true
	tree.hide_folding = false
	tree.column_titles_visible = true
	tree.set_column_title(0, "タスク（ダブルクリックで詳細）")
	tree.set_column_title(1, "配下の進捗・残り見積")
	tree.set_column_title(2, "状態・操作")
	tree.set_column_expand_ratio(0, 3)
	tree.set_column_custom_minimum_width(1, 235 * scale_factor)
	tree.set_column_custom_minimum_width(2, 202 * scale_factor)
	tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tree.item_activated.connect(func(): _open(tree.get_selected().get_metadata(0)))
	tree.button_clicked.connect(_tree_action)
	tree.set_drag_forwarding(_drag_task, _can_move, _move_task)
	add_child(tree)


func _tree_action(node: TreeItem, _column: int, action: int, _mouse: int) -> void:
	var key: String = node.get_metadata(0)
	match action:
		0:
			form.open_form(rows, [], template, key)
		1:
			_edit_settings(key)
		2:
			_edit_status(key)


func _drag_task(at: Vector2) -> Variant:
	var node := tree.get_item_at_position(at)
	if not node:
		return null
	var key: String = node.get_metadata(0)
	if rows[key].status in LOCKED:
		return null
	var label := Label.new()
	label.text = key + "  " + rows[key].title
	tree.set_drag_preview(label)
	tree.drop_mode_flags = Tree.DROP_MODE_ON_ITEM
	return {"task": key, "revision": rows[key].revision}


func _can_move(at: Vector2, data: Variant) -> bool:
	if not data is Dictionary or not rows.has(data.get("task")):
		return false
	var target := tree.get_item_at_position(at)
	var key: String = target.get_metadata(0) if target else ""
	if key == rows[data.task].parent_id:
		return false
	while key:
		if key == data.task:
			return false
		key = rows[key].tree_parent
	return true


func _move_task(at: Vector2, data: Variant) -> void:
	var target := tree.get_item_at_position(at)
	var key: String = target.get_metadata(0) if target else ""
	_ask_edit({"action":"reparent", "id":data.task, "parent_id":key, "revision":data.revision},
			data.task + " の親を変更しますか？", "変更先　" + (key if key else "親なし"), "変更する")


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END and is_instance_valid(tree):
		tree.drop_mode_flags = Tree.DROP_MODE_DISABLED


func _tree_row(parent: TreeItem, item: Dictionary, visible_ids: Dictionary, folded: Dictionary) -> void:
	var node := tree.create_item(parent)
	node.set_metadata(0, item.id)
	node.set_text(0, ("◆ " if item.critical else "") + item.id + "  " + item.title)
	node.set_tooltip_text(0, item.title + "\n先行  " + ", ".join(item.deps))
	if item.critical:
		node.set_custom_color(0, CRITICAL)
	var p: Dictionary = item.progress
	if item.subtasks:
		var pct := roundi(100.0 * p.done / p.total)
		node.set_text(1, "%d%%  %d/%d  実行 %d  残 %d分" % [pct, p.done, p.total, p.running, p.minutes]
				+ (" ＋未見積%d" % p.unknown if p.unknown else ""))
	elif item.status != "done":
		node.set_text(1, "%d分" % item.minutes if item.minutes else "未見積")
	node.set_text(2, STATES[item.status][0])
	node.set_custom_color(2, STATES[item.status][1])
	node.add_button(2, get_theme_icon("Add", "EditorIcons"), 0, false, "子タスクを追加")
	node.add_button(2, get_theme_icon("Edit", "EditorIcons"), 1, item.status in LOCKED, "親を変更" if item.status == "done" else "設定を編集")
	node.add_button(2, get_theme_icon("Reload", "EditorIcons"), 2, item.status in LOCKED, "状態変更")
	if flat:
		return
	for key in item.subtasks:
		if visible_ids.has(key):
			_tree_row(node, rows[key], visible_ids, folded)
	node.collapsed = folded.has(item.id)


func _render_tree(visible_rows: Dictionary) -> void:
	var old := tree.get_root()
	if old and not tree.hide_folding:
		collapsed_ids.clear()
		var pending := old.get_children()
		while pending:
			var node: TreeItem = pending.pop_back()
			if node.collapsed:
				collapsed_ids[node.get_metadata(0)] = true
			pending.append_array(node.get_children())
	tree.clear()
	tree.hide_folding = flat
	var root := tree.create_item()
	if flat:
		for item in visible_rows.values():
			_tree_row(root, item, visible_rows, {})
		return
	var visible_ids := visible_rows.duplicate()
	for item in visible_rows.values():
		var parent: String = item.tree_parent
		while parent and not visible_ids.has(parent):
			visible_ids[parent] = rows[parent]
			parent = rows[parent].tree_parent
	var keys := visible_ids.keys()
	keys.sort()
	for key in keys:
		if not rows[key].tree_parent:
			_tree_row(root, rows[key], visible_ids, collapsed_ids)
