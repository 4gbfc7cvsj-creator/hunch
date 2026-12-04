# App-context leak decision (job 84, written about 2026-12-03T09:23Z, before the change)

Finding (job 82): Qwen3 1.7B continues "I " with the prompt's own place line, "am typing in Google Chrome
(mail.google.com).", on single incoming emails (3/11 moments, both arms). Cause: the shipped chat framer (i1g1, built
on v1) writes "I am typing in <place>." and the preface-echo check only knows the document framer's phrases.
Not seen in the live log (1,335 shown suggestions, gemma) — a small-model problem.

Change F (filter, no prompt change): the post-processor gets the rendered place text; a suggestion that repeats a run of
3+ of its words (normalized: "google chrome mail google com") is suppressed as a meta reply, unless the typed text
already contains that run. Places shorter than 3 words are never checked ("Messages" stays safe). Generic framer phrases
("I am writing", "I am typing in") are NOT added: they'd block real openers like "I am writing to ask…".
(A prompt-wording change — e.g. v2's "The place I am typing this:" — would change shared prompt text: left for the
user.)

Rule: F ships on the branch if (1) every eval/tone case file (cases, confirm, warmth, no-clear, zh; both models)
shows the leak 0 times with F, and (2) no other suggestion changes (F only suppresses; any other change = fail),
(3) unit tests for the leak, a short place, and typed-text exemption. No judges: a suppression of a suggestion every
judge scored 1/5 vs showing nothing needs no taste call. Reported with counts before/after.

## First check (about 2026-12-03T09:28Z) and widening
Place-run filter: Qwen leaks 5 → 3, no other change. Missed: "am typing in Google" (cut after one place word) and
"am typing in Slack." (one-word place). Widened, before rerunning: runs are taken from the whole rendered line
("<lead-in> <place>", lead-ins "I am typing in" / "The place I am typing this") and must include a place word; the
3-word minimum for the place is gone. Unit tests added for both misses and for "am typing in a hurry" / "post it in Slack"
staying. Same rule on the rerun; read with the note that the widening was made after seeing these cases.
