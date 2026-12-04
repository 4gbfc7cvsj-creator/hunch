# Write for me thread tone decision (job 88, written before any run)

Job 77 wired the thread note into Write for me (`SuggestionCoordinator.writeInput` → app instructions), never measured.
Moments: the 38 thread cases of eval/tone/cases.jsonl (no-thread cases left out: the arms are identical there), each as a
reply draft from an empty box with the instruction "Write my reply." (`hunch-eval tone --write`; reader v2).
Arms: S = category tone only (`noThread`), N = as built (thread note). Both models, three blind Opus judges, judge-prompt.md
plus one line: the suggestion is a whole drafted reply, judge it as one.
Rule: N keeps the thread note in drafts if on gemma the N−S tone CI is above 0 and quality CI includes 0 or above on both
models. If tone CI includes 0 with mean ≥ 0 and quality holds, keep it (it's already built) and report "no measured gain".
If quality drops (CI below 0) on either model: report, and propose leaving the note out of drafts.
