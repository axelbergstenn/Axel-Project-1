#!/usr/bin/env python3
"""Indexändringar: aktier som tas in i och lyfts ur OMXS30 och OMX Stockholm Benchmark, och vad indexfonderna gör.

    py scripts/build-index-changes.py [--url URL]

Nasdaq ser över båda indexen två gånger om året. Beskedet kommer i slutet av maj och november och gäller från första
handelsdagen i juni och december. Pressmeddelandena läses ur Mondo Visione, som återger Nasdaqs pressmeddelanden ordagrant
med en förutsägbar adress (datum i adressen). Nasdaqs egen webbplats stänger ute automatiska hämtningar. Inom fönstren
provas varje dags adress en gång (Crawl-delay 10 enligt robots.txt). --url läser ett pressmeddelande direkt.

Översynerna sparas i data/index-reviews.json (committad). Aktierna kopplas till ISIN via Nasdaqs kortnamn i shares.json
och annars via namnet i FI:s kvartal. Det som inte går att koppla visas med namn men utan siffror.

Indexfonderna: fonder vars jämförelseindex är indexet (eller en variant av det) och vars aktiva risk är högst 0,8
(eller saknas, för fonder med index i namnet). Köpen och försäljningarna räknas ur FI:s kvartal som innehåller dagen
då ändringen gäller: förändringen i antal aktier gånger kursen vid kvartalets slut. Är kvartalet inte publicerat än
visas vad indexfonderna äger enligt det senaste kvartalet.

Ut: site/data/index-changes.json (gitignorerad).
"""
import argparse
import datetime as dt
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "site", "data")
REG = os.path.join(ROOT, "data", "index-reviews.json")
OUT = os.path.join(DATA, "index-changes.json")
UA = "Mozilla/5.0 (compatible; Fondinsyn/1.0; +https://www.fondinsyn.se)"
MV = "https://mondovisione.com/news/"
INDEXES = {
    "OMXS30": {"name": "OMX Stockholm 30", "slug": "omx-stockholm-30-index", "re": r"OMX\s*Stockholm\s*30|OMXS30"},
    "OMXSB": {"name": "OMX Stockholm Benchmark", "slug": "omx-stockholm-benchmark-index", "re": r"OMX\s*Stockholm\s*Benchmark|OMXSB"},
}
INDEX_NAME_RE = re.compile(r"index|indx|\bomx|passiv|tracker|\betf\b|\baccess\b", re.I)
MAX_AR = 0.8


def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            b = r.read()
        try:
            return b.decode("utf-8")
        except UnicodeDecodeError:
            return b.decode("cp1252", "replace")
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise
    finally:
        time.sleep(10)


def text_of(page):
    t = html.unescape(re.sub(r"<[^>]+>", " ", re.sub(r"<script.*?</script>|<style.*?</style>", " ", page, flags=re.S)))
    return re.sub(r"\s+", " ", t).replace("�", "ö")


def parse_items(s):
    return [[n.strip(" .,"), t.strip()] for n, t in re.findall(r"([^,()]+?)\s*\(\s*([A-Z0-9][A-Z0-9 ]*?)\s*\)", s)]


def parse_release(page, url):
    """Ett pressmeddelande om halvårsöversynen: index, datum, tillagda och borttagna. None om sidan inte är ett sådant."""
    t = text_of(page)
    m = re.search(r"semi-annual review of the (OMX Stockholm (?:30|Benchmark))\S* Index.*?effective at market open on \w+, (\w+ \d{1,2}, \d{4})", t)
    if not m:
        return None
    key = "OMXS30" if m.group(1).endswith("30") else "OMXSB"
    eff = dt.datetime.strptime(m.group(2), "%B %d, %Y").date().isoformat()
    ann = re.search(r"Date (\d{2})/(\d{2})/(\d{4})", t)
    announced = "%s-%s-%s" % (ann.group(3), ann.group(2), ann.group(1)) if ann else None
    add = re.search(r"will be added to the [lIi]ndex:\s*(.*?)(?:\s+The OMX|\s+As a result|\s+In addition|\s+For a list)", t)
    rem = re.search(r"will be removed from the [lIi]ndex:\s*(.*?)(?:\s+The OMX|\s+In addition|\s+For a list)", t)
    none = re.search(r"no (?:component )?changes", t)
    if not (add or rem or none):
        return None
    return {"index": key, "announced": announced, "effective": eff, "src": url,
            "add": parse_items(add.group(1)) if add else [], "remove": parse_items(rem.group(1)) if rem else []}


def windows(today):
    """Datum då ett besked kan komma: 14 maj–3 juni och 14 november–3 december."""
    out = []
    for y in (today.year - 1, today.year):
        for m in (5, 11):
            d = dt.date(y, m, 14)
            while d <= min(today, dt.date(y, m + 1, 3)):
                out.append(d)
                d += dt.timedelta(days=1)
    return [d for d in out if today - d <= dt.timedelta(days=30)]


def discover(reg, today):
    have = {(r["index"], r["effective"][:7]) for r in reg["reviews"]}
    checked = set(reg.get("checked", []))
    found = 0
    for d in windows(today):
        eff_month = "%d-%02d" % (d.year, 6 if d.month in (5, 6) else 12)
        for key, ix in INDEXES.items():
            if (key, eff_month) in have:
                continue
            for the in ("", "the-"):
                slug = "nasdaq-announces-semi-annual-changes-to-%s%s-%d%d%d" % (the, ix["slug"], d.year, d.month, d.day)
                if slug in checked:
                    continue
                page = fetch(MV + slug)
                if page:
                    rel = parse_release(page, MV + slug)
                    if rel and rel["index"] == key:
                        reg["reviews"].append(rel)
                        have.add((key, rel["effective"][:7]))
                        found += 1
                        print("  Ny översyn: %s %s (+%d, -%d)" % (key, rel["effective"], len(rel["add"]), len(rel["remove"])))
                        break
                # Mondo Visione lägger ibland upp beskedet en dag senare under samma datum: prova dagen igen i tre dagar
                if d < today - dt.timedelta(days=2):
                    checked.add(slug)
    reg["checked"] = sorted(s for s in checked if s[-8:-4].isdigit())[-200:]
    return found


def norm(s):
    s = s.lower().replace("ser.", "").replace("(publ)", "")
    s = re.sub(r"\b(ab|plc|oyj|abp|aktiebolag|corporation|corp|inc|holding|hold|group)\b", " ", s)
    return re.sub(r"[^a-zåäö0-9]+", " ", s).strip()


def resolve(items, book, stocks):
    """[[namn, kortnamn]] -> [[namn, kortnamn, isin]]"""
    by_t = {}
    for isin, v in book.items():
        by_t.setdefault(v[1], isin)
    out = []
    for n, t in items:
        isin = by_t.get(t)
        if not isin:
            want = norm(n)
            cand = [s[0] for s in stocks if norm(s[1]).startswith(want) or (want and want.startswith(norm(s[1])) and len(norm(s[1])) >= 4)]
            # Aktieslaget ur kortnamnet ("PLZA B" -> serie B)
            cls = t.split()[-1] if " " in t else None
            if len(cand) > 1 and cls:
                c2 = [c for c in cand if re.search(r"\b%s\b" % cls, next(s[1] for s in stocks if s[0] == c))]
                cand = c2 or cand
            isin = cand[0] if len(set(cand)) == 1 else None
        out.append([n, t, isin])
    return out


def trackers(qdata, key):
    rx = re.compile(INDEXES[key]["re"], re.I)
    out = {}
    for f in qdata["fundInfo"]:
        bench, ar = f[3] or "", f[8]
        if rx.search(bench) and (ar is not None and ar <= MAX_AR or ar is None and INDEX_NAME_RE.search(f[1])):
            out[f[0]] = f
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", action="append", default=[])
    args = ap.parse_args()
    today = dt.date.today()
    reg = {"reviews": [], "checked": []}
    if os.path.exists(REG):
        reg = json.load(open(REG, encoding="utf-8"))
    for url in args.url:
        page = fetch(url)
        rel = parse_release(page or "", url)
        if not rel:
            print("Kunde inte läsa", url)
            return 1
        reg["reviews"] = [r for r in reg["reviews"] if not (r["index"] == rel["index"] and r["effective"] == rel["effective"])] + [rel]
        print("  %s %s: +%s, -%s" % (rel["index"], rel["effective"], [a[1] for a in rel["add"]], [a[1] for a in rel["remove"]]))
    if not args.url:
        try:
            discover(reg, today)
        except Exception as e:
            print("Kunde inte leta efter nya besked:", e)

    idx = json.load(open(os.path.join(DATA, "index.json"), encoding="utf-8"))["quarters"]
    book = json.load(open(os.path.join(DATA, "shares.json"), encoding="utf-8"))["book"]
    latest_q = idx[0]["id"]
    qcache = {}

    def qload(q):
        if q not in qcache:
            p = os.path.join(DATA, q + ".json")
            qcache[q] = json.load(open(p, encoding="utf-8")) if os.path.exists(p) else None
        return qcache[q]

    # Namn och ISIN ur alla kvartal som finns, senaste kvartalets namn först
    stocks, seen = [], set()
    for q in idx:
        for d in (qload(q["id"]), qload(q["id"] + "-world")):
            for st in (d["stocks"] if d else []):
                if st[0] not in seen:
                    seen.add(st[0])
                    stocks.append(st)
    names = {st[0]: st[1] for st in stocks}
    for r in reg["reviews"]:
        for side in ("add", "remove"):
            r[side] = resolve([x[:2] for x in r[side]], book, stocks)
    reg["reviews"].sort(key=lambda r: (r["effective"], r["index"]), reverse=True)
    with open(REG, "w", encoding="utf-8", newline="\n") as f:
        json.dump(reg, f, ensure_ascii=False, indent=1)

    out_reviews = []
    for r in reg["reviews"]:
        qi = next((q for q in idx if q["prev"] < r["effective"] <= q["curr"]), None)
        done = qi is not None and qload(qi["id"]) is not None
        q = qi["id"] if done else latest_q
        qd = qload(q)
        parts = [qd] + [x for x in [qload(q + "-world")] if x]
        tr = trackers(qd, r["index"])
        items = {}
        for side in ("add", "remove"):
            rows = []
            for n, t, isin in r[side]:
                row = {"n": names.get(isin) or n.replace("\ufffd", "?"), "t": t, "isin": isin}
                part = next((x for x in parts if any(st[0] == isin for st in x["stocks"])), None) if isin else None
                if part:
                    si = next(i for i, st in enumerate(part["stocks"]) if st[0] == isin)
                    px = part["stocks"][si][3]
                    tv = tb = allv = hold = 0.0
                    nf = 0
                    for f in part["funds"]:
                        for h in f[6]:
                            if h[0] != si:
                                continue
                            a, b = h[1] or 0, h[2] or 0
                            if px:
                                allv += (b - a) * px
                                hold += b * px
                            if f[0] in tr:
                                tv += b * px if px else 0
                                tb += (b - a) * px if px else 0
                                if (side == "add" and b > a) or (side == "remove" and b < a) or not done and b > 0:
                                    nf += 1
                    row.update({"own": round(tv), "chg": round(tb) if done else None, "funds": nf, "all": round(allv) if done else None, "hold": round(hold)})
                rows.append(row)
            items[side] = rows
        out_reviews.append({"index": r["index"], "name": INDEXES[r["index"]]["name"], "announced": r["announced"], "effective": r["effective"],
                            "src": r["src"], "done": done, "q": q, "add": items["add"], "remove": items["remove"],
                            "trackers": [[f[0], f[1], f[4]] for f in sorted(tr.values(), key=lambda f: -(f[4] or 0))]})
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "latestQ": latest_q, "reviews": out_reviews}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    unresolved = [x[0] for r in reg["reviews"] for s in ("add", "remove") for x in r[s] if not x[2]]
    print("Indexändringar: %d översyner%s" % (len(out_reviews), (", utan ISIN: " + ", ".join(unresolved)) if unresolved else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
