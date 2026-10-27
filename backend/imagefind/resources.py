from __future__ import annotations

import os
import shutil
import threading
import time
from collections.abc import Callable
from dataclasses import asdict, dataclass
from pathlib import Path

from .accelerator import GPU_MODES
from .config import Settings
from .database import Database
from .jobs import JOB_LANES

IO_PROFILES = {
    "quiet": {
        "limit_mib": 4.0,
        "pressure_limit_mib": 2.0,
        "pause_some": 15.0,
        "pause_full": 5.0,
        "resume_some": 5.0,
        "resume_full": 1.0,
        "pause_util": 75.0,
        "resume_util": 35.0,
        "emergency_util": 99.0,
    },
    "balanced": {
        "limit_mib": 12.0,
        "pressure_limit_mib": 4.0,
        "pause_some": 30.0,
        "pause_full": 10.0,
        "resume_some": 10.0,
        "resume_full": 3.0,
        "pause_util": 88.0,
        "resume_util": 50.0,
        "emergency_util": 99.5,
    },
    "turbo": {
        "limit_mib": 24.0,
        "pressure_limit_mib": 8.0,
        "pause_some": 60.0,
        "pause_full": 25.0,
        "resume_some": 25.0,
        "resume_full": 10.0,
        "pause_util": 96.0,
        "resume_util": 70.0,
        "emergency_util": 99.8,
    },
}
IO_EMERGENCY_FULL_PERCENT = 35.0


@dataclass(slots=True)
class ResourcePolicy:
    cpu_pause_percent: float
    cpu_resume_percent: float
    memory_reserve_mb: int
    memory_reserve_percent: float
    disk_reserve_gb: float


class ResourceGovernor:
    """Cooperatively protects the NAS while background work is running.

    API requests never wait on this class. Only job workers call ``wait_sync``
    at safe checkpoints, so a busy index/download can be paused without making
    the management UI or SSH compete for the last available resources.
    """

    def __init__(self, db: Database, settings: Settings):
        self.db = db
        self.settings = settings
        self._lock = threading.RLock()
        self._last_cpu: tuple[int, int] | None = None
        self._last_cpu_percent = 0.0
        self._last_sample_at = 0.0
        self._last_sample: dict[str, float | int] | None = None
        self._sample_generation = 0
        self._lane_sample_generation = {lane: -1 for lane in ("ai", "transfer", "download", "scan")}
        self._high_samples = {lane: 0 for lane in ("ai", "transfer", "download", "scan")}
        self._pressure_reasons: dict[str, str | None] = {lane: None for lane in ("ai", "transfer", "download", "scan")}
        self._io_state = "normal"
        self._io_high_samples = 0
        self._io_emergency_samples = 0
        self._io_low_samples = 0
        self._io_sample_generation = -1
        self._io_budget_at = 0.0
        self._last_volume_io: tuple[str, int, float] | None = None

    def profile(self) -> str:
        value = str(self.db.setting("resource_profile", "balanced") or "balanced")
        return value if value in IO_PROFILES else "balanced"

    def gpu_mode(self) -> str:
        value = str(self.db.setting("ai_gpu_mode", self.settings.ai_gpu_mode) or "balanced")
        if value not in GPU_MODES:
            value = "balanced"
        self.settings.ai_gpu_mode = value
        return value

    def gpu_device(self) -> str:
        value = str(self.db.setting("ai_gpu_device", self.settings.ai_gpu_device) or "auto")
        self.settings.ai_gpu_device = value
        return value

    def set_gpu_device(self, device: str) -> None:
        self.db.set_setting("ai_gpu_device", device)
        self.settings.ai_gpu_device = device

    def set_gpu_mode(self, mode: str) -> dict:
        if mode not in GPU_MODES:
            raise ValueError("GPU 推理档位无效")
        self.db.set_setting("ai_gpu_mode", mode)
        self.settings.ai_gpu_mode = mode
        return self.status()

    def set_profile(self, profile: str) -> dict:
        if profile not in IO_PROFILES:
            raise ValueError("资源保护档位无效")
        self.db.set_setting("resource_profile", profile)
        with self._lock:
            self._io_high_samples = 0
            self._io_emergency_samples = 0
            self._io_low_samples = 0
            self._io_state = "normal"
            self._io_budget_at = time.monotonic()
        return {"profile": profile}

    def policy(self) -> ResourcePolicy:
        stored = self.db.setting("resource_policy", {})
        values = stored if isinstance(stored, dict) else {}
        pause = float(values.get("cpu_pause_percent", self.settings.resource_cpu_pause_percent))
        resume = float(values.get("cpu_resume_percent", self.settings.resource_cpu_resume_percent))
        if resume >= pause:
            resume = max(10.0, pause - 10.0)
        return ResourcePolicy(
            cpu_pause_percent=min(max(pause, 20.0), 100.0),
            cpu_resume_percent=min(max(resume, 10.0), 95.0),
            memory_reserve_mb=int(values.get("memory_reserve_mb", self.settings.resource_memory_reserve_mb)),
            memory_reserve_percent=float(
                values.get("memory_reserve_percent", self.settings.resource_memory_reserve_percent)
            ),
            disk_reserve_gb=float(values.get("disk_reserve_gb", self.settings.resource_disk_reserve_gb)),
        )

    def configure(self, values: dict) -> dict:
        current = asdict(self.policy())
        current.update({key: value for key, value in values.items() if value is not None})
        pause = float(current["cpu_pause_percent"])
        resume = float(current["cpu_resume_percent"])
        if resume >= pause:
            raise ValueError("CPU 恢复阈值必须低于暂停阈值")
        self.db.set_setting("resource_policy", current)
        return self.status()

    def set_manual_pause(self, paused: bool) -> dict:
        self.db.set_setting("resource_jobs_paused", bool(paused))
        if not paused:
            for lane, reason in self._pressure_reasons.items():
                if reason == "管理员已暂停 AI 与扫描":
                    self._pressure_reasons[lane] = None
        return self.status()

    def set_manual_transfer_pause(self, paused: bool) -> dict:
        self.db.set_setting("resource_transfers_paused", bool(paused))
        if not paused:
            for lane in ("transfer", "download"):
                self._pressure_reasons[lane] = None
        return self.status()

    @staticmethod
    def _cpu_values(path: Path = Path("/proc/stat")) -> tuple[int, int]:
        fields = path.read_text(encoding="utf-8").splitlines()[0].split()[1:]
        values = [int(value) for value in fields]
        idle = values[3] + (values[4] if len(values) > 4 else 0)
        return sum(values), idle

    @staticmethod
    def _memory_values(path: Path = Path("/proc/meminfo")) -> tuple[int, int]:
        values: dict[str, int] = {}
        for line in path.read_text(encoding="utf-8").splitlines():
            key, _, raw = line.partition(":")
            if key in {"MemTotal", "MemAvailable"}:
                values[key] = int(raw.strip().split()[0]) * 1024
        return values.get("MemTotal", 0), values.get("MemAvailable", 0)

    @staticmethod
    def _io_pressure(path: Path = Path("/proc/pressure/io")) -> dict:
        result = {
            "supported": False,
            "some_avg10": 0.0,
            "some_avg60": 0.0,
            "some_avg300": 0.0,
            "full_avg10": 0.0,
            "full_avg60": 0.0,
            "full_avg300": 0.0,
        }
        try:
            for line in path.read_text(encoding="utf-8").splitlines():
                fields = line.split()
                if not fields or fields[0] not in {"some", "full"}:
                    continue
                prefix = fields[0]
                for field in fields[1:]:
                    name, _, raw = field.partition("=")
                    if name in {"avg10", "avg60", "avg300"}:
                        result[f"{prefix}_{name}"] = float(raw)
            result["supported"] = True
        except (OSError, ValueError):
            pass
        return result

    @staticmethod
    def _unescape_mount_field(value: str) -> str:
        for encoded, decoded in (("\\040", " "), ("\\011", "\t"), ("\\012", "\n"), ("\\134", "\\")):
            value = value.replace(encoded, decoded)
        return value

    @classmethod
    def _data_volume_io_values(
        cls,
        data_dir: Path,
        *,
        mountinfo_path: Path = Path("/proc/self/mountinfo"),
        sysfs_root: Path = Path("/sys/dev/block"),
    ) -> dict | None:
        """Resolve the data directory's mount and read its block I/O clock.

        PSI is system-wide and cannot distinguish a busy recording disk from
        ImageFind's data volume.  Btrfs mounts commonly expose a synthetic
        ``0:*`` mount id, so the backing ``/dev/mapper`` source is resolved
        when necessary.
        """
        try:
            target = data_dir.resolve()
            best: tuple[int, str, str, str] | None = None
            for line in mountinfo_path.read_text(encoding="utf-8").splitlines():
                fields = line.split()
                try:
                    separator = fields.index("-")
                    mount_point = cls._unescape_mount_field(fields[4])
                    mount = Path(mount_point)
                    target.relative_to(mount)
                    candidate = (
                        len(mount.parts),
                        fields[2],
                        mount_point,
                        cls._unescape_mount_field(fields[separator + 2]),
                    )
                    if best is None or candidate[0] > best[0]:
                        best = candidate
                except (ValueError, IndexError):
                    continue
            if best is None:
                return None
            _depth, device, mount_point, source = best
            major, minor = (int(value) for value in device.split(":", 1))
            if major == 0 and source.startswith("/dev/"):
                source_stat = os.stat(source)
                major, minor = os.major(source_stat.st_rdev), os.minor(source_stat.st_rdev)
            device = f"{major}:{minor}"
            fields = (sysfs_root / device / "stat").read_text(encoding="utf-8").split()
            if len(fields) < 10:
                return None
            return {
                "device": device,
                "mount_point": mount_point,
                "in_flight": int(fields[8]),
                "io_ticks_ms": int(fields[9]),
            }
        except (OSError, ValueError):
            return None

    def _volume_io_pressure(self, now: float) -> dict:
        values = self._data_volume_io_values(self.settings.data_dir)
        if values is None:
            self._last_volume_io = None
            return {
                "scope": "system",
                "volume_supported": False,
                "volume_sampled": False,
            }
        device = str(values["device"])
        ticks = int(values["io_ticks_ms"])
        previous = self._last_volume_io
        self._last_volume_io = (device, ticks, now)
        result = {
            "scope": "data_volume",
            "volume_supported": True,
            "volume_sampled": False,
            "volume_device": device,
            "volume_mount_point": str(values["mount_point"]),
            "volume_in_flight": int(values["in_flight"]),
            "volume_utilization_percent": 0.0,
        }
        if previous is None or previous[0] != device or now <= previous[2]:
            return result
        elapsed_ms = (now - previous[2]) * 1000
        utilization = max(0.0, min(100.0, (ticks - previous[1]) / elapsed_ms * 100))
        result["volume_sampled"] = True
        result["volume_utilization_percent"] = round(utilization, 1)
        return result

    def sample(self) -> dict:
        with self._lock:
            now = time.monotonic()
            # Four independent job lanes poll the governor. Sampling /proc for
            # every caller produces tiny one-jiffy deltas that often look like
            # a false 100% CPU reading. Share one representative interval.
            minimum_interval = max(0.5, self.settings.resource_sample_seconds)
            if self._last_sample is not None and now - self._last_sample_at < minimum_interval:
                return dict(self._last_sample)
            try:
                total, idle = self._cpu_values()
                if self._last_cpu is not None:
                    total_delta = max(1, total - self._last_cpu[0])
                    idle_delta = max(0, idle - self._last_cpu[1])
                    self._last_cpu_percent = max(0.0, min(100.0, (1 - idle_delta / total_delta) * 100))
                self._last_cpu = (total, idle)
            except (OSError, ValueError, IndexError):
                pass
            try:
                memory_total, memory_available = self._memory_values()
            except (OSError, ValueError):
                memory_total = memory_available = 0
            try:
                disk = shutil.disk_usage(self.settings.data_dir)
                disk_free = disk.free
            except OSError:
                disk_free = 0
            io = self._io_pressure()
            io.update(self._volume_io_pressure(now))
            sample = {
                "cpu_percent": round(self._last_cpu_percent, 1),
                "memory_total_bytes": memory_total,
                "memory_available_bytes": memory_available,
                "disk_available_bytes": disk_free,
                "io": io,
            }
            self._last_sample_at = now
            self._last_sample = sample
            self._sample_generation += 1
            return dict(sample)

    def _update_io_state(self, sample: dict) -> str:
        io = sample.get("io") or {}
        if not io.get("supported"):
            self._io_state = "normal"
            return self._io_state
        with self._lock:
            generation = self._sample_generation
            if self._io_sample_generation == generation:
                return self._io_state
            self._io_sample_generation = generation
            profile = IO_PROFILES[self.profile()]
            volume_scoped = io.get("scope") == "data_volume"
            if volume_scoped:
                # The first sample establishes a block-device counter
                # baseline. Keep the prior state until a real interval exists.
                if not io.get("volume_sampled"):
                    return self._io_state
                utilization = float(io.get("volume_utilization_percent") or 0)
                high = utilization >= float(profile["pause_util"])
                low = utilization < float(profile["resume_util"])
                emergency = utilization >= float(profile["emergency_util"])
            else:
                some = float(io.get("some_avg10") or 0)
                full = float(io.get("full_avg10") or 0)
                high = some >= profile["pause_some"] or full >= profile["pause_full"]
                low = some < profile["resume_some"] and full < profile["resume_full"]
                emergency = full >= IO_EMERGENCY_FULL_PERCENT
            if emergency:
                self._io_emergency_samples += 1
                self._io_low_samples = 0
                if not volume_scoped or self._io_emergency_samples >= 3:
                    self._io_state = "emergency"
                    self._io_high_samples = max(3, self._io_high_samples)
                return self._io_state
            self._io_emergency_samples = 0
            if self._io_state in {"paused", "emergency"}:
                if low:
                    self._io_low_samples += 1
                    if self._io_low_samples >= 5:
                        self._io_state = "normal"
                        self._io_high_samples = 0
                        self._io_emergency_samples = 0
                        self._io_low_samples = 0
                else:
                    self._io_low_samples = 0
                return self._io_state
            if high:
                self._io_high_samples += 1
                if self._io_high_samples >= 3:
                    self._io_state = "paused"
                    self._io_low_samples = 0
            else:
                self._io_high_samples = 0
            return self._io_state

    def throttle_io(self, byte_count: int, *, lane: str = "transfer") -> None:
        if byte_count <= 0:
            return
        sample = self.sample()
        state = self._update_io_state(sample)
        profile = IO_PROFILES[self.profile()]
        if state == "emergency":
            limit_mib = 1.0
        elif state == "paused":
            limit_mib = float(profile["pressure_limit_mib"])
        else:
            limit_mib = float(profile["limit_mib"])
        rate = max(1.0, limit_mib * 1024**2)
        duration = byte_count / rate
        with self._lock:
            now = time.monotonic()
            start = max(now, self._io_budget_at)
            self._io_budget_at = start + duration
        delay = start - now
        if delay > 0:
            time.sleep(delay)

    def effective_io_limit_bytes(self) -> int:
        sample = self.sample()
        state = self._update_io_state(sample)
        profile = IO_PROFILES[self.profile()]
        limit_mib = (
            1.0
            if state == "emergency"
            else float(profile["pressure_limit_mib"] if state == "paused" else profile["limit_mib"])
        )
        return int(limit_mib * 1024**2)

    def pressure_reason(self, *, lane: str = "ai", running: bool = False) -> str | None:
        if lane == "cover":
            policy, sample = self.policy(), self.sample()
            if sample["memory_total_bytes"] and sample["memory_available_bytes"] < policy.memory_reserve_mb * 1024**2:
                return "可用内存不足，等待系统恢复"
            if sample["disk_available_bytes"] and sample["disk_available_bytes"] < policy.disk_reserve_gb * 1024**3:
                return "应用数据盘剩余空间不足"
            return None
        lane = lane if lane in self._pressure_reasons else "ai"
        policy = self.policy()
        sample = self.sample()
        if lane in {"ai", "scan"} and bool(self.db.setting("resource_jobs_paused", False)):
            self._pressure_reasons[lane] = "管理员已暂停 AI 与扫描"
            return self._pressure_reasons[lane]
        if lane in {"transfer", "download"} and bool(self.db.setting("resource_transfers_paused", False)):
            self._pressure_reasons[lane] = "管理员已暂停传输任务"
            return self._pressure_reasons[lane]
        memory_total = sample["memory_total_bytes"]
        absolute_memory_floor = policy.memory_reserve_mb * 1024**2
        # The percentage reserve is an admission threshold: do not start a
        # heavyweight task unless it has room to load its model. Once the task
        # is running, pausing at that same threshold can deadlock it because a
        # stopped worker keeps the resident model allocated. During execution
        # retain the absolute emergency reserve instead.
        admission_sensitive = lane in {"ai", "scan"}
        memory_floor = absolute_memory_floor
        if admission_sensitive and not running:
            memory_floor = max(
                absolute_memory_floor,
                int(memory_total * policy.memory_reserve_percent / 100),
            )
        if memory_total and sample["memory_available_bytes"] < memory_floor:
            self._pressure_reasons[lane] = "可用内存不足，等待系统恢复"
            return self._pressure_reasons[lane]
        if sample["disk_available_bytes"] and sample["disk_available_bytes"] < policy.disk_reserve_gb * 1024**3:
            self._pressure_reasons[lane] = "应用数据盘剩余空间不足"
            return self._pressure_reasons[lane]
        io_state = self._update_io_state(sample)
        if io_state in {"paused", "emergency"} and (lane in {"ai", "scan", "download"} or io_state == "emergency"):
            label = "磁盘 I/O 已达到紧急压力" if io_state == "emergency" else "磁盘 I/O 持续繁忙"
            self._pressure_reasons[lane] = f"{label}，后台任务已让出资源"
            return self._pressure_reasons[lane]
        if lane in {"transfer", "download"}:
            self._pressure_reasons[lane] = None
            self._high_samples[lane] = 0
            return None
        if running:
            # CPU usage produced by the current low-priority worker must not
            # SIGSTOP that same worker.  A stopped OpenVINO process retains
            # its model and immediately crosses the threshold again after
            # SIGCONT, creating an endless pause/resume oscillation.  CPU is
            # still enforced before a heavy AI/scan job is admitted; once it
            # is running, niceness and per-runtime thread/stream limits keep
            # interactive work responsive. Emergency memory and disk floors
            # above remain active throughout execution.
            self._pressure_reasons[lane] = None
            self._high_samples[lane] = 0
            return None
        cpu = sample["cpu_percent"]
        reason = self._pressure_reasons[lane]
        if reason and "CPU" in reason:
            if cpu > policy.cpu_resume_percent:
                return reason
            self._pressure_reasons[lane] = None
            self._high_samples[lane] = 0
        if cpu >= policy.cpu_pause_percent:
            with self._lock:
                # Unit/service callers may replace sample() with their own
                # uncached sampler. Treat each such call as a fresh interval.
                if self._last_sample is None:
                    self._sample_generation += 1
                generation = self._sample_generation
                if self._lane_sample_generation[lane] != generation:
                    self._lane_sample_generation[lane] = generation
                    self._high_samples[lane] += 1
            if self._high_samples[lane] >= 3:
                self._pressure_reasons[lane] = "CPU 持续繁忙，后台任务已让出资源"
                return self._pressure_reasons[lane]
        else:
            self._high_samples[lane] = 0
        reason = self._pressure_reasons[lane]
        if reason and "内存" not in reason and "空间" not in reason:
            self._pressure_reasons[lane] = None
        elif reason and ("内存" in reason or "空间" in reason):
            self._pressure_reasons[lane] = None
        return None

    def wait_sync(
        self,
        *,
        lane: str = "ai",
        paused: Callable[[str], None] | None = None,
        resumed: Callable[[], None] | None = None,
        cancelled: Callable[[], bool] | None = None,
    ) -> None:
        was_paused = False
        while True:
            if cancelled and cancelled():
                return
            reason = self.pressure_reason(lane=lane, running=True)
            if not reason:
                if was_paused and resumed:
                    resumed()
                return
            was_paused = True
            if paused:
                paused(reason)
            time.sleep(self.settings.resource_sample_seconds)

    def status(self) -> dict:
        policy = asdict(self.policy())
        sample = self.sample()
        manual = bool(self.db.setting("resource_jobs_paused", False))
        transfers_paused = bool(self.db.setting("resource_transfers_paused", False))
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT kind,status,count(*) AS count FROM jobs "
                "WHERE status IN ('queued','running') GROUP BY kind,status"
            ).fetchall()
            paused_rows = conn.execute(
                "SELECT kind,count(*) AS count FROM jobs WHERE status='running' "
                "AND pause_reason IS NOT NULL GROUP BY kind"
            ).fetchall()
        lanes = {
            lane: {
                "limit": 1,
                "running": 0,
                "queued": 0,
                "paused": 0,
                "pressure_reason": None,
            }
            for lane in ("ai", "transfer", "download", "scan", "cover")
        }
        for row in rows:
            lane = JOB_LANES.get(row["kind"], "ai")
            lanes[lane][row["status"]] += int(row["count"])
        for row in paused_rows:
            lane = JOB_LANES.get(row["kind"], "ai")
            lanes[lane]["paused"] += int(row["count"])
        for lane, value in lanes.items():
            value["pressure_reason"] = self.pressure_reason(lane=lane, running=bool(value["running"]))
        running = sum(value["running"] for value in lanes.values())
        paused = sum(value["paused"] for value in lanes.values())
        pressure_reason = next(
            (
                lanes[lane]["pressure_reason"]
                for lane in ("ai", "scan", "transfer", "download")
                if lanes[lane]["pressure_reason"]
            ),
            None,
        )
        io_state = self._update_io_state(sample)
        io = dict(sample.get("io") or {})
        profile_name = self.profile()
        profile = IO_PROFILES[profile_name]
        io.update(
            {
                "state": io_state,
                "effective_limit_bytes": int(
                    (
                        1.0
                        if io_state == "emergency"
                        else profile["pressure_limit_mib" if io_state == "paused" else "limit_mib"]
                    )
                    * 1024**2
                ),
            }
        )
        sample.pop("io", None)
        return {
            "profile": profile_name,
            "ai_gpu_device": self.gpu_device(),
            "ai_gpu_mode": self.gpu_mode(),
            "ai_gpu_profile": {
                "mode": self.gpu_mode(),
                **GPU_MODES[self.gpu_mode()],
            },
            "manual_pause": manual,
            "manual_transfer_pause": transfers_paused,
            "pressure_reason": pressure_reason,
            "running_jobs": int(running),
            "paused_jobs": int(paused),
            "lanes": lanes,
            "policy": policy,
            "database": self.db.status(),
            "io": io,
            **sample,
        }
