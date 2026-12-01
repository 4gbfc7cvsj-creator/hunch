"""Job 57: which signal hides false quick-reply bubbles. Usage: reply_confidence.py <dir> (labels.jsonl, moments-labeled.jsonl, run-labeled/)."""
import hashlib, json, random, sys

D = sys.argv[1]
labels = {json.loads(l)['id']: json.loads(l) for l in open(f'{D}/labels.jsonl')}
screens = {json.loads(l)['id']: json.loads(l)['screen'] for l in open(f'{D}/moments-labeled.jsonl')}
RUN = sys.argv[2] if len(sys.argv) > 2 else 'run-labeled'
runs = {json.loads(l)['moment']: json.loads(l) for l in open(f'{D}/{RUN}/replies-results.jsonl')}

def split(i): return 'dev' if hashlib.sha1(i.encode()).digest()[0] % 2 == 0 else 'test'

def newest_lines(screen):
    return [l.strip() for l in screen.split('\n') if any(c.isalpha() for c in l)]

rows = []
for i, lab in labels.items():
    r = runs.get(i)
    if r is None: continue
    sc = r.get('scores') or []
    lines = newest_lines(screens[i])
    last = lines[-1] if lines else ''
    them = [l for l in lines[-6:] if l.startswith('Them:')]
    rows.append(dict(id=i, split=split(i), yes=lab['reply'] == 'yes', kind=lab['kind'], bubble=r['bubble'],
                     first=sc[0]['confidence'] if sc else 0.0,
                     mean=sum(s['confidence'] for s in sc) / len(sc) if sc else 0.0,
                     none=r.get('noneChance') or 0.0,
                     me_last=last.startswith('Me:'),
                     them_q=any('?' in l or '？' in l for l in them[-2:]),
                     gate=r.get('gateYes'),
                     shown=len(r['replies'])))

def evaluate(rs, hide):
    fs = [r for r in rs if not r['yes'] and r['bubble']]
    ys = [r for r in rs if r['yes'] and r['bubble']]
    cut = sum(hide(r) for r in fs) / len(fs) if fs else 0
    loss = sum(hide(r) for r in ys) / len(ys) if ys else 0
    return cut, loss, len(fs), len(ys)

signals = {}
for t in [x / 100 for x in range(30, 96, 5)]:
    signals[f'first<{t:.2f}'] = (lambda t: lambda r: r['first'] < t)(t)
    signals[f'mean<{t:.2f}'] = (lambda t: lambda r: r['mean'] < t)(t)
for t in [0.01, 0.02, 0.05, 0.1, 0.2, 0.3, 0.5]:
    signals[f'none>={t}'] = (lambda t: lambda r: r['none'] >= t)(t)
for t in [0.01, 0.03, 0.05, 0.1, 0.2, 0.3, 0.5, 0.7]:
    signals[f'gate<{t}'] = (lambda t: lambda r: r['gate'] is not None and r['gate'] < t)(t)
signals['me-last'] = lambda r: r['me_last']
signals['no-them-question'] = lambda r: not r['them_q']

if __name__ == '__main__':
    for sp in ('dev', 'test', 'all'):
        rs = [r for r in rows if sp == 'all' or r['split'] == sp]
        print(f'\n## {sp}: {len(rs)} moments, bubbles on "no": {sum(1 for r in rs if not r["yes"] and r["bubble"])}, '
              f'on "yes": {sum(1 for r in rs if r["yes"] and r["bubble"])}, "yes" with no bubble: {sum(1 for r in rs if r["yes"] and not r["bubble"])}, '
              f'"no" with no bubble: {sum(1 for r in rs if not r["yes"] and not r["bubble"])}')
        print('| signal | false shows hidden | yes bubbles hidden |\n|---|---|---|')
        for name, f in signals.items():
            cut, loss, nf, ny = evaluate(rs, f)
            if cut > 0: print(f'| {name} | {cut:.0%} of {nf} | {loss:.0%} of {ny} |')
    json.dump(rows, open(f'{D}/signal-rows.json', 'w'), indent=0)
