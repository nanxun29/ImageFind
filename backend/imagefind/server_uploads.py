"""Durable server-directory ingestion into the normal upload pipeline."""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import shutil
import uuid
from pathlib import Path

from .automation import receipt, save_receipt
from .collections import create_collection, create_group
from .database import utcnow
from .jobs import JobCancelled
from .sources import MEDIA_EXTENSIONS

SCHEMA = """
CREATE TABLE IF NOT EXISTS server_upload_batches (
    id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE, root TEXT NOT NULL,
    job_id TEXT, mapping_json TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS server_upload_files (
    id TEXT PRIMARY KEY, batch_id TEXT NOT NULL REFERENCES server_upload_batches(id) ON DELETE CASCADE,
    relative_path TEXT NOT NULL, size_bytes BIGINT NOT NULL, mtime_ns TEXT NOT NULL,
    upload_id TEXT, error TEXT, copied_bytes BIGINT NOT NULL DEFAULT 0, UNIQUE(batch_id,relative_path)
);
"""


class ServerUploads:
    def __init__(self, app):
        self.app = app
        with app.db.transaction() as conn:
            conn.executescript(SCHEMA)

    def allowed(self, path: Path) -> bool:
        resolved = path.resolve()
        blocked = [
            getattr(self.app.settings, name).resolve()
            for name in (
                "data_dir",
                "upload_staging_dir",
                "upload_recovery_dir",
                "download_staging_dir",
                "models_dir",
                "runtime_dir",
                "remote_media_cache_dir",
                "preview_dir",
                "thumbnails_dir",
            )
        ]
        if os.name != "nt":
            blocked.extend(Path(p) for p in ("/proc", "/sys", "/dev", "/etc", "/run", "/boot"))
        else:
            blocked.extend(
                Path(p).resolve()
                for p in (os.environ.get("WINDIR", "C:/Windows"), os.environ.get("PROGRAMFILES", "C:/Program Files"))
            )
        return not any(resolved == p or resolved.is_relative_to(p) for p in blocked)

    def directory(self, value: str) -> Path:
        path = Path(value).expanduser()
        if not path.is_absolute():
            raise ValueError("请选择服务端绝对路径")
        if any(p.is_symlink() for p in (path, *path.parents)) or not self.allowed(path):
            raise ValueError("不能选择符号链接或系统管理目录")
        if not path.is_dir():
            raise ValueError("服务端目录不存在或无权访问")
        return path.resolve()

    def browse(self, value: str = "") -> dict:
        path = self.directory(value or str(Path.home()))
        directories = []
        with os.scandir(path) as entries:
            for entry in entries:
                if (
                    not entry.name.startswith(".")
                    and entry.is_dir(follow_symlinks=False)
                    and self.allowed(Path(entry.path))
                ):
                    directories.append({"name": entry.name, "path": entry.path})
        return {
            "path": str(path),
            "parent": str(path.parent) if path.parent != path else None,
            "directories": sorted(directories, key=lambda d: d["name"].casefold()),
        }

    def scan(self, value: str) -> tuple[Path, list[dict], list[dict]]:
        root = self.directory(value)
        files, skipped = [], []

        def error(exc):
            skipped.append({"path": str(exc.filename), "error": "目录无法读取"})

        for current, dirs, names in os.walk(root, followlinks=False, onerror=error):
            dirs[:] = sorted(
                d
                for d in dirs
                if not d.startswith(".") and not Path(current, d).is_symlink() and self.allowed(Path(current, d))
            )
            for name in sorted(names):
                path = Path(current, name)
                if path.suffix.lower() not in MEDIA_EXTENSIONS:
                    continue
                if path.is_symlink() or not self.allowed(path):
                    skipped.append({"path": str(path.relative_to(root)), "error": "已跳过链接或系统文件"})
                    continue
                try:
                    info = path.stat()
                    if not path.is_file() or info.st_size <= 0:
                        raise ValueError("不是有效的视频文件")
                    files.append(
                        {
                            "relative_path": path.relative_to(root).as_posix(),
                            "size_bytes": info.st_size,
                            "mtime_ns": str(info.st_mtime_ns),
                        }
                    )
                except (OSError, ValueError) as exc:
                    skipped.append({"path": str(path.relative_to(root)), "error": str(exc)})
                if len(files) > 10000:
                    raise ValueError("单批最多 10000 个视频，请选择更小的目录")
        return root, files, skipped

    def preview(self, value: str) -> dict:
        root, files, skipped = self.scan(value)
        return {
            "path": str(root),
            "count": len(files),
            "size_bytes": sum(f["size_bytes"] for f in files),
            "collections": sorted({f["relative_path"].split("/")[0] for f in files if "/" in f["relative_path"]}),
            "files": files[:100],
            "skipped": skipped[:100],
        }

    def start(self, source_id: str, value: str, *, auth=None, key: str | None = None) -> dict:
        with self.app.db.transaction() as conn:
            identity, replay = receipt(conn, auth, key, "server-upload", {"source_id": source_id, "path": value})
            if replay is not None:
                return replay
            self.app.storage.require_writable(source_id)
            root, files, skipped = self.scan(value)
            if not files:
                raise ValueError("目录中没有可上传的视频")
            batch = str(uuid.uuid4())
            conn.execute(
                "INSERT INTO server_upload_batches(id,source_id,root,created_at) VALUES(?,?,?,?)",
                (batch, source_id, str(root), utcnow()),
            )
            for item in files:
                conn.execute(
                    "INSERT INTO server_upload_files(id,batch_id,relative_path,size_bytes,mtime_ns) VALUES(?,?,?,?,?)",
                    (str(uuid.uuid4()), batch, item["relative_path"], item["size_bytes"], item["mtime_ns"]),
                )
            job = self.app.jobs.enqueue(
                "server_directory_upload",
                {"batch_id": batch, "source_id": source_id},
                dedupe_key=f"server-upload:{batch}",
                connection=conn,
            )
            conn.execute("UPDATE server_upload_batches SET job_id=? WHERE id=?", (job, batch))
            result = {"id": batch, "job_id": job, "count": len(files), "skipped": skipped[:100]}
            save_receipt(conn, identity, result)
        return result

    def batches(self) -> list[dict]:
        with self.app.db.read() as conn:
            rows = conn.execute(
                "SELECT b.id,b.root,b.job_id,j.status,j.progress,j.error,j.message,"
                "(SELECT count(*) FROM server_upload_files f WHERE f.batch_id=b.id) AS file_count "
                "FROM server_upload_batches b LEFT JOIN jobs j ON j.id=b.job_id "
                "ORDER BY b.created_at DESC LIMIT 20"
            ).fetchall()
        return [dict(row) for row in rows]

    def status(self, batch: str) -> dict:
        with self.app.db.read() as conn:
            row = conn.execute("SELECT * FROM server_upload_batches WHERE id=?", (batch,)).fetchone()
            if not row:
                raise KeyError(batch)
            files = conn.execute(
                "SELECT f.*,u.status AS upload_status,u.progress,u.error AS upload_error "
                "FROM server_upload_files f LEFT JOIN uploads u ON u.id=f.upload_id "
                "WHERE f.batch_id=? ORDER BY f.relative_path",
                (batch,),
            ).fetchall()
        return {**dict(row), "files": [dict(f) for f in files]}

    def destination(self, batch: str, relative: str) -> tuple[str | None, str | None]:
        parts = Path(relative).parts[:-1]
        if not parts:
            return None, None
        with self.app.db.transaction() as conn:
            row = conn.execute(
                "SELECT mapping_json FROM server_upload_batches WHERE id=? FOR UPDATE", (batch,)
            ).fetchone()
            mapping = json.loads(row["mapping_json"])
            collection = mapping.get(parts[0])
            if collection is None:
                base = parts[0].strip() or "未命名合集"
                name, suffix = base, 1
                conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("server-upload-collections",))
                while conn.execute("SELECT id FROM collections WHERE name=?", (name,)).fetchone():
                    name = f"{base} ({suffix})"
                    suffix += 1
                collection = create_collection(conn, name)
                mapping[parts[0]] = collection
            parent = None
            for index, name in enumerate(parts[1:], start=2):
                key = "/".join(parts[:index])
                if key not in mapping:
                    mapping[key] = create_group(conn, collection, name, parent_id=parent)
                parent = mapping[key]
            conn.execute("UPDATE server_upload_batches SET mapping_json=? WHERE id=?", (json.dumps(mapping), batch))
        return collection, parent

    def copy(self, root: Path, item: dict, output: Path, job: str) -> str:
        source = root / item["relative_path"]
        if any(p.is_symlink() for p in (source, *source.parents)) or not self.allowed(source):
            raise ValueError("源文件路径已变化或包含符号链接")
        before = source.stat()
        if before.st_size != item["size_bytes"] or str(before.st_mtime_ns) != item["mtime_ns"]:
            raise ValueError("源文件已变化，请重新创建批次")
        reserve = int(self.app.settings.upload_reserve_gb * 1024**3)
        if shutil.disk_usage(output.parent).free < before.st_size * 2 + reserve:
            raise OSError("NAS 暂存空间不足")
        digest = hashlib.sha256()
        descriptor = os.open(source, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        with os.fdopen(descriptor, "rb") as reader, output.open("wb") as writer:
            opened = os.fstat(reader.fileno())
            if (opened.st_dev, opened.st_ino, opened.st_size, opened.st_mtime_ns) != (
                before.st_dev,
                before.st_ino,
                before.st_size,
                before.st_mtime_ns,
            ):
                raise ValueError("复制前源文件发生变化")
            while chunk := reader.read(4 * 1024**2):
                self.app.jobs.checkpoint(job)
                writer.write(chunk)
                digest.update(chunk)
                copied = writer.tell()
                if copied % (16 * 1024**2) == 0 or copied == before.st_size:
                    with self.app.db.transaction() as conn:
                        conn.execute("UPDATE server_upload_files SET copied_bytes=? WHERE id=?", (copied, item["id"]))
            writer.flush()
            os.fsync(writer.fileno())
            after = os.fstat(reader.fileno())
        if (after.st_size, after.st_mtime_ns) != (
            before.st_size,
            before.st_mtime_ns,
        ) or output.stat().st_size != before.st_size:
            raise ValueError("复制期间源文件发生变化")
        return digest.hexdigest()

    def run(self, job: str, batch: str) -> None:
        with self.app.db.transaction() as conn:
            conn.execute("UPDATE server_upload_batches SET job_id=? WHERE id=?", (job, batch))
        state = self.status(batch)
        root = self.directory(state["root"])
        failures = 0
        for index, item in enumerate(state["files"]):
            self.app.jobs.checkpoint(job)
            copy = self.app.settings.upload_staging_dir / f"server-{item['id']}.copy"
            try:
                upload_id = item["upload_id"]
                # Recover a crash between normal upload creation and our checkpoint.
                with self.app.db.read() as conn:
                    known = conn.execute(
                        "SELECT id,status FROM uploads WHERE client_task_id=?", (f"server:{item['id']}",)
                    ).fetchone()
                if known:
                    upload_id = known["id"]
                    if known["status"] == "receiving":
                        self.app.uploads.complete(upload_id)
                    elif known["status"] == "failed":
                        self.app.uploads.retry(upload_id)
                else:
                    digest = self.copy(root, item, copy, job)
                    collection, parent = self.destination(batch, item["relative_path"])
                    uploaded = self.app.uploads.create(
                        source_id=state["source_id"],
                        relative_path="",
                        filename=Path(item["relative_path"]).name,
                        size_bytes=item["size_bytes"],
                        staged_path=copy,
                        content_sha256=digest,
                        content_sha256_verified=True,
                        collection_id=collection,
                        collection_parent_id=parent,
                        client_task_id=f"server:{item['id']}",
                        origin="server",
                    )
                    upload_id = uploaded["id"]
                    self.app.uploads.complete(upload_id)
                with self.app.db.transaction() as conn:
                    conn.execute(
                        "UPDATE server_upload_files SET upload_id=?,error=NULL WHERE id=?", (upload_id, item["id"])
                    )
            except JobCancelled:
                raise
            except Exception as exc:
                failures += 1
                with self.app.db.transaction() as conn:
                    conn.execute("UPDATE server_upload_files SET error=? WHERE id=?", (str(exc)[:1000], item["id"]))
            finally:
                copy.unlink(missing_ok=True)
            self.app.jobs.update(
                job,
                (index + 1) / len(state["files"]),
                f"已处理 {index + 1}/{len(state['files'])} 个视频，失败 {failures} 个；转存进度见上传中心",
            )
        if failures:
            raise ValueError(f"{failures} 个文件未加入上传队列，可重试本批任务")

    async def handle(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(self.run, job_id, payload["batch_id"])
