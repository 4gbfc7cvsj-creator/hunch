#!/usr/bin/env python3
"""Judging for official-form runs (`hunch-eval tone` output).
  judging.py sets  <run-dir>          -> judging/set.md + key.json (blind order; identical suggestions shown once)
  judging.py score <run-dir> [base]   -> paired bootstrap of every arm against `base`, form and guard cases apart
Judge answers: <run-dir>/judging/judge-*.jsonl (see judge-prompt.md)."""
import json, pathlib, random, statistics, sys
sys.path.insert(0, str(pathlib.Path(__file__).parent.parent / "tone"))
from judging import boot

cmd, run = sys.argv[1], pathlib.Path(sys.argv[2])
p = json.load(open(run / "tone.json")); d = run / "judging"
text = {(s["caseID"], s["arm"]): s["text"] or "(nothing shown)" for s in p["samples"]}
arms = [a["id"] for a in p["arms"]]
if cmd == "sets":
    d.mkdir(exist_ok=True); rnd = random.Random(22); out, key = [], {}
    cases = p["cases"][:]; rnd.shuffle(cases)
    for c in cases:
        options = sorted({text[(c["id"], a)] for a in arms}); rnd.shuffle(options)
        # The id names the group: give the judges a number instead.
        n = f"m{len(key) + 1:02}"
        key[n] = {"case": c["id"], "order": {a: options.index(text[(c["id"], a)]) + 1 for a in arms}}
        shown = "\n".join(f"{i}: {c['before'].rstrip()} **{o.strip()}**" for i, o in enumerate(options, 1))
        out.append(f"## {n}\nPage: {c['title']} ({c['domain']}), field: {c['label']}\n\nOn screen:\n```\n{c['screen']}\n```\n\n"
                   f"Typed so far: `{c['before']}`\n\n{shown}\n")
    (d / "set.md").write_text(f"# {len(cases)} moments\n\n" + "\n".join(out))
    (d / "key.json").write_text(json.dumps(key, indent=1)); print(d / "set.md")
else:
    base = sys.argv[3] if len(sys.argv) > 3 else "base"
    key = json.load(open(d / "key.json")); got = {}
    files = sorted(d.glob("judge-*.jsonl"))
    for f in files:
        for line in f.read_text().splitlines():
            if not line.strip().startswith("{"): continue
            r = json.loads(line); k = key[r["id"]]
            for a, i in k["order"].items():
                for m in ("tone", "quality"): got.setdefault((k["case"], a, m), []).append(r[f"s{i}"][m])
    short = [k for k, v in got.items() if len(v) != len(files)]
    print(f"{p['model']}, {len(files)} judges, {len(key)} cases" + (f", MISSING scores: {len(short)}" if short else ""))
    rows = {"official forms": ("form", "form-casual"), "of these, loose start": ("form-casual",), "guards": ("guard",)}
    print("\n| rows | arm | n | text differs | tone | change [95 %] | quality | change [95 %] |\n|---|---|---|---|---|---|---|---|")
    for name, groups in rows.items():
        ids = [c["id"] for c in p["cases"] if c["group"] in groups]
        for a in arms:
            cells = [name, a, str(len(ids)), str(sum(text[(i, a)] != text[(i, base)] for i in ids))]
            for m in ("tone", "quality"):
                v = [statistics.mean(got[(i, a, m)]) for i in ids]; b = [statistics.mean(got[(i, base, m)]) for i in ids]
                mean, lo, hi = boot([x - y for x, y in zip(v, b)])
                cells += [f"{statistics.mean(v):.2f}", "" if a == base else f"{mean:+.2f} [{lo:+.2f}, {hi:+.2f}]"]
            print("| " + " | ".join(cells) + " |")
