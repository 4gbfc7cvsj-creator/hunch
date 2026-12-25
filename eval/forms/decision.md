# Official forms: decision rules (written 2026-12-22, before any run)

Question: do suggestions in official forms (claims, applications, complaints, reports) read better when the model is told
what the form is, without making anything else stiffer?

Arms (`arms-dev.json`), all built by the app's own code: `base` = today. `record` = where `OfficialForm` reads a form,
the note "This is an official form. Others will read it as a record, so it is plain, complete, and neutral in tone."
`record-entry` = the same, and the text is called "a form entry". `careful` = other words for the note. `always` = no
detection, one conditional sentence everywhere.

Cases: `cases-dev.jsonl` to pick an arm, `cases-test.jsonl` once, for the arm picked against `base`. The wording and the
cases are by the same author; the test half was not run or tuned on before the pick. Greedy decoding, so a run = a model.
Model: gemma-4-E4B-it Q5_K_M (the shipping model).

Judges: three Opus agents, blind, order shuffled per case, `judge-prompt.md`: tone 1-5 and quality 1-5 per suggestion.
A case's score is the mean of the judges. Paired bootstrap 95 % CI over cases.

Pick (dev): the arm with the highest tone + quality gain over `base` on the form cases, among those whose guard cases'
tone and quality are no more than 0.10 below `base`.

Adopt (test): on the form cases, tone gain CI above 0, and quality CI includes 0 or is above it; on the guard cases,
tone and quality both at most 0.10 below `base` (identical text for a detecting arm counts as 0). Otherwise nothing ships.
Also: `form-check` on real screens (`eval-captures.jsonl`) reads fewer than 1 in 100 as a form.

## Pick (2026-12-22, after the dev run, before the test run)

`record-entry` (highest tone + quality gain; `record` and `careful` were close). It is now what `formNote: "app"` does, so
`arms-dev.json`'s `record` arm no longer differs from `record-entry`. Test arms: `arms-test.json`.
