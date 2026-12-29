# Mitsume notices

SushI's optional Mitsume scorer is a Swift port of the forward CharLM scoring
used by mitsume-engine; the model files are not stored in this repository.

## mitsume-engine

- Upstream: https://github.com/sizumita/mitsume-engine (Apache License 2.0)
- The Swift scorer follows its `lm.shared` CharLM architecture (decoupled
  attention/FFN maps, GQA, NeoX RoPE, RMSNorm, SwiGLU and 2-band tied
  embeddings) and its exact forward scoring plan.
- The optional `config.json`, `vocab.json` and `model.safetensors` files are
  downloaded separately by `scripts/stage-mitsume.sh`.

## mitsume-v1-nano model

- Model: `sizumita/mitsume-v1-nano`
- Revision: `5a215cb9b37b307a8c61a879e15b4e9a82296b9a`
- Files:
  - `config.json`: SHA-256 `4eb058ebef9c0089b3802c73b163e7cd06eeaf9b7590e7e19475766f7349f2ca`
  - `vocab.json`: SHA-256 `14cc2904402d95ee037070133d0964663d34145d189dbc9997950d4d8c577bb7`
  - `model.safetensors`: SHA-256 `1033a6026f485999dbfff62eac9aed7956bcdbcb2ab6f8a6eace09eb7d6f9a79`
- Model files by the Mitsume authors: Apache License 2.0 (`Apache-2.0.txt`).
- `lexicon.dict` and `english.dat` are not bundled or loaded; SushI supplies
  its own candidates from its Mozc-derived dictionary.
