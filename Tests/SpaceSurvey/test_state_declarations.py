"""Type-check the storage views' actual State declarations on Swift without the Apple SDK.

An independent negative case protects against regressions masked by frontend -parse.
This is a Swift language check, NOT a SwiftUI target build.
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
VIEWS = ROOT / 'Feather/Views/Settings/Reset'
SWIFT = os.environ.get('SWIFTC', 'swiftc')
PREAMBLE = '''
import Foundation
@propertyWrapper struct State<Value> {
    private final class Box {
        var value: Value
        init(_ value: Value) { self.value = value }
    }
    private let box: Box
    init(wrappedValue: Value) { box = Box(wrappedValue) }
    var wrappedValue: Value { get { box.value } nonmutating set { box.value = newValue } }
    var projectedValue: State<Value> { self }
}
struct StorageFootprint {}
struct PreviewUsage {}
struct PreviewClearResult {}
enum PreviewCategory: Hashable { case library }
struct LegacyVersionChoice {}
typealias LocalizedStringKey = String
enum Category { case images }
'''

def run(path, swift):
    path.write_text(PREAMBLE + swift)
    return subprocess.run([SWIFT, '-swift-version', '5', '-typecheck', str(path)],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

with tempfile.TemporaryDirectory() as work:
    path = Path(work) / 'StateCheck.swift'
    bad = run(path, 'struct Invalid { @State var first = false, second = false }')
    assert bad.returncode != 0 and 'property wrapper can only apply to a single variable' in bad.stderr, bad.stderr
    sources, count = [], 0
    for file in sorted(VIEWS.glob('*.swift')):
        declarations = re.findall(r'^\s*(@State\b[^\n]*\bvar\b[^\n]*)$', file.read_text(), re.MULTILINE)
        if not declarations:
            continue
        sources += ['struct ' + file.stem + ' {', *declarations]
        if file.stem == 'LegacyMigrationView':
            sources += ['func update() { confirming = true; _ = $confirming; transferred = 2 }']
        if file.stem == 'StorageMaintenanceView':
            sources += ['func update() { busy = true; _ = $busy; selection = nil }']
        sources += ['}']
        count += len(declarations)
    assert count > 0, 'no real view declarations matched'
    good = run(path, '\n'.join(sources))
    assert good.returncode == 0, good.stderr
    print(f'PASS: Swift rejected grouped wrappers; {count} production storage State declarations type-checked, including projected/nonmutating usage')
