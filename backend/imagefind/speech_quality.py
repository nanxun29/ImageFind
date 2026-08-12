from __future__ import annotations

import math
import re
import unicodedata
import zlib
from collections import Counter
from dataclasses import dataclass

LANGUAGE_ALIASES = {
    "chi": "zh",
    "cmn": "zh",
    "cn": "zh",
    "zho": "zh",
    "zh": "zh",
    "eng": "en",
    "en": "en",
    "jpn": "ja",
    "ja": "ja",
    "kor": "ko",
    "ko": "ko",
}

_FILLER_HALLUCINATIONS = {
    "and",
    "the",
    "thank you",
    "thanks for watching",
    "subtitles by",
    "字幕",
    "谢谢观看",
    "謝謝觀看",
    "謝謝觀賞",
}
_WORD = re.compile(r"[\w']+", re.UNICODE)


@dataclass(frozen=True, slots=True)
class TranscriptQuality:
    score: float
    accepted: bool
    flags: tuple[str, ...]
    units: int


@dataclass(frozen=True, slots=True)
class AggregateTranscriptQuality:
    score: float
    flags: tuple[str, ...]
    repeated_phrases: tuple[tuple[str, int], ...]
    short_segment_ratio: float


_ENDING_HALLUCINATIONS = {
    "拜拜", "再见", "谢谢观看", "谢谢大家观看", "谢谢大家收看",
    "感谢观看", "下期再见", "謝謝觀看", "謝謝大家觀看", "謝謝大家收看",
    "感謝觀看", "下期再見", "我去看看", "thanksforwatching",
}


def _phrase_key(text: object) -> str:
    value = unicodedata.normalize("NFKC", str(text or "")).casefold()
    return "".join(character for character in value if character.isalnum())


def aggregate_transcript_quality(
    segments: list[dict] | tuple[dict, ...],
    *,
    base_score: float | None = None,
    base_flags: list[str] | tuple[str, ...] = (),
) -> AggregateTranscriptQuality:
    """Detect risks that only become visible across a whole transcript."""
    texts = [_phrase_key(item.get("text")) for item in segments]
    texts = [text for text in texts if text]
    flags = list(dict.fromkeys(str(flag) for flag in base_flags if flag))
    if not texts:
        return AggregateTranscriptQuality(round(float(base_score or 0.0), 3), tuple(flags), (), 0.0)
    counts = Counter(texts)
    repeated = tuple(sorted(
        ((text, count) for text, count in counts.items() if count >= 3),
        key=lambda item: (-item[1], item[0]),
    )[:12])
    short_ratio = sum(len(text) < 4 for text in texts) / len(texts)
    repeated_units = sum(count for _text, count in repeated)
    penalty = 0.0
    if repeated and (repeated_units >= 6 or repeated_units / len(texts) >= 0.20):
        flags.append("whole_repeated_phrase")
        penalty += 0.35
    if short_ratio >= 0.65 and len(texts) >= 10:
        flags.append("whole_short_segment_dominance")
        penalty += 0.35
    ending_counts = tuple(
        sorted((text, count) for text, count in counts.items() if text in _ENDING_HALLUCINATIONS)
    )
    weak_speech_ending = any(
        _phrase_key(item.get("text")) in _ENDING_HALLUCINATIONS
        and item.get("speech_ratio") is not None
        and float(item.get("speech_ratio") or 0) < 0.20
        for item in segments
    )
    if any(count >= 2 for _text, count in ending_counts) or weak_speech_ending:
        flags.append("whole_ending_hallucination")
        penalty += 0.45
    reported = dict(repeated)
    reported.update(dict(ending_counts))
    repeated = tuple(sorted(reported.items(), key=lambda item: (-item[1], item[0])))[:12]
    flags.extend(f"repeated_phrase:{text}:{count}" for text, count in repeated)
    score = max(0.0, min(1.0, float(1.0 if base_score is None else base_score) - penalty))
    return AggregateTranscriptQuality(round(score, 3), tuple(dict.fromkeys(flags)), repeated, round(short_ratio, 3))


def normalize_language(value: object) -> str | None:
    language = str(value or "").strip().lower()
    if language.startswith("<|") and language.endswith("|>"):
        language = language[2:-2]
    language = language.replace("_", "-")
    if not language or language in {"und", "unknown", "auto"}:
        return None
    base = language.split("-", 1)[0]
    return LANGUAGE_ALIASES.get(language, LANGUAGE_ALIASES.get(base, base if len(base) in {2, 3} else None))


def select_language(detections: list[str], *, policy: str, stream_language: str | None = None) -> str | None:
    stream = normalize_language(stream_language)
    if policy == "zh":
        return "zh"
    values = [value for item in detections if (value := normalize_language(item))]
    if not values:
        # Container metadata is frequently absent or wrong (many phone videos
        # are tagged ``eng`` regardless of their spoken language).  It may be a
        # tie-breaker in automatic mode, but never overrides Chinese-priority.
        return "zh" if policy == "zh_priority" else stream
    counts = Counter(values)
    most = max(counts.values())
    leaders = sorted(language for language, count in counts.items() if count == most)
    if policy == "zh_priority":
        # The selector itself remains conservative. The isolated worker owns
        # the audio samples required for the bounded zh/candidate dual decode.
        return "zh"
    if stream in leaders:
        return stream
    return leaders[0]


def transcript_quality_state(
    score: float | None,
    accepted_segments: int,
    rejected_segments: int,
    flags: list[str] | tuple[str, ...] | None = None,
) -> str:
    accepted = max(0, int(accepted_segments))
    rejected = max(0, int(rejected_segments))
    if accepted == 0 and rejected == 0:
        return "empty"
    total = accepted + rejected
    rejected_ratio = rejected / total if total else 0.0
    value = float(score or 0.0)
    high_risk = {
        "invalid_characters",
        "repeated_characters",
        "low_character_diversity",
        "repetitive_text",
        "short_hallucination",
        "no_speech_hallucination",
        "language_script_conflict",
        "untrusted_language",
        "whole_repeated_phrase",
        "whole_short_segment_dominance",
        "whole_ending_hallucination",
    }
    if high_risk.intersection(flags or ()):
        return "low_quality"
    if value >= 0.70 and rejected_ratio <= 0.40:
        return "ready"
    if value >= 0.55 and rejected_ratio <= 0.60:
        return "filtered"
    return "low_quality"


def _script(character: str) -> str:
    code = ord(character)
    if 0x3400 <= code <= 0x9FFF:
        return "han"
    if 0x3040 <= code <= 0x30FF:
        return "japanese"
    if 0xAC00 <= code <= 0xD7AF:
        return "hangul"
    name = unicodedata.name(character, "")
    for key, label in (
        ("LATIN", "latin"),
        ("SINHALA", "sinhala"),
        ("CYRILLIC", "cyrillic"),
        ("ARABIC", "arabic"),
        ("DEVANAGARI", "devanagari"),
        ("THAI", "thai"),
    ):
        if key in name:
            return label
    return "other"


def _unexpected_script_ratio(text: str, language: str | None) -> float:
    expected = {
        "zh": {"han", "latin"},
        "en": {"latin", "han"},
        "ja": {"han", "japanese", "latin"},
        "ko": {"hangul", "han", "latin"},
    }.get(normalize_language(language) or "")
    if not expected:
        return 0.0
    scripts = [_script(character) for character in text if character.isalpha()]
    if len(scripts) < 10:
        return 0.0
    return sum(script not in expected for script in scripts) / len(scripts)


def _longest_run(text: str) -> int:
    longest = current = 0
    previous = ""
    for character in text:
        if character.isspace():
            continue
        current = current + 1 if character == previous else 1
        longest = max(longest, current)
        previous = character
    return longest


def transcript_quality(
    text: str,
    duration_ms: int,
    *,
    speech_ratio: float = 1.0,
    expected_language: str | None = None,
) -> TranscriptQuality:
    normalized = unicodedata.normalize("NFKC", str(text or "")).strip()
    units = sum(character.isalnum() for character in normalized)
    if not normalized:
        return TranscriptQuality(1.0 if speech_ratio < 0.02 else 0.0, speech_ratio < 0.02, (), 0)

    flags: list[str] = []
    score = 1.0
    if any(character == "\ufffd" or unicodedata.category(character) == "Cc" for character in normalized):
        flags.append("invalid_characters")
        score -= 1.0

    compact = "".join(character.casefold() for character in normalized if character.isalnum())
    if len(compact) >= 12 and _longest_run(compact) >= 8:
        flags.append("repeated_characters")
        score -= 1.0
    if len(compact) >= 20 and len(set(compact)) / max(1, len(compact)) < 0.12:
        flags.append("low_character_diversity")
        score -= 0.8
    encoded = normalized.encode("utf-8", errors="replace")
    compression = len(encoded) / max(1, len(zlib.compress(encoded)))
    if len(encoded) >= 40 and compression >= 2.4:
        flags.append("repetitive_text")
        score -= 0.8

    unexpected = _unexpected_script_ratio(normalized, expected_language)
    if unexpected >= 0.45:
        flags.append("unexpected_script")
        score -= min(0.9, 0.45 + unexpected / 2)

    expected = normalize_language(expected_language)
    scripts = [_script(character) for character in normalized if character.isalpha()]
    if expected == "zh" and len(scripts) >= 8 and "han" not in scripts and scripts.count("latin") >= 8:
        flags.append("language_script_conflict")
        score -= 0.75

    cleaned = " ".join(_WORD.findall(normalized.casefold()))
    duration_seconds = max(0.001, duration_ms / 1000)
    if duration_ms >= 8000 and speech_ratio < 0.12 and cleaned in _FILLER_HALLUCINATIONS:
        flags.append("short_hallucination")
        score -= 0.9
    # A 30-second media chunk may contain only a short spoken phrase. Base the
    # minimum-content heuristic on voiced duration rather than wall-clock
    # duration, otherwise sparse but legitimate speech is rejected and causes
    # an expensive CPU verification.
    voiced_duration_ms = duration_ms * min(1.0, max(0.0, speech_ratio))
    low_content_limit = max(2, min(24, round(voiced_duration_ms / 2000)))
    if voiced_duration_ms >= 8000 and 0 < units <= low_content_limit:
        flags.append("too_little_text")
        score -= 0.55
    if units / duration_seconds > 30:
        flags.append("implausible_density")
        score -= 0.45
    if speech_ratio < 0.015 and units:
        flags.append("no_speech_hallucination")
        score -= 0.65

    score = min(1.0, max(0.0, score))
    hard_reject = {
        "invalid_characters",
        "repeated_characters",
        "low_character_diversity",
        "repetitive_text",
        "short_hallucination",
        "no_speech_hallucination",
        "language_script_conflict",
    }
    accepted = score >= 0.55 and not hard_reject.intersection(flags)
    return TranscriptQuality(round(score, 3), accepted, tuple(dict.fromkeys(flags)), units)


def pcm16_speech_ratio(raw: bytes, sample_rate: int, *, mode: int = 2) -> float:
    """Estimate voiced coverage without changing timestamps or dropping audio."""

    frame_bytes = max(2, int(sample_rate * 0.03) * 2)
    frames = [raw[offset : offset + frame_bytes] for offset in range(0, len(raw) - frame_bytes + 1, frame_bytes)]
    if not frames:
        return 0.0
    try:
        import webrtcvad

        detector = webrtcvad.Vad(mode)
        voiced = sum(bool(detector.is_speech(frame, sample_rate)) for frame in frames)
    except (ImportError, ValueError, RuntimeError):
        # Source checkouts and partially repaired runtimes still get a bounded
        # energy fallback. Release audio runtimes install webrtcvad-wheels.
        voiced = 0
        for frame in frames:
            total = 0.0
            count = 0
            for offset in range(0, len(frame) - 1, 2):
                sample = int.from_bytes(frame[offset : offset + 2], "little", signed=True) / 32768.0
                total += sample * sample
                count += 1
            if count and math.sqrt(total / count) >= 0.008:
                voiced += 1
    return voiced / len(frames)


def pcm16_voiced_regions(
    raw: bytes,
    sample_rate: int,
    *,
    mode: int = 2,
    minimum_voiced_ms: int = 240,
    bridge_silence_ms: int = 1500,
    padding_ms: int = 250,
    maximum_window_ms: int = 28_000,
) -> list[tuple[int, int, float]]:
    """Return bounded voiced regions as PCM frame offsets and speech ratios.

    Regions are intentionally derived before Whisper decoding so music and
    silence do not become prompts for hallucinated text.  The energy fallback
    keeps source checkouts useful when the optional WebRTC wheel is missing.
    """

    frame_samples = max(1, int(sample_rate * 0.03))
    frame_bytes = frame_samples * 2
    frame_count = len(raw) // frame_bytes
    if frame_count <= 0:
        return []
    frames = [raw[index * frame_bytes : (index + 1) * frame_bytes] for index in range(frame_count)]
    try:
        import webrtcvad

        detector = webrtcvad.Vad(mode)
        voiced = [bool(detector.is_speech(frame, sample_rate)) for frame in frames]
    except (ImportError, ValueError, RuntimeError):
        threshold = 0.006 if mode <= 1 else 0.008
        voiced = []
        for frame in frames:
            total = 0.0
            samples = 0
            for offset in range(0, len(frame) - 1, 2):
                value = int.from_bytes(frame[offset : offset + 2], "little", signed=True) / 32768.0
                total += value * value
                samples += 1
            voiced.append(bool(samples and math.sqrt(total / samples) >= threshold))

    minimum_frames = max(1, math.ceil(minimum_voiced_ms / 30))
    bridge_frames = max(0, round(bridge_silence_ms / 30))
    padding_frames = max(0, round(padding_ms / 30))
    runs: list[tuple[int, int]] = []
    start: int | None = None
    for index, is_voiced in enumerate(voiced + [False]):
        if is_voiced and start is None:
            start = index
        elif not is_voiced and start is not None:
            if index - start >= minimum_frames:
                runs.append((start, index))
            start = None
    if not runs:
        return []

    merged: list[tuple[int, int]] = []
    for start, end in runs:
        if merged and start - merged[-1][1] <= bridge_frames:
            merged[-1] = (merged[-1][0], end)
        else:
            merged.append((start, end))

    padded: list[tuple[int, int]] = []
    for start, end in merged:
        value = (max(0, start - padding_frames), min(frame_count, end + padding_frames))
        if padded and value[0] <= padded[-1][1]:
            padded[-1] = (padded[-1][0], max(padded[-1][1], value[1]))
        else:
            padded.append(value)

    maximum_frames = max(1, maximum_window_ms // 30)
    windows: list[tuple[int, int, float]] = []
    for start, end in padded:
        length = end - start
        pieces = max(1, math.ceil(length / maximum_frames))
        for piece in range(pieces):
            piece_start = start + round(length * piece / pieces)
            piece_end = start + round(length * (piece + 1) / pieces)
            if piece_end <= piece_start:
                continue
            ratio = sum(voiced[piece_start:piece_end]) / (piece_end - piece_start)
            windows.append((piece_start * frame_samples, piece_end * frame_samples, ratio))
    return windows
