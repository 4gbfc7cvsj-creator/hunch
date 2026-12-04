# Real-thread confirmation decision (crunch job 97, written 2026-12-03T14:08Z, before any run)

Question: job 77's thread note was measured only on synthetic threads. Does it still help on the writer's real
Messages threads? Cases: 36 real Messages screens from eval/local/reply-confidence (one per moment, deduped, incoming
lines after the writer's last message; kept in eval/local/tone-real, never committed). Two modes, both models
(gemma-4-E4B-it Q5_K_M, Qwen3-1.7B Q4_K_M): Write for me reply drafts (--write) and the inline suggestion at an
empty field (before = ""). Arms: S = noThread (category tone only), N = the branch as built (thread note).
Three blind Opus judges, judge-prompt.md (writer = the "Me:" lines), paired bootstrap 2,000 resamples.

Rule (drafts are the primary read; inline is read the same way, reported separately):
- confirms: gemma tone N − S CI above 0, and quality CI includes 0 or above on both models.
- neutral: tone CI includes 0 and no quality CI below 0 → the note is harmless on real threads, gain unproven.
- fails: any quality CI below 0, or gemma tone CI below 0 → report as a finding, propose what to change.
Also reported (counts only): reader v2's reads on these 36 (casual/formal/none).
