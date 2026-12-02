"""A deployment identity independent of its LAN/public access addresses."""
import os
from pathlib import Path
import time
import uuid


def server_identity(data_dir: Path) -> str:
    data_dir.mkdir(parents=True, exist_ok=True)
    target = data_dir / ".server-id"
    try:
        descriptor = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        for _ in range(20):
            value = target.read_text(encoding="ascii").strip()
            if value:
                return str(uuid.UUID(value))
            time.sleep(0.01)
        raise RuntimeError("Server identity file is empty")
    else:
        value = str(uuid.uuid4())
        with os.fdopen(descriptor, "w", encoding="ascii") as output:
            output.write(value + "\n")
            output.flush()
            os.fsync(output.fileno())
        return value
