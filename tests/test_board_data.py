import unittest

from addons.dopamine_tools_dashboard.board_data import annotate


def task(*parents, minutes=None, status='ready'):
    return dict(deps=list(parents), minutes=minutes, status=status)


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
        existing.write_text('preserved')
        result = create(self.tasks, {'TASK-008': {}}, self.request)
        self.assertEqual(existing.read_text(), 'preserved')
        self.assertEqual(result['id'], 'TASK-010')
        raw = (self.tasks / 'TASK-010.md').read_text()
        meta = yaml.safe_load(raw.split('---')[1])
        self.assertEqual(meta['depends_on'], ['TASK-008'])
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
