# List-chat threads: decision (crunch job 117, written 2026-12-04T01:40Z, before any run)

ThreadTone now reads list-chat sender headers ("Jamie Fox  9:40 AM") when a screen has no speaker labels (Slack,
Discord before its avatar matching knows the writer). Same binary, HUNCH_LIST_HEADERS=0 (N, as master) vs on (R).

Sets:
- cases-list-chat.jsonl: cases-threads' 23 chat cases rewritten in Slack's header layout (writer = Alex Morgan)
  job 114's 3 Slack cases (26 in all), app Slack. Inline (case "before") and Write for me drafts (newest-message
  line on, as the app does for chats).
- Real Discord screens (eval/local/list-chat/cases-discord.jsonl, 10; the writer's name unknown, so only the tone
  read changes), inline.
Models: gemma-4-E4B-it Q5_K_M, Qwen3-1.7B Q4_K_M. Three blind Opus judges on the moments where R and N differ,
paired bootstrap over all moments (identical = 0), eval/tone/score_differ.py.

**Passes** when all hold:
1. Slack drafts, gemma: quality R − N CI wholly above 0;
2. Slack inline, both models: quality CI not wholly below 0 and point loss ≤ 0.1; tone point loss ≤ 0.1;
3. Discord real inline, both models: quality CI not wholly below 0.
Pass → proposal for the user (a reader change, merged only with their OK). Fail → finding.
