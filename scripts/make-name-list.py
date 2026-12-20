#!/usr/bin/env python3
"""Builds Sources/HunchText/NameListData.swift: first names and places autocorrect treats as names.

Usage: scripts/make-name-list.py <sources-dir> [--report]

<sources-dir> holds the downloaded sources (none are committed):
  names.zip            US Social Security baby names (public domain): ssa.gov/oact/babynames/limits.html
                       (or us_top.csv: "name,births" rows, births summed from 1940 on, most first;
                       ssa.gov refuses command-line downloads, so the summing can happen in a browser)
  17100147.csv         Statistics Canada first names at birth (Open Government Licence - Canada),
                       from www150.statcan.gc.ca/n1/en/tbl/csv/17100147-eng.zip
  uk_boys.xlsx, uk_girls.xlsx
                       ONS baby names, England and Wales (Open Government Licence v3.0)
  wd/<Country>.csv     Wikidata given names by citizenship (CC0), "label,c" rows; queried through
                       QLever (see `WIKIDATA_QUERY` below)
  cities15000.zip, admin1CodesASCII.txt, countryInfo.txt
                       GeoNames (CC BY 4.0): download.geonames.org/export/dump/

What goes in (about 15k entries, all lowercase ASCII or Latin letters):
  - First names, by how often they are given: the top of each source, merged.
  - Cities of 100,000 people or more, every country, and the first-level regions of countries of
    30 million people or more. A place of several words adds each word ("los angeles" → "angeles").
What stays out:
  - Words of 3 letters or fewer (kai, wei, ali): too close to typos. They count once seen or learned.
Two sets: words one slip from a common word ("clint" ← client, "paris" ← pairs; a dropped, added or
swapped letter, or a neighbouring key) are ambiguous: the model decides in context. The rest are protected.
  - Everyday words (will, grace, may, nice, chase, hazel): the common-word list (CommonWordsData.swift
    and the hand list in CommonWords.swift), and `EVERYDAY_NAME_WORDS` for modern words it lacks.
"""
import csv, io, re, sys, unicodedata, zipfile
import xml.etree.ElementTree as ET
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Sources/HunchText/NameListData.swift"

# Names taken from each source, by rank. The union is about 10k first names.
QUOTAS = {
    "us": 7000, "canada": 3000, "uk": 3000,
    "Japan": 900, "Korea": 700, "India": 500, "Nigeria": 400, "Philippines": 300,
    "China": 300, "Taiwan": 200, "HongKong": 60,
}
CITY_MIN_POPULATION = 100_000
REGION_COUNTRY_MIN_POPULATION = 30_000_000
MIN_LETTERS = 4
# A word one typing slip from a common word ("clint" ← client, "paris" ← pairs, "ting" ← thing) may be either:
# it goes in the ambiguous set, where the model decides in context, instead of being protected. A slip is
# one dropped, added or swapped letter, or a neighbouring key hit.
KEYBOARD_ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]

# Modern everyday words that are also names or places but missing from the common-word list (reviewed
# by hand from the list's words that are lowercase words in /usr/share/dict/web2; most of those matches
# are archaic senses, like "henry" the unit or "anna" the coin, and stay names).
EVERYDAY_NAME_WORDS = set("""
heather jack mason robin jasmine jean earl lily dean ruby hazel violet daisy genesis aurora trinity misty
sandy iris serenity rowan maverick wade raven walker laurel phoenix ebony drake sterling reed nick heath
rocky colt aspen atlas gale ember juniper flora rusty scarlet abbey chuck hank wren opal brook briar eddy
garland dick chastity emerald poppy dolly ford baker onyx stormy fern kitty kale karma belle grey basil
fisher halo creed fawn clover linden indigo sapphire ledger valentine jersey birdie amethyst china aura
tawny mahogany prudence smith charisma jubilee denim temperance mica majesty hardy serene carver newton
zephyr marigold pansy nana garnet flint lotus dynasty lavender cypress eternity gorge amity amen tequila
azure gala omega sylvan lark teal bliss vanity crimson axle easter empress rosy mace cameo sire cove
sable valor auburn nirvana ambrosia angelic canon levy sultan genie billy jimmy bobby brandy patty
carol marina cadence tiara gunner viola lacy magnolia felicity marlin talon garret myrtle azalea dirk
ester madden carmine garrison maxim gentry missy bonny emir rowdy windy beryl barb caprice woody ransom
butch nori sari roan rand veer beaux burl novella julienne avian shiv tyre jihad aerial kohl romaine
afar ailing akin alto amine arbor archway arroyo aster baton bender bluebell boulder borough buffalo
brusque canary cantonment cape centennial centurion chai cordillera cork corona corpus covey dire dotty
fang fora ganja gent governorate highland honcho lama largo lieu lineal mage mango mania manor mantilla
mare mascara mesa mesquite meta midland natal negro nones noun oriental outlying overland paddy para
pare petite pita pixie plateau playa posy primrose providence pueblo quarto rayon reap rouge rune ruse
saffron saga salaam samba sham shah shin slough sunrise sunder taiga tamale taro tome township unnamed
vesper vista wadi warder perm tope anchorage concord derby lira ludo manta masa ponce riverside sully
thong yuan equatorial harrow stoke mana dong
""".split())

WIKIDATA_QUERY = """SELECT ?label (COUNT(?p) AS ?c) WHERE { ?p wdt:P27 wd:<country> . ?p wdt:P735 ?g .
  ?g rdfs:label ?label . FILTER(LANG(?label)='en') } GROUP BY ?label HAVING(COUNT(?p) >= 3) ORDER BY DESC(?c)"""


def common_words():
    words = set()
    data = (ROOT / "Sources/HunchHistory/CommonWordsData.swift").read_text()
    hand = (ROOT / "Sources/HunchHistory/CommonWords.swift").read_text()
    for text in (data, hand):
        for block in re.findall(r'"""(.*?)"""', text, re.S):
            words.update(w.lower() for w in re.findall(r"[A-Za-z']+", block))
    return words


def neighbours():
    """Keys next to each letter on a US keyboard, along the row and to the rows above and below."""
    nb = {c: set() for row in KEYBOARD_ROWS for c in row}
    for row in KEYBOARD_ROWS:
        for i, c in enumerate(row):
            nb[c].update(row[j] for j in (i - 1, i + 1) if 0 <= j < len(row))
    for upper, lower in zip(KEYBOARD_ROWS, KEYBOARD_ROWS[1:]):
        for i, c in enumerate(upper):
            for j in (i - 1, i, i + 1):
                if 0 <= j < len(lower):
                    nb[c].add(lower[j])
                    nb[lower[j]].add(c)
    return nb


def one_slip_words(words):
    """Every string one slip from a word in `words`: a dropped, added or swapped letter, or a neighbouring
    key ("clint" ← client, "taek" ← take, "thea" ← the, "paris" ← pairs)."""
    out = set()
    letters = "abcdefghijklmnopqrstuvwxyz"
    nb = neighbours()
    for e in words:
        for i in range(len(e) + 1):
            if i < len(e):
                out.add(e[:i] + e[i + 1:])
                for l in nb.get(e[i], ()):
                    out.add(e[:i] + l + e[i + 1:])
            if i + 1 < len(e):
                out.add(e[:i] + e[i + 1] + e[i] + e[i + 2:])
            for l in letters:
                out.add(e[:i] + l + e[i:])
    return out - words


def fold(name):
    """ASCII form of a Latin name ("José" → "jose", "Ryō" → "ryo"); None for other scripts."""
    s = unicodedata.normalize("NFKD", name)
    s = "".join(c for c in s if not unicodedata.combining(c))
    return s.lower() if re.fullmatch(r"[A-Za-z'\-]+", s) else None


def words_of(name):
    """The words a name adds, from itself and its ASCII form: each word of a name of several words,
    and for a hyphenated word its parts and the joined form ("Ji-hoon" → "jihoon", "ji", "hoon")."""
    out = set()
    for form in {name.strip().lower(), fold(name.strip()) or ""}:
        if not form or not re.fullmatch(r"[^\W\d_]+(?:[-' ][^\W\d_]+)*", form):
            continue
        for token in form.split(" "):
            out.add(token.replace("-", ""))  # "ji-hoon" → "jihoon"
            if "-" in token:
                out.update(token.split("-"))
    return out


def ranked(counter):
    return [n for n, _ in sorted(counter.items(), key=lambda kv: (-kv[1], kv[0]))]


def us_names(src):
    c = Counter()
    if not (src / "names.zip").exists() and (src / "us_top.csv").exists():
        for row in csv.reader(open(src / "us_top.csv", encoding="utf-8")):
            c[row[0]] += int(row[1])
        return ranked(c)
    z = zipfile.ZipFile(src / "names.zip")
    for n in z.namelist():
        m = re.fullmatch(r"yob(\d{4})\.txt", n)
        if not m or int(m.group(1)) < 1940:
            continue
        for row in csv.reader(io.TextIOWrapper(z.open(n), "utf-8")):
            c[row[0]] += int(row[2])
    return ranked(c)


def canada_names(src):
    c = Counter()
    with open(src / "17100147.csv", encoding="utf-8-sig") as f:
        for row in csv.DictReader(f):
            if row["GEO"] != "Canada" or row["Indicator"] != "Frequency" or not row["VALUE"]:
                continue
            c[row["First name at birth"].title()] += int(float(row["VALUE"]))
    return ranked(c)


def xlsx_rows(path):
    ns = {"m": "http://schemas.openxmlformats.org/spreadsheetml/2006/main"}
    z = zipfile.ZipFile(path)
    strings = []
    if "xl/sharedStrings.xml" in z.namelist():
        strings = ["".join(t.text or "" for t in si.iter("{%s}t" % ns["m"]))
                   for si in ET.fromstring(z.read("xl/sharedStrings.xml"))]
    for n in z.namelist():
        if not re.fullmatch(r"xl/worksheets/sheet\d+\.xml", n):
            continue
        for r in ET.fromstring(z.read(n)).find("m:sheetData", ns):
            vals = []
            for c in r:
                v = c.find("m:v", ns)
                vals.append(strings[int(v.text)] if c.get("t") == "s" and v is not None
                            else (v.text if v is not None else ""))
            yield n, vals


def uk_names(src):
    c = Counter()
    for f in ("uk_boys.xlsx", "uk_girls.xlsx"):
        cols = {}
        for sheet, vals in xlsx_rows(src / f):
            if "Name" in vals and "Count" in vals:
                cols[sheet] = (vals.index("Name"), vals.index("Count"))
                continue
            if sheet in cols:
                i, j = cols[sheet]
                if len(vals) > max(i, j) and re.fullmatch(r"\d+", vals[j] or ""):
                    c[vals[i].strip().title()] = max(c[vals[i].strip().title()], int(vals[j]))
    return ranked(c)


def wikidata_names(src, country):
    p = src / "wd" / f"{country}.csv"
    c = Counter()
    for row in csv.DictReader(open(p, encoding="utf-8")):
        label = row["label"]
        if re.search(r"\.|\d", label):  # initials ("K.") and numbered labels
            continue
        c[label] += int(row["c"])
    return ranked(c)


def places(src):
    out = defaultdict(set)  # word -> kinds
    big = set()
    for line in open(src / "countryInfo.txt", encoding="utf-8"):
        if line.startswith("#"):
            continue
        f = line.rstrip("\n").split("\t")
        for w in words_of(f[4]):
            out[w].add("country")
        if f[7] and int(f[7]) >= REGION_COUNTRY_MIN_POPULATION:
            big.add(f[0])
    for line in open(src / "admin1CodesASCII.txt", encoding="utf-8"):
        code, name, ascii_name, _ = line.rstrip("\n").split("\t")
        if code.split(".")[0] in big:
            for n in {name, ascii_name}:
                for w in words_of(n):
                    out[w].add("region")
    z = zipfile.ZipFile(src / "cities15000.zip")
    for line in io.TextIOWrapper(z.open("cities15000.txt"), "utf-8"):
        f = line.split("\t")
        if int(f[14] or 0) >= CITY_MIN_POPULATION:
            for n in {f[1], f[2]}:
                for w in words_of(n):
                    out[w].add("city")
    return out


def main():
    src = Path(sys.argv[1])
    report = "--report" in sys.argv
    common = common_words()

    def everyday(w):
        """An ordinary word, so never treated as a name: on the common-word list, or a modern word that
        list lacks (`EVERYDAY_NAME_WORDS`: "hazel eyes" must not become "Hazel eyes")."""
        bare = w.replace("'", "")
        return w in common or bare in common or w in EVERYDAY_NAME_WORDS

    def keep(w):
        letters = re.sub(r"[^\w]", "", w)
        return len(letters) >= MIN_LETTERS and not everyday(w)

    common_slips = one_slip_words(common)

    sources = {"us": us_names, "canada": canada_names, "uk": uk_names}
    names, dropped, per_source = set(), Counter(), {}
    for key, quota in QUOTAS.items():
        fn = sources.get(key)
        try:
            ranked_names = fn(src) if fn else wikidata_names(src, key)
        except FileNotFoundError as e:
            print(f"skipped {key}: {e.filename} missing", file=sys.stderr)
            continue
        added = 0
        for n in ranked_names[:quota]:
            for w in words_of(n):
                if keep(w):
                    if w not in names:
                        added += 1
                    names.add(w)
                else:
                    dropped[w] += 1
        per_source[key] = added
    place_words = {w for w, _ in places(src).items() if keep(w)}

    all_words = names | place_words
    ambiguous = sorted(w for w in all_words if w in common_slips)
    protected = sorted(w for w in all_words if w not in common_slips)
    if report:
        print("new words per source:", per_source, file=sys.stderr)
        print(f"first names {len(names)}, place words {len(place_words)}, "
              f"overlap {len(names & place_words)}, total {len(all_words)}: "
              f"protected {len(protected)}, ambiguous {len(ambiguous)}", file=sys.stderr)
        print("most-seen words dropped:", [w for w, _ in dropped.most_common(60)], file=sys.stderr)

    def wrapped(words):
        lines, line = [], ""
        for w in words:
            if len(line) + len(w) + 1 > 100:
                lines.append(line)
                line = ""
            line += (" " if line else "") + w
        lines.append(line)
        return "\n".join(lines)

    OUT.write_text(f"""// Generated by scripts/make-name-list.py; do not edit by hand.
// First names: US Social Security baby names (public domain), Statistics Canada (Open Government
// Licence - Canada), ONS England and Wales (Open Government Licence v3.0), Wikidata (CC0).
// Places: GeoNames (CC BY 4.0, geonames.org).

extension NameList {{
    /// Never changed into another word.
    static let builtInText = \"\"\"
{wrapped(protected)}
\"\"\"

    /// One slip from a common word ("clint" ← client): the model decides in context.
    static let ambiguousText = \"\"\"
{wrapped(ambiguous)}
\"\"\"
}}
""")
    print(f"wrote {OUT.relative_to(ROOT)}: {len(protected)} protected, {len(ambiguous)} ambiguous",
          file=sys.stderr)


if __name__ == "__main__":
    main()
