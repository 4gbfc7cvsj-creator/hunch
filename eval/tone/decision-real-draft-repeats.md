# Real-thread draft repeats decision (crunch job 98, written 2026-12-03T14:20Z, before any run)

Problem (job 97): Write for me drafts on 36 real Messages threads repeat the writer's sent lines or copy the screen
(gemma N 16/36 by script, judged quality 1.88; Qwen 1.17). A copy guard alone would only hide them (job 98 step 2:
catches 43/71 real gemma drafts, none judged ≥ 4, but kept drafts still ~2.2/5).

Arm L (eval only, request flag, off in the app): the write prompt also names the other side's newest message(s) after
my last one ("The message I am answering: … Reply to it; do not repeat what I already said."). Nothing added when
my message is the last one. Compared with N (the branch as built, thread note on) on the same 36 real cases, both
models, plus the 38 synthetic gate threads (job 88's cases-threads) as a guard. Three blind Opus judges.

Rule: L is proposed (spec for the user: it changes shared prompt text) if on the real set gemma quality L − N has a
CI above 0 and Qwen's quality CI is not below 0, tone CI not below 0 on either model, and on the synthetic threads
gemma quality L − N CI includes 0 or above. Otherwise report what changed (copy counts) and leave it on the branch.
