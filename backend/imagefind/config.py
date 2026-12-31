from __future__ import annotations

import os
import secrets
from functools import lru_cache
from pathlib import Path

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="IMAGEFIND_", extra="ignore")

    data_dir: Path = Path("./data")
    # Logical category roots, loaded before constructing services. Credentials
    # and the PostgreSQL bootstrap path intentionally stay under data_dir.
    storage_paths: dict[str, str] = Field(default_factory=dict)

    def storage_path(self, category: str, default: str) -> Path:
        return Path(self.storage_paths.get(category) or self.data_dir / default)

    @property
    def covers_dir(self) -> Path:
        return self.storage_path("covers", "covers")

    @property
    def upload_recovery_dir(self) -> Path:
        return self.storage_path("upload_recovery", "upload-staging")

    @property
    def rclone_cache_dir(self) -> Path:
        return Path(self.storage_paths.get("rclone_cache") or self.rclone_dir / "cache")

    @property
    def model_downloads_dir(self) -> Path:
        return Path(self.storage_paths.get("model_downloads") or self.data_dir / "downloads")

    frontend_dir: Path | None = None
    host: str = "127.0.0.1"
    port: int = 8765
    # Runtime-only loopback listener used by ffmpeg/ffprobe for remote media.
    # Zero asks the kernel for a free port during normal ImageFind startup.
    internal_media_port: int = Field(default=0, ge=0, le=65535)
    direct_access: bool = True
    gateway_socket: Path | None = None
    gateway_prefix: str = "/app/imagefind"
    gateway_socket_mode: int = 0o600
    public_base_url: str = ""
    cookie_secure: bool = False
    trusted_proxy_ips: str = "127.0.0.1"
    session_days: int = 90
    postgres_conf: Path | None = None
    postgres_enrollment_token_seed: Path | None = None
    ffmpeg_path: str = "ffmpeg"
    ffprobe_path: str = "ffprobe"
    scan_interval_seconds: int = 86400
    job_poll_seconds: float = 1.0
    max_upload_mb: int = 20
    upload_chunk_mb: int = 16
    upload_workers: int = Field(default=4, ge=1, le=64)
    upload_max_inflight: int = Field(default=8, ge=1)
    upload_max_inflight_per_task: int = Field(default=2, ge=1)
    upload_memory_budget_mb: int = Field(default=128, ge=1)
    upload_staging_gb: float = 100.0
    upload_reserve_gb: float = 5.0
    upload_incomplete_days: int = 7
    # 上传历史（failed / cancelled 记录 + 其恢复副本）的保留期。
    # 与 upload_incomplete_days 的区别：后者是"未完成上传的暂存窗口"（清理 staging，
    # 让中断的上传有机会续传）；这里是"已完成/失败历史的归档窗口"，超期即删除记录与副本。
    # 0 = 永不自动清理。
    upload_history_days: int = 30
    # 终态后台任务的保留期（completed / failed / cancelled）。0 = 永不自动清理。
    job_retention_days: int = 30
    upload_failed_hours: int = 72
    trash_retention_days: int = 30
    remote_timeout_seconds: float = 30.0
    remote_cache_gb: float = 10.0
    remote_cache_idle_seconds: int = Field(default=600, ge=60, le=86400)
    remote_cache_partial_hours: int = Field(default=24, ge=1, le=168)
    remote_max_connections: int = 3
    # OpenList owns the actual remote copy.  Keep its task polling bounded so
    # a dead task cannot occupy an ImageFind worker forever.
    openlist_copy_timeout_seconds: int = Field(default=86400, ge=300, le=604800)
    openlist_copy_stall_seconds: int = Field(default=1800, ge=60, le=86400)
    preview_cache_gb: float = 5.0
    preview_window_seconds: int = 180
    visual_image_model: str = "clip-ViT-B-32"
    visual_text_model: str = "clip-ViT-B-32-multilingual-v1"
    face_match_threshold: float = 0.72
    embedding_backend: str = "auto"
    ai_cpu_threads: int = Field(default=1, ge=1, le=8)
    # GPU inference is deliberately bounded on integrated Intel graphics. The
    # resource API persists the selected mode in PostgreSQL and workers pass
    # it explicitly when they are isolated in a child process.
    ai_gpu_device: str = Field(default="auto", pattern=r"^(auto|GPU(?:\.\d+)*)$")
    ai_gpu_mode: str = Field(default="balanced", pattern=r"^(low|balanced|throughput)$")
    resource_cpu_pause_percent: float = Field(default=70.0, ge=20, le=100)
    resource_cpu_resume_percent: float = Field(default=55.0, ge=10, le=95)
    resource_memory_reserve_mb: int = Field(default=768, ge=128, le=65536)
    resource_memory_reserve_percent: float = Field(default=20.0, ge=5, le=80)
    resource_sample_seconds: float = Field(default=2.0, ge=0.25, le=30)
    resource_disk_reserve_gb: float = Field(default=5.0, ge=0.5, le=1024)
    model_bundle_url: str = ""
    model_bundle_sha256: str = ""
    # Model weights are large and should use the domestic mirror by default.
    # Custom endpoints remain supported from Settings, but a fresh install does
    # not require an overseas proxy merely to obtain Hugging Face snapshots.
    model_hf_endpoint: str = "https://hf-mirror.com"
    pip_index_url: str = "https://pypi.tuna.tsinghua.edu.cn/simple"
    pytorch_index_url: str = "https://download.pytorch.org/whl/cpu"
    model_zoo_url: str = "https://storage.openvinotoolkit.org/repositories/open_model_zoo/2022.3/models_bin/1"
    model_upload_gb: float = 10.0
    model_extract_gb: float = 30.0
    runtime_requirements_dir: Path | None = None
    bundled_ai_runtime: bool = False
    bundled_tools_dir: Path | None = None
    backup_upload_gb: float = 2.0
    backup_extract_gb: float = 4.0
    backup_reserve_mb: int = 64
    app_name: str = "ImageFind"
    rclone_path: str = "rclone"
    aria2_path: str = "aria2c"
    aria2_max_connections: int = Field(default=4, ge=1, le=16)
    aria2_download_limit_mb: int = Field(default=20, ge=1, le=1024)

    @property
    def database_path(self) -> Path:
        # The Database constructor still receives a stable path so existing
        # code can derive the application data root. Runtime state lives in
        # PostgreSQL credentials under TRIM_PKGVAR, not in this file.
        return self.data_dir / "postgresql"

    @property
    def postgres_conf_path(self) -> Path:
        return self.postgres_conf or self.data_dir.parent / "postgres-client.conf"

    @property
    def postgres_enrollment_seed_path(self) -> Path:
        return self.postgres_enrollment_token_seed or self.data_dir.parent / "postgres-enrollment-token.seed"

    @property
    def thumbnails_dir(self) -> Path:
        return self.storage_path("thumbnails", "thumbnails")

    @property
    def uploads_dir(self) -> Path:
        return self.storage_path("query_images", "query-images")

    @property
    def upload_staging_dir(self) -> Path:
        return self.storage_path("upload_staging", "upload-staging")

    @property
    def download_staging_dir(self) -> Path:
        return self.storage_path("download_staging", "download-staging")

    @property
    def rclone_dir(self) -> Path:
        return self.data_dir / "rclone"

    @property
    def remote_media_cache_dir(self) -> Path:
        return self.storage_path("remote_cache", "remote-media-cache")

    @property
    def preview_dir(self) -> Path:
        return self.storage_path("preview_cache", "preview-cache")

    @property
    def models_dir(self) -> Path:
        return self.storage_path("models", "models")

    @property
    def runtime_dir(self) -> Path:
        return self.data_dir.parent / "runtime"

    @property
    def ai_site_path(self) -> Path:
        return self.runtime_dir / "ai-current"

    @property
    def internal_token_path(self) -> Path:
        return self.data_dir / ".internal-token"

    def prepare(self) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.thumbnails_dir.mkdir(parents=True, exist_ok=True)
        self.uploads_dir.mkdir(parents=True, exist_ok=True)
        self.upload_staging_dir.mkdir(parents=True, exist_ok=True)
        self.upload_recovery_dir.mkdir(parents=True, exist_ok=True)
        self.covers_dir.mkdir(parents=True, exist_ok=True)
        self.download_staging_dir.mkdir(parents=True, exist_ok=True)
        self.rclone_dir.mkdir(parents=True, exist_ok=True)
        self.remote_media_cache_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(self.upload_staging_dir, 0o700)
        os.chmod(self.upload_recovery_dir, 0o700)
        os.chmod(self.download_staging_dir, 0o700)
        os.chmod(self.rclone_dir, 0o700)
        os.chmod(self.remote_media_cache_dir, 0o700)
        self.preview_dir.mkdir(parents=True, exist_ok=True)
        self.models_dir.mkdir(parents=True, exist_ok=True)
        self.runtime_dir.mkdir(parents=True, exist_ok=True)
        if not self.internal_token_path.exists():
            self.internal_token_path.write_text(secrets.token_urlsafe(48), encoding="utf-8")
            os.chmod(self.internal_token_path, 0o600)

    def internal_token(self) -> str:
        self.prepare()
        return self.internal_token_path.read_text(encoding="utf-8").strip()


@lru_cache
def get_settings() -> Settings:
    settings = Settings()
    settings.prepare()
    return settings
