# Tone gate decision (written 2026-12-03T04:13Z, before any run)

Arms: A = today's category preset instructions in the app-instructions slot (Chats: casual lowercase texting;
Work: professional; Slack: none). B = "Match the tone of my own earlier messages in this conversation; if there are
none, match theirs." Same slot, same length (the category's), everything else as the app builds it.

Cases: eval/tone/cases.jsonl, 38 synthetic threads (8 groups). Runs: two models (gemma-4-E4B-it Q5_K_M, the
user's active model; Qwen3-1.7B instruct Q4_K_M, the Efficiency model). Greedy decoding, so a run = a model.

Judges: three Opus agents, blind (A/B order shuffled per case), per suggestion: tone fit 1-5 (does it sound like
this writer in this conversation: the writer's own earlier messages first, else the other side's) and quality 1-5
(realistic, on-topic, the writer's side, something they'd plausibly take). Per case the score = mean of judges.

Rule: B passes if, in EACH run, the paired bootstrap 95 % CI (2,000 resamples over cases) of B − A on tone fit
is above 0, and the CI of B − A on quality includes 0 or is above 0 (no drop). Otherwise B fails and the heuristic fallback (queue section 77) is built and measured the
same way. Group rows (n ≈ 5) are for reading only.

## Final check (written 2026-12-03T04:34Z, before judging)
Arms: O = the old category presets (Work, AI, Chats texts from master 4467fb0; Slack none) in the app slot;
N = the branch as built (89ed35c: category tone + notes, ThreadTone's soft note when a thread is on screen).
Cases: the 38 threads plus 10 no-thread cases (new email, doc, AI prompt, first chat message). Same judges and
prompt (one added line for no-thread moments). Rule: N's tone − O's tone CI above 0 on gemma E4B (the user's
model), quality CI includes 0 or above on both models; the no-thread rows (n = 10) are read for a clear drop only.

## Wording round (written 2026-12-03T04:51Z, before running)
Arms (all the branch as built; only the thread note differs, so the 10 no-thread cases are left out of judging):
S = the current note (ThreadTone.instruction); T = short ("Casual conversation: write like my own messages here.");
D = describe what the writer's own messages in the thread do (lowercase, slang seen, emoji, greetings…), from
eval's describeThread; R = S + "Answer what they said in my own words; don't reuse their phrasing." (aimed at the
blander replies when the other side is casual and you're formal). All four arms in one blind set per moment, three
Opus judges, both models.
Rule: a variant replaces S only if, on gemma E4B, its tone − S's tone CI is above 0 OR its quality − S's quality
CI is above 0, with the other metric's CI including 0 or above, and on Qwen neither metric's CI is below 0. With
three variants against one baseline, a lone CI that only just clears 0 is read with caution (a second round on
new cases before switching). Otherwise S stays.

## R confirmation round (written 2026-12-03T05:05Z, before running)
Fresh cases, never used to pick a wording: eval/tone/cases-confirm.jsonl, 24 threads (8 with the other side casual
and you formal, 8 the other way round, 4 same-register casual and 4 formal as guards). S (current note) vs R
(S + "Answer what they said in my own words; don't reuse their phrasing."), three blind Opus judges, both models.
Rule: R replaces S if, on gemma E4B, R − S quality has a CI above 0, or its point estimate is above +0.10 with
the CI including 0 and the mixed-register rows (n = 16) above 0 on gemma. In both cases R's tone CI must include
0 or be above it on both models, and Qwen's quality CI must not be below 0. Otherwise S stays.
