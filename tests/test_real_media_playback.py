"""Real FFmpeg against an isolated authenticated HTTP media endpoint."""

import io
import os
import socket
import struct
import subprocess
import threading
import time

import httpx
import pytest
from PIL import Image
from test_uploads_and_storage import _app


@pytest.mark.skipif(
    not os.environ.get("IMAGEFIND_TEST_FFMPEG"), reason="Set IMAGEFIND_TEST_FFMPEG for real codec verification"
)
def test_tail_moov_range_decode_and_portrait_cover_keep_complete_picture(tmp_path):
    import uvicorn

    binary = os.environ["IMAGEFIND_TEST_FFMPEG"]
    app, media, source, headers = _app(tmp_path)
    path = media / "portrait.mp4"
    subprocess.run(
        [
            binary,
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=red:s=180x320:r=12",
            "-vf",
            "drawbox=x=0:y=160:w=180:h=160:color=blue:t=fill",
            "-t",
            "2",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-y",
            str(path),
        ],
        check=True,
        timeout=30,
    )
    data = path.read_bytes()
    # Move only the trailing moov further away; sample offsets in mdat stay valid.
    moov = data.rfind(b"moov") - 4
    assert moov > 0 and data[moov + 4 : moov + 8] == b"moov"
    padding = 4 * 1024 * 1024
    path.write_bytes(data[:moov] + struct.pack(">I4s", padding, b"free") + bytes(padding - 8) + data[moov:])
    service = app.state.services
    service.settings.ffmpeg_path = binary
    service.scanner.refresh_path("scan", source, path.name)
    with service.db.transaction() as conn:
        video = conn.execute("SELECT id FROM videos").fetchone()["id"]
        conn.execute("UPDATE videos SET duration_ms=2000,width=180,height=320 WHERE id=?", (video,))
    requests = []

    @app.middleware("http")
    async def inspect(request, call_next):
        if request.url.path.endswith("/stream"):
            requests.append((request.method, request.headers.get("range")))
        return await call_next(request)

    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    sock.listen(128)
    server = uvicorn.Server(uvicorn.Config(app, log_level="error", lifespan="off"))
    thread = threading.Thread(target=server.run, kwargs={"sockets": [sock]}, daemon=True)
    thread.start()
    try:
        for _ in range(100):
            if server.started:
                break
            time.sleep(0.02)
        assert server.started
        url = f"http://127.0.0.1:{sock.getsockname()[1]}/api/v1/videos/{video}/stream"
        with httpx.Client(trust_env=False, headers=headers, timeout=10) as client:
            head = client.head(url)
            assert head.status_code == 200 and head.content == b""
            assert int(head.headers["content-length"]) == path.stat().st_size
            suffix = client.get(url, headers={"Range": "bytes=-128"})
            assert suffix.status_code == 206
            assert suffix.content == path.read_bytes()[-128:]
            invalid = client.get(url, headers={"Range": f"bytes={path.stat().st_size}-"})
            assert invalid.status_code == 416 and invalid.headers["content-range"] == f"bytes */{path.stat().st_size}"
        result = subprocess.run(
            [
                binary,
                "-v",
                "error",
                "-headers",
                f"Authorization: {headers['Authorization']}\r\n",
                "-ss",
                "1",
                "-i",
                url,
                "-frames:v",
                "1",
                "-f",
                "null",
                "-",
            ],
            capture_output=True,
            timeout=20,
        )
        assert result.returncode == 0, result.stderr.decode()
        assert any(method == "GET" and value and value != "bytes=0-" for method, value in requests)
        preview = service.covers.preview(video, 0)
        with Image.open(io.BytesIO(preview)) as image:
            assert image.size == (180, 320)
            red = image.convert("RGB").getpixel((90, 40))
            blue = image.convert("RGB").getpixel((90, 280))
            assert red[0] > 180 and red[2] < 60 and blue[2] > 180 and blue[0] < 60
        submitted = service.covers.submit(video, data=preview)
        service.covers.generate(
            submitted["job_id"], {"video_id": video, "version": submitted["version"], "timestamp_ms": None}
        )
        with Image.open(service.covers.read(video)) as saved:
            assert saved.size == (180, 320)
    finally:
        server.should_exit = True
        thread.join(timeout=10)
        sock.close()
        assert not thread.is_alive()
