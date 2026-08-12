from __future__ import annotations

import asyncio
import gc
import json
import logging
import os
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import wave
import xml.etree.ElementTree as ET
from collections.abc import Callable
from pathlib import Path

from .accelerator import AcceleratorService
from .ai import ModelUnavailable
from .database import Database, utcnow
from .jobs import JobCancelled, JobQueue, JobRetry
from .media import MediaInput, MediaService
from .runtime import RuntimeToolManager
from .speech_quality import aggregate_transcript_quality, normalize_language, transcript_quality_state
from .text import search_tokens

logger = logging.getLogger(__name__)
ProgressCallback = Callable[[float, str], None]
SPEECH_INDEX_REVISION = 5


class SpeechStageError(RuntimeError):
    def __init__(self, stage: str, message: str, details: dict | None = None):
        super().__init__(message)
        self.stage = stage
        self.details = dict(details or {})


class TranscriptionSegments(list):
    """List-compatible result carrying quality metadata from the worker."""

    def __init__(
        self,
        values=(),
        *,
        detected_language: str | None = None,
        quality_score: float | None = None,
        rejected_segments: int = 0,
        quality_flags: list[str] | tuple[str, ...] = (),
        diagnostics: dict | None = None,
    ):
        super().__init__(values)
        self.detected_language = detected_language
        self.quality_score = quality_score
        self.rejected_segments = max(0, int(rejected_segments))
        self.quality_flags = list(dict.fromkeys(str(flag) for flag in quality_flags if flag))
        self.diagnostics = dict(diagnostics or {})


class SpeechService:
    """Lazy OpenVINO Whisper transcription with disposable PCM work files."""

    def __init__(
        self,
        settings,
        accelerator: AcceleratorService | None = None,
        tools: RuntimeToolManager | None = None,
    ):
        self.settings = settings
        self.accelerator = accelerator or AcceleratorService(settings)
        self.tools = tools
        self._pipeline = None
        self._model = None
        self._processor = None
        self._pipeline_device: str | None = None
        self._decoder_cache_signature: tuple[tuple[str, int, int], ...] | None = None
        self._decoder_cache_available = False
        self._process_lock = threading.RLock()
        self._active_processes: set[subprocess.Popen] = set()

    def generation_beams(self, profile: str | None = None) -> int:
        selected = profile or self.settings.audio_quality_profile
        if self.settings.audio_model_variant == "medium":
            return {"speed": 1, "balanced": 2, "accuracy": 3}.get(selected, 2)
        return {"speed": 1, "balanced": 3, "accuracy": 5}.get(selected, 3)

    def effective_generation_beams(self, profile: str | None = None) -> int:
        """Return the beam count actually safe for the active backend."""

        if self._pipeline_device and self._pipeline_device.upper().startswith("GPU"):
            return 1
        return self.generation_beams(profile)

    def _generation_kwargs(
        self,
        *,
        language: str | None = None,
        profile: str | None = None,
        max_new_tokens: int | None = None,
    ) -> dict:
        # OpenVINO's stateful Whisper decoder on Intel iGPU does not support
        # Transformers beam-search efficiently: beam expansion repeatedly
        # clones the state variables and the first window can appear frozen
        # for minutes.  Keep the requested profile for CPU, but use the
        # hardware-safe greedy path on GPU.  This is still the same model and
        # does not constitute a CPU fallback.
        beams = self.effective_generation_beams(profile)
        max_tokens = int(max_new_tokens or self.settings.audio_max_new_tokens)
        if self._pipeline_device and self._pipeline_device.upper().startswith("GPU"):
            # A stateful Intel GPU decoder can fail to emit EOS for a short
            # voiced window.  Bounding the autoregressive loop prevents a
            # single 1-second window from monopolising the worker for the
            # full stall timeout while keeping inference on GPU.
            max_tokens = min(max_tokens, 96)
        values = {
            "task": "transcribe",
            "num_beams": beams,
            "max_new_tokens": max_tokens,
            "do_sample": False,
            "use_cache": True,
            "early_stopping": True,
        }
        normalized = normalize_language(language)
        if normalized:
            values["language"] = normalized
        return values

    @property
    def model_path(self) -> Path:
        root = self.settings.models_dir / "audio"
        selected = root / self.settings.audio_model_variant
        if selected.is_dir():
            return selected
        # 0.5.19 and earlier stored the Small snapshot directly under audio/.
        if self.settings.audio_model_variant == "small" and (root / "config.json").is_file():
            return root
        return selected

    def variant_path(self, variant: str) -> Path:
        root = self.settings.models_dir / "audio"
        if variant == "small" and (root / "config.json").is_file():
            return root
        return root / variant

    @staticmethod
    def missing_model_files(root: Path) -> list[str]:
        # Optimum can run Whisper with the encoder and the regular decoder.
        # decoder_with_past only enables generation caching and is not emitted
        # by every valid OpenVINO export, so do not reject an otherwise usable
        # model when that optional pair is absent.
        required = [
            "config.json",
            "preprocessor_config.json",
            "tokenizer_config.json",
            "openvino_encoder_model.xml",
            "openvino_encoder_model.bin",
            "openvino_decoder_model.xml",
            "openvino_decoder_model.bin",
        ]
        missing = [name for name in required if not (root / name).is_file()]
        if not any((root / name).is_file() for name in ("tokenizer.json", "vocab.json")):
            missing.append("tokenizer.json 或 vocab.json")
        return missing

    @staticmethod
    def has_separate_decoder_cache(root: Path) -> bool:
        return all(
            (root / name).is_file()
            for name in (
                "openvino_decoder_with_past_model.xml",
                "openvino_decoder_with_past_model.bin",
            )
        )

    @staticmethod
    def decoder_cache_ready(root: Path) -> bool:
        """Recognize both legacy split cache IRs and modern stateful decoders."""

        if SpeechService.has_separate_decoder_cache(root):
            return True
        decoder_xml = root / "openvino_decoder_model.xml"
        decoder_bin = root / "openvino_decoder_model.bin"
        if not decoder_xml.is_file() or not decoder_bin.is_file():
            return False
        try:
            with decoder_xml.open("rb") as source:
                for _, element in ET.iterparse(source, events=("start",)):
                    if element.attrib.get("type") in {"ReadValue", "Assign"}:
                        return True
                    element.clear()
        except (ET.ParseError, OSError):
            return False
        return False

    def has_decoder_cache(self) -> bool:
        watched = (
            "openvino_decoder_model.xml",
            "openvino_decoder_model.bin",
            "openvino_decoder_with_past_model.xml",
            "openvino_decoder_with_past_model.bin",
        )
        signature: list[tuple[str, int, int]] = []
        for name in watched:
            try:
                stat = (self.model_path / name).stat()
            except OSError:
                signature.append((name, -1, -1))
            else:
                signature.append((name, stat.st_size, stat.st_mtime_ns))
        current = tuple(signature)
        if current != self._decoder_cache_signature:
            self._decoder_cache_available = self.decoder_cache_ready(self.model_path)
            self._decoder_cache_signature = current
        return self._decoder_cache_available

    def ready(self) -> bool:
        return not self.missing_model_files(self.model_path)

    def reset(self) -> None:
        self.unload()
        self.accelerator.reset("audio")

    def unload(self) -> None:
        """Release the resident Whisper pipeline without erasing device health."""

        self._pipeline = None
        self._model = None
        self._processor = None
        self._pipeline_device = None
        # OpenVINO/Transformers objects can form cycles.  Waiting for a later
        # cyclic-GC pass keeps several GiB resident after install validation,
        # which in turn leaves the resource governor permanently paused.
        gc.collect()

    def close(self) -> None:
        with self._process_lock:
            processes = list(self._active_processes)
        for process in processes:
            self._stop_process(process)
        self.unload()

    def orphaned_worker_pids(self, proc_root: Path = Path("/proc")) -> list[int]:
        data_dir = str(self.settings.data_dir.resolve())
        current_uid = os.geteuid()
        result: list[int] = []
        try:
            entries = list(proc_root.iterdir())
        except OSError:
            return result
        for entry in entries:
            if not entry.name.isdigit() or int(entry.name) == os.getpid():
                continue
            try:
                status = (entry / "status").read_text(encoding="utf-8", errors="replace")
                values = {
                    key: value.strip()
                    for line in status.splitlines()
                    for key, separator, value in (line.partition(":"),)
                    if separator and key in {"PPid", "Uid"}
                }
                uid = int(values.get("Uid", "-1").split()[0])
                parent = int(values.get("PPid", "-1"))
                arguments = [
                    value.decode(errors="replace")
                    for value in (entry / "cmdline").read_bytes().split(b"\0")
                    if value
                ]
            except (OSError, ValueError, IndexError):
                continue
            if uid != current_uid or parent != 1:
                continue
            is_worker = any(
                arguments[index : index + 2] == ["-m", "imagefind.audio_worker"]
                for index in range(max(0, len(arguments) - 1))
            )
            same_data_dir = any(
                arguments[index] == "--data-dir" and arguments[index + 1] == data_dir
                for index in range(max(0, len(arguments) - 1))
            )
            if is_worker and same_data_dir:
                result.append(int(entry.name))
        return sorted(result)

    def cleanup_orphaned_workers(self) -> int:
        cleaned = 0
        for pid in self.orphaned_worker_pids():
            try:
                os.kill(pid, signal.SIGCONT)
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                continue
            except PermissionError:
                logger.warning("cannot stop orphaned audio worker pid=%s", pid)
                continue
            cleaned += 1
            logger.warning("stopped orphaned audio worker pid=%s", pid)
        return cleaned

    def cleanup_stale_workdirs(self, *, max_age_seconds: int = 86_400) -> int:
        """Remove abandoned audio extraction directories from prior crashes."""

        active_wavs: set[Path] = set()
        with self._process_lock:
            processes = list(self._active_processes)
        for process in processes:
            arguments = getattr(process, "args", ())
            if not isinstance(arguments, (list, tuple)):
                continue
            try:
                position = list(arguments).index("--wav")
                active_wavs.add(Path(arguments[position + 1]).resolve())
            except (ValueError, IndexError, OSError):
                continue
        now = time.time()
        cleaned = 0
        for candidate in self.settings.data_dir.glob("imagefind-audio-*"):
            try:
                if not candidate.is_dir() or any(path in active_wavs for path in candidate.glob("*.wav")):
                    continue
                if now - candidate.stat().st_mtime < max_age_seconds:
                    continue
                shutil.rmtree(candidate)
                cleaned += 1
            except OSError:
                logger.warning("cannot clean stale audio work directory %s", candidate)
        return cleaned

    def _ensure_medium_resources(self, requested: str) -> None:
        if self.settings.audio_model_variant != "medium":
            return
        if not requested.upper().startswith("GPU"):
            raise ModelUnavailable("Whisper Medium 仅支持 Intel GPU，不允许回退 CPU")
        values: dict[str, int] = {}
        try:
            for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
                key, separator, rest = line.partition(":")
                if separator:
                    values[key] = int(rest.strip().split()[0]) * 1024
        except (OSError, ValueError, IndexError):
            return
        model_bytes = sum(
            path.stat().st_size for path in self.model_path.rglob("*") if path.is_file() and not path.is_symlink()
        )
        reserve = max(
            int(self.settings.resource_memory_reserve_mb * 1024**2),
            int(values.get("MemTotal", 0) * self.settings.resource_memory_reserve_percent / 100),
        )
        required = max(4 * 1024**3, int(model_bytes * 1.5 + 1024**3))
        if values.get("MemAvailable", 0) - reserve < required:
            raise ModelUnavailable(
                f"Whisper Medium 可用内存不足：至少需要额外 {required / 1024**3:.1f} GiB，且需保留系统内存"
            )

    def _load(self):
        if not self.ready():
            raise ModelUnavailable("音频识别模型尚未安装")
        if self._pipeline is not None:
            return self._pipeline
        try:
            from optimum.intel.openvino import OVModelForSpeechSeq2Seq
            from transformers import AutoConfig, AutoProcessor, pipeline
        except ImportError as exc:
            raise ModelUnavailable("缺少 OpenVINO Whisper 运行依赖，请升级 ImageFind") from exc
        device = self.accelerator.device_for("audio")
        try:
            if device != "CPU":
                self._preflight_ir(device)
            return self._build_pipeline(
                device,
                AutoConfig,
                AutoProcessor,
                OVModelForSpeechSeq2Seq,
                pipeline,
            )
        except Exception as exc:
            stage = exc.stage if isinstance(exc, SpeechStageError) else "encoder_compile"
            device_failure = isinstance(exc, SpeechStageError) or self.accelerator.is_device_error(exc)
            if (
                self.settings.audio_model_variant != "medium"
                and device != "CPU"
                and device_failure
                and self.accelerator.fall_back("audio", exc, stage=stage)
            ):
                logger.warning("Whisper GPU model load failed; retrying on CPU", exc_info=True)
                try:
                    return self._build_pipeline(
                        "CPU",
                        AutoConfig,
                        AutoProcessor,
                        OVModelForSpeechSeq2Seq,
                        pipeline,
                    )
                except Exception as retry_exc:
                    self.accelerator.mark_unavailable("audio", retry_exc, stage=stage)
                    raise
            self.accelerator.mark_unavailable("audio", exc, stage=stage)
            raise

    def _preflight_ir(self, device: str) -> list[str]:
        try:
            import openvino as ov
        except ImportError as exc:
            raise SpeechStageError("device_discovery", "OpenVINO 运行时不可用") from exc
        core = ov.Core()
        stages = (
            ("encoder_compile", "openvino_encoder_model.xml"),
            ("decoder_compile", "openvino_decoder_model.xml"),
        )
        if self.has_separate_decoder_cache(self.model_path):
            stages += (("decoder_cache_compile", "openvino_decoder_with_past_model.xml"),)
        devices: list[str] = []
        for stage, name in stages:
            try:
                compiled = core.compile_model(self.model_path / name, device, self.accelerator.ov_config(device))
                actual = self.accelerator.execution_devices_from(compiled)
            except Exception as exc:
                raise SpeechStageError(stage, f"Whisper {stage} 失败：{type(exc).__name__}") from exc
            if not any(value.upper().startswith("GPU") for value in actual):
                raise SpeechStageError(stage, f"Whisper {name} 未在 GPU 上执行")
            for value in actual:
                if value not in devices:
                    devices.append(value)
        return devices

    def _build_pipeline(
        self,
        device,
        config_class,
        processor_class,
        model_class,
        pipeline_factory,
    ):
        model_path = self.model_path.resolve()
        config = config_class.from_pretrained(model_path, local_files_only=True)
        processor = processor_class.from_pretrained(model_path, local_files_only=True)
        # Optimum 2.1's public from_pretrained() tries to infer a Hugging Face
        # library even for an already exported local OpenVINO model. The
        # inference has no repository metadata to inspect and raises
        # HFValidationError. Loading through the pinned local implementation
        # with an explicit config avoids that network-oriented inference path.
        #
        # Do not use ``compile_only=True`` here. That mode is intended for a
        # pre-compiled inference-only object and drops part of the normal
        # Whisper generation wrapper. With the official stateful OpenVINO
        # decoder it can emit only the first word (or generate until timeout)
        # on both CPU and Intel GPU. ``compile=False`` still keeps loading lazy,
        # while a regular model object preserves generation state and returns
        # the complete transcript.
        use_cache = self.has_decoder_cache()
        model = model_class._from_pretrained(
            model_path,
            config=config,
            local_files_only=True,
            compile=False,
            compile_only=False,
            use_cache=use_cache,
            device=device,
            ov_config=self.accelerator.ov_config(device),
        )
        # The regular model wrapper compiles lazily. Device verification must
        # happen after that compile: checking EXECUTION_DEVICES while the
        # wrapper is still lazy returns an empty list and incorrectly marks a
        # healthy Intel GPU as a CPU fallback. Compiling here also moves the
        # potentially slow first-use step into the worker's explicit
        # "loading model" phase instead of making the first audio chunk look
        # stalled.
        compiler = getattr(model, "compile", None)
        if callable(compiler):
            try:
                compiler()
            except Exception as exc:
                raise SpeechStageError(
                    "decoder_compile",
                    f"Whisper 生成模型编译失败：{type(exc).__name__}",
                ) from exc
        self._model = model
        self._processor = processor
        self._pipeline = pipeline_factory(
            "automatic-speech-recognition",
            model=model,
            tokenizer=processor.tokenizer,
            feature_extractor=processor.feature_extractor,
            framework="pt",
        )
        self._pipeline_device = device
        reader = getattr(self.accelerator, "execution_devices_from", None)
        execution_devices = reader(model) if callable(reader) else [device]
        if device.upper().startswith("GPU") and not any(
            str(actual).upper().startswith("GPU") for actual in execution_devices
        ):
            raise SpeechStageError("decoder_compile", "OpenVINO 未确认 Whisper 子模型在 GPU 上执行")
        self.accelerator.mark_ready("audio", device, execution_devices)
        return self._pipeline

    def _detect_language_samples(self, samples, sample_rate: int) -> str | None:
        """Run Whisper's single-token language detector on one voiced sample."""

        self._load()
        model = self._model
        processor = self._processor
        if model is None or processor is None or not callable(getattr(model, "detect_language", None)):
            return None
        encoded = processor(
            samples,
            sampling_rate=sample_rate,
            return_tensors="pt",
            return_attention_mask=True,
        )
        input_features = getattr(encoded, "input_features", None)
        if input_features is None and isinstance(encoded, dict):
            input_features = encoded.get("input_features")
        if input_features is None:
            return None
        detected = model.detect_language(input_features=input_features)
        try:
            token_id = int(detected[0])
        except (IndexError, TypeError, ValueError):
            return None
        generation_config = getattr(model, "generation_config", None)
        mapping = getattr(generation_config, "lang_to_id", {}) if generation_config is not None else {}
        for token, value in dict(mapping or {}).items():
            if int(value) == token_id:
                return normalize_language(str(token).strip("<>|") or None)
        return None

    def _direct_transcribe_samples(
        self,
        samples,
        sample_rate: int,
        *,
        language: str | None = None,
        quality_profile: str | None = None,
        prompt_text: str = "",
        max_new_tokens: int | None = None,
    ) -> list[dict]:
        """Decode one worker-sized chunk through the model's native API.

        The Transformers ASR pipeline is useful for timestamp post-processing,
        but some Optimum/OpenVINO combinations can return a single implausible
        token from that wrapper while the same model's documented ``generate``
        path returns the full transcript.  Workers already split audio into
        bounded chunks, so a native no-timestamp decode is a safe compatibility
        fallback and can still be represented as one seekable chunk segment.
        """

        self._load()
        model = self._model
        processor = self._processor
        if model is None or processor is None:
            raise ModelUnavailable("音频模型原生解码器尚未加载")
        encoded = processor(
            samples,
            sampling_rate=sample_rate,
            return_tensors="pt",
            return_attention_mask=True,
        )
        input_features = getattr(encoded, "input_features", None)
        if input_features is None and isinstance(encoded, dict):
            input_features = encoded.get("input_features")
        if input_features is None:
            raise SpeechStageError("preprocess", "Whisper 处理器未返回 input_features")
        model_inputs = {"input_features": input_features}
        attention_mask = getattr(encoded, "attention_mask", None)
        if attention_mask is None and isinstance(encoded, dict):
            attention_mask = encoded.get("attention_mask")
        if attention_mask is not None:
            model_inputs["attention_mask"] = attention_mask
        generation_kwargs = self._generation_kwargs(
            language=language,
            profile=quality_profile,
            max_new_tokens=max_new_tokens,
        )
        if prompt_text:
            prompt_builder = getattr(processor, "get_prompt_ids", None)
            if callable(prompt_builder):
                generation_kwargs["prompt_ids"] = prompt_builder(prompt_text[-100:], return_tensors="pt")
        started = time.monotonic()
        logger.info(
            "audio gpu decode start device=%s samples=%s profile=%s beams=%s cache=%s",
            self._pipeline_device,
            len(samples),
            quality_profile or self.settings.audio_quality_profile,
            generation_kwargs.get("num_beams"),
            generation_kwargs.get("use_cache"),
        )
        generated = model.generate(
            **model_inputs,
            **generation_kwargs,
            return_timestamps=False,
        )
        decoded = processor.batch_decode(generated, skip_special_tokens=True)
        text = str(decoded[0] if decoded else "").strip()
        duration_ms = max(1, round(len(samples) / max(1, sample_rate) * 1000))
        units = sum(1 for character in text if character.isalnum())
        logger.info(
            "audio native compatibility decode completed device=%s units=%s duration_ms=%s elapsed_ms=%s",
            self._pipeline_device,
            units,
            duration_ms,
            round((time.monotonic() - started) * 1000),
        )
        return [{"text": text, "start_ms": 0, "end_ms": duration_ms}] if text else []

    def _direct_transcribe_batch_samples(
        self,
        samples_batch: list,
        sample_rate: int,
        *,
        language: str | None = None,
        quality_profile: str | None = None,
        max_new_tokens: int | None = None,
    ) -> list[list[dict]]:
        """Decode a small group of voiced windows in one GPU request.

        Whisper's encoder is substantially more efficient with a batch.  Keep
        this bounded by the selected GPU profile and fall back to the existing
        single-window path if a vendor runtime does not accept padded input.
        """
        if not samples_batch:
            return []
        if len(samples_batch) == 1:
            return [
                self._direct_transcribe_samples(
                    samples_batch[0],
                    sample_rate,
                    language=language,
                    quality_profile=quality_profile,
                    prompt_text="",
                    max_new_tokens=max_new_tokens,
                )
            ]
        self._load()
        model = self._model
        processor = self._processor
        if model is None or processor is None:
            raise ModelUnavailable("音频模型原生解码器尚未加载")
        try:
            encoded = processor(
                samples_batch,
                sampling_rate=sample_rate,
                return_tensors="pt",
                padding=True,
                return_attention_mask=True,
            )
            input_features = getattr(encoded, "input_features", None)
            if input_features is None and isinstance(encoded, dict):
                input_features = encoded.get("input_features")
            if input_features is None:
                raise SpeechStageError("preprocess", "Whisper 处理器未返回批量 input_features")
            model_inputs = {"input_features": input_features}
            attention_mask = getattr(encoded, "attention_mask", None)
            if attention_mask is None and isinstance(encoded, dict):
                attention_mask = encoded.get("attention_mask")
            if attention_mask is not None:
                model_inputs["attention_mask"] = attention_mask
            started = time.monotonic()
            logger.info(
                "audio batch decode start device=%s batch=%s beams=%s cache=%s",
                self._pipeline_device,
                len(samples_batch),
                self._generation_kwargs(
                    language=language,
                    profile=quality_profile,
                    max_new_tokens=max_new_tokens,
                ).get("num_beams"),
                True,
            )
            generated = model.generate(
                **model_inputs,
                **self._generation_kwargs(language=language, profile=quality_profile, max_new_tokens=max_new_tokens),
                return_timestamps=False,
            )
            decoded = processor.batch_decode(generated, skip_special_tokens=True)
            result: list[list[dict]] = []
            for index, text in enumerate(decoded):
                value = str(text).strip()
                duration_ms = max(1, round(len(samples_batch[index]) / max(1, sample_rate) * 1000))
                result.append([{"text": value, "start_ms": 0, "end_ms": duration_ms}] if value else [])
            if len(result) != len(samples_batch):
                raise RuntimeError("Whisper 批量输出数量不匹配")
            logger.info(
                "audio batch decode completed device=%s batch=%s elapsed_ms=%s",
                self._pipeline_device,
                len(samples_batch),
                round((time.monotonic() - started) * 1000),
            )
            return result
        except Exception:
            logger.warning("audio batch decode unsupported; using bounded single-window fallback", exc_info=True)
            return [
                self._direct_transcribe_samples(
                    samples,
                    sample_rate,
                    language=language,
                    quality_profile=quality_profile,
                    prompt_text="",
                    max_new_tokens=max_new_tokens,
                )
                for samples in samples_batch
            ]

    def verify_acceleration(self) -> dict:
        """Compile every local Whisper IR and run a short offline smoke sample."""

        import numpy as np

        self.reset()
        try:
            self._transcribe_samples(np.zeros(4000, dtype=np.float32), 16000)
            return dict(self.accelerator.status()["components"]["audio"])
        finally:
            # Validation must not pin Whisper in the API process.  Preserve
            # the verified accelerator status while releasing model memory.
            self.unload()

    def verify_acceleration_isolated(self, *, stall_seconds: int | None = None) -> dict:
        """Verify Whisper acceleration in a child process so native crashes do not kill the API."""

        if not self.ready():
            raise SpeechStageError("model_files", "音频识别模型不完整或未安装")
        if self.settings.audio_model_variant == "medium" and not self.accelerator.gpu_device:
            raise SpeechStageError("device_policy", "Whisper Medium 需要可用的 Intel GPU")
        self._ensure_medium_resources(self.accelerator.gpu_device or "GPU")
        self.reset()
        self.settings.data_dir.mkdir(parents=True, exist_ok=True)
        wav_path = None
        try:
            with tempfile.NamedTemporaryFile(
                suffix=".wav",
                prefix="audio-verify-",
                dir=self.settings.data_dir,
                delete=False,
            ) as handle:
                wav_path = Path(handle.name)
            with wave.open(str(wav_path), "wb") as handle:
                handle.setnchannels(1)
                handle.setsampwidth(2)
                handle.setframerate(16_000)
                handle.writeframes(b"\0\0" * 16_000)
            timeout = max(30, int(stall_seconds or min(self.settings.audio_gpu_stall_seconds, 120)))
            requested = self.accelerator.gpu_device or "GPU"
            self._isolated_transcribe_once(
                wav_path,
                requested,
                timeout,
                progress=None,
                max_chunks=1,
                language="zh",
            )
            return dict(self.accelerator.status()["components"]["audio"])
        finally:
            self.unload()
            if wav_path is not None:
                try:
                    wav_path.unlink(missing_ok=True)
                except OSError:
                    pass

    def verify_variant_acceleration_isolated(
        self,
        variant: str,
        *,
        stall_seconds: int | None = None,
    ) -> dict:
        """Validate a candidate variant without exposing it as globally active."""

        if variant not in {"small", "medium"}:
            raise ValueError("音频模型变体必须是 small 或 medium")
        if variant == self.settings.audio_model_variant:
            return self.verify_acceleration_isolated(stall_seconds=stall_seconds)
        copier = getattr(self.settings, "model_copy", None)
        if not callable(copier):
            raise RuntimeError("当前运行环境不支持安全切换音频模型")
        candidate_settings = copier(update={"audio_model_variant": variant})
        verifier = SpeechService(candidate_settings, self.accelerator, self.tools)
        try:
            return verifier.verify_acceleration_isolated(stall_seconds=stall_seconds)
        finally:
            verifier.close()

    def _transcribe_samples(
        self,
        samples,
        sample_rate: int,
        *,
        allow_non_silent_empty: bool = False,
        return_timestamps: bool = True,
        language: str | None = None,
        quality_profile: str | None = None,
        prompt_text: str = "",
    ) -> list[dict]:
        engine = self._load()
        generation_kwargs = self._generation_kwargs(language=language, profile=quality_profile)
        if prompt_text and self._processor is not None:
            prompt_builder = getattr(self._processor, "get_prompt_ids", None)
            if callable(prompt_builder):
                generation_kwargs["prompt_ids"] = prompt_builder(prompt_text[-100:], return_tensors="pt")
        arguments = {
            "chunk_length_s": 30,
            "stride_length_s": (4, 2),
            "return_timestamps": return_timestamps,
            "generate_kwargs": generation_kwargs,
            "return_language": True,
        }
        try:
            result = engine({"array": samples, "sampling_rate": sample_rate}, **arguments)
        except Exception as exc:
            if (
                self.settings.audio_model_variant != "medium"
                and self._pipeline_device != "CPU"
                and self.accelerator.fall_back("audio", exc, stage="inference")
            ):
                self._pipeline = None
                engine = self._load()
                result = engine({"array": samples, "sampling_rate": sample_rate}, **arguments)
            else:
                self.accelerator.mark_unavailable("audio", exc, stage="inference")
                raise
        duration_ms = max(1, round(len(samples) / max(1, sample_rate) * 1000))
        if isinstance(result, list):
            chunks = result
            full_text = ""
            result_keys = ["list"]
        elif isinstance(result, dict):
            chunks = result.get("chunks") or result.get("segments") or []
            full_text = str(result.get("text") or "").strip()
            result_keys = sorted(str(key) for key in result)[:20]
        else:
            chunks = []
            full_text = str(result or "").strip()
            result_keys = [type(result).__name__]
        logger.debug(
            "audio inference result shape keys=%s chunks=%s duration_ms=%s",
            result_keys,
            len(chunks) if isinstance(chunks, list) else -1,
            duration_ms,
        )
        if not chunks and full_text:
            return [{"text": full_text, "start_ms": 0, "end_ms": duration_ms}]
        segments = []
        for chunk in chunks:
            if not isinstance(chunk, dict):
                continue
            text = str(chunk.get("text") or "").strip()
            if not text:
                continue
            timestamps = chunk.get("timestamp") or chunk.get("timestamps")
            if isinstance(timestamps, dict):
                start = timestamps.get("start")
                end = timestamps.get("end")
            elif isinstance(timestamps, (list, tuple)) and len(timestamps) >= 2:
                start, end = timestamps[0], timestamps[1]
            else:
                start = chunk.get("start")
                end = chunk.get("end")
            if chunk.get("start_ms") is not None:
                start_ms = round(float(chunk["start_ms"]))
            else:
                start_ms = round(float(start or 0) * 1000)
            if chunk.get("end_ms") is not None:
                end_ms = round(float(chunk["end_ms"]))
            else:
                end_ms = round(float(end) * 1000) if end is not None else duration_ms
            start_ms = min(duration_ms, max(0, start_ms))
            end_ms = min(duration_ms, max(start_ms + 1, end_ms))
            segments.append(
                {
                    "text": text,
                    "start_ms": start_ms,
                    "end_ms": end_ms,
                    **({"language": normalize_language(chunk.get("language"))} if chunk.get("language") else {}),
                }
            )
        segments = self._normalize_segments(segments, duration_ms)
        if not segments and not allow_non_silent_empty:
            try:
                energy = sum(float(value) ** 2 for value in samples) / max(1, len(samples))
            except (TypeError, ValueError):
                energy = 0
            if energy > 1e-6:
                raise SpeechStageError(
                    "empty_result",
                    f"音频模型未返回文字或时间片段（返回字段：{','.join(result_keys)}）",
                )
        return segments

    @staticmethod
    def transcript_units(segments: list[dict]) -> int:
        """Measure searchable transcript content across languages.

        Counting Unicode letters and numbers makes the comparison useful for
        both unsegmented CJK text and space-delimited languages while ignoring
        timestamps, punctuation and whitespace.
        """

        return sum(1 for segment in segments for character in str(segment.get("text") or "") if character.isalnum())

    @staticmethod
    def _normalize_segments(segments: list[dict], duration_ms: int | None = None) -> list[dict]:
        normalized: list[dict] = []
        maximum = max(1, int(duration_ms)) if duration_ms is not None else None
        for item in sorted(segments, key=lambda value: (int(value.get("start_ms") or 0), value.get("text", ""))):
            text = str(item.get("text") or "").strip()
            if not text:
                continue
            start = max(0, int(item.get("start_ms") or 0))
            end = max(start + 1, int(item.get("end_ms") or start + 1))
            if maximum is not None:
                start = min(start, maximum - 1)
                end = min(maximum, max(start + 1, end))
            duplicate = (
                normalized
                and normalized[-1]["text"].casefold() == text.casefold()
                and start <= normalized[-1]["end_ms"]
            )
            if duplicate:
                normalized[-1]["end_ms"] = max(normalized[-1]["end_ms"], end)
                if item.get("quality_score") is not None:
                    normalized[-1]["quality_score"] = max(
                        float(normalized[-1].get("quality_score") or 0),
                        float(item["quality_score"]),
                    )
                continue
            value = {"text": text, "start_ms": start, "end_ms": end}
            if item.get("language"):
                value["language"] = normalize_language(item.get("language"))
            if item.get("quality_score") is not None:
                value["quality_score"] = round(float(item["quality_score"]), 3)
            normalized.append(value)
        return normalized

    @staticmethod
    def _stop_process(process: subprocess.Popen) -> None:
        if process.poll() is not None:
            return
        try:
            os.killpg(process.pid, signal.SIGCONT)
        except (OSError, ProcessLookupError):
            pass
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except (OSError, ProcessLookupError):
            process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (OSError, ProcessLookupError):
                process.kill()
            process.wait(timeout=5)

    def _isolated_transcribe(
        self,
        wav_path: Path,
        progress: ProgressCallback | None,
        cancelled: Callable[[], bool] | None = None,
        pause_reason: Callable[[], str | None] | None = None,
        paused: Callable[[str | None], None] | None = None,
        *,
        language: str | None = None,
        stream_language: str | None = None,
        quality_profile: str | None = None,
        language_policy: str | None = None,
    ) -> list[dict]:
        def as_result(value) -> TranscriptionSegments:
            return value if isinstance(value, TranscriptionSegments) else TranscriptionSegments(value)

        requested = self.accelerator.device_for("audio")
        selected_variant = self.settings.audio_model_variant
        # If Medium's GPU circuit is open (or the host has no GPU), keep the
        # queue moving with the installed Small model on the bounded CPU path.
        # This is a job-local downgrade; the user's Medium selection remains
        # intact and the next GPU probe can still use it.
        if selected_variant == "medium" and not requested.upper().startswith("GPU"):
            if self.variant_path("small").exists():
                selected_variant = "small"
                if progress:
                    progress(0.13, "Medium GPU 暂不可用，当前任务临时使用 Whisper Small CPU 识别")
            else:
                raise SpeechStageError("device_policy", "Whisper Medium 仅支持 Intel GPU，不允许回退 CPU")
        if selected_variant == "medium":
            self._ensure_medium_resources(requested)
        if requested.upper().startswith("GPU") and not self.has_decoder_cache():
            raise ModelUnavailable("Whisper OpenVINO 模型缺少可用的 stateful decoder，无法安全使用 GPU")
        try:
            result = as_result(self._isolated_transcribe_once(
                wav_path,
                requested,
                self.settings.audio_gpu_stall_seconds
                if requested.upper().startswith("GPU")
                else self.settings.audio_stall_seconds,
                progress,
                cancelled,
                pause_reason,
                paused,
                language=language,
                stream_language=stream_language,
                model_variant=selected_variant,
                quality_profile=quality_profile,
                language_policy=language_policy,
            ))
            if requested.upper().startswith("GPU"):
                actual = str(getattr(result, "diagnostics", {}).get("actual_device") or requested)
                self.accelerator.mark_inference_success("audio", requested, [actual])
            return result
        except SpeechStageError as exc:
            # A bounded CPU sample may diagnose an empty Small result, but a
            # GPU-started job is never fully rerun on CPU. Medium is GPU-only.
            if requested.upper().startswith("GPU") and exc.stage in {
                "empty_result",
                "low_quality_result",
            }:
                if self.settings.audio_model_variant == "medium":
                    raise
                low_quality = exc.stage == "low_quality_result"
                if progress:
                    progress(
                        0.92,
                        "GPU 识别结果过少，正在复核一个代表音频片段"
                        if low_quality
                        else "GPU 未返回语音结果，正在复核一个代表音频片段",
                    )
                self.accelerator.mark_verifying_cpu(
                    "audio",
                    reason=(
                        "GPU 识别文字明显过少，正在使用 CPU 复核"
                        if low_quality
                        else "GPU 未返回文字，正在使用 CPU 复核"
                    ),
                    stage=exc.stage,
                )
                verification_start_frame = max(0, int(exc.details.get("verification_start_frame") or 0))
                verification = as_result(self._isolated_transcribe_once(
                    wav_path,
                    "CPU",
                    self.settings.audio_stall_seconds,
                    progress,
                    cancelled,
                    pause_reason,
                    paused,
                    start_frame=verification_start_frame,
                    max_chunks=1,
                    verification=True,
                    transient_cpu=True,
                    language=language,
                    stream_language=stream_language,
                    quality_profile=quality_profile,
                    language_policy=language_policy,
                ))
                candidate_segments = self._normalize_segments(
                    exc.details.get("candidate_segments")
                    if isinstance(exc.details.get("candidate_segments"), list)
                    else []
                )
                gpu_units = max(0, int(exc.details.get("gpu_text_units") or 0))
                cpu_units = self.transcript_units(verification)
                cpu_is_better = bool(verification)
                if low_quality:
                    gpu_quality = float(exc.details.get("gpu_quality_score") or 0.0)
                    cpu_quality = float(getattr(verification, "quality_score", 0.0) or 0.0)
                    # Quality is the primary signal. Character count only
                    # breaks near-ties, so concise Chinese output is not
                    # penalized against a longer hallucinated candidate.
                    cpu_is_better = cpu_quality >= gpu_quality + 0.08
                    if abs(cpu_quality - gpu_quality) < 0.08:
                        cpu_is_better = cpu_units >= gpu_units + 4 and cpu_units >= max(6, gpu_units * 2)
                if cpu_is_better:
                    self.accelerator.mark_inference_success("audio", requested, [requested])
                    raise SpeechStageError(
                        "gpu_result_untrusted",
                        "GPU 识别结果未通过短片段复核；为保护设备未自动切换整部 CPU 识别",
                        {
                            **exc.details,
                            "cpu_verification_quality": getattr(verification, "quality_score", None),
                            "cpu_verification_units": cpu_units,
                        },
                    ) from exc
                self.accelerator.mark_inference_success("audio", requested, [requested])
                if progress:
                    progress(
                        0.96,
                        "CPU 复核未发现更完整结果，保留 GPU 识别内容"
                        if low_quality
                        else "GPU 与 CPU 均未检测到可识别语音",
                    )
                return TranscriptionSegments(
                    candidate_segments if low_quality else [],
                    detected_language=normalize_language(exc.details.get("detected_language")),
                    quality_score=exc.details.get("gpu_quality_score"),
                    rejected_segments=1 if low_quality else 0,
                    quality_flags=exc.details.get("quality_flags") or [],
                    diagnostics={
                        "requested_device": requested,
                        "actual_device": exc.details.get("actual_device") or requested,
                        "primary_backend": exc.details.get("primary_backend") or "direct_generate",
                        "language_candidates": exc.details.get("language_candidates") or [],
                        "selected_language": exc.details.get("detected_language"),
                        "fallback_scope": None,
                        "fallback_reason": None,
                        "gpu_quality_score": exc.details.get("gpu_quality_score"),
                        "cpu_verification_quality": getattr(verification, "quality_score", None),
                    },
                )
            if requested.upper().startswith("GPU") and self.accelerator.is_device_error(exc):
                self.accelerator.record_transient_failure("audio", exc, stage=exc.stage)
            raise
        except TimeoutError as exc:
            if requested.upper().startswith("GPU"):
                self.accelerator.record_transient_failure(
                    "audio", "GPU 音频识别首段无进展", stage="inference_stall"
                )
            raise exc

    def _isolated_transcribe_once(
        self,
        wav_path: Path,
        requested: str,
        stall_seconds: int,
        progress: ProgressCallback | None,
        cancelled: Callable[[], bool] | None = None,
        pause_reason: Callable[[], str | None] | None = None,
        paused: Callable[[str | None], None] | None = None,
        *,
        start_frame: int = 0,
        max_chunks: int = 0,
        verification: bool = False,
        transient_cpu: bool = False,
        language: str | None = None,
        stream_language: str | None = None,
        model_variant: str | None = None,
        quality_profile: str | None = None,
        language_policy: str | None = None,
    ) -> list[dict]:
        command = [
            sys.executable,
            "-m",
            "imagefind.audio_worker",
            "--data-dir",
            str(self.settings.data_dir),
            "--wav",
            str(wav_path),
            "--device",
            "GPU" if requested.upper().startswith("GPU") else "CPU",
            "--gpu-mode",
            str(self.accelerator.gpu_profile().get("mode") or self.settings.ai_gpu_mode),
            "--chunk-seconds",
            str(self.settings.audio_chunk_seconds),
            "--overlap-seconds",
            str(self.settings.audio_overlap_seconds),
            "--cpu-threads",
            str(self.settings.ai_cpu_threads),
            "--language-policy",
            language_policy or self.settings.audio_language_policy,
            "--quality-profile",
            quality_profile or self.settings.audio_quality_profile,
            "--model-variant",
            model_variant or self.settings.audio_model_variant,
        ]
        if language:
            command.extend(["--language", normalize_language(language) or language])
        if stream_language:
            command.extend(["--stream-language", normalize_language(stream_language) or stream_language])
        if start_frame > 0:
            command.extend(["--start-frame", str(start_frame)])
        if max_chunks > 0:
            command.extend(["--max-chunks", str(max_chunks)])
        if verification:
            command.extend(["--max-new-tokens", str(min(64, self.settings.audio_max_new_tokens))])
        error_file = tempfile.TemporaryFile(mode="w+t", encoding="utf-8")
        process = subprocess.Popen(
            command,
            stdout=subprocess.PIPE,
            stderr=error_file,
            text=True,
            encoding="utf-8",
            start_new_session=True,
        )
        with self._process_lock:
            self._active_processes.add(process)
        if process.stdout is None:
            self._stop_process(process)
            error_file.close()
            raise RuntimeError("无法读取音频识别进程输出")
        selector = selectors.DefaultSelector()
        selector.register(process.stdout, selectors.EVENT_READ)
        segments: list[dict] = []
        last_real_progress = time.monotonic()
        last_heartbeat = 0.0
        reported_progress = 0.92 if verification else 0.12
        reported_message = "CPU 复核正在加载音频模型" if verification else "正在加载音频模型"
        worker_error = ""
        worker_error_type = ""
        worker_error_stage = ""
        worker_error_details: dict = {}
        detected_language: str | None = None
        quality_score: float | None = None
        rejected_segments = 0
        quality_flags: list[str] = []
        diagnostics: dict = {}
        process_paused = False
        paused_at = 0.0
        try:
            while True:
                now = time.monotonic()
                if cancelled and cancelled():
                    self._stop_process(process)
                    raise JobCancelled("任务已取消")
                reason = pause_reason() if pause_reason else None
                if reason:
                    if not process_paused:
                        os.killpg(process.pid, signal.SIGSTOP)
                        process_paused = True
                        paused_at = now
                        if paused:
                            paused(reason)
                    time.sleep(min(1.0, self.settings.resource_sample_seconds))
                    continue
                if process_paused:
                    os.killpg(process.pid, signal.SIGCONT)
                    process_paused = False
                    last_real_progress += max(0.0, now - paused_at)
                    if paused:
                        paused(None)
                if now - last_real_progress > stall_seconds:
                    self._stop_process(process)
                    error_file.seek(0)
                    worker_diagnostics = error_file.read()[-1200:].strip()
                    raise TimeoutError(
                        f"音频识别连续 {max(1, stall_seconds // 60)} 分钟没有进展，已自动终止"
                        + (f"；子进程诊断：{worker_diagnostics}" if worker_diagnostics else "")
                    )
                if progress and now - last_heartbeat >= 5:
                    progress(
                        reported_progress,
                        f"{reported_message} · 本阶段已运行 {round(now - last_real_progress)} 秒",
                    )
                    last_heartbeat = now
                events = selector.select(timeout=1)
                for key, _ in events:
                    line = key.fileobj.readline()
                    if not line:
                        continue
                    try:
                        payload = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    event = payload.get("event")
                    if event == "ready":
                        component = payload.get("component") or {}
                        actual = str(component.get("actual_device") or component.get("device") or requested)
                        devices = component.get("execution_devices") or [actual]
                        if component.get("state") == "fallback" and not transient_cpu:
                            self.accelerator.fall_back(
                                "audio",
                                component.get("fallback_reason") or "子进程已回退 CPU",
                                stage=str(component.get("failure_stage") or "inference"),
                            )
                        if verification:
                            self.accelerator.mark_verifying_cpu(
                                "audio",
                                reason="正在使用 CPU 复核 GPU 音频识别结果",
                                stage="verification",
                            )
                        elif transient_cpu:
                            self.accelerator.mark_verifying_cpu(
                                "audio",
                                reason="当前视频正在使用 CPU 兜底识别",
                                stage="job_fallback",
                            )
                        else:
                            self.accelerator.mark_ready("audio", actual, devices)
                        last_real_progress = time.monotonic()
                        reported_message = f"音频模型已加载 · {actual}"
                        if progress:
                            progress(reported_progress, reported_message)
                    elif event == "chunk":
                        last_real_progress = time.monotonic()
                        segments.extend(payload.get("segments") or [])
                        fraction = max(0.0, min(1.0, float(payload.get("fraction") or 0)))
                        if verification:
                            reported_progress = 0.92 + fraction * 0.04
                            reported_message = (
                                f"CPU 复核音频片段 {payload.get('index', 0)}/{payload.get('total', 0)}"
                            )
                        else:
                            reported_progress = 0.12 + fraction * 0.84
                            reported_message = (
                                f"识别音频片段 {payload.get('index', 0)}/{payload.get('total', 0)}"
                            )
                        if progress:
                            progress(reported_progress, reported_message)
                    elif event == "decode_start":
                        reported_message = (
                            f"GPU 正在解码语音窗口 · 贪心解码 · {payload.get('window_seconds', 0)} 秒"
                            if requested.upper().startswith("GPU")
                            else "CPU 正在解码首段"
                        )
                        if progress:
                            progress(reported_progress, reported_message)
                    elif event == "error":
                        worker_error_type = str(payload.get("type") or "RuntimeError")
                        worker_error_stage = str(payload.get("stage") or "")
                        worker_error = str(payload.get("message") or "音频识别失败")
                        worker_error_details = (
                            dict(payload.get("details")) if isinstance(payload.get("details"), dict) else {}
                        )
                        last_real_progress = time.monotonic()
                    elif event == "complete":
                        detected_language = normalize_language(payload.get("detected_language"))
                        if payload.get("quality_score") is not None:
                            quality_score = float(payload["quality_score"])
                        rejected_segments = max(rejected_segments, int(payload.get("rejected_segments") or 0))
                        quality_flags.extend(str(flag) for flag in payload.get("quality_flags") or [] if flag)
                        if isinstance(payload.get("inference_diagnostics"), dict):
                            diagnostics.update(payload["inference_diagnostics"])
                        last_real_progress = time.monotonic()
                return_code = process.poll()
                if return_code is not None:
                    while True:
                        line = process.stdout.readline()
                        if not line:
                            break
                        try:
                            payload = json.loads(line)
                        except json.JSONDecodeError:
                            continue
                        if payload.get("event") == "chunk":
                            segments.extend(payload.get("segments") or [])
                        elif payload.get("event") == "error":
                            worker_error_type = str(payload.get("type") or "RuntimeError")
                            worker_error_stage = str(payload.get("stage") or "")
                            worker_error = str(payload.get("message") or "音频识别失败")
                            worker_error_details = (
                                dict(payload.get("details"))
                                if isinstance(payload.get("details"), dict)
                                else {}
                            )
                        elif payload.get("event") == "complete":
                            detected_language = normalize_language(payload.get("detected_language"))
                            if payload.get("quality_score") is not None:
                                quality_score = float(payload["quality_score"])
                            rejected_segments = max(
                                rejected_segments,
                                int(payload.get("rejected_segments") or 0),
                            )
                            quality_flags.extend(
                                str(flag) for flag in payload.get("quality_flags") or [] if flag
                            )
                            if isinstance(payload.get("inference_diagnostics"), dict):
                                diagnostics.update(payload["inference_diagnostics"])
                    if return_code:
                        error_file.seek(0)
                        detail = worker_error or error_file.read()[-1600:].strip() or "音频识别子进程异常退出"
                        if worker_error_type == "SpeechStageError":
                            if worker_error_stage == "low_quality_result":
                                worker_error_details["candidate_segments"] = self._normalize_segments(segments)
                            raise SpeechStageError(
                                worker_error_stage or "inference",
                                detail,
                                worker_error_details,
                            )
                        prefix = f"{worker_error_type}：" if worker_error else ""
                        raise RuntimeError(f"{prefix}{detail}")
                    return TranscriptionSegments(
                        self._normalize_segments(segments),
                        detected_language=detected_language,
                        quality_score=quality_score,
                        rejected_segments=rejected_segments,
                        quality_flags=quality_flags,
                        diagnostics=diagnostics,
                    )
        except BaseException:
            self._stop_process(process)
            raise
        finally:
            if process_paused and paused:
                paused(None)
            with self._process_lock:
                self._active_processes.discard(process)
            selector.close()
            process.stdout.close()
            error_file.close()

    def transcribe(
        self,
        media: MediaInput,
        probe: dict,
        progress: ProgressCallback | None = None,
        cancelled: Callable[[], bool] | None = None,
        pause_reason: Callable[[], str | None] | None = None,
        paused: Callable[[str | None], None] | None = None,
        language: str | None = None,
        quality_profile: str | None = None,
        language_policy: str | None = None,
    ) -> list[dict]:
        if not self.ready():
            raise ModelUnavailable("音频识别模型尚未安装")
        if not any(stream.get("codec_type") == "audio" for stream in probe["raw"].get("streams", [])):
            return []
        work = Path(tempfile.mkdtemp(prefix="imagefind-audio-", dir=self.settings.data_dir))
        wav_path = work / "primary.wav"
        audio_stream = next(
            (stream for stream in probe["raw"].get("streams", []) if stream.get("codec_type") == "audio"),
            {},
        )
        tags = audio_stream.get("tags") if isinstance(audio_stream.get("tags"), dict) else {}
        stream_language = normalize_language(tags.get("language"))
        try:
            ffmpeg = self.tools.ffmpeg() if self.tools is not None else self.settings.ffmpeg_path
            command = [ffmpeg, "-hide_banner", "-loglevel", "error"]
            command.extend(media.ffmpeg_args())
            command.extend(
                ["-map", "0:a:0", "-vn", "-sn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(wav_path)]
            )
            self._run_media(command)
            if progress:
                progress(0.12, "默认音轨提取完成")
            return self._isolated_transcribe(
                wav_path,
                progress,
                cancelled,
                pause_reason,
                paused,
                language=language,
                stream_language=stream_language,
                quality_profile=quality_profile,
                language_policy=language_policy,
            )
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def _run_media(self, command: list[str]) -> None:
        self.settings.data_dir.mkdir(parents=True, exist_ok=True)
        try:
            subprocess.run(command, check=True, capture_output=True, preexec_fn=lambda: os.nice(15))
        except FileNotFoundError as exc:
            raise RuntimeError(f"缺少媒体工具：{command[0]}") from exc
        except subprocess.CalledProcessError as exc:
            detail = exc.stderr.decode("utf-8", errors="replace")[-2000:]
            detail = MediaService._redact_media_error(detail)
            raise RuntimeError(f"音轨提取失败：{detail}") from exc


class AudioIndexer:
    def __init__(
        self,
        db: Database,
        jobs: JobQueue,
        media: MediaService,
        speech: SpeechService,
        models,
    ):
        self.db = db
        self.jobs = jobs
        self.media = media
        self.speech = speech
        self.models = models

    async def handle(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(
            self.index,
            job_id,
            payload["video_id"],
            payload.get("language"),
            payload.get("quality_profile"),
            payload.get("language_policy"),
            bool(payload.get("quality_repair")),
        )

    def _video(self, video_id: str) -> dict:
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT v.*,s.kind AS source_kind FROM videos v JOIN sources s ON s.id=v.source_id WHERE v.id=?",
                (video_id,),
            ).fetchone()
        if not row:
            raise KeyError(f"视频不存在：{video_id}")
        return dict(row)

    def index(
        self,
        job_id: str,
        video_id: str,
        language: str | None = None,
        quality_profile: str | None = None,
        language_policy: str | None = None,
        quality_repair: bool = False,
    ) -> None:
        video = self._video(video_id)
        version = self.models.runnable_component_versions().get("audio")
        if not video["available"] or not version or video["basic_fingerprint"] != video["fingerprint"]:
            return
        self.jobs.update(job_id, 0.02, "准备识别默认音轨")
        def cache_progress(received: int, total: int) -> None:
            value = received / total if total else 0
            self.jobs.update(job_id, 0.02 + value * 0.08, f"复用或缓存远程媒体 {value:.0%}")

        media_lease = self.media.acquire_input(
            video,
            progress=cache_progress,
            cancelled=lambda: self.jobs._cancel_requested(job_id),
        )
        media_input = media_lease.input
        def progress(value: float, message: str) -> None:
            self.jobs.update(job_id, value, message)

        def pause_reason() -> str | None:
            if self.jobs.governor is None:
                return None
            return self.jobs.governor.pressure_reason(running=True)

        def paused(reason: str | None) -> None:
            self.jobs.set_pause_reason(job_id, reason)

        try:
            probe = self.media.probe(media_input)
            try:
                try:
                    segments = self.speech.transcribe(
                        media_input,
                        probe,
                        progress,
                        cancelled=lambda: self.jobs._cancel_requested(job_id),
                        pause_reason=pause_reason,
                        paused=paused,
                        language=language,
                        quality_profile=quality_profile,
                        language_policy=language_policy,
                    )
                except ModelUnavailable as exc:
                    if "Whisper Medium 可用内存不足" in str(exc):
                        raise JobRetry(f"{exc}；资源释放后自动重试", delay_seconds=120) from exc
                    raise
            finally:
                # Whisper is the largest resident model. Release it after each
                # video so OCR/visual tasks do not inherit its memory footprint,
                # while preserving a proven fallback. Resetting accelerator
                # health here made every video repeat the same failed GPU attempt.
                self.speech.unload()
        finally:
            media_lease.close()
        self.jobs.set_diagnostics(job_id, getattr(segments, "diagnostics", {}))
        self.jobs.checkpoint(job_id, "正在保存音频识别结果")
        detected_language = normalize_language(getattr(segments, "detected_language", None) or language)
        quality_score = getattr(segments, "quality_score", None)
        rejected_segments = int(getattr(segments, "rejected_segments", 0) or 0)
        quality_flags = list(getattr(segments, "quality_flags", []) or [])
        aggregate_quality = aggregate_transcript_quality(
            segments, base_score=quality_score, base_flags=quality_flags
        )
        quality_score = aggregate_quality.score
        quality_flags = list(aggregate_quality.flags)
        quality_state = transcript_quality_state(
            quality_score,
            len(segments),
            rejected_segments,
            quality_flags,
        )
        def save_segments(conn) -> None:
            old_entries = conn.execute(
                "SELECT id FROM text_entries WHERE video_id=? AND kind='audio'", (video_id,)
            ).fetchall()
            for row in old_entries:
                conn.execute("DELETE FROM text_fts WHERE entry_id=?", (row["id"],))
            conn.execute("DELETE FROM text_entries WHERE video_id=? AND kind='audio'", (video_id,))
            for segment in segments:
                entry_id = str(uuid.uuid4())
                tokens = " ".join(search_tokens(segment["text"]))
                conn.execute(
                    "INSERT INTO text_entries(id,video_id,frame_id,kind,start_ms,end_ms,raw_text,tokens,language,"
                    "quality_score,created_at) VALUES(?,?,NULL,'audio',?,?,?,?,?,?,?)",
                    (
                        entry_id,
                        video_id,
                        segment["start_ms"],
                        segment["end_ms"],
                        segment["text"],
                        tokens,
                        normalize_language(segment.get("language") or detected_language),
                        float(segment.get("quality_score") or quality_score or 1),
                        utcnow(),
                    ),
                )
                # Risky transcripts remain visible for diagnosis and playback,
                # but repeated hallucinations must not pollute global search.
                if tokens and quality_state != "low_quality":
                    conn.execute("INSERT INTO text_fts(entry_id,tokens) VALUES(?,?)", (entry_id, tokens))
            conn.execute(
                "UPDATE videos SET audio_model_version=?,audio_index_revision=?,audio_detected_language=?,"
                "audio_quality_score=?,audio_rejected_segments=?,audio_quality_flags_json=?,"
                "audio_quality_repair_revision=CASE WHEN ?<>0 THEN ? "
                "ELSE audio_quality_repair_revision END,updated_at=? "
                "WHERE id=? AND fingerprint=basic_fingerprint",
                (
                    version,
                    SPEECH_INDEX_REVISION,
                    detected_language,
                    quality_score,
                    rejected_segments,
                    json.dumps(quality_flags, ensure_ascii=False, separators=(",", ":")),
                    int(quality_repair),
                    SPEECH_INDEX_REVISION,
                    utcnow(),
                    video_id,
                ),
            )
        # Transcription can take minutes. A short external SQLite writer lock
        # at the final commit must not discard that work and start it again.
        self.db.write_with_retry(save_segments)
        if (
            quality_state == "low_quality"
            and not quality_repair
            and int(video.get("audio_quality_repair_revision") or 0) < SPEECH_INDEX_REVISION
        ):
            self.jobs.enqueue(
                "transcribe_audio",
                {
                    "video_id": video_id,
                    "quality_profile": "accuracy",
                    "language_policy": "auto",
                    "quality_repair": True,
                },
                dedupe_key=f"audio-quality-repair:{video_id}:r{SPEECH_INDEX_REVISION}",
                priority=25,
            )
        self.jobs.update(
            job_id,
            1,
            f"音频识别完成：{len(segments)} 个时间片段（{quality_state}）"
            + (f"，过滤 {rejected_segments} 个疑似误识别片段" if rejected_segments else "")
            if segments
            else "未检测到可识别语音，未生成时间片段",
        )
