@tool
extends ConfirmationDialog

signal submitted(data: Dictionary)

var task_name := LineEdit.new()
var body := TextEdit.new()
var parents := ItemList.new()
var agent := OptionButton.new()
var priority := OptionButton.new()
var minutes := SpinBox.new()
var enqueue := CheckBox.new()
var error := Label.new()
var template := ""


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
	var heading := Label.new()
	heading.text = "親タスク（任意・複数選択可）"
	box.add_child(heading)
	parents.select_mode = ItemList.SELECT_TOGGLE
	parents.custom_minimum_size.y = 100
	box.add_child(parents)
	enqueue.text = "実行待ちにする（親がすべて完了すると Runner が処理）"
	enqueue.toggled.connect(func(value): get_ok_button().text = "実行待ちで追加" if value else "未着手で追加")
	box.add_child(enqueue)
	error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	error.add_theme_color_override("font_color", Color("ff8980"))
	box.add_child(error)
	confirmed.connect(_submit)


func open_form(rows: Dictionary, selected: Array, text: String) -> void:
	template = text
	task_name.clear()
	body.text = template
	enqueue.button_pressed = false
	get_ok_button().text = "未着手で追加"
	minutes.value = 0
	priority.select(1)
	error.text = ""
	parents.clear()
	for item in rows.values():
		var index := parents.add_item(item.id + "   " + item.title)
		parents.set_item_metadata(index, item.id)
		if item.id in selected:
			parents.select(index, false)
	parents.visible = not rows.is_empty()
	popup_centered_clamped(Vector2i(680, 620))
	task_name.grab_focus()


func _submit() -> void:
	if task_name.text.strip_edges().is_empty():
		error.text = "タスク名を入力してください"
		return
	if enqueue.button_pressed and body.text.strip_edges() in ["", template.strip_edges()]:
		error.text = "実行する作業内容を記入してください"
		return
	var deps := []
	for index in parents.get_selected_items():
		deps.append(parents.get_item_metadata(index))
	submitted.emit({"title": task_name.text, "body": body.text, "parents": deps,
			"agent": ["codex", "claude"][agent.selected],
			"priority": ["high", "mid", "low"][priority.selected],
			"minutes": int(minutes.value), "status": "ready" if enqueue.button_pressed else "backlog"})
