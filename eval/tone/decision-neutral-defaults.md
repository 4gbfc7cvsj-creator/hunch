# Neutral Chats default decision (crunch job 108, written 2026-12-03T19:45Z, before any run)

Question: the old Chats default ("here i'm texting friends … lol, idk, tbh …", still saved on installs that never
edited it) pushes a texting-friends register on every Messages conversation. Does a neutral default (friendly,
matches their energy, listens, loose punctuation; no "friends", no "short and casual", no slang list) do better
where the conversation isn't with friends, and lose little where it is?

Arms (mode app, noThread: the category default alone, as when ThreadTone finds no clear tone):
- O = old text (master's Chats preset, as notes);  N = the neutral Chats tone (the branch's new preset).
Cases: Chats chat cases only (the only category changed).
- Synthetic inline: Chats chat cases from cases-threads, cases-warmth, cases-no-clear, zh cases (cases-zh2,
  zh-Hant), plus 12 fresh neutral Messages threads (coworkers, family, neighbors; cases-neutral-fresh.jsonl).
- Real 36 Messages threads (eval/local/tone-real), Write for me drafts (--write).
Models: gemma-4-E4B-it Q5_K_M and Qwen3-1.7B Q4_K_M. Three blind Opus judges (judge-prompt.md), paired bootstrap,
2,000 resamples, N − O.

Rule:
- passes: on gemma, quality CI (all synthetic) includes 0 or above, the casual-thread tone/quality loss is
  ≤ 0.3 (point), and neutral+formal threads tone or quality N − O ≥ 0 (point) ; real drafts quality CI includes 0
  or above on both models.
- fails: any all-case quality CI below 0 on either model, or casual-thread quality loss > 0.5.
- otherwise neutral: report; wording is the user's call either way (the doc gives the texts side by side).

## Follow-up (written 2026-12-03T20:15Z, after the primary runs, before this one)
The primary real-draft runs left out job 98's newest-message line, which the user turned on for chat drafts
(tone-bundle-2 b16c2b9). Follow-up: the same real 36 drafts on gemma with `latest` on in both arms (the app as built
now). Same judges and test. Reported next to the primary result; it does not replace the primary verdict.

## Round 2 (user, 2026-12-03 ~20:50Z; written before these runs)
1. Work: B = job 77's split (tone "Clear and professional: …, brief, courteous and confident."; notes "Here I'm writing to
   coworkers, clients and business contacts.") vs W = neutral draft (tone without "brief"; notes "Here I'm mostly
   writing for work."). Work cases from the synthetic sets (inline, both models) + 12 formal drafts (gemma).
2. Chats notes: N = neutral tone, empty notes vs C = same tone + notes "Here I write chat messages: one message at a
   time, without an email-style greeting or sign-off." Chats cases (61, inline, both models) + real 36 drafts with
   the newest-message line on (gemma).
Both with the thread note on (the app as built: the tone is replaced when a thread tone is read; notes always go).
Rule, each comparison (new − old): adopt when gemma all-case quality CI includes 0 or above and tone point ≥ −0.1,
and no Qwen quality CI below 0. For C (a note added): adopt only when gemma quality or tone point is > 0 as well
(a note that adds nothing stays out).
