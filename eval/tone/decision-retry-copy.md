# Retry-on-copy for Write for me in Efficiency mode (job 96, written before any run; the user picked this flow 2026-12-03)

Flow R: a finished local draft that shares 10+ consecutive words with the screen is redone once with one extra task line
("Answer their last message in my own words; do not repeat or copy the conversation."); a second copy shows the panel note
"Couldn't draft a reply here. Try describing what you want to say." instead of a draft. S = today.
Moments: the 38 gate threads + the 12 formal-draft threads (50 reply drafts), Qwen3 1.7B (the Efficiency model);
`hunch-eval tone --write`, arms S / R. Only moments where R differs are judged (3 blind Opus judges, whole-draft line); a
note counts as "(nothing shown)" = 1/1, same as a copy would score at best.
Report: how many drafts copy, how many retries fix it, how many end in the note; N−S quality on the changed moments.
R is kept if quality CI on the changed moments includes 0 or is above it (a note can't be worse than a 1/5 copy by much;
the point is to stop showing copies). gemma isn't affected (Efficiency mode only); no gemma run.
