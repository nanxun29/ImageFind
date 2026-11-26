"""Create an independently buildable source bundle without credentials or caches."""
import argparse
import hashlib
import tarfile
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('--output', type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
target = args.output or root / 'dist/imagefind-transfer-linux-0.1.1-source.tar.gz'
target.parent.mkdir(parents=True, exist_ok=True)
excluded = {'node_modules', 'dist', 'secrets', '.data', 'test-results', 'playwright-report', '__pycache__', '.git'}
sources = [root / 'transfer-linux', root / 'transfer-app/android/app/src/main/cpp/libsmb2']
with tarfile.open(target, 'w:gz') as archive:
    for source in sources:
        for file in sorted(source.rglob('*')):
            if not file.is_file() or any(p in excluded for p in file.relative_to(source).parts):
                continue
            if file.suffix in {'.exe', '.sqlite', '.key'} or file.name == 'transferd':
                continue
            if file.name == '.env' or file.name.startswith('.env.') or file.suffix in {'.pem', '.db'}:
                continue
            info = archive.gettarinfo(str(file), 'imagefind-transfer-linux-0.1.1/' + file.relative_to(root).as_posix())
            info.mode = 0o755 if file.suffix == '.sh' else 0o644
            info.uid = info.gid = 0
            with file.open('rb') as handle:
                archive.addfile(info, handle)
digest = hashlib.file_digest(target.open('rb'), 'sha256').hexdigest()
target.with_suffix(target.suffix + '.sha256').write_text(f'{digest}  {target.name}\n', encoding='utf-8', newline='\n')
print(f'{target}: {digest}')
