"""Measure synchronous or durable search using the same ordered query set."""

from __future__ import annotations

import argparse
import json
import math
import os
import statistics
import time
from pathlib import Path

import httpx


def summary(samples: list[float]) -> dict:
    ordered = sorted(samples)
    return {
        "p50_ms": round(statistics.median(ordered), 2),
        "p95_ms": round(ordered[math.ceil(len(ordered) * 0.95) - 1], 2),
        "count": len(ordered),
    }


def request(client: httpx.Client, method: str, path: str, **options) -> dict:
    response = client.request(method, path, **options)
    response.raise_for_status()
    return response.json()


def measure_task(client: httpx.Client, query: dict, timeout: float) -> tuple[float, float, dict]:
    started = time.perf_counter()
    task = request(client, "POST", "/search-tasks", json=query)
    submitted = (time.perf_counter() - started) * 1000
    while time.perf_counter() - started < timeout:
        state = request(client, "GET", f"/search-tasks/{task['id']}")
        if state["status"] == "completed":
            result = request(client, "GET", f"/search-tasks/{task['id']}/results", params={"limit": 20})
            return submitted, (time.perf_counter() - started) * 1000, result
        if state["status"] in {"failed", "cancelled"}:
            raise RuntimeError(f"搜索任务结束于 {state['status']}")
        time.sleep(0.25)
    request(client, "POST", f"/search-tasks/{task['id']}/cancel")
    raise TimeoutError("等待搜索结果超时")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", required=True, help="ImageFind 直连地址，不含 /api/v1")
    parser.add_argument("--cases", type=Path, required=True, help="SearchBody 对象数组")
    parser.add_argument("--label", required=True, help="测试条件，如 cold、warm、indexing")
    parser.add_argument("--mode", choices=("sync", "task"), default="sync")
    parser.add_argument("--repeat", type=int, default=20)
    parser.add_argument("--timeout", type=float, default=150)
    parser.add_argument("--token-env", default="IMAGEFIND_BENCHMARK_TOKEN")
    args = parser.parse_args()
    token = os.environ.get(args.token_env)
    if not token:
        parser.error(f"请设置环境变量 {args.token_env}")
    cases = json.loads(args.cases.read_text(encoding="utf-8"))
    if args.repeat < 1 or args.timeout <= 0 or not isinstance(cases, list) or not cases:
        parser.error("查询用例与执行次数必须非空，超时必须为正数")
    with httpx.Client(
        base_url=args.base_url.rstrip("/") + "/api/v1",
        headers={"Authorization": f"Bearer {token}"},
        timeout=args.timeout,
    ) as client:
        report = []
        for index, case in enumerate(cases):
            query = {**case, "cursor": None, "limit": 20}
            submits, elapsed = [], []
            for _ in range(args.repeat):
                if args.mode == "task":
                    submitted, duration, result = measure_task(client, query, args.timeout)
                    submits.append(submitted)
                else:
                    started = time.perf_counter()
                    result = request(client, "POST", "/search", json=query)
                    duration = (time.perf_counter() - started) * 1000
                elapsed.append(duration)
            item = {
                "case": index + 1,
                "result": summary(elapsed),
                "first_result_ms": round(elapsed[0], 2),
                "top_20_frame_ids": [hit["frame_id"] for hit in result["items"]],
            }
            if submits:
                item["submission"] = summary(submits)
            report.append(item)
    print(json.dumps({"condition": args.label, "mode": args.mode, "cases": report}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
