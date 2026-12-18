#!/usr/bin/env python3
"""Storägare i amerikanska aktier: anmälningar till SEC när någon äger mer än 5 % (Schedule 13D och 13G).

Motsvarigheten till flaggningar. Den som passerar 5 % av ett aktieslag lämnar Schedule 13D (aktiv ägare,
som vill påverka) eller 13G (passiv ägare, till exempel indexförvaltare), och en ändring (/A) när innehavet
ändras eller hamnar under 5 %. Sedan december 2024 lämnas de som XML, så andel och antal läses direkt.

Vilka anmälningar som kommit läses ur SEC:s dagliga index, bara för bolagen i site/data/bolag/US*.json. Indexet
listar varje anmälan både under bolaget och under ägaren, så emittentens CIK i anmälan kontrolleras. Aktieslaget
kopplas till ISIN via CUSIP (tecken 3-11 i ISIN).

Läget (lästa dagar och anmälningar) sparas i data/us-owners-state.json (committad), 400 dagar bakåt, eftersom
passiva ägare bara behöver anmäla en gång om året. Ut: site/data/us-owners.json, som alltid byggs ur läget,
även om SEC inte svarar.

SEC kräver User-Agent med kontaktadress och högst 10 anrop per sekund; här görs högst två.

    py scripts/build-us-owners.py               # vanlig körning (högst 800 anmälningar)
    py scripts/build-us-owners.py --max 20000   # första bakåtläsningen
"""
import argparse
import datetime as dt
import glob
import gzip
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
STATE = os.path.join(ROOT, "data", "us-owners-state.json")
OUT = os.path.join(ROOT, "site", "data", "us-owners.json")
BOLAG = os.path.join(ROOT, "site", "data", "bolag")
UA = "Fondinsyn axelsfondfloden@gmail.com"
PAUSE = 0.5
DAYS = 400
RECENT = 120  # dagar i listan över de senaste anmälningarna
TODAY = dt.date.today()
FORMS = ("SCHEDULE 13D", "SCHEDULE 13D/A", "SCHEDULE 13G", "SCHEDULE 13G/A")


def fetch(url, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept-Encoding": "gzip"})
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
                if r.headers.get("Content-Encoding") == "gzip":
                    raw = gzip.decompress(raw)
                return raw.decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            if e.code in (403, 404):
                raise
            time.sleep(2 + 3 * i)
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(2 + 3 * i)
        finally:
            time.sleep(PAUSE)
    raise RuntimeError("misslyckades: " + url)


def companies():
    """CIK -> bolagets ISIN (ett per aktieslag)."""
    by_cik = {}
    for p in glob.glob(os.path.join(BOLAG, "US*.json")):
        try:
            d = json.load(open(p, encoding="utf-8"))
        except Exception:
            continue
        if d.get("cik"):
            by_cik.setdefault(str(int(d["cik"])), []).append(os.path.basename(p)[:-5])
    return by_cik


def parse_index(text, ciks):
    out = {}
    for line in text.splitlines():
        form = next((f for f in FORMS if line.startswith(f + " ")), None)
        if not form:
            continue
        m = re.search(r"\s(\d+)\s+(\d{8})\s+(edgar/data/\S+\.txt)\s*$", line)
        if m and m.group(1) in ciks:
            acc = m.group(3).rsplit("/", 1)[1][:-4]
            out[acc] = {"cik": m.group(1), "path": m.group(3), "form": form,
                        "filed": "%s-%s-%s" % (m.group(2)[:4], m.group(2)[4:6], m.group(2)[6:])}
    return out


def strip_ns(root):
    for el in root.iter():
        if "}" in el.tag:
            el.tag = el.tag.split("}", 1)[1]
    return root


def num(s):
    try:
        return float(str(s).replace(",", "").strip())
    except (TypeError, ValueError):
        return None


def parse_filing(text, cik):
    """Ägaren, andelen och antalet ur anmälan, eller None om den gäller ett annat bolag eller saknar XML."""
    m = re.search(r"<XML>\s*(.*?)\s*</XML>", text, re.S)
    if not m:
        return None
    root = strip_ns(ET.fromstring(m.group(1).strip().encode("utf-8")))
    issuer = root.find(".//issuerInfo/issuerCik")
    if issuer is None or not issuer.text or str(int(issuer.text)) != cik:
        return None
    cusips = [c.text.strip().upper() for c in root.findall(".//issuerCusips/issuerCusipNumber") if c.text]
    event = None
    for tag in ("eventDateRequiresFilingThisStatement", "dateOfEvent"):
        e = root.find(".//" + tag)
        if e is not None and e.text:
            event = e.text.strip()
            break
    if event and re.match(r"\d\d/\d\d/\d{4}$", event):
        event = "%s-%s-%s" % (event[6:], event[:2], event[3:5])
    persons = []
    for p in root.iter():
        if not p.tag.startswith("coverPageHeaderReportingPersonDetails") and p.tag != "reportingPersonInfo":
            continue
        name = p.find("reportingPersonName")
        pct = p.find("classPercent")
        if pct is None:
            pct = p.find("percentOfClass")
        shares = p.find("reportingPersonBeneficiallyOwnedAggregateNumberOfShares")
        if shares is None:
            shares = p.find("aggregateAmountOwned")
        if name is not None and name.text:
            persons.append((name.text.strip(), num(pct.text if pct is not None else None), num(shares.text if shares is not None else None)))
    if not persons:
        return None
    pcts = [p[1] for p in persons if p[1] is not None]
    sh = [p[2] for p in persons if p[2] is not None]
    filer = root.find(".//filerInfo/filer/filerCredentials/cik")
    return {"who": persons[0][0], "n": len(persons), "pct": max(pcts) if pcts else None, "shares": max(sh) if sh else None,
            "cusips": cusips, "event": event, "filer": str(int(filer.text)) if filer is not None and filer.text else None}


SUFFIX = {"LP", "LLC", "LLP", "PLC", "AG", "SA", "NV", "AB", "ASA", "SE", "N.A.", "L.P.", "L.L.C.", "II", "III", "IV", "USA", "US", "UK",
          "ETF", "REIT", "FMR", "T.", "JPMORGAN", "UBS", "BNP", "AXA", "TIAA", "CREF", "NFJ", "GQG", "AQR", "PGIM", "ARK", "KKR", "TPG"}


def pretty(name):
    """'VIKING GLOBAL INVESTORS LP' -> 'Viking Global Investors LP'. Namn med små bokstäver lämnas som de är."""
    name = re.sub(r"\s+", " ", name).strip().rstrip(",")
    if name != name.upper():
        return name
    out = []
    for w in name.split(" "):
        bare = w.strip(",.()")
        if w in SUFFIX or bare in SUFFIX or (len(bare) <= 3 and not bare.isalpha()):
            out.append(w)
        elif bare in ("INC", "CORP", "CO", "LTD"):
            out.append(w.capitalize())
        else:
            out.append("-".join(part.capitalize() for part in w.split("-")))
    return " ".join(out).replace(" Of ", " of ").replace(" And ", " and ").replace(" The ", " the ")


def isin_for(cusips, isins):
    for c in cusips:
        hit = [i for i in isins if i[2:11] == c[:9]]
        if hit:
            return hit[0]
    return isins[0] if len(isins) == 1 else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--max", type=int, default=800, help="högst så många anmälningar per körning")
    args = ap.parse_args()
    ciks = companies()
    if not ciks:
        print("Inga amerikanska bolag i site/data/bolag")
        return 1
    state = {"days": [], "pending": {}, "rows": {}}
    if os.path.exists(STATE):
        try:
            state.update(json.load(open(STATE, encoding="utf-8")))
        except Exception as e:
            print("us-owners-state.json kunde inte läsas, börjar om:", e)
    first = TODAY - dt.timedelta(days=DAYS)
    done = set(d for d in state["days"] if d >= first.isoformat())
    pending, rows = state["pending"], state["rows"]
    errors = 0

    # 1. Dagliga index: vilka 13D och 13G har kommit för våra bolag
    day = first
    new_days = 0
    while day <= TODAY:
        iso = day.isoformat()
        if day.weekday() < 5 and iso not in done:
            try:
                for acc, v in parse_index(fetch("https://www.sec.gov/Archives/edgar/daily-index/%d/QTR%d/form.%s.idx" % (
                        day.year, (day.month - 1) // 3 + 1, day.strftime("%Y%m%d"))), ciks).items():
                    if acc not in rows:
                        pending[acc] = v
                done.add(iso)
                new_days += 1
            except urllib.error.HTTPError as e:
                # Helgdagar har inget index; dagens kommer på kvällen
                if e.code in (403, 404) and day < TODAY - dt.timedelta(days=3):
                    done.add(iso)
            except Exception as e:
                errors += 1
                print("  index", iso, e)
                if errors > 10:
                    print("SEC svarar inte, avbryter hämtningen")
                    break
        day += dt.timedelta(days=1)
    print("index: %d nya dagar, %d anmälningar väntar" % (new_days, len(pending)))

    # 2. Anmälningarna, nyaste först
    todo = sorted(pending.items(), key=lambda kv: kv[1]["filed"], reverse=True)[: args.max] if errors <= 10 else []
    fails = 0
    for n, (acc, v) in enumerate(todo):
        try:
            res = parse_filing(fetch("https://www.sec.gov/Archives/" + v["path"]), v["cik"])
        except ET.ParseError as e:
            res = None
            print("  ", acc, "XML gick inte att läsa:", e)
        except Exception as e:
            fails += 1
            print("  ", acc, e)
            if fails > 25:
                print("För många fel, avbryter")
                break
            continue
        # Anmälningar utan XML eller för ett annat bolag sparas som överhoppade, så att de inte hämtas igen
        rows[acc] = dict(res, cik=v["cik"], filed=v["filed"], form=v["form"]) if res else {"filed": v["filed"], "skip": 1}
        pending.pop(acc, None)
        if n % 200 == 199:
            print("  %d av %d lästa" % (n + 1, len(todo)))

    # 3. Rensa gammalt och spara läget
    cut = first.isoformat()
    for acc in [a for a, r in rows.items() if r["filed"] < cut]:
        del rows[acc]
    for acc in [a for a, v in pending.items() if v["filed"] < cut]:
        del pending[acc]
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE, "w", encoding="utf-8", newline="\n") as f:
        json.dump({"days": sorted(done), "pending": pending, "rows": rows}, f, ensure_ascii=False, separators=(",", ":"))

    # 4. Ut: varje ägares senaste anmälan per bolag, och de senaste anmälningarna med förändringen
    by_pair = {}
    for acc, r in rows.items():
        if r.get("skip") or r.get("pct") is None:
            continue
        isin = isin_for(r.get("cusips") or [], ciks.get(r["cik"], []))
        if not isin:
            continue
        key = (isin, r.get("filer") or r["who"].upper())
        by_pair.setdefault(key, []).append((r["filed"], r.get("event") or "", acc, r))
    holders, recent = {}, []
    since = (TODAY - dt.timedelta(days=RECENT)).isoformat()
    for (isin, _), lst in by_pair.items():
        lst.sort(key=lambda x: (x[0], x[1], x[2]))
        for k, (filed, event, acc, r) in enumerate(lst):
            prev = lst[k - 1][3]["pct"] if k else None
            if filed >= since:
                recent.append([filed, event, isin, pretty(r["who"]), r["form"].replace("SCHEDULE ", ""), r["pct"], prev,
                               round(r["shares"]) if r.get("shares") else None, acc])
        filed, event, acc, r = lst[-1]
        if r["pct"] >= 5:
            prev = lst[-2][3]["pct"] if len(lst) > 1 else None
            holders.setdefault(isin, []).append([pretty(r["who"]), r["pct"], round(r["shares"]) if r.get("shares") else None, filed,
                                                 r["form"].replace("SCHEDULE ", ""), acc, prev])
    for v in holders.values():
        v.sort(key=lambda h: -h[1])
    recent.sort(key=lambda r: (r[0], r[5] or 0), reverse=True)
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "from": cut, "recentDays": RECENT, "complete": not pending,
           "holders": holders, "recentCols": ["anmald", "handelse", "isin", "agare", "blankett", "andel", "forra", "antal", "acc"], "recent": recent}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print("us-owners.json: %d bolag med ägare över 5 %%, %d anmälningar senaste %d dagarna, %d kvar att läsa" % (len(holders), len(recent), RECENT, len(pending)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
