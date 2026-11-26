from __future__ import annotations

import hashlib
import json
import os
import shutil
import threading
import uuid
from pathlib import Path

from .database import utcnow

CATEGORIES = {
    "thumbnails": ("缩略图", "thumbnails_dir", "thumbnails"),
    "covers": ("封面", "covers_dir", "covers"),
    "preview_cache": ("预览缓存", "preview_dir", "preview-cache"),
    "remote_cache": ("远程媒体缓存", "remote_media_cache_dir", "remote-media-cache"),
    "rclone_cache": ("旧远程播放缓存", "rclone_cache_dir", "rclone-cache"),
    "upload_staging": ("上传暂存", "upload_staging_dir", "upload-staging"),
    "upload_recovery": ("上传恢复副本", "upload_recovery_dir", "upload-recovery"),
    "download_staging": ("下载暂存", "download_staging_dir", "download-staging"),
    "query_images": ("查询图片", "uploads_dir", "query-images"),
    "models": ("模型文件", "models_dir", "models"),
}
PATH_COLUMNS = {
    "uploads": ("temp_path", "external_local_path"),
    "webdav_staging": ("temp_path",),
    "downloads": ("staging_path",),
    "frames": ("thumbnail_path",),
    "faces": ("thumbnail_path",),
    "video_covers": ("path",),
    "collection_covers": ("path",),
    "query_images": ("path",),
}


def file_digest(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(4 * 1024**2), b""):
            digest.update(block)
    return digest.hexdigest()


class StorageGate:
    """Drain admitted requests/jobs without blocking the event loop."""

    def __init__(self):
        self.condition = threading.Condition()
        self.closed = False
        self.active = 0

    def enter(self, *, internal=False):
        with self.condition:
            if self.closed and not internal:
                return False
            self.active += 1
            return True

    def leave(self):
        with self.condition:
            self.active -= 1
            self.condition.notify_all()

    def drain(self):
        with self.condition:
            self.closed = True
            if not self.condition.wait_for(lambda: self.active == 0, timeout=300):
                raise TimeoutError("文件仍在使用，请结束播放或后台任务后重试迁移")

    def reopen(self):
        with self.condition:
            self.closed = False
            self.condition.notify_all()


class StorageGateMiddleware:
    def __init__(self, app, gate):
        self.app, self.gate = app, gate

    async def __call__(self, scope, receive, send):
        path = scope.get("path", "")
        if (
            scope["type"] != "http"
            or "/storage/locations" in path
            or "/auth/" in path
            or path.endswith("/events")
            or path.endswith("/status")
        ):
            return await self.app(scope, receive, send)
        if not self.gate.enter(internal="/internal/" in path):
            from starlette.responses import JSONResponse

            return await JSONResponse(
                {"detail": "存储正在迁移，请稍后重试"}, status_code=503, headers={"Retry-After": "3"}
            )(scope, receive, send)
        try:
            await self.app(scope, receive, send)
        finally:
            self.gate.leave()


class StorageLocations:
    def __init__(self, services):
        self.app = services
        self.db = services.db
        self.settings = services.settings
        self.gate = services.storage_gate
        self.lock = threading.Lock()
        self.thread = None
        record = self.db.setting("storage_migration", None)
        if record and record["status"] in {"waiting", "copying"}:
            record.update(status="failed", error="服务已重启，可以重试迁移", updated_at=utcnow())
            self.db.set_setting("storage_migration", record)

    def _files(self, category):
        root = getattr(self.settings, CATEGORIES[category][1]).resolve()
        if category in {"upload_staging", "upload_recovery"}:
            with self.db.read() as conn:
                rows = conn.execute("SELECT status,temp_path,external_local_path FROM uploads").fetchall()
                staging = conn.execute("SELECT temp_path FROM webdav_staging").fetchall()
            paths = set()
            for row in rows:
                recovery = row["status"] in {"failed", "cancelled"}
                if recovery == (category == "upload_recovery"):
                    paths.update(Path(row[c]).resolve() for c in ("temp_path", "external_local_path") if row[c])
            if category == "upload_staging":
                paths.update(Path(row["temp_path"]).resolve() for row in staging)
            # Include unreferenced files only once, in their physical category.
            referenced = {
                Path(row[c]).resolve() for row in rows for c in ("temp_path", "external_local_path") if row[c]
            }
            referenced.update(Path(row["temp_path"]).resolve() for row in staging)
            if root.exists() and (category == "upload_staging" or root != self.settings.upload_staging_dir.resolve()):
                paths.update(p for p in root.rglob("*") if p.is_file() and p.resolve() not in referenced)
        else:
            paths = set(root.rglob("*")) if root.exists() else set()
            if category == "models":
                downloads = self.settings.model_downloads_dir.resolve()
                if downloads.exists() and not downloads.is_relative_to(root):
                    paths.update(downloads.rglob("*"))
        result = []
        for path in sorted(paths):
            if path.is_symlink() or any(p.is_symlink() for p in path.parents):
                raise ValueError(f"迁移不支持符号链接：{path}")
            if path.is_file():
                if (
                    category == "models"
                    and path.is_relative_to(self.settings.model_downloads_dir.resolve())
                    and not path.is_relative_to(root)
                ):
                    relative = Path(".downloads") / path.relative_to(self.settings.model_downloads_dir.resolve())
                else:
                    relative = (
                        path.relative_to(root)
                        if path.is_relative_to(root)
                        else Path("external") / hashlib.sha256(str(path).encode()).hexdigest()[:16] / path.name
                    )
                result.append((path, relative))
        return root, result

    def status(self):
        categories = []
        for key, (label, attribute, _) in CATEGORIES.items():
            try:
                _, files = self._files(key)
                size = sum(p.stat().st_size for p, _ in files)
                error = None
            except (OSError, ValueError) as exc:
                size, error = 0, str(exc)
            path = getattr(self.settings, attribute)
            disk_path = path
            while not disk_path.exists() and disk_path.parent != disk_path:
                disk_path = disk_path.parent
            disk = shutil.disk_usage(disk_path)
            categories.append(
                {
                    "id": key,
                    "label": label,
                    "path": str(path.resolve()),
                    "bytes": size,
                    "available_bytes": disk.free,
                    "error": error,
                }
            )
        return {
            "target_root": self.db.setting("storage_target_root", ""),
            "categories": categories,
            "ai_index": {"movable": False, "reason": "AI 索引由 PostgreSQL 数据库服务管理"},
            "migration": {k: v for k, v in (self.db.setting("storage_migration", None) or {}).items() if k != "files"}
            or None,
        }

    def start(self, target, categories, *, retry=False):
        if not self.lock.acquire(blocking=False):
            raise ValueError("已有迁移正在进行")
        try:
            old = self.db.setting("storage_migration", None)
            if old and old["status"] == "completed" and not old.get("cleaned"):
                raise ValueError("请先清理上次迁移的旧副本，再开始下一次迁移")
            target_path = Path(target).expanduser()
            if not target_path.is_absolute() or not categories or set(categories) - CATEGORIES.keys():
                raise ValueError("请选择服务器绝对路径和至少一个有效分类")
            target_path = target_path.resolve()
            protected = [self.settings.data_dir.resolve(), self.settings.runtime_dir.resolve()]
            roots = [getattr(self.settings, item[1]).resolve() for item in CATEGORIES.values()]
            with self.db.read() as conn:
                sources = conn.execute("SELECT kind,config_json FROM sources").fetchall()
            protected.extend(
                Path(json.loads(s["config_json"])["path"]).resolve() for s in sources if s["kind"] == "local"
            )
            for destination in [target_path / CATEGORIES[c][2] for c in categories]:
                if any(
                    destination == p or destination in p.parents or p in destination.parents for p in protected + roots
                ):
                    raise ValueError("目标分类目录不能与现有程序数据、运行环境或媒体来源目录重叠")
            target_path.mkdir(parents=True, exist_ok=True)
            probe = target_path / f".imagefind-probe-{uuid.uuid4().hex}"
            try:
                probe.write_bytes(b"probe")
            finally:
                probe.unlink(missing_ok=True)
            record = (
                old
                if retry
                and old
                and old["status"] == "failed"
                and old["target"] == str(target_path)
                and old["categories"] == categories
                else {
                    "id": uuid.uuid4().hex,
                    "target": str(target_path),
                    "categories": categories,
                    "files": [],
                    "created_at": utcnow(),
                }
            )
            if not retry:
                for c in categories:
                    dest = target_path / CATEGORIES[c][2]
                    if dest.exists() and any(dest.iterdir()):
                        raise ValueError(f"目标分类目录非空：{dest}")
            record.update(status="waiting", progress=0, error=None, updated_at=utcnow())
            self.db.set_setting("storage_migration", record)
            self.gate.closed = True
            self.thread = threading.Thread(target=self._run, args=(record,), daemon=True)
            self.thread.start()
            return record
        except BaseException:
            self.lock.release()
            raise

    def _run(self, record):
        try:
            self.gate.drain()
            self.app.preview.close()
            self.app.inference.close()
            if "rclone_cache" in record["categories"]:
                self.app.sources.rclone.stop_all()
            if set(record["categories"]) & {"upload_staging", "upload_recovery"}:
                with self.db.read() as conn:
                    copying = conn.execute(
                        "SELECT id FROM uploads WHERE storage_backend='openlist_native' AND external_task_id "
                        "IS NOT NULL AND coalesce(external_state,0) NOT IN (2,3,4,5,6,7) AND status IN "
                        "('queued','transferring') LIMIT 1"
                    ).fetchone()
                if copying:
                    raise ValueError("OpenList 后台复制仍在使用暂存文件，请完成或取消该任务后重试迁移")
            # All requests/jobs have released their file leases before enumeration.
            target = Path(record["target"])
            files = []
            by_source = {}
            for category in record["categories"]:
                _, paths = self._files(category)
                for src, relative in paths:
                    if str(src) in by_source:
                        by_source[str(src)]["categories"].append(category)
                        continue
                    files.append(
                        {
                            "categories": [category],
                            "source": str(src),
                            "destination": str(target / CATEGORIES[category][2] / relative),
                            "size": src.stat().st_size,
                        }
                    )
                    by_source[str(src)] = files[-1]
            required = 0
            for item in files:
                destination = Path(item["destination"])
                part = destination.with_name(destination.name + ".migration-part")
                existing = destination if destination.is_file() else part
                required += max(0, item["size"] - (existing.stat().st_size if existing.is_file() else 0))
            if required + int(self.settings.resource_disk_reserve_gb * 1024**3) > shutil.disk_usage(target).free:
                raise OSError("目标磁盘空间不足，无法完成迁移并保留预留空间")
            record.update(status="copying", files=files)
            self.db.set_setting("storage_migration", record)
            for i, item in enumerate(files):
                src, dest = Path(item["source"]), Path(item["destination"])
                dest.parent.mkdir(parents=True, exist_ok=True)
                digest = file_digest(src)
                if dest.exists():
                    if dest.stat().st_size != item["size"] or file_digest(dest) != digest:
                        raise ValueError(f"目标文件冲突：{dest}")
                else:
                    part = dest.with_name(dest.name + ".migration-part")
                    shutil.copy2(src, part)
                    if file_digest(part) != digest:
                        raise OSError(f"文件校验失败：{src.name}")
                    os.replace(part, dest)
                item["sha256"] = digest
                record.update(progress=(i + 1) / max(1, len(files)), updated_at=utcnow())
                if i % 32 == 0 or i + 1 == len(files):
                    self.db.set_setting("storage_migration", record)
            mapping = {f["source"]: f["destination"] for f in files}
            paths = dict(self.settings.storage_paths)
            for c in record["categories"]:
                destination = target / CATEGORIES[c][2]
                destination.mkdir(parents=True, exist_ok=True)
                paths[c] = str(destination)
                if c == "models":
                    paths["model_downloads"] = str(destination / ".downloads")
                    (destination / ".downloads").mkdir(parents=True, exist_ok=True)
            with self.db.transaction() as conn:
                for table, columns in PATH_COLUMNS.items():
                    for column in columns:
                        rows = conn.execute(
                            f"SELECT DISTINCT {column} FROM {table} WHERE {column} IS NOT NULL"
                        ).fetchall()
                        for row in rows:
                            value = row[column]
                            file_map = mapping
                            if table in {"uploads", "webdav_staging"}:
                                category = "upload_staging"
                                if table == "uploads":
                                    # Shared physical files keep references owned by
                                    # unselected task categories at their old location.
                                    continue
                                file_map = {
                                    str(Path(item["source"]).resolve()): item["destination"]
                                    for item in files
                                    if category in item["categories"]
                                }
                            replacement = file_map.get(str(Path(value).resolve())) if value else None
                            if replacement:
                                conn.execute(f"UPDATE {table} SET {column}=? WHERE {column}=?", (replacement, value))
                upload_maps = {
                    category: {
                        str(Path(item["source"]).resolve()): item["destination"]
                        for item in files
                        if category in item["categories"]
                    }
                    for category in ("upload_staging", "upload_recovery")
                }
                for row in conn.execute("SELECT id,status,temp_path,external_local_path FROM uploads").fetchall():
                    category = "upload_recovery" if row["status"] in {"failed", "cancelled"} else "upload_staging"
                    for column in PATH_COLUMNS["uploads"]:
                        value = row[column]
                        replacement = upload_maps[category].get(str(Path(value).resolve())) if value else None
                        if replacement:
                            conn.execute(f"UPDATE uploads SET {column}=? WHERE id=?", (replacement, row["id"]))
                for row in conn.execute(
                    "SELECT id,payload_json FROM jobs WHERE status IN ('queued','running')"
                ).fetchall():
                    payload = json.loads(row["payload_json"])

                    def relocate(value):
                        if isinstance(value, str):
                            return mapping.get(str(Path(value).resolve()), value) if value else value
                        if isinstance(value, list):
                            return [relocate(v) for v in value]
                        if isinstance(value, dict):
                            return {k: relocate(v) for k, v in value.items()}
                        return value

                    conn.execute(
                        "UPDATE jobs SET payload_json=? WHERE id=?", (json.dumps(relocate(payload)), row["id"])
                    )
                record.update(status="completed", progress=1, updated_at=utcnow())
                for key, value in (
                    ("storage_paths", paths),
                    ("storage_target_root", record["target"]),
                    ("storage_migration", record),
                ):
                    conn.execute(
                        "INSERT INTO settings(key,value,updated_at) VALUES(?,?,?) ON CONFLICT(key) DO UPDATE "
                        "SET value=excluded.value,updated_at=excluded.updated_at",
                        (key, json.dumps(value), utcnow()),
                    )
            self.settings.storage_paths = paths
            self.app.indexer.thumbnails_dir = self.settings.thumbnails_dir
            self.app.covers.root = self.settings.covers_dir
            self.app.remote_cache.root = self.settings.remote_media_cache_dir
            self.app.storage_usage.invalidate()
        except Exception as exc:
            record.update(status="failed", error=str(exc), updated_at=utcnow())
            self.db.set_setting("storage_migration", record)
        finally:
            self.gate.reopen()
            self.lock.release()

    def cleanup(self):
        if not self.lock.acquire(blocking=False):
            raise ValueError("迁移尚未结束")
        try:
            record = self.db.setting("storage_migration", None)
            if not record or record["status"] != "completed":
                raise ValueError("没有可清理的迁移副本")
            self.gate.drain()
            freed = 0
            references = set()
            with self.db.read() as conn:
                for table, columns in PATH_COLUMNS.items():
                    for column in columns:
                        references.update(
                            str(Path(row[column]).resolve())
                            for row in conn.execute(
                                f"SELECT {column} FROM {table} WHERE {column} IS NOT NULL AND {column}<>''"
                            ).fetchall()
                        )
            for item in record["files"]:
                src, dest = Path(item["source"]), Path(item["destination"])
                if src == dest or not src.is_file():
                    continue
                if str(src.resolve()) in references:
                    raise ValueError(f"旧副本仍被任务引用，暂时保留：{src.name}")
                if (
                    src.is_symlink()
                    or dest.is_symlink()
                    or file_digest(dest) != item["sha256"]
                    or file_digest(src) != item["sha256"]
                ):
                    raise ValueError(f"文件已变化，保留旧副本：{src.name}")
                freed += src.stat().st_size
                src.unlink()
            record["cleaned"] = True
            self.db.set_setting("storage_migration", record)
            self.app.storage_usage.invalidate()
            return {"freed_bytes": freed}
        finally:
            self.gate.reopen()
            self.lock.release()
