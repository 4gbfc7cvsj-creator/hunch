# Context ablation decision (crunch job 111, written 2026-12-03T20:22Z, before any run)

Question (the user): are we over-engineering the prompt? Small models get confused by extra wording. Does quality hold
if each extra part is dropped, and could Efficiency mode (Qwen3 1.7B) run on a much leaner prompt?

Inventory: the app's own prompt log (6,826 requests since 2026-12-01, this Mac): median prompt 484 tokens (p90 743).
Per block (median when present): screen 138 (in 98 %), fixed instruction 102, tone + notes 97 (96 %), About me 77
(9 %), saved sentences 39 (73 %), clipboard 19 (9 %), learned words 16 (19 %), place line 12, languages 11.

Tier 1, judged (tone harness, the app's request builder; drops applied to the built request):
- Arms: A = all (as built, thread note on); T = no tone (category tone and thread note); N = no notes (the place's
  notes); S = no screen (and so no thread note, as in the app without screen text); B = no About me / writer name;
  P = no place line (app, site, field label); L = lean: field text + place line + thread note only (no category tone,
  notes, About me, writing habits, screen text); LS = L + screen text.
- Inline mid-sentence: cases-ablation.jsonl (cases-threads 38 + neutral-fresh 12 = 50 synthetic moments).
- Write for me drafts, newest-message line on (as built): the real 36 Messages threads (eval/local/tone-real);
  arms A, T, N, B, P, LS (no screen-less draft arm: a reply drafted without the thread is not a real use).
- Both models: gemma-4-E4B-it Q5_K_M and Qwen3-1.7B Q4_K_M (Efficiency). Three blind Opus judges (judge-prompt.md),
  paired bootstrap, 2,000 resamples, arm − A, quality and tone.

Tier 2, unjudged (suite replay metrics): learned words/phrases, saved sentences, About me and clipboard via the suite's
`contextOff` (replay of real typing with the realistic typist: accepted words, taken/shown, net time). Run only if
the 5-hour budget allows; else left as the next step.

Rule (per part, per model):
- **earns its place**: dropping it lowers quality with the whole CI below 0.
- **candidate to drop** (Efficiency mode when on Qwen): dropping it gives a quality CI that includes 0 or is above
  0, and the point loss is ≤ 0.1 on both quality and tone.
- otherwise **unclear** (report the numbers).
- Lean profile for Efficiency: proposed only if L or LS on Qwen has a quality CI that includes 0 or above and a tone
  point loss ≤ 0.2. Prompt tokens saved are reported from the inventory. Nothing changes any default: the user decides.
