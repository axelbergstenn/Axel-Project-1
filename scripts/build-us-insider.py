#!/usr/bin/env python3
"""Insynshandel i amerikanska aktier: köp och sälj på marknaden (kod P och S) ur Form 4 hos SEC.

Vilka anmälningar som kommit läses ur SEC:s dagliga index (Archives/edgar/daily-index/<år>/QTR<n>/form.<datum>.idx),
och bara bolagen i site/data/bolag/US*.json (de amerikanska aktierna svenska fonder äger) hämtas.
Läget (lästa dagar, anmälningar som återstår och raderna) sparas i data/us-insider-state.json.
Ut: site/data/us-insider.json, de senaste 90 dagarna.

SEC kräver User-Agent med kontaktadress och högst 10 anrop per sekund; här görs högst två.

    py scripts/build-us-insider.py               # vanlig körning (högst 1500 anmälningar)
    py scripts/build-us-insider.py --max 20000   # första bakåtläsningen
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

ROOT = os.path.join(os.path.dirname(__file__), "..")
STATE = os.path.join(ROOT, "data", "us-insider-state.json")
OUT = os.path.join(ROOT, "site", "data", "us-insider.json")
BOLAG = os.path.join(ROOT, "site", "data", "bolag")
UA = "Fondinsyn axelsfondfloden@gmail.com"
PAUSE = 0.5
DAYS = 90
TODAY = dt.date.today()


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
    by_cik = {}
    for p in glob.glob(os.path.join(BOLAG, "US*.json")):
        try:
            d = json.load(open(p, encoding="utf-8"))
        except Exception:
            continue
        if d.get("cik"):
            by_cik.setdefault(str(int(d["cik"])), []).append(os.path.basename(p)[:-5])
    return by_cik


def day_index(day):
    q = (day.month - 1) // 3 + 1
    url = "https://www.sec.gov/Archives/edgar/daily-index/%d/QTR%d/form.%s.idx" % (day.year, q, day.strftime("%Y%m%d"))
    return fetch(url)


def parse_index(text, ciks):
    out = {}
    for line in text.splitlines():
        if not line.startswith("4 "):
            continue
        m = re.search(r"\s(\d+)\s+(\d{8})\s+(edgar/data/\S+\.txt)\s*$", line)
        if m and m.group(1) in ciks:
            acc = m.group(3).rsplit("/", 1)[1][:-4]
            out[acc] = {"cik": m.group(1), "path": m.group(3), "filed": "%s-%s-%s" % (m.group(2)[:4], m.group(2)[4:6], m.group(2)[6:])}
    return out


def tx(el, path):
    v = el.find(path)
    return v.text.strip() if v is not None and v.text else None


def fnum(s):
    try:
        return float(s)
    except (TypeError, ValueError):
        return None


ROLES = [(r"\bchief executive officer\b|\bceo\b", "VD"), (r"\bchief financial officer\b|\bcfo\b", "Finanschef"),
         (r"\bchief operating officer\b|\bcoo\b", "Operativ chef"), (r"\bchief technology officer\b|\bcto\b", "Teknikchef"),
         (r"\bgeneral counsel\b|\bchief legal officer\b", "Chefsjurist"), (r"\bchief accounting officer\b|\bcontroller\b", "Redovisningschef"),
         (r"\bexecutive chair", "Arbetande styrelseordförande"), (r"\bchair(man|woman|person)?\b", "Styrelseordförande"),
         (r"\bpresident\b", "Koncernchef"), (r"\bexecutive vice president\b|\bevp\b", "Vice vd"),
         (r"\bsenior vice president\b|\bsvp\b", "Ledningen"), (r"\bvice president\b|\bvp\b", "Ledningen")]


def role_text(rel):
    if rel.get("officer"):
        t = (rel.get("title") or "").lower()
        for pat, sv in ROLES:
            if re.search(pat, t):
                return sv
        return "Ledningen"
    if rel.get("director"):
        return "Styrelseledamot"
    if rel.get("ten"):
        return "Ägare över 10 %"
    return "Övrig insynsperson"


ENTITY = re.compile(r"\b(LLC|L\.?L\.?C|INC|LP|L\.P\.|LTD|TRUST|FUND|PARTNERS|HOLDINGS?|CORP|CAPITAL|MANAGEMENT|GROUP|FOUNDATION|PLC|S\.A\.|AG|N\.V\.)\b", re.I)


def cap(w):
    return "-".join(p[:1].upper() + p[1:].lower() for p in w.split("-"))


def tidy(who):
    """Bolagsformer som blivit fel skrivna: "L.l.c." blir "LLC", "L.p." blir "LP"."""
    w = re.sub(r"\bL\.?\s?L\.?\s?C\b\.?", "LLC", who, flags=re.I)
    w = re.sub(r"\bL\.\s?P\.?(?=\s|$)", "LP", w, flags=re.I)
    return re.sub(r",\s*(LLC|LP|Inc)\b", r" \1", w)


def person(name, signature=None):
    n = re.sub(r"\s+", " ", (name or "").strip())
    if not n:
        return ""
    upper = n == n.upper()
    if ENTITY.search(n):
        keep = {"LLC", "LP", "L.P.", "AG", "N.V.", "S.A.", "PLC", "II", "III"}
        return " ".join(w if w in keep or (len(w) <= 3 and w.isupper() and w not in ("THE", "AND", "INC", "CO")) else (cap(w) if upper else w) for w in n.split())
    # Underskriften har ofta rätt ordning ("/s/ Naseem Sagati Aghili" för "Sagati Aghili Naseem")
    sig = re.sub(r"^/s/\s*", "", (signature or "").strip())
    toks = lambda t: sorted(x.strip(".,").lower() for x in t.split())
    if signature and signature.strip().startswith("/s/") and toks(sig) == toks(n):
        parts = sig.split()
    else:
        parts = n.replace(",", " ").split()
        suffix = []
        while len(parts) > 2 and parts[-1].strip(".").upper() in ("JR", "SR", "II", "III", "IV"):
            suffix.insert(0, parts.pop())
        if len(parts) >= 2:
            parts = parts[1:] + parts[:1]  # SEC skriver efternamnet först
        parts += suffix
    out = []
    for p in parts:
        b = p.strip(".").upper()
        if b in ("II", "III", "IV"):
            out.append(b)
        elif b in ("JR", "SR"):
            out.append(cap(b) + ".")
        elif len(p) == 1 and p.isalpha():
            out.append(p.upper())
        else:
            out.append(cap(p) if upper or p == p.lower() else p)
    return " ".join(out)


def parse_filing(text, cik=None):
    m = re.search(r"<XML>\s*(.*?)\s*</XML>", text, re.S)
    if not m:
        return None
    root = ET.fromstring(m.group(1).strip())
    if (tx(root, "documentType") or "") not in ("4", "4/A"):
        return None
    issuer = (tx(root, "issuer/issuerCik") or "").lstrip("0")
    if cik and issuer != cik:
        return None  # vårt bolag är ägaren i anmälan, inte emittenten
    sigs = [tx(x, "signatureName") for x in root.findall("ownerSignature")]
    owners, rels = [], []
    for k, o in enumerate(root.findall("reportingOwner")):
        owners.append(person(tx(o, "reportingOwnerId/rptOwnerName"), sigs[k] if k < len(sigs) else None))
        r = o.find("reportingOwnerRelationship")
        flag = lambda k: (tx(r, k) or "").lower() in ("1", "true") if r is not None else False
        rels.append({"officer": flag("isOfficer"), "director": flag("isDirector"), "ten": flag("isTenPercentOwner"), "title": tx(r, "officerTitle") if r is not None else None})
    plan = (tx(root, "aff10b5One") or "").lower() in ("1", "true")
    notes = " ".join((f.text or "") for f in root.iter("footnote"))
    if re.search(r"10b5-1", notes):
        plan = True
    agg = {}
    for t in root.findall("nonDerivativeTable/nonDerivativeTransaction"):
        code = tx(t, "transactionCoding/transactionCode")
        if code not in ("P", "S"):
            continue
        sh = fnum(tx(t, "transactionAmounts/transactionShares/value"))
        pr = fnum(tx(t, "transactionAmounts/transactionPricePerShare/value"))
        date = tx(t, "transactionDate/value")
        if not sh or not pr or pr <= 0 or not date:
            continue
        a = agg.setdefault(code, {"sh": 0.0, "val": 0.0, "date": date[:10], "after": None})
        a["sh"] += sh
        a["val"] += sh * pr
        a["date"] = max(a["date"], date[:10])
        a["after"] = fnum(tx(t, "postTransactionAmounts/sharesOwnedFollowingTransaction/value"))
    if not agg:
        return []
    # Huvudpersonen: den första med en roll i bolaget (ledning före styrelse före storägare)
    i = 0
    for k in ("officer", "director", "ten"):
        hit = [j for j, r in enumerate(rels) if r[k]]
        if hit:
            i = hit[0]
            break
    out = []
    for code, a in agg.items():
        out.append({"date": a["date"], "who": owners[i] if owners else "", "n": len(owners), "role": role_text(rels[i] if rels else {}),
                    "code": code, "shares": round(a["sh"]), "price": round(a["val"] / a["sh"], 4), "usd": round(a["val"]),
                    "after": round(a["after"]) if a["after"] is not None else None, "plan": plan})
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--max", type=int, default=1500, help="högst så många anmälningar per körning")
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
            print("us-insider-state.json kunde inte läsas, börjar om:", e)
    first = TODAY - dt.timedelta(days=DAYS)
    done = set(d for d in state["days"] if d >= first.isoformat())
    pending, rows = state["pending"], state["rows"]

    # 1. Dagliga index: vilka Form 4 har kommit för våra bolag
    day = first
    new_days = 0
    while day <= TODAY:
        iso = day.isoformat()
        if day.weekday() < 5 and iso not in done:
            try:
                got = parse_index(day_index(day), ciks)
                for acc, v in got.items():
                    if acc not in rows:
                        pending[acc] = v
                done.add(iso)
                new_days += 1
            except urllib.error.HTTPError as e:
                # Helgdagar har inget index; dagens kommer på kvällen
                if e.code in (403, 404) and day < TODAY - dt.timedelta(days=3):
                    done.add(iso)
            except Exception as e:
                print("  index", iso, e)
        day += dt.timedelta(days=1)
    print("index: %d nya dagar, %d anmälningar väntar" % (new_days, len(pending)))

    # 2. Anmälningarna, nyaste först
    todo = sorted(pending.items(), key=lambda kv: kv[1]["filed"], reverse=True)[: args.max]
    fails = 0
    for n, (acc, v) in enumerate(todo):
        try:
            res = parse_filing(fetch("https://www.sec.gov/Archives/" + v["path"]), v["cik"])
        except Exception as e:
            fails += 1
            print("  ", acc, e)
            if fails > 25:
                print("För många fel, avbryter")
                break
            continue
        rows[acc] = [dict(r, cik=v["cik"], filed=v["filed"]) for r in (res or [])]
        pending.pop(acc, None)
        if n % 200 == 199:
            print("  %d av %d lästa" % (n + 1, len(todo)))

    # 3. Rensa gammalt och skriv
    cut = first.isoformat()
    for acc in [a for a, rs in rows.items() if all(r["filed"] < cut for r in rs) and (rs or True)]:
        if not rows[acc] or rows[acc][0]["filed"] < cut:
            del rows[acc]
    for acc in [a for a, v in pending.items() if v["filed"] < cut]:
        del pending[acc]
    state = {"days": sorted(done), "pending": pending, "rows": rows}
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE, "w", encoding="utf-8", newline="\n") as f:
        json.dump(state, f, ensure_ascii=False, separators=(",", ":"))

    flat = []
    for acc, rs in rows.items():
        for r in rs:
            for isin in ciks.get(r["cik"], []):
                flat.append([r["filed"], r["date"], isin, tidy(r["who"]), r["role"], r["code"], r["shares"], r["price"], r["usd"], r["after"], 1 if r["plan"] else 0, acc, r["n"]])
    flat.sort(key=lambda r: (r[0], r[8]), reverse=True)
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "from": cut, "days": DAYS, "complete": not pending,
           "cols": ["anmald", "affar", "isin", "person", "roll", "kod", "antal", "pris", "usd", "efter", "plan", "acc", "antal_personer"], "rows": flat}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print("us-insider.json: %d köp och sälj, %d anmälningar kvar att läsa" % (len(flat), len(pending)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
