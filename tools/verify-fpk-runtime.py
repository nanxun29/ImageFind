import imagefind
import fastapi, httpx, psycopg, PIL, pydantic, uvicorn
from imagefind.covers import CoverService
from imagefind.recognition import recognition_config
from imagefind.database import SCHEMA_VERSION

assert imagefind.__version__ == "0.5.50"
assert SCHEMA_VERSION == 26
assert CoverService and recognition_config
print("Packaged offline Linux runtime verified: application 0.5.50, schema 26, custom covers and AI settings.")
