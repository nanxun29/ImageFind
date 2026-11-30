from __future__ import annotations

import hashlib
import importlib.util
import io
import json
import threading
import zipfile
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]


def module(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / "ci" / f"{name}.py")
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


def test_checksum_manifest_includes_nested_payload_and_source_identity(tmp_path, monkeypatch):
    payload = tmp_path / "nested" / "package.tar.gz"
    payload.parent.mkdir()
    payload.write_bytes(b"release content")
    monkeypatch.setenv("GITHUB_SHA", "a" * 40)
    monkeypatch.setenv("GITHUB_RUN_ID", "123")
    monkeypatch.setattr("sys.argv", ["checksums.py", str(tmp_path)])
    checksums = module("checksums")
    checksums.main()
    first = (tmp_path / "SHA256SUMS.txt").read_text()
    assert f"{hashlib.sha256(payload.read_bytes()).hexdigest()}  nested/package.tar.gz\n" in first
    assert json.loads((tmp_path / "BUILD.json").read_text())["commit"] == "a" * 40
    assert "  SHA256SUMS.txt" not in first
    checksums.main()
    assert (tmp_path / "SHA256SUMS.txt").read_text() == first


def test_failed_tool_verification_preserves_previous_file_and_removes_partial(tmp_path, monkeypatch):
    tools = module("prepare-fnos-tools")
    monkeypatch.setattr(tools.urllib.request, "urlopen", lambda *_args, **_kwargs: io.BytesIO(b"wrong"))
    destination = tmp_path / "fnpack"
    destination.write_bytes(b"previous verified tool")
    with pytest.raises(ValueError, match="Checksum mismatch"):
        tools.download("https://example.com/fnpack", "0" * 64, destination)
    assert destination.read_bytes() == b"previous verified tool"
    assert not destination.with_suffix(".part").exists()


def test_verified_tool_download_is_committed_atomically(tmp_path, monkeypatch):
    tools = module("prepare-fnos-tools")
    payload = b"verified tool"
    monkeypatch.setattr(tools.urllib.request, "urlopen", lambda *_args, **_kwargs: io.BytesIO(payload))
    destination = tmp_path / "nested" / "fnpack"
    tools.download("https://example.com/fnpack", hashlib.sha256(payload).hexdigest(), destination)
    assert destination.read_bytes() == payload
    assert not destination.with_suffix(".part").exists()


def test_tool_download_recovers_from_transient_handshake_failure(tmp_path, monkeypatch):
    tools = module("prepare-fnos-tools")
    payload = b"verified tool"
    calls = []

    def open_url(*_args, **_kwargs):
        calls.append(1)
        if len(calls) == 1:
            raise tools.urllib.error.URLError(TimeoutError("TLS handshake"))
        return io.BytesIO(payload)

    monkeypatch.setattr(tools.urllib.request, "urlopen", open_url)
    monkeypatch.setattr(tools.time, "sleep", lambda _seconds: None)
    destination = tmp_path / "fnpack"
    tools.download("https://example.com/fnpack", hashlib.sha256(payload).hexdigest(), destination)
    assert len(calls) == 2
    assert destination.read_bytes() == payload


def test_verified_cached_tool_does_not_require_network(tmp_path, monkeypatch):
    tools = module("prepare-fnos-tools")
    payload = b"verified tool"
    destination = tmp_path / "fnpack"
    destination.write_bytes(payload)

    def unexpected_download(*_args, **_kwargs):
        raise AssertionError("The verified local tool should be reused")

    monkeypatch.setattr(tools.urllib.request, "urlopen", unexpected_download)
    tools.download("https://example.com/fnpack", hashlib.sha256(payload).hexdigest(), destination)


@pytest.mark.parametrize("name", ["../escape.apk", "/escape.apk", "C:/escape.apk", "dir\\escape.apk"])
def test_publisher_rejects_archive_path_escape(tmp_path, name):
    publisher = module("publish")
    with pytest.raises(ValueError, match="Unsafe artifact path"):
        publisher.safe_path(name)
    if "\\" in name:
        return  # zipfile normalizes Windows separators when writing a ZIP on Windows.
    archive = tmp_path / "artifact.zip"
    with zipfile.ZipFile(archive, "w") as output:
        output.writestr(name, b"payload")
    with pytest.raises(ValueError, match="Unsafe artifact path"):
        publisher.extract(archive, tmp_path / "extracted")
    assert not (tmp_path / "escape.apk").exists()


def test_publisher_rejects_tampered_and_wrong_run_artifacts(tmp_path, monkeypatch):
    publisher = module("publish")
    payload = tmp_path / "package.apk"
    payload.write_bytes(b"verified package")
    for key, value in {"GITHUB_SHA": "a" * 40, "GITHUB_RUN_ID": "123",
                       "GITHUB_RUN_ATTEMPT": "1", "GITHUB_REPOSITORY": "owner/repo"}.items():
        monkeypatch.setenv(key, value)
    monkeypatch.setattr("sys.argv", ["checksums.py", str(tmp_path)])
    module("checksums").main()
    run = {"head_sha": "a" * 40, "id": 123}
    publisher.verify(tmp_path, run, "owner/repo", "1")
    with pytest.raises(ValueError, match="Build identity"):
        publisher.verify(tmp_path, run, "owner/repo", "2")
    payload.write_bytes(b"tampered package")
    with pytest.raises(ValueError, match="Checksum mismatch"):
        publisher.verify(tmp_path, run, "owner/repo", "1")


def test_release_checksum_uses_public_asset_names(tmp_path):
    publisher = module("publish")
    source = tmp_path / "source"
    source.mkdir()
    (source / "package.apk").write_bytes(b"package")
    (source / "package.apk.sha256").write_text("old filename checksum")
    (source / "SHA256SUMS.txt").write_text("original names")
    files = publisher.release_files(source, tmp_path / "release", "ImageFind-Android-arm64-v8a-")
    manifest = files[-1].read_text()
    assert f"{hashlib.sha256(b'package').hexdigest()}  ImageFind-Android-arm64-v8a-package.apk\n" == manifest
    assert (source / "SHA256SUMS.txt").read_text() == "original names"


def test_android_layout_uses_verified_architecture(tmp_path):
    publisher = module("publish")
    (tmp_path / "app.apk").write_bytes(b"apk")
    report = tmp_path / "app.verification.json"
    report.write_text(json.dumps({"abis": ["arm64-v8a"]}))
    assert publisher.layout("android-transfer-app", tmp_path) == ("ImageFindTransfer", "Android", "arm64-v8a")
    report.write_text(json.dumps({"abis": ["arm64-v8a", "x86_64", "armeabi-v7a"]}))
    assert publisher.layout("android-mobile", tmp_path) == ("ImageFind", "Android", "universal")


def test_release_uses_verified_existing_tag_without_retargeting(monkeypatch):
    publisher = module("publish")
    monkeypatch.setenv("GH_TOKEN", "test-token")
    github = publisher.GitHub("owner/repo")
    calls = []

    def api(path, body=None):
        calls.append((path, body))
        if path.startswith("/git/ref/"):
            return {"object": {"type": "commit", "sha": "a" * 40}}
        if path.startswith("/releases/tags/"):
            raise publisher.urllib.error.HTTPError(path, 404, "Not found", {}, None)
        return {"tag_name": body["tag_name"]}

    monkeypatch.setattr(github, "api", api)
    github.release("build-123-r1", "1.0-build123-r1", {"head_sha": "a" * 40, "html_url": "https://github.com/owner/repo/actions/runs/123"})
    body = calls[-1][1]
    assert body["tag_name"] == "build-123-r1"
    assert "target_commitish" not in body
    with pytest.raises(ValueError, match="different source commit"):
        github.release("build-123-r1", "1.0", {"head_sha": "b" * 40})


@pytest.mark.parametrize("inline,selected", [
    (False, ("android-mobile", "android-transfer-app")),
    (True, ("android-mobile", "android-transfer-app")),
    (True, ("android-mobile",)),
])
@pytest.mark.parametrize("skip_openlist", [False, True])
def test_all_releases_precede_cloud_mirrors_and_one_mirror_failure_does_not_block_others(
        tmp_path, monkeypatch, inline, selected, skip_openlist):
    publisher = module("publish")
    repository = "owner/ImageFind"
    run = {"id": 123, "head_sha": "a" * 40, "event": "push", "status": "in_progress" if inline else "completed",
           "head_repository": {"full_name": repository}, "html_url": "https://github.com/owner/ImageFind/actions/runs/123"}
    events, downloads, mirror_failed = [], [], []
    expected_directories = {
        f"/yidongpan/构建产物/ImageFind/{software}/1.0-build123-r1/Android/arm64-v8a"
        for software in ({"android-mobile": "ImageFind", "android-transfer-app": "ImageFindTransfer"}[key]
                         for key in selected)
    }
    artifacts = [{"id": index, "name": f"{product}-123-1", "expired": False}
                 for index, product in enumerate(("android-mobile", "android-transfer-app"))]

    class FakeGitHub:
        def __init__(self, repo):
            assert repo == repository

        def api(self, path):
            return {"artifacts": artifacts} if "/artifacts?" in path else run

        def download(self, artifact, destination):
            downloads.append(artifact["name"].rsplit("-123-1", 1)[0])
            files = {"app.apk": b"package", "app.verification.json": b'{"abis":["arm64-v8a"]}',
                     "BUILD.json": json.dumps({"commit": run["head_sha"], "repository": repository,
                                               "run_id": "123", "run_attempt": "1", "project_version": "1.0"}).encode()}
            files["SHA256SUMS.txt"] = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n"
                                               for name, data in files.items()).encode()
            with zipfile.ZipFile(destination, "w") as output:
                for name, data in files.items():
                    output.writestr(name, data)

        def release(self, *args):
            return {"html_url": "https://github.com/owner/ImageFind/releases/tag/build-123-r1",
                    "tag_name": "build-123-r1"}

        def upload(self, release, files):
            events.append("release")

    def mirror(command, **kwargs):
        assert not skip_openlist
        assert events[:len(selected)] == ["release"] * len(selected)
        remote = command[-1]
        assert remote in expected_directories
        events.append(remote)
        if not mirror_failed:
            mirror_failed.append(True)
            raise publisher.subprocess.CalledProcessError(1, command)

    monkeypatch.setenv("GITHUB_REPOSITORY", repository)
    monkeypatch.setenv("GITHUB_RUN_ID", "123")
    monkeypatch.setenv("GITHUB_SHA", "a" * 40)
    monkeypatch.setattr(publisher, "GitHub", FakeGitHub)
    monkeypatch.setattr(publisher.subprocess, "run", mirror)
    arguments = ["publish.py", "--run-id", "123"]
    if inline:
        arguments.extend(["--current-run", "--products", *selected])
    if skip_openlist:
        arguments.append("--skip-openlist")
    monkeypatch.setattr("sys.argv", arguments)
    if skip_openlist:
        publisher.main()
        assert events == ["release"] * len(selected)
    else:
        with pytest.raises(RuntimeError, match="OpenList mirror failed"):
            publisher.main()
        assert expected_directories.issubset(set(events[len(selected):]))
    assert set(downloads) == set(selected)


@pytest.mark.parametrize("run_id,commit,products", [
    ("999", "a" * 40, ["android-mobile"]),
    ("123", "b" * 40, ["android-mobile"]),
    ("123", "a" * 40, None),
])
def test_inline_publication_rejects_other_run_commit_or_missing_product_scope(monkeypatch, run_id, commit, products):
    publisher = module("publish")
    monkeypatch.setenv("GITHUB_RUN_ID", run_id)
    monkeypatch.setenv("GITHUB_SHA", commit)
    run = {"id": 123, "head_sha": "a" * 40, "event": "push", "status": "in_progress",
           "head_repository": {"full_name": "owner/ImageFind"}}
    with pytest.raises(ValueError, match="current workflow|explicit product"):
        publisher.validate_run(run, "owner/ImageFind", True, products)


def test_manual_backfill_requires_completed_source_build():
    publisher = module("publish")
    run = {"id": 123, "head_sha": "a" * 40, "event": "push", "status": "in_progress",
           "head_repository": {"full_name": "owner/ImageFind"}}
    with pytest.raises(ValueError, match="still running"):
        publisher.validate_run(run, "owner/ImageFind", False, None)


def test_cloud_mirror_renames_completed_server_fetch_and_verifies_final_size(tmp_path, monkeypatch):
    cloud = module("mirror-openlist")
    monkeypatch.setenv("GITHUB_REPOSITORY", "owner/ImageFind")
    file = tmp_path / "app.apk"
    file.write_bytes(b"verified APK")
    directory = "/yidongpan/构建产物/ImageFind/ImageFind/1.0/Android/arm64-v8a"
    final, staged = directory + "/app.apk", directory + "/ImageFind-Android-arm64-v8a-app.apk"
    sizes, calls = {staged: file.stat().st_size}, []
    client = cloud.OpenList.__new__(cloud.OpenList)
    monkeypatch.setattr(client, "ensure_directory", lambda path: calls.append(("directory", path)))
    monkeypatch.setattr(client, "size", lambda path: sizes.get(path))

    def api(endpoint, body):
        calls.append((endpoint, body))
        assert endpoint == "/api/fs/rename"
        sizes[final] = sizes.pop(body["path"])

    monkeypatch.setattr(client, "api", api)
    client.mirror(file, directory, "https://github.com/owner/ImageFind/releases/download/build-1-r1/ImageFind-Android-arm64-v8a-app.apk")
    assert sizes == {final: file.stat().st_size}
    assert calls[-1] == ("/api/fs/rename", {"path": staged, "name": "app.apk"})
    client.mirror(file, directory, "https://github.com/owner/ImageFind/releases/download/build-1-r1/ImageFind-Android-arm64-v8a-app.apk")
    assert sum(endpoint == "/api/fs/rename" for endpoint, _ in calls) == 1


def test_cloud_mirror_does_not_overwrite_conflict_or_fetch_other_repositories(tmp_path, monkeypatch):
    cloud = module("mirror-openlist")
    monkeypatch.setenv("GITHUB_REPOSITORY", "owner/ImageFind")
    file = tmp_path / "app.apk"
    file.write_bytes(b"APK")
    client = cloud.OpenList.__new__(cloud.OpenList)
    monkeypatch.setattr(client, "ensure_directory", lambda path: None)
    monkeypatch.setattr(client, "size", lambda path: 99)
    with pytest.raises(ValueError, match="refusing to overwrite"):
        client.mirror(file, "/target", "https://github.com/owner/ImageFind/releases/download/build-1-r1/app.apk")
    with pytest.raises(ValueError, match="this repository"):
        client.mirror(file, "/target", "https://github.com/other/repo/releases/download/v1/app.apk")


@pytest.mark.parametrize("task_states", [(2, 2), (5, 8)])
def test_cloud_mirror_waits_for_remote_file_not_just_download_task_success(tmp_path, monkeypatch, task_states):
    cloud = module("mirror-openlist")
    monkeypatch.setenv("GITHUB_REPOSITORY", "owner/ImageFind")
    file = tmp_path / "app.apk"
    file.write_bytes(b"APK")
    client = cloud.OpenList.__new__(cloud.OpenList)
    monkeypatch.setattr(client, "asset_url", lambda url: url)
    monkeypatch.setattr(client, "ensure_directory", lambda path: None)
    calls, sleeps, renamed = [], [], []
    checks = iter([None, None, None, None, 3])
    states = iter(task_states)

    def size(path):
        return 3 if renamed else next(checks)

    def api(endpoint, body, **kwargs):
        calls.append(endpoint)
        if endpoint.endswith("/undone"):
            return []
        if endpoint == "/api/fs/add_offline_download":
            assert body["delete_policy"] == "delete_on_upload_succeed"
            return {"tasks": [{"id": "our-task"}]}
        if endpoint.startswith("/api/task/"):
            state = next(states)
            return {"progress": 100, "state": state, "error": "temporary connection failure" if state != 2 else ""}
        renamed.append(body)

    monkeypatch.setattr(client, "size", size)
    monkeypatch.setattr(client, "api", api)
    monkeypatch.setattr(cloud.time, "sleep", sleeps.append)
    client.mirror(file, "/target", "https://github.com/owner/ImageFind/releases/download/build-1-r1/prefix-app.apk")
    assert sleeps == [15, 15]
    assert calls[-1] == "/api/fs/rename"


@pytest.mark.parametrize("state", [4, 7])
def test_cloud_mirror_stops_when_server_task_is_canceled_or_finally_failed(tmp_path, monkeypatch, state):
    cloud = module("mirror-openlist")
    monkeypatch.setenv("GITHUB_REPOSITORY", "owner/ImageFind")
    file = tmp_path / "app.apk"
    file.write_bytes(b"APK")
    client = cloud.OpenList.__new__(cloud.OpenList)
    monkeypatch.setattr(client, "asset_url", lambda url: url)
    monkeypatch.setattr(client, "ensure_directory", lambda path: None)
    monkeypatch.setattr(client, "size", lambda path: None)

    def api(endpoint, body, **kwargs):
        if endpoint.endswith("/undone"):
            return []
        if endpoint == "/api/fs/add_offline_download":
            return {"tasks": [{"id": "our-task"}]}
        return {"progress": 0, "state": state, "error": ""}

    monkeypatch.setattr(client, "api", api)
    with pytest.raises(RuntimeError, match="server download failed"):
        client.mirror(file, "/target", "https://github.com/owner/ImageFind/releases/download/build-1-r1/app.apk")


def test_large_cloud_image_volumes_reconstruct_the_verified_original(tmp_path):
    publisher = module("publish")
    source = tmp_path / "source"
    source.mkdir()
    image = source / "image.tar.gz"
    original = bytes(range(25))
    image.write_bytes(original)
    (source / "BUILD.json").write_text('{"commit":"original-build"}')
    (source / "SHA256SUMS.txt").write_text(f"{publisher.digest(image)}  image.tar.gz\n")
    cloud, parts = publisher.cloud_files(source, tmp_path / "cloud", limit=10, part_size=6)
    assert [part.stat().st_size for part in parts] == [6, 6, 6, 6, 1]
    assert b"".join(part.read_bytes() for part in parts) == original
    assert image.read_bytes() == original
    assert not (cloud / image.name).exists()
    assert (cloud / "BUILD.json").read_text() == (source / "BUILD.json").read_text()
    manifest = json.loads((cloud / "IMAGE-PARTS.json").read_text())
    assert manifest["original_sha256"] == hashlib.sha256(original).hexdigest()
    assert manifest["original_size"] == len(original)
    sums = dict((name, checksum) for checksum, name in
                (line.split("  ", 1) for line in (cloud / "SHA256SUMS.txt").read_text().splitlines()))
    assert set(sums) == {path.name for path in cloud.iterdir() if path.name != "SHA256SUMS.txt"}
    assert all(publisher.digest(cloud / name) == checksum for name, checksum in sums.items())


def test_small_cloud_packages_keep_the_original_single_file(tmp_path):
    publisher = module("publish")
    source = tmp_path / "source"
    source.mkdir()
    (source / "image.tar.gz").write_bytes(b"small")
    cloud, parts = publisher.cloud_files(source, tmp_path / "unused", limit=10, part_size=6)
    assert cloud == source
    assert parts == []
    assert not (tmp_path / "unused").exists()


def test_public_volume_checksums_use_release_asset_names(tmp_path):
    publisher = module("publish")
    part = tmp_path / "image.tar.gz.part001"
    part.write_bytes(b"part")
    assets = publisher.release_part_files([part], tmp_path / "release", "ImageFind-Linux-amd64-")
    assert assets[-1].read_text() == f"{publisher.digest(part)}  ImageFind-Linux-amd64-image.tar.gz.part001\n"


@pytest.mark.parametrize("limit,part_size", [(10, 0), (10, 11)])
def test_cloud_volume_size_must_be_positive_and_bounded(tmp_path, limit, part_size):
    publisher = module("publish")
    with pytest.raises(ValueError, match="volume size"):
        publisher.cloud_files(tmp_path, tmp_path / "unused", limit=limit, part_size=part_size)


def test_cloud_mirror_reuses_only_active_download_for_exact_source_and_destination(tmp_path, monkeypatch):
    cloud = module("mirror-openlist")
    monkeypatch.setenv("GITHUB_REPOSITORY", "owner/ImageFind")
    file = tmp_path / "app.apk"
    file.write_bytes(b"APK")
    url = "https://github.com/owner/ImageFind/releases/download/build-1-r1/prefix-app.apk"
    client = cloud.OpenList.__new__(cloud.OpenList)
    monkeypatch.setattr(client, "ensure_directory", lambda path: None)
    checks, renamed, calls = iter([None, None, None, 3]), [], []
    monkeypatch.setattr(client, "size", lambda path: 3 if renamed else next(checks))

    def api(endpoint, body, **kwargs):
        calls.append(endpoint)
        if endpoint.endswith("/undone"):
            assert kwargs["method"] == "GET"
            return [
                {"id": "other-directory", "name": f"download {url} to (/other)", "state": 1},
                {"id": "our-active-task", "name": f"download {url} to (/target)", "state": 8},
                {"id": "canceled-task", "name": f"download {url} to (/target)", "state": 4},
            ]
        if endpoint.endswith("tid=our-active-task"):
            return {"state": 2, "progress": 100}
        assert endpoint == "/api/fs/rename"
        renamed.append(body)

    monkeypatch.setattr(client, "api", api)
    monkeypatch.setattr(cloud.time, "sleep", lambda seconds: None)
    client.mirror(file, "/target", url)
    assert "/api/fs/add_offline_download" not in calls
    assert "/api/task/offline_download/info?tid=our-active-task" in calls


def test_cloud_volumes_transfer_in_parallel_after_destination_preparation(tmp_path, monkeypatch):
    publisher = module("publish")
    for name in ("BUILD.json", "SHA256SUMS.txt", "image.part001", "image.part002", "image.part003", "image.part004"):
        (tmp_path / name).write_bytes(b"payload")
    parts = {f"image.part{index:03d}" for index in range(1, 5)}
    lock, barrier = threading.Lock(), threading.Barrier(2)
    attempted, threads, events = set(), set(), []

    def run(command, **kwargs):
        path = Path(command[command.index("--file") + 1]) if "--file" in command else Path(command[2])
        if path.name in parts:
            with lock:
                assert events[0] == "BUILD.json"
                threads.add(threading.get_ident())
            barrier.wait(timeout=5)
            with lock:
                attempted.add(path.name)
            if path.name == "image.part003":
                raise publisher.subprocess.CalledProcessError(1, command)
        else:
            with lock:
                if path.name != "BUILD.json":
                    assert attempted == parts
                events.append(path.name)

    monkeypatch.setattr(publisher.subprocess, "run", run)
    failures = publisher.upload_cloud_files(
        tmp_path, "/target", "https://github.com/owner/repo/releases/download/build-1/", "prefix-", workers=2)
    assert len(threads) == 2
    assert failures == ["/target/image.part003"]
    assert events == ["BUILD.json", "SHA256SUMS.txt"]


def test_public_asset_redirect_uses_no_github_or_openlist_credentials(monkeypatch):
    cloud = module("mirror-openlist")
    monkeypatch.setenv("GH_TOKEN", "never-send-this")
    canonical = "https://github.com/owner/ImageFind/releases/download/build-1/file.part001"
    location = "https://release-assets.githubusercontent.com/repository/asset?signature=temporary"

    class Opener:
        def open(self, request, **kwargs):
            assert request.full_url == canonical
            assert not request.has_header("Authorization")
            raise cloud.urllib.error.HTTPError(canonical, 302, "Found", {"Location": location}, None)

    monkeypatch.setattr(cloud.urllib.request, "build_opener", lambda *args: Opener())
    assert cloud.OpenList.asset_url(canonical) == location


@pytest.mark.parametrize("location", ["https://other.example/file", "http://release-assets.githubusercontent.com/file",
                                       "https://user:pass@release-assets.githubusercontent.com/file"])
def test_public_asset_redirect_rejects_untrusted_destinations(monkeypatch, location):
    cloud = module("mirror-openlist")

    class Opener:
        def open(self, request, **kwargs):
            raise cloud.urllib.error.HTTPError(request.full_url, 302, "Found", {"Location": location}, None)

    monkeypatch.setattr(cloud.urllib.request, "build_opener", lambda *args: Opener())
    with pytest.raises(ValueError, match="HTTPS file CDN"):
        cloud.OpenList.asset_url("https://github.com/owner/ImageFind/releases/download/build-1/file")


def test_cloud_mirror_reuses_same_cdn_asset_after_its_signed_url_changes(tmp_path, monkeypatch, capsys):
    cloud = module("mirror-openlist")
    monkeypatch.setenv("GITHUB_REPOSITORY", "owner/ImageFind")
    file = tmp_path / "app.apk"
    file.write_bytes(b"APK")
    canonical = "https://github.com/owner/ImageFind/releases/download/build-1/prefix-app.apk"
    client = cloud.OpenList.__new__(cloud.OpenList)
    monkeypatch.setattr(client, "asset_url", lambda url: "https://release-assets.githubusercontent.com/repo/asset?sig=new")
    monkeypatch.setattr(client, "ensure_directory", lambda directory: None)
    checks, renamed, calls = iter([None, None, None, 3]), [], []
    monkeypatch.setattr(client, "size", lambda path: 3 if renamed else next(checks))

    def api(endpoint, body, **kwargs):
        calls.append(endpoint)
        if endpoint.endswith("/undone"):
            return [{"id": "active-cdn-task", "state": 1,
                     "name": "download https://release-assets.githubusercontent.com/repo/asset?sig=old to (/target)"}]
        if endpoint.endswith("tid=active-cdn-task"):
            return {"state": 2, "progress": 100}
        assert endpoint == "/api/fs/rename"
        renamed.append(body)

    monkeypatch.setattr(client, "api", api)
    monkeypatch.setattr(cloud.time, "sleep", lambda seconds: None)
    client.mirror(file, "/target", canonical)
    assert "/api/fs/add_offline_download" not in calls
    assert "sig=" not in capsys.readouterr().out
