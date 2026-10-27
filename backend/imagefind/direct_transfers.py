"""Metadata-only coordination for authenticated device-to-cloud transfers.

Device assertions deliberately live outside videos.content_sha256. Only the
existing full-file server hash pass may promote a hash to server-verified.
"""

from __future__ import annotations

import base64
import hashlib
import json
import posixpath
import secrets
import uuid
from datetime import UTC, datetime, timedelta

import httpx

from .collections import assign_videos
from .database import utcnow
from .remote import AlistClient, crypt_safe_key, safe_relative_path
from .sources import VIDEO_EXTENSIONS
from .transfer_catalog import validate_destination
from .upload_layout import upload_directory


class DirectTransferConflict(ValueError):
    pass


class RegistrationPending(DirectTransferConflict):
    def __init__(self, message: str, code: str):
        super().__init__(message)
        self.code = code
        self.retryable = True


class BindingVerificationError(DirectTransferConflict):
    def __init__(self, message: str, code: str, *, retryable: bool = False):
        super().__init__(message)
        self.code = code
        self.retryable = retryable


SCHEMA = """
CREATE TABLE IF NOT EXISTS direct_transfer_bindings (
    id TEXT PRIMARY KEY, owner TEXT NOT NULL, source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    cloud_root_id TEXT NOT NULL, cloud_account TEXT NOT NULL, challenge TEXT NOT NULL,
    verified INTEGER NOT NULL DEFAULT 0, key_version TEXT NOT NULL, created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS direct_transfer_records (
    id TEXT PRIMARY KEY, owner TEXT NOT NULL, client_id TEXT NOT NULL, source_id TEXT NOT NULL
        REFERENCES sources(id) ON DELETE CASCADE,
    binding_id TEXT NOT NULL REFERENCES direct_transfer_bindings(id) ON DELETE CASCADE,
    plaintext_sha256 TEXT NOT NULL, plaintext_size BIGINT NOT NULL, target_key TEXT NOT NULL,
    physical_key TEXT NOT NULL, key_version TEXT NOT NULL, status TEXT NOT NULL,
    lease_until TEXT NOT NULL, payload_json TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL, UNIQUE(owner,client_id)
);
CREATE INDEX IF NOT EXISTS direct_transfer_hash ON direct_transfer_records(source_id,plaintext_sha256,plaintext_size);
"""


def ciphertext_size(size: int) -> int:
    return 32 + size + 16 * ((size + 65535) // 65536)


def digest(value: str) -> str:
    value = value.lower()
    if len(value) != 64 or any(c not in "0123456789abcdef" for c in value):
        raise ValueError("SHA-256 格式无效")
    return value


class DirectTransfers:
    def __init__(self, app):
        self.app = app
        with app.db.transaction() as conn:
            conn.executescript(SCHEMA)

    def source(self, source_id):
        source = self.app.storage.require_writable(source_id)
        if source["config"].get("driver") != "alist":
            raise ValueError("直传仅支持已配置的 OpenList/AList 网盘数据源")
        if source["config"].get("mode") not in {"encrypted", "direct"}:
            raise ValueError("数据源模式不支持直传")
        if not source.get("enabled", True):
            raise ValueError("数据源已停用")
        return source

    @staticmethod
    def root(source):
        config = source["config"]
        return safe_relative_path(config.get("openlist_target_path") or config.get("root_path") or "")

    def client(self, source):
        c = source["config"]
        return AlistClient(
            c["base_url"],
            c.get("username", ""),
            source["secrets"].get("password", ""),
            verify_tls=c.get("verify_tls", True),
            timeout=30,
        )

    def config(self, source_id, *, include_key=True):
        source = self.source(source_id)
        encrypted = source["config"].get("mode") == "encrypted"
        key = (
            self.app.sources.rclone.crypt_key_material(
                source["secrets"]["crypt_password"], source["secrets"]["crypt_salt"]
            )
            if encrypted
            else b""
        )
        identity = json.dumps(
            {
                "source": source_id,
                "root": self.root(source),
                "base_url": source["config"].get("base_url"),
                "mode": source["config"].get("mode"),
            },
            sort_keys=True,
        ).encode()
        version = hashlib.sha256(key + identity).hexdigest()[:32]
        return {
            "source_id": source_id,
            "name": source["name"],
            "physical_root": self.root(source),
            "encoding": "rclone-crypt-v1" if encrypted else "identity",
            "key_version": version,
            "crypt": {
                "data_key_b64": base64.b64encode(key[:32]).decode(),
                "name_key_b64": base64.b64encode(key[32:64]).decode(),
                "name_tweak_b64": base64.b64encode(key[64:80]).decode(),
                "header_bytes": 32,
                "plaintext_chunk_bytes": 65536,
                "ciphertext_overhead_bytes": 16,
            }
            if encrypted and include_key
            else None,
        }

    def libraries(self):
        result = []
        for source in self.app.sources.list_sources():
            try:
                result.append(self.config(source["id"], include_key=False))
            except (ValueError, PermissionError, KeyError):
                continue
        return result

    def binding(self, binding_id, owner):
        with self.app.db.read() as conn:
            row = conn.execute(
                "SELECT * FROM direct_transfer_bindings WHERE id=? AND owner=?", (binding_id, owner)
            ).fetchone()
        if not row:
            raise KeyError("目录绑定不存在")
        return dict(row)

    def challenge(self, owner, source_id, cloud_root_id, cloud_account):
        config = self.config(source_id, include_key=False)
        binding_id = str(uuid.uuid4())
        proof = secrets.token_hex(32)
        with self.app.db.transaction() as conn:
            conn.execute(
                "INSERT INTO direct_transfer_bindings "
                "(id,owner,source_id,cloud_root_id,cloud_account,challenge,key_version,created_at) "
                "VALUES(?,?,?,?,?,?,?,?)",
                (binding_id, owner, source_id, cloud_root_id, cloud_account, proof, config["key_version"], utcnow()),
            )
        return {"binding_id": binding_id, "probe_name": f".imagefind-bind-{binding_id}", "probe_content": proof}

    def verify_binding(self, binding_id, owner):
        binding = self.binding(binding_id, owner)
        if binding["verified"]:
            return {"verified": True, "binding_id": binding_id}
        if datetime.now(UTC) - datetime.fromisoformat(binding["created_at"]) > timedelta(hours=1):
            raise BindingVerificationError("目录验证已过期，请重新绑定", "binding_expired")
        source = self.source(binding["source_id"])
        client = self.client(source)
        try:
            path = posixpath.join(self.root(source), f".imagefind-bind-{binding_id}")
            client.refresh_directory(self.root(source))
            info = client.object_info(path, refresh=True)
            if not info:
                raise BindingVerificationError(
                    "尚未发现验证文件，正在等待网盘同步；请确认网盘目录与媒体库目标目录一致",
                    "proof_pending",
                    retryable=True,
                )
            try:
                size = int(info.get("size", -1))
            except (TypeError, ValueError):
                size = -1
            if info.get("is_dir") or size != len(binding["challenge"]):
                raise BindingVerificationError("验证文件大小错误，请重新绑定", "proof_size_mismatch")
            access = client.raw_access(path)
            with httpx.stream(
                "GET", access["url"], headers=access.get("headers", {}), follow_redirects=True, timeout=20
            ) as response:
                response.raise_for_status()
                content = bytearray()
                for chunk in response.iter_bytes(128):
                    content.extend(chunk)
                    if len(content) > 64:
                        raise BindingVerificationError("验证文件内容无效，请重新绑定", "proof_content_mismatch")
            if not secrets.compare_digest(bytes(content), binding["challenge"].encode()):
                raise BindingVerificationError("验证文件内容不匹配，请重新绑定", "proof_content_mismatch")
        finally:
            client.close()
        with self.app.db.transaction() as conn:
            conn.execute("UPDATE direct_transfer_bindings SET verified=1 WHERE id=?", (binding_id,))
        return {"verified": True, "binding_id": binding_id}

    def encode(self, source_id, key):
        key = safe_relative_path(key, allow_empty=False)
        source = self.source(source_id)
        if source["config"].get("mode") == "encrypted":
            return self.app.sources.rclone.encode_crypt_path(source, crypt_safe_key(key))
        return key

    def duplicate(self, source_id, size, sha):
        # Existing server-verified hashes retain their existing object checks.
        key = self.app.storage.matching_content_key(source_id, "", "", size_bytes=size, content_sha256=sha)
        if key:
            return {"target_key": key, "hash_origin": "server_verified"}
        with self.app.db.read() as conn:
            rows = conn.execute(
                "SELECT * FROM direct_transfer_records WHERE source_id=? "
                "AND plaintext_sha256=? AND plaintext_size=? AND status='registered' "
                "ORDER BY created_at",
                (source_id, sha, size),
            ).fetchall()
        for row in rows:
            payload = json.loads(row["payload_json"])
            if row["key_version"] != self.config(source_id, include_key=False)["key_version"]:
                continue
            try:
                observed = self.observe(source_id, row["target_key"], row["physical_key"], size)
            except (KeyError, ValueError, RuntimeError, OSError):
                continue
            if observed.get("version_evidence", True) and observed == payload.get("observed"):
                return {"target_key": row["target_key"], "hash_origin": "authenticated_device"}
        return None

    def prepare(self, owner, body):
        binding = self.binding(body["binding_id"], owner)
        if not binding["verified"] or binding["source_id"] != body["source_id"]:
            raise ValueError("请先验证目标库目录")
        version = self.config(body["source_id"], include_key=False)["key_version"]
        if binding["key_version"] != version:
            raise DirectTransferConflict("库密钥或根目录已变化，请重新绑定")
        sha = digest(body["plaintext_sha256"])
        size = body["plaintext_size"]
        name = safe_relative_path(body["filename"], allow_empty=False)
        if "/" in name or posixpath.splitext(name)[1].lower() not in VIDEO_EXTENSIONS or size <= 0:
            raise ValueError("请选择非空的受支持视频文件")
        directory = safe_relative_path(body.get("directory", ""))
        destination = {"collection_id": body.get("collection_id"), "parent_id": body.get("collection_parent_id")}
        with self.app.db.read() as conn:
            validate_destination(conn, destination["collection_id"], destination["parent_id"])
        with self.app.db.read() as conn:
            old = conn.execute(
                "SELECT * FROM direct_transfer_records WHERE owner=? AND client_id=?", (owner, body["client_id"])
            ).fetchone()
        if old:
            expected = (body["source_id"], body["binding_id"], sha, size)
            if (old["source_id"], old["binding_id"], old["plaintext_sha256"], old["plaintext_size"]) != expected:
                raise DirectTransferConflict("幂等标识已用于其他文件")
            return self.status(old["id"], owner)
        now = utcnow()
        directory = upload_directory(directory, now, sha)
        duplicate = self.duplicate(body["source_id"], size, sha)
        if duplicate:
            with self.app.db.transaction() as conn:
                video = conn.execute(
                    "SELECT id FROM videos WHERE source_id=? AND source_key=? AND available=1",
                    (body["source_id"], duplicate["target_key"]),
                ).fetchone()
                if video and destination["collection_id"]:
                    assign_videos(
                        conn,
                        destination["collection_id"],
                        [video["id"]],
                        parent_id=destination["parent_id"],
                        append=True,
                        move_existing=True,
                    )
            if destination["collection_id"]:
                duplicate_id = str(uuid.uuid4())
                with self.app.db.transaction() as conn:
                    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("direct:" + body["source_id"],))
                    conn.execute(
                        "INSERT INTO direct_transfer_records(id,owner,client_id,source_id,binding_id,"
                        "plaintext_sha256,plaintext_size,target_key,physical_key,key_version,status,"
                        "lease_until,payload_json,created_at,updated_at) "
                        "VALUES(?,?,?,?,?,?,?,?,?,?,'registered',?,?,?,?) ON CONFLICT(owner,client_id) DO NOTHING",
                        (
                            duplicate_id,
                            owner,
                            body["client_id"],
                            body["source_id"],
                            body["binding_id"],
                            sha,
                            size,
                            duplicate["target_key"],
                            self.encode(body["source_id"], duplicate["target_key"]),
                            version,
                            now,
                            json.dumps({"destination": destination, "deduplicated": True}),
                            now,
                            now,
                        ),
                    )
                    saved = conn.execute(
                        "SELECT id FROM direct_transfer_records WHERE owner=? AND client_id=?",
                        (owner, body["client_id"]),
                    ).fetchone()
                self.ensure_scan(saved["id"], owner)
                return {"status": "deduplicated", **duplicate, "registration_id": saved["id"]}
            if not video:
                self.app.jobs.enqueue(
                    "refresh_path",
                    {
                        "source_id": body["source_id"],
                        "key": duplicate["target_key"],
                        "transfer_destination": destination,
                    },
                    dedupe_key=f"direct-duplicate:{body['client_id']}",
                )
            return {"status": "deduplicated", **duplicate}
        until = (datetime.now(UTC) + timedelta(hours=1)).isoformat()
        task_id = str(uuid.uuid4())
        # This lock serializes both content claims and destination reservations.
        with self.app.db.transaction() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("direct:" + body["source_id"],))
            pending = conn.execute(
                "SELECT id,lease_until FROM direct_transfer_records WHERE source_id=? "
                "AND plaintext_sha256=? AND plaintext_size=? AND status='reserved' "
                "AND lease_until>?",
                (body["source_id"], sha, size, now),
            ).fetchone()
            if pending:
                return {"status": "waiting_duplicate", "retry_after": 30}
            target = self.app.storage.resolve_target_key(body["source_id"], directory, name, "rename")
            # Keep name collisions reversible and never let the cloud rename ciphertext.
            stem, ext = posixpath.splitext(name)
            number = 1
            while conn.execute(
                "SELECT 1 FROM direct_transfer_records WHERE source_id=? AND target_key=? "
                "AND status='reserved' AND lease_until>?",
                (body["source_id"], target, now),
            ).fetchone():
                target = posixpath.join(directory, f"{stem} ({number}){ext}")
                number += 1
            target = (
                crypt_safe_key(target) if self.source(body["source_id"])["config"]["mode"] == "encrypted" else target
            )
            physical = self.encode(body["source_id"], target)
            conn.execute(
                "INSERT INTO direct_transfer_records "
                "(id,owner,client_id,source_id,binding_id,plaintext_sha256,plaintext_size,target_key,"
                "physical_key,key_version,status,lease_until,created_at,updated_at) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,'reserved',?,?,?)",
                (
                    task_id,
                    owner,
                    body["client_id"],
                    body["source_id"],
                    body["binding_id"],
                    sha,
                    size,
                    target,
                    physical,
                    version,
                    until,
                    now,
                    now,
                ),
            )
            conn.execute(
                "UPDATE direct_transfer_records SET payload_json=? WHERE id=?",
                (json.dumps({"destination": destination}), task_id),
            )
        return self.status(task_id, owner)

    def row(self, task_id, owner):
        with self.app.db.read() as conn:
            row = conn.execute(
                "SELECT * FROM direct_transfer_records WHERE id=? AND owner=?", (task_id, owner)
            ).fetchone()
        if not row:
            raise KeyError("直传记录不存在")
        return dict(row)

    def status(self, task_id, owner):
        row = self.row(task_id, owner)
        payload = json.loads(row["payload_json"])
        result = {k: row[k] for k in ("id", "status", "target_key", "physical_key", "key_version", "lease_until")}
        result["plaintext_size"] = row["plaintext_size"]
        result["ciphertext_size"] = (
            ciphertext_size(row["plaintext_size"])
            if self.source(row["source_id"])["config"]["mode"] == "encrypted"
            else row["plaintext_size"]
        )
        result["hash_origin"] = "authenticated_device"
        if payload.get("deduplicated"):
            result["status"] = "deduplicated"
            result["registration_id"] = row["id"]
        result["job_id"] = payload.get("job_id")
        with self.app.db.read() as conn:
            video = conn.execute(
                "SELECT id,status FROM videos WHERE source_id=? AND source_key=? AND available=1",
                (row["source_id"], row["target_key"]),
            ).fetchone()
        if video:
            result["video_id"] = video["id"]
            result["media_status"] = video["status"]
            destination = payload.get("destination") or {}
            if row["status"] == "registered" and destination.get("detach_all"):
                with self.app.db.transaction() as conn:
                    assign_videos(conn, None, [video["id"]])
                result["organization_status"] = "completed"
            if row["status"] == "registered" and destination.get("collection_id"):
                try:
                    with self.app.db.transaction() as conn:
                        validate_destination(conn, destination["collection_id"], destination.get("parent_id"))
                        assign_videos(
                            conn,
                            destination["collection_id"],
                            [video["id"]],
                            parent_id=destination.get("parent_id"),
                            append=True,
                            move_existing=True,
                        )
                    result["organization_status"] = "completed"
                except (ValueError, LookupError):
                    result["organization_status"] = "needs_destination"
                    result["organization_error"] = "目标合集或分组已删除，请重新选择归属"
        return result

    def heartbeat(self, task_id, owner):
        row = self.row(task_id, owner)
        if row["status"] != "reserved":
            return self.status(task_id, owner)
        until = (datetime.now(UTC) + timedelta(hours=1)).isoformat()
        with self.app.db.transaction() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("direct:" + row["source_id"],))
            other = conn.execute(
                "SELECT id FROM direct_transfer_records WHERE source_id=? AND status='reserved' "
                "AND lease_until>? AND id<>? AND (target_key=? OR "
                "(plaintext_sha256=? AND plaintext_size=?))",
                (
                    row["source_id"],
                    utcnow(),
                    task_id,
                    row["target_key"],
                    row["plaintext_sha256"],
                    row["plaintext_size"],
                ),
            ).fetchone()
            if other:
                raise DirectTransferConflict("任务占用已过期且被其他任务接续，请重新查重")
            conn.execute(
                "UPDATE direct_transfer_records SET lease_until=?,updated_at=? WHERE id=?", (until, utcnow(), task_id)
            )
        return self.status(task_id, owner)

    def observe(self, source_id, target_key, physical_key, plain_size):
        source = self.source(source_id)
        client = self.client(source)
        try:
            # fs/get may use the provider's directory cache even with refresh=True.
            # Walk from the verified root: newly created encrypted parents can be
            # absent from a cached ancestor as well as the final directory.
            parent = self.root(source)
            client.refresh_directory(parent)
            for part in physical_key.split("/")[:-1]:
                parent = posixpath.join(parent, part)
                if not client.object_info(parent, refresh=True):
                    raise RegistrationPending("等待云盘同步目标目录，请稍后重试登记", "directory_pending")
                client.refresh_directory(parent)
            info = client.object_info(posixpath.join(self.root(source), physical_key), refresh=True)
            expected = ciphertext_size(plain_size) if source["config"]["mode"] == "encrypted" else plain_size
            if not info:
                raise RegistrationPending("等待云盘同步目标文件，请稍后重试登记", "object_pending")
            if bool(info.get("is_dir")):
                raise ValueError("目标路径是目录，无法登记为视频")
            try:
                actual = int(info.get("size", -1))
            except (ValueError, TypeError):
                actual = -1
            if actual != expected:
                raise RegistrationPending(
                    f"目标文件长度不一致（预期 {expected} 字节，实际 {actual} 字节），请稍后重试登记",
                    "size_mismatch",
                )
            # OpenList drivers expose different version fields; preserve all available evidence.
            version = {
                k: info[k] for k in ("size", "modified", "hash_info", "hashinfo", "id") if info.get(k) is not None
            }
        finally:
            client.close()
        connector = self.app.sources.connector(source_id)
        try:
            item = connector.item(target_key)
            if item.size_bytes != plain_size:
                raise ValueError("解密后的文件长度与原视频不一致")
            version["logical_fingerprint"] = item.fingerprint
            version["version_evidence"] = bool(
                item.etag
                or item.modified_at
                or version.get("modified")
                or version.get("hash_info")
                or version.get("hashinfo")
            )
        finally:
            connector.close()
        return version

    def complete(self, task_id, owner, body):
        row = self.row(task_id, owner)
        if row["status"] == "registered":
            return self.ensure_scan(task_id, owner)
        if row["status"] != "reserved":
            raise DirectTransferConflict("任务已取消")
        if row["key_version"] != self.config(row["source_id"], include_key=False)["key_version"]:
            raise DirectTransferConflict("密钥版本已变化，不能登记旧任务")
        cipher_sha = digest(body["ciphertext_sha256"])
        self.heartbeat(task_id, owner)
        if self.source(row["source_id"])["config"]["mode"] == "encrypted":
            # A phone-side write is invisible to rclone's five-minute directory cache.
            self.app.sources.rclone.stop(row["source_id"])
        observed = self.observe(row["source_id"], row["target_key"], row["physical_key"], row["plaintext_size"])
        # Provider checksums are useful evidence, never proof of the claimed plaintext hash.
        hashes = observed.get("hash_info") or observed.get("hashinfo") or {}
        if isinstance(hashes, dict):
            actual = hashes.get("sha256") or hashes.get("SHA256")
            if actual and str(actual).lower() != cipher_sha:
                raise ValueError("网盘密文校验值不匹配")
        with self.app.db.transaction() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("direct:" + row["source_id"],))
            current = conn.execute("SELECT status FROM direct_transfer_records WHERE id=?", (task_id,)).fetchone()
            if current["status"] != "reserved":
                if current["status"] == "registered":
                    return self.status(task_id, owner)
                raise DirectTransferConflict("任务已取消")
            payload = {
                **json.loads(row["payload_json"]),
                "observed": observed,
                "ciphertext_sha256": cipher_sha,
                "cloud_file_id": body["cloud_file_id"],
                "hash_origin": "authenticated_device",
            }
            conn.execute(
                "UPDATE direct_transfer_records SET status='registered',payload_json=?,updated_at=? WHERE id=?",
                (json.dumps(payload), utcnow(), task_id),
            )
        # Repeated completion also repairs an enqueue interrupted by a process crash.
        return self.ensure_scan(task_id, owner)

    def ensure_scan(self, task_id, owner):
        row = self.row(task_id, owner)
        payload = json.loads(row["payload_json"])
        if row["status"] == "registered" and not payload.get("job_id"):
            job = self.app.jobs.enqueue(
                "refresh_path",
                {
                    "source_id": row["source_id"],
                    "key": row["target_key"],
                    "transfer_destination": payload.get("destination"),
                },
                dedupe_key=f"direct-refresh:{task_id}",
            )
            payload["job_id"] = job
            with self.app.db.transaction() as conn:
                conn.execute(
                    "UPDATE direct_transfer_records SET payload_json=?,updated_at=? WHERE id=?",
                    (json.dumps(payload), utcnow(), task_id),
                )
        return self.status(task_id, owner)

    def set_destination(self, task_id, owner, destination):
        row = self.row(task_id, owner)
        with self.app.db.transaction() as conn:
            validate_destination(conn, destination.get("collection_id"), destination.get("parent_id"))
            payload = json.loads(row["payload_json"])
            destination = dict(destination, detach_all=not destination.get("collection_id"))
            payload["destination"] = destination
            conn.execute("UPDATE direct_transfer_records SET payload_json=? WHERE id=?", (json.dumps(payload), task_id))
        return self.status(task_id, owner)

    def cancel(self, task_id, owner):
        row = self.row(task_id, owner)
        if row["status"] == "registered":
            raise DirectTransferConflict("已登记文件请通过文件管理操作删除")
        with self.app.db.transaction() as conn:
            conn.execute(
                "UPDATE direct_transfer_records SET status='cancelled',updated_at=? WHERE id=? AND status='reserved'",
                (utcnow(), task_id),
            )
        return self.status(task_id, owner)
