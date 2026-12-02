"""Offline native Chromium regression; run on macOS with Electron and Node C headers.

python3 .github/scripts/browser-snippets-macos/run.py /path/to/Electron.app/Contents/MacOS/Electron --node-include /path/to/include/node

No macOS Input Monitoring or Accessibility approval is required. The test feeds the
production monitor local NSEvents, reads Chromium's real AX text and selection,
and routes outgoing keyboard events only to its own invisible Cocoa renderer.
"""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('electron', type=Path)
    parser.add_argument('--node-include', type=Path)
    parser.add_argument('--product-source', type=Path, help='Compare a previously saved macos.m')
    parser.add_argument('--temp-root', type=Path)
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    headers = args.node_include
    if headers is None:
        node = subprocess.check_output(['node', '-p', 'process.execPath'], text=True).strip()
        headers = Path(node).resolve().parents[1] / 'include' / 'node'
    if not (headers / 'node_api.h').is_file():
        parser.error('pass --node-include pointing to node_api.h')
    with tempfile.TemporaryDirectory(prefix='devkit-native-browser-',dir=args.temp_root) as tmp:
        directory = Path(tmp).resolve()
        matcher = directory / 'matcher.a'
        subprocess.run(['rustc','--edition=2021','--crate-type=staticlib',here.parent/'test_snippets_macos.rs','-o',matcher],check=True)
        compile_args = ['clang','-fobjc-arc','-Wno-deprecated-declarations','-framework','AppKit',
                        '-framework','ApplicationServices','-framework','Carbon','-bundle','-undefined',
                        'dynamic_lookup','-I',headers]
        if args.product_source:
            compile_args.append(f'-DDEVKIT_MACOS_SOURCE="{args.product_source.resolve()}"')
        subprocess.run([*compile_args,here/'native.m',matcher,'-o',directory/'native.node'],check=True)
        env = dict(os.environ, DEVKIT_BROWSER_TEST_DIR=str(directory))
        return subprocess.run([args.electron.resolve(),here/'main.cjs'],env=env,timeout=55).returncode


if __name__ == '__main__':
    raise SystemExit(main())
