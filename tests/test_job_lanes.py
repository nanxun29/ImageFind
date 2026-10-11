from __future__ import annotations

import pytest
from fastapi import HTTPException
from imagefind.api import _parse_job_lanes, _parse_job_statuses
from imagefind.jobs import JOB_STATUSES, LANE_KINDS, job_statuses, lane_kinds

# 任务中心的边界：它只拥有 AI 识别与来源扫描；上传与下载归上传中心。
# 这组常量与前端任务中心的 OWNED_LANES 必须一致。
BACKGROUND_LANES = ("ai", "scan")
TRANSFER_LANES = ("transfer", "download")


def test_single_lane_still_maps_to_its_kinds():
    assert lane_kinds("ai") == LANE_KINDS["ai"]
    assert lane_kinds("transfer") == LANE_KINDS["transfer"]


def test_multi_lane_unions_the_kinds():
    assert lane_kinds(None, BACKGROUND_LANES) == LANE_KINDS["ai"] | LANE_KINDS["scan"]


def test_no_lane_means_no_filter():
    assert lane_kinds() is None
    assert lane_kinds(None, ()) is None


def test_unknown_lane_names_are_ignored():
    assert lane_kinds(None, ["ai", "nope"]) == LANE_KINDS["ai"]


def test_lane_and_lanes_are_combined():
    assert lane_kinds("scan", ["ai"]) == LANE_KINDS["ai"] | LANE_KINDS["scan"]


def test_background_scope_excludes_every_transfer_kind():
    """边界回归：任务中心的通道集合不得包含任何传输类 kind。"""

    owned = lane_kinds(None, BACKGROUND_LANES)
    assert owned is not None
    for lane in TRANSFER_LANES:
        assert not (LANE_KINDS[lane] & owned), f"{lane} 的 kind 不应出现在任务中心"


def test_transfer_kinds_are_actually_covered_by_the_transfer_lanes():
    """边界只有在传输类 kind 真的归到 transfer/download 时才成立。"""

    for kind in ("transfer_upload", "refresh_path", "aria2_download", "backup_export"):
        lane = next(name for name, kinds in LANE_KINDS.items() if kind in kinds)
        assert lane in TRANSFER_LANES, f"{kind} 归到了 {lane}，与上传中心/任务中心的边界冲突"


def test_parse_job_lanes_splits_and_dedupes():
    assert _parse_job_lanes("ai,scan") == ("ai", "scan")
    assert _parse_job_lanes(" ai , scan ,ai") == ("ai", "scan")
    assert _parse_job_lanes("") == ()
    assert _parse_job_lanes(None) == ()


def test_parse_job_lanes_rejects_unknown_channel():
    with pytest.raises(HTTPException) as error:
        _parse_job_lanes("ai,unknown")
    assert error.value.status_code == 422


# ---- 多值 status：任务中心的「未结束 / 已结束」是并集，单值表达不了 ----

OPEN_STATUSES = ("queued", "running", "failed")
TERMINAL_STATUSES = ("completed", "cancelled")


def test_status_union_for_open_and_terminal():
    assert job_statuses(None, OPEN_STATUSES) == OPEN_STATUSES
    assert job_statuses(None, TERMINAL_STATUSES) == TERMINAL_STATUSES
    assert set(OPEN_STATUSES) | set(TERMINAL_STATUSES) == set(JOB_STATUSES)


def test_single_status_still_works_and_combines():
    assert job_statuses("failed") == ("failed",)
    assert job_statuses("failed", ["running"]) == ("running", "failed")


def test_unknown_statuses_are_ignored():
    assert job_statuses(None, ["failed", "nope"]) == ("failed",)


def test_parse_job_statuses_splits_dedupes_and_rejects_unknown():
    assert _parse_job_statuses("queued,running,failed") == OPEN_STATUSES
    assert _parse_job_statuses("failed,failed") == ("failed",)
    assert _parse_job_statuses("") == ()
    with pytest.raises(HTTPException) as error:
        _parse_job_statuses("failed,pending")
    assert error.value.status_code == 422
