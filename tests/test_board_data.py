import unittest

from addons.dopamine_tools_dashboard.board_data import annotate, hierarchy


def task(*parents, minutes=None, status='ready'):
    return dict(deps=list(parents), minutes=minutes, status=status)


class HierarchyTest(unittest.TestCase):
    def test_leaf_progress_includes_hidden_backlog(self):
        rows = dict(A=task(minutes=99), B=dict(task(), parent_id='A'),
                    C=dict(task(status='done'), parent_id='B'),
                    D=dict(task(minutes=12, status='running'), parent_id='B'),
                    E=dict(task(status='backlog'), parent_id='A'))
        hierarchy(rows)
        self.assertEqual(rows['A']['subtasks'], ['B', 'E'])
        self.assertEqual(rows['C']['tree_root'], 'A')
        self.assertEqual(rows['A']['progress'], dict(total=3, done=1, running=1, minutes=12, unknown=1))
        self.assertEqual(rows['B']['progress']['total'], 2)

    def test_orphan_and_cycle_stay_visible(self):
        rows = dict(A=dict(task(), parent_id='B'), B=dict(task(), parent_id='A'),
                    C=dict(task(), parent_id='missing'))
        hierarchy(rows)
        for key, row in rows.items():
            self.assertEqual(row['tree_root'], key)
            self.assertEqual(row['tree_parent'], '')
            self.assertFalse(row['subtasks'])


class CriticalPathTest(unittest.TestCase):
    def test_merge_and_shortcut(self):
        result = annotate(dict(A=task(minutes=5), B=task('A', minutes=3),
                               C=task('A', minutes=1), D=task('A', 'B', 'C', minutes=2)))
        self.assertIn('10 分', result['legend'])
        self.assertEqual(result['rows']['D']['critical_parents'], ['B'])
        self.assertFalse(result['rows']['C']['critical'])

    def test_ties_and_missing_estimate(self):
        result = annotate(dict(A=task(minutes=45), B=task(), C=task('A', 'B', minutes=5)))
        self.assertIn('2 件', result['legend'])
        self.assertEqual(result['rows']['C']['critical_parents'], ['A', 'B'])

    def test_done_and_backlog(self):
        result = annotate(dict(A=task(status='done'), B=task('A', status='backlog'),
                               C=task('B'), D=task(status='backlog')))
        self.assertFalse(result['rows']['A']['critical'])
        self.assertTrue(result['rows']['B']['critical'])
        self.assertNotIn('D', result['rows'])

    def test_invalid_graph(self):
        for tasks in [dict(A=task('B')), dict(A=task('B'), B=task('A'))]:
            result = annotate(tasks)
            self.assertFalse(any(row['critical'] for row in result['rows'].values()))
            self.assertIn('依存', result['legend'])


class CreationTest(unittest.TestCase):
    def setUp(self):
        import tempfile
        from pathlib import Path
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.tasks = Path(self.folder.name)
        self.request = dict(title='新規', body='目的', parents=['TASK-008'],
                            minutes=25, agent='claude', priority='high', status='ready')

    def test_collision_and_parents(self):
        import yaml
        from addons.dopamine_tools_dashboard.board_data import create
        existing = self.tasks / 'TASK-009.md'
        self.request['parent_id'] = 'TASK-008'
        existing.write_text('preserved')
        result = create(self.tasks, {'TASK-008': {}}, self.request)
        self.assertEqual(existing.read_text(), 'preserved')
        self.assertEqual(result['id'], 'TASK-010')
        raw = (self.tasks / 'TASK-010.md').read_text()
        meta = yaml.safe_load(raw.split('---')[1])
        self.assertEqual(meta['depends_on'], ['TASK-008'])
        self.assertEqual(meta['parent_id'], 'TASK-008')
        self.assertEqual(meta['estimate_minutes'], 25)
        self.assertEqual(meta['status'], 'ready')

    def test_unknown_parent(self):
        from addons.dopamine_tools_dashboard.board_data import create
        with self.assertRaises(ValueError):
            create(self.tasks, {}, self.request)
        self.assertEqual(list(self.tasks.iterdir()), [])


class StatusTest(unittest.TestCase):
    def setUp(self):
        import tempfile
        from pathlib import Path
        from unittest.mock import Mock
        from addons.dopamine_tools_dashboard.board_data import revision
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.logs = Path(folder.name)
        self.meta = dict(id='TASK-001', status='backlog', retry_count=2)
        self.read = Mock(return_value=(self.meta, '', 'raw'))
        self.update = Mock()
        self.request = dict(id='TASK-001', status='ready', revision=revision('raw'))

    def change(self):
        from addons.dopamine_tools_dashboard.board_data import change_status
        return change_status(self.logs, self.logs / 'one.md', self.request, self.read, self.update)

    def test_ready(self):
        self.assertEqual(self.change()['status'], 'ready')
        self.assertEqual(self.update.call_args.args[2:4], ('ready', 0))

    def test_protected_transitions(self):
        for target in ('running', 'done'):
            self.request['status'] = target
            with self.assertRaises(ValueError):
                self.change()
        self.meta['status'] = 'running'
        self.request['status'] = 'review'
        with self.assertRaises(ValueError):
            self.change()
        self.update.assert_not_called()

    def test_concurrent_edit_or_pending_push(self):
        self.read.return_value = (self.meta, '', 'changed')
        with self.assertRaises(ValueError):
            self.change()
        self.read.return_value = (self.meta, '', 'raw')
        (self.logs / 'TASK-001.push.json').touch()
        with self.assertRaises(ValueError):
            self.change()
        self.update.assert_not_called()


class EditTest(unittest.TestCase):
    TICKET = ('---\nid: TASK-002\nstatus: {status}\npriority: mid\nagent: codex\n'
              'depends_on: [TASK-001]\nretry_count: 1\n---\n\n# 移動\n\n## 目的\n\n歩く\n\n'
              '## レビュー履歴\n\n### 2026-12-01 AIからの質問\n\n> 速度は？\n\n'
              '## AI作業ログ\n\n- 2026-12-01 needs_input — 質問\n')

    def setUp(self):
        import sys
        import tempfile
        from pathlib import Path
        runner_dir = Path(__file__).resolve().parents[2] / 'dopamine-runner'
        if not (runner_dir / 'runner.py').exists():
            self.skipTest('dopamine-runner が隣にありません')
        sys.path.insert(0, str(runner_dir))
        self.addCleanup(sys.path.remove, str(runner_dir))
        from runner import read, update
        self.read, self.update = read, update
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.logs = self.root / 'logs'
        self.path = self.root / 'TASK-002.md'
        self.write('needs_input')
        self.rows = {'TASK-001': dict(deps=[]), 'TASK-002': dict(deps=['TASK-001']),
                     'TASK-003': dict(deps=['TASK-002'])}

    def write(self, status):
        self.path.write_text(self.TICKET.format(status=status))

    def request(self, **changes):
        from addons.dopamine_tools_dashboard.board_data import revision
        values = dict(id='TASK-002', action='edit', revision=revision(self.path.read_text()),
                      title='移動', spec='## 目的\n\n歩く', agent='codex', priority='mid',
                      parents=['TASK-001'], minutes=0)
        values.update(changes)
        return values

    def edit(self, request):
        from addons.dopamine_tools_dashboard.board_data import edit
        return edit(self.logs, self.path, request, self.read, self.update, self.rows)

    def test_edit_keeps_history_and_undo(self):
        from addons.dopamine_tools_dashboard.board_data import latest_backup, revision
        original = self.path.read_text()
        result = self.edit(self.request(agent='claude', priority='high', minutes=30,
                                        title='走る', spec='## 目的\n\n走る'))
        self.assertEqual(result['changed'], ['title', 'spec', 'agent', 'priority', 'minutes'])
        meta, body, raw = self.read(self.path)
        self.assertEqual((meta['agent'], meta['priority'], meta['estimate_minutes']), ('claude', 'high', 30))
        self.assertEqual((meta['status'], meta['retry_count']), ('needs_input', 1))
        self.assertIn('# 走る\n\n## 目的\n\n走る\n\n## レビュー履歴', body)
        self.assertIn('> 速度は？', body)
        self.assertIn('担当AI codex → claude', body.partition('## AI作業ログ')[2])
        backup = latest_backup(self.logs, 'TASK-002')
        self.assertEqual((backup['raw'], backup['after']), (original, revision(raw)))
        self.edit(self.request(action='undo'))
        meta, body, _ = self.read(self.path)
        self.assertEqual((meta['agent'], meta['priority']), ('codex', 'mid'))
        self.assertNotIn('estimate_minutes', meta)
        self.assertIn('# 移動\n\n## 目的\n\n歩く\n\n## レビュー履歴', body)

    def test_hierarchy_is_independent_of_execution_order(self):
        self.edit(self.request(parent_id='TASK-003'))
        meta, _, _ = self.read(self.path)
        self.assertEqual(meta['parent_id'], 'TASK-003')
        self.assertEqual(meta['depends_on'], ['TASK-001'])
        self.edit(self.request(priority='high'))
        self.assertEqual(self.read(self.path)[0]['parent_id'], 'TASK-003')
        self.edit(self.request(parent_id='', parents=[]))
        self.assertNotIn('parent_id', self.read(self.path)[0])
        self.edit(self.request(action='undo'))
        self.assertEqual(self.read(self.path)[0]['parent_id'], 'TASK-003')

    def test_done_parent_only(self):
        self.write('done')
        before, body, _ = self.read(self.path)
        for parent in ('TASK-001', 'TASK-003', ''):
            self.edit(self.request(action='reparent', parent_id=parent, agent='claude', parents=[]))
            meta, updated, _ = self.read(self.path)
            self.assertEqual(meta.pop('parent_id', ''), parent)
            self.assertEqual(meta, before)
            self.assertEqual(updated.split('## AI作業ログ')[0], body.split('## AI作業ログ')[0])
        self.edit(self.request(action='undo'))
        self.assertEqual(self.read(self.path)[0]['parent_id'], 'TASK-003')
        with self.assertRaises(ValueError):
            self.edit(self.request(action='reparent', parent_id='TASK-002'))

    def test_invalid_hierarchy(self):
        self.rows['TASK-003']['parent_id'] = 'TASK-001'
        self.rows['TASK-001']['parent_id'] = 'TASK-002'
        for parent in ('TASK-003', 'TASK-002', 'TASK-404'):
            with self.assertRaises(ValueError):
                self.edit(self.request(parent_id=parent))

    def test_rejected_edits_change_nothing(self):
        original = self.path.read_text()
        for changes in (dict(revision='old'), dict(parents=['TASK-003']), dict(parents=['TASK-002']),
                        dict(parents=['TASK-404']), dict(spec='x\n## AI作業ログ'), dict(title='a\nb'),
                        dict(agent='gpt'), dict(minutes=-1), {}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.edit(self.request(**changes))
        with self.assertRaises(ValueError):
            self.edit(self.request(action='undo'))
        for status in ('running', 'done'):
            self.write(status)
            with self.subTest(status=status), self.assertRaises(ValueError):
                self.edit(self.request(agent='claude'))
        self.write('needs_input')
        self.assertEqual(self.path.read_text(), original)
        (self.logs / 'TASK-002.push.json').touch()
        with self.assertRaises(ValueError):
            self.edit(self.request(agent='claude'))

    def test_undo_refused_after_later_change(self):
        self.edit(self.request(agent='claude'))
        self.path.write_text(self.path.read_text() + '\n追記\n')
        with self.assertRaises(ValueError):
            self.edit(self.request(action='undo'))

    def test_runner_busy(self):
        import fcntl
        self.logs.mkdir()
        with (self.logs / 'game.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaises(ValueError):
                self.edit(self.request(agent='claude'))
