#!/usr/bin/env python3
"""collect.py <tasks-dir> <run-E> <run-Q> <agent-id>...: saves each judge agent's SET E / SET Q answers
as judging/judge-N.jsonl in the two runs (reads the agents' transcripts)."""
import json, sys
T, runE, runQ, ids = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
for n, aid in enumerate(ids, 1):
    texts = []
    def walk(o):
        if isinstance(o, dict):
            for v in o.values():
                if isinstance(v, str) and '=== SET E ===' in v: texts.append(v)
                else: walk(v)
        elif isinstance(o, list):
            for x in o: walk(x)
    for l in open(f"{T}/{aid}.output"):
        try: walk(json.loads(l))
        except json.JSONDecodeError: pass
    t = texts[-1]
    e, q = t.split('=== SET E ===')[1].split('=== SET Q ===')
    if '=== SET E ===' in q: q = q.split('=== SET E ===')[0]
    for run, body in [(runE, e), (runQ, q)]:
        lines = [x.strip() for x in body.splitlines() if x.strip().startswith('{')]
        open(f"{run}/judging/judge-{n}.jsonl", 'w').write('\n'.join(lines) + '\n')
        print(n, run.split('/')[-1], len(lines))
