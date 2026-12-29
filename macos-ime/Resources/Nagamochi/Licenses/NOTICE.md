# Nagamochi runtime notices

This optional runtime is not stored in the SushI repository; `build.sh` includes
it when `macos-ime/build/nagamochi` is staged with
`scripts/stage-nagamochi.sh`.

## llama.cpp

- Upstream: https://github.com/ggml-org/llama.cpp
- Version: v0.7.0, commit `620d2225cc436ab0b001e3200e590e3b286ef9ab`
- Patch: `src/llama-vocab.cpp` recognizes the `gpt2-small-japanese-char`
  pre-tokenizer as GPT-2, matching the nagamochi model tokenizer.
- License: MIT (`llama.cpp-MIT.txt`). The statically linked ggml runtime in
  llama.cpp uses the same MIT notice.

## nagamochi v1 Stage 2 model

- Model: `Miwa-Keita/nagamochi-v1-stage2-gguf`
- Revision: `f8c94fb3efe4915b21dddf8bdeafd3a27682d8d4`
- File: `model-Q5_K_M.gguf` (79,340,960 bytes)
- SHA-256: `bac5d6a0e9dd3a110c51b242eb9239f278e1bf8a5747a8611de8b0af9743c05c`
- Model weights: Apache License 2.0 (`Apache-2.0.txt`), by Miwa-Keita.
- Embedded tokenizer: Japanese character-level GPT-2 Small from Kyoto
  University NLP group (`ku-nlp/gpt2-small-japanese-char`), exported to
  Transformers JSON and embedded in the GGUF vocabulary and merges;
  Creative Commons Attribution-ShareAlike 4.0 International
  (`CC-BY-SA-4.0.txt`).
