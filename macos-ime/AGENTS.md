# SushI

SushI is a lightweight Japanese IME for macOS, written only in Swift. It is
developed on the `macos-ime` branch of this Mozc fork.

- `README.md` describes the features, architecture, build and installation.
- `CHANGELOG.md` lists what was changed and why, newest first.
- This file records decisions, their reasons, and what was tried and rejected.

Keep every change inside `macos-ime/`, so that the rest of the repository can
follow upstream Mozc. `../src` is only read: it provides the dictionary data and
the code that SushI ports.

When a piece of work is finished, add it to `CHANGELOG.md` and update this file and
`README.md`. The repository is public: do not write personal details or text that
someone really typed.

## Out of scope

Do not propose these again.

- **Live conversion**: tried, and it did not suit the user. Conversion starts only
  when a key asks for it.
- **Candidates**: number variants, emoji, emoticons, date and time, calculator,
  fortune, dice and version. (Zero query does use the emoji and emoticon data
  to suggest what follows a commit.)
- **Not needed**: `SmallLetterRewriter`, `UnicodeRewriter`, `ZipcodeRewriter`,
  `A11yDescriptionRewriter`, `UserBoundaryHistoryRewriter`,
  `UserSegmentHistoryRewriter`, `UserHistoryPredictor`.
- In general, leave out whatever is not needed. Staying light comes first.

## Design decisions

### Learning (`LearningStore`)

- Only words the user **chose over the first candidate** affect conversion. When
  accepted first candidates were preferred too, the evaluation fell from 665/683
  to 275/683 (as measured at the time).
- Pairs with the preceding word are learned from every commit.
- Whole sentences and text typed in letters are never stored.
- Saving the paused state while the file was still loading once erased the
  history. A regression test covers this.

### Typo correction (`TypoCorrector`)

- The on-device LLM of macOS (Foundation Models) was rejected: 2-9 seconds per
  text on an M1, and 2 of 3 answers were unrelated to the input. Only three texts
  were tried, with one simple prompt.
- Instead, every text that is one key away is scored by its conversion cost. The
  parts before and after the change are computed once and shared, which takes 3 ms
  on average and 27 ms at most.
- With artificial mistakes in 555 evaluation sentences, 406 were corrected and 80
  became a different text. 14 of the 555 correct sentences got a needless
  suggestion.
- The correction comes first only if letters were left between kana. If it would
  only drop the letters (`ぷらんbで`), they may be intended, so it comes second.
- The `もしかして` badge keeps the user from committing a typo unnoticed. That is
  why it is also shown at the bottom of the window while another bunsetsu is
  selected.
- Known weaknesses: `しrない人` becomes 信頼人 and `あbがた` becomes あばた. Only one
  mistake per text is corrected.
- `minMargin` and `minCertainMargin` set the thresholds. Compare the figures
  printed by `TypoTests` before and after changing them.

### Romaji (`RomajiConverter`)

- Follows `romanji-hiragana.tsv` as Mozc does: a key that is both a complete
  rule and a prefix waits (`n`), while `nn` is complete and becomes ん at once.
  Do not make `nn` wait for the next key; `wann` must show わん and `wanna` must
  become わんあ.

### Prediction decoders

- `SingleKanjiDecoder` runs for explicit predictions (Tab/Down), not for the 3
  inline suggestions. Mozc's desktop path does not run it outside mixed
  conversion; this keeps the inline list unchanged.
- `EnglishDecoder` looks up ASCII dictionary keys from the typed keys. The OSS
  dictionary keeps the capitalization of its few ASCII entries (`FAQ`, `Web`),
  so after Mozc's lower-case lookup it tries the original and capitalized forms.
- `ZeroQueryDecoder` finds continuations for the last committed text. Mozc for
  macOS does not enable zero query; showing a panel after every commit would
  change the desktop behavior, so SushI shows zero query candidates on Tab or
  Down when nothing is being composed.
- Its data is compiled into `zero_query.tsv` and `zero_query_number.tsv` by
  `sushi-dict`, including emoji, emoticons and symbols (about 320 KB).
- `collocation_suppression.txt` is read by `CollocationRewriter`; its current
  data is a dummy entry.
- `a11y_description` data is not included (it has 2 entries and no TalkBack UI),
  and zip code data is not in the repository (it needs Japan Post's CSV files).

### Context-aware candidate (nagamochi)

- The optional local nagamochi model (`nagamochi v1 Stage 2`, Q5_K_M, SHA-256
  `bac5d6a0e9dd3a110c51b242eb9239f278e1bf8a5747a8611de8b0af9743c05c`) runs in a
  bundled `llama-server` child process when `build/nagamochi` is staged. The
  app still works without the runtime; it simply adds no model candidate.
- Run the model only when the client exposes non-empty text before the
  composition (last 40 characters from `markedRange`). SushI keeps its first
  candidate and normal conversion untouched and adds the model output only as
  an extra candidate marked `AI`. Empty, invalid, truncated, timed-out
  (>250 ms), or duplicate output is ignored. Requests are asynchronous; stale
  responses are discarded when the reading or conversion state changes.
- Adoption thresholds fixed before evaluation: on set B (185 context-dependent
  items) fixed ≥ 3 × broken; on set A's `OK:` rows broken ≤ 5%; p95 latency
  ≤ 250 ms. With left context B was 110 both correct, 56 fixed, 7 broken,
  12 both wrong (8.0×; 56/68 = 82.4% of distinct added candidates correct).
  Without left context it was 89 / 28 / 28 / 40 (1.0×). A is not invoked in
  this mode, so normal conversion does not regress. p95 was 68.7 ms on Metal,
  107.3 ms on 2-thread CPU and 131.3 ms on 4-thread CPU; model load was
  0.32–1.04 s, first item 43–205 ms and RSS after load 179–232 MB.
  `collocation.txt` contains evaluation phrases, so A overstates SushI's
  general accuracy.
- The model is not stored in Git. Stage it with
  `scripts/stage-nagamochi.sh`; the build copies it with the MIT, Apache-2.0
  and CC-BY-SA-4.0 notices in `Resources/Nagamochi/Licenses/`. The optional
  real-runtime test runs only with `SUSHI_NAGAMOCHI_INTEGRATION=1`.
- Do not send right context, session history or reference text; those PR
  features were not evaluated. Do not add live conversion. Mitsume is tracked
  separately in issue #2 and described in the next section.

### Mitsume reranking (context-only)

- `Sources/SushI/Mitsume/` ports the forward-only `lm.shared` CharLM of
  `mitsume-v1-nano` (revision `5a215cb...`, model SHA-256 `1033a602...`) to
  Swift + Accelerate. Only `config.json`, `vocab.json` and
  `model.safetensors` are used; no Pruner, dictionary, `lexicon.dict`,
  `english.dat`, CRF or reverse model. `scripts/stage-mitsume.sh` stages the
  pinned files under `build/mitsume` and verifies their hashes. Golden scores
  match the upstream Rust `ExactForwardPlan` within 0.01.
- `Converter.conversionPaths` enumerates complete reading paths (best first,
  deduplicated); `Converter.segmentBreakdown` restores bunsetsu boundaries.
  `InputController` reranks only when the client exposes non-empty left
  context (last 40 characters), keeping SushI's base candidate on ties or
  failures, skipping typo suggestions and user-dictionary base paths. The best
  path becomes the first candidate; it never creates a new surface. Without
  context or without the model files, SushI behaves as before.
- Preliminary fixed-set results with top-16 paths: context set B (185 items)
  gave 110 both correct, 41 fixed, 7 broken (5.9×), 27 both wrong; oracle
  170/185. Latency was p50 55 ms, p95 82 ms, max 116 ms on this machine.
  Context-free evaluation A `OK:` (393 rows) had 63 broken (16.0%), over the
  5% safety limit, so never enable reranking without context.
- Do not add Rust/ggml or a runtime process for Mitsume; keep it Swift-only.
  Model files are not stored in Git; license notices are in
  `Resources/Mitsume/Licenses/` (Apache-2.0 for mitsume-engine and the model).
  Tests that need the model skip when `build/mitsume` is absent.

### LLM settings window

- The input menu opens the separate SwiftUI `SushISettings.app` helper. It
  polls the running input method over `/tmp/SushI-control-<uid>.sock`
  (user-only, 0600) and can start/stop Mitsume and Nagamochi.
- `LLMControlServer` starts when `Engine` is created in the real SushI bundle
  only, so tests do not open a socket. It answers status/start/stop commands
  on the main thread.
- Stopping Nagamochi sets a manual-stop flag: normal typing prewarms do not
  restart it until the settings Start button calls `start()`. Stopping
  Mitsume clears `Engine.mitsume`; starting reloads the model. The input
  controller reads `Engine.mitsume`/`Engine.nagamochi` dynamically so
  start/stop takes effect without recreating controllers.
- Unstaged runtimes remain 利用不可 with disabled buttons. The helper is
  signed with the app bundle and copies `LICENSE` and `THIRD_PARTY_NOTICES.md`.

### English input mode

- The Roman mode is a second mode of the same input method
  (`com.apple.inputmethod.Roman`), like Mozc's, so the system English input
  source can be dropped. Eisu switches to it and Kana switches back.
- Events in English mode are left to the application. Passing keys through
  keeps the system keyboard layout, dead keys, Option combinations and secure
  fields working; inserting characters from the input method would not.
- Shift+letter stays the separate temporary ASCII mode for one word.
- The current mode is updated from `setValue(_:forTag:client:)` and, on
  activation, from `TISCopyCurrentKeyboardInputSource` (only in the real app
  bundle, so tests do not depend on the selected input source).

### Icons

- The app icon is `Resources/SushI.icon` (Icon Composer). `build.sh` compiles it
  with `actool` into `SushI.icns` and `Assets.car` for light/dark appearances.
- `Resources/hiragana.tiff` (`す`) and `Resources/direct.tiff` (`S`) are
  original 32×32 menu icons with a cream nigiri sushi body and dark outline so they
  read in both light and dark menu bars. They carry 144 dpi metadata so the
  logical size is 16×16 pt, matching the menu bar slot.

### Candidate window (`CandidatePanel`)

- It is an `NSPanel` of our own, because the selection in `IMKCandidates` is not
  predictable.
- The bunsetsu preview is in this window, because apps draw the underlines of
  the text being converted differently.

### User dictionary

- The editor is a separate SwiftUI app (`SushIDictionary`), because opening
  the TSV with the default app started Numbers.

## License

- SushI is BSD 3-Clause; keep the copyright header in source files and
  `LICENSE`. `THIRD_PARTY_NOTICES.md` carries the dictionary (IPAdic/NAIST/
  ICOT/Okinawa), usage dictionary and Unicode CLDR notices. `build.sh` copies
  them into the app bundle. When adding data from `../src`, check its notice
  and update `THIRD_PARTY_NOTICES.md`.

## Testing

- `scripts/test.sh` runs all tests in about 20 seconds. `--filter NAME` selects
  some of them, and shows the figures they print.
- To check how a window looks, render its `makeView` to an image.
- Conversion matches 630 of 636 sentences in `evaluation.tsv`, and the test fails
  below that. `collocation.txt` consists of phrases from the same set, so the
  score overstates the accuracy on other text.
- Conversion itself still makes mistakes, e.g. 雨がフルかもしれない for
  `あめがふるかもしれない`.

## Open questions

Suggested to the user but not answered. Do not start on them unasked.

- Should Enter, Tab and Esc leave the ASCII mode that the Eisu key started?
- Should suggestions while typing leave out the conversion of the whole text?
