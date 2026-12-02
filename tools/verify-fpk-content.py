from pathlib import Path
import hashlib, io, json, tarfile, zipfile, sys, tomllib, subprocess, re, os, tempfile

root = Path(__file__).resolve().parents[1]
package = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root / 'dist/imagefind-0.5.6000000-x86_64.fpk'
app_version = tomllib.loads((root/'pyproject.toml').read_text())['project']['version']
package_version = package.name.removeprefix('imagefind-').removesuffix('-x86_64.fpk')
with tarfile.open(package, 'r:gz') as outer:
    manifest = {key.strip():value.strip() for line in outer.extractfile('manifest').read().decode().splitlines() if '=' in line for key,value in [line.split('=',1)]}
    assert manifest['version'] == package_version
    assert manifest['install_dep_apps'] == 'python312,nxsir.postgresql'
    assert all(not Path(m.name).is_absolute() and '..' not in Path(m.name).parts for m in outer.getmembers())
    lifecycle = [file for file in sorted((root/'fnos/cmd').iterdir()) if file.is_file()]
    for file in lifecycle:
        name = 'cmd/' + file.name
        assert outer.extractfile(name).read() == file.read_bytes(), name
        assert outer.getmember(name).mode & 0o111, name
        subprocess.run([os.environ.get('IMAGEFIND_BASH', 'bash'), '-n'], input=outer.extractfile(name).read(), check=True, capture_output=True)
    with tarfile.open(fileobj=io.BytesIO(outer.extractfile('app.tgz').read()),mode='r:gz') as app:
        names = app.getnames()
        assert not any(n.startswith(('data/','models/','cache/','postgresql/')) for n in names)
        frontend = list((root/'frontend/dist').rglob('*'))
        for file in frontend:
            if file.is_file():
                assert app.extractfile('frontend/'+file.relative_to(root/'frontend/dist').as_posix()).read() == file.read_bytes(), str(file)
        wheel_name = next(n for n in names if n.startswith('runtime/imagefind-') and n.endswith('.whl'))
        with tempfile.TemporaryDirectory(prefix='imagefind-wheel-verify-') as temporary:
            wheel_path = Path(temporary) / Path(wheel_name).name
            wheel_path.write_bytes(app.extractfile(wheel_name).read())
            imported = subprocess.check_output([
                sys.executable, '-I', '-c',
                'import sys; sys.path.insert(0,sys.argv[1]); import imagefind; from importlib.metadata import version; print(imagefind.__version__); print(version("imagefind"))',
                str(wheel_path),
            ], text=True).splitlines()
            assert imported == [app_version, app_version], f'Packaged runtime version mismatch: {imported}'
        with zipfile.ZipFile(io.BytesIO(app.extractfile(wheel_name).read())) as wheel:
            sources = list((root/'backend/imagefind').rglob('*.py'))
            for file in sources:
                name = 'imagefind/'+file.relative_to(root/'backend/imagefind').as_posix()
                assert wheel.read(name) == file.read_bytes(), name
            digest = hashlib.sha256()
            for name in sorted(wheel.namelist()):
                digest.update(name.encode());digest.update(wheel.read(name))
            digest.update(app.extractfile('runtime/runtime-core.txt').read())
            version = app.extractfile('runtime/VERSION').read().decode().splitlines()
            assert version == [package_version,app_version,digest.hexdigest()]
        wheels = [n for n in names if n.startswith('runtime/wheels/') and n.endswith('.whl')]
        normalize = lambda name: re.sub(r"[-_.]+", "-", name).lower()
        pins = {normalize(match[1]): match[2] for line in (root/'requirements/runtime-core.txt').read_text().splitlines() if (match := re.fullmatch(r"([A-Za-z0-9_.-]+)(?:\[[^]]+\])?==([^\s]+)", line))}
        actual_pins = {normalize(Path(name).name.split('-')[0]): Path(name).name.split('-')[1] for name in wheels}
        assert actual_pins == pins
        assert len(wheels) == len(pins)
        assert all('win_' not in n and 'macosx' not in n for n in wheels)
        assert app.extractfile('bin/libOpenCL.so.1').read() == (root/'vendor/libOpenCL.so.1').read_bytes()
checksum = hashlib.sha256(package.read_bytes()).hexdigest()
assert (package.with_suffix('.fpk.sha256')).read_text().split()[0] == checksum
result = {'package':package.name,'package_version':manifest['version'],'application_version':version[1],'size_bytes':package.stat().st_size,'sha256':checksum,'frontend_files_matched':sum(p.is_file() for p in frontend),'backend_files_matched':len(sources),'offline_linux_wheels':len(wheels),'lifecycle_files_matched':len(lifecycle),'lifecycle_script_syntax_verified':True,'package_identity':version[2],'fnpack':'1.2.3','target':'x86_64 fnOS >= 1.2.0','device_install_verified':False}
package.with_suffix('.verification.json').write_text(json.dumps(result,ensure_ascii=False,indent=2),encoding='utf8')
print(json.dumps(result,ensure_ascii=False,indent=2))
