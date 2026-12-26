#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["huggingface_hub", "safetensors", "numpy"]
# ///
"""Resources/meaning.words: how near two texts are in meaning, for menus and Rewind (Search/Meaning.swift).

potion-base-8M's table: 29,528 pieces of words, each in 256 numbers. A text's meaning is the sum of its pieces', so nothing runs but
a look-up. Little endian: UInt32 pieces, UInt32 dimensions; Int8 rows; then the pieces, one a line, in the rows' order."""
import json, struct
from pathlib import Path
import numpy as np
from huggingface_hub import hf_hub_download
from safetensors.numpy import load_file

get = lambda name: hf_hub_download("minishlab/potion-base-8M", name)
tensors = load_file(get("model.safetensors")); print({k: (v.shape, v.dtype) for k, v in tensors.items()})
rows = tensors["embeddings"]; assert set(tensors) == {"embeddings"}
rows = np.rint(rows / np.abs(rows).max() * 127).astype(np.int8)
vocabulary = json.load(open(get("tokenizer.json")))["model"]["vocab"]
pieces = [p for p, _ in sorted(vocabulary.items(), key=lambda x: x[1])]; assert len(pieces) == len(rows) and not any("\n" in p for p in pieces)
out = Path(__file__).resolve().parent.parent / "Resources/meaning.words"
out.write_bytes(struct.pack("<2I", *rows.shape) + rows.tobytes() + "\n".join(pieces).encode()); print(out.stat().st_size)
