@tool
extends AcceptDialog

var picker := OptionButton.new()
var detail := TextEdit.new()
var reply := TextEdit.new()
var notice := Label.new()
var submit := Button.new()
var approve := Button.new()
var restore := Button.new()
var drafts := {}
var discard := Button.new()
var files := ItemList.new()
var destination := Label.new()
var confirm := ConfirmationDialog.new()
var refresh := Button.new()
var worker := Thread.new()
var pending := {}
var _requested_id := ""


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
	refresh.text = "一覧を更新"
	refresh.pressed.connect(_reload)
	row.add_child(refresh)
	detail.editable = false
	detail.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	detail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(detail)
	box.add_child(destination)
	files.select_mode = ItemList.SELECT_MULTI
	files.custom_minimum_size.y = 94
	box.add_child(files)
	add_child(confirm)
	confirm.confirmed.connect(_confirmed)
	set_process(false)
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
	restore.text = "質問を復元"
	restore.pressed.connect(_send.bind("restore"))
	actions.add_child(restore)
	actions.add_child(submit)
	discard.text = "破棄"
	discard.pressed.connect(_ask.bind("discard"))
	actions.add_child(discard)
	approve.text = "承認してプッシュ"
	approve.pressed.connect(_ask.bind("approve"))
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
	if data.get("action") == "approve":
		notice.text = "Git の処理中…"
		_set_busy(true)
		var error := worker.start(_execute.bind(python, dir, data))
		if error != OK:
			_set_busy(false)
			notice.text = "処理を開始できません"
		return null
	return _parse(_execute(python, dir, data))


static func _execute(python: String, dir: String, data: Dictionary) -> Array:
	var output := []
	var payload := Marshalls.utf8_to_base64(JSON.stringify(data))
	var code := OS.execute(python, [dir.path_join("review.py"), payload], output, true)
	return [code, "".join(output).strip_edges()]


func _parse(response: Array) -> Variant:
	var code: int = response[0]
	var message: String = response[1]
	if code != 0:
		notice.text = message.left(180) if message else "Python を起動できません"
		return null
	var result: Variant = JSON.parse_string(message)
	if result == null:
		notice.text = "Runner の応答を読み取れません"
	return result


func _set_busy(busy: bool) -> void:
	set_process(busy)
	for button in [picker, refresh, approve, submit, discard, restore]:
		button.disabled = busy
	reply.editable = not busy


func _process(_delta: float) -> void:
	if worker.is_alive():
		return
	var response: Array = worker.wait_to_finish()
	_set_busy(false)
	if response[0] != 0:
		_reload()
		for i in picker.item_count:
			if picker.get_item_metadata(i).id == pending.id:
				picker.select(i)
				_select(i)
				break
	_finish(_parse(response), pending.revision)


func _exit_tree() -> void:
	if worker.is_started():
		worker.wait_to_finish()


func open_task(task_id: String) -> void:
	_requested_id = task_id
	popup_centered_clamped(Vector2i(780, 560))


func _reload() -> void:
	var requested := _requested_id
	_requested_id = ""
	if worker.is_started():
		return
	notice.text = ""
	var rows: Variant = _request({})
	if not rows is Array:
		picker.clear()
		rows = []
	picker.clear()
	for item in rows:
		var label := "要回答" if item.status == "needs_input" else "レビュー"
		if item.status == "recovery":
			label = "復旧待ち"
		if item.status == "blocked":
			label = "失敗"
		picker.add_item("[%s] %s  %s" % [label, item.id, item.title])
		picker.set_item_metadata(picker.item_count - 1, item)
	var empty := picker.item_count == 0
	picker.disabled = empty
	reply.visible = not empty
	submit.visible = not empty
	discard.visible = false
	files.visible = false
	destination.visible = false
	restore.visible = false
	approve.visible = false
	if empty:
		detail.text = "対応待ちのタスクはありません"
	else:
		var index := 0
		if not requested.is_empty():
			index = -1
			for i in picker.item_count:
				if picker.get_item_metadata(i).id == requested:
					index = i
					break
		picker.select(index)
		if index >= 0:
			_select(index)
		else:
			detail.text = "このタスクは対応待ちではありません。一覧から選択してください。"
			reply.visible = false
			submit.visible = false


func _select(index: int) -> void:
	var item: Dictionary = picker.get_item_metadata(index)
	submit.visible = true
	detail.text = item.detail
	detail.scroll_vertical = 0
	reply.text = drafts.get(item.revision, "")
	discard.visible = item.status in ["recovery", "blocked"]
	reply.visible = not discard.visible
	restore.visible = item.get("can_restore", false)
	approve.visible = item.status == "review"
	submit.text = "修正依頼" if approve.visible else "回答して再開"
	if discard.visible:
		submit.text = "再実行"
	files.clear()
	files.visible = approve.visible and not item.get("files", []).is_empty()
	destination.visible = approve.visible
	destination.text = "送信先 " + item.get("upstream", "") + "   選択したファイル全体を送信（複数選択可）"
	for path in item.get("files", []):
		var i := files.add_item(path)
		if path in item.selected:
			files.select(i, false)
		files.set_item_disabled(i, item.retry)
	approve.text = "プッシュを再試行" if item.get("retry", false) else "承認してプッシュ"
	if item.get("retry", false):
		destination.text = "再送先 " + item.upstream + "   コミット済み"
	elif not files.visible:
		destination.text = "送信対象の差分なし" if not item.has("git_error") else "Git 設定を確認してください"
		approve.text = "承認して完了"
	approve.disabled = item.has("git_error") or not item.has("token")
	submit.disabled = item.get("retry", false)
	notice.text = item.get("git_error", "")


func _save_draft() -> void:
	if picker.selected >= 0:
		drafts[picker.get_item_metadata(picker.selected).revision] = reply.text


func _submit() -> void:
	if discard.visible:
		_send("rerun")
		return
	if reply.text.strip_edges().is_empty():
		notice.text = "回答または修正内容を入力してください"
		return
	_send("revise" if approve.visible else "answer")


func _payload(action: String) -> Dictionary:
	var item: Dictionary = picker.get_item_metadata(picker.selected)
	var paths := []
	for i in files.get_selected_items():
		paths.append(files.get_item_text(i))
	return {"id": item.id, "revision": item.revision, "action": action,
			"text": reply.text, "token": item.get("token", ""), "files": paths}


func _ask(action: String) -> void:
	var item: Dictionary = picker.get_item_metadata(picker.selected)
	pending = _payload(action)
	confirm.title = item.id + "  " + item.title
	if action == "discard":
		confirm.dialog_text = "実行ログを保管し、backlog に戻します。実装差分は残ります。"
	elif item.get("retry", false):
		confirm.dialog_text = item.upstream + " にコミット済みの変更を再送します。"
	elif files.item_count == 0:
		confirm.dialog_text = "差分がないため、コミットせずに完了します。"
	elif pending.files.is_empty():
		notice.text = "対象ファイルを選んでください"
		return
	else:
		confirm.dialog_text = "%s に %d ファイルをコミットしてプッシュします。" % [
				item.upstream, pending.files.size()]
	confirm.popup_centered()


func _confirmed() -> void:
	_finish(_request(pending), pending.revision)


func _send(action: String) -> void:
	var data := _payload(action)
	_finish(_request(data), data.revision)


func _finish(result: Variant, revision: String) -> void:
	if result is Dictionary:
		drafts.erase(revision)
		_reload()
		if notice.text.is_empty():
			notice.text = "%s → %s" % [result.id, result.status]
