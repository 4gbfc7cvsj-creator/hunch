#!/usr/bin/env python3
"""Context ablation judging (crunch job 111): like judging.py, but each moment shows each distinct suggestion once,
so arms that wrote the same text share one score.
  ablation_judging.py sets  <run-dir> [--write]       -> judging/set.md + judging/key.json
  ablation_judging.py score <run-dir> <base> <arm>... -> paired bootstrap of arm - base (tone, quality)
Judge answers: <run-dir>/judging/judge-*.jsonl, one {"id", "s1": {"tone", "quality"}, ...} per line."""
import json, random, sys, pathlib

def load(run):
    return json.load(open(pathlib.Path(run) / "tone.json"))

def sets(run, write=False):
    p = load(run); rnd = random.Random(111)
    arms = [a["id"] for a in p["arms"]]
    by = {(s["caseID"], s["arm"]): s["text"] for s in p["samples"]}
    d = pathlib.Path(run) / "judging"; d.mkdir(exist_ok=True)
    out, key, shown = [], {}, 0
    for c in p["cases"]:
        texts = sorted({by[(c["id"], a)] for a in arms}); rnd.shuffle(texts)
        key[c["id"]] = {a: texts.index(by[(c["id"], a)]) + 1 for a in arms}
        shown += len(texts)
        def show(t):
            t = t if t else "(nothing shown)"
            return f"\n```\n{t}\n```" if write else f"`{c['before']}`**{t}**"
        lines = "\n\n".join(f"{i}: {show(t)}" for i, t in enumerate(texts, 1))
        typed = "" if write else f"Typed so far: `{c['before']}`\n\n"
        out.append(f"## {c['id']}\nApp: {c['app']}\n\nOn screen:\n```\n{c['screen']}\n```\n\n{typed}{lines}\n")
    head = (f"# Moments ({len(p['cases'])}), {shown} suggestions"
            + (" (each a whole drafted reply)" if write else "") + "\n\n")
    (d / "set.md").write_text(head + "\n".join(out))
    (d / "key.json").write_text(json.dumps(key, indent=1))
    print(d / "set.md", shown)

def boot(diffs, n=2000):
    rnd = random.Random(1); m = len(diffs)
    means = sorted(sum(diffs[rnd.randrange(m)] for _ in range(m)) / m for _ in range(n))
    return sum(diffs) / m, means[int(0.025 * n)], means[int(0.975 * n) - 1]

def score(run, base, *others):
    d = pathlib.Path(run) / "judging"
    key = json.load(open(d / "key.json"))
    judges = []
    for f in sorted(d.glob("judge-*.jsonl")):
        rows = {}
        for l in open(f):
            l = l.strip()
            if l.startswith("{"):
                o = json.loads(l); rows[o["id"]] = o
        judges.append(rows)
    def mean(cid, arm, dim):
        vals = [j[cid][f"s{key[cid][arm]}"][dim] for j in judges if cid in j and f"s{key[cid][arm]}" in j[cid]]
        return sum(vals) / len(vals) if vals else None
    ids = list(key)
    lines = [f"### {run} ({len(judges)} judges, {len(ids)} moments)", "",
             "| arm | quality | quality − base [95% CI] | tone | tone − base [95% CI] | same text as base |",
             "|---|---|---|---|---|---|"]
    for arm in [base] + list(others):
        row = [arm]
        for dim in ("quality", "tone"):
            pairs = [(mean(c, base, dim), mean(c, arm, dim)) for c in ids]
            pairs = [(b, a) for b, a in pairs if b is not None and a is not None]
            row.append(f"{sum(a for _, a in pairs) / len(pairs):.2f}")
            if arm == base: row.append("")
            else:
                m, lo, hi = boot([a - b for b, a in pairs]); row.append(f"{m:+.2f} [{lo:+.2f},{hi:+.2f}]")
        row.append(str(sum(key[c][arm] == key[c][base] for c in ids)) + f"/{len(ids)}")
        lines.append("| " + " | ".join(row) + " |")
    print("\n".join(lines))

if __name__ == "__main__":
    if sys.argv[1] == "sets": sets(sys.argv[2], write="--write" in sys.argv)
    else: score(sys.argv[2], sys.argv[3], *sys.argv[4:])
