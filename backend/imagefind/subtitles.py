from __future__ import annotations

import re
from dataclasses import dataclass


@dataclass(slots=True)
class SubtitleCue:
    start_ms: int
    end_ms: int
    text: str


_TIME = re.compile(r"(?:(\d+):)?(\d{1,2}):(\d{2})[,.](\d{1,3})")
_TAG = re.compile(r"<[^>]+>|\{\\[^}]+\}")


def timestamp_ms(value: str) -> int:
    match = _TIME.search(value.strip())
    if not match:
        raise ValueError(value)
    hours, minutes, seconds, millis = match.groups()
    millis = (millis + "00")[:3]
    return ((int(hours or 0) * 60 + int(minutes)) * 60 + int(seconds)) * 1000 + int(millis)


def parse_srt_or_vtt(content: str) -> list[SubtitleCue]:
    content = content.replace("\r\n", "\n").replace("\r", "\n")
    cues: list[SubtitleCue] = []
    for block in re.split(r"\n\s*\n", content):
        lines = [line.strip() for line in block.splitlines() if line.strip()]
        timing_index = next((i for i, line in enumerate(lines) if "-->" in line), None)
        if timing_index is None:
            continue
        try:
            left, right = lines[timing_index].split("-->", 1)
            start, end = timestamp_ms(left), timestamp_ms(right)
        except ValueError:
            continue
        text = " ".join(lines[timing_index + 1 :])
        text = re.sub(r"\s+", " ", _TAG.sub("", text)).strip()
        if text:
            cues.append(SubtitleCue(start, max(start, end), text))
    return cues


def parse_ass(content: str) -> list[SubtitleCue]:
    cues: list[SubtitleCue] = []
    for line in content.splitlines():
        if not line.startswith("Dialogue:"):
            continue
        parts = line.split(",", 9)
        if len(parts) < 10:
            continue
        try:
            start, end = timestamp_ms(parts[1]), timestamp_ms(parts[2])
        except ValueError:
            continue
        text = re.sub(r"\\[Nn]", " ", parts[9])
        text = re.sub(r"\s+", " ", _TAG.sub("", text)).strip()
        if text:
            cues.append(SubtitleCue(start, max(start, end), text))
    return cues


def parse_subtitles(content: str, kind: str = "") -> list[SubtitleCue]:
    return parse_ass(content) if kind.lower() in {"ass", "ssa"} else parse_srt_or_vtt(content)
