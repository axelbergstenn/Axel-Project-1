#!/usr/bin/env python3
"""Blankning i Norge, Danmark och Finland, ur tillsynsmyndigheternas egna register.

    py scripts/build-nordic-shorts.py

- Norge: Finanstilsynets register (ssr.finanstilsynet.no/api/v2/instruments), alla offentliga positioner
  (över 0,5 %) med historik.
- Finland: Finanssivalvonta (api/shortselling/datatable/current och all), offentliga positioner över 0,5 %.
- Danmark: Finanstilsynets sammanräknade blankning per bolag (alla positioner över 0,1 %), en HTML-tabell.
  Danmark visar inte vem som blankar, och ingen historik, så historiken byggs upp här.

Ut: site/data/shorts-nordic.json (committad, eftersom den danska historiken bara finns här):
  {built, countries: {no|fi|dk: {built, src, scope, aggregate: [[namn, isin, andel, datum, förändring 30 dagar]],
   current: [[blankare, isin, andel, datum]]}}, hist: {isin: [[datum, andel]]}}
En källa som inte svarar behåller förra hämtningen. Hellre inget än fel: rader utan ISIN eller med orimlig andel tas bort.
"""
import datetime as dt
import html
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "site", "data", "shorts-nordic.json")
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
TODAY = dt.date.today()
ISIN = re.compile(r"^[A-Z]{2}[A-Z0-9]{9}\d$")
HIST_DAYS = 400


def fetch(url, data=None, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, data=data, headers={"User-Agent": UA, "Accept": "application/json, text/html"})
            if data is not None:
                req.add_header("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read().decode("utf-8")
        except Exception as e:
            if i == tries - 1:
                raise
            print("  försöker igen:", url, e)
            time.sleep(5 + 10 * i)


def day(s):
    return str(s)[:10]


KEEP = {"LLP", "LP", "LLC", "PLC", "AG", "SA", "AB", "AS", "ASA", "A/S", "UK", "US", "USA", "GMBH", "BV", "NV", "SE", "L.P.", "LTD", "LTD.",
        "AQR", "CFM", "D.E.", "II", "III", "IV", "ABP", "OYJ", "HF", "SPA", "SAS", "PTE.", "PTE"}
SMALL = {"OYJ": "Oyj", "LTD": "Ltd", "LTD.": "Ltd.", "PTE": "Pte", "PTE.": "Pte.", "GMBH": "GmbH", "SPA": "SpA", "SAS": "SAS"}


def holder(name):
    """Versaler blir vanlig stil: "MARSHALL WACE LLP" -> "Marshall Wace LLP", "(UK)" och "A/S" behålls."""
    n = " ".join(str(name or "").split())
    if not n or n != n.upper():
        # Blandad stil från källan behålls, utom "A/s" som rättas
        return re.sub(r"\bA/s\b", "A/S", n)

    def word(w):
        core = w.strip("(),")
        if core in SMALL:
            return w.replace(core, SMALL[core])
        if core in KEEP or len(core) <= 2 or re.match(r"^([A-Z]\.)+[A-Z]?$", core):
            return w
        i = next((k for k, ch in enumerate(w) if ch.isalpha()), 0)
        return w[:i] + w[i].upper() + w[i + 1:].lower()
    return " ".join(word(w) for w in n.split(" "))


def pct_ok(v):
    return isinstance(v, (int, float)) and 0 <= v < 60


def ch30(events, now_pct):
    """Förändringen i procentenheter mot läget för 30 dagar sedan, ur en lista [(datum, andel)] (nyast först eller inte)."""
    cut = (TODAY - dt.timedelta(days=30)).isoformat()
    before = [e for e in events if e[0] <= cut]
    if not before:
        return None
    return round(now_pct - max(before)[1], 2)


def norway():
    d = json.loads(fetch("https://ssr.finanstilsynet.no/api/v2/instruments"))
    agg, cur, hist = [], [], {}
    for ins in d:
        isin = ins.get("isin") or ""
        ev = sorted(((day(e["date"]), e) for e in ins.get("events") or []), key=lambda x: x[0], reverse=True)
        if not ISIN.match(isin) or not ev:
            continue
        last = ev[0][1]
        p = last.get("shortPercent")
        if not pct_ok(p):
            continue
        hist[isin] = [[x[0], x[1].get("shortPercent") or 0] for x in ev if pct_ok(x[1].get("shortPercent"))][:200]
        if p <= 0:
            continue
        agg.append([holder(ins.get("issuerName")), isin, round(p, 2), ev[0][0], ch30(hist[isin], p)])
        for a in last.get("activePositions") or []:
            if pct_ok(a.get("shortPercent")) and a["shortPercent"] > 0:
                cur.append([holder(a.get("positionHolder")), isin, round(a["shortPercent"], 2), day(a.get("date"))])
    if len(d) < 20:
        raise RuntimeError("bara %d bolag i det norska registret" % len(d))
    return {"src": "https://ssr.finanstilsynet.no/", "scope": "0.5", "aggregate": agg, "current": cur}, hist


def finland():
    cols = ["positionHolder", "issuerName", "isinCode", "netShortPositionInPercent", "positionDate"]

    def query(kind, start, length):
        body = {"draw": "1", "start": str(start), "length": str(length), "search[value]": "", "search[regex]": "false", "lang": "en"}
        for i, c in enumerate(cols):
            body["columns[%d][data]" % i] = c
        return json.loads(fetch("https://www.finanssivalvonta.fi/api/shortselling/datatable/" + kind, urllib.parse.urlencode(body).encode()))

    now = query("current", 0, 1000)
    if now.get("recordsTotal", 0) > len(now.get("data") or []):
        raise RuntimeError("fick %d av %d finska positioner" % (len(now["data"]), now["recordsTotal"]))
    # Historiken för det senaste året (nyast först), för förändringen på 30 dagar
    past, start = [], 0
    while start < 3000:
        page = query("all", start, 500)
        rows = page.get("data") or []
        past += rows
        if not rows or day(rows[-1]["positionDate"]) < (TODAY - dt.timedelta(days=HIST_DAYS)).isoformat():
            break
        start += 500
        time.sleep(1)
    cur = []
    for r in now["data"]:
        isin, p = r.get("isinCode") or "", r.get("netShortPositionInPercent")
        if ISIN.match(isin) and pct_ok(p) and p > 0:
            cur.append([holder(r.get("positionHolder")), isin, round(p, 2), day(r.get("positionDate"))])
    names = {r.get("isinCode"): r.get("issuerName") for r in now["data"] + past}
    # Summan av de offentliga positionerna per bolag, och samma summa för 30 dagar sedan ur historiken
    by = {}
    for c in cur:
        by.setdefault(c[1], []).append(c)
    cut = (TODAY - dt.timedelta(days=30)).isoformat()
    agg = []
    for isin, cs in by.items():
        total = round(sum(c[2] for c in cs), 2)
        latest = max(c[3] for c in cs)
        then = {}
        for r in past:
            if r.get("isinCode") == isin and day(r["positionDate"]) <= cut:
                h = r.get("positionHolder")
                if h not in then:
                    then[h] = r.get("netShortPositionInPercent") or 0
        # Positioner under 0,5 % är inte offentliga: räknas som noll, som i registret
        prev = round(sum(v for v in then.values() if v >= 0.5), 2) if past else None
        agg.append([holder(names.get(isin)), isin, total, latest, None if prev is None else round(total - prev, 2)])
    return {"src": "https://www.finanssivalvonta.fi/", "scope": "0.5", "aggregate": agg, "current": cur}


def denmark(old_hist):
    s = fetch("https://www.dfsa.dk/financial-themes/capital-market/company-announcements/aggregated-net-short-positions")
    agg = []
    for tr in re.findall(r"<tr>(.*?)</tr>", s, re.S):
        cells = [html.unescape(re.sub(r"<[^>]+>", "", c)).strip() for c in re.findall(r"<td[^>]*>(.*?)</td>", tr, re.S)]
        if len(cells) < 5 or not ISIN.match(cells[1]):
            continue
        try:
            p = float(cells[3].replace(".", "").replace(",", "."))
            d = dt.datetime.strptime(cells[4][:10], "%d-%m-%Y").date().isoformat()
        except ValueError:
            continue
        if pct_ok(p) and p > 0:
            agg.append([holder(cells[2]), cells[1], round(p, 2), d, None])
    if len(agg) < 10:
        raise RuntimeError("bara %d danska bolag i tabellen" % len(agg))
    # Egen historik: dagens läge sparas, bolag som försvunnit ur listan får 0
    hist = {k: list(v) for k, v in old_hist.items()}
    now = {a[1]: a[2] for a in agg}
    for isin in set(hist) | set(now):
        h = hist.setdefault(isin, [])
        v = now.get(isin, 0)
        if not h or h[0][0] != TODAY.isoformat():
            if not h or h[0][1] != v:
                h.insert(0, [TODAY.isoformat(), v])
        else:
            h[0][1] = v
    for a in agg:
        a[4] = ch30(hist.get(a[1], []), a[2])
    return {"src": "https://www.dfsa.dk/", "scope": "0.1", "aggregate": agg, "current": []}, hist


def main():
    old = {}
    if os.path.exists(OUT):
        try:
            old = json.load(open(OUT, encoding="utf-8"))
        except Exception as e:
            print("shorts-nordic.json kunde inte läsas:", e)
    countries = old.get("countries", {})
    hist = old.get("hist", {})
    stamp = dt.datetime.now().strftime("%Y-%m-%d %H:%M")
    fails = 0
    for cc, fn in (("no", norway), ("fi", finland), ("dk", denmark)):
        try:
            if cc == "dk":
                res, h = denmark(hist.get("dk", {}))
                hist["dk"] = h
            elif cc == "no":
                res, h = norway()
                hist["no"] = h
            else:
                res = finland()
            res["built"] = stamp
            res["aggregate"].sort(key=lambda a: -a[2])
            countries[cc] = res
            print("  %s: %d bolag, %d positioner" % (cc, len(res["aggregate"]), len(res["current"])))
        except Exception as e:
            fails += 1
            print("  %s misslyckades, behåller förra hämtningen: %s" % (cc, e))
        time.sleep(2)
    if not countries:
        print("Ingen data alls")
        return 1
    # Historiken rensas till ett drygt år
    cut = (TODAY - dt.timedelta(days=HIST_DAYS)).isoformat()
    for cc in hist:
        hist[cc] = {k: [e for e in v if e[0] >= cut][:200] for k, v in hist[cc].items()}
        hist[cc] = {k: v for k, v in hist[cc].items() if v}
    out = {"built": stamp, "countries": countries, "hist": hist}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print("Blankning i Norden: %s" % ", ".join("%s %d" % (k, len(v["aggregate"])) for k, v in countries.items()))
    return 1 if fails == 3 else 0


if __name__ == "__main__":
    sys.exit(main())
