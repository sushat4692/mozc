# Changelog

What was changed in SushI and why, newest first. Decisions that still apply
are in `AGENTS.md`.

## 2026-12-30

### Context-aware nagamochi candidate

- Added an optional local nagamochi v1 Stage 2 candidate. It runs only when the
  client exposes non-empty text before the composition (last 40 characters);
  SushI's normal first candidate stays unchanged and the model output is added
  as an extra `AI` candidate.
- The request runs asynchronously with a 250 ms timeout and is discarded when
  the composition state changes. Empty, malformed, truncated, duplicate and
  timed-out responses are ignored. Without the runtime files, nothing changes.
- Added `Nagamochi.swift` with the local `llama-server` lifecycle, prompt
  formatting and response validation, plus `scripts/stage-nagamochi.sh` and
  optional bundling in `build.sh`.
- Evaluation (fixed beforehand): on 185 context-dependent items, with left
  context 56 fixed / 7 broken (8.0×; 82.4% of distinct added candidates
  correct), versus 28 / 28 (1.0×) without context. No-context mode is not
  invoked, so normal conversion is unaffected. p95 latency was 68.7 ms
  (Metal), 107.3 ms (2-thread CPU), 131.3 ms (4-thread CPU).
- Added unit tests for prompt/timeout/response validation, candidate insertion
  and stale/duplicate responses, plus an opt-in real-runtime integration test.
  Added MIT / Apache-2.0 / CC-BY-SA-4.0 notices for the optional runtime.

## 2026-12-30

### Context-aware Mitsume reranking

- Ported the forward-only `mitsume-v1-nano` CharLM scorer to Swift +
  Accelerate and wired it into normal conversion as a context-only first
  candidate reranker. Only `config.json`, `vocab.json` and
  `model.safetensors` are used; no Rust/ggml runtime, Pruner, dictionary or
  reverse model.
- Added `Converter.conversionPaths` and `segmentBreakdown` to enumerate
  complete reading paths and restore bunsetsu boundaries. The base candidate
  is kept on ties/failures; typo suggestions and user-dictionary base paths
  are protected; without left context the model is not called.
- Added `scripts/stage-mitsume.sh` with pinned SHA-256 checks and optional
  bundling in `build.sh`, plus Apache-2.0 notices.
- Golden scores match the Rust reference within 0.01. On the fixed context set
  B with top-16 paths: 41 fixed / 7 broken (5.9×; oracle 170/185; p95 82 ms).
  Context-free evaluation was unsafe (63 broken of 393 `OK:` rows), so it is
  disabled without left context.

## 2026-12-30

### LLM settings window

- Added the `SushISettings` helper app, opened from the input menu as
  **LLM の設定…**. It shows Mitsume and Nagamochi status (running, starting,
  stopped, unavailable, error) and has Start/Stop buttons.
- Added a user-only local control socket in the SushI process and made model
  start/stop take effect immediately in active input controllers.
- Manual Stop on Nagamochi persists until Start is pressed; Mitsume releases
  its model on Stop and reloads it on Start.

## 2026-12-28

### Review fixes

- Removed "icons" from the Mozc-derived data list, added the unofficial-project
  notice, finalized the app name and bundle ID, corrected the menu icon
  description to nigiri sushi, and removed the redundant asciiModeEndsAtSpace
  flag.

### Replaced the app and mode icons

- Added the original SushI app icon (`Resources/SushI.icon`), compiled with
  `actool` into `SushI.icns` and `Assets.car` instead of the Mozc icon.
- Replaced the menu mode icons with original nigiri sushi icons (`す` and `S`) at
  32×32 px and 144 dpi (16×16 pt).

### Renamed MozcLite to SushI

- Renamed the app and product to SushI, the bundle identifier to
  `im.sush.inputmethod.SushI`, the dictionary editor to `SushIDictionary`,
  the dictionary compiler to `sushi-dict`, and the data directory to
  `~/Library/Application Support/SushI`. Mozc remains in attribution and
  license notices only.

### License notices

- Added `LICENSE` (BSD 3-Clause, retaining the Mozc copyright notice) and
  `THIRD_PARTY_NOTICES.md` (IPAdic/NAIST/ICOT, Okinawa Dictionary, Japanese
  Usage Dictionary, Unicode CLDR).
- Added copyright headers to source, test and shell files, and installed the
  license files in the app bundle.

### English input mode

- Added an English input mode (`English (SushI)` / `英数 (SushI)`) so the
  system English input source is not needed.
- The Eisu key switches to English and the Kana key switches back to Japanese.
  In English mode every key is passed through to the application untouched,
  keeping layout, dead keys, Option combinations and shortcuts native.
- Switching modes while composing commits the composition first.

### Zero query, single kanji and English predictions

- Ported Mozc's `ZeroQueryDecoder`, `SingleKanjiDecoder` and `EnglishDecoder`.
- Zero query suggests what may follow the last committed text (`ありがとう`
  -> `ございます`, `30` -> `年`, `user@` -> `gmail.com`). Mozc for macOS does
  not enable it, so Tab or Down with no composition shows it; it is not shown
  automatically after committing.
- Compiled zero query data from Mozc's rules, number suffixes, emoji,
  emoticons and symbols into `zero_query.tsv` and `zero_query_number.tsv`
  (about 320 KB in total).
- Single kanji appear in the explicit prediction list. English words with ASCII
  keys are looked up from the typed keys.
- `collocation_suppression.txt` is now read, though its data is a dummy.
- `a11y_description` and zip code data were not included: the former has no
  TalkBack UI and only 2 entries, the latter needs external Japan Post data.

### `nn` becomes ん at once

- Typing `nn` stayed as `nn` in the preedit until the next key, and a following
  vowel was taken as the start of the next kana (`wanna` -> わんな). Now `nn`
  becomes ん immediately, as in Mozc's table: `wann` shows わん and the next key
  starts a new kana (`wanna` -> わんあ).

### Notes for coding agents (`f263cbf`)

- Added `AGENTS.md`, so that work can continue with another agent.

### Typo correction and bunsetsu preview (`8a4cf8c`)

- Space now also finds one wrong, missed, additional or swapped key. The old
  corrector only knew a few fixed kana mistakes. The on-device LLM of macOS was
  tried first and rejected as too slow and inaccurate.
- Corrections carry an orange `もしかして` badge, because a typo is easily
  committed unnoticed.
- The candidate window shows how the text is divided into bunsetsu.

### Kanji, variants and homophones (`9d4fd9b`)

- Reviewed which Mozc rewriters were still missing. Added single kanji, glyph
  variants, English capitalization and explanations of homophones; date, time,
  calculator and emoticons were turned down.
- Explanations appear after 0.5 seconds and load in the background, so that they
  do not slow down conversion.

### User dictionary editor and symbols (`bdf8e53`)

- Added a SwiftUI editor that also imports the text files exported by Mozc.
- `・・・` and other readings convert to symbols such as `…`, as in Mozc.
- User words with punctuation, such as `s.`, are found.
- Fixed: the learning history was lost when the IME restarted while learning was
  paused.

### Learning (`1885a90`)

- Words chosen over the first candidate are preferred from then on, taking the
  preceding word into account. The first design also learned accepted candidates
  and made conversion much worse.
- The menu can pause learning and clear the history.
- Fixed: the user dictionary opened in Numbers.
- Decided against live conversion.

### Candidates, editing and user words (`b307c1c`)

- Added half-width candidates, full-width symbols and Mozc's collocation data.
- The cursor can move and edit in the middle of the text being typed.
- User words with a part of speech are conjugated.
- Added tests for conversion accuracy and key handling.

### ASCII mode ends at Space (`471047c`)

- Shift + letter now covers one word. The mode started with the Eisu key goes on.

### First version (`8a3a285`)

- Lattice conversion, segmenter, candidate filter and key corrector ported from
  Mozc, running in one Swift process with Mozc's dictionary data.
- Suggestions while typing, resizing bunsetsu, direct ASCII input and a TSV user
  dictionary.
- `/` types `・` and F6-F10 change the kind of characters, as in Mozc.
