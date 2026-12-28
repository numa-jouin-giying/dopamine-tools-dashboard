@tool
extends AcceptDialog

var picker := OptionButton.new()
var detail := TextEdit.new()
var reply := TextEdit.new()
var notice := Label.new()
var submit := Button.new()
var approve := Button.new()
var drafts := {}


func _ready() -> void:
	title = "質問とレビュー"
	get_ok_button().text = "閉じる"
	var box := VBoxContainer.new()
	add_child(box)
	var row := HBoxContainer.new()
	box.add_child(row)
	picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	picker.fit_to_longest_item = false
	picker.item_selected.connect(_select)
	row.add_child(picker)
	var refresh := Button.new()
	refresh.text = "一覧を更新"
	refresh.pressed.connect(_reload)
	row.add_child(refresh)
	detail.editable = false
	detail.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	detail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(detail)
	reply.placeholder_text = "回答・修正内容を入力（承認時は任意）"
	reply.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	reply.custom_minimum_size.y = 84
	reply.text_changed.connect(_save_draft)
	box.add_child(reply)
	var actions := HBoxContainer.new()
	box.add_child(actions)
	notice.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	actions.add_child(notice)
	submit.pressed.connect(_submit)
	actions.add_child(submit)
	approve.text = "承認して完了"
	approve.pressed.connect(_send.bind("approve"))
	actions.add_child(approve)
	about_to_popup.connect(_reload)


func _request(data: Dictionary) -> Variant:
	var dir := str(ProjectSettings.get_setting("dopamine_tools/runner_path", "")).strip_edges()
	var python := str(ProjectSettings.get_setting("dopamine_tools/python_bin", "")).strip_edges()
	if python.is_empty():
		python = dir.path_join(".venv/bin/python")
	if dir.is_empty() or not FileAccess.file_exists(dir.path_join("review.py")):
		notice.text = "Runner の設定と review.py を確認してください"
		return null
	var output := []
	var payload := Marshalls.utf8_to_base64(JSON.stringify(data))
	var code := OS.execute(python, [dir.path_join("review.py"), payload], output, true)
	var message := "".join(output).strip_edges()
	if code != 0:
		notice.text = message.left(180) if message else "Python を起動できません"
		return null
	var result: Variant = JSON.parse_string(message)
	if result == null:
		notice.text = "Runner の応答を読み取れません"
	return result


func _reload() -> void:
	notice.text = ""
	var rows: Variant = _request({})
	if not rows is Array:
		return
	picker.clear()
	for item in rows:
		var label := "要回答" if item.status == "needs_input" else "レビュー"
		picker.add_item("[%s] %s  %s" % [label, item.id, item.title])
		picker.set_item_metadata(picker.item_count - 1, item)
	var empty := picker.item_count == 0
	picker.disabled = empty
	reply.visible = not empty
	submit.visible = not empty
	approve.visible = false
	if empty:
		detail.text = "回答・レビュー待ちのタスクはありません"
	else:
		picker.select(0)
		_select(0)


func _select(index: int) -> void:
	var item: Dictionary = picker.get_item_metadata(index)
	detail.text = item.detail
	detail.scroll_vertical = 0
	reply.text = drafts.get(item.revision, "")
	approve.visible = item.status == "review"
	submit.text = "修正依頼" if approve.visible else "回答して再開"
	notice.text = ""


func _save_draft() -> void:
	if picker.selected >= 0:
		drafts[picker.get_item_metadata(picker.selected).revision] = reply.text


func _submit() -> void:
	if reply.text.strip_edges().is_empty():
		notice.text = "回答または修正内容を入力してください"
		return
	_send("revise" if approve.visible else "answer")


func _send(action: String) -> void:
	var item: Dictionary = picker.get_item_metadata(picker.selected)
	var result: Variant = _request({"id": item.id, "revision": item.revision,
			"action": action, "text": reply.text})
	if result is Dictionary:
		drafts.erase(item.revision)
		_reload()
		if notice.text.is_empty():
			notice.text = "%s → %s" % [result.id, result.status]
