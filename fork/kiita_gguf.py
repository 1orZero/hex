#!/usr/bin/env python3
"""Build a Kiita GGUF from the official Cohere Transcribe 2 BF16 GGUF.

Kiita is the released Cohere Transcribe 2 checkpoint with a decoder LoRA
merged into its 11 linear projections per decoder layer; nothing else
changed. This copies the official GGUF (made by transcribe.cpp's validated
converter), swaps in Kiita's decoder projections bit-exactly, renames the
model, and adds `stt.cohere_v2.prompt.context_token_id`, which makes
transcribe.cpp feed the context prompt after <|startofcontext|>.

Every other Kiita decoder tensor must equal the official one (same base
checkpoint), and every swapped one must differ (the LoRA is merged), or the
script stops. transcribe.cpp's own converter targets a pre-release
Transformers API and does not run against Kiita's processor files.

usage: kiita_gguf.py BASE_BF16.gguf KIITA_DIR OUT.gguf --variant kiita-nano --name "Kiita Nano" --repo cattworks/kiita-nano
(needs gguf, numpy, safetensors, and torch; FORK.md, "Kiita", has the steps)
"""

import argparse
import re
import sys

import gguf
import numpy as np
import torch
from safetensors import safe_open

SRC = "model.transf_decoder._decoder."
LINEAR = {"q_proj": "q", "k_proj": "k", "v_proj": "v", "o_proj": "out"}
ATTN = {"self_attention": "self_attn", "cross_attention": "cross_attn"}
NORMS = {"self_norm": "norm_self", "cross_norm": "norm_cross", "ffn_norm": "norm_ff"}


def gguf_name(src: str) -> tuple[str, bool]:
    """The GGUF tensor name of a Kiita decoder tensor, and whether the LoRA targets it."""
    rest = src[len(SRC):]
    fixed = {
        "embedding.token_embedding.weight": "dec.embed.token.weight",
        "encoder_bridge.weight": "enc_dec_proj.weight",
        "final_norm.weight": "dec.final_norm.weight",
    }
    if rest in fixed:
        return fixed[rest], False
    m = re.fullmatch(r"layers\.(\d+)\.(\w+)\.weight", rest)
    if m and m.group(2) in NORMS:
        return f"dec.blocks.{m.group(1)}.{NORMS[m.group(2)]}.weight", False
    m = re.fullmatch(r"layers\.(\d+)\.(self_attention|cross_attention)\.(\w+)\.weight", rest)
    if m:
        block, attn, part = m.groups()
        if part in LINEAR:
            return f"dec.blocks.{block}.{ATTN[attn]}.{LINEAR[part]}.weight", True
        if part in ("q_norm", "k_norm"):
            return f"dec.blocks.{block}.{ATTN[attn]}.{part}.weight", False
    m = re.fullmatch(r"layers\.(\d+)\.ffn\.(gate_proj|up_proj|down_proj)\.weight", rest)
    if m:
        return f"dec.blocks.{m.group(1)}.ffn.{m.group(2)}.weight", True
    raise ValueError(f"unmapped Kiita decoder tensor {src}")


def raw_bf16(t: torch.Tensor, shape: tuple) -> np.ndarray:
    return t.contiguous().view(torch.int16).numpy().view(np.uint8).reshape(shape)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("base")
    ap.add_argument("kiita_dir")
    ap.add_argument("out")
    ap.add_argument("--variant", required=True)
    ap.add_argument("--name", required=True)
    ap.add_argument("--repo", required=True)
    args = ap.parse_args()

    reader = gguf.GGUFReader(args.base)
    tensors = {t.name: t for t in reader.tensors}
    replaced: dict[str, np.ndarray] = {}
    same = 0
    with safe_open(f"{args.kiita_dir}/model.safetensors", framework="pt") as st:
        for src in st.keys():
            if not src.startswith(SRC):
                continue
            name, targeted = gguf_name(src)
            base = tensors[name]
            kiita = st.get_tensor(src)
            if base.tensor_type == gguf.GGMLQuantizationType.BF16:
                if kiita.dtype != torch.bfloat16:
                    raise ValueError(f"{src}: {kiita.dtype}, expected bfloat16")
                data = raw_bf16(kiita, base.data.shape)
                equal = np.array_equal(data, base.data)
            elif base.tensor_type == gguf.GGMLQuantizationType.F32:
                data = None
                equal = np.array_equal(kiita.float().numpy().reshape(base.data.shape), base.data)
            else:
                raise ValueError(f"{name}: unexpected type {base.tensor_type.name}")
            if targeted and equal:
                raise ValueError(f"{name}: Kiita's LoRA target equals the base; wrong checkpoint?")
            if not targeted and not equal:
                raise ValueError(f"{name}: differs from the base; the base checkpoints don't match")
            if targeted:
                replaced[name] = data
            else:
                same += 1
    print(f"decoder: {len(replaced)} projections replaced, {same} tensors identical to the base")

    tokens = [str(bytes(reader.fields["tokenizer.ggml.tokens"].parts[i]), "utf-8")
              for i in reader.fields["tokenizer.ggml.tokens"].data]
    context_id = tokens.index("<|startofcontext|>")
    prefix = reader.fields["stt.cohere_v2.prompt.prefix_token_ids"].contents()
    if context_id not in prefix:
        raise ValueError(f"<|startofcontext|> ({context_id}) is not in the prompt prefix {prefix}")

    changes = {
        "general.name": args.name,
        "general.basename": "kiita",
        "general.author": "cattworks",
        "general.repo_url": f"https://huggingface.co/{args.repo}",
        "stt.variant": args.variant,
    }
    writer = gguf.GGUFWriter(args.out, arch=reader.fields["general.architecture"].contents(),
                             endianess=reader.endianess)
    for field in reader.fields.values():
        if field.name == gguf.Keys.General.ARCHITECTURE or field.name.startswith("GGUF."):
            continue
        kind = field.types[0]
        sub = field.types[-1] if kind == gguf.GGUFValueType.ARRAY else None
        value = changes.pop(field.name, field.contents())
        writer.add_key_value(field.name, value, kind, sub_type=sub)
    for key, value in changes.items():
        writer.add_string(key, value)
    writer.add_int32("stt.cohere_v2.prompt.context_token_id", context_id)

    for t in reader.tensors:
        writer.add_tensor_info(t.name, t.data.shape, t.data.dtype, t.data.nbytes, t.tensor_type)
    writer.write_header_to_file()
    writer.write_kv_data_to_file()
    writer.write_ti_data_to_file()
    for t in reader.tensors:
        writer.write_tensor_data(replaced.get(t.name, t.data), tensor_endianess=reader.endianess)
    writer.close()

    out = gguf.GGUFReader(args.out)
    for t in out.tensors:
        want = replaced.get(t.name, tensors[t.name].data)
        if not np.array_equal(t.data, want):
            raise ValueError(f"{t.name}: written data differs")
    print(f"wrote {args.out}: {len(out.tensors)} tensors, context token {context_id}, variant {args.variant}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
