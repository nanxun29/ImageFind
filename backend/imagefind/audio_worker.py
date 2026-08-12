from __future__ import annotations

import argparse
import ctypes
import json
import math
import os
import signal
import sys
import time
import wave
from array import array
from pathlib import Path

from .accelerator import AcceleratorService
from .config import Settings
from .speech import SpeechService, SpeechStageError
from .speech_quality import (
    aggregate_transcript_quality,
    normalize_language,
    pcm16_speech_ratio,
    pcm16_voiced_regions,
    select_language,
    transcript_quality,
)


def _emit(payload: dict) -> None:
    print(json.dumps(payload, ensure_ascii=False, separators=(",", ":")), flush=True)


def _arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="ImageFind isolated Whisper worker")
    parser.add_argument("--data-dir", required=True)
    parser.add_argument("--wav", required=True)
    parser.add_argument("--device", choices=("CPU", "GPU"), required=True)
    parser.add_argument("--gpu-mode", choices=("low", "balanced", "throughput"), default="balanced")
    parser.add_argument("--chunk-seconds", type=int, default=30)
    parser.add_argument("--overlap-seconds", type=int, default=2)
    parser.add_argument("--cpu-threads", type=int, default=1)
    parser.add_argument("--max-new-tokens", type=int, default=0, help=argparse.SUPPRESS)
    parser.add_argument("--start-frame", type=int, default=0, help=argparse.SUPPRESS)
    parser.add_argument("--max-chunks", type=int, default=0, help=argparse.SUPPRESS)
    parser.add_argument("--language", default="")
    parser.add_argument("--stream-language", default="")
    parser.add_argument("--language-policy", choices=("zh_priority", "auto", "zh"), default="zh_priority")
    parser.add_argument("--quality-profile", choices=("speed", "balanced", "accuracy"), default="accuracy")
    parser.add_argument("--model-variant", choices=("small", "medium"), default="small")
    parser.add_argument("--segmentation", choices=("vad", "continuous"), default="vad")
    return parser.parse_args()


def _pcm16_to_float32(raw: bytes):
    try:
        import numpy as np

        return np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
    except ModuleNotFoundError:
        values = array("h")
        values.frombytes(raw)
        if sys.byteorder != "little":
            values.byteswap()
        return [sample / 32768.0 for sample in values]


def _prepare_process(cpu_threads: int) -> None:
    thread_value = str(max(1, int(cpu_threads)))
    for name in ("OMP_NUM_THREADS", "MKL_NUM_THREADS", "OPENBLAS_NUM_THREADS", "NUMEXPR_NUM_THREADS"):
        os.environ[name] = thread_value
    try:
        os.nice(15)
    except OSError:
        pass
    # The worker has its own session so the API can pause it independently.
    # Make that isolation safe during fnOS upgrades: a parent exit must also
    # reclaim the resident Whisper/OpenVINO model, even while the worker is
    # stopped by SIGSTOP.
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(1, signal.SIGKILL, 0, 0, 0) != 0:  # PR_SET_PDEATHSIG
            return
        if os.getppid() == 1:
            os.kill(os.getpid(), signal.SIGKILL)
    except (AttributeError, OSError):
        pass


def _sample_energy(samples) -> float:
    try:
        return sum(float(value) ** 2 for value in samples) / max(1, len(samples))
    except (TypeError, ValueError):
        return 0.0


def _score_segments(
    segments: list[dict],
    *,
    speech_ratio: float,
    language: str | None,
) -> tuple[list[dict], int, list[str], float]:
    accepted: list[dict] = []
    rejected = 0
    flags: list[str] = []
    scores: list[float] = []
    for item in segments:
        duration_ms = max(1, int(item.get("end_ms") or 1) - int(item.get("start_ms") or 0))
        quality = transcript_quality(
            str(item.get("text") or ""),
            duration_ms,
            speech_ratio=speech_ratio,
            expected_language=language or item.get("language"),
        )
        flags.extend(quality.flags)
        scores.append(quality.score)
        if not quality.accepted:
            rejected += 1
            continue
        value = dict(item)
        value["quality_score"] = quality.score
        if language or item.get("language"):
            value["language"] = normalize_language(language or item.get("language"))
        accepted.append(value)
    score = sum(scores) / len(scores) if scores else (1.0 if speech_ratio < 0.02 else 0.0)
    return accepted, rejected, list(dict.fromkeys(flags)), round(score, 3)


def run(args: argparse.Namespace) -> int:
    quality_profile = str(getattr(args, "quality_profile", "accuracy"))
    language_policy = str(getattr(args, "language_policy", "zh_priority"))
    model_variant = str(getattr(args, "model_variant", "small"))
    if model_variant == "medium" and args.device != "GPU":
        raise SpeechStageError("device_policy", "Whisper Medium 仅支持 Intel GPU，不允许使用 CPU")
    settings_kwargs = {
        "data_dir": Path(args.data_dir),
        "ai_cpu_threads": args.cpu_threads,
        "audio_quality_profile": quality_profile,
        "audio_language_policy": language_policy,
        "audio_model_variant": model_variant,
        "ai_gpu_mode": str(getattr(args, "gpu_mode", "balanced")),
    }
    max_new_tokens = max(0, int(getattr(args, "max_new_tokens", 0)))
    if max_new_tokens:
        settings_kwargs["audio_max_new_tokens"] = max_new_tokens
    settings = Settings(**settings_kwargs)
    accelerator = AcceleratorService(settings)
    if args.device == "CPU":
        accelerator.gpu_device = None
    speech = SpeechService(settings, accelerator)
    engine = speech._load()
    del engine
    wav_path = Path(args.wav)
    detected: list[str] = []
    with wave.open(str(wav_path), "rb") as scan:
        sample_rate = scan.getframerate()
        total_frames = scan.getnframes()
        chunk_frames = max(sample_rate, sample_rate * args.chunk_seconds)
        overlap_frames = min(chunk_frames // 2, sample_rate * args.overlap_seconds)
        step_frames = max(sample_rate, chunk_frames - overlap_frames)
        candidates: list[tuple[float, float, bytes]] = []
        first_frame = min(total_frames, max(0, int(getattr(args, "start_frame", 0))))
        max_chunks = max(0, int(getattr(args, "max_chunks", 0)))
        scan_end = total_frames
        if max_chunks:
            scan_end = min(total_frames, first_frame + chunk_frames + step_frames * (max_chunks - 1))
        position = first_frame
        while position < scan_end:
            scan.setpos(position)
            raw = scan.readframes(min(chunk_frames, scan_end - position))
            if not raw:
                break
            regions = pcm16_voiced_regions(raw, sample_rate, mode=2)
            if not regions and _sample_energy(_pcm16_to_float32(raw)) > 1e-6:
                regions = pcm16_voiced_regions(raw, sample_rate, mode=1)
            for region_start, region_end, speech_ratio in regions:
                candidate = raw[region_start * 2 : region_end * 2]
                candidates.append((speech_ratio, _sample_energy(_pcm16_to_float32(candidate)), candidate))
            candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
            del candidates[3:]
            position += step_frames
    explicit_language = normalize_language(getattr(args, "language", ""))
    stream_language = normalize_language(getattr(args, "stream_language", ""))
    if not explicit_language and language_policy != "zh":
        sample_limit = {"speed": 1, "balanced": 2, "accuracy": 3}.get(quality_profile, 3)
        for speech_ratio, _energy, raw in candidates[:sample_limit]:
            if speech_ratio < 0.015:
                continue
            try:
                language = speech._detect_language_samples(_pcm16_to_float32(raw), sample_rate)
            except Exception as exc:
                print(f"Whisper language detection skipped: {type(exc).__name__}", file=sys.stderr, flush=True)
                break
            if language:
                detected.append(language)
    resolved_language = explicit_language or select_language(
        detected,
        policy=language_policy,
        stream_language=stream_language,
    )
    candidate_language = detected[0] if len(detected) >= 3 and len(set(detected[:3])) == 1 else None
    if (
        not explicit_language
        and language_policy == "zh_priority"
        and candidate_language not in {None, "zh"}
        and candidates
    ):
        # Strong non-Chinese detection still gets one bounded content check.
        # The candidate must materially outperform Chinese before it can
        # override the user's preference.
        probe_samples = _pcm16_to_float32(candidates[0][2])
        duration_ms = max(1, round(len(probe_samples) / max(1, sample_rate) * 1000))
        token_budget = max(24, min(64, math.ceil(duration_ms / 1000 * 4) + 12))
        zh_segments = speech._direct_transcribe_samples(
            probe_samples,
            sample_rate,
            language="zh",
            quality_profile="speed",
            max_new_tokens=token_budget,
        )
        candidate_segments = speech._direct_transcribe_samples(
            probe_samples,
            sample_rate,
            language=candidate_language,
            quality_profile="speed",
            max_new_tokens=token_budget,
        )
        _zh, _zr, _zf, zh_score = _score_segments(zh_segments, speech_ratio=candidates[0][0], language="zh")
        _candidate, _cr, _cf, candidate_score = _score_segments(
            candidate_segments,
            speech_ratio=candidates[0][0],
            language=candidate_language,
        )
        if candidate_score >= zh_score + 0.15:
            resolved_language = candidate_language
    component = accelerator.status()["components"]["audio"]
    _emit(
        {
            "event": "ready",
            "component": component,
            "detected_language": resolved_language,
            "language_candidates": detected,
        }
    )

    rejected_total = 0
    quality_scores: list[float] = []
    quality_flags: list[str] = []
    strongest_voiced_ratio = 0.0
    strongest_voiced_frame = 0
    rejected_candidate_units = 0
    verification_duration_ms = 0
    accepted_all: list[dict] = []
    with wave.open(str(wav_path), "rb") as handle:
        sample_rate = handle.getframerate()
        total_frames = handle.getnframes()
        chunk_frames = max(sample_rate, sample_rate * args.chunk_seconds)
        overlap_frames = min(chunk_frames // 2, sample_rate * args.overlap_seconds)
        step_frames = max(sample_rate, chunk_frames - overlap_frames)
        first_frame = min(total_frames, max(0, int(getattr(args, "start_frame", 0))))
        start_frame = first_frame
        index = 0
        available_frames = max(0, total_frames - first_frame)
        total_chunks = max(1, (max(available_frames - overlap_frames, 1) + step_frames - 1) // step_frames)
        max_chunks = max(0, int(getattr(args, "max_chunks", 0)))
        if max_chunks:
            total_chunks = min(total_chunks, max_chunks)
        strongest_empty_energy = 0.0
        strongest_empty_frame = first_frame
        recognized_segments = 0
        while start_frame < total_frames:
            if max_chunks and index >= max_chunks:
                break
            handle.setpos(start_frame)
            frame_count = min(chunk_frames, total_frames - start_frame)
            raw = handle.readframes(frame_count)
            if not raw:
                break
            samples = _pcm16_to_float32(raw)
            base_ms = round(start_frame / sample_rate * 1000)
            end_frame = start_frame + len(samples)
            end_ms = round(end_frame / sample_rate * 1000)
            lower_ms = base_ms + (args.overlap_seconds * 500 if start_frame else 0)
            upper_ms = end_ms - (args.overlap_seconds * 500 if end_frame < total_frames else 0)
            energy = _sample_energy(samples)
            segments = []
            if args.segmentation == "continuous":
                regions = [(0, len(raw) // 2, pcm16_speech_ratio(raw, sample_rate, mode=2))]
            else:
                regions = pcm16_voiced_regions(raw, sample_rate, mode=2)
                if not regions and energy > 1e-6:
                    regions = pcm16_voiced_regions(raw, sample_rate, mode=1)
            windows: list[tuple[list[float], float, int, int]] = []
            for region_start, region_end, speech_ratio in regions:
                if speech_ratio < 0.08 and args.segmentation != "continuous":
                    continue
                if speech_ratio > strongest_voiced_ratio:
                    strongest_voiced_ratio = speech_ratio
                    strongest_voiced_frame = start_frame + region_start
                window_raw = raw[region_start * 2 : region_end * 2]
                window_samples = _pcm16_to_float32(window_raw)
                window_base_ms = round((start_frame + region_start) / sample_rate * 1000)
                window_duration_ms = max(1, round((region_end - region_start) / sample_rate * 1000))
                windows.append((window_samples, speech_ratio, window_base_ms, window_duration_ms))
            # Stateful Whisper IRs on Intel GPU share decoder variables across
            # requests.  Concurrent/batched generation can leave the first
            # sequence waiting on an unresolved state update, so keep GPU
            # decoding strictly one window at a time.  The encoder still runs
            # on GPU; this trades theoretical throughput for deterministic
            # first-segment latency and avoids any CPU fallback.
            batch_size = 1
            chunk_inference_seconds = 0.0
            for offset in range(0, len(windows), batch_size):
                window_batch = windows[offset:offset + batch_size]
                window_seconds = len(window_batch[0][0]) / max(1, sample_rate)
                token_budget = max(24, min(96, math.ceil(window_seconds * 4) + 12))
                _emit(
                    {
                        "event": "decode_start",
                        "chunk_index": index + 1,
                        "window_index": offset + 1,
                        "window_seconds": round(window_seconds, 2),
                        "max_new_tokens": token_budget,
                        "device": args.device,
                        "num_beams": 1 if args.device == "GPU" else speech.generation_beams(quality_profile),
                        "batch_size": len(window_batch),
                        "cache": speech.has_decoder_cache(),
                    }
                )
                inference_started = time.monotonic()
                decoded_batch = speech._direct_transcribe_batch_samples(
                    [item[0] for item in window_batch],
                    sample_rate,
                    language=resolved_language,
                    quality_profile=quality_profile,
                    max_new_tokens=token_budget,
                )
                chunk_inference_seconds += time.monotonic() - inference_started
                for (_window_samples, speech_ratio, window_base_ms, window_duration_ms), raw_segments in zip(
                    window_batch, decoded_batch, strict=True
                ):
                    scored, rejected, flags, candidate_score = _score_segments(
                        raw_segments,
                        speech_ratio=speech_ratio,
                        language=resolved_language,
                    )
                    raw_units = sum(
                        character.isalnum()
                        for segment in raw_segments
                        for character in str(segment.get("text") or "")
                    )
                    if rejected and raw_units > rejected_candidate_units:
                        rejected_candidate_units = raw_units
                        verification_duration_ms = window_duration_ms
                    rejected_total += rejected
                    quality_flags.extend(flags)
                    quality_scores.append(candidate_score)
                    elapsed = time.monotonic() - inference_started
                    _emit(
                        {
                            "event": "window_result",
                            "chunk_index": index + 1,
                            "window_index": offset + 1,
                            "start_ms": window_base_ms,
                            "duration_ms": window_duration_ms,
                            "speech_ratio": round(speech_ratio, 4),
                            "language_candidates": detected,
                            "forced_language": resolved_language,
                            "raw_output": raw_segments,
                            "accepted_output": scored,
                            "quality_score": candidate_score,
                            "quality_flags": flags,
                            "rejected_segments": rejected,
                            "device": args.device,
                            "beam": 1 if args.device == "GPU" else speech.generation_beams(quality_profile),
                            "elapsed_seconds": round(elapsed, 3),
                            "rtf": round(elapsed / max(0.001, window_duration_ms / 1000), 3),
                            "segmentation": args.segmentation,
                        }
                    )
                    for segment in scored:
                        segment["start_ms"] += window_base_ms
                        segment["end_ms"] += window_base_ms
                        if segment["end_ms"] <= segment["start_ms"]:
                            segment["end_ms"] = segment["start_ms"] + 1
                        midpoint = (segment["start_ms"] + segment["end_ms"]) // 2
                        if lower_ms <= midpoint <= upper_ms:
                            segments.append(segment)
                            accepted_all.append(dict(segment))
            recognized_segments += len(segments)
            if not segments:
                if energy > strongest_empty_energy:
                    strongest_empty_energy = energy
                    strongest_empty_frame = start_frame
            index += 1
            _emit(
                {
                    "event": "chunk",
                    "index": index,
                    "total": total_chunks,
                    "fraction": min(
                        1.0,
                        index / total_chunks if max_chunks else end_frame / total_frames if total_frames else 1.0,
                    ),
                    "chunk_index": index,
                    "window_count": len(windows),
                    "media_seconds": round(frame_count / max(1, sample_rate), 3),
                    "inference_seconds": round(chunk_inference_seconds, 3),
                    "rtf": round(chunk_inference_seconds / max(0.001, frame_count / max(1, sample_rate)), 3),
                    "segments": segments,
                }
            )
            start_frame += step_frames
    if args.device == "GPU" and recognized_segments == 0 and strongest_voiced_ratio >= 0.05:
        stage = "low_quality_result" if rejected_total else "empty_result"
        raise SpeechStageError(
            stage,
            "GPU 音频结果未通过质量校验" if rejected_total else "GPU 完整识别未返回文字或时间片段",
            {
                "verification_start_frame": strongest_voiced_frame or strongest_empty_frame,
                "sample_rate": sample_rate,
                "gpu_text_units": rejected_candidate_units,
                "verification_duration_ms": verification_duration_ms,
                "gpu_quality_score": (
                    round(sum(quality_scores) / len(quality_scores), 3) if quality_scores else None
                ),
                "quality_flags": list(dict.fromkeys(quality_flags)),
                "detected_language": resolved_language,
                "language_candidates": detected,
                "requested_device": args.device,
                "actual_device": component.get("actual_device") or component.get("device") or args.device,
                "primary_backend": "direct_generate",
                "model_variant": model_variant,
                "num_beams": 1 if args.device == "GPU" else speech.generation_beams(quality_profile),
                "segmentation": "webrtcvad",
            },
        )
    aggregate = aggregate_transcript_quality(
        accepted_all,
        base_score=round(sum(quality_scores) / len(quality_scores), 3) if quality_scores else None,
        base_flags=quality_flags,
    )
    _emit(
        {
            "event": "complete",
            "detected_language": resolved_language,
            "quality_score": aggregate.score,
            "rejected_segments": rejected_total,
            "quality_flags": list(aggregate.flags),
            "inference_diagnostics": {
                "requested_device": args.device,
                "actual_device": component.get("actual_device") or component.get("device") or args.device,
                "primary_backend": "direct_generate",
                "model_variant": model_variant,
                "num_beams": 1 if args.device == "GPU" else speech.generation_beams(quality_profile),
                "segmentation": args.segmentation,
                "quality_score_semantics": "rule_check",
                "language_candidates": detected,
                "selected_language": resolved_language,
                "fallback_scope": None,
                "fallback_reason": None,
            },
        }
    )
    return 0


def main() -> int:
    args = _arguments()
    _prepare_process(args.cpu_threads)
    try:
        return run(args)
    except Exception as exc:
        _emit(
            {
                "event": "error",
                "type": type(exc).__name__,
                "stage": exc.stage if isinstance(exc, SpeechStageError) else None,
                "message": str(exc)[:1600],
                "details": exc.details if isinstance(exc, SpeechStageError) else {},
            }
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
