#!/usr/bin/env python3
"""Build and replace the one local developer app. Never install a release."""
import argparse
import ctypes
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import uuid

ROOT = Path(__file__).resolve().parent
APP = Path('/Applications/Mimi Dev.app')
ID = 'org.mimi.superagent.dev'


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def identity():
    available = output('/usr/bin/security', 'find-identity', '-v', '-p', 'codesigning')
    matches = re.findall(r'\b([0-9A-F]{40}) "Developer ID Application: .*? \(([A-Z0-9]{10})\)"', available)
    if len(matches) != 1:
        raise SystemExit('Expected one Developer ID Application identity. No ad-hoc fallback.')
    return matches[0]


def verify(app, team):
    if app.is_symlink() or not app.is_dir():
        raise SystemExit(f'Unexpected application path: {app}')
    requirement = f'identifier "{ID}" and anchor apple generic and certificate leaf[subject.OU] = "{team}" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--deep', '-R=' + requirement, app], check=True)
    with (app / 'Contents/Info.plist').open('rb') as f:
        info = plistlib.load(f)
    if info['CFBundleIdentifier'] != ID or info['CFBundleName'] != 'Mimi Dev':
        raise SystemExit('Refusing to replace a different application')
    return info['MimiSourceRevision']


def exchange(a, b):
    # macOS RENAME_SWAP: neither path disappears while the directories exchange.
    fn = ctypes.CDLL(None, use_errno=True).renamex_np
    if fn(os.fsencode(a), os.fsencode(b), 2) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


def install(cert, team):
    if os.path.lexists(APP):
        verify(APP, team)
    revision = output('git', '-C', ROOT, 'rev-parse', 'HEAD')
    if output('git', '-C', ROOT, 'status', '--porcelain', '--', '.', '../frontend/web/shared', '../tools/realtime/visual_overlay.js'):
        raise SystemExit('Commit the build inputs before installing Mimi Dev.')
    with tempfile.TemporaryDirectory(prefix='.mimi-dev-', dir=APP.parent) as tmp:
        stage = Path(tmp) / 'Mimi.app'
        env = dict(os.environ, MIMI_MACOS_BUNDLE_ID=ID, MIMI_CODESIGN_IDENTITY='-')
        env.pop('MIMI_WEBP_DIR', None)
        subprocess.run([ROOT/'build.sh', tmp], env=env, check=True)
        info = stage / 'Contents/Info.plist'
        data = plistlib.loads(info.read_bytes())
        data.pop('CFBundleURLTypes', None)  # leave mimi:// to the release app
        data.update(CFBundleName='Mimi Dev', CFBundleDisplayName='Mimi Dev',
                    MimiSourceRevision=revision, CFBundleVersion=output('git','-C',ROOT,'rev-list','--count','HEAD'))
        info.write_bytes(plistlib.dumps(data))
        subprocess.run(['/usr/bin/codesign','--force','--sign',cert,'--options','runtime',
                        '--timestamp=none','--entitlements',ROOT/'Mimi.entitlements',stage],check=True)
        if verify(stage,team) != revision:
            raise SystemExit('Revision mismatch')
        if output('git','-C',ROOT,'rev-parse','HEAD') != revision or output(
            'git','-C',ROOT,'status','--porcelain','--','.','../frontend/web/shared','../tools/realtime/visual_overlay.js'):
            raise SystemExit('Build inputs changed during compilation')
        if os.path.lexists(APP):
            old = verify(APP,team)
            if subprocess.run(['pgrep','-f','^/Applications/Mimi Dev[.]app/Contents/MacOS/Mimi( |$)'],
                              stdout=subprocess.DEVNULL).returncode != 1:
                raise SystemExit('Quit Mimi Dev before updating.')
            archive = APP.parent / f'.mimi-dev-{uuid.uuid4().hex}.previous'
            exchange(stage, APP)
            try:
                verify(APP,team)
                stage.rename(archive)
            except BaseException:
                exchange(stage,APP)
                raise
            print('Archived',old,archive)
        else:
            stage.rename(APP)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['install','open','status'])
    action = parser.parse_args().action
    cert, team = identity()
    if action == 'install':
        install(cert,team)
    print(APP, ID, team, verify(APP,team))
    if action == 'open':
        subprocess.run(['/usr/bin/open',APP],check=True)
