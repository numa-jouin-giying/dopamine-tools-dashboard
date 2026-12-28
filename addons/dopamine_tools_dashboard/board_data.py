"""Read task metadata, create tickets and update their status."""
from graphlib import CycleError, TopologicalSorter
import base64
import fcntl
import hashlib
import json
import os
import tempfile
import re
import sys
from pathlib import Path

import yaml


MANUAL = ('backlog', 'ready', 'needs_input', 'review', 'blocked')


def revision(raw):
    return hashlib.sha256(raw.encode()).hexdigest()


def change_status(logs, path, request, read, update):
    key, target = request['id'], request['status']
    if target not in MANUAL:
        raise ValueError('実行開始と完了は Runner またはレビュー画面から操作してください')
    logs.mkdir(exist_ok=True)
    with (logs / 'review.lock').open('a') as review_lock, (logs / 'game.lock').open('a') as game_lock:
        try:
            fcntl.flock(review_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(game_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError('Runner またはレビューの処理中です。終了後に再度お試しください') from None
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
                         status=meta['status'], agent=meta['agent'], deps=meta['depends_on'],
                         minutes=meta.get('estimate_minutes'),
                         detail=body.partition('## AI作業ログ')[0].strip())
    if request is not None:
        if request.get('action') == 'status':
            return change_status(root / 'logs', paths[request['id']], request, read, update)
        return create(tasks, rows, request)
    board = annotate(rows)
    for key, row in rows.items():
        if key not in board['rows']:
            row.update(critical=False, critical_parents=[], children=[], optional=True)
            board['rows'][key] = row
            for parent in row['deps']:
                if parent in rows:
                    rows[parent]['children'].append(key)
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
        raise ValueError('親タスクが見つかりません。一覧を更新してください')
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
        print(json.dumps(collect(Path(sys.argv[1]).resolve(), request), ensure_ascii=False))
    except (OSError, RuntimeError, ValueError, KeyError, AttributeError, TypeError, ImportError, yaml.YAMLError) as error:
        print(error)
        sys.exit(1)
