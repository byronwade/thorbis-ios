#!/usr/bin/env python3
"""Run the iPhone's copy of the server's name rule against the web's vector file on any machine
with a Swift toolchain (Linux included): the same checks as ThorbisTests/NameRuleTests.

SWIFTC picks the compiler (else `xcrun swiftc` when xcrun exists, else `swiftc`). THORBIS_WEB, when
set, is a Thorbis-TanStack checkout whose vector file must equal the iPhone copy byte for byte.
"""
from pathlib import Path
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
copy = root / 'ThorbisTests/person-name-vectors.json'
runner = root / 'ThorbisTests/NameRuleVectors.swift'

recorded = re.search(r'static let reviewedSHA256 = "([0-9a-f]{64})"', runner.read_text())
if recorded is None:
    sys.exit('reviewedSHA256 not found in ThorbisTests/NameRuleVectors.swift')
actual = hashlib.sha256(copy.read_bytes()).hexdigest()
if actual != recorded.group(1):
    sys.exit(f'vector copy sha256 {actual} does not match reviewedSHA256 {recorded.group(1)}')
print(f'vector copy sha256 {actual} matches reviewedSHA256')

web = os.environ.get('THORBIS_WEB')
if web:
    web_file = Path(web) / 'packages/validation/test/person-name-vectors.json'
    if web_file.read_bytes() != copy.read_bytes():
        sys.exit(f'web copy differs: {web_file}')
    print(f'web copy equal: {web_file}')
else:
    print('web copy not compared (THORBIS_WEB is not set)')

if os.environ.get('SWIFTC'):
    swiftc = [os.environ['SWIFTC']]
elif shutil.which('xcrun'):
    swiftc = ['xcrun', 'swiftc']
else:
    swiftc = ['swiftc']

with tempfile.TemporaryDirectory(prefix='thorbis-name-rule-') as d:
    binary = Path(d) / 'name-rule-host'
    subprocess.run(swiftc + ['-swift-version', '6', '-parse-as-library', '-module-name', 'NameRuleHost',
                             str(root / 'Thorbis/Sources/NameRule.swift'), str(runner),
                             str(root / 'scripts/tests/name_rule_host.swift'), '-o', str(binary)],
                   check=True, cwd=d)
    sys.stdout.flush()
    subprocess.run([str(binary), str(copy)], check=True)
