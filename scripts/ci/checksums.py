"""Write checksums and source identity for one CI artifact directory."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import tomllib
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    root = args.directory
    root.mkdir(parents=True, exist_ok=True)
    (root / "BUILD.json").write_text(
        json.dumps(
            {
                "commit": os.environ.get("GITHUB_SHA", ""),
                "repository": os.environ.get("GITHUB_REPOSITORY", ""),
                "run_id": os.environ.get("GITHUB_RUN_ID", ""),
                "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT", ""),
                "project_version": tomllib.loads(
                    (Path(__file__).resolve().parents[2] / "pyproject.toml").read_text(encoding="utf-8")
                )["project"]["version"],
            },
            indent=2,
        ) + "\n",
        encoding="utf-8",
    )
    sums = []
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path == root / "SHA256SUMS.txt":
            continue
        with path.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
        sums.append(f"{digest}  {path.relative_to(root).as_posix()}\n")
    (root / "SHA256SUMS.txt").write_text("".join(sums), encoding="utf-8")


if __name__ == "__main__":
    main()
