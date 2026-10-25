"""Exercise format validation with an ordinary 2x2 TIFF and a stub database."""
import asyncio
import json
import tempfile
from contextlib import contextmanager
from pathlib import Path
from types import SimpleNamespace

from PIL import Image
from starlette.datastructures import UploadFile, Headers
from imagefind.api import upload_query_image

class Db:
    @contextmanager
    def transaction(self):
        yield SimpleNamespace(execute=lambda *args: None)

async def main():
    with tempfile.TemporaryDirectory(prefix='imagefind-format-audit-') as directory:
        data = tempfile.SpooledTemporaryFile(max_size=10240)
        Image.new('RGB', (2, 2), 'blue').save(data, format='TIFF')
        data.seek(0)
        upload = UploadFile(file=data, filename='image.jpg', headers=Headers({'content-type': 'image/jpeg'}))
        app = SimpleNamespace(settings=SimpleNamespace(uploads_dir=Path(directory), max_upload_mb=20), db=Db())
        result = await upload_query_image(app, {}, upload)
        with Image.open(next(Path(directory).iterdir())) as image:
            detected = image.format
        proof = dict(input_mime='image/jpeg', actual_format=detected, accepted=bool(result.get('id')), scope='direct handler; stub DB; ordinary 2x2 TIFF; no exploit payload')
        Path(__file__).with_name('image-format-proof.json').write_text(json.dumps(proof, indent=2))
        print(proof)

asyncio.run(main())
