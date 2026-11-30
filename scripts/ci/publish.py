"""Publish checked CI artifacts without executing anything from downloaded archives."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import tomllib
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[2]
PRODUCTS = {
    "android-mobile": ("ImageFind", "Android", "arm64-v8a", ".apk"),
    "android-transfer-app": ("ImageFindTransfer", "Android", "arm64-v8a", ".apk"),
    "fnos-x86_64": ("ImageFind", "fnOS", "x86_64", ".fpk"),
    "docker-main-amd64": ("ImageFind", "Linux", "amd64", ".tar.gz"),
    "docker-transfer-amd64": ("ImageFindTransfer", "Linux", "amd64", ".tar.gz"),
    "docker-transfer-arm64": ("ImageFindTransfer", "Linux", "arm64", ".tar.gz"),
}


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def safe_path(name: str) -> PurePosixPath:
    path = PurePosixPath(name)
    if not name or path.is_absolute() or ".." in path.parts or "\\" in name or ":" in name:
        raise ValueError(f"Unsafe artifact path: {name!r}")
    return path


def extract(archive: Path, destination: Path) -> None:
    with zipfile.ZipFile(archive) as zipped:
        seen = set()
        for entry in zipped.infolist():
            path = safe_path(entry.filename)
            if path in seen or stat.S_ISLNK(entry.external_attr >> 16):
                raise ValueError("Duplicate path or symlink in artifact")
            seen.add(path)
        zipped.extractall(destination)


def verify(directory: Path, run: dict, repository: str, attempt: str) -> dict:
    expected = {}
    for line in (directory / "SHA256SUMS.txt").read_text(encoding="utf-8").splitlines():
        checksum, name = line.split("  ", 1)
        safe_path(name)
        if not re.fullmatch(r"[a-f0-9]{64}", checksum) or name in expected:
            raise ValueError("Invalid checksum manifest")
        expected[name] = checksum
    actual = {p.relative_to(directory).as_posix() for p in directory.rglob("*")
              if p.is_file() and p != directory / "SHA256SUMS.txt"}
    if not actual or actual != set(expected):
        raise ValueError("Checksum manifest does not cover exactly the artifact files")
    for name, checksum in expected.items():
        if digest(directory / name) != checksum:
            raise ValueError(f"Checksum mismatch: {name}")
    metadata = json.loads((directory / "BUILD.json").read_text(encoding="utf-8"))
    identity = (metadata.get("commit"), metadata.get("repository"),
                str(metadata.get("run_id")), str(metadata.get("run_attempt")))
    if identity != (run["head_sha"], repository, str(run["id"]), attempt):
        raise ValueError("Build identity does not match the source workflow run")
    return metadata


def layout(product: str, directory: Path) -> tuple[str, str, str]:
    software, platform, architecture, suffix = PRODUCTS[product]
    if not any(p.name.endswith(suffix) for p in directory.iterdir()):
        raise ValueError(f"Missing {suffix} package for {product}")
    if platform == "Android":
        reports = list(directory.glob("*.verification.json"))
        if len(reports) != 1:
            raise ValueError("Expected one verified APK report")
        report = json.loads(reports[0].read_text(encoding="utf-8"))
        abis = report.get("abis", report.get("expected_abis", []))
        if isinstance(abis, dict):
            abis = list(abis)
        if not abis:
            raise ValueError("APK verification report has no architecture")
        architecture = abis[0] if len(abis) == 1 else "universal"
        if architecture not in {"arm64-v8a", "armeabi-v7a", "x86_64", "universal"}:
            raise ValueError("Unsupported APK architecture")
    return software, platform, architecture


def release_files(source: Path, destination: Path, prefix: str) -> list[Path]:
    """Re-name flat release assets and regenerate checksums for the public names."""
    destination.mkdir()
    paths = []
    for path in sorted(source.iterdir()):
        if not path.is_file():
            raise ValueError("Release artifacts must have a flat layout")
        if path.name == "SHA256SUMS.txt" or path.suffix == ".sha256":
            continue
        target = destination / (prefix + path.name)
        try:
            os.link(path, target)
        except OSError:
            shutil.copyfile(path, target)
        paths.append(target)
    manifest = destination / (prefix + "SHA256SUMS.txt")
    manifest.write_text("".join(f"{digest(p)}  {p.name}\n" for p in paths), encoding="utf-8")
    return [*paths, manifest]


def cloud_files(source: Path, destination: Path, limit=128 * 1024**2, part_size=64 * 1024**2):
    """Keep downloads below legacy OpenList connection limits; retain the full Release image."""
    if not 0 < part_size <= limit:
        raise ValueError("Invalid cloud image volume size")
    images = [p for p in source.iterdir() if p.name.endswith(".tar.gz") and p.stat().st_size > limit]
    if not images:
        return source, []
    if len(images) != 1:
        raise ValueError("Expected one Docker image per architecture artifact")
    image = images[0]
    destination.mkdir()
    for path in source.iterdir():
        if path == image or path.name == image.name + ".sha256":
            continue
        name = "SOURCE-SHA256SUMS.txt" if path.name == "SHA256SUMS.txt" else path.name
        shutil.copyfile(path, destination / name)
    parts = []
    with image.open("rb") as stream:
        while payload := stream.read(part_size):
            part = destination / f"{image.name}.part{len(parts) + 1:03d}"
            part.write_bytes(payload)
            parts.append(part)
    (destination / "IMAGE-PARTS.json").write_text(json.dumps({
        "original_file": image.name, "original_size": image.stat().st_size,
        "original_sha256": digest(image),
        "parts": [{"file": part.name, "size": part.stat().st_size, "sha256": digest(part)} for part in parts],
    }, indent=2) + "\n", encoding="utf-8")
    names = " ".join(shlex.quote(part.name) for part in parts)
    (destination / "load-image.sh").write_text(
        '#!/usr/bin/env bash\nset -euo pipefail\ncd -- "$(dirname -- "$0")"\n'
        'sha256sum --check --strict SHA256SUMS.txt\n'
        f"cat -- {names} | docker load\n", encoding="utf-8", newline="\n")
    (destination / "IMPORT-IMAGE.txt").write_text(
        "Docker 镜像分卷包\n\n下载本目录的全部文件，然后运行：\n\nbash load-image.sh\n\n"
        "脚本校验所有文件并流式导入 Docker。IMAGE-PARTS.json 记录完整镜像及每卷的 SHA-256。\n"
        "GitHub Releases 同时提供原始 .tar.gz 整包，可直接使用 docker load -i 整包文件名。\n",
        encoding="utf-8")
    (destination / "SHA256SUMS.txt").write_text("".join(
        f"{digest(p)}  {p.name}\n" for p in sorted(destination.iterdir()) if p.name != "SHA256SUMS.txt"
    ), encoding="utf-8")
    return destination, parts


def release_part_files(parts: list[Path], destination: Path, prefix: str) -> list[Path]:
    destination.mkdir()
    files = []
    for part in parts:
        target = destination / (prefix + part.name)
        try:
            os.link(part, target)
        except OSError:
            shutil.copyfile(part, target)
        files.append(target)
    manifest = destination / (prefix + "PARTS-SHA256SUMS.txt")
    manifest.write_text("".join(f"{digest(p)}  {p.name}\n" for p in files), encoding="utf-8")
    return [*files, manifest]


def upload_cloud_files(source: Path, remote: str, public_assets: str, prefix: str, workers=3) -> list[str]:
    def package(path):
        return path.suffix in {".apk", ".fpk", ".gz", ".aab"} or re.search(r"\.part\d+$", path.name)

    def upload(path):
        try:
            if package(path):
                subprocess.run([sys.executable, str(ROOT / "scripts/ci/mirror-openlist.py"),
                                "--url", public_assets + urllib.parse.quote(prefix + path.name, safe=""),
                                "--file", str(path), "--directory", remote], check=True, timeout=7800)
            else:
                subprocess.run(["bash", str(ROOT / "scripts/upload-openlist-artifact.sh"), str(path), remote],
                               check=True, timeout=11500)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            return remote + "/" + path.name
        return None

    paths = sorted(source.iterdir(), key=lambda p: (not package(p), p.name))
    parts = [path for path in paths if re.search(r"\.part\d+$", path.name)]
    failures = []
    if len(parts) > 1:
        # Establish the destination once before parallel workers check its parents.
        provenance = source / "BUILD.json"
        error = upload(provenance)
        if error:
            return [error]
        with ThreadPoolExecutor(max_workers=workers) as pool:
            failures.extend(error for error in pool.map(upload, parts) if error)
        paths = [path for path in paths if path not in parts and path != provenance]
    for path in paths:
        error = upload(path)
        if error:
            failures.append(error)
    return failures


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class GitHub:
    def __init__(self, repository: str):
        self.repository = repository
        self.base = "https://api.github.com/repos/" + repository
        self.headers = {"Authorization": "Bearer " + os.environ["GH_TOKEN"],
                        "Accept": "application/vnd.github+json",
                        "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "ImageFind-publisher"}

    def api(self, path: str, body=None):
        request = urllib.request.Request(self.base + path,
            data=json.dumps(body).encode() if body is not None else None,
            headers={**self.headers, "Content-Type": "application/json"})
        with urllib.request.urlopen(request, timeout=120) as response:
            return json.load(response)

    def download(self, artifact: dict, destination: Path) -> None:
        request = urllib.request.Request(self.base + f"/actions/artifacts/{artifact['id']}/zip",
                                         headers=self.headers)
        try:
            response = urllib.request.build_opener(NoRedirect).open(request, timeout=120)
        except urllib.error.HTTPError as error:
            if error.code != 302:
                raise
            location = error.headers["Location"]
            if urllib.parse.urlsplit(location).scheme != "https":
                raise ValueError("Artifact redirect must use HTTPS") from None
            # Signed storage URLs must never receive the repository credential.
            response = urllib.request.urlopen(location, timeout=120)
        with response, destination.open("wb") as output:
            shutil.copyfileobj(response, output, 1024 * 1024)
        expected = artifact.get("digest")
        if expected and expected != "sha256:" + digest(destination):
            raise ValueError("Downloaded artifact ZIP digest mismatch")

    def release(self, tag: str, version: str, run: dict):
        reference_path = "/git/ref/tags/" + urllib.parse.quote(tag, safe="")
        try:
            reference = self.api(reference_path)
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise
            reference = self.api("/git/refs", {"ref": "refs/tags/" + tag, "sha": run["head_sha"]})
        if reference["object"]["type"] != "commit" or reference["object"]["sha"] != run["head_sha"]:
            raise ValueError("Release tag targets a different source commit")
        try:
            release = self.api("/releases/tags/" + urllib.parse.quote(tag, safe=""))
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise
            release = self.api("/releases", {
                "tag_name": tag, "name": version,
                "body": f"Verified build artifacts from {run['html_url']}\n\nCommit: `{run['head_sha']}`",
                "prerelease": True, "make_latest": "false"})
        return release

    def upload(self, release: dict, files: list[Path]) -> None:
        existing = {}
        page = 1
        while True:
            assets = self.api(f"/releases/{release['id']}/assets?per_page=100&page={page}")
            existing.update({a["name"]: a for a in assets})
            if len(assets) < 100:
                break
            page += 1
        for path in files:
            asset = existing.get(path.name)
            if asset:
                if asset.get("digest") != "sha256:" + digest(path) or asset["size"] != path.stat().st_size:
                    raise ValueError(f"Existing Release asset has different content: {path.name}")
                print(f"Release asset already verified: {path.name}", flush=True)
                continue
            subprocess.run(["gh", "release", "upload", release["tag_name"], str(path),
                            "--repo", self.repository], check=True, timeout=3600)


def validate_run(run: dict, repository: str, current_run: bool, products: list[str] | None) -> None:
    if run["head_repository"]["full_name"] != repository or run["event"] not in {"push", "workflow_dispatch"}:
        raise ValueError("Only trusted repository builds can be published")
    if current_run:
        if (str(run["id"]) != os.environ.get("GITHUB_RUN_ID") or
                run["head_sha"] != os.environ.get("GITHUB_SHA")):
            raise ValueError("Inline publication must use the current workflow run and source commit")
        if not products:
            raise ValueError("Inline publication requires explicit product filters")
        if run["status"] not in {"in_progress", "completed"}:
            raise ValueError("Current workflow run has not started")
    elif run["status"] != "completed":
        raise ValueError("Source build is still running")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run-id", type=int, required=True)
    parser.add_argument("--current-run", action="store_true",
                        help="Publish selected artifacts after their build jobs finish in this run")
    parser.add_argument("--skip-openlist", action="store_true",
                        help="Publish GitHub Releases without mirroring to OpenList")
    parser.add_argument("--products", nargs="+", choices=sorted(PRODUCTS))
    args = parser.parse_args()
    repository = os.environ["GITHUB_REPOSITORY"]
    github = GitHub(repository)
    run = github.api(f"/actions/runs/{args.run_id}")
    validate_run(run, repository, args.current_run, args.products)
    selected = set(args.products or PRODUCTS)
    artifacts, page = [], 1
    while True:
        data = github.api(f"/actions/runs/{args.run_id}/artifacts?per_page=100&page={page}")
        artifacts.extend(data["artifacts"])
        if len(data["artifacts"]) < 100:
            break
        page += 1
    summary, mirrors = [], []
    temporary = tempfile.TemporaryDirectory(prefix="imagefind-publish-")
    for artifact in artifacts:
        match = re.fullmatch(r"(.+)-" + str(args.run_id) + r"-(\d+)", artifact["name"])
        if not match or match[1] not in selected or artifact["expired"]:
            continue
        product, attempt = match.groups()
        print(f"Publishing {artifact['name']}", flush=True)
        work = Path(temporary.name) / str(artifact["id"])
        work.mkdir()
        archive, source = work / "artifact.zip", work / "source"
        github.download(artifact, archive)
        extract(archive, source)
        archive.unlink()
        metadata = verify(source, run, repository, attempt)
        software, platform, architecture = layout(product, source)
        project_version = metadata.get("project_version")
        if not project_version:
            content = github.api("/contents/pyproject.toml?ref=" + run["head_sha"])
            project_version = tomllib.loads(base64.b64decode(content["content"]).decode())["project"]["version"]
        if not re.fullmatch(r"[A-Za-z0-9._+-]+", project_version):
            raise ValueError("Invalid project version")
        version = f"{project_version}-build{args.run_id}-r{attempt}"
        release = github.release(f"build-{args.run_id}-r{attempt}", version, run)
        files = release_files(source, work / "release", f"{software}-{platform}-{architecture}-")
        github.upload(release, files)
        mirror_source, parts = cloud_files(source, work / "cloud")
        if parts:
            github.upload(release, release_part_files(parts, work / "part-assets",
                                                      f"{software}-{platform}-{architecture}-"))
        if args.skip_openlist:
            summary.append(f"- [{software} {platform}/{architecture}]({release['html_url']})\n")
            continue
        remote = "/".join([os.environ.get("OPENLIST_ROOT", "/yidongpan/构建产物").rstrip("/"),
                           repository.split("/")[1], software, version, platform, architecture])
        public_assets = f"https://github.com/{repository}/releases/download/{release['tag_name']}/"
        mirrors.append((mirror_source, remote, public_assets, f"{software}-{platform}-{architecture}-"))
        summary.append(f"- [{software} {platform}/{architecture}]({release['html_url']}) → `{remote}`\n")
    # Make every Release asset available before starting the slower cloud mirror.
    failures = []
    for source, remote, public_assets, prefix in mirrors:
        failures.extend(upload_cloud_files(source, remote, public_assets, prefix))
    temporary.cleanup()
    if failures:
        raise RuntimeError("OpenList mirror failed for: " + ", ".join(failures))
    text = "### Published artifacts\n\n" + ("".join(summary) or "No eligible artifacts in this run.\n")
    print(text)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as output:
            output.write(text)


if __name__ == "__main__":
    main()
