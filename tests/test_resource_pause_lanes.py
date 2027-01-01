from contextlib import contextmanager
from types import SimpleNamespace

from imagefind.resources import ResourceGovernor


class MemorySettings:
    def __init__(self):
        self.values = {"resource_jobs_paused": True}

    def setting(self, key, default=None):
        return self.values.get(key, default)

    def set_setting(self, key, value):
        self.values[key] = value

    @contextmanager
    def read(self):
        def execute(query):
            rows = (
                [{"kind": "search_request", "status": "queued", "count": 3}] if "GROUP BY kind,status" in query else []
            )
            return SimpleNamespace(fetchall=lambda: rows)

        yield SimpleNamespace(execute=execute)

    def status(self):
        return {}


def test_existing_pause_only_blocks_ai_and_scan(monkeypatch, tmp_path):
    from imagefind.config import Settings

    governor = ResourceGovernor(MemorySettings(), Settings(data_dir=tmp_path))
    monkeypatch.setattr(
        governor,
        "sample",
        lambda: {
            "cpu_percent": 0,
            "memory_total_bytes": 8 * 1024**3,
            "memory_available_bytes": 6 * 1024**3,
            "disk_available_bytes": 100 * 1024**3,
        },
    )
    assert "AI" in governor.pressure_reason(lane="ai")
    assert "AI" in governor.pressure_reason(lane="scan")
    assert governor.pressure_reason(lane="transfer") is None

    assert governor.pressure_reason(lane="download") is None
    status = governor.set_manual_transfer_pause(True)
    assert status["lanes"]["search"]["queued"] == 3
    assert status["lanes"]["search"]["pressure_reason"] is None
    assert status["manual_transfer_pause"] is True
    assert "传输" in status["lanes"]["transfer"]["pressure_reason"]
    assert "AI" in status["lanes"]["scan"]["pressure_reason"]
    governor.set_manual_pause(False)
    assert governor.pressure_reason(lane="ai") is None
    assert "传输" in governor.pressure_reason(lane="download")
    governor.set_manual_transfer_pause(False)
    assert governor.pressure_reason(lane="transfer") is None


def test_resource_configuration_accepts_independent_transfer_pause(monkeypatch, tmp_path):
    from imagefind.api import ResourcePolicyBody, configure_system_resources
    from imagefind.config import Settings

    governor = ResourceGovernor(MemorySettings(), Settings(data_dir=tmp_path))
    monkeypatch.setattr(
        governor,
        "sample",
        lambda: {
            "cpu_percent": 0,
            "memory_total_bytes": 8 * 1024**3,
            "memory_available_bytes": 6 * 1024**3,
            "disk_available_bytes": 100 * 1024**3,
        },
    )
    app = SimpleNamespace(
        resources=governor,
        accelerator=SimpleNamespace(gpu_profile=lambda: {}, status=lambda: {}),
        remote_cache=SimpleNamespace(status=lambda: {}),
        sources=SimpleNamespace(rclone=SimpleNamespace(status=lambda: {})),
    )
    result = configure_system_resources(ResourcePolicyBody(manual_transfer_pause=True), app, {})
    assert result["manual_transfer_pause"] is True
    assert result["manual_pause"] is True
    result = configure_system_resources(ResourcePolicyBody(manual_pause=False), app, {})
    assert result["manual_pause"] is False
    assert result["manual_transfer_pause"] is True


def test_queued_upload_explains_pause_instead_of_claiming_to_be_verifying():
    from imagefind.uploads import UploadService

    service = object.__new__(UploadService)
    service.db = MemorySettings()
    service.jobs = SimpleNamespace(governor=SimpleNamespace(pressure_reason=lambda **kw: "管理员已暂停传输任务"))
    item = {"status": "queued", "stages": [{"key": "local_processing", "label": "本地校验与处理"}]}
    result = service._attach_covers([item])[0]
    assert result["stage_label"] == "等待校验与转存"
    assert result["waiting_reason"] == "管理员已暂停传输任务"
    assert result["stages"][0]["label"] == "等待校验"
