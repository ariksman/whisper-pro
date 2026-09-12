#!/usr/bin/env python3
"""Build, audit, then run only macOS unit tests in a fresh, background-only host.

No app installation, GUI automation, simulator, signing-account operation, or
real-user data is needed. The build HOME still supplies the whisper dependency;
HOME/CFFIXED_USER_HOME are explicitly replaced in the generated test launch file.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import platform
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
p = argparse.ArgumentParser()
p.add_argument('--derived-data', default=str(ROOT / '.local-test-build'))
p.add_argument('--packages')
p.add_argument('--result-bundle')
p.add_argument('--build-only', action='store_true')
p.add_argument('--isolation-only', action='store_true')
p.add_argument('--only-testing', action='append', default=[])
a = p.parse_args()
dd = Path(a.derived_data).resolve()
dd.mkdir(parents=True, exist_ok=True)
homes = dd / 'test-homes'
homes.mkdir(exist_ok=True)
home = Path(tempfile.mkdtemp(prefix='run-', dir=homes)).resolve()
(home / 'Library/Preferences').mkdir(parents=True)
(home / 'Library/Application Support').mkdir(parents=True)

def run(args):
    print('$ ' + shlex.join([str(x) for x in args]), flush=True)
    result = subprocess.run(args, cwd=ROOT)
    print('EXIT_CODE=' + str(result.returncode), flush=True)
    if result.returncode: raise SystemExit(result.returncode)

destination = 'platform=macOS,arch=' + platform.machine()
command = ['xcodebuild', 'build-for-testing', '-project', 'Whisper Pro.xcodeproj',
    '-scheme', 'Whisper Pro', '-configuration', 'Debug', '-destination', destination,
    '-jobs', '2', '-parallel-testing-enabled', 'NO', '-only-testing:WhisperProTests',
    '-derivedDataPath', str(dd), '-clonedSourcePackagesDirPath', a.packages or str(dd / 'SourcePackages'),
    'CODE_SIGN_IDENTITY=-', 'CODE_SIGN_STYLE=Manual', 'CODE_SIGNING_REQUIRED=NO',
    'CODE_SIGNING_ALLOWED=YES', 'DEVELOPMENT_TEAM=', 'PROVISIONING_PROFILE_SPECIFIER=',
    'ENABLE_TESTABILITY=YES', 'CODE_SIGN_ENTITLEMENTS=' + str(ROOT / 'Whisper Pro/WhisperPro.local.entitlements'),
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LOCAL_BUILD WHISPERPRO_HEADLESS_TESTING',
    'PRODUCT_BUNDLE_IDENTIFIER=com.prakashjoshipax.WhisperPro.HeadlessTests',
    'INFOPLIST_KEY_LSBackgroundOnly=YES']
run(command)
products = dd / 'Build/Products'
app = products / 'Debug/Whisper Pro.app'
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
assert info.get('LSBackgroundOnly') is True, 'Test host must be background-only BEFORE launch'
assert info['CFBundleIdentifier'] == 'com.prakashjoshipax.WhisperPro.HeadlessTests'
run(['codesign', '-dvv', str(app)])
ent = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(app)], capture_output=True)
print(ent.stderr.decode(), flush=True)
print(ent.stdout.decode(), flush=True)
assert ent.returncode == 0
if ent.stdout.strip():
    entitlements = plistlib.loads(ent.stdout)
    assert not any('icloud' in key.lower() or 'team-identifier' in key.lower() for key in entitlements)

candidates = [x for x in products.glob('*.xctestrun') if x.name != 'Headless.xctestrun']
assert len(candidates) == 1, f'Expected exactly one generated xctestrun, got {candidates}'
data = plistlib.loads(candidates[0].read_bytes())
# Xcode's v2 xctestrun schema. Refuse unknown schemas instead of launching an
# unaudited fallback. Filter out every target except the unit-test bundle.
configs = data.get('TestConfigurations')
assert isinstance(configs, list) and configs
selected = []
for config in configs:
    targets = [t for t in config['TestTargets'] if t.get('BlueprintName') == 'WhisperProTests']
    assert len(targets) == 1
    target = targets[0]
    host = Path(target['TestHostPath'].replace('__TESTROOT__', str(products))).resolve()
    assert host == app.resolve(), f'Unexpected host: {host}'
    target.setdefault('EnvironmentVariables', {}).update({
        'HOME': str(home), 'CFFIXED_USER_HOME': str(home), 'WHISPERPRO_TEST_ROOT': str(home)})
    target['ParallelizationEnabled'] = False
    config['TestTargets'] = targets
    selected.extend(targets)
launch = products / 'Headless.xctestrun'
launch.write_bytes(plistlib.dumps(data))
receipt = {'host': str(app), 'testHome': str(home), 'launchFile': str(launch),
           'testTargets': [t['BlueprintName'] for t in selected],
           'backgroundOnly': info['LSBackgroundOnly'], 'bundleID': info['CFBundleIdentifier']}
(dd / 'headless-launch-audit.json').write_text(json.dumps(receipt, indent=2) + '\n')
print(json.dumps(receipt, indent=2), flush=True)
if a.build_only:
    print('BUILD/AUDIT ONLY: no test host launched.', flush=True)
    raise SystemExit(0)
# Exercise the audited background-only entry point without an XCTest event loop
# first: a fail-closed refusal should be immediate, not a runner timeout.
run(['env', 'HOME=' + str(home), 'CFFIXED_USER_HOME=' + str(home),
     'WHISPERPRO_TEST_ROOT=' + str(home),
     str(app / 'Contents/MacOS/Whisper Pro'), '--verify-isolation-only'])
assert (home / 'headless-receipt.json').is_file()
if a.isolation_only:
    print((home / 'headless-receipt.json').read_text(), flush=True)
    raise SystemExit(0)
result = a.result_bundle or str(dd / (home.name + '.xcresult'))
run(['xcodebuild', 'test-without-building', '-xctestrun', str(launch),
     '-destination', destination, '-jobs', '2',
     '-parallel-testing-enabled', 'NO', '-resultBundlePath', result,
     *['-only-testing:' + item for item in (a.only_testing or ['WhisperProTests'])]])
assert (home / 'headless-receipt.json').is_file(), 'The host did not prove isolated storage'
print((home / 'headless-receipt.json').read_text(), flush=True)
