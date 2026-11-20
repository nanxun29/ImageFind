import json

import pytest
from imagefind.model_validation import validate_sentence_transformer_root


def tree(root, **config):
    root.mkdir(exist_ok=True)
    (root / "modules.json").write_text(json.dumps([{"path": "", "type": "Transformer"}]))
    (root / "config.json").write_text(json.dumps({"architectures": ["XLMRobertaModel"], **config}))


@pytest.mark.parametrize(
    "key,value",
    [
        ("auto_map", {"AutoConfig": "untrusted.Config"}),
        ("custom_generate", "attacker/code"),
        ("chat_template", "../../escape"),
        ("chat_templates", {"../../escape": "bad"}),
        ("_attn_implementation", "repo/remote-kernel"),
        ("architectures", ["LightGlueModel"]),
        ("activation_function", "os.system"),
        ("model_type", "xclip"),
        ("chat_template_file", "../../escape"),
    ],
)
def test_rejects_unsupported_model_execution_and_template_paths(tmp_path, key, value):
    tree(tmp_path, **{key: value})
    with pytest.raises(ValueError):
        validate_sentence_transformer_root(tmp_path)


@pytest.mark.parametrize("relative", ["../outside", "/tmp/outside", "..\\outside"])
def test_module_path_cannot_escape_root(tmp_path, relative):
    tree(tmp_path)
    (tmp_path / "modules.json").write_text(json.dumps([{"path": relative, "type": "Transformer"}]))
    with pytest.raises(ValueError):
        validate_sentence_transformer_root(tmp_path)


def test_scripts_symlinks_and_external_modules_are_rejected(tmp_path):
    tree(tmp_path)
    (tmp_path / "loader.py").write_text('raise RuntimeError("must never execute")')
    with pytest.raises(ValueError):
        validate_sentence_transformer_root(tmp_path)
    (tmp_path / "loader.py").unlink()
    (tmp_path / "external.json").symlink_to("/etc/passwd")
    with pytest.raises(ValueError):
        validate_sentence_transformer_root(tmp_path)
    (tmp_path / "external.json").unlink()
    (tmp_path / "modules.json").write_text('[{"path":"","type":"external.Transformer"}]')
    with pytest.raises(ValueError):
        validate_sentence_transformer_root(tmp_path)


def test_supported_encoder_config_and_modules_remain_valid(tmp_path):
    tree(tmp_path)
    validate_sentence_transformer_root(tmp_path)
    (tmp_path / "modules.json").write_text('[{"path":"","type":"sentence_transformers.models.Transformer"}]')
    validate_sentence_transformer_root(tmp_path)


def test_official_multilingual_clip_distilbert_encoder_is_supported(tmp_path):
    tree(tmp_path, architectures=["DistilBertModel"], model_type="distilbert")
    validate_sentence_transformer_root(tmp_path)


def test_clip_nested_config_can_omit_architectures(tmp_path):
    tree(
        tmp_path,
        architectures=["CLIPModel"],
        model_type="clip",
        text_config={"architectures": None, "model_type": "clip_text_model"},
        vision_config={"architectures": None, "model_type": "clip_vision_model"},
    )
    validate_sentence_transformer_root(tmp_path)


def test_sentence_transformer_wrapper_type_is_limited_to_wrapper_config(tmp_path):
    tree(tmp_path)
    (tmp_path / "config_sentence_transformers.json").write_text('{"model_type":"SentenceTransformer"}')
    validate_sentence_transformer_root(tmp_path)
    (tmp_path / "config.json").write_text('{"model_type":"SentenceTransformer"}')
    with pytest.raises(ValueError):
        validate_sentence_transformer_root(tmp_path)
