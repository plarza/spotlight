#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["sentence-transformers", "wordfreq", "numpy", "regex"]
# ///
"""What the emoji search knows, made ahead of time so that searching runs no model:

  Resources/emoji.tsv       keywords from emojilib, emojibase and the shortcodes of GitHub, Slack and Discord, added to CLDR's
  Resources/emoji.meaning   where 131,072 English words, the lines of emoji-said.txt and every emoji lie in meaning

    Scripts/gen-emoji-meaning.py        again after either text file changed, and after Scripts/gen-emoji.swift

Meaning is that of mxbai-embed-large-v1, in the 128 directions that tell emoji apart best. A search looks its words up and
adds them; on phrases that stand nowhere in our data that beat running a small model on the Mac.
emoji.meaning, little endian: UInt32 dimensions, words, phrases, lines, emoji; Int8 rows of each in that order; where
each word begins and the last ends, UInt32 from the first; then the words themselves, sorted by their letters."""
import json, re, struct, sys, urllib.request
from pathlib import Path
import numpy as np, regex, wordfreq
from sentence_transformers import SentenceTransformer

RES = Path(__file__).resolve().parent.parent / "Resources"
DIMENSIONS, WORDS = 128, 131072

def bare(s): return "".join(c for c in s if c != "\ufe0f" and not 0x1F3FB <= ord(c) <= 0x1F3FF)
def fetch(path): return json.load(urllib.request.urlopen("https://cdn.jsdelivr.net/npm/" + path))
def plain(s):
    """As Emoji.swift reads what is typed."""
    return " ".join(re.sub(r"[^\w+ ]", " ", s.lower().replace("’", "'").replace("'", "").replace("_", " ").replace("-", " ")).split())

rows = [l.split("\t") for l in (RES / "emoji.tsv").read_text().splitlines()]
at = {bare(r[0]): n for n, r in enumerate(rows)}
words = [{w.replace("_", " ") for w in r[3].split(" ") if w} for r in rows]
def add(emoji, more):
    n = at.get(bare(emoji))
    if n is None: return
    for w in ([more] if isinstance(more, str) else more):
        w = plain(w)
        if len(w) > 1 and w not in ("emoji", plain(rows[n][2])): words[n].add(w)
for emoji, more in fetch("emojilib@4/dist/emoji-en-US.json").items(): add(emoji, more)
by_code = {}
for e in fetch("emojibase-data@latest/en/data.json"): by_code[e["hexcode"]] = e["emoji"]; add(e["emoji"], e.get("tags", []))
for source in ("github", "iamcal", "joypixels", "emojibase"):
    for code, more in fetch(f"emojibase-data@latest/en/shortcodes/{source}.json").items():
        if code in by_code: add(by_code[code], more)
for r, w in zip(rows, words):
    r[3] = " ".join(sorted({x.replace(" ", "_") for x in w if x != "emoji"}))
(RES / "emoji.tsv").write_text("".join("\t".join(r) + "\n" for r in rows))

lines = [l.split(": ")[0].split(", ") for l in (RES / "emoji-said.txt").read_text().splitlines() if l and l[0] != "#"]
phrases = [p for l in lines for p in l]
vocabulary = {w for p in phrases for w in plain(p).split()} | {w for r in rows for w in plain(r[2]).split()} | {x for w in words for k in w for x in plain(k).split()}
for w in wordfreq.top_n_list("en", 400_000):
    if len(vocabulary) >= WORDS: break
    if re.fullmatch(r"[a-z]{2,24}|\d", w): vocabulary.add(w)
vocabulary = sorted(vocabulary, key=str.encode)

model = SentenceTransformer("mixedbread-ai/mxbai-embed-large-v1", device=sys.argv[1] if len(sys.argv) > 1 else "mps").half()
def read(texts): return np.asarray(model.encode(texts, batch_size=256, normalize_embeddings=True, show_progress_bar=False), dtype=np.float32)
P, L = read([plain(p) for p in phrases]), read([", ".join(l) for l in lines])
D = read([r[2] + ", " + r[2] + ", " + ", ".join(sorted(plain(k) for k in w)[:12]) for r, w in zip(rows, words)])
middle = P.mean(0)
_, _, axes = np.linalg.svd(np.vstack([P, L, D]) - middle, full_matrices=False)
V = read(vocabulary)
def small(x, unit=True):
    x = (x - middle) @ axes[:DIMENSIONS].T
    return np.rint(x / np.linalg.norm(x, axis=1, keepdims=True) * 127) if unit else x
# A word keeps its length: in a phrase the word that says most pulls most.
W = small(V, unit=False); W = np.rint(W / np.abs(W).max() * 127)
with open(RES / "emoji.meaning", "wb") as f:
    f.write(struct.pack("<5I", DIMENSIONS, len(vocabulary), len(phrases), len(lines), len(rows)))
    for m in (W, small(P), small(L), small(D)): f.write(m.astype(np.int8).tobytes())
    f.write(b"\0" * (-f.tell() % 4))
    f.write(np.cumsum([0] + [len(w.encode()) for w in vocabulary]).astype("<u4").tobytes())
    f.write("".join(vocabulary).encode())
print(len(vocabulary), "words,", len(phrases), "phrases,", len(lines), "lines,", len(rows), "emoji")
