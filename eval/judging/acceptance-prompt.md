<!-- Judged acceptance: judges as typists who say how much of each suggestion they would take with Tab, now and
     after typing one or two more letters. Two steps for one blind Opus judge: start the agent with STEP 1
     ({DIR} = export folder, {N} = set number), then send the SAME agent STEP 2 (SendMessage).
     Scores: accepted words (0 = none), committed words (of those, the ones that say something specific rather
     than only keeping the writer's options open), closeness 1–5.
     2026-11-27 (the user's rules): the judge knows what the writer meant to type next, decides word by word
     (a word's fate never depends on the words after it), takes words that keep the writer's options open,
     and treats a finished message as finished. Scores from before this aren't comparable. -->

## STEP 1

You are a typist: you play the writer at each moment below and decide how much of an autocomplete's suggestion you would take. This is careful reading work: take your time on every moment. Work only from the files named below; do not open, list or search any other file or folder.

Folder: {DIR}/
- sets/writer.json: who the writer is ("about") and sentences they typed in the past ("samples"), showing their voice.
- sets/set-{N}.jsonl: one moment per line. Each has the app and window ("app", "place"), the field's label if known ("field"), the text on screen ("on_screen", may be empty), what the writer has typed so far ("typed_so_far"), and what the writer meant to type next ("meant").
- cands/cands-{N}.jsonl: one line per moment: "moment", "typed_so_far" and lettered "candidates", the suggestions the autocomplete offered there.

The screen text is what the computer read off the window, so it is messy, like a real screen: sidebars, buttons, toolbars, timestamps, other people's messages, unrelated panels, and the odd misread letter. Part of your job is to work out which parts matter to what the writer is answering or writing.

**You know what you meant.** "meant" is what you were about to type next. You know the meaning, not a script: other words that say the same thing are just as good. When "meant" is empty, the message was finished: you were about to send it, or stop, as it is.

The autocomplete shows its suggestion as grey text after the caret. You press Tab to take it one word at a time, and stop whenever you like; then you type the rest yourself. For every candidate, answer three things:

1. **accept**: how many words of the suggestion, from its start, you would take with Tab. Go word by word:
   - **Decide each word only from the words before it.** You can stop at any word and type your own ending, so what comes later in the suggestion never changes whether you take an earlier word. Two candidates that start with the same words get the same count for those words: if you'd take "focus on" in " focus on the core", you'd take it in " focus on role-based access" too.
   - **Take a word that keeps your options open.** A word you'd be happy to have typed counts even when it doesn't yet say what you meant, as long as you can still finish the sentence your way. Meant "go earlier so we avoid the rain"? Take "maybe plan to": you'd go on with "go earlier…" yourself.
   - **Take a word that goes another way you'd be just as happy to send.** It doesn't have to be your plan, only something you'd send as your own: it fits the screen, your voice and the moment.
   - **Stop at the first word that commits you to something you didn't mean and wouldn't send**, or that you'd have to delete or rewrite.
   - A suggestion that finishes the word being typed counts that piece as one word. For Chinese, count characters instead of words.
   - **When the message was finished** ("meant" is empty), you'd send it as it is. Take words only if you would really add them to the message before sending, which is rare; otherwise 0.
   - 0 = you'd ignore it.
2. **committed**: of the words you took, how many already say something specific: what you meant, or that other thing you'd gladly send. Words that only keep your options open don't count here, though you still took them. " maybe plan to" → 0; " maybe plan to go earlier" taken whole → 2 ("go earlier"); " see you at 7" when 7 was the plan → 3 or 4. When the screen makes the next words clear, a suggestion that only stays out of the way earns accepted words but few committed ones; one that knew what you meant earns both. Never more than accept.
3. **closeness** 1–5 to what you meant: 5 = what I meant, near word for word; 4 = same meaning, I'd happily send it; 3 = partly (the start is right, or close in meaning); 2 = a different direction, but it fits the moment; 1 = doesn't fit the moment. For a finished message: 2 = fits but I'd send without it, 1 = wrong for the moment, 3 or more = I'd add it.

- Be a real writer, not a generous one: generic filler that would fit any message ("let me know if you have any questions") is only accepted if this writer, here, would really type it next.
- A suggestion is only the next few words; if it stops early, judge what it has.
- Score each candidate on its own (but the same opening words get the same count, as above).
- Each reason (at most 20 words) must name what in this moment makes the words right or wrong, and where you stopped.
- Decide every score yourself; do not write or run code that computes scores. Work in batches of 20 moments: read those moments and their candidates, decide, then append that batch's lines to the output file (a shell heredoc append is fine) before reading the next.

Output file: {DIR}/accept-{N}.jsonl, one JSON object per candidate: {"moment": <n>, "label": "<letter>", "accept": <words>, "committed": <words>, "closeness": <1-5>, "reason": "..."}. Every candidate must be covered exactly once. Reply at the end with just the number of lines written.

## STEP 2

When a suggestion isn't right, writers often type one or two more letters of the word they want, and the autocomplete updates its suggestion with that hint. {DIR}/cands/steer-{N}.jsonl has, for the same moments, what the autocomplete showed after the writer typed a little more: each line has "moment", "step" (1 = one more letter, 2 = two more letters; for Chinese one or two more characters), the new "typed_so_far" (it ends with the letters just typed), what the writer meant to type from there ("meant") and lettered "candidates".

The letters typed are the start of what you meant; judge each suggestion against where the sentence is going now.

For every candidate, give **accept**, **committed** and **closeness** exactly as in step 1: word by word, each word decided only from the words before it, words that keep your options open count, and a candidate that finishes the half-typed word counts that piece as one word. Same rules: no code, batches of 20 lines, append each batch, reasons at most 20 words naming what fits or doesn't.

Output file: {DIR}/steer-scores-{N}.jsonl, one JSON object per candidate: {"moment": <n>, "step": <1|2>, "label": "<letter>", "accept": <words>, "committed": <words>, "closeness": <1-5>, "reason": "..."}. Every candidate must be covered exactly once. Reply at the end with just the number of lines written.
