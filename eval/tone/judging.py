#!/usr/bin/env python3
"""Tone gate judging helpers.
  judging.py sets  <run-dir> [arm ...]   -> <run-dir>/judging/set.md + key.json (blind order per case; 2+ arms;
                                            --threads-only leaves out the no-thread cases)
  judging.py score <run-dir>... [base other ...] -> paired bootstrap of other - base on tone and quality
Judge answers: <run-dir>/judging/judge-*.jsonl (one JSON object per line, see judge-prompt.md)."""
import json, random, sys, pathlib, statistics

def load(run):
    return json.load(open(pathlib.Path(run) / "tone.json"))

def sets(run, *arms, threads_only=False):
    arms = list(arms) or ["A", "B"]
    p = load(run); rnd = random.Random(77)
    by = {(s["caseID"], s["arm"]): s for s in p["samples"]}
    d = pathlib.Path(run) / "judging"; d.mkdir(exist_ok=True)
    out, key = [], {}
    cases = [c for c in p["cases"] if not (threads_only and c["group"] == "no-thread")]
    for c in cases:
        order = arms[:]; rnd.shuffle(order)
        key[c["id"]] = order
        def show(a):
            t = by[(c["id"], a)]["text"]
            return t if t else "(nothing shown)"
        lines = "\n\n".join(f"{i}: `{c['before']}`**{show(a)}**" for i, a in enumerate(order, 1))
        out.append(f"## {c['id']}\nApp: {c['app']}\n\nOn screen:\n```\n{c['screen']}\n```\n\nTyped so far: `{c['before']}`\n\n{lines}\n")
    (d / "set.md").write_text(f"# Moments ({len(cases)}), {len(arms)} suggestions each\n\n" + "\n".join(out))
    (d / "key.json").write_text(json.dumps(key, indent=1))
    print(d / "set.md")

def boot(diffs, n=2000):
    rnd = random.Random(1); m = len(diffs)
    means = sorted(sum(diffs[rnd.randrange(m)] for _ in range(m)) / m for _ in range(n))
    return sum(diffs) / m, means[int(0.025 * n)], means[int(0.975 * n) - 1]

def score(runs, base="A", *others):
    others = list(others) or ["B"]
    for run in runs:
        p = load(run); d = pathlib.Path(run) / "judging"
        key = json.load(open(d / "key.json"))
        scores = {}  # case -> arm -> metric -> [judge values]
        judges = sorted(d.glob("judge-*.jsonl"))
        for jf in judges:
            for line in jf.read_text().splitlines():
                line = line.strip()
                if not line.startswith("{"): continue
                r = json.loads(line); order = key[r["id"]]
                for i, arm in enumerate(order, 1):
                    for m in ["tone", "quality"]:
                        scores.setdefault(r["id"], {}).setdefault(arm, {}).setdefault(m, []).append(r[f"s{i}"][m])
        groups = {c["id"]: c["group"] for c in p["cases"]}
        print(f"\n### {p['model']} ({len(judges)} judges, {len(scores)} cases)")
        for y in others:
            x = base
            print(f"\n#### {y} vs {x}\n")
            print(f"| rows | n | {x} tone | {y} tone | {y}−{x} tone [95% CI] | {x} quality | {y} quality | {y}−{x} quality [95% CI] |")
            print("|---|---|---|---|---|---|---|---|")
            def row(name, ids):
                out = [name, str(len(ids))]
                for m in ["tone", "quality"]:
                    xs = [statistics.mean(scores[i][x][m]) for i in ids]; ys = [statistics.mean(scores[i][y][m]) for i in ids]
                    mean, lo, hi = boot([b - a for a, b in zip(xs, ys)])
                    out += [f"{statistics.mean(xs):.2f}", f"{statistics.mean(ys):.2f}", f"{mean:+.2f} [{lo:+.2f}, {hi:+.2f}]"]
                print("| " + " | ".join(out) + " |")
            ids = sorted(scores)
            row("all", ids)
            for g in sorted(set(groups[i] for i in ids)):
                row(g, [i for i in ids if groups[i] == g])

if __name__ == "__main__":
    cmd, rest = sys.argv[1], sys.argv[2:]
    threads_only = "--threads-only" in rest
    rest = [a for a in rest if a != "--threads-only"]
    arms = [a for a in rest if len(a) <= 3]; runs = [a for a in rest if len(a) > 3]
    if cmd == "sets": sets(runs[0], *arms, threads_only=threads_only)
    else: score(runs, *arms)
