"""Check the lean APK against the last universal release (stdlib only)."""
import argparse
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile


def verify(apk, baseline, abi, updated_web=()):
    with ZipFile(apk) as lean, ZipFile(baseline) as previous:
        entries = set(lean.namelist())
        architectures = {n.split('/')[1] for n in entries if n.startswith('lib/')}
        if architectures != {abi}:
            raise ValueError(f'Unexpected native architectures: {architectures}')
        native = {n for n in previous.namelist() if n.startswith(f'lib/{abi}/')}
        if not native or not native.issubset(entries):
            raise ValueError('Required native libraries are missing')
        # App AOT code changes with the release; player/proxy/FFmpeg/engine
        # binaries must remain byte-identical for the selected architecture.
        protected = native - {f'lib/{abi}/libapp.so'}
        protected.update(n for n in previous.namelist()
                         if n.startswith('assets/lan_share/') or n in (
                             'assets/geoip.dat', 'assets/geosite.dat',
                             'assets/geoip-only-cn-private.dat'))
        web_root = Path(__file__).resolve().parents[1] / 'android/app/src/main/assets/lan_share'
        updated = set()
        for filename in updated_web:
            name = 'assets/lan_share/' + filename
            if (Path(filename).name != filename or name not in protected or
                    Path(filename).suffix not in {'.js', '.css', '.html'}):
                raise ValueError(f'Invalid web asset: {filename}')
            if name not in entries or lean.read(name) != (web_root / filename).read_bytes():
                raise ValueError(f'Packaged resource differs from source: {name}')
            updated.add(name)
        for name in sorted(protected - updated):
            if name not in entries or lean.read(name) != previous.read(name):
                raise ValueError(f'Preserved feature binary/resource changed: {name}')
        font = 'assets/flutter_assets/fonts/MaterialIcons-Regular.otf'
        if lean.getinfo(font).file_size >= previous.getinfo(font).file_size:
            raise ValueError('Unused icon font glyphs were not trimmed')
        if apk.stat().st_size >= baseline.stat().st_size:
            raise ValueError('APK did not become smaller')
        return {
            'apk': str(apk.resolve()), 'abi': abi,
            'bytes': apk.stat().st_size,
            'baseline_bytes': baseline.stat().st_size,
            'reduction_percent': round(100 * (1 - apk.stat().st_size / baseline.stat().st_size), 2),
            'native_library_count': len(native),
            'unchanged_feature_entries': len(protected - updated),
            'web_assets_verified_against_source': sorted(updated),
            'material_font_bytes': lean.getinfo(font).file_size,
            'sha256': hashlib.sha256(apk.read_bytes()).hexdigest(),
        }


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--baseline', type=Path, required=True)
    parser.add_argument('--abi', default='arm64-v8a')
    parser.add_argument('--output', type=Path)
    parser.add_argument('--updated-web', action='append', default=[], metavar='FILENAME',
                        help='Check a changed top-level UI file against source instead of the old APK')
    args = parser.parse_args()
    report = verify(args.apk, args.baseline, args.abi, args.updated_web)
    text = json.dumps(report, ensure_ascii=True, indent=2)
    if args.output:
        args.output.write_text(text + '\n', encoding='utf-8')
    print(text)
