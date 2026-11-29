"""Ask OpenList to fetch a public Release asset, then verify and publish its name."""
from __future__ import annotations

import argparse
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path, PurePosixPath


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class OpenList:
    def __init__(self):
        self.base = os.environ.get("OPENLIST_BASE_URL", "https://openlist.nxsir.cn").rstrip("/")
        self.token = ""
        data = self.api("/api/auth/login", {"username": os.environ["OPENLIST_USERNAME"],
                                             "password": os.environ["OPENLIST_PASSWORD"]})
        self.token = data["token"]

    def api(self, endpoint: str, body: dict, missing_ok=False, method="POST"):
        headers = {"Authorization": self.token}
        data = None
        if method == "POST":
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(self.base + endpoint, data=data, headers=headers, method=method)
        for attempt in range(4):
            try:
                with urllib.request.urlopen(request, timeout=90) as response:
                    envelope = json.load(response)
                if envelope.get("code") == 200:
                    return envelope.get("data")
                if missing_ok:
                    return None
                raise RuntimeError(f"OpenList {endpoint.split('?')[0]} returned code {envelope.get('code')}")
            except (OSError, urllib.error.URLError):
                if attempt == 3:
                    raise RuntimeError(f"OpenList connection failed: {endpoint.split('?')[0]}") from None
                time.sleep(2 ** attempt)

    def size(self, path: str):
        data = self.api("/api/fs/get", {"path": path, "password": ""}, missing_ok=True)
        return data.get("size") if data else None

    @staticmethod
    def asset_url(canonical: str) -> str:
        # Public downloads need no GitHub credential. Resolve the unreliable
        # github.com hop on the runner, then hand only this file's CDN URL to OpenList.
        request = urllib.request.Request(canonical, headers={"Range": "bytes=0-0", "User-Agent": "ImageFind-publisher"})
        for attempt in range(4):
            try:
                try:
                    with urllib.request.build_opener(NoRedirect).open(request, timeout=30):
                        return canonical
                except urllib.error.HTTPError as error:
                    if error.code not in {302, 303, 307, 308}:
                        raise
                    location = error.headers["Location"]
                    url = urllib.parse.urlsplit(location)
                    if (url.scheme != "https" or url.hostname not in {
                            "release-assets.githubusercontent.com", "objects.githubusercontent.com"}
                            or url.username or url.password or url.port not in {None, 443}):
                        raise ValueError("GitHub asset redirect must target its HTTPS file CDN") from None
                    return location
            except (OSError, urllib.error.URLError):
                if attempt == 3:
                    raise RuntimeError("Could not resolve the public GitHub Release asset") from None
                time.sleep(2 ** attempt)
        raise RuntimeError("Could not resolve the public GitHub Release asset")

    def ensure_directory(self, directory: str):
        path = PurePosixPath(directory)
        if not path.is_absolute() or ".." in path.parts:
            raise ValueError("Invalid OpenList target directory")
        current = ""
        for part in path.parts[1:]:
            current += "/" + part
            data = self.api("/api/fs/list", {"path": current, "password": "", "page": 1,
                                             "per_page": 1, "refresh": False}, missing_ok=True)
            if data is None:
                self.api("/api/fs/mkdir", {"path": current})

    def mirror(self, file: Path, directory: str, source_url: str, timeout=7200):
        url = urllib.parse.urlsplit(source_url)
        repository = os.environ["GITHUB_REPOSITORY"]
        if (url.scheme != "https" or url.netloc != "github.com" or
                not url.path.startswith("/" + repository + "/releases/download/") or url.query or url.fragment):
            raise ValueError("Mirror source must be this repository's public Release asset")
        downloaded_name = urllib.parse.unquote(url.path.rsplit("/", 1)[1])
        if Path(downloaded_name).name != downloaded_name or "\\" in downloaded_name:
            raise ValueError("Invalid Release asset filename")
        final = directory.rstrip("/") + "/" + file.name
        downloaded = directory.rstrip("/") + "/" + downloaded_name
        expected_size = file.stat().st_size
        self.ensure_directory(directory)
        existing_size = self.size(final)
        if existing_size == expected_size:
            print(f"OpenList package already verified: {final} ({expected_size} bytes)", flush=True)
            return
        if existing_size is not None:
            raise ValueError("Existing OpenList package has a different size; refusing to overwrite")
        task_ids = []
        if self.size(downloaded) != expected_size:
            tasks = self.api("/api/task/offline_download/undone", {}, method="GET") or []
            expected_name = f"download {source_url} to ({directory.rstrip('/') or '/'})"
            task_ids = [task["id"] for task in tasks if task.get("name") == expected_name
                        and task.get("state") in {0, 1, 5, 8, 9}]
            download_url = source_url
            if not task_ids:
                download_url = self.asset_url(source_url)
                asset = urllib.parse.urlsplit(download_url)
                suffix = f" to ({directory.rstrip('/') or '/'})"
                for task in tasks:
                    name = task.get("name", "")
                    if (task.get("state") not in {0, 1, 5, 8, 9} or not name.startswith("download ")
                            or not name.endswith(suffix)):
                        continue
                    candidate = urllib.parse.urlsplit(name[len("download "):-len(suffix)])
                    if (candidate.scheme, candidate.netloc, candidate.path) == (asset.scheme, asset.netloc, asset.path):
                        task_ids.append(task["id"])
            if task_ids:
                print(f"Reusing active OpenList download: {file.name}", flush=True)
            else:
                data = self.api("/api/fs/add_offline_download", {"path": directory, "urls": [download_url],
                    "tool": "SimpleHttp", "delete_policy": "delete_on_upload_succeed"})
                task_ids = [task["id"] for task in (data or {}).get("tasks", [])]
            print(f"OpenList server is fetching {file.name} ({expected_size} bytes)", flush=True)
        deadline = time.monotonic() + timeout
        download_ready = False
        while self.size(downloaded) != expected_size:
            if time.monotonic() >= deadline:
                raise TimeoutError(f"OpenList server fetch timed out: {file.name}")
            for task_id in task_ids:
                if download_ready:
                    break
                endpoint = "/api/task/offline_download/info?tid=" + urllib.parse.quote(task_id, safe="")
                info = self.api(endpoint, {}, missing_ok=True)
                if info:
                    if info.get("state") == 2:
                        print(f"OpenList download completed: {file.name}; waiting for the stored file", flush=True)
                        download_ready = True
                    else:
                        print(f"OpenList fetch {file.name}: {info.get('progress', 0):.1f}%", flush=True)
                    # Tache states 5/8/9 retain errors while retrying. Only canceled
                    # (4) and finally failed (7) are terminal failures; error text
                    # may contain signed download URLs and must not be printed.
                    if info.get("state") in {4, 7}:
                        raise RuntimeError(f"OpenList server download failed: {file.name}")
            time.sleep(15)
        if downloaded != final:
            self.api("/api/fs/rename", {"path": downloaded, "name": file.name})
        if self.size(final) != expected_size:
            raise ValueError(f"OpenList final size mismatch: {file.name}")
        print(f"OpenList package verified: {final} ({expected_size} bytes)", flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", required=True)
    parser.add_argument("--file", required=True, type=Path)
    parser.add_argument("--directory", required=True)
    args = parser.parse_args()
    OpenList().mirror(args.file, args.directory, args.url)


if __name__ == "__main__":
    main()
