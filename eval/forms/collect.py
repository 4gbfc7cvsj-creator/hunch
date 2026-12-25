#!/usr/bin/env python3
"""collect.py <run-dir> <judge transcript>...: saves each judge agent's JSON lines as judging/judge-N.jsonl."""
import json, pathlib, sys
run = pathlib.Path(sys.argv[1]) / "judging"; want = set(json.load(open(run / "key.json")))
def strings(o):
    if isinstance(o, str): yield o
    elif isinstance(o, dict):
        for v in o.values(): yield from strings(v)
    elif isinstance(o, list):
        for v in o: yield from strings(v)
for n, path in enumerate(sys.argv[2:], 1):
    best = {}
    for line in open(path):
        try: texts = list(strings(json.loads(line)))
        except json.JSONDecodeError: continue
        for t in texts:
            got = {}
            for l in t.splitlines():
                try: r = json.loads(l.strip())
                except json.JSONDecodeError: continue
                if isinstance(r, dict) and r.get("id") in want and "s1" in r: got[r["id"]] = r
            if len(got) >= len(best): best = got or best
    (run / f"judge-{n}.jsonl").write_text("".join(json.dumps(best[k]) + "\n" for k in sorted(best)))
    print(n, len(best), "of", len(want))
