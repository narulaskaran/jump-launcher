import shutil
import tempfile
import unittest
from pathlib import Path

from jsonschema import ValidationError

import check


class ContractTests(unittest.TestCase):
    def setUp(self):
        self.data = check.load('manifest.json')
        self.app = check.ROOT / 'Sources/JumpApp'
        self.actions = check.inventory(self.app)

    def reject(self):
        with self.assertRaises((ValidationError, ValueError)):
            check.validate(self.data, self.actions)

    def test_missing_capabilities(self):
        for key in ('apps.module', 'apps.open', 'clipboard.confirm-clear-all',
                    'messages.findChat', 'search.rank'):
            with self.subTest(key=key):
                row = self.data['features'].pop(key)
                self.reject()
                self.data['features'][key] = row

    def test_invalid_platforms(self):
        rows = self.data['features']
        for change in ({'Windows': {'status': 'unsupported'}},
                       {'Windows': {'status': 'unsupported', 'reason': '   '}},
                       {'Windows': {'status': 'implemented', 'test': 'pretend'}},
                       {'macOS': {'status': 'implemented'}},
                       {'macOS': {'status': 'implemented', 'test': 'sharedMath'}},
                       {'Linux': {}}, {'Windows': {'status': 'planned'}}):
            with self.subTest(change=change):
                original = rows['apps.open']
                rows['apps.open'] = original | change
                self.reject()
                rows['apps.open'] = original
        del rows['apps.open']['Windows']
        self.reject()

    def test_missing_swift_test(self):
        from unittest.mock import patch
        with patch.dict(check.SWIFT, {'search.match': 'absentTest'}):
            self.data['features']['search.match']['macOS']['test'] = 'absentTest'
            self.reject()

    def test_source_drift(self):
        with tempfile.TemporaryDirectory() as folder:
            app = shutil.copytree(self.app, Path(folder) / 'JumpApp')
            core = app / 'App/AppCore.swift'
            original = core.read_text(encoding='utf-8')
            core.write_text(original.replace('registry.register(apps)', '// registry.register(apps)'), encoding='utf-8')
            with self.assertRaises(ValueError):
                check.inventory(app)
            core.write_text(original, encoding='utf-8')
            module = app / 'Modules/Applications/ApplicationsModule.swift'
            module.write_text(module.read_text(encoding='utf-8').replace('enum ActionID {',
                              'enum ActionID {\n static let extra = "extra"')
                              .replace('switch actionID {', 'switch actionID {\n case ActionID.extra: break'), encoding='utf-8')
            self.actions = check.inventory(app)
            self.assertIn('apps.extra', self.actions)
            self.reject()

    def test_duplicate_key(self):
        with self.assertRaises(ValueError):
            check.unique([('a', 1), ('a', 2)])

    def test_missing_fixture_expectation(self):
        cases = check.load('cases.json')
        del cases['math'][0]['raw']
        with self.assertRaises(ValidationError):
            check.Draft202012Validator(check.load('cases.schema.json')).validate(cases)

    def test_missing_or_duplicate_behavior(self):
        for group, rows in check.load('cases.json').items():
            for index in range(len(rows)):
                with self.subTest(group=group, index=index):
                    cases = check.load('cases.json')
                    cases[group].pop(index)
                    with self.assertRaises(ValueError):
                        check.validate_cases(self.data, cases)
            cases = check.load('cases.json')
            cases[group].append(rows[0])
            with self.assertRaises(ValueError):
                check.validate_cases(self.data, cases)

    def test_fixture_mapping(self):
        row = self.data['features']['search.match']
        del row['fixture']
        self.reject()
        row['fixture'] = 'math'
        self.reject()

    def test_windows_drift(self):
        from unittest.mock import patch
        for key in ('apps.open', 'search.match'):
            with self.subTest(key=key):
                self.data = check.load('manifest.json')
                self.data['features'][key]['Windows'] = {'status': 'unsupported', 'reason': 'stale claim'}
                self.reject()
        self.data = check.load('manifest.json')
        with patch.object(check, 'windows_tests', return_value=check.windows_tests() | {'apps.extra': 'commands/apps.extra'}):
            self.reject()
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder)
            for path in (check.ROOT / 'Windows/App').glob('*.cs'):
                shutil.copy(path, app)
            check.windows_inventory(app)
            (app / 'Extra.cs').write_text('yield return new("Unregistered", ...);')
            with self.assertRaises(ValueError):
                check.windows_inventory(app)
