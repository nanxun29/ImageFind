import os
import imagefind
import fastapi, httpx, psycopg, PIL, pydantic, uvicorn, jwt
from imagefind.identity import IdentityService
from imagefind.covers import CoverService
from imagefind.recognition import recognition_config
from imagefind.database import SCHEMA_VERSION
from imagefind.playback_quality import PlaybackQualityService, output_size
from imagefind.api import router

assert imagefind.__version__ == os.environ.get("IMAGEFIND_EXPECTED_VERSION", "0.5.69")
assert SCHEMA_VERSION == 33
assert CoverService and recognition_config and IdentityService and jwt.PyJWK
assert PlaybackQualityService and output_size(1920, 1080, "480p") == (852, 480)
paths = {route.path for route in router.routes}
assert {"/api/v1/videos/{video_id}/qualities", "/api/v1/videos/{video_id}/playback-sessions", "/api/v1/playback-sessions/{session_id}"} <= paths
assert {"/api/v1/collections/{collection_id}/unassigned-videos", "/api/v1/tags/{tag_id}/examples", "/api/v1/tags/{tag_id}/examples/preview", "/api/v1/videos/{video_id}/reference-frames"} <= paths
assert {"/api/v1/people/{target_id}/merge", "/api/v1/people/{person_id}/reference-samples", "/api/v1/people/{person_id}"} <= paths
assert {"/api/v1/actors/page", "/api/v1/people/{person_id}/videos/page"} <= paths
assert {"/api/v1/duplicate-suggestions", "/api/v1/duplicate-suggestions/analyze"} <= paths
print(f"Packaged application imports verified: application {imagefind.__version__}, schema {SCHEMA_VERSION}, playback, library and directory pagination routes.")
