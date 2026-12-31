"""Relay a known-length HTTP video to ImageFind without staging it locally."""

import argparse
import hashlib
import os
import time
import uuid

import httpx


def send_chunk(api, path, block):
    digest = hashlib.sha256(block).hexdigest()
    for attempt in range(8):
        delay = min(30, 2**attempt)
        try:
            result = api.put(path, content=block, headers={"X-Chunk-Sha256": digest})
        except httpx.TransportError:
            if attempt == 7:
                raise
        else:
            if result.status_code not in {429, 502, 503, 504} or attempt == 7:
                result.raise_for_status()
                ack = result.json()
                if not ack.get("persisted") or ack["sha256"] != digest:
                    raise RuntimeError("分块确认无效，停止传输")
                return
            hint = result.headers.get("retry-after", "")
            if hint.isdecimal():
                delay = max(delay, int(hint))
        time.sleep(delay)


def preflight(api):
    caps = api.get("capabilities").raise_for_status().json()
    if not caps.get("persistent_chunk_ack") or not caps.get("accepting_uploads"):
        raise RuntimeError("请检查服务版本或稍后重试")


def relay(api, source, args):
    source.raise_for_status()
    if source.status_code != 200 or "content-length" not in source.headers:
        raise ValueError("源站必须返回完整文件及 Content-Length")
    if source.headers.get("content-encoding", "identity") != "identity":
        raise ValueError("源站返回了压缩编码")
    task = dict(
        upload_mode="stream",
        client_task_id=args.task,
        filename=args.filename,
        size_bytes=int(source.headers["content-length"]),
        source_id=args.source_id,
        relative_path=args.directory,
    )
    session = api.post(str(api.base_url).rstrip("/"), json=task).raise_for_status().json()
    uid = session["id"]
    if session["status"] != "receiving":
        print(uid, session["status"])
        return
    digest = hashlib.sha256()
    # Replaying from byte zero verifies the prefix even when Range isn't supported.
    for index, block in enumerate(source.iter_raw(chunk_size=session["chunk_size"])):
        digest.update(block)
        send_chunk(api, f"{uid}/chunks/{index}", block)
    result = api.post(f"{uid}/complete", json={"sha256": digest.hexdigest()})
    print(uid, result.raise_for_status().json())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url")
    parser.add_argument("source_id")
    parser.add_argument("filename")
    parser.add_argument("--directory", default="")
    parser.add_argument("--task", default=uuid.uuid4().hex)
    args = parser.parse_args()
    print("client_task_id", args.task, flush=True)
    base = os.environ["IMAGEFIND_URL"].rstrip("/") + "/api/v1/uploads"
    headers = {"Authorization": "Bearer " + os.environ["IMAGEFIND_TOKEN"]}
    with httpx.Client(base_url=base, headers=headers, timeout=90) as api:
        preflight(api)
        # Keep ImageFind credentials out of source requests and redirects.
        with httpx.stream(
            "GET", args.url, headers={"Accept-Encoding": "identity"}, follow_redirects=True, timeout=60
        ) as source:
            relay(api, source, args)


if __name__ == "__main__":
    main()
