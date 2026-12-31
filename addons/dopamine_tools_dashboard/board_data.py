"""Read task metadata, create and edit tickets and update their status."""
from contextlib import contextmanager
from graphlib import CycleError, TopologicalSorter
import base64
import fcntl
import hashlib
import json
import os
import tempfile
import re
import sys
import time
from pathlib import Path

import yaml


MANUAL = ('backlog', 'ready', 'needs_input', 'review', 'blocked')
# Sections the Runner and review flow own. Edits never touch them.
MARKERS = ('## レビュー履歴', '## AI作業ログ')
FIELDS = dict(title='タスク名', spec='本文', agent='担当AI', priority='優先度',
              parent_id='親タスク', parents='先行タスク', minutes='見積')


def revision(raw):
    return hashlib.sha256(raw.encode()).hexdigest()


@contextmanager
def locked(logs):
    # The Runner holds game.lock for a whole tick, so a ticket never changes mid-pickup.
    logs.mkdir(exist_ok=True)
    with (logs / 'review.lock').open('a') as review_lock, (logs / 'game.lock').open('a') as game_lock:
        try:
            fcntl.flock(review_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(game_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError('Runner またはレビューの処理中です。終了後に再度お試しください') from None
        yield


def split(body, fallback=''):
    """Return (prefix, title, spec, rest); rest starts at the first Runner-owned section."""
    end = min([body.find(m) for m in MARKERS if m in body] or [len(body)])
    heading = re.search(r'^#[ \t]+(.+)$', body[:end], re.M)
    if heading:
        return body[:heading.start()], heading[1].strip(), body[heading.end():end].strip(), body[end:]
    return '\n', fallback, body[:end].strip(), body[end:]


def settings(meta, body, fallback=''):
    _, title, spec, _ = split(body, fallback)
    return dict(title=title, spec=spec, agent=meta['agent'], priority=meta['priority'],
                parent_id=meta.get('parent_id') or '', parents=list(meta['depends_on']), minutes=meta.get('estimate_minutes') or 0)


def change_status(logs, path, request, read, update):
    key, target = request['id'], request['status']
    if target not in MANUAL:
        raise ValueError('実行開始と完了は Runner またはレビュー画面から操作してください')
    with locked(logs):
        ticket = read(path)
        meta, _, raw = ticket
        source = meta['status']
        if meta['id'] != key or revision(raw) != request['revision']:
            raise ValueError('チケットが変更されました。一覧を更新してください')
        if source == 'running' or source == target:
            raise ValueError('この状態からは変更できません')
        if (logs / f'{key}.push.json').exists():
            raise ValueError('送信保留中です。レビュー画面からプッシュを再試行してください')
        retries = 0 if target in ('backlog', 'ready') else meta['retry_count']
        update(path, ticket, target, retries, f'Dashboard で状態変更 {source} → {target}')
        return dict(id=key, status=target)


def check_parent(key, parent, rows, previous=''):
    if not isinstance(parent, str) or (parent and parent not in rows and parent != previous):
        raise ValueError('親タスクが見つかりません。一覧を更新してください')
    seen = {key}
    while parent:
        if parent in seen:
            raise ValueError('親子関係が循環します')
        seen.add(parent)
        parent = rows.get(parent, {}).get('parent_id')


def check_settings(key, values, rows, old_parents=()):
    title, spec, parents, minutes = values['title'], values['spec'], values['parents'], values['minutes']
    if not isinstance(title, str) or not title.strip() or len(title.strip().splitlines()) != 1:
        raise ValueError('タスク名を1行で入力してください')
    if not isinstance(spec, str) or any(m in title + spec for m in MARKERS):
        raise ValueError('「## レビュー履歴」「## AI作業ログ」は Runner が管理する見出しです。本文に含めないでください')
    if values['agent'] not in ('codex', 'claude') or values['priority'] not in ('high', 'mid', 'low'):
        raise ValueError('担当AIまたは優先度が不正です')
    if type(minutes) is not int or not 0 <= minutes <= 100000:
        raise ValueError('見積時間が不正です')
    if (not isinstance(parents, list) or not all(isinstance(p, str) for p in parents)
            or len(set(parents)) != len(parents)):
        raise ValueError('先行タスクが不正です')
    # Unknown IDs already on the ticket may stay; new ones must exist.
    if not set(parents) <= rows.keys() | set(old_parents):
        raise ValueError('先行タスクが見つかりません。一覧を更新してください')
    if key in parents:
        raise ValueError('自分自身を先行タスクにはできません')
    pending = list(parents)
    seen = set()
    while pending:
        parent = pending.pop()
        if parent == key:
            raise ValueError(f'循環依存になります（{key} は既に指定した先行タスクの前提です）')
        if parent not in seen and parent in rows:
            seen.add(parent)
            pending.extend(rows[parent]['deps'])


def edit(logs, path, request, read, update, rows):
    key = request['id']
    with locked(logs):
        ticket = read(path)
        meta, body, raw = ticket
        if meta['id'] != key or revision(raw) != request['revision']:
            raise ValueError('チケットが変更されました。一覧を更新してください')
        if meta['status'] == 'running':
            raise ValueError('実行中のタスクは編集できません。終了または復旧後に編集してください')
        if meta['status'] == 'done' and request.get('action') not in ('reparent', 'undo'):
            raise ValueError('完了したタスクは親タスクのみ変更できます')
        if (logs / f'{key}.push.json').exists():
            raise ValueError('送信保留中です。レビュー画面からプッシュを再試行してください')
        before = settings(meta, body, path.stem)
        if request.get('action') == 'undo':
            backup = latest_backup(logs, key)
            if not backup or backup['after'] != revision(raw):
                raise ValueError('元に戻せる編集がありません（編集後にチケットが更新されています）')
            values = backup['before']
        elif request.get('action') == 'reparent':
            values = dict(before, parent_id=request['parent_id'])
        else:
            values = {name: request[name] for name in FIELDS if name != 'parent_id'}
            if request.get('parent_id') is not None:
                values['parent_id'] = request['parent_id']
        values.setdefault('parent_id', before['parent_id'])
        check_parent(key, values['parent_id'], rows, before['parent_id'])
        values = dict(values, title=values['title'].strip(), spec=values['spec'].strip())
        changed = [name for name in FIELDS if values[name] != before[name]]
        if not changed:
            raise ValueError('変更はありません')
        if changed != ['parent_id']:
            if meta['status'] == 'done':
                raise ValueError('完了したタスクは親タスクのみ変更できます')
            check_settings(key, values, rows, before['parents'])
            if meta['status'] == 'ready' and not values['spec']:
                raise ValueError('実行待ちのタスクには作業内容が必要です')
            prefix, _, _, rest = split(body, path.stem)
            body = prefix + f"# {values['title']}\n\n" + (values['spec'] + '\n' if values['spec'] else '')
            body += '\n' + rest if rest else ''
            meta = dict(meta, agent=values['agent'], priority=values['priority'], depends_on=values['parents'])
            meta.pop('estimate_minutes', None)
            if values['minutes']:
                meta['estimate_minutes'] = values['minutes']
        if values['parent_id']:
            meta['parent_id'] = values['parent_id']
        else:
            meta.pop('parent_id', None)
        summary = ', '.join(describe(name, before[name], values[name]) for name in changed)
        label = '編集を取り消し' if request.get('action') == 'undo' else '編集'
        # Keep the full previous ticket before overwriting. Undo restores only the settings.
        folder = logs / 'edits'
        folder.mkdir(exist_ok=True)
        backup = folder / f'{key}-{time.time_ns()}.json'
        backup.write_text(json.dumps(dict(id=key, raw=raw, before=before), ensure_ascii=False))
        try:
            _, _, content = update(path, (meta, body, raw), meta['status'], meta['retry_count'],
                                   f'Dashboard で{label}: {summary}')
        except BaseException:
            backup.unlink(missing_ok=True)
            raise
        backup.write_text(json.dumps(dict(id=key, raw=raw, before=before, after=revision(content)),
                                     ensure_ascii=False))
        return dict(id=key, changed=changed)


def describe(name, old, new):
    if name == 'spec':
        return '本文を更新'
    if name == 'parent_id':
        old, new = old or 'なし', new or 'なし'
    if name == 'parents':
        old, new = ', '.join(old) or 'なし', ', '.join(new) or 'なし'
    if name == 'minutes':
        old, new = old or '未設定', new or '未設定'
    return f'{FIELDS[name]} {old} → {new}'


def latest_backup(logs, key):
    path = max((logs / 'edits').glob(f'{key}-[0-9]*.json'), default=None)
    try:
        data = json.loads(path.read_text()) if path else None
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) and isinstance(data.get('before'), dict) and data.get('after') else None


def collect(root, request=None):
    sys.path.insert(0, str(root))
    from runner import read, update

    config = yaml.safe_load((root / 'config.yaml').read_text())
    tasks = (root / config['paths']['docs'] / 'Tasks').resolve(strict=True)
    rows = {}
    paths = {}
    for path in sorted(tasks.glob('*.md')):
        meta, body, raw = read(path)
        key = meta['id']
        if key in rows:
            raise ValueError(f'ID重複 {key}')
        paths[key] = path
        heading = re.search(r'^#[ \t]+(.+)$', body, re.M)
        rows[key] = dict(id=key, revision=revision(raw), title=heading[1].strip() if heading else path.stem,
                         status=meta['status'], agent=meta['agent'], deps=meta['depends_on'], parent_id=meta.get('parent_id') or '',
                         minutes=meta.get('estimate_minutes'), priority=meta['priority'],
                         spec=split(body, path.stem)[2],
                         detail=body.partition('## AI作業ログ')[0].strip())
    logs = root / 'logs'
    if request is not None:
        action = request.get('action')
        if action in ('status', 'edit', 'undo', 'reparent') and request.get('id') not in paths:
            raise ValueError('タスクが見つかりません。一覧を更新してください')
        if action == 'status':
            return change_status(logs, paths[request['id']], request, read, update)
        if action in ('edit', 'undo', 'reparent'):
            return edit(logs, paths[request['id']], request, read, update, rows)
        return create(tasks, rows, request)
    for key, row in rows.items():
        backup = latest_backup(logs, key)
        row['undo'] = bool(backup and backup['after'] == row['revision'])
    board = annotate(rows)
    for key, row in rows.items():
        if key not in board['rows']:
            row.update(critical=False, critical_parents=[], children=[], optional=True)
            board['rows'][key] = row
            for parent in row['deps']:
                if parent in rows:
                    rows[parent]['children'].append(key)
    hierarchy(rows)
    template = tasks.parent / 'Templates' / 'Task.md'
    body = template.read_text() if template.is_file() else ''
    heading = re.search(r'^# .+$', body, re.M)
    board['template'] = body[heading.end():].strip() if heading else '## 目的\n\n## 完了条件'
    return board


def create(tasks, rows, request):
    title = request['title'].strip()
    body = request['body'].strip()
    parents = request['parents']
    minutes = request['minutes']
    if not title or len(title.splitlines()) != 1:
        raise ValueError('タスク名を1行で入力してください')
    if not isinstance(parents, list) or not set(parents) <= rows.keys():
        raise ValueError('先行タスクが見つかりません。一覧を更新してください')
    if request['agent'] not in ('codex', 'claude') or request['priority'] not in ('high', 'mid', 'low'):
        raise ValueError('担当AIまたは優先度が不正です')
    if request['status'] not in ('backlog', 'ready') or type(minutes) is not int or minutes < 0:
        raise ValueError('状態または見積時間が不正です')
    if request['status'] == 'ready' and not body:
        raise ValueError('実行する作業内容を入力してください')
    number = max((int(key[5:]) for key in rows), default=0)
    # Publish a complete file in one step so the watch loop cannot read partial YAML.
    while True:
        number += 1
        key = f'TASK-{number:03d}'
        meta = dict(id=key, status=request['status'], priority=request['priority'],
                    agent=request['agent'], depends_on=parents, retry_count=0)
        parent = request.get('parent_id', '')
        check_parent(key, parent, rows)
        if parent:
            meta['parent_id'] = parent
        if minutes:
            meta['estimate_minutes'] = minutes
        with tempfile.NamedTemporaryFile('w', dir=tasks, encoding='utf-8') as tmp:
            tmp.write('---\n' + yaml.safe_dump(meta, sort_keys=False) + '---\n\n')
            tmp.write(f'# {title}\n\n{body}\n')
            tmp.flush()
            try:
                os.link(tmp.name, tasks / f'{key}.md')
            except FileExistsError:
                continue
        return dict(id=key)


def hierarchy(rows):
    """Build a display forest without changing dependencies or hiding malformed tickets."""
    children = {key: [] for key in rows}
    for key, row in rows.items():
        parent = row.get('parent_id', '')
        seen = {key}
        cursor = parent
        while cursor in rows:
            if cursor in seen:
                parent = ''
                break
            seen.add(cursor)
            cursor = rows[cursor].get('parent_id', '')
        row['tree_parent'] = parent if parent in rows else ''
        if row['tree_parent']:
            children[parent].append(key)

    def visit(key, root):
        row = rows[key]
        row['tree_root'] = root
        row['subtasks'] = sorted(children[key])
        if children[key]:
            counts = [visit(child, root) for child in children[key]]
            totals = tuple(map(sum, zip(*counts)))
        else:
            done = row['status'] == 'done'
            minutes = row.get('minutes') or 0
            totals = (1, int(done), int(row['status'] == 'running'),
                      0 if done else minutes, int(not done and not minutes))
        row['progress'] = dict(zip(('total', 'done', 'running', 'minutes', 'unknown'), totals))
        return totals

    for key, row in rows.items():
        if not row['tree_parent']:
            visit(key, key)


def annotate(rows):
    # Keep backlog prerequisites, but hide unrelated ideas.
    keep = {key for key, row in rows.items() if row['status'] != 'backlog'}
    pending = [key for key in keep if rows[key]['status'] != 'done']
    while pending:
        for parent in rows[pending.pop()]['deps']:
            if parent in rows and parent not in keep:
                keep.add(parent)
                pending.append(parent)
    rows = {key: row for key, row in rows.items() if key in keep}
    active = {key for key, row in rows.items() if row['status'] != 'done'}
    parents = {}
    missing = set()
    for row in rows.values():
        row.update(critical=False, critical_parents=[], children=[])
    for key, row in rows.items():
        if type(row['minutes']) is not int or row['minutes'] <= 0:
            row['minutes'] = None
        for dep in row['deps']:
            if dep in rows:
                rows[dep]['children'].append(key)
        if key in active:
            parents[key] = active.intersection(row['deps'])
            missing.update(set(row['deps']) - rows.keys())
    if not active:
        return dict(rows=rows, legend='未完了タスクなし')
    if missing:
        return dict(rows=rows, legend='依存先が不明  ' + ', '.join(sorted(missing)))
    try:
        order = list(TopologicalSorter(parents).static_order())
    except CycleError as error:
        return dict(rows=rows, legend='循環依存  ' + ' → '.join(error.args[1]))

    timed = all(rows[key]['minutes'] for key in active)
    finish = {}
    for key in order:
        duration = rows[key]['minutes'] if timed else 1
        finish[key] = duration + max((finish[p] for p in parents[key]), default=0)
    longest = max(finish.values())
    # Trace every tied predecessor. A shortcut between critical nodes may have slack.
    for key in reversed(order):
        row = rows[key]
        if not row['critical'] and finish[key] != longest:
            continue
        row['critical'] = True
        start = finish[key] - (row['minutes'] if timed else 1)
        for parent in sorted(parents[key]):
            if finish[parent] == start:
                row['critical_parents'].append(parent)
                rows[parent]['critical'] = True
    label = f'クリティカルパス  {longest} 分' if timed else f'最長経路  {longest} 件（見積未設定）'
    return dict(rows=rows, legend=label)


if __name__ == '__main__':
    try:
        request = json.loads(base64.b64decode(sys.argv[2], validate=True)) if len(sys.argv) > 2 else None
        # Godot OS.execute may decode chunks separately, splitting UTF-8 characters.
        print(json.dumps(collect(Path(sys.argv[1]).resolve(), request), ensure_ascii=True))
    except (OSError, RuntimeError, ValueError, KeyError, AttributeError, TypeError, ImportError, yaml.YAMLError) as error:
        print(error)
        sys.exit(1)
