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
identity = parser.add_mutually_exclusive_group(required=True)
identity.add_argument('--previous', type=Path)
identity.add_argument('--certificate-sha256', help='Expected signing certificate digest (CI secret)')
parser.add_argument('--version-name', required=True)
parser.add_argument('--version-code', required=True)
args = parser.parse_args()
if args.certificate_sha256:
    args.certificate_sha256 = args.certificate_sha256.lower().replace(':', '')
    if not re.fullmatch(r'[a-f0-9]{64}', args.certificate_sha256):
        parser.error('--certificate-sha256 must contain a SHA-256 certificate digest')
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
expected_certificate = args.certificate_sha256 or certificate(run('apksigner', 'verify', '--print-certs', args.previous))
assert certificate(signature) == expected_certificate, 'Unexpected signing identity'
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
            assert 'assets/flutter_assets/assets/licenses/libsmb2.txt' in archive.namelist(), 'SMB license asset missing'
            assert any(b'Lcom/imagefind/transfer/NativeSmb;' in archive.read(name) for name in archive.namelist() if re.fullmatch(r'classes\d*\.dex', name)), 'SMB JNI bridge was removed or renamed'
            for library in ('libimagefind_smb.so', 'libsmb2.so'):
                assert f'lib/{abi}/{library}' in libraries, f'SMB native library missing for {abi}: {library}'
                elf = archive.read(f'lib/{abi}/{library}')
                if library == 'libimagefind_smb.so':
                    assert b'Java_com_imagefind_transfer_NativeSmb_perform' in elf, 'SMB JNI export missing'
                offset = int.from_bytes(elf[32:40], 'little')
                stride = int.from_bytes(elf[54:56], 'little')
                count = int.from_bytes(elf[56:58], 'little')
                if expected_class == 1:
                    offset = int.from_bytes(elf[28:32], 'little')
                    stride = int.from_bytes(elf[42:44], 'little')
                    count = int.from_bytes(elf[44:46], 'little')
                loads = []
                for index in range(count):
                    header = elf[offset + index * stride:offset + (index + 1) * stride]
                    if int.from_bytes(header[:4], 'little') == 1:
                        loads.append(int.from_bytes(header[48:56] if expected_class == 2 else header[28:32], 'little'))
                assert loads and all(align >= 16384 for align in loads), f'SMB ELF load alignment is below 16 KiB: {library}'
        native_libraries[abi] = sorted(Path(name).name for name in libraries)
checksum = hashlib.file_digest(args.apk.open('rb'), 'sha256').hexdigest()
args.apk.with_suffix('.apk.sha256').write_text(f'{checksum}  {args.apk.name}\n', newline='\n')
result = {
    'package': args.apk.name, 'application_id': package.group(1),
    'version_name': args.version_name, 'version_code': int(args.version_code),
    'size_bytes': args.apk.stat().st_size, 'sha256': checksum,
    'certificate_sha256': certificate(signature), 'signature_v2_verified': True,
    'same_certificate_as_previous_release': args.previous is not None,
    'expected_certificate_verified': True, 'alignment_16k_verified': True,
    'zip_crc_verified': True, 'abis': abis, 'sqlite_native_libraries_verified': True, 'sqlite_native_asset_manifest_verified': True, 'debuggable': False,
    'native_library_elf_headers_verified': True, 'native_library_architectures_verified': True, 'native_libraries': native_libraries,
    'physical_device_verified': False,
}
if args.application_id == 'com.imagefind.transfer':
    result.update(smb_native_libraries_verified=True,
                  smb_jni_bridge_and_export_verified=True,
                  smb_elf_16k_alignment_verified=True,
                  smb_license_asset_verified=True)
args.apk.with_suffix('.verification.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
print(json.dumps(result, ensure_ascii=False, indent=2))
