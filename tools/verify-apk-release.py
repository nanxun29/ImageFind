"""Verify a release APK and write its checksum and reviewable metadata."""
import argparse
import hashlib
import json
import os
import re
import subprocess
import zipfile
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('apk', type=Path)
parser.add_argument('--sdk', type=Path, required=True)
parser.add_argument('--application-id', default='com.imagefind.mobile')
parser.add_argument('--build-tools', default='36.1.0')
parser.add_argument('--abis', nargs='+', default=['arm64-v8a', 'armeabi-v7a', 'x86_64'])
parser.add_argument('--previous', type=Path, required=True)
parser.add_argument('--version-name', required=True)
parser.add_argument('--version-code', required=True)
args = parser.parse_args()
# A failed verification must not leave a previous APK's success sidecars.
for sidecar in (args.apk.with_suffix('.apk.sha256'), args.apk.with_suffix('.verification.json')):
    sidecar.unlink(missing_ok=True)
commands = args.sdk / 'build-tools' / args.build_tools

def run(name, *values):
    executable = commands / name
    if os.name == 'nt':
        executable = executable.with_suffix('.bat' if name == 'apksigner' else '.exe')
    return subprocess.run([str(executable), *map(str, values)], check=True, capture_output=True, text=True).stdout

def certificate(output):
    match = re.search(r'Signer #1 certificate SHA-256 digest: ([a-f0-9]+)', output)
    assert match, 'Missing signing certificate digest'
    return match.group(1)

badging = run('aapt', 'dump', 'badging', args.apk)
package = re.search(r"package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", badging)
assert package and package.groups() == (args.application_id, args.version_code, args.version_name)
assert 'application-debuggable' not in badging
signature = run('apksigner', 'verify', '--verbose', '--print-certs', args.apk)
assert 'Verified using v2 scheme (APK Signature Scheme v2): true' in signature
assert certificate(signature) == certificate(run('apksigner', 'verify', '--print-certs', args.previous))
run('zipalign', '-c', '-P', '16', '-v', '4', args.apk)
with zipfile.ZipFile(args.apk) as archive:
    assert archive.testzip() is None
    abis = sorted({name.split('/')[1] for name in archive.namelist() if name.startswith('lib/') and name.endswith('.so')})
    assert abis == sorted(args.abis), f'Unexpected ABI set: {abis}'
    assert all(f'lib/{abi}/libapp.so' in archive.namelist() for abi in abis)
    assert all(f'lib/{abi}/libsqlite3.so' in archive.namelist() for abi in abis), 'SQLite native library missing from one or more ABIs'
    native_assets = json.loads(archive.read('assets/flutter_assets/NativeAssetsManifest.json'))['native-assets']
    for native_arch in ({'armeabi-v7a': 'android_arm', 'arm64-v8a': 'android_arm64', 'x86_64': 'android_x64'}[abi] for abi in abis):
        assert native_assets.get(native_arch, {}).get('package:sqlite3/src/ffi/libsqlite3.g.dart') == ['absolute', 'libsqlite3.so'], f'SQLite native asset mapping missing for {native_arch}'
    native_libraries = {}
    for abi in abis:
        libraries = [name for name in archive.namelist() if name.startswith(f'lib/{abi}/') and name.endswith('.so')]
        expected_class, expected_machine = {'armeabi-v7a': (1, 40), 'arm64-v8a': (2, 183), 'x86_64': (2, 62)}[abi]
        for name in libraries:
            with archive.open(name) as library:
                header = library.read(20)
            assert header[:4] == b'\x7fELF', f'Invalid native library: {name}'
            assert header[4] == expected_class and header[5] == 1, f'Invalid ELF format: {name}'
            assert int.from_bytes(header[18:20], 'little') == expected_machine, f'Native CPU mismatch: {name}'
        assert f'lib/{abi}/libsodium.so' in libraries, f'Sodium native library missing for {abi}'
        if args.application_id == 'com.imagefind.mobile':
            assert f'lib/{abi}/libmpv.so' in libraries, f'Player native library missing for {abi}'
        if args.application_id == 'com.imagefind.transfer':
            assert f'lib/{abi}/libarchive-jni.so' in libraries, f'Archive native library missing for {abi}'
        native_libraries[abi] = sorted(Path(name).name for name in libraries)
checksum = hashlib.file_digest(args.apk.open('rb'), 'sha256').hexdigest()
args.apk.with_suffix('.apk.sha256').write_text(f'{checksum}  {args.apk.name}\n')
result = {
    'package': args.apk.name, 'application_id': package.group(1),
    'version_name': args.version_name, 'version_code': int(args.version_code),
    'size_bytes': args.apk.stat().st_size, 'sha256': checksum,
    'certificate_sha256': certificate(signature), 'signature_v2_verified': True,
    'same_certificate_as_previous_release': True, 'alignment_16k_verified': True,
    'zip_crc_verified': True, 'abis': abis, 'sqlite_native_libraries_verified': True, 'sqlite_native_asset_manifest_verified': True, 'debuggable': False,
    'native_library_elf_headers_verified': True, 'native_library_architectures_verified': True, 'native_libraries': native_libraries,
    'physical_device_verified': False,
}
args.apk.with_suffix('.verification.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
print(json.dumps(result, ensure_ascii=False, indent=2))
