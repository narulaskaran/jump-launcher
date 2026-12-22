"""Portable contract checks for Jump's current Swift registration conventions."""
import json
import re
import sys
from pathlib import Path

from jsonschema import Draft202012Validator

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON key")
    return result


def load(name):
    return json.loads((HERE / name).read_text(), object_pairs_hook=unique)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def source(path):
    return re.sub(r'//[^\n]*|/\*.*?\*/', '', path.read_text(), flags=re.S)


def inventory(app):
    core = source(app / 'App/AppCore.swift')
    bindings = dict(re.findall(r'let\s+(\w+)\s*=\s*(\w+Module)\s*\(', core))
    calls = re.findall(r'registry\s*\.\s*register\s*\((\w+)\)', core)
    require(len(calls) == len(re.findall(r'registry\s*\.\s*register\b', core)),
            'unknown registration syntax')
    registered = [bindings.get(name) for name in calls]
    modules = {}
    features = set()
    for path in app.rglob('*.swift'):
        code = source(path)
        for name in re.findall(r'(?:class|struct|actor)\s+(\w+)\s*:\s*JumpModule\b', code):
            mid = re.search(r'\blet id = "([^"]+)"', code)[1]
            require(mid not in modules and registered.count(name) == 1, name)
            modules[mid] = name
            features.add(mid + '.module')
            for screen in re.findall(r'(?:let \w+ScreenID|enum ScreenID\s*\{\s*static let \w+) = "([^"]+)"', code):
                features.add(f'{mid}.screen-{screen}')
            for file in path.parent.rglob('*.swift'):
                body = source(file)
                for block in re.findall(r'enum ActionID\s*\{([^}]*)}', body):
                    entries = re.findall(r'static let (\w+)\s*=\s*"([^"]+)"', block)
                    require(entries and len(entries) == block.count('static let'), str(file))
                    for key, value in entries:
                        require(re.search(r'(?:case |== )ActionID\.' + key + r'\b', body),
                                f'missing dispatch test target {mid}.{value}')
                        features.add(f'{mid}.{value}')
                for value in re.findall(r'(?:actionID\s*==\s*|PaletteActionDescriptor\(\s*id:\s*)"([^"]+)"', body):
                    require(f'actionID == "{value}"' in body, value)
                    features.add(f'{mid}.{value}')
                for value in re.findall(r'(?:screenID == |case )"([\w-]+)"', body):
                    if file == path:
                        features.add(f'{mid}.screen-{value}')
    require(set(registered) == set(modules.values()) and modules, 'registry mismatch')
    for action, mid in re.findall(r'action: .init\(id: "(\w+)".*?route: ModuleRoute\(moduleID: "(\w+)"', core, re.S):
        features.add(f'{mid}.{action}')
    return features


FIXTURES = {
    'search.match': ('matching', {'diacritics', 'unicode', 'miss', 'empty'}),
    'search.rank': ('ranking', {'decay', 'tie', 'duplicate'}),
    'calculator.evaluate': ('math', {'decimal', 'precedence', 'grouping', 'zero-divisor', 'unmatched'}),
}


def validate_cases(data, cases):
    Draft202012Validator(load('cases.schema.json')).validate(cases)
    mapping = {k: row['fixture'] for k, row in data['features'].items() if 'fixture' in row}
    require(mapping == {k: v[0] for k, v in FIXTURES.items()}, 'incorrect fixture mapping')
    require(set(mapping.values()) == set(cases), 'unmapped fixture suite')
    consumer = source(ROOT / 'Tests/JumpCoreTests/ConformanceTests.swift')
    for key, (group, required) in FIXTURES.items():
        ids = [item['id'] for item in cases[group]]
        require(len(ids) == len(set(ids)) and required <= set(ids), f'case coverage: {group}')
        body = consumer.partition('func ' + SWIFT[key] + '(')[2].partition('@Test')[0]
        require('Cases.load().' + group in body and 'for item in cases' in body
                and '#expect(' in body, f'missing Swift consumer: {key}')


def validate(data, actions):
    Draft202012Validator(load('schema.json')).validate(data)
    validate_cases(data, load('cases.json'))
    require(actions - set(SWIFT) == LEGACY_WIRING,
            f'update native test mapping for {(actions - set(SWIFT)) ^ LEGACY_WIRING}')
    require("darkMode.toggle" in actions, "missing dark mode dispatch")
    required = actions | set(SWIFT)
    require(set(data['features']) == required, f'feature mismatch {required ^ set(data["features"])}')
    tests = '\n'.join(source(p) for p in (ROOT / 'Tests').rglob('*.swift'))
    for key, row in data['features'].items():
        mac = row['macOS']
        test = SWIFT.get(key, 'wiring/' + key)
        require(mac == {'status': 'implemented', 'test': test}, key)
        if key in SWIFT:
            require(re.search(r'@Test\s+func\s+' + test + r'\(', tests), test)
        win = row['Windows']
        require(win['status'] == 'unsupported', 'Windows needs a registry adapter and native CI')
        if key.startswith('messages.'):
            require('iMessage' in win['reason'], key)


def matrix(data):
    rows = ['# Jump support matrix', '', 'Generated by `python3 Conformance/check.py --write`.',
            '', 'Shared behavior runs on Linux and macOS. Other native tests run on macOS. Wiring only means static source checks. Windows has no runner.',
            '', '| Capability | Coverage | macOS test (implemented) | Windows |', '|---|---|---|---|']
    for key, row in sorted(data['features'].items()):
        coverage = ('Shared behavior / ' + row['fixture'] if 'fixture' in row else
                    'Wiring only' if key in LEGACY_WIRING else 'Native test')
        rows.append(f"| {key} | {coverage} | `{row['macOS']['test']}` | Unsupported — {row['Windows']['reason']} |")
    return '\n'.join(rows) + '\n'


# Only these pre-port features may rely on source wiring tests alone.
LEGACY_WIRING = set("""
apps.copyPath apps.forceQuit apps.forceQuitConfirmed apps.module apps.open apps.quit
apps.restart apps.reveal caffeine.configure caffeine.indefinite caffeine.module
caffeine.off caffeine.screen-duration caffeine.start caffeine.toggle
calculator.copyFormatted calculator.copyRaw calculator.module clipboard.clear-all
clipboard.confirm-clear-all clipboard.copy clipboard.delete clipboard.module
clipboard.open clipboard.screen-history core.module core.quit core.reloadApplications
core.reloadScripts core.restart core.settings darkMode.module messages.findChat
messages.module messages.screen-picker messages.screen-thread scripts.copyPath
scripts.edit scripts.module scripts.reveal scripts.run scripts.runConfirmed
scripts.screen-args scripts.screen-output scripts.stop scripts.submit
""".split())

SWIFT = {
    'search.match': 'sharedMatching',
    'search.rank': 'sharedRanking',
    'calculator.evaluate': 'sharedMath',
    'apps.canonicalize': 'canonicalizerPrefersUserPathOverHigherSystemVersion',
    'clipboard.encrypt': 'clipboardHKDFSeparatesPayloadAndDedupKeys',
    'caffeine.parseDuration': 'caffeineParserHandlesValidHoursAndSuffixes',
    'scripts.metadata': 'scriptHeaderParsesRecognizedMetadata',
    'messages.reply': 'eventUsesExactChatAndLiteralText',
    'messages.search': 'searchByContactNameAndNickname',
    'darkMode.toggle': 'darkModeGetEvent',
}

if __name__ == '__main__':
    manifest = load('manifest.json')
    validate(manifest, inventory(ROOT / 'Sources/JumpApp'))
    output = HERE / 'SUPPORT.md'
    if sys.argv[1:] == ['--write']:
        output.write_text(matrix(manifest))
    require(output.read_text() == matrix(manifest), 'stale SUPPORT.md')
    print(len(manifest['features']), 'capabilities validated')
