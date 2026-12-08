# hunch-eval

Prompt, model and decoding comparison harness (design section 8). Build and run from the repo root:

```
export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
swift build -c release --product hunch-eval
M="/Volumes/Samsung 1TB/LLM/GhostType"
.build/release/hunch-eval inspect "$M"
.build/release/hunch-eval kvcheck "$M/gemma-4-E4B.i1-Q5_K_M.gguf"
.build/release/hunch-eval run \
  --models "$M/gemma-4-E4B.i1-Q5_K_M.gguf" "$M/gemma-4-E4B-it-Q5_K_M.gguf" \
  --configs eval/configs/*.json [--phrases eval/phrases.jsonl] [--subset tag] [--repeat N] [--quick] [--out dir]
.build/release/hunch-eval selftest
```

Reports go to `eval/reports/<timestamp>/` (`report.md`, `results.csv`). Exit codes: 0 ok, 1 failure, 2 usage.
Missing or invalid model/config files are skipped with a message. One model is loaded at a time
(n_ctx 2048, mmap, all layers on Metal).

## Passes
Every phrase runs twice per model x config. "cold" is the phrase as written (the engine keeps its KV cache, so
shared prefixes such as the chat system turn may be reused; the serve path is recorded). "replay" re-runs after 1-3
characters of the cold raw suggestion were appended (as if typed), measuring the warm per-keystroke path.

## Config format (`eval/configs/*.json`)
| key | meaning |
|---|---|
| `name` | label in reports (defaults to the file name) |
| `framer` | `auto`, `document-v1`, `document-v2`, `chat-prefill-v1` or `chat-prefill-v2` (a framer the model cannot use falls back; the report shows the effective one) |
| `length` | `short`, `medium`, `long`, `veryLong`, `ultra`; sets minWords/maxWords |
| `decode` | overrides for any `DecodeConfig` field (`maxTokens`, `firstTokenFanout`, `scoring`, `minMeanLogProb`, ...) |
| `promptTokenBudget` | framer token budget |
| `customInstructionsFile` | optional path (relative to cwd); read at runtime, never copied into reports |
| `addBOS` | `null` = trust the loaded vocabulary, `true`/`false` = force |
| `postConfidenceFloor` | extra mean log-prob floor, or `null` |

## Phrases (`eval/phrases.jsonl`)
One JSON object per line: `id`, `tags`, `before`, optional `after`, `surface` (SurfaceKind), optional `expect`
(acceptable first words of the continuation; for mid-word cases, the complete word), `aiTrap`. Tag `quick` marks
the 12 phrases run by `--quick`; `--subset <tag>` filters by any tag.

## Metrics
- AI-voice rate on traps: classifier verdict on the RAW candidate (before post-processing); "shown" is the verdict on
  what survived the filter; "trap shown" is how many traps still displayed something.
- Suppression rate and reasons; first-word match against `expect` (suppressed counts as a miss).
- Latency p50/p95 for time to first visible word and total, cold vs replay; decoded prompt tokens on replay.
- `--repeat N` re-runs everything and reports phrases whose raw output changed (determinism check).
- Rate metrics use the first repeat's cold pass.

## M3 additions
- The run engines use the app's post-processor (system spell checker, preferred languages, `DocumentFramer.prefacePhrases`). `--no-typo-check` drops only the spell checker, for A/B.
- Phrase tags: `ide` (code buffers: Swift, TypeScript, Python, shell; `closer` marks a caret in front of an auto-closed closer, run with `--subset ide`), `zhtrad` (traditional Chinese), `zhsimp` (kept simplified), `zhshort` (2-6 character prefixes), `typo` (last typed word misspelled; should be suppressed as `likelyTypo`), `rare` (correctly spelled rare word or name; must not be suppressed). The report has an "M3 checks" section per cell.
- `selftest` also fails when a `DocumentFramer.prefacePhrases` entry of 4+ words is not caught by HunchText's built-in preface list.
- `bias --model <file> --config <config.json> [--vocab eval/bias/vocab.json] [--cases eval/bias/cases.jsonl] [--strengths 0,1.5,3] [--no-typo-check]`:
  runs fit / no-fit cases plus the English `expect` phrases at each strength with a synthetic vocabulary; writes `bias-report.md` and `bias-results.csv`.

## Real-world suite (the eval quality changes are judged by, since 2026-11-27)

One command runs everything for a config pair and prints a verdict table:

```
.build/release/hunch-eval suite --baseline eval/real-world/configs/master.json \
  --candidate my-change.json --decision eval/local/real-world/decisions/<name>.json [--split dev]
```

- **Decision first.** The decision file (JSON: `written`, `question`, `split`, `rules`) is written before
  the run: each rule names a metric of the table, `better` (interval's low end above `margin`) or
  `noWorse` (above −`margin`); the first rule is the primary one. Verdicts: ADOPT (every rule passes), WORSE (a rule's whole
  interval is on the losing side), INCOMPLETE (a rule's metric not measured, e.g. judges not run yet), else
  NO DIFFERENCE SHOWN. Subset rows with few cases (n < 20) are for reading, not for rules. The suite copies it into the run folder and
  stamps its hash. `--split test` only runs with a decision file written for the test split: the test half
  is for final verdicts only.
- **Configs** (`eval/real-world/configs/*.json`): `name`, `model` (`$M/` = the models folder, `$HUNCH_MODELS`),
  `contextOff` (context to leave out for an ablation: `screen`, `windowTitle`, `clipboard`, `about`,
  `styleExamples`), `profile` (a replay profile instead of the default), `args` (any `replay` options, e.g.
  `["--floor", "-3.0"]`, `["--framer", "chat-prefill-v5"]`), `seeds` (realistic-typist seeds, default `1,2`),
  `replies`, `repliesArgs`, `evalBinary` (the `hunch-eval` this arm runs with, for version comparisons; default
  this one). Each arm runs in its own process. Rules may also use `fewer` / `noMore` for the lower-is-better
  rows (the interval's high end below −margin / +margin).
- **Same context as real use.** Both arms run with your saved settings (copied into the run as
  `settings.json`; `--settings` for another file): decode, length, pause, min words. The default profile
  sends what the app sends: screen text, window title, your About me (when "Use my personal information" is
  on), two writing samples, the app's screen budget, and the bake-off's clipboard mix (usually none,
  sometimes an unrelated copy). Your messages keep the screen the app really sent (from eval captures);
  repo cases' hand-written screens go through the app's screen pipeline (`--app-screen-tag src:repo`).
  Not yet sent: your learned words and phrases (the eval never reads your history store).
- **Tiers.** (1) Replay of the frozen real-world case set with the realistic typist, two seeds per config.
  (2) Suggested replies at an empty field (`replies-check`). (3) Judged acceptance on moments drawn evenly
  from four confidence bands (`--per-band 10`): both arms are also asked again after one and two more
  letters of the real text (steering). Plus a few finished messages (`--finished 6`): both arms are asked at
  the very end of the text, where the writer would send it as it is. Sets go to `<run>/judging`; start one
  Opus agent per set with `eval/judging/acceptance-prompt.md` (STEP 1, then STEP 2 to the same agent by
  SendMessage), then `hunch-eval suite --report <run>` adds their rows.
- **How the judges think** (the user's rules, 2026-11-27). Each judge plays the writer and is told what the
  writer meant to type next (the case's real next words; empty at a finished message), not the exact words
  to match. Per suggestion: **accept** (words taken with Tab), **committed** (of those, the ones that say
  something specific rather than only keeping the writer's options open) and closeness 1–5. Word by word,
  each word decided only from the words before it: what comes later never makes an earlier word worse, so
  two suggestions with the same opening words get the same count for them (the report enforces this and
  says how many scores it raised). A word that keeps the writer's options open ("maybe plan to") is taken;
  so is one going another way the writer would gladly send. At a finished message, taking anything is rare.
  Generic-and-safe earns accepted words but few committed ones; specific-and-right earns both.
- **Rows**: net time saved (seconds per 100 characters: keys not pressed × one key − 150 ms per shown
  suggestion; also at 0 and 300 ms), characters accepted per 100 typed, taken per shown, shown per 100 typed,
  late results dropped, keystrokes saved, net time per bucket, net time on your messages with and
  without a captured screen, replies usable, judges' words taken (best of as cut, +1 and +2 letters; and per
  band), words taken as shown, share taking a word, committed words taken, closeness, shown with no word
  taken (lower is better), shown at a finished message (lower is better; needs no judges) and words added to
  a finished message. All are ratios of sums over cases with paired bootstrap 95 % intervals (2,000
  resamples, runs summed per case first). After the judges, `<run>/judging/examples.md` lists the moments
  where the arms differ most, both ways, with every judge's reason.

The parts can also run alone:

- `fit-typist [--since D] [--until D] [--out eval/local/real-world/typist-fit.json]`: fits the realistic
  typist to the live log and the typing samples' key timing, prints the fitted numbers.
- `replay … --typist real[=fit.json] [--typist-seeds 1,2] [--pause 500] [--settings settings.json]`: the
  realistic typist (`RealTypist.swift`): an event clock with real key gaps; a key within the pause cancels a
  request; a result arriving after the next key shows only if the keys since are its start, else it's
  dropped; a shown suggestion is taken with the fitted chance for its number of right words, and after
  each taken word the typist goes on with the fitted chance. `--settings` uses the app's decode, length,
  pause and min-words settings and prints the live log's config id for them. Writes `case-results.jsonl`.
- `sim-live --model <gguf>`: replays the typing samples of each logged config period with that period's
  pause, with the perfect and the realistic typist, and compares with what the live log recorded for the
  same messages (`eval/local/real-world/sim-live/sim-live-report.md`). When sim and live disagree, live wins.
- `real-cases [--per-bucket 40] [--refreeze]`: the case set from typing samples, eval captures, history and
  the repo sets, balanced over chat / email / document / aiPrompt / zhTrad / code, text from accepted
  suggestions cut off, split dev/test by a hash of the id and frozen (`manifest.json`).
- `replies-check --model <gguf> --moments eval/replies/tier-moments.jsonl [private moments]`: suggested
  replies with automatic flags for wrong language/script, the wrong speaker's side (parroting, copying the
  screen, hand-listed wrong-side phrases, answering when the writer spoke last) and meta text.
- `live [--calibration eval/local/live-kept-calibration.json]`: the live log's numbers per build. Its
  headline is **kept**: suggestions taken with the accept keys and not edited back within 30 s (until
  focus leaves, which usually means sent), per shown and per 100 typed. Builds from before 2026-12-06
  watched for 10 s only and are marked †. `--calibration` writes the kept rate per first-word confidence
  band and suggestion length; with that file in place, the suite adds **est. characters kept per 100
  typed** (each replay accept times its cell's live rate; cells with under 50 live accepts use the overall
  rate). Refresh the file before a bake-off; runs from before 2026-12-06 lack the per-cell accepts and skip
  the row.
- `drift <replay dir>...` and `drift --live`: voice drift, measures only (no judges): letters per word,
  rare words, contractions, punctuation, capitals after a sentence's first word, and Apple's on-device
  sentiment. Replays compare each shown suggestion with what the writer really typed next (same number of
  words); live compares the text taken with Tab with the same number of the writer's own words before it.
  The gap is suggestions − writer with a 95 % bootstrap interval. The suite adds the same measures as
  **voice** rows (the two arms' suggestions; the writer's value in the label).

Everything personal stays under `eval/local/real-world/`.

## Bake-off (model, framer and version comparisons)

A **bake-off** compares models, prompt framings or Hunch versions on what using Hunch feels like. Since
2026-11-27 it **runs through the real-world suite** (above): your settings, your own messages and
captured screens plus the repo sets, judged acceptance with steering as the headline. The old 40-moment
path (`rate --moments-from`, the made-up writer's persona) is only for builds older than the suite
(see "Older versions" below).

1. **The request is the app's.** The eval builds every model request with the app's own code
   (`SuggestionRequestBuilder` in HunchCore, which `SuggestionCoordinator.makeRequest` also calls), so
   there's no copy to keep in step. What the eval can't give it yet, as data (2026-11-27): no text after the
   caret (cases have none), the default per-app policy (cases have no bundle id), no suggestion style, no
   keyboard scripts limit, writing samples from other cases instead of your sentence library, no learned
   words (both crunch job `learned-eval`). Note in the report which of these could matter for the change.
2. **One config per arm** in `eval/real-world/configs/`:
   - a model: `model` (and the model's framer, if it isn't the default, in `args`: `["--framer", "id"]`);
   - a framer or prompt change: same `model`, `args` `["--framer", "id"]` or the option being tested;
   - a Hunch version: `evalBinary` = that version's `hunch-eval`, built in its own worktree
     (`git worktree add scratch/bakeoff-wt/<v> <commit>`, `swift build -c release --product hunch-eval`).
     The build must know the suite's replay options (`--typist real`, `--settings`, `--points`): versions
     from the suite on. Older ones: "Older versions" below.
3. **Decision file first** (`eval/local/real-world/decisions/<name>.json`): primary rule
   `judgeSteerWords` (`better` by 0.2 for "is it better", `noWorse` by 0.1 for "is it at least as good"),
   then `judgeCommitted` `noWorse`, `judgeShownUnused` `noMore` by 0.05; add `finishedShown` `noMore` when
   the change touches when suggestions show. For timing changes (pause, latency, late drops, show rate,
   speed, first suggestion in a field) add `netTime` too: the replay typist tracks the live log there
   (`sim-live`). For anything about what a suggestion says, replay rows are for reading only: its typist
   takes only words that match the written text exactly (the screen-off check: judges −0.96 words, interval
   below zero; replay net time −0.07, not separated).
4. **Run** `hunch-eval suite --baseline a.json --candidate b.json --decision d.json` (dev split), then three
   Opus judges (STEP 1, STEP 2) and `suite --report <run>`. Inside the noise and it matters: more moments
   (`--per-band 20`), or the test split with a decision written for it.
5. **Show the user**: the verdict table and `judging/examples.md` (the moments where the arms differ most,
   with the judges' reasons), so they can check the judges think like them. Their own blind rating
   (`rate`, the 40-moment page) only when the judges show the candidate is clearly better.

### Older versions

Builds from before the suite can't run its arms. For them, the 2026-11-19 path still works: `rate
--moments-from` on 40 moments (20 written, 20 noisy, each as cut, +1 and +2 letters, `--app-screen`),
`scratch/eval-tools/history_bakeoff_patch.py` to backport replay and `--moments-from`, and the judge
scripts in `scratch/eval-tools/history_bakeoff_*.py`. Those judged with the 2026-11-19 prompt (blind
intents, no "meant", no committed words): take it from git (`git show 3f24819:eval/judging/acceptance-prompt.md`),
or give its sets a "meant" field and use today's prompt. Results from the two prompts aren't comparable.

## Replay (keystrokes saved)

```
.build/release/hunch-eval replay --models "$M/gemma-4-E4B-it.i1-Q5_K_M.gguf" "$M/Qwen3-1.7B.i1-Q4_K_M.gguf" \
  [--cases eval/replay/cases.jsonl] [--profiles eval/replay/profiles/fresh.json eval/replay/profiles/full.json] \
  [--limit N] [--probes 40] [--out dir]
```

A simulated person types each message in `eval/replay/cases.jsonl` (80 messages: 72 English, 4 traditional Chinese,
4 code; chat, email, notes and docs, AI prompts) one character at a time. Whenever the suggestion's next word is
exactly what comes next, they accept it with one key; a typed character the suggestion predicted shrinks it, any
other hides it. Requests are awaited one at a time, so a run is deterministic (`typing` covers timing). The app's
prompt budget (3584 tokens), medium length and 2-word floor apply.

- **Profiles** (`eval/replay/profiles/`): `fresh` is a new install (app name, surface, the macOS full name, system
  languages); `full` adds screen text, window title, clipboard, an "about me" and 2 writing samples picked from the
  other messages typed in the same kind of place.
- **Headline**: keystrokes saved = 1 − keys pressed / characters. Also words accepted per shown suggestion, shown
  suggestions that helped vs wrong ones, requests that showed nothing, AI voice shown, request latency, first request
  in a field, memory.
- **Output**: `replay-report.md`, `replay-results.csv` (per case), `replay-suggestions.csv` (every shown suggestion
  with what was typed next), and `rate.html`: a blind rating page with the same 40 moments for every model (full
  profile), identical suggestions merged, model names hidden until Reveal. Ratings stay in the browser.
- **Case format**: `id`, `surface`, `tags`, `app`, optional `domain`, `windowTitle`, `fieldLabel`, `screen`,
  `clipboard`, `prefix` (already in the field), and `text` (what is typed). Generic names only; the file is pushed.

### Your own history (local only)

```
.build/release/hunch-eval history-cases [--max 80] [--out eval/local/replay-history.jsonl]
.build/release/hunch-eval replay --models ... --cases eval/local/replay-history.jsonl --out eval/local/replay-history-report
```

`history-cases` reads the sentences Hunch saved from your typing (encrypted local history, read only) and writes
them as cases under `eval/local/`, which git ignores. History keeps only text and app, so these cases have no screen
text and their surface is guessed from the app. Keep the report under `eval/local/` too.

## Noisy cases

`eval/replay/noisy-cases.jsonl` (40 cases) has screens like real captures: 20 group chats (Discord,
Slack, WhatsApp, Messages, Teams, LINE; 4 traditional Chinese) where several people talk over each
other and the writer answers one thread, with reply previews, reactions, badges and timestamps; and
20 cluttered screens (Mail, Gmail, Outlook, Claude, ChatGPT, Claude Code, Notion, Jira, Docs, forms,
Reddit, LinkedIn, Obsidian) with sidebars, toolbars, model pickers, ads and a few misread letters.
Some cases start with text already in the field (`prefix`) or a field label.

## Two-sided chat cases

`eval/replay/two-sided-cases.jsonl` (10 cases: Messages, WhatsApp, Telegram, Signal, LINE, Claude; 2 traditional
Chinese, 2 group chats) are 1:1 and group chats where the writer's own messages are on screen, so the next message
only makes sense once you know which side wrote what. With `--app-screen`, screen lines can carry a layout marker
that the eval turns into line positions for the app's screen pipeline, which then labels speakers ("Me: …",
"Them: …", a sender's name) in chat places (`ChatSides`):

- `» ` a line of the writer's own right-aligned bubble (consecutive ones are one bubble);
- `~ ` a sender's name in small type above the other side's bubble (group chats);
- `= ` a centered line (title bar, day stamps, "online").

Unmarked lines start at the column's left edge, as before; without `--app-screen` the markers are just dropped.
Leave out field placeholders ("iMessage", "Type a message"): the app reads the field's own text out of the screen.
`--no-sides` turns the labels off (the "before" side of a comparison), and
`hunch-eval app-screen --cases <file> [--no-sides]` prints each case's screen as the model would get it.
Case apps that are bubble apps (Messages, WhatsApp, Signal, Telegram, LINE, Claude, ChatGPT, LM Studio) are labeled as
the app labels them, so a screen of only the other side's messages gets labels too; AI chat apps get no sender names.

To replay real reads instead of made-up cases, turn on debug logging (Diagnostics) and use
`hunch-eval screen-log --log ~/Library/Logs/Hunch/screen.log [--grep text] [--last N] [--bundle id] [--dump]`:
it runs each logged OCR read (lines with their rects, the field, the caret) through the screen pipeline and prints the
screen text the model would get (`--bundle` sets the app, default Messages; `--dump` also prints the raw lines).
Run it before and after a `ChatSides` or pipeline change and diff the two outputs to see every read it changes.

## Personal context (`eval/replay/persona.json`)

The `full` profile sends what the app sends for someone who has typed with Hunch for a while
(since 2026-11-19; earlier results were measured without it). Its `persona` names a made-up writer,
Alex Morgan, a product manager in Seattle who also writes traditional Chinese:

- **Instructions**: short general instructions, and per-app instructions for Slack, Messages, Gmail
  and LINE (other apps have none, as for most users).
- **Learned words and phrases, and writing samples**: about 250 past sentences across the case apps
  (mostly chats, work chat and email, dated over the last two months), including habits: names,
  places and work terms typed again and again in the same phrasings ("sync with Riley", "file a Jira
  ticket"). The sentences fill a throwaway history store as writing samples, and each one is also
  *typed* through the app's learning path, on its own date: at every word a suggestion is showing and
  the writer types their own word over it. So the app's rules decide which words are learned and
  with which context (3+ times on 2+ days; about 20 words), as in real use; two more are added by
  hand like a Settings list. The app's `HistoryService` then answers learned words, learned phrases
  and per-app samples, with Personalize word choice at its default (1.5). Your real history is never
  read. No past sentence shares a five-word run with any case, so phrases can't hand over the answer.
- **Personal cases** (`eval/replay/personal-cases.jsonl`, 15, tag `personal`): moments where the next
  word is one of the writer's own (Riley, Priya, Jira, SOW, microspikes…) and the screen doesn't show
  it; `cutBefore` names the word, so a moment is cut right before it (then +1 and +2 letters). Add them
  to a bake-off whenever learned words or phrases could matter.
- **Clipboard**: as with the app's 5-minute clipboard, most moments have none; about a quarter get an
  unrelated copy (a link, an address, a tracking number); six cases get a related one (an error message,
  a flight, a baggage report). Cases with their own `clipboard` keep it.

Code moments get instructions but no learned words or samples, as in the app. `fresh` stays a first
run with no personal context. Rebuild the persona with `scratch/eval-tools/persona_gen.py` (it also
writes the judges' writer sheet). To see what each request gets, set `GT_PERSONA_DEBUG=1`.

## Long-context cases

`eval/replay/long-cases.jsonl` (40 cases: 20 AI chat threads in Claude/ChatGPT, 20 email chains) gives the model
about 400–1,600 tokens of screen text instead of a line or two. 16 cases (tag `far`) continue with a detail
that only appears far up the screen. Run them like any replay set:

```
.build/release/hunch-eval replay --models ... --cases eval/replay/long-cases.jsonl --out eval/reports/replay-long-<name>
```

Run each model in its own process on a 24 GB Mac (several big models in one run can fail to load and show
nothing). Rating pages and judges get the full screen text.

**Your own long contexts**: Settings → Privacy → Diagnostics → Save eval captures writes each message you send in
an AI chat (Claude/ChatGPT apps and sites) or email (Mail, Outlook, webmail), with the screen text the model saw
at its start, to `~/Library/Logs/Hunch/eval-captures.jsonl` (plain text, this Mac only). Turn it into a local
replay set with:

```
.build/release/hunch-eval capture-cases [--min-screen 2000] [--out eval/local/replay-long-real.jsonl]
```

## Blind judges

`judge-export` / `judge-report` add the unrealistic rate from three blind Opus judges to a rating
page comparison. Costly; only for model selection and framer tuning. See `eval/judging/README.md`.
