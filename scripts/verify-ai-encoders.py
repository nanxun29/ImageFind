"""Verify supported local encoders using an independently prepared AI environment."""


def main():
    import json
    import os

    os.environ.setdefault("HF_HUB_OFFLINE", "1")
    os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")
    from pathlib import Path

    import numpy as np
    import torch
    import transformers
    from imagefind.ai import _load_local_openvino_sentence_transformer, _OpenVINOClipImageEncoder
    from imagefind.model_validation import validate_sentence_transformer_root
    from imagefind.models import ModelManager
    from PIL import Image
    from sentence_transformers import SentenceTransformer, models
    from transformers import (
        BertConfig,
        BertModel,
        BertTokenizerFast,
        CLIPConfig,
        CLIPImageProcessor,
        CLIPModel,
        CLIPProcessor,
        CLIPTokenizer,
    )

    torch.set_num_threads(2)
    import tempfile

    root = Path(tempfile.mkdtemp(prefix="imagefind-ai-encoders-"))
    text_raw = root / "bert"
    text_raw.mkdir(exist_ok=True)
    (text_raw / "vocab.txt").write_text("[PAD]\n[UNK]\n[CLS]\n[SEP]\n[MASK]\nhello\nworld\ntest\nvideo\n")
    BertTokenizerFast(
        vocab={token: index for index, token in enumerate((text_raw / "vocab.txt").read_text().splitlines())},
        model_max_length=32,
    ).save_pretrained(text_raw)
    config = BertConfig(
        vocab_size=9,
        hidden_size=16,
        num_hidden_layers=1,
        num_attention_heads=2,
        intermediate_size=32,
        max_position_embeddings=64,
    )
    torch.manual_seed(3)
    BertModel(config).save_pretrained(text_raw)
    wrapper = SentenceTransformer(modules=[models.Transformer(str(text_raw), max_seq_length=32), models.Pooling(16)])
    text_source = root / "text"
    wrapper.save_pretrained(str(text_source))
    validate_sentence_transformer_root(text_source)
    reference = wrapper.encode(["hello world", "test video hello"], normalize_embeddings=True)
    manager = ModelManager.__new__(ModelManager)
    text_dest = root / "text-export"
    import shutil

    shutil.rmtree(text_dest, ignore_errors=True)
    manager._export_visual_text_openvino(text_source, text_dest)
    loaded = _load_local_openvino_sentence_transformer(
        SentenceTransformer,
        text_dest,
        {
            "backend": "openvino",
            "local_files_only": True,
            "trust_remote_code": False,
            "model_kwargs": {"device": "CPU", "export": False, "subfolder": "openvino"},
        },
    )
    actual = loaded.encode(["hello world", "test video hello"], normalize_embeddings=True)
    assert actual.shape == (2, 16) and np.isfinite(actual).all()
    assert np.all(np.sum(reference * actual, axis=1) > 0.99)
    print("Real text encoder export, load and normalized inference passed", flush=True)
    from transformers import XLMRobertaConfig, XLMRobertaModel

    xlm_source = root / "xlm-text"
    shutil.copytree(text_source, xlm_source)
    XLMRobertaModel(
        XLMRobertaConfig(
            vocab_size=9,
            hidden_size=16,
            num_hidden_layers=1,
            num_attention_heads=2,
            intermediate_size=32,
            max_position_embeddings=64,
            pad_token_id=0,
        )
    ).save_pretrained(xlm_source)
    xlm_reference = SentenceTransformer(str(xlm_source), local_files_only=True, trust_remote_code=False).encode(
        ["hello world", "test video hello"], normalize_embeddings=True
    )
    xlm_dest = root / "xlm-export"
    manager._export_visual_text_openvino(xlm_source, xlm_dest)
    xlm_loaded = _load_local_openvino_sentence_transformer(
        SentenceTransformer,
        xlm_dest,
        {
            "backend": "openvino",
            "local_files_only": True,
            "trust_remote_code": False,
            "model_kwargs": {"device": "CPU", "export": False, "subfolder": "openvino"},
        },
    )
    xlm_actual = xlm_loaded.encode(["hello world", "test video hello"], normalize_embeddings=True)
    assert np.all(np.sum(xlm_reference * xlm_actual, axis=1) > 0.99)
    print("Real XLM-R text encoder export, load and inference passed", flush=True)

    image_source = root / "image"
    module = image_source / "0_CLIPModel"
    module.mkdir(parents=True)
    (image_source / "modules.json").write_text(
        json.dumps([{"idx": 0, "name": "0", "path": "0_CLIPModel", "type": "sentence_transformers.models.CLIPModel"}])
    )
    (module / "vocab.json").write_text(json.dumps({"<|startoftext|>": 0, "<|endoftext|>": 1, "a</w>": 2}))
    (module / "merges.txt").write_text("#version: 0.2\n")
    tokenizer = CLIPTokenizer(vocab=json.loads((module / "vocab.json").read_text()), merges=[], model_max_length=77)
    processor = CLIPProcessor(
        image_processor=CLIPImageProcessor(size={"shortest_edge": 32}, crop_size={"height": 32, "width": 32}),
        tokenizer=tokenizer,
    )
    processor.save_pretrained(module)
    clip = CLIPModel(
        CLIPConfig(
            text_config={
                "vocab_size": 3,
                "hidden_size": 16,
                "num_hidden_layers": 1,
                "num_attention_heads": 2,
                "intermediate_size": 32,
                "max_position_embeddings": 77,
                "bos_token_id": 0,
                "eos_token_id": 1,
            },
            vision_config={
                "hidden_size": 16,
                "num_hidden_layers": 1,
                "num_attention_heads": 2,
                "intermediate_size": 32,
                "image_size": 32,
                "patch_size": 16,
            },
            projection_dim=16,
        )
    )
    clip.save_pretrained(module)
    validate_sentence_transformer_root(image_source)
    image_dest = root / "image-export"
    shutil.rmtree(image_dest, ignore_errors=True)
    manager._export_visual_image_openvino(image_source, image_dest)
    encoder = _OpenVINOClipImageEncoder(image_dest, "CPU", {"INFERENCE_NUM_THREADS": 2})
    encoded = encoder.encode([Image.new("RGB", (64, 48), "red"), Image.new("RGB", (48, 64), "blue")])
    assert np.asarray(encoded).shape == (2, 16) and np.isfinite(encoded).all()
    assert np.allclose(np.linalg.norm(encoded, axis=1), 1, atol=1e-4)
    print("Real CLIP image export, load and normalized inference passed", flush=True)
    Path(os.environ.get("IMAGEFIND_AI_CHECK_RESULT", "/tmp/imagefind-ai-encoder-result.json")).write_text(
        json.dumps(
            {
                "torch": torch.__version__,
                "transformers": transformers.__version__,
                "text_encoder_verified": True,
                "image_encoder_verified": True,
                "xlm_roberta_verified": True,
                "fixture": "tiny locally initialized encoders; no production model weights",
            },
            indent=2,
        )
    )

    shutil.rmtree(root)


if __name__ == "__main__":
    main()
