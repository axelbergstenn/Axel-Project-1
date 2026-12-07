#!/usr/bin/env python3
"""De stora amerikanska förvaltarnas innehav ur 13F-rapporterna till SEC (kvartalsvis, 45 dagar efter kvartalet).

Bara amerikanska aktier som svenska fonder äger (ISIN som börjar på US i site/data/<senaste kvartal>-world.json) tas med.
För amerikanska aktier är tecken 3–11 i ISIN-koden CUSIP-numret, som 13F-raderna anger.
Läget (två perioder per förvaltare) sparas i data/13f-state.json. Ut: site/data/13f.json.

SEC kräver User-Agent med kontaktadress och högst 10 anrop per sekund; här görs högst två.

    py scripts/build-13f.py
"""
import datetime as dt
import glob
import gzip
import json
import os
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

ROOT = os.path.join(os.path.dirname(__file__), "..")
STATE = os.path.join(ROOT, "data", "13f-state.json")
OUT = os.path.join(ROOT, "site", "data", "13f.json")
UA = "Fondinsyn axelsfondfloden@gmail.com"
PAUSE = 0.5
PERIODS = 2
# Förvaltare: id, namn på sajten, kort beskrivning, CIK-nummer hos SEC (Vanguard rapporterar i två bolag sedan 2026)
MANAGERS = [
    ("berkshire", "Berkshire Hathaway", "Warren Buffetts bolag", [1067983]),
    ("blackrock", "BlackRock", "Världens största kapitalförvaltare", [2012383]),
    ("vanguard", "Vanguard", "Indexfondernas pionjär", [2100119, 2100121]),
    ("statestreet", "State Street", "Indexfonder och ETF:er", [93751]),
    ("fidelity", "Fidelity", "Aktivt förvaltade fonder", [315066]),
    ("norges", "Norges Bank", "Norska oljefonden", [1374170]),
    ("jpmorgan", "JPMorgan", "Bank och kapitalförvaltare", [19617]),
    ("goldman", "Goldman Sachs", "Bank och kapitalförvaltare", [886982]),
    ("bridgewater", "Bridgewater", "Ray Dalios hedgefond", [1350694]),
    ("renaissance", "Renaissance Technologies", "Kvantitativ hedgefond", [1037389]),
    ("citadel", "Citadel", "Ken Griffins hedgefond", [1423053]),
    ("soros", "Soros Fund Management", "George Soros familjekontor", [1029160]),
    ("tiger", "Tiger Global", "Teknikinriktad hedgefond", [1167483]),
    ("appaloosa", "Appaloosa", "David Teppers hedgefond", [1656456]),
    ("ark", "ARK Invest", "Cathie Woods teknikfonder", [1697748]),
]


def fetch(url, binary=False, to_file=None):
    for i in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept-Encoding": "gzip"})
            with urllib.request.urlopen(req, timeout=120) as r:
                gz = r.headers.get("Content-Encoding") == "gzip"
                if to_file:
                    src = gzip.GzipFile(fileobj=r) if gz else r
                    with open(to_file, "wb") as f:
                        shutil.copyfileobj(src, f, 1 << 20)
                    return to_file
                raw = r.read()
                if gz:
                    raw = gzip.decompress(raw)
                return raw if binary else raw.decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            if e.code in (403, 404):
                raise
            time.sleep(3 + 5 * i)
        except Exception:
            if i == 2:
                raise
            time.sleep(3 + 5 * i)
        finally:
            time.sleep(PAUSE)


def targets():
    f = sorted(glob.glob(os.path.join(ROOT, "site", "data", "20[0-9][0-9]Q[1-4]-world.json")))[-1]
    d = json.load(open(f, encoding="utf-8"))
    return {s[0][2:11]: s[0] for s in d["stocks"] if s[0].startswith("US") and len(s[0]) == 12}


def filings(cik):
    d = json.loads(fetch("https://data.sec.gov/submissions/CIK%010d.json" % cik))
    r = d["filings"]["recent"]
    out = []
    for i, form in enumerate(r["form"]):
        if form == "13F-HR" and r["reportDate"][i]:
            out.append({"acc": r["accessionNumber"][i], "period": r["reportDate"][i], "filed": r["filingDate"][i], "cik": cik})
    # Den senast inlämnade för varje period
    best = {}
    for f in out:
        if f["period"] not in best or f["filed"] > best[f["period"]]["filed"]:
            best[f["period"]] = f
    return sorted(best.values(), key=lambda f: f["period"], reverse=True)


def info_table(f, cusips):
    base = "https://www.sec.gov/Archives/edgar/data/%d/%s/" % (f["cik"], f["acc"].replace("-", ""))
    items = json.loads(fetch(base + "index.json"))["directory"]["item"]
    xmls = [x for x in items if x["name"].lower().endswith(".xml") and x["name"].lower() != "primary_doc.xml"]
    if not xmls:
        raise ValueError("ingen informationstabell i " + f["acc"])
    name = max(xmls, key=lambda x: int(x.get("size") or 0))["name"]
    # Antalet rader enligt försättsbladet, för att upptäcka trasiga eller ofullständiga tabeller
    import re
    m = re.search(r"<tableEntryTotal>\s*(\d+)", fetch(base + "primary_doc.xml"))
    expect = int(m.group(1)) if m else None
    tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".xml")
    tmp.close()
    try:
        fetch(base + name, to_file=tmp.name)
        hold, total, rows = {}, 0, 0
        for _, el in ET.iterparse(tmp.name):
            if not el.tag.endswith("infoTable"):
                continue
            g = {c.tag.split("}")[1]: c for c in el}
            val = float(g["value"].text) if "value" in g else 0.0
            amt = g.get("shrsOrPrnAmt")
            sh = typ = None
            if amt is not None:
                for c in amt:
                    t = c.tag.split("}")[1]
                    if t == "sshPrnamt":
                        sh = float(c.text)
                    elif t == "sshPrnamtType":
                        typ = c.text
            put = g.get("putCall")
            rows += 1
            if put is None or not (put.text or "").strip():
                total += val
                cu = (g["cusip"].text or "").strip().upper() if "cusip" in g else ""
                if cu in cusips and typ == "SH" and sh:
                    h = hold.setdefault(cusips[cu], [0.0, 0.0])
                    h[0] += sh
                    h[1] += val
            el.clear()
        if expect and rows < 0.9 * expect:
            raise ValueError("tabellen har %d rader men försättsbladet anger %d" % (rows, expect))
        return {"period": f["period"], "filed": f["filed"], "acc": f["acc"], "total": round(total), "rows": rows,
                "h": {k: [round(v[0]), round(v[1])] for k, v in hold.items()}}
    finally:
        os.unlink(tmp.name)


def merge(parts):
    """Vanguard: två bolag för samma period läggs ihop."""
    out = {"period": parts[0]["period"], "filed": max(p["filed"] for p in parts), "acc": ",".join(p["acc"] for p in parts),
           "total": sum(p["total"] for p in parts), "rows": sum(p["rows"] for p in parts), "h": {}}
    for p in parts:
        for k, (sh, val) in p["h"].items():
            h = out["h"].setdefault(k, [0, 0])
            h[0] += sh
            h[1] += val
    return out


GIANTS = ("vanguard", "blackrock", "statestreet")
SPLITS = [2, 3, 4, 5, 6, 8, 10, 15, 20, 1.5, 1 / 2, 1 / 3, 1 / 4, 1 / 5, 1 / 10, 1 / 20, 2 / 3]


def own_split(cur, psh, pval):
    """Split ur förvaltarens egna siffror, när perioderna inte är desamma som indexjättarnas (Norges Bank):
    antalet aktier har ändrats med en vanlig kvot k och kursen per aktie ungefär med 1/k."""
    if not cur or not cur[0] or not psh or not pval:
        return 1
    r = cur[0] / psh
    k = min(SPLITS, key=lambda x: abs(r / x - 1))
    if abs(r / k - 1) < 0.1:
        pr = (cur[1] / cur[0]) / (pval / psh)
        if 0.5 < pr * k < 2:
            return k
    return 1


def corporate_events(mstate):
    """Splittar och bolagshändelser, ur indexjättarnas innehav (de säljer inte bort en aktie i index frivilligt).

    Split: alla tre har ändrat antalet aktier med samma vanliga kvot (2:1, 4:1, 1:10 ...). Antalet förra kvartalet räknas om.
    Bolagshändelse: minst två av dem har gått från noll till något eller från något till noll (nytt aktienummer,
    sammanslagning, avknoppning, ny notering). Då visas ingen förändring för aktien.
    """
    gs = [mstate.get(g) for g in GIANTS]
    if not all(g and len(g) > 1 for g in gs):
        return {}, set(), None
    pairs = {(g[0]["period"], g[1]["period"]) for g in gs}
    if len(pairs) != 1:
        return {}, set(), None
    pair = pairs.pop()
    split, events = {}, set()
    isins = set()
    for g in gs:
        isins |= set(g[0]["h"]) | set(g[1]["h"])
    for isin in isins:
        cur = [g[0]["h"].get(isin, [0, 0])[0] for g in gs]
        prev = [g[1]["h"].get(isin, [0, 0])[0] for g in gs]
        if sum(1 for c, p in zip(cur, prev) if (c > 0) != (p > 0)) >= 2:
            events.add(isin)
            continue
        ratios = [c / p for c, p in zip(cur, prev) if c and p]
        if len(ratios) == 3:
            ratios.sort()
            m = ratios[1]
            if ratios[2] / ratios[0] < 1.15 and (m > 1.4 or m < 0.7):
                best = min(SPLITS, key=lambda k: abs(m / k - 1))
                if abs(m / best - 1) < 0.1:
                    split[isin] = best
                else:
                    events.add(isin)  # stor förändring hos alla tre utan vanlig kvot: något hände med aktien
    return split, events, pair


def main():
    cusips = targets()
    print("amerikanska aktier i fonderna:", len(cusips))
    state = {}
    if os.path.exists(STATE):
        try:
            state = json.load(open(STATE, encoding="utf-8"))
        except Exception as e:
            print("13f-state.json kunde inte läsas:", e)
    mstate = state.get("managers", {})
    bad = set(state.get("bad", []))  # trasiga rapporter som inte ska läsas om
    for mid, name, _, ciks in MANAGERS:
        old = {p["period"]: p for p in mstate.get(mid, [])}
        try:
            per = {}
            for cik in ciks:
                for f in filings(cik)[:PERIODS + 2]:
                    per.setdefault(f["period"], []).append(f)
            periods = []
            for period in sorted(per, reverse=True):
                if len(periods) >= PERIODS:
                    break
                fs = per[period]
                if len(fs) != len(ciks):
                    continue  # Vanguard: båda bolagen måste ha rapporterat perioden
                accs = ",".join(f["acc"] for f in fs)
                if period in old and old[period]["acc"] == accs:
                    periods.append(old[period])
                    continue
                if any(f["acc"] in bad for f in fs):
                    continue
                try:
                    parts = [info_table(f, cusips) for f in fs]
                except ValueError as e:
                    print("  %s %s hoppas över: %s" % (name, period, e))
                    bad.update(f["acc"] for f in fs)
                    continue
                p = merge(parts) if len(parts) > 1 else parts[0]
                # Rimlighetskontroll: innehaven i våra aktier kan inte vara större än hela portföljen
                if sum(v[1] for v in p["h"].values()) > p["total"] * 1.001:
                    raise ValueError("innehaven större än portföljen")
                periods.append(p)
                print("  %s %s: %d rader, %d av våra aktier, %.0f mdr dollar" % (name, period, p["rows"], len(p["h"]), p["total"] / 1e9))
            if periods:
                mstate[mid] = periods
        except Exception as e:
            print("  %s misslyckades: %s" % (name, e))
    state = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "managers": mstate, "bad": sorted(bad)}
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE, "w", encoding="utf-8", newline="\n") as f:
        json.dump(state, f, ensure_ascii=False, separators=(",", ":"))

    split, events, pair = corporate_events(mstate)
    print("splittar:", len(split), "bolagshändelser:", len(events))

    # Filen för sajten: förvaltarna med största innehav och förändringar, och varje akties förvaltare
    out = {"built": state["built"], "managers": [], "byIsin": {}}
    for mid, name, desc, _ in MANAGERS:
        ps = mstate.get(mid)
        if not ps:
            continue
        cur, prev = ps[0], (ps[1] if len(ps) > 1 else None)
        same = prev is not None and (cur["period"], prev["period"]) == pair
        ch = cur["h"]
        ph = {}
        if prev:
            for isin, (psh, pval) in prev["h"].items():
                f = split.get(isin, 1) if same else own_split(ch.get(isin), psh, pval)
                ph[isin] = [psh * f, pval]
        idx = len(out["managers"])
        price = {k: v[1] / v[0] for k, v in ch.items() if v[0]}
        rows = []
        for isin in set(ch) | set(ph):
            sh, val = ch.get(isin, [0, 0])
            if prev is None or (same and isin in events):
                psh = None  # ingen jämförelse: första perioden, eller en bolagshändelse (nytt aktienummer, avknoppning)
            else:
                psh = round(ph.get(isin, [0, 0])[0])
            if not sh and not psh:
                continue
            if psh is None:
                d = 0
            elif not sh:
                d = -ph[isin][1]  # sålt allt: förra kvartalets värde
            else:
                d = (sh - psh) * price.get(isin, 0)  # förändringen i antal gånger kursen vid kvartalets slut
            rows.append([isin, sh, val, psh, round(d)])
            out["byIsin"].setdefault(isin, []).append([idx, sh, val, psh])
        held = [r for r in rows if r[1]]
        out["managers"].append({
            "id": mid, "name": name, "desc": desc, "period": cur["period"], "filed": cur["filed"], "prev": prev["period"] if prev else None,
            "total": cur["total"], "inFunds": sum(r[2] for r in held), "n": len(held),
            "top": [r[:4] for r in sorted(held, key=lambda r: -r[2])[:25]],
            "buys": sorted((r for r in rows if r[4] > 0), key=lambda r: -r[4])[:15],
            "sells": sorted((r for r in rows if r[4] < 0), key=lambda r: r[4])[:15],
        })
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print("13f.json: %d förvaltare, %d aktier" % (len(out["managers"]), len(out["byIsin"])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
