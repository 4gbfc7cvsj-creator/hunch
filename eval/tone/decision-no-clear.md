# No-clear-tone decision (job 82, written about 2026-12-03T09:10Z, before any reader change or run)

Finding (handover): ThreadTone reads "no clear tone" on 4/38 gate threads, all single incoming emails. One message
must reach ±1.5 alone; a single "!", "hey", pet names, "love you"/"xx" score nothing, and a sign-off + name line
("Thank you,\nGrace") ends the message so the long-sentence formal check never fires.

Reader change N (v2 signals) vs today's reader S (v1). Fresh cases written for this job, never used to pick signals:
eval/tone/cases-no-clear.jsonl (single incoming message threads: emails and first chat messages, casual and formal,
incl. casual mail that opens "Hi Alex," and formal mail with no title).

Reader rule (checked first, no model needed):
1. No new wrong reads: v2 reads 0 cases the wrong way on cases.jsonl, cases-confirm.jsonl, cases-warmth.jsonl and
   cases-no-clear.jsonl (v1 has 0 wrong on the first three).
2. It must move cases: on cases-no-clear.jsonl v2 reads right at least 6 more cases than v1, and at most 1 wrong.
If (1) or (2) fails, the reader change is dropped (reported as a finding) and no model run is made.

Model gate (only if the reader rule passes): S vs N on the cases-no-clear.jsonl moments where the read differs
(the others give identical prompts), both models (gemma-4-E4B-it Q5_K_M, Qwen3-1.7B Q4_K_M), three blind Opus judges,
judge-prompt.md as is. N passes if on gemma the paired bootstrap CI (2,000 resamples) of N − S tone is above 0 or
includes 0 with mean ≥ 0 AND quality CI includes 0 or above on both models. (Rationale: the reader adds a note the
gate already showed helps on threads; this checks the new reads don't hurt. A tone CI above 0 is the strong result.)

## Reader check (about 2026-12-03T09:12Z)
Correction to rule 1's note: v1 already had one wrong read (cases-confirm xa-04, a formal clinic text answered
"ya def!! ty"); v2 reads it the same, so the rule is read as "no new wrong reads". v2 changes 5 reads on the old
sets (mc-03, mc-06, mf-02, mf-04, xa-05: none → right) and none to wrong. Fresh set: v1 3/20 right, v2 14/20,
0 wrong either way (+11 ≥ 6). Reader rule passes; the model gate runs on the 11 fresh moments whose read differs.
