from pathlib import Path
import hashlib, io, json, tarfile, zipfile

root = Path(__file__).resolve().parents[1]
package = root / 'dist/imagefind-0.5.5000005-x86_64.fpk'
with tarfile.open(package, 'r:gz') as outer:
    manifest = {key.strip():value.strip() for line in outer.extractfile('manifest').read().decode().splitlines() if '=' in line for key,value in [line.split('=',1)]}
    assert manifest['version'] == '0.5.5000005'
    assert manifest['install_dep_apps'] == 'python312,nxsir.postgresql'
    assert all(not Path(m.name).is_absolute() and '..' not in Path(m.name).parts for m in outer.getmembers())
    with tarfile.open(fileobj=io.BytesIO(outer.extractfile('app.tgz').read()),mode='r:gz') as app:
        names = app.getnames()
        assert not any(n.startswith(('data/','models/','cache/','postgresql/')) for n in names)
        frontend = list((root/'frontend/dist').rglob('*'))
        for file in frontend:
            if file.is_file():
                assert app.extractfile('frontend/'+file.relative_to(root/'frontend/dist').as_posix()).read() == file.read_bytes(), str(file)
        wheel_name = next(n for n in names if n.startswith('runtime/imagefind-') and n.endswith('.whl'))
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
            assert version == ['0.5.5000005','0.5.50',digest.hexdigest()]
        wheels = [n for n in names if n.startswith('runtime/wheels/') and n.endswith('.whl')]
        assert len(wheels) == 39
        assert all('win_' not in n and 'macosx' not in n for n in wheels)
        assert app.extractfile('bin/libOpenCL.so.1').read() == (root/'vendor/libOpenCL.so.1').read_bytes()
checksum = hashlib.sha256(package.read_bytes()).hexdigest()
assert (package.with_suffix('.fpk.sha256')).read_text().split()[0] == checksum
result = {'package':package.name,'package_version':manifest['version'],'application_version':version[1],'size_bytes':package.stat().st_size,'sha256':checksum,'frontend_files_matched':sum(p.is_file() for p in frontend),'backend_files_matched':len(sources),'offline_linux_wheels':len(wheels),'package_identity':version[2],'fnpack':'1.2.3','target':'x86_64 fnOS >= 1.2.0','device_install_verified':False}
(root/'dist/imagefind-0.5.5000005-x86_64.verification.json').write_text(json.dumps(result,ensure_ascii=False,indent=2),encoding='utf8')
print(json.dumps(result,ensure_ascii=False,indent=2))
