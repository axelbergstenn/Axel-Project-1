#!/usr/bin/env python3
"""Oljefonden (Norges Bank Investment Management): fondens innehav i svenska aktier.

NBIM redovisar hela innehavet per halvår (30 juni och 31 december) på nbim.no, som JSON bakom sidan
"All investments". Fonden redovisar per bolag (alla aktieslag tillsammans) med ägarandel av kapitalet och rösterna
och marknadsvärdet i NOK och USD. Bolagen kopplas till ISIN via Nasdaqs kortnamn (site/data/shares.json:
"ATCO.A" hos NBIM är "ATCO A" hos Nasdaq), och bara när även namnet stämmer. Bolag som inte går att koppla
sparas utan ISIN och visas utan länk.

Värdet räknas om till kronor med Norges Banks kurs för samma dag. Filerna hämtas bara när NBIM har publicerat
något nytt (versionen i init.json). Skriver site/data/nbim.json (committad).

    py scripts/build-nbim.py
"""
import datetime as dt
import glob
import json
import os
import re
import sys
import time
import unicodedata
import urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DATA = os.path.join(ROOT, "site", "data")
OUT = os.path.join(DATA, "nbim.json")
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
PAGE = "https://www.nbim.no/en/investments/all-investments/"
API = "https://www.nbim.no/api/investments/v2/"
PERIODS = 6  # tre år med halvår
PARSER = 2  # höj för att läsa om allt (till exempel när kopplingen till ISIN ändras)

SECTORS = {"Industrials": "Industri", "Financials": "Finans", "Technology": "Teknik", "Health Care": "Hälsovård",
           "Consumer Discretionary": "Sällanköpsvaror", "Consumer Staples": "Dagligvaror", "Basic Materials": "Råvaror",
           "Real Estate": "Fastigheter", "Telecommunications": "Telekom", "Energy": "Energi", "Utilities": "Kraftförsörjning"}


def fetch(url, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/json, text/html"})
            with urllib.request.urlopen(req, timeout=90) as r:
                return r.read().decode("utf-8", "replace")
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(5 * (i + 1))


def norm(s):
    """Namn utan bolagsform, skiljetecken och prickar (NBIM skriver "Industrivarden", FI "Industrivärden")."""
    s = unicodedata.normalize("NFKD", (s or "").lower().replace("&", " och "))
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    s = re.sub(r"[^a-z0-9]+", " ", s)
    s = re.sub(r"\b(ab|publ|asa|abp|oyj|plc|ltd|inc|sa|se|nv|group|holding|holdings|aktiebolag|the|ser|class|series|[ab])\b", " ", s)
    return " ".join(s.split())


def first_word(s):
    w = norm(s).split()
    return w[0] if w else ""


def nok_rates(dates):
    """SEK per NOK de dagar innehaven avser (senaste noteringen före, om det var helgdag), ur Norges Banks
    valutakurser (NOK per 100 SEK). Ett anrop för alla datum."""
    first = (dt.date.fromisoformat(min(dates)) - dt.timedelta(days=10)).isoformat()
    text = fetch("https://data.norges-bank.no/api/data/EXR/B.SEK.NOK.SP?format=csv&locale=en&startPeriod=%s&endPeriod=%s" % (first, max(dates)))
    obs = []
    for line in text.splitlines()[1:]:
        c = line.split(";")
        try:
            obs.append((c[-2], float(c[-1])))
        except (IndexError, ValueError):
            continue
    obs.sort()
    out = {}
    for d in dates:
        lo = (dt.date.fromisoformat(d) - dt.timedelta(days=10)).isoformat()
        before = [v for day, v in obs if lo <= day <= d]
        if not before:
            raise RuntimeError("ingen NOK-kurs för " + d)
        out[d] = 100.0 / before[-1]
        if not 0.6 < out[d] < 1.5:
            raise RuntimeError("orimlig NOK-kurs %.4f för %s" % (out[d], d))
    return out


def stock_names():
    """ISIN -> (namn, bransch) ur FI:s senaste kvartal (svenska och globala aktier)."""
    idx = json.load(open(os.path.join(DATA, "index.json"), encoding="utf-8"))
    out = {}
    for q in idx["quarters"][:2]:
        for suffix in ("", "-world"):
            p = os.path.join(DATA, q["id"] + suffix + ".json")
            if os.path.exists(p):
                for s in json.load(open(p, encoding="utf-8"))["stocks"]:
                    out.setdefault(s[0], (s[1], s[2]))
    return out


def ticker_map():
    """Nasdaqs kortnamn -> ISIN, och kortnamnets stam ("ATCO") -> alla aktieslag."""
    book = json.load(open(os.path.join(DATA, "shares.json"), encoding="utf-8")).get("book", {})
    by_ticker, by_base = {}, {}
    for isin, v in book.items():
        if len(v) > 1 and v[1]:
            t = v[1].upper().strip()
            by_ticker[t] = isin
            by_base.setdefault(t.split(" ")[0], []).append(isin)
    return by_ticker, by_base


def classes_of(isin, base_isins):
    """Bolagets alla aktieslag: ur bolagsfilen om den finns, annars de kortnamn som har samma stam."""
    p = os.path.join(DATA, "bolag", isin + ".json")
    if os.path.exists(p):
        try:
            c = json.load(open(p, encoding="utf-8")).get("classes")
            if c:
                return sorted(set(c) | {isin})
        except Exception:
            pass
    return sorted(set(base_isins) | {isin})


def match(company, names, by_ticker, by_base, by_name):
    """ISIN och alla aktieslag för ett av NBIM:s bolag. Kortnamnet först, och då måste även namnet stämma;
    saknar NBIM kortnamn används namnet, men bara om det pekar ut ett enda bolag."""
    vid = (company.get("vid") or "").upper().replace(".", " ").strip()
    isin = by_ticker.get(vid) if vid else None
    if isin:
        fi_name = names.get(isin, ("", ""))[0]
        a, b = norm(company["n"]).split(), norm(fi_name).split()
        base = vid.split(" ")[0].lower()
        if fi_name and (first_word(company["n"]) in b or first_word(fi_name) in a or base in b):
            return isin, classes_of(isin, by_base.get(vid.split(" ")[0], []))
    hits = by_name.get(norm(company["n"]), [])
    if hits and len({classes_of(i, [])[0] for i in hits}) == 1:
        return hits[0], classes_of(hits[0], hits)
    return None, []


def main():
    old = {}
    if os.path.exists(OUT):
        try:
            old = json.load(open(OUT, encoding="utf-8"))
        except Exception as e:
            print("nbim.json kunde inte läsas:", e)

    page = fetch(PAGE)
    m = re.search(r'initJsonFileName\s*=\s*"init\.json\?v=([^"]+)"', page)
    version = m.group(1) if m else ""
    init = json.loads(fetch(API + "init.json" + ("?v=" + version if version else "")))["data"]
    details = sorted(init["details"], key=lambda d: d["date"], reverse=True)[:PERIODS]
    dates = [d["date"][:10] for d in details]
    if old.get("version") == version and old.get("parser") == PARSER and [p["date"] for p in old.get("periods", [])] == dates and old.get("companies"):
        old["checked"] = dt.datetime.now().strftime("%Y-%m-%d %H:%M")
        with open(OUT, "w", encoding="utf-8", newline="\n") as f:
            json.dump(old, f, ensure_ascii=False, separators=(",", ":"))
        print("Oljefonden: inget nytt sedan", old.get("built"), "(senaste", dates[0] + ")")
        return 0

    names = stock_names()
    by_ticker, by_base = ticker_map()
    by_name = {}
    for i, (n, _) in names.items():
        if i.startswith("SE"):
            by_name.setdefault(norm(n), []).append(i)
    rates = nok_rates(dates)
    companies = {}  # NBIM:s id -> bolag
    periods = []
    for k, d in enumerate(details):
        date = d["date"][:10]
        raw = json.loads(fetch(API + d["fileName"] + "?v=" + d.get("v", version)))["data"]
        rate = rates[date]
        se = [x for x in raw if x.get("at") == 0 and x.get("cc") == "SE" and x.get("a")]
        if len(se) < 50:
            raise RuntimeError("bara %d svenska bolag i %s" % (len(se), d["fileName"]))
        total = 0.0
        for x in se:
            c = companies.get(x["id"])
            if c is None:
                isin, isins = match(x, names, by_ticker, by_base, by_name)
                sector = names.get(isin, ("", ""))[1] if isin else ""
                c = companies[x["id"]] = {"n": x["n"], "t": (x.get("vid") or "").replace(".", " "), "s": sector or SECTORS.get(x.get("s"), ""),
                                          "isin": isin, "isins": isins, "p": [None] * len(details)}
            mkr = round(x["a"]["n"] * rate / 1e6, 1)
            total += mkr
            c["p"][k] = [x.get("o"), x.get("v"), mkr]
        periods.append({"date": date, "label": d["label"], "n": len(se), "mkr": round(total), "nok": round(rate, 4)})
        print("Oljefonden %s: %d svenska bolag, %.0f mdkr (NOK %.4f)" % (date, len(se), total / 1000, rate))
        time.sleep(1)

    rows = sorted(companies.values(), key=lambda c: -((c["p"][0] or [0, 0, 0])[2]))
    matched = sum(1 for c in rows if c["isin"])
    print("Kopplade till ISIN: %d av %d bolag" % (matched, len(rows)))
    if matched < 0.8 * len(rows):
        raise RuntimeError("för få bolag kopplade till ISIN (%d av %d)" % (matched, len(rows)))
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "checked": dt.datetime.now().strftime("%Y-%m-%d %H:%M"),
           "version": version, "parser": PARSER, "src": "Norges Bank Investment Management", "periods": periods, "companies": rows}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
