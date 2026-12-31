@tool
extends ConfirmationDialog

signal submitted(data: Dictionary)
signal undo_requested(item: Dictionary)

var task_name := LineEdit.new()
var body := TextEdit.new()
var heading := Label.new()
var hierarchy := OptionButton.new()
var parents := ItemList.new()
var agent := OptionButton.new()
var priority := OptionButton.new()
var minutes := SpinBox.new()
var enqueue := CheckBox.new()
var error := Label.new()
var notice := Label.new()
var template := ""
var editing := {}
var undo_button: Button


func _ready() -> void:
	title = "タスクを追加"
	dialog_hide_on_ok = false
	var box := VBoxContainer.new()
	add_child(box)
	task_name.placeholder_text = "タスク名"
	box.add_child(task_name)
	var settings := HBoxContainer.new()
	box.add_child(settings)
	for name_text in ["Codex", "Claude"]:
		agent.add_item(name_text)
	settings.add_child(agent)
	for level in ["優先度 高", "優先度 中", "優先度 低"]:
		priority.add_item(level)
	priority.select(1)
	settings.add_child(priority)
	var estimate := Label.new()
	estimate.text = "  見積（0 は未設定）"
	settings.add_child(estimate)
	minutes.max_value = 100000
	minutes.suffix = "分"
	settings.add_child(minutes)
	body.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.placeholder_text = "目的・作業範囲・完了条件"
	box.add_child(body)
	hierarchy.fit_to_longest_item = false
	box.add_child(hierarchy)
	heading.text = "先行タスク（実行条件・複数選択可）"
	box.add_child(heading)
	parents.select_mode = ItemList.SELECT_TOGGLE
	parents.custom_minimum_size.y = 100
	box.add_child(parents)
	enqueue.text = "実行待ちにする（先行タスクがすべて完了すると Runner が処理）"
	enqueue.toggled.connect(func(value): get_ok_button().text = "実行待ちで追加" if value else "未着手で追加")
	box.add_child(enqueue)
	notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	notice.text = "レビュー履歴と AI 作業ログは編集対象外で、そのまま残ります。"
	box.add_child(notice)
	error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	error.add_theme_color_override("font_color", Color("ff8980"))
	box.add_child(error)
	confirmed.connect(_submit)
	undo_button = add_button("直前の編集を元に戻す", true, "undo")
	custom_action.connect(func(action):
		if action == "undo":
			undo_requested.emit(editing))


func open_form(rows: Dictionary, selected: Array, text: String, parent_id := "") -> void:
	editing = {}
	title = "タスクを追加"
	template = text
	task_name.clear()
	body.text = template
	enqueue.button_pressed = false
	enqueue.visible = true
	notice.visible = false
	undo_button.visible = false
	get_ok_button().text = "未着手で追加"
	minutes.value = 0
	agent.select(0)
	priority.select(1)
	_show(rows, selected, parent_id)


# Edit the settings of an existing ticket. Status changes stay in the status dialog.
func open_edit(item: Dictionary, rows: Dictionary) -> void:
	editing = item
	title = item.id + " の設定を編集"
	template = ""
	task_name.text = item.title
	body.text = item.spec
	enqueue.visible = false
	notice.visible = true
	undo_button.visible = item.get("undo", false)
	get_ok_button().text = "変更内容を確認"
	minutes.value = item.minutes if item.minutes else 0
	agent.select(["codex", "claude"].find(item.agent))
	priority.select(["high", "mid", "low"].find(item.priority))
	var others := rows.duplicate()
	others.erase(item.id)
	_show(others, item.deps)


func _show(rows: Dictionary, selected: Array, parent_id := "") -> void:
	error.text = ""
	hierarchy.clear()
	hierarchy.add_item("親タスク（分類用）　なし")
	hierarchy.set_item_metadata(0, "")
	var current: String = editing.get("parent_id", parent_id)
	if current and not rows.has(current):
		hierarchy.add_item("親タスク　" + current + "（不明）")
		hierarchy.set_item_metadata(1, current)
		hierarchy.select(1)
	parents.clear()
	for item in rows.values():
		hierarchy.add_item("親タスク　" + item.id + "   " + item.title)
		hierarchy.set_item_metadata(hierarchy.item_count - 1, item.id)
		if current == item.id:
			hierarchy.select(hierarchy.item_count - 1)
		var index := parents.add_item(item.id + "   " + item.title)
		parents.set_item_metadata(index, item.id)
		if item.id in selected:
			parents.select(index, false)
	var done: bool = editing.get("status") == "done"
	task_name.visible = not done
	body.visible = not done
	agent.get_parent().visible = not done
	heading.visible = not done
	parents.visible = not done and not rows.is_empty()
	notice.text = "完了状態のまま親タスクだけを変更します。" if done else "レビュー履歴と AI 作業ログは編集対象外で、そのまま残ります。"
	popup_centered_clamped(Vector2i(680, 220 if done else 620))
	if done:
		hierarchy.grab_focus()
	else:
		task_name.grab_focus()


func _submit() -> void:
	if editing.get("status") == "done":
		submitted.emit({"action": "reparent", "id": editing.id, "revision": editing.revision,
				"parent_id": hierarchy.get_selected_metadata()})
		return
	if task_name.text.strip_edges().is_empty():
		error.text = "タスク名を入力してください"
		return
	var ready: bool = enqueue.button_pressed if editing.is_empty() else editing.status == "ready"
	if ready and body.text.strip_edges() in ["", template.strip_edges()]:
		error.text = "実行する作業内容を記入してください"
		return
	var deps := []
	if not editing.is_empty():
		# Keep IDs without a ticket so saving does not drop them silently.
		for dep in editing.deps:
			if not dep in parents_ids():
				deps.append(dep)
	for index in parents.get_selected_items():
		deps.append(parents.get_item_metadata(index))
	if not editing.is_empty():
		submitted.emit({"action": "edit", "id": editing.id, "revision": editing.revision,
				"title": task_name.text.strip_edges(), "spec": body.text.strip_edges(), "parents": deps,
				"parent_id": hierarchy.get_selected_metadata(),
				"agent": ["codex", "claude"][agent.selected],
				"priority": ["high", "mid", "low"][priority.selected],
				"minutes": int(minutes.value)})
		return
	submitted.emit({"title": task_name.text, "body": body.text, "parents": deps,
			"parent_id": hierarchy.get_selected_metadata(),
			"agent": ["codex", "claude"][agent.selected],
			"priority": ["high", "mid", "low"][priority.selected],
			"minutes": int(minutes.value), "status": "ready" if enqueue.button_pressed else "backlog"})


func parents_ids() -> Array:
	var ids := []
	for index in parents.item_count:
		ids.append(parents.get_item_metadata(index))
	return ids
