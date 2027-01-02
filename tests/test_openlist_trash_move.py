from types import SimpleNamespace

import pytest
from imagefind import storage as storage_module
from imagefind.storage import StorageService


class Control:
    def __init__(self, original="album/movie.mp4", outcome="ok"):
        self.files = {original: {"size": 64, "is_dir": False}}
        self.outcome = outcome
        self.moves = []
        self.closed = False

    def object_info(self, path, *, refresh=False):
        assert refresh
        return self.files.get(path)

    def ensure_directory(self, path):
        self.directory = path

    def move_file(self, old, directory, *, overwrite=False):
        self.moves.append((old, directory, overwrite))
        if self.outcome == "denied":
            raise PermissionError("403 credential-bearing detail must stay private")
        target = directory + "/" + old.rsplit("/", 1)[-1]
        self.files[target] = self.files.pop(old)
        if self.outcome == "wrong_size":
            self.files[target] = {"size": 32, "is_dir": False}
        if self.outcome == "lost_response":
            raise TimeoutError("response lost after provider move")

    def close(self):
        self.closed = True


def service(monkeypatch, control, *, encrypted=False):
    source = {"kind": "webdav", "config": {
        "driver": "alist", "mode": "encrypted" if encrypted else "direct",
        "base_url": "https://openlist.example", "username": "user",
        "root_path": "mount/library", "writable": True,
    }, "secrets": {"password": "secret"}}

    class Sources:
        rclone = SimpleNamespace(
            encode_crypt_path=lambda source, path: {
                "album/movie.mp4": "encrypted-album/encrypted-file",
                ".imagefind-trash/id/movie.mp4": "encrypted-trash/encrypted-id/encrypted-file",
            }[path],
            stop=lambda source_id: None,
        )

        def get(self, _id):
            return source

        def connector(self, _id):
            raise AssertionError("OpenList trash must not send WebDAV MOVE to the playback endpoint")

    app = StorageService(None, SimpleNamespace(remote_timeout_seconds=30), Sources())
    monkeypatch.setattr(app, "_openlist_upload_client", lambda *_: control)
    monkeypatch.setattr(storage_module, "AlistClient", lambda *a, **k: control)
    monkeypatch.setattr(storage_module.time, "sleep", lambda _: None)
    return app


@pytest.mark.parametrize("outcome", ["ok", "lost_response"])
def test_openlist_trash_and_restore_use_verified_native_move(monkeypatch, outcome):
    control = Control(outcome=outcome)
    app = service(monkeypatch, control)
    app.move("source", "album/movie.mp4", ".imagefind-trash/id/movie.mp4")
    assert control.files == {".imagefind-trash/id/movie.mp4": {"size": 64, "is_dir": False}}
    assert control.closed
    app.move("source", ".imagefind-trash/id/movie.mp4", "album/movie.mp4")
    assert "album/movie.mp4" in control.files


def test_denied_api_move_preserves_original_and_does_not_report_success(monkeypatch):
    control = Control(outcome="denied")
    app = service(monkeypatch, control)
    with pytest.raises(RuntimeError, match="移动权限") as error:
        app.move("source", "album/movie.mp4", ".imagefind-trash/id/movie.mp4")
    assert "credential-bearing" not in str(error.value)
    assert "album/movie.mp4" in control.files
    assert len(control.moves) == 1
    assert control.closed


def test_existing_destination_is_never_overwritten_by_trash(monkeypatch):
    control = Control()
    control.files[".imagefind-trash/id/movie.mp4"] = {"size": 32, "is_dir": False}
    app = service(monkeypatch, control)
    with pytest.raises(FileExistsError):
        app.move("source", "album/movie.mp4", ".imagefind-trash/id/movie.mp4")
    assert not control.moves
    assert len(control.files) == 2


def test_moved_object_with_wrong_size_is_not_success(monkeypatch):
    control = Control(outcome="wrong_size")
    app = service(monkeypatch, control)
    with pytest.raises(RuntimeError, match="长度不一致"):
        app.move("source", "album/movie.mp4", ".imagefind-trash/id/movie.mp4")


def test_encrypted_legacy_library_moves_ciphertext_with_derived_names(monkeypatch):
    control = Control(original="encrypted-album/encrypted-file")
    app = service(monkeypatch, control, encrypted=True)
    app.move("source", "album/movie.mp4", ".imagefind-trash/id/movie.mp4")
    assert control.moves == [("encrypted-album/encrypted-file", "encrypted-trash/encrypted-id", False)]
    assert control.closed
