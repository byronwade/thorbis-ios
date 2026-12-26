#!/usr/bin/env python3
"""Run the rules for deleting an account on any machine with a Swift toolchain (Linux included).

SWIFTC picks the compiler (else `xcrun swiftc` when xcrun exists, else `swiftc`).
"""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]

if os.environ.get('SWIFTC'):
    swiftc = [os.environ['SWIFTC']]
elif shutil.which('xcrun'):
    swiftc = ['xcrun', 'swiftc']
else:
    swiftc = ['swiftc']

with tempfile.TemporaryDirectory(prefix='thorbis-account-deletion-') as d:
    binary = Path(d) / 'account-deletion-host'
    subprocess.run(swiftc + ['-swift-version', '6', '-parse-as-library', '-module-name', 'AccountDeletionHost',
                             str(root / 'Thorbis/Sources/AccountDeletion.swift'),
                             str(root / 'scripts/tests/account_deletion_host.swift'), '-o', str(binary)],
                   check=True, cwd=d)
    sys.stdout.flush()
    subprocess.run([str(binary)], check=True)
