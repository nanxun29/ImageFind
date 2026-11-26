from __future__ import annotations

import errno
import gzip
import json
import os
import shutil
import sqlite3
import struct
import tempfile
import uuid
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import BinaryIO, Literal
from urllib.parse import urlparse

from argon2.low_level import Type, hash_secret_raw
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

from . import __version__
from .config import Settings
from .database import DEFAULT_TAG_GROUP_ID, SCHEMA_VERSION, Connection, Database, utcnow
from .jobs import JobQueue
from .security import SecretStore

BACKUP_MAGIC = b"IFBACKUP"
BACKUP_FORMAT_VERSION = 1
LOGICAL_SCHEMA_VERSION = 9
KDF_MEMORY_KIB = 64 * 1024
KDF_TIME_COST = 3
KDF_PARALLELISM = 2
SALT_BYTES = 16
NONCE_BYTES = 12
TAG_BYTES = 16
CHUNK_BYTES = 1024 * 1024
HEADER = struct.Struct(">8sHIII16s12s")
BackupScope = Literal["keys", "full"]


class BackupError(ValueError):
    """A backup is invalid or cannot be processed safely."""


class BackupNotEmptyError(BackupError):
    def __init__(self, blockers: dict[str, int]):
        super().__init__("当前系统已有业务数据，只能在空系统中恢复备份")
        self.blockers = blockers


class BackupLimitError(BackupError):
    pass


class BackupStorageError(OSError):
    pass


@dataclass(slots=True)
class BackupArtifact:
    path: Path
    filename: str
    scope: BackupScope
    temporary_dir: Path

    @property
    def size_bytes(self) -> int:
        return self.path.stat().st_size

    def cleanup(self) -> None:
        shutil.rmtree(self.temporary_dir, ignore_errors=True)


LOGICAL_DDL = """
CREATE TABLE manifest (
    id INTEGER PRIMARY KEY CHECK(id=1),
    format_version INTEGER NOT NULL,
    logical_schema_version INTEGER NOT NULL,
    source_schema_version INTEGER NOT NULL,
    app_version TEXT NOT NULL,
    scope TEXT NOT NULL CHECK(scope IN ('keys','full')),
    created_at TEXT NOT NULL,
    counts_json TEXT NOT NULL
);
CREATE TABLE sources (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL CHECK(kind IN ('local','webdav')),
    name TEXT NOT NULL,
    config_json TEXT NOT NULL,
    secrets_json TEXT NOT NULL,
    enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE videos (
    id TEXT PRIMARY KEY,
    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    source_key TEXT NOT NULL,
    display_name TEXT NOT NULL,
    content_sha256 TEXT,
    content_fingerprint TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    UNIQUE(source_id,source_key)
);
CREATE TABLE video_tombstones (
    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    source_key TEXT NOT NULL,
    video_id TEXT,
    display_name TEXT NOT NULL,
    source_deleted INTEGER NOT NULL CHECK(source_deleted IN (0,1)),
    deleted_at TEXT NOT NULL,
    PRIMARY KEY(source_id,source_key)
);
CREATE TABLE tag_groups (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL COLLATE NOCASE UNIQUE,
    selection_mode TEXT NOT NULL CHECK(selection_mode IN ('single','multi')),
    sort_order INTEGER NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE tags (
    id TEXT PRIMARY KEY,
    group_id TEXT NOT NULL REFERENCES tag_groups(id) ON DELETE RESTRICT,
    name TEXT NOT NULL COLLATE NOCASE,
    ai_enabled INTEGER NOT NULL CHECK(ai_enabled IN (0,1)),
    ai_method TEXT NOT NULL CHECK(ai_method IN ('visual','text')),
    ai_description TEXT NOT NULL,
    ai_threshold REAL NOT NULL CHECK(ai_threshold>=-1 AND ai_threshold<=1),
    match_terms_json TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    UNIQUE(group_id,name)
);
CREATE TABLE actors (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL COLLATE NOCASE UNIQUE,
    aliases_json TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE video_metadata (
    video_id TEXT PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    title TEXT,
    catalog_code TEXT,
    studio TEXT,
    series TEXT,
    release_date TEXT,
    description TEXT,
    updated_at TEXT NOT NULL
);
CREATE TABLE collections (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL COLLATE NOCASE UNIQUE,
    description TEXT NOT NULL,
    cover_video_id TEXT REFERENCES videos(id) ON DELETE SET NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE collection_videos (
    collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
    video_id TEXT NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    position INTEGER NOT NULL CHECK(position>=0),
    added_at TEXT NOT NULL,
    PRIMARY KEY(collection_id,video_id)
);
CREATE TABLE collection_items (
    id TEXT PRIMARY KEY,
    collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
    parent_id TEXT REFERENCES collection_items(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK(kind IN ('group','video')),
    name TEXT,
    video_id TEXT REFERENCES videos(id) ON DELETE CASCADE,
    position INTEGER NOT NULL CHECK(position>=0),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE collection_tags (
    collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
    tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    created_at TEXT NOT NULL,
    PRIMARY KEY(collection_id,tag_id)
);
CREATE TABLE video_actors (
    video_id TEXT NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    actor_id TEXT NOT NULL REFERENCES actors(id) ON DELETE CASCADE,
    PRIMARY KEY(video_id,actor_id)
);
CREATE TABLE video_tags (
    video_id TEXT NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    PRIMARY KEY(video_id,tag_id)
);
CREATE TABLE video_state (
    video_id TEXT PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
    liked INTEGER NOT NULL CHECK(liked IN (0,1)),
    favorited INTEGER NOT NULL CHECK(favorited IN (0,1)),
    progress_ms INTEGER NOT NULL CHECK(progress_ms>=0),
    completed INTEGER NOT NULL CHECK(completed IN (0,1)),
    last_played_at TEXT,
    updated_at TEXT NOT NULL,
    favorited_at TEXT
);
CREATE TABLE video_markers (
    id TEXT PRIMARY KEY,
    video_id TEXT NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
    position_ms INTEGER NOT NULL CHECK(position_ms>=0),
    title TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    UNIQUE(video_id,position_ms)
);
CREATE TABLE settings (
    key TEXT PRIMARY KEY CHECK(key IN (
        'preferences','model_hf_endpoint','pip_index_url','pytorch_index_url','profile_nickname',
        'webdav_server','recognition_enabled','recognition_manual_pending'
    )),
    value TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
"""

LEGACY_LOGICAL_COLUMNS = {
    "manifest": (
        "id",
        "format_version",
        "logical_schema_version",
        "source_schema_version",
        "app_version",
        "scope",
        "created_at",
        "counts_json",
    ),
    "sources": ("id", "kind", "name", "config_json", "secrets_json", "enabled", "created_at", "updated_at"),
    "videos": ("id", "source_id", "source_key", "display_name", "created_at", "updated_at"),
    "tag_groups": ("id", "name", "selection_mode", "sort_order", "created_at", "updated_at"),
    "tags": (
        "id",
        "group_id",
        "name",
        "ai_enabled",
        "ai_method",
        "ai_description",
        "ai_threshold",
        "match_terms_json",
        "created_at",
        "updated_at",
    ),
    "actors": ("id", "name", "aliases_json", "created_at", "updated_at"),
    "video_metadata": (
        "video_id",
        "title",
        "catalog_code",
        "studio",
        "series",
        "release_date",
        "description",
        "updated_at",
    ),
    "video_actors": ("video_id", "actor_id"),
    "video_tags": ("video_id", "tag_id"),
    "video_state": (
        "video_id",
        "liked",
        "favorited",
        "progress_ms",
        "completed",
        "last_played_at",
        "updated_at",
    ),
    "settings": ("key", "value", "updated_at"),
}
LOGICAL_COLUMNS_V2 = {
    **LEGACY_LOGICAL_COLUMNS,
    "collections": (
        "id",
        "name",
        "description",
        "cover_video_id",
        "created_at",
        "updated_at",
    ),
    "collection_videos": ("collection_id", "video_id", "position", "added_at"),
}
LOGICAL_COLUMNS_V3 = {
    **LOGICAL_COLUMNS_V2,
    "collection_tags": ("collection_id", "tag_id", "created_at"),
    "video_markers": ("id", "video_id", "position_ms", "title", "created_at", "updated_at"),
}
LOGICAL_COLUMNS_V4 = {
    **LOGICAL_COLUMNS_V3,
    "video_tombstones": (
        "source_id",
        "source_key",
        "video_id",
        "display_name",
        "source_deleted",
        "deleted_at",
    ),
}
LOGICAL_COLUMNS_V5 = {
    **LOGICAL_COLUMNS_V4,
    "collection_items": (
        "id",
        "collection_id",
        "parent_id",
        "kind",
        "name",
        "video_id",
        "position",
        "created_at",
        "updated_at",
    ),
}
LOGICAL_COLUMNS_V6 = {
    **LOGICAL_COLUMNS_V5,
    "videos": (
        "id",
        "source_id",
        "source_key",
        "display_name",
        "content_sha256",
        "content_fingerprint",
        "created_at",
        "updated_at",
    ),
}
LOGICAL_DDL += """
CREATE TABLE video_covers (
    video_id TEXT PRIMARY KEY REFERENCES videos(id),
    version TEXT NOT NULL,
    image_blob BLOB NOT NULL
);
"""
LOGICAL_COLUMNS_V7 = {**LOGICAL_COLUMNS_V6, "video_covers": ("video_id", "version", "image_blob")}
LOGICAL_COLUMNS_V8 = {**LOGICAL_COLUMNS_V7, "video_state": (*LOGICAL_COLUMNS_V7["video_state"], "favorited_at")}
LOGICAL_DDL += """
CREATE TABLE collection_covers (
    target_id TEXT PRIMARY KEY,
    collection_id TEXT NOT NULL REFERENCES collections(id),
    group_id TEXT REFERENCES collection_items(id),
    version TEXT NOT NULL,
    image_blob BLOB NOT NULL
);
"""
LOGICAL_COLUMNS_V9 = {**LOGICAL_COLUMNS_V8, 'collection_covers': (
    'target_id', 'collection_id', 'group_id', 'version', 'image_blob',
)}
LOGICAL_COLUMNS = LOGICAL_COLUMNS_V9
LOGICAL_COLUMNS_BY_VERSION = {
    1: LEGACY_LOGICAL_COLUMNS,
    2: LOGICAL_COLUMNS_V2,
    3: LOGICAL_COLUMNS_V3,
    4: LOGICAL_COLUMNS_V4,
    5: LOGICAL_COLUMNS_V5,
    6: LOGICAL_COLUMNS_V6,
    7: LOGICAL_COLUMNS_V7,
    8: LOGICAL_COLUMNS_V8,
    9: LOGICAL_COLUMNS_V9,
}
COUNTED_TABLES = tuple(name for name in LOGICAL_COLUMNS if name != "manifest")
FULL_TABLES = (
    "videos",
    "tag_groups",
    "tags",
    "actors",
    "video_metadata",
    "video_actors",
    "video_tags",
    "video_state",
    "settings",
    "collections",
    "collection_videos",
    "collection_items",
    "collection_tags",
    "video_markers",
    "video_tombstones",
    "video_covers",
    "collection_covers",
)


class BackupService:
    def __init__(self, db: Database, settings: Settings, secrets: SecretStore, jobs: JobQueue):
        self.db = db
        self.settings = settings
        self.secrets = secrets
        self.jobs = jobs

    @property
    def max_upload_bytes(self) -> int:
        return int(self.settings.backup_upload_gb * 1024**3)

    @property
    def max_extract_bytes(self) -> int:
        return int(self.settings.backup_extract_gb * 1024**3)

    @property
    def reserve_bytes(self) -> int:
        return max(0, self.settings.backup_reserve_mb) * 1024**2

    @staticmethod
    def validate_password(password: str) -> None:
        if len(password) < 10:
            raise BackupError("备份密码至少需要 10 个字符")
        if len(password) > 256:
            raise BackupError("备份密码不能超过 256 个字符")

    @staticmethod
    def _blocking_counts(conn: sqlite3.Connection) -> dict[str, int]:
        queries = {
            "sources": "SELECT count(*) FROM sources",
            "videos": "SELECT count(*) FROM videos",
            "people": "SELECT count(*) FROM people",
            "actors": "SELECT count(*) FROM actors",
            "tags": "SELECT count(*) FROM tags",
        }
        return {name: int(conn.execute(query).fetchone()[0]) for name, query in queries.items()}

    def status(self) -> dict:
        with self.db.read() as conn:
            counts = self._blocking_counts(conn)
        blockers = {name: value for name, value in counts.items() if value}
        return {
            "empty": not blockers,
            "can_restore": not blockers,
            "blockers": blockers,
            "business_counts": counts,
            "supported_format_versions": [BACKUP_FORMAT_VERSION],
            "max_upload_bytes": self.max_upload_bytes,
            "max_extract_bytes": self.max_extract_bytes,
        }

    def ensure_free_space(self, required_bytes: int, directory: Path | None = None) -> None:
        root = directory or self.settings.data_dir
        try:
            free = shutil.disk_usage(root).free
        except OSError as exc:
            raise BackupStorageError("无法检查备份临时空间") from exc
        if free - self.reserve_bytes < max(0, required_bytes):
            raise BackupStorageError("备份临时空间不足")

    def temporary_directory(self) -> Path:
        self.settings.data_dir.mkdir(parents=True, exist_ok=True)
        directory = Path(tempfile.mkdtemp(prefix="imagefind-backup-", dir=self.settings.data_dir))
        os.chmod(directory, 0o700)
        return directory

    @staticmethod
    def secure_open(path: Path, mode: str) -> BinaryIO:
        if mode not in {"wb", "xb"}:
            raise ValueError("secure_open only supports binary writes")
        flags = os.O_WRONLY | os.O_CREAT
        flags |= os.O_EXCL if mode == "xb" else os.O_TRUNC
        return os.fdopen(os.open(path, flags, 0o600), "wb")

    @staticmethod
    def _derive_key(password: str, salt: bytes, memory: int, time_cost: int, parallelism: int) -> bytes:
        return hash_secret_raw(
            password.encode("utf-8"),
            salt,
            time_cost=time_cost,
            memory_cost=memory,
            parallelism=parallelism,
            hash_len=32,
            type=Type.ID,
        )

    @staticmethod
    def _copy_query(source: sqlite3.Connection, destination: sqlite3.Connection, table: str, query: str) -> None:
        columns = LOGICAL_COLUMNS[table]
        placeholders = ",".join("?" for _ in columns)
        destination.executemany(
            f"INSERT INTO {table}({','.join(columns)}) VALUES({placeholders})",
            (tuple(row) for row in source.execute(query)),
        )

    def _create_logical_database(self, path: Path, scope: BackupScope) -> dict[str, int]:
        source = self.db.connect()
        destination = sqlite3.connect(path)
        try:
            # Export every table from one consistent, non-blocking PostgreSQL
            # snapshot so concurrent metadata changes cannot create dangling
            # relationships in the portable backup.
            source.execute("BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY")
            destination.execute("PRAGMA foreign_keys=ON")
            destination.executescript(LOGICAL_DDL)
            destination.execute("BEGIN")
            source_rows = source.execute(
                "SELECT id,kind,name,config_json,secret_blob,enabled,created_at,updated_at "
                "FROM sources ORDER BY created_at,id"
            ).fetchall()
            for row in source_rows:
                try:
                    secret = self.secrets.decrypt_json(row["secret_blob"])
                except ValueError as exc:
                    raise BackupError(f"无法读取来源“{row['name']}”的凭据") from exc
                destination.execute(
                    "INSERT INTO sources(id,kind,name,config_json,secrets_json,enabled,created_at,updated_at) "
                    "VALUES(?,?,?,?,?,?,?,?)",
                    (
                        row["id"],
                        row["kind"],
                        row["name"],
                        row["config_json"],
                        json.dumps(secret, ensure_ascii=False, separators=(",", ":")),
                        row["enabled"],
                        row["created_at"],
                        row["updated_at"],
                    ),
                )
            if scope == "full":
                self._copy_query(
                    source,
                    destination,
                    "videos",
                    "SELECT id,source_id,source_key,display_name,content_sha256,content_fingerprint,"
                    "created_at,updated_at "
                    "FROM videos ORDER BY created_at,id",
                )
                self._copy_query(
                    source,
                    destination,
                    "tag_groups",
                    "SELECT id,name,selection_mode,sort_order,created_at,updated_at FROM tag_groups "
                    "ORDER BY sort_order,name,id",
                )
                self._copy_query(
                    source,
                    destination,
                    "tags",
                    "SELECT id,group_id,name,ai_enabled,ai_method,ai_description,ai_threshold,match_terms_json,"
                    "created_at,updated_at FROM tags ORDER BY created_at,id",
                )
                self._copy_query(
                    source,
                    destination,
                    "actors",
                    "SELECT id,name,aliases_json,created_at,updated_at FROM actors ORDER BY created_at,id",
                )
                self._copy_query(
                    source,
                    destination,
                    "video_metadata",
                    "SELECT video_id,title,catalog_code,studio,series,release_date,description,updated_at "
                    "FROM video_metadata ORDER BY video_id",
                )
                self._copy_query(
                    source,
                    destination,
                    "collections",
                    "SELECT id,name,description,cover_video_id,created_at,updated_at "
                    "FROM collections ORDER BY created_at,id",
                )
                self._copy_query(
                    source,
                    destination,
                    "collection_videos",
                    "SELECT collection_id,video_id,position,added_at FROM collection_videos "
                    "ORDER BY collection_id,position,video_id",
                )
                self._copy_query(
                    source,
                    destination,
                    "collection_items",
                    "WITH RECURSIVE item_tree AS ("
                    "SELECT id,collection_id,parent_id,kind,name,video_id,position,created_at,updated_at,0 AS depth "
                    "FROM collection_items WHERE parent_id IS NULL UNION ALL "
                    "SELECT child.id,child.collection_id,child.parent_id,child.kind,child.name,child.video_id,"
                    "child.position,child.created_at,child.updated_at,parent.depth+1 "
                    "FROM collection_items child JOIN item_tree parent ON child.parent_id=parent.id) "
                    "SELECT id,collection_id,parent_id,kind,name,video_id,position,created_at,updated_at "
                    "FROM item_tree ORDER BY collection_id,depth,position,created_at,id",
                )
                self._copy_query(
                    source,
                    destination,
                    "collection_tags",
                    "SELECT collection_id,tag_id,created_at FROM collection_tags ORDER BY collection_id,tag_id",
                )
                self._copy_query(
                    source,
                    destination,
                    "video_actors",
                    "SELECT video_id,actor_id FROM video_actors ORDER BY video_id,actor_id",
                )
                self._copy_query(
                    source,
                    destination,
                    "video_tags",
                    "SELECT video_id,tag_id FROM video_tags ORDER BY video_id,tag_id",
                )
                self._copy_query(
                    source,
                    destination,
                    "video_state",
                    "SELECT video_id,liked,favorited,progress_ms,completed,last_played_at,updated_at,favorited_at "
                    "FROM video_state ORDER BY video_id",
                )
                self._copy_query(
                    source,
                    destination,
                    "video_markers",
                    "SELECT id,video_id,position_ms,title,created_at,updated_at FROM video_markers "
                    "ORDER BY video_id,position_ms,id",
                )
                self._copy_query(
                    source,
                    destination,
                    "video_tombstones",
                    "SELECT source_id,source_key,video_id,display_name,source_deleted,deleted_at "
                    "FROM video_tombstones ORDER BY deleted_at,source_id,source_key",
                )
                self._copy_query(
                    source,
                    destination,
                    "settings",
                    "SELECT key,value,updated_at FROM settings "
                    "WHERE key IN ("
                    "'preferences','model_hf_endpoint','pip_index_url','pytorch_index_url','profile_nickname',"
                    "'webdav_server','recognition_enabled','recognition_manual_pending'"
                    ") ORDER BY key",
                )
                for cover in source.execute("SELECT video_id,version,path FROM video_covers WHERE path IS NOT NULL"):
                    path = Path(cover["path"])
                    if path.is_file():
                        destination.execute(
                            "INSERT INTO video_covers(video_id,version,image_blob) VALUES(?,?,?)",
                            (cover["video_id"], cover["version"], path.read_bytes()),
                        )
                for cover in source.execute('SELECT * FROM collection_covers WHERE path IS NOT NULL'):
                    path = Path(cover['path'])
                    if path.is_file():
                        destination.execute(
                            'INSERT INTO collection_covers VALUES(?,?,?,?,?)',
                            (cover['target_id'], cover['collection_id'], cover['group_id'],
                             cover['version'], path.read_bytes()),
                        )
            counts = {
                table: int(destination.execute(f"SELECT count(*) FROM {table}").fetchone()[0])
                for table in COUNTED_TABLES
            }
            destination.execute(
                "INSERT INTO manifest(id,format_version,logical_schema_version,source_schema_version,app_version,"
                "scope,created_at,counts_json) VALUES(1,?,?,?,?,?,?,?)",
                (
                    BACKUP_FORMAT_VERSION,
                    LOGICAL_SCHEMA_VERSION,
                    SCHEMA_VERSION,
                    __version__,
                    scope,
                    utcnow(),
                    json.dumps(counts, sort_keys=True, separators=(",", ":")),
                ),
            )
            destination.commit()
            source.rollback()
            destination.execute("PRAGMA optimize")
            return counts
        except Exception:
            destination.rollback()
            source.rollback()
            raise
        finally:
            destination.close()
            source.close()
            os.chmod(path, 0o600)

    @staticmethod
    def _compress(source: Path, destination: Path) -> None:
        with source.open("rb") as input_file, BackupService.secure_open(destination, "xb") as raw_output:
            with gzip.GzipFile(filename="imagefind-backup.sqlite3", mode="wb", fileobj=raw_output, mtime=0) as output:
                while chunk := input_file.read(CHUNK_BYTES):
                    output.write(chunk)

    def _encrypt(self, source: Path, destination: Path, password: str) -> None:
        salt = os.urandom(SALT_BYTES)
        nonce = os.urandom(NONCE_BYTES)
        header = HEADER.pack(
            BACKUP_MAGIC,
            BACKUP_FORMAT_VERSION,
            KDF_MEMORY_KIB,
            KDF_TIME_COST,
            KDF_PARALLELISM,
            salt,
            nonce,
        )
        key = self._derive_key(password, salt, KDF_MEMORY_KIB, KDF_TIME_COST, KDF_PARALLELISM)
        encryptor = Cipher(algorithms.AES(key), modes.GCM(nonce)).encryptor()
        encryptor.authenticate_additional_data(header)
        with source.open("rb") as input_file, self.secure_open(destination, "xb") as output:
            output.write(header)
            while chunk := input_file.read(CHUNK_BYTES):
                output.write(encryptor.update(chunk))
            output.write(encryptor.finalize())
            output.write(encryptor.tag)

    def export(self, scope: BackupScope, password: str) -> BackupArtifact:
        if scope not in {"keys", "full"}:
            raise BackupError("备份范围必须是 keys 或 full")
        self.validate_password(password)
        database_size = self.db.size_bytes()
        self.ensure_free_space(max(16 * 1024**2, database_size * 2))
        temporary = self.temporary_directory()
        logical = temporary / "logical.sqlite3"
        compressed = temporary / "logical.sqlite3.gz"
        encrypted = temporary / "backup.ifbackup"
        try:
            self._create_logical_database(logical, scope)
            self._compress(logical, compressed)
            logical.unlink(missing_ok=True)
            self._encrypt(compressed, encrypted, password)
            compressed.unlink(missing_ok=True)
            stamp = datetime.now().astimezone().strftime("%Y%m%d-%H%M%S")
            return BackupArtifact(encrypted, f"imagefind-backup-{stamp}-{scope}.ifbackup", scope, temporary)
        except BackupStorageError:
            shutil.rmtree(temporary, ignore_errors=True)
            raise
        except OSError as exc:
            shutil.rmtree(temporary, ignore_errors=True)
            raise BackupStorageError("备份临时空间不足或无法写入") from exc
        except Exception:
            shutil.rmtree(temporary, ignore_errors=True)
            raise

    @property
    def exports_dir(self) -> Path:
        return self.settings.data_dir / "backups"

    def queue_export(self, scope: BackupScope, password: str) -> dict:
        self.validate_password(password)
        if scope not in {"keys", "full"}:
            raise BackupError("备份范围必须是 keys 或 full")
        export_id = str(uuid.uuid4())
        now = datetime.now(UTC)
        secret = self.secrets.encrypt_json({"password": password})
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO backup_exports(id,scope,status,secret_blob,created_at,expires_at) "
                "VALUES(?,?,'queued',?,?,?)",
                (export_id, scope, secret, now.isoformat(), (now + timedelta(days=7)).isoformat()),
            )
            job_id = self.jobs.enqueue(
                "backup_export",
                {"backup_id": export_id},
                dedupe_key=f"backup-export:{export_id}",
                connection=conn,
            )
        return {"id": export_id, "job_id": job_id, "status": "queued", "scope": scope}

    def run_export(self, job_id: str, export_id: str) -> None:
        with self.db.transaction() as conn:
            row = conn.execute(
                "SELECT scope,secret_blob FROM backup_exports WHERE id=? FOR UPDATE", (export_id,)
            ).fetchone()
            if row is None:
                raise KeyError("备份任务不存在")
            conn.execute("UPDATE backup_exports SET status='running',error=NULL WHERE id=?", (export_id,))
        try:
            password = str(self.secrets.decrypt_json(row["secret_blob"]).get("password") or "")
            self.jobs.update(job_id, 0.05, "正在生成 PostgreSQL 逻辑备份")
            artifact = self.export(row["scope"], password)
            self.exports_dir.mkdir(parents=True, exist_ok=True)
            destination = self.exports_dir / f"{export_id}.ifbackup"
            try:
                shutil.move(str(artifact.path), destination)
            finally:
                artifact.cleanup()
            with self.db.transaction() as conn:
                conn.execute(
                    "UPDATE backup_exports SET status='completed',filename=?,path=?,size_bytes=?,"
                    "secret_blob=NULL,error=NULL,finished_at=? WHERE id=?",
                    (artifact.filename, str(destination), destination.stat().st_size, utcnow(), export_id),
                )
            self.jobs.update(job_id, 1, "备份已生成，可在设置中下载")
        except Exception as exc:
            with self.db.transaction() as conn:
                conn.execute(
                    "UPDATE backup_exports SET status='failed',secret_blob=NULL,error=?,finished_at=? WHERE id=?",
                    (str(exc)[:1000], utcnow(), export_id),
                )
            raise

    def list_exports(self) -> list[dict]:
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT id,scope,status,filename,size_bytes,error,created_at,finished_at,expires_at "
                "FROM backup_exports ORDER BY created_at DESC LIMIT 50"
            ).fetchall()
        return [dict(row) for row in rows]

    def export_file(self, export_id: str) -> tuple[Path, str]:
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT status,path,filename,expires_at FROM backup_exports WHERE id=?", (export_id,)
            ).fetchone()
        if row is None:
            raise KeyError(export_id)
        if row["status"] != "completed" or row["expires_at"] <= utcnow():
            raise BackupError("备份尚未生成或已经过期")
        path = Path(row["path"] or "")
        if not path.is_file() or path.parent.resolve() != self.exports_dir.resolve():
            raise BackupError("备份文件不存在")
        return path, str(row["filename"] or path.name)

    def cleanup_exports(self) -> int:
        now = utcnow()
        with self.db.transaction() as conn:
            rows = conn.execute("DELETE FROM backup_exports WHERE expires_at<? RETURNING path", (now,)).fetchall()
        for row in rows:
            if row["path"]:
                Path(row["path"]).unlink(missing_ok=True)
        return len(rows)

    def _decrypt(self, source: Path, destination: Path, password: str) -> None:
        size = source.stat().st_size
        if size > self.max_upload_bytes:
            raise BackupLimitError("备份文件超过上传上限")
        if size < HEADER.size + TAG_BYTES + 1:
            raise BackupError("备份文件无效、已截断或密码错误")
        with source.open("rb") as input_file:
            header = input_file.read(HEADER.size)
            try:
                magic, version, memory, time_cost, parallelism, salt, nonce = HEADER.unpack(header)
            except struct.error as exc:
                raise BackupError("备份文件无效、已截断或密码错误") from exc
            if magic != BACKUP_MAGIC:
                raise BackupError("不是有效的 ImageFind 备份文件")
            if version != BACKUP_FORMAT_VERSION:
                raise BackupError("备份格式版本不受支持")
            if (memory, time_cost, parallelism) != (KDF_MEMORY_KIB, KDF_TIME_COST, KDF_PARALLELISM):
                raise BackupError("备份 KDF 参数无效或不受支持")
            input_file.seek(-TAG_BYTES, os.SEEK_END)
            tag = input_file.read(TAG_BYTES)
            ciphertext_bytes = size - HEADER.size - TAG_BYTES
            input_file.seek(HEADER.size)
            key = self._derive_key(password, salt, memory, time_cost, parallelism)
            decryptor = Cipher(algorithms.AES(key), modes.GCM(nonce, tag)).decryptor()
            decryptor.authenticate_additional_data(header)
            try:
                with self.secure_open(destination, "xb") as output:
                    remaining = ciphertext_bytes
                    while remaining:
                        chunk = input_file.read(min(CHUNK_BYTES, remaining))
                        if not chunk:
                            raise BackupError("备份文件无效、已截断或密码错误")
                        remaining -= len(chunk)
                        output.write(decryptor.update(chunk))
                    output.write(decryptor.finalize())
            except (InvalidTag, ValueError) as exc:
                destination.unlink(missing_ok=True)
                raise BackupError("备份文件无效、已被篡改或密码错误") from exc

    def _decompress(self, source: Path, destination: Path) -> None:
        total = 0
        try:
            with gzip.open(source, "rb") as input_file, self.secure_open(destination, "xb") as output:
                while chunk := input_file.read(CHUNK_BYTES):
                    total += len(chunk)
                    if total > self.max_extract_bytes:
                        raise BackupLimitError("备份解压后超过安全上限")
                    if total == len(chunk) or total % (32 * CHUNK_BYTES) < CHUNK_BYTES:
                        self.ensure_free_space(len(chunk), destination.parent)
                    output.write(chunk)
        except BackupLimitError:
            destination.unlink(missing_ok=True)
            raise
        except (gzip.BadGzipFile, EOFError, OSError) as exc:
            destination.unlink(missing_ok=True)
            if isinstance(exc, BackupStorageError):
                raise
            if isinstance(exc, OSError) and exc.errno in {errno.ENOSPC, errno.EDQUOT, errno.EACCES}:
                raise BackupStorageError("备份临时空间不足或无法写入") from exc
            raise BackupError("备份压缩数据无效或已损坏") from exc

    @staticmethod
    def _parse_json_object(raw: str, label: str) -> dict:
        try:
            value = json.loads(raw)
        except (TypeError, json.JSONDecodeError) as exc:
            raise BackupError(f"备份中的{label}不是有效 JSON") from exc
        if not isinstance(value, dict):
            raise BackupError(f"备份中的{label}必须是对象")
        return value

    @staticmethod
    def _validate_source(row: sqlite3.Row) -> None:
        config = BackupService._parse_json_object(row["config_json"], "来源配置")
        secrets = BackupService._parse_json_object(row["secrets_json"], "来源凭据")
        if not row["id"] or len(row["id"]) > 200 or not row["name"] or len(row["name"]) > 500:
            raise BackupError("备份中的来源标识或名称无效")
        if row["kind"] == "local":
            if not isinstance(config.get("path"), str) or not config["path"] or len(config["path"]) > 4096:
                raise BackupError("备份中的本地来源路径无效")
            if secrets:
                raise BackupError("备份中的本地来源不应包含凭据")
            return
        base_url = config.get("base_url")
        if not isinstance(base_url, str) or len(base_url) > 4096:
            raise BackupError("备份中的远程来源地址无效")
        parsed = urlparse(base_url)
        if parsed.scheme not in {"http", "https"} or not parsed.netloc:
            raise BackupError("备份中的远程来源地址无效")
        if not isinstance(secrets.get("password"), str):
            raise BackupError("备份中的远程来源缺少登录密码")
        if config.get("driver") == "alist" and config.get("mode") == "encrypted":
            if not all(isinstance(secrets.get(key), str) and secrets[key] for key in ("crypt_password", "crypt_salt")):
                raise BackupError("备份中的 AList 加密密钥不完整")

    def _validate_logical_database(self, path: Path) -> tuple[sqlite3.Connection, dict, dict[str, int]]:
        try:
            connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
            connection.row_factory = sqlite3.Row
            connection.execute("PRAGMA foreign_keys=ON")
            integrity = connection.execute("PRAGMA integrity_check").fetchone()
            if not integrity or integrity[0] != "ok":
                raise BackupError("备份逻辑数据库完整性校验失败")
            tables = {
                row[0]
                for row in connection.execute(
                    "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"
                )
            }
            if "manifest" not in tables:
                raise BackupError("备份逻辑 schema 不受支持")
            manifest_row = connection.execute("SELECT * FROM manifest WHERE id=1").fetchone()
            if not manifest_row or connection.execute("SELECT count(*) FROM manifest").fetchone()[0] != 1:
                raise BackupError("备份清单缺失或无效")
            manifest = dict(manifest_row)
            if manifest["format_version"] != BACKUP_FORMAT_VERSION:
                raise BackupError("备份格式版本不受支持")
            expected_columns = LOGICAL_COLUMNS_BY_VERSION.get(manifest["logical_schema_version"])
            if expected_columns is None:
                raise BackupError("备份逻辑 schema 版本不受支持")
            if tables != set(expected_columns):
                raise BackupError("备份逻辑 schema 不受支持")
            for table, expected in expected_columns.items():
                actual = tuple(row[1] for row in connection.execute(f"PRAGMA table_info({table})"))
                if actual != expected:
                    raise BackupError("备份逻辑 schema 不受支持")
            foreign_keys = connection.execute("PRAGMA foreign_key_check").fetchone()
            if foreign_keys:
                raise BackupError("备份中的数据关系不完整")
            if manifest["scope"] not in {"keys", "full"}:
                raise BackupError("备份范围无效")
            try:
                datetime.fromisoformat(manifest["created_at"])
                declared_counts = json.loads(manifest["counts_json"])
            except (TypeError, ValueError, json.JSONDecodeError) as exc:
                raise BackupError("备份清单无效") from exc
            counted_tables = tuple(name for name in expected_columns if name != "manifest")
            full_tables = tuple(name for name in FULL_TABLES if name in expected_columns)
            if not isinstance(declared_counts, dict) or set(declared_counts) != set(counted_tables):
                raise BackupError("备份数据计数清单无效")
            actual_counts = {
                table: int(connection.execute(f"SELECT count(*) FROM {table}").fetchone()[0])
                for table in counted_tables
            }
            invalid_count = any(
                type(declared_counts.get(table)) is not int or declared_counts[table] < 0 for table in counted_tables
            )
            if invalid_count:
                raise BackupError("备份数据计数清单无效")
            if declared_counts != actual_counts:
                raise BackupError("备份数据计数不匹配")
            if manifest["scope"] == "keys" and any(actual_counts[table] for table in full_tables):
                raise BackupError("仅密钥备份包含了不允许的用户元数据")
            for row in connection.execute("SELECT * FROM sources"):
                self._validate_source(row)
            for row in connection.execute("SELECT aliases_json FROM actors"):
                if not isinstance(json.loads(row["aliases_json"]), list):
                    raise BackupError("备份中的演员别名无效")
            for row in connection.execute("SELECT match_terms_json FROM tags"):
                if not isinstance(json.loads(row["match_terms_json"]), list):
                    raise BackupError("备份中的标签匹配词无效")
            if manifest["logical_schema_version"] >= 4:
                for row in connection.execute("SELECT source_key,display_name,deleted_at FROM video_tombstones"):
                    if (
                        not row["source_key"]
                        or len(row["source_key"]) > 4096
                        or not row["display_name"]
                        or len(row["display_name"]) > 1024
                    ):
                        raise BackupError("备份中的已删除视频标记无效")
                    try:
                        datetime.fromisoformat(row["deleted_at"])
                    except (TypeError, ValueError) as exc:
                        raise BackupError("备份中的已删除视频时间无效") from exc
            for row in connection.execute("SELECT key,value FROM settings"):
                if row["key"] in {"preferences"} and not isinstance(json.loads(row["value"]), dict):
                    raise BackupError("备份中的偏好设置无效")
                if row["key"] in {"model_hf_endpoint", "pip_index_url", "pytorch_index_url"}:
                    endpoint = json.loads(row["value"])
                    parsed = urlparse(endpoint) if isinstance(endpoint, str) and endpoint else None
                    if row["key"] == "pytorch_index_url" and endpoint == "":
                        continue
                    if (
                        parsed is None
                        or parsed.scheme not in {"http", "https"}
                        or not parsed.hostname
                        or parsed.username
                        or parsed.password
                        or parsed.query
                        or parsed.fragment
                    ):
                        raise BackupError("备份中的模型镜像地址无效")
                if row["key"] == "profile_nickname":
                    nickname = json.loads(row["value"])
                    if not isinstance(nickname, str) or not 1 <= len(nickname.strip()) <= 60:
                        raise BackupError("备份中的管理员昵称无效")
            return connection, manifest, actual_counts
        except (sqlite3.DatabaseError, json.JSONDecodeError) as exc:
            if "connection" in locals():
                connection.close()
            raise BackupError("备份逻辑数据库无效或已损坏") from exc
        except Exception:
            if "connection" in locals():
                connection.close()
            raise

    def _restore_rows(
        self,
        source: sqlite3.Connection,
        scope: BackupScope,
        logical_schema_version: int,
    ) -> tuple[list[str], list[str]]:
        source_rows = source.execute("SELECT * FROM sources ORDER BY created_at,id").fetchall()
        encrypted_secrets: dict[str, str | None] = {}
        warnings: list[str] = []
        for row in source_rows:
            secret = self._parse_json_object(row["secrets_json"], "来源凭据")
            encrypted_secrets[row["id"]] = self.secrets.encrypt_json(secret) if secret else None
            config = self._parse_json_object(row["config_json"], "来源配置")
            if row["kind"] == "local" and not Path(config["path"]).is_dir():
                warnings.append(f"本地来源“{row['name']}”路径暂不可用，将在路径恢复后重新扫描")
            elif row["kind"] == "webdav" and row["enabled"]:
                warnings.append(f"远程来源“{row['name']}”已恢复，连接状态将在后台扫描中验证；暂时离线不影响本次恢复")

        with self.db.transaction() as destination:
            blockers = {name: value for name, value in self._blocking_counts(destination).items() if value}
            if blockers:
                raise BackupNotEmptyError(blockers)
            if scope == "full":
                destination.execute("DELETE FROM tag_groups WHERE id<>?", (DEFAULT_TAG_GROUP_ID,))
            for row in source_rows:
                destination.execute(
                    "INSERT INTO sources(id,kind,name,config_json,secret_blob,enabled,status,last_scan_at,last_error,"
                    "created_at,updated_at) VALUES(?,?,?,?,?,?,'idle',NULL,NULL,?,?)",
                    (
                        row["id"],
                        row["kind"],
                        row["name"],
                        row["config_json"],
                        encrypted_secrets[row["id"]],
                        row["enabled"],
                        row["created_at"],
                        row["updated_at"],
                    ),
                )
            if scope == "full":
                for row in source.execute("SELECT * FROM tag_groups ORDER BY sort_order,name,id"):
                    destination.execute(
                        "INSERT INTO tag_groups(id,name,selection_mode,sort_order,created_at,updated_at) "
                        "VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,"
                        "selection_mode=excluded.selection_mode,sort_order=excluded.sort_order,"
                        "created_at=excluded.created_at,updated_at=excluded.updated_at",
                        tuple(row),
                    )
                self._insert_rows(source, destination, "tags")
                self._insert_rows(source, destination, "actors")
                now = utcnow()
                for row in source.execute("SELECT * FROM videos ORDER BY created_at,id"):
                    content_sha256 = row["content_sha256"] if logical_schema_version >= 6 else None
                    content_fingerprint = row["content_fingerprint"] if logical_schema_version >= 6 else None
                    destination.execute(
                        "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,modified_at,etag,"
                        "fingerprint,duration_ms,width,height,codec,container,status,available,indexed_fingerprint,"
                        "basic_fingerprint,visual_model_version,ocr_model_version,faces_model_version,error,"
                        "seen_scan_id,content_sha256,content_fingerprint,created_at,updated_at) "
                        "VALUES(?,?,?,?,?,0,NULL,NULL,?,NULL,NULL,NULL,NULL,NULL,'pending',0,NULL,NULL,NULL,NULL,NULL,"
                        "NULL,NULL,?,?,?,?)",
                        (
                            row["id"],
                            row["source_id"],
                            row["source_key"],
                            row["display_name"],
                            "",
                            f"restored:{row['id']}",
                            content_sha256,
                            content_fingerprint,
                            row["created_at"],
                            now,
                        ),
                    )
                self._insert_rows(source, destination, "video_metadata")
                if logical_schema_version >= 2:
                    self._insert_rows(source, destination, "collections")
                    self._insert_rows(source, destination, "collection_videos")
                    if logical_schema_version >= 5:
                        self._insert_collection_items(source, destination)
                else:
                    Database._migrate_collections_v8(destination)
                Database._migrate_collection_items_v14(destination)
                self._insert_rows(source, destination, "video_actors")
                self._insert_rows(source, destination, "video_tags")
                if logical_schema_version < 8:
                    destination.executemany(
                        "INSERT INTO video_state(video_id,liked,favorited,progress_ms,completed,"
                        "last_played_at,updated_at,favorited_at) VALUES(?,?,?,?,?,?,?,?)",
                        (
                            tuple(row) + (row["updated_at"] if row["favorited"] else None,)
                            for row in source.execute(
                                "SELECT video_id,liked,favorited,progress_ms,completed,last_played_at,"
                                "updated_at FROM video_state"
                            )
                        ),
                    )
                else:
                    self._insert_rows(source, destination, "video_state")
                if logical_schema_version >= 3:
                    self._insert_rows(source, destination, "collection_tags")
                    self._insert_rows(source, destination, "video_markers")
                if logical_schema_version >= 4:
                    self._insert_rows(source, destination, "video_tombstones")
                if logical_schema_version >= 7:
                    from .covers import CoverService

                    cover_root = self.settings.covers_dir
                    cover_root.mkdir(parents=True, exist_ok=True)
                    for row in source.execute("SELECT * FROM video_covers"):
                        version = uuid.uuid4().hex
                        path = cover_root / f"{version}.webp"
                        path.write_bytes(CoverService.normalize(bytes(row["image_blob"])))
                        destination.execute(
                            "INSERT INTO video_covers(video_id,path,version) VALUES(?,?,?)",
                            (row["video_id"], str(path), version),
                        )
                if logical_schema_version >= 9:
                    from .covers import CoverService
                    for row in source.execute('SELECT * FROM collection_covers'):
                        version = uuid.uuid4().hex
                        path = self.settings.covers_dir / f'{version}.webp'
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_bytes(CoverService.normalize(bytes(row['image_blob'])))
                        destination.execute(
                            'INSERT INTO collection_covers(target_id,collection_id,group_id,path,version) '
                            'VALUES(?,?,?,?,?)',
                            (row['target_id'], row['collection_id'], row['group_id'], str(path), version),
                        )
                for row in source.execute("SELECT * FROM settings ORDER BY key"):
                    if row["key"] in {"speech_config", "storage_paths", "storage_target_root", "storage_migration"}:
                        # Older backups still carry the retired speech settings
                        # row; restoring it would resurrect a key the current
                        # release no longer reads or writes.
                        continue
                    destination.execute(
                        "INSERT INTO settings(key,value,updated_at) VALUES(?,?,?) "
                        "ON CONFLICT(key) DO UPDATE SET value=excluded.value,updated_at=excluded.updated_at",
                        tuple(row),
                    )
        enabled = [row["id"] for row in source_rows if row["enabled"]]
        return enabled, warnings

    @staticmethod
    def _insert_rows(source: sqlite3.Connection, destination: sqlite3.Connection, table: str) -> None:
        columns = LOGICAL_COLUMNS[table]
        placeholders = ",".join("?" for _ in columns)
        destination.executemany(
            f"INSERT INTO {table}({','.join(columns)}) VALUES({placeholders})",
            (tuple(row) for row in source.execute(f"SELECT {','.join(columns)} FROM {table}")),
        )

    @staticmethod
    def _insert_collection_items(source: sqlite3.Connection, destination: Connection) -> None:
        columns = LOGICAL_COLUMNS["collection_items"]
        placeholders = ",".join("?" for _ in columns)
        rows = source.execute(
            "WITH RECURSIVE item_tree AS ("
            "SELECT id,collection_id,parent_id,kind,name,video_id,position,created_at,updated_at,0 AS depth "
            "FROM collection_items WHERE parent_id IS NULL UNION ALL "
            "SELECT child.id,child.collection_id,child.parent_id,child.kind,child.name,child.video_id,"
            "child.position,child.created_at,child.updated_at,parent.depth+1 "
            "FROM collection_items child JOIN item_tree parent ON child.parent_id=parent.id) "
            "SELECT id,collection_id,parent_id,kind,name,video_id,position,created_at,updated_at "
            "FROM item_tree ORDER BY collection_id,depth,position,created_at,id"
        )
        destination.executemany(
            f"INSERT INTO collection_items({','.join(columns)}) VALUES({placeholders})",
            (tuple(row) for row in rows),
        )

    def restore(self, encrypted_path: Path, password: str, confirmed: bool) -> dict:
        if not confirmed:
            raise BackupError("请确认仅在空系统中恢复，并确认不会导入旧管理员")
        self.validate_password(password)
        status = self.status()
        if not status["empty"]:
            raise BackupNotEmptyError(status["blockers"])
        size = encrypted_path.stat().st_size
        if size > self.max_upload_bytes:
            raise BackupLimitError("备份文件超过上传上限")
        self.ensure_free_space(max(16 * 1024**2, size * 2))
        temporary = self.temporary_directory()
        compressed = temporary / "payload.sqlite3.gz"
        logical = temporary / "logical.sqlite3"
        connection: sqlite3.Connection | None = None
        try:
            self._decrypt(encrypted_path, compressed, password)
            self._decompress(compressed, logical)
            compressed.unlink(missing_ok=True)
            connection, manifest, counts = self._validate_logical_database(logical)
            enabled_sources, warnings = self._restore_rows(
                connection,
                manifest["scope"],
                manifest["logical_schema_version"],
            )
            endpoint = self.db.setting("model_hf_endpoint", self.settings.model_hf_endpoint)
            if isinstance(endpoint, str) and endpoint:
                self.settings.model_hf_endpoint = endpoint
            pip_index = self.db.setting("pip_index_url", self.settings.pip_index_url)
            if isinstance(pip_index, str) and pip_index:
                self.settings.pip_index_url = pip_index
            pytorch_index = self.db.setting("pytorch_index_url", self.settings.pytorch_index_url)
            if isinstance(pytorch_index, str):
                self.settings.pytorch_index_url = pytorch_index
            scan_jobs: list[dict[str, str]] = []
            for source_id in enabled_sources:
                try:
                    job_id = self.jobs.enqueue("scan_source", {"source_id": source_id}, dedupe_key=f"scan:{source_id}")
                    scan_jobs.append({"source_id": source_id, "job_id": job_id})
                except Exception:
                    warnings.append(f"来源 {source_id} 已恢复，但自动扫描任务创建失败，请稍后手动扫描")
            return {
                "scope": manifest["scope"],
                "created_at": manifest["created_at"],
                "source_app_version": manifest["app_version"],
                "counts": counts,
                "scan_jobs": scan_jobs,
                "warnings": warnings,
            }
        except BackupStorageError:
            raise
        except OSError as exc:
            raise BackupStorageError("备份临时空间不足或无法写入") from exc
        finally:
            if connection is not None:
                connection.close()
            shutil.rmtree(temporary, ignore_errors=True)
