# SushI (macOS Swift IME)

A minimal, lightweight Japanese IME for macOS written in Swift and built on
Mozc's open-source dictionary data (`src/data/dictionary_oss`).

## Goals

- macOS only
- Single Swift process for conversion; no Mozc server / protobuf. The optional
  nagamochi candidate runs a small local helper only when its runtime is staged
- Small binary and low idle memory (dictionary is mmap-backed)
- Easy to customize and extend
- No live conversion: text is converted only when a key asks for it

## Architecture

```
macos-ime/
  Package.swift
  Info.plist                  # IMK bundle metadata (input mode, class names)
  LICENSE                     # BSD 3-Clause (Mozc and SushI authors)
  THIRD_PARTY_NOTICES.md      # dictionary, usage and Unicode notices
  Resources/
    SushI.icon                # Icon Composer document for the app icon
    romanji-hiragana.tsv      # copied from src/data/preedit
    hiragana-katakana.tsv
    hiragana.tiff             # menu icon for Japanese mode (す)
    direct.tiff               # menu icon for English mode (S)
    ivs_variants.tsv          # table from ivs_variants_rewriter.cc
    Usage/                    # japanese-usage-dictionary 2025-01-25, the version
                              # Mozc uses, with its BSD license
    Nagamochi/Licenses/       # notices for the optional nagamochi runtime
    Mitsume/Licenses/         # notices for the optional Mitsume model
    Settings/Info.plist       # helper app bundle metadata
  build (generated)/
    dictionary.mzd            # dictionary, connection, boundary, segmenter
    user_pos.tsv              # user dictionary parts of speech and conjugation
    zero_query.tsv            # zero query rules, emoji, emoticons, symbols
    zero_query_number.tsv     # zero query number suffixes
  Sources/
    SushI/
      main.swift              # IMKServer bootstrap
      InputController.swift   # IMKInputController: preedit, candidates, keys
      CandidatePanel.swift    # lightweight AppKit candidate window
      Romaji.swift            # romaji -> hiragana state machine
      Converter.swift         # bunsetsu conversion (ported from ImmutableConverter)
      Lattice.swift           # word lattice and Viterbi search
      NBestGenerator.swift    # A* n-best candidates for a bunsetsu
      CandidateFilter.swift   # drops noisy candidates
      CollocationRewriter.swift # prefers known phrases across bunsetsu
      KeyCorrector.swift      # corrects typing mistakes in the reading
      TypoCorrector.swift     # finds what was meant when one key went wrong
      Predictor.swift         # suggestions while typing
      SingleKanjiDecoder.swift # single kanji in explicit predictions
      EnglishDecoder.swift    # words with ASCII keys
      ZeroQueryDecoder.swift  # what may follow the last committed text
      Nagamochi.swift         # optional context-aware candidate (local model)
      Mitsume/                # optional Swift CharLM scorer (Mitsume Nano)
      LLMRuntime.swift        # runtime status types
      LLMControlServer.swift  # local socket for the settings helper
      TypedReading.swift      # typed kana, their keys and the cursor
      LearningStore.swift     # learns the words the user chooses
      Engine.swift            # data shared by all input controllers
      Transliteration.swift   # F6-F10
      KanjiTable.swift        # single kanji, variants and English capitalization
      UsageDictionary.swift   # explanations of homophones
      UsagePanel.swift        # shows them beside the candidates
      SymbolTable.swift       # symbols by reading
      ScriptType.swift        # character classes
      UserDictionary.swift    # TSV user dictionary (~/Library/Application Support/SushI)
      Dictionary.swift        # mmap-backed dictionary, connection matrix, POS flags, segmenter (MZD4)
    SushIDictionary/       # user dictionary editor (SwiftUI, separate app)
      DictionaryApp.swift
      DictionaryView.swift    # word table and form
      WordImport.swift        # reads files exported by Mozc
      WordList.swift          # reads and writes the TSV, keeping comments
    SushISettings/         # LLM status/start/stop settings helper (SwiftUI)
      SettingsApp.swift
      SettingsModel.swift    # polls the local control socket
      SettingsView.swift     # status cards and start/stop buttons
    sushi-dict/
      main.swift              # compiles mozc dictionary_oss to MZD4
  scripts/
    build.sh                  # builds SushI.app + dictionary.mzd
    stage-nagamochi.sh        # stages the optional llama-server + model
    stage-mitsume.sh          # stages Mitsume Nano config/vocab/model
    install.sh                # installs to ~/Library/Input Methods
```

### Conversion

`sushi-dict` mirrors Mozc's dictionary build pipeline:
- filters `dictionary*.txt` with `dictionary_filter.tsv`
- applies `aux_dictionary.tsv`
- adds `dictionary_manual/words.tsv`, `places.tsv`, `domain.txt`
- adds `reading_correction.tsv` tokens (cost = max cost of the same value + 2302)
- reads `connection_single_column.txt` (2672x2672 POS connection matrix)
- generates prefix/suffix penalties from `rules/boundary.def` + `id.def`
- generates POS flags from `rules/pos_matcher_rule.def`
- generates the bunsetsu boundary matrix from `rules/segmenter.def`

The resulting MZD4 file stores all distinct `(reading, surface, lid, rid)`
entries (no per-reading truncation). At runtime `Dictionary` mmaps the file and
binary-searches readings.

`Converter` ports Mozc's lattice/Viterbi design:
- builds a lattice of dictionary tokens, user dictionary entries and
  character-type fallback nodes (unknown/numeral/alphabet-grouped)
- applies POS prefix/suffix penalties and the default particle-omission bonus
  (1000)
- splits the best path into bunsetsu with the segmenter rules
- lists candidates for each bunsetsu with A* and removes noisy ones with a port
  of `candidate_filter.cc`
- applies Mozc's default conversion character form (ASCII -> full-width);
  user dictionary words are kept as registered. The half-width form follows as
  the next candidate
- moves phrases listed in `collocation.txt` to the top
- offers hiragana/katakana fallbacks at the end
- offers symbols for readings such as `・・・` (`…`), `ー＞` (`→`) or `こめ` (`※`),
  ported from `symbol_rewriter.cc`
- offers every kanji with the reading (`さき` -> `﨑`), glyph variants (`葛󠄀城市`)
  and other capitalizations of English words (`google` -> `Google`), ported from
  `single_kanji_rewriter.cc`, `ivs_variants_rewriter.cc` and
  `english_variants_rewriter.cc`
- `UsagePanel` explains homophones such as 会う and 合う beside the candidates
  after a pause of 0.5 seconds. Conversion itself does not use this data

### Prediction

While typing, up to 3 suggestions are shown: the conversion of the text so far
and, from 3 characters on, dictionary words that start with it. Tab or Down
opens the full list, which also contains single kanji for the reading and
dictionary words with ASCII keys.

With no text being composed, Tab or Down shows what may follow the text that
was committed last (zero query): `ありがとう` -> `ございます`, `30` -> `年`,
`user@` -> `gmail.com`, and so on. The data is compiled from Mozc's
`zero_query.def`, `zero_query_number.def`, emoji, emoticons and symbols into
`zero_query.tsv` and `zero_query_number.tsv`. Mozc for macOS does not enable
zero query, so it is not shown automatically.

### Context-aware candidate (nagamochi)

If the optional nagamochi runtime is staged into `macos-ime/build/nagamochi`,
SushI runs a local `llama-server` child process and asks the nagamochi v1 Stage 2
model for an additional candidate. This is strictly context-only and
candidate-only:

- The model runs only when the application exposes non-empty text before the
  current composition (the last 40 characters are sent). Without surrounding
  text, SushI does not call the model.
- The normal SushI first candidate and conversion remain unchanged. The model
  output is inserted as an extra candidate marked `AI`, only when it is valid,
  non-empty, not truncated, arrives within 250 ms, and differs from existing
  candidates. Stale responses are discarded when the composition changes.
- The child server listens only on `127.0.0.1` with an ephemeral port, an
  ephemeral API key and `--offline`; it is stopped when SushI terminates.
- The runtime is not stored in Git. Without the staged files, SushI silently
  works as before.

To stage it (the model SHA-256 is verified by the script):

```sh
# Build llama.cpp v0.7.0 with the gpt2-small-japanese-char tokenizer patch,
# then copy llama-server, its dylibs and model-Q5_K_M.gguf:
macos-ime/scripts/stage-nagamochi.sh /path/to/llama.cpp/build/bin /path/to/model-Q5_K_M.gguf
macos-ime/scripts/build.sh
```

Only the last 40 characters of left context are used; right context, session
history, reference text and live conversion are not included.

### Context-aware reranking (Mitsume)

`Sources/SushI/Mitsume/` is a Swift port of the forward-only CharLM scoring
used by mitsume-engine (`mitsume-v1-nano`). It uses only `config.json`,
`vocab.json` and `model.safetensors` (no `lexicon.dict`, `english.dat`, Pruner,
lattice or reverse model), with Accelerate/CPU mathematics.

When the optional model is staged and the application exposes non-empty text
before the composition (the last 40 characters), SushI enumerates complete
reading paths from its own lattice and asks Mitsume to score them. The best
path becomes the first candidate; its bunsetsu boundaries are restored from
the path. SushI keeps its base candidate on ties or failures, skips typo
suggestions, protects user-dictionary base paths, and does not run the model
without left context. Mitsume cannot create a surface absent from SushI's
paths.

Staging and building (the model files are not stored in Git):

```sh
macos-ime/scripts/stage-mitsume.sh
macos-ime/scripts/build.sh
```

The script downloads the pinned model revision and verifies all three
SHA-256 hashes. `build.sh` copies the files and Apache-2.0 notices into the app
when they are present. Preliminary evaluation on the fixed context set B with
top-16 SushI paths gave 41 fixed and 7 broken candidates (both correct 110,
both wrong 27; oracle 170/185), with p50 55 ms and p95 82 ms. Context-free
`evaluation.tsv` was not safe (63 broken of 393 `OK:` rows), so the feature is
strictly context-only. The real-model tests skip when `build/mitsume` is
absent.

### Bunsetsu preview

While converting, the top of the candidate window shows how the text is divided,
one box per bunsetsu, with the selected one highlighted. Left and Right select a
bunsetsu, Shift+Left and Shift+Right resize it. A single bunsetsu has no preview.

### Typo assistance

- `TypoCorrector` looks for one wrong key when converting with Space: a
  neighboring key, a missed or additional key, or two swapped keys. Each
  possible text is scored by its conversion cost, and the best one is offered
  if it is clearly more natural than what was typed.
  - If letters were left in the middle (`おくりmす`), the correction comes first
    and the original second, marked `入力のまま`. Esc brings back what was typed.
  - Otherwise, and if the correction would only drop the letters (`ぷらんbで`),
    the conversion stays as it is and the correction comes second, marked
    `もしかして` with an orange badge. While another bunsetsu is selected, the
    badge and the correction are shown below its candidates.
  - Choosing a marked candidate is not learned.
- `KeyCorrector` fixes readings such as `みんあ` -> `みんな` and `きっって` ->
  `きって` during conversion. It is off after a bunsetsu is resized, as in Mozc.

- Reading-level typo corrections from Mozc's `reading_correction.tsv` are
  compiled into the dictionary as `READING_CORRECTION` tokens.
- Romaji input follows Mozc's table: `nn` becomes ん immediately, so `wann`
  shows わん and the next key starts a new kana (`wanna` -> わんあ). To type
  こんにちは, type `konnnichiha`.

### LLM settings window

The input-source menu has **LLM の設定…**, which opens `SushISettings.app`.
It shows the current state of Mitsume and Nagamochi (動作中 / 起動中 / 停止中 /
利用不可 / エラー) and lets you start or stop each runtime without restarting
SushI.

- The settings app talks to the running input method over a user-only Unix
  socket (`/tmp/SushI-control-<uid>.sock`, mode 0600). If SushI is not running
  it reports that it cannot connect.
- Stopping Nagamochi keeps its child `llama-server` stopped until the Start
  button is pressed; normal typing no longer auto-starts it.
- Stopping Mitsume releases its loaded model; it is reloaded on Start and
  reranking resumes.
- If a model/runtime was not staged at build time, its card shows 利用不可 and
  its buttons are disabled.
- The status window is a separate helper app, like `SushIDictionary`, because
  an input method cannot reliably host its own editable windows.

### User dictionary

- File: `~/Library/Application Support/SushI/user_dictionary.tsv`
- Format: `reading<TAB>surface<TAB>part of speech<TAB>comment` (UTF-8, lines
  starting with `#` are ignored), the same as Mozc's export. The last two
  columns are optional.
- Parts of speech use Mozc's names, e.g. `動詞ラ行五段`, `形容詞` or `人名`. Verbs
  and adjectives are conjugated (`ぐぐる ググる 動詞ラ行五段` also converts
  `ぐぐった`). `抑制単語` hides a word and `サジェストのみ` only suggests it.
- Punctuation matches in both forms: `s.` is found by typing `s.`, which shows as
  `s。`.
- Words without a part of speech are nouns that win over other candidates.
- Reloaded automatically when the file changes, and user words are prioritized
  in conversion.
- Available from the input-source menu:
  - ユーザー辞書を編集… (a window to search, add, edit and delete words)
    - 読み込む imports a dictionary exported by Mozc or Google Japanese Input
      (`.txt`). It shows what will be added first, and skips registered words.
  - 現在の候補を単語登録
  - ユーザー辞書を再読み込み

### Learning

- Choosing another candidate, or moving a bunsetsu boundary, makes that word
  preferred from then on. Accepting the first candidate does not change how
  other sentences are converted.
- The preceding word is taken into account, so `ひく` can become `引く` after
  `風邪` and `弾く` after `ピアノ`. The width of digits, letters and symbols is
  remembered as well.
- File: `~/Library/Application Support/SushI/learning.tsv`, plain text that
  only your account can read. It holds each converted word with its reading and
  preceding word, a score and the date. Whole sentences, app names, digits and
  text typed in letters are not stored. Nothing is sent anywhere.
- Entries unused for 180 days are dropped, and at most 20,000 are kept.
- The input menu can pause learning and clear the history (choose it twice
  within 30 seconds).

### English input mode

SushI provides an English input mode (`English (SushI)` /
`英数 (SushI)`), so that the system English input source is not required.
It is selected from the input menu or with the JIS Eisu/Kana keys:
- The Eisu key switches from Japanese to English; the Kana key switches back.
- In English mode every key is handed to the application untouched, so the
  keyboard layout, dead keys, Option combinations, shortcuts and Caps Lock work
  natively.
- Switching modes while composing commits the composition first.

If secure input or the login screen needs a system keyboard, keep ABC/U.S.
available; SushI does not run there.

### Shift + letter

Starting input with Shift + a letter (when no composition is active) enters
temporary direct ASCII mode for one word: subsequent ASCII letters, digits and
symbols are inserted as-is without romaji conversion. Press Space, Enter, Tab or
Esc to leave it. This is separate from the English input mode above.

### Key bindings (current MVP)

| Key | Action |
| --- | --- |
| Romaji | compose hiragana (with live preedit) |
| Shift + letter | temporary direct ASCII input (one word) |
| Eisu / Kana (JIS) | switch between English and Japanese input modes |
| Space | start conversion / next candidate |
| Tab / Down (while typing) | choose from predictions |
| Down / Tab | next candidate |
| Up / Shift + Space / Shift + Tab | previous candidate |
| Left / Right (during conversion) | move to the previous / next bunsetsu |
| Shift + Left / Right | shrink / extend the bunsetsu |
| 1-9 | select candidate and move on (commits at the last bunsetsu) |
| F6 / F7 / F8 | hiragana / katakana / half-width katakana |
| F9 / F10 | full-width / half-width alphabet as typed; repeat for upper case and capitalized |
| `/` | ・ |
| Enter | commit everything |
| Left / Right / Home / End (while typing) | move the cursor |
| Esc | cancel conversion / clear composition |
| Backspace / Delete | delete the character before / after the cursor |

## Build / Install

Requires Xcode command line tools (Swift 5.9+).

```sh
# Build only: macos-ime/build/SushI.app
macos-ime/scripts/build.sh

# Build + install to ~/Library/Input Methods/SushI.app
macos-ime/scripts/install.sh

# Build + system-wide install to /Library/Input Methods/SushI.app
# (uses sudo; use this if the user-level install is not listed)
macos-ime/scripts/install.sh --system
```

The first build compiles the whole mozc OSS dictionary (~1.28M entries) and
may take a while. Use `--rebuild-dict` to regenerate it.

After installing, enable **SushI** in
System Settings > Keyboard > Input Sources. The install script refreshes the
input-source cache; if it is not listed yet, log out and back in.

The bundle identifier must contain `.inputmethod.` (for example
`com.example.inputmethod.MyIME`); `imklaunchagent` ignores bundles whose
identifier does not follow this convention, even if the app bundle is valid.

Also avoid installing the same bundle ID in both `~/Library/Input Methods` and
`/Library/Input Methods`: `imklaunchagent` rejects duplicates with
`More than one bundle with the same identifier has been added`.

## Test

```sh
macos-ime/scripts/test.sh
```

Checks agreement with Mozc's `evaluation.tsv` and the key handling. It installs
nothing, shows no window and does not touch your user dictionary. Note that
`collocation.txt` consists of phrases from that evaluation set, so the score
overstates the accuracy on other text.

The optional real-model test runs only when the runtime is staged and
`SUSHI_NAGAMOCHI_INTEGRATION=1` is set:

```sh
SUSHI_NAGAMOCHI_INTEGRATION=1 macos-ime/scripts/test.sh --filter NagamochiTests
```

## Updating

### After changing Swift source or Info.plist

Rebuild and reinstall:

```sh
macos-ime/scripts/install.sh
```

`install.sh` copies the new app into `~/Library/Input Methods/SushI.app` and
runs `pkill -x SushI` so the next input session starts the new binary.

- Usually you can keep using the IME immediately; no need to re-add the input
  source.
- If the old behavior persists, log out and back in (or reboot).
- If you changed `Info.plist` (bundle ID, controller class, input mode), log out
  and back in is required.

### After changing dictionary data

Rebuild `dictionary.mzd` as well (~15s) and reinstall:

```sh
macos-ime/scripts/install.sh --rebuild-dict
```

`dictionary.mzd` is generated under `macos-ime/build/` and copied into the app
bundle. It is not tracked by git (see `macos-ime/.gitignore`).

### Quick manual refresh

```sh
pkill -x SushI 2>/dev/null || true
# If the input source menu looks stale:
killall TextInputMenuAgent 2>/dev/null || true
```

The process restarts automatically the next time you switch to SushI.

## License

SushI is an unofficial project based on Mozc. It is not affiliated with or
endorsed by Google.

SushI is licensed under the BSD 3-Clause License (`LICENSE`), retaining the
Mozc copyright notice. `THIRD_PARTY_NOTICES.md` lists the other components and
their license texts:

- Mozc (BSD 3-Clause): ported code and data compiled into the dictionary and
  resources
- IPAdic / NAIST / ICOT and the Okinawa Dictionary: dictionary entries in
  `dictionary.mzd`
- Japanese Usage Dictionary: `Resources/Usage/usage_dict.txt`
  (`Resources/Usage/LICENSE`)
- Unicode CLDR: emoji readings included in `zero_query.tsv`
- Optional nagamochi runtime: llama.cpp (MIT), nagamochi v1 Stage 2 model
  (Apache-2.0), embedded tokenizer (CC BY-SA 4.0); full texts in
  `Resources/Nagamochi/Licenses/`
- Optional Mitsume scorer: mitsume-engine (Apache-2.0), mitsume-v1-nano model
  (Apache-2.0); notices in `Resources/Mitsume/Licenses/`

`build.sh` copies `LICENSE`, `THIRD_PARTY_NOTICES.md` and the usage dictionary
license into the app bundle, so built copies carry the notices too.

The Mozc name comes from Mozc; the BSD license does not grant trademark rights.
The SushI app icon and menu icons are original artwork.

## Notes

- App name: `SushI`
- Bundle ID: `im.sush.inputmethod.SushI`
