# MozcLite (macOS Swift IME)

A minimal, lightweight Japanese IME for macOS written in Swift and built on
Mozc's open-source dictionary data (`src/data/dictionary_oss`).

## Goals

- macOS only
- Single Swift process, no Mozc server / protobuf / C++ runtime
- Small binary and low idle memory (dictionary is mmap-backed)
- Easy to customize and extend

## Architecture

```
macos-ime/
  Package.swift
  Info.plist                  # IMK bundle metadata (input mode, class names)
  Resources/
    romanji-hiragana.tsv      # copied from src/data/preedit
    hiragana-katakana.tsv
  Sources/
    MozcLite/
      main.swift              # IMKServer bootstrap
      InputController.swift   # IMKInputController: preedit, candidates, keys
      CandidatePanel.swift    # lightweight AppKit candidate window
      Romaji.swift            # romaji -> hiragana state machine
      Converter.swift         # bunsetsu conversion (ported from ImmutableConverter)
      Lattice.swift           # word lattice and Viterbi search
      NBestGenerator.swift    # A* n-best candidates for a bunsetsu
      CandidateFilter.swift   # drops noisy candidates
      KeyCorrector.swift      # corrects typing mistakes in the reading
      Predictor.swift         # suggestions while typing
      Transliteration.swift   # F6-F10
      ScriptType.swift        # character classes
      UserDictionary.swift    # TSV user dictionary (~/Library/Application Support/MozcLite)
      Dictionary.swift        # mmap-backed dictionary, connection matrix, POS flags, segmenter (MZD4)
    mozc-dict/
      main.swift              # compiles mozc dictionary_oss to MZD4
  scripts/
    build.sh                  # builds MozcLite.app + dictionary.mzd
    install.sh                # installs to ~/Library/Input Methods
```

### Conversion

`mozc-dict` mirrors Mozc's dictionary build pipeline:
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
  user dictionary words are kept as registered
- offers hiragana/katakana fallbacks at the end

### Prediction

While typing, up to 3 suggestions are shown: the conversion of the text so far
and, from 3 characters on, dictionary words that start with it. Tab or Down
opens the full list. Input history is not recorded or learned.

### Typo assistance

- `KeyCorrector` fixes readings such as `みんあ` -> `みんな` and `きっって` ->
  `きって` during conversion. It is off after a bunsetsu is resized, as in Mozc.

- Reading-level typo corrections from Mozc's `reading_correction.tsv` are
  compiled into the dictionary as `READING_CORRECTION` tokens.
- Romaji input handles common confusions such as `nn` before a vowel
  (`konnichiwa` -> こんにちわ, `kanna` -> かんな).

### User dictionary

- File: `~/Library/Application Support/MozcLite/user_dictionary.tsv`
- Format: `reading<TAB>surface` (UTF-8, lines starting with `#` are ignored)
- Reloaded automatically when the file changes, and user words are prioritized
  in conversion.
- Available from the input-source menu:
  - ユーザー辞書を開く
  - 現在の候補を単語登録
  - ユーザー辞書を再読み込み

### Shift + letter

Starting input with Shift + a letter (when no composition is active) enters
direct ASCII mode: subsequent ASCII letters, digits and symbols are inserted
as-is without romaji conversion. Press Space, Enter, Tab or Esc to leave ASCII
mode. When the mode was started with the Eisu key, Space does not leave it.

### Key bindings (current MVP)

| Key | Action |
| --- | --- |
| Romaji | compose hiragana (with live preedit) |
| Shift + letter | direct ASCII input mode |
| Space | start conversion / next candidate |
| Tab / Down (while typing) | choose from predictions |
| Down / Tab | next candidate |
| Up / Shift + Space / Shift + Tab | previous candidate |
| Left / Right | move to the previous / next bunsetsu |
| Shift + Left / Right | shrink / extend the bunsetsu |
| 1-9 | select candidate and move on (commits at the last bunsetsu) |
| F6 / F7 / F8 | hiragana / katakana / half-width katakana |
| F9 / F10 | full-width / half-width alphabet as typed; repeat for upper case and capitalized |
| `/` | ・ |
| Enter | commit everything |
| Esc | cancel conversion / clear composition |
| Backspace | delete last character |

## Build / Install

Requires Xcode command line tools (Swift 5.9+).

```sh
# Build only: macos-ime/build/MozcLite.app
macos-ime/scripts/build.sh

# Build + install to ~/Library/Input Methods/MozcLite.app
macos-ime/scripts/install.sh

# Build + system-wide install to /Library/Input Methods/MozcLite.app
# (uses sudo; use this if the user-level install is not listed)
macos-ime/scripts/install.sh --system
```

The first build compiles the whole mozc OSS dictionary (~1.28M entries) and
may take a while. Use `--rebuild-dict` to regenerate it.

After installing, enable **MozcLite** in
System Settings > Keyboard > Input Sources. The install script refreshes the
input-source cache; if it is not listed yet, log out and back in.

The bundle identifier must contain `.inputmethod.` (for example
`com.example.inputmethod.MyIME`); `imklaunchagent` ignores bundles whose
identifier does not follow this convention, even if the app bundle is valid.

Also avoid installing the same bundle ID in both `~/Library/Input Methods` and
`/Library/Input Methods`: `imklaunchagent` rejects duplicates with
`More than one bundle with the same identifier has been added`.

## Updating

### After changing Swift source or Info.plist

Rebuild and reinstall:

```sh
macos-ime/scripts/install.sh
```

`install.sh` copies the new app into `~/Library/Input Methods/MozcLite.app` and
runs `pkill -x MozcLite` so the next input session starts the new binary.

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
pkill -x MozcLite 2>/dev/null || true
# If the input source menu looks stale:
killall TextInputMenuAgent 2>/dev/null || true
```

The process restarts automatically the next time you switch to MozcLite.

## Notes

- App name / bundle ID are placeholders (`MozcLite`,
  `im.sush.inputmethod.MozcLite`).
  Change `Info.plist`, `Package.swift` and `scripts/` if you rename it.
- Dictionary data is derived from Mozc and covered by its BSD-3-Clause license
  (see `../LICENSE`).
