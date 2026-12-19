#!/usr/bin/env python3
"""Fondernas kassa: hur stor del av de aktiva aktiefondernas pengar som ligger i likvida medel, kvartal för kvartal.

    py scripts/build-cash.py

Källa: FI:s kvartalsfiler (zip med en XML per fond) i .cache/, samma filer som build-data.ps1 laddar ner. Varje fond
redovisar Fondförmögenhet och Likvida_medel. Kassan är likvida medel delat med fondförmögenheten.

Vilka fonder som räknas (samma regler som build-data.ps1 där det går):
- Aktiefond: aktierna är minst 85 procent av det fonden placerat (aktier, obligationer, penningmarknad och fondandelar)
  och minst 40 procent av fondförmögenheten. Aktier är överlåtbara värdepapper med antal, utan nominellt belopp och utan
  obligationsnamn (BondRe i build-data.ps1).
- Aktiv: namnet ser inte ut som en indexfond (IndexRe i build-data.ps1). Indexfonderna har nästan ingen kassa.
- Minst 50 miljoner kronor, och kassan högst 60 procent (fonder som startar eller avvecklas).
- Sverigefond: minst 80 procent av aktierna har svenskt ISIN.

Kassan kan vara placerad i terminer så att fonden ändå är fullinvesterad; det syns inte i FI:s data.

Ut: site/data/cash.json (committad, eftersom äldre zip-filer inte alltid finns kvar):
  {built, quarters: [{q, date, n, aum, pct, median, se: {n, aum, pct}, world: {...}}],
   latest: {q, date, prev, funds: [[id, namn, fondbolag, aum, pct, prevPct, se]], companies: [[fondbolag, n, aum, pct, prevPct]]}}
"""
import datetime as dt
import glob
import json
import os
import re
import statistics
import sys
import xml.etree.ElementTree as ET
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(ROOT, ".cache")
OUT = os.path.join(ROOT, "site", "data", "cash.json")
INDEX_RE = re.compile(r"index|indx|\bomx|passiv|tracker|\betf\b|\bzero\b|\baccess\b|aktiespararna topp", re.I)
BOND_RE = re.compile(r"\d{1,2}/\d{1,2}/\d{2,4}|\bFloat\b|\bFRN\b|%|fond\b")
MIN_AUM = 50e6
# AP7 Aktiefond är premiepensionens förval: en indexnära fond med belåning, inte en aktivt förvaltad fond
SKIP_CO_RE = re.compile(r"sjunde ap|\bap7\b", re.I)
MAX_CASH = 0.60
# Fonder som följer sitt jämförelseindex tätt (aktiv risk under 1) räknas som indexnära, inte aktiva
MIN_AR = 1.0


def num(t):
    if t is None or t.text is None:
        return None
    try:
        return float(t.text.strip().replace(",", "."))
    except ValueError:
        return None


def local(tag):
    return tag.rsplit("}", 1)[-1]


def child(el, name):
    for c in el:
        if local(c.tag) == name:
            return c
    return None


def read_quarter(path):
    """Alla fonder i ett kvartal: (datum, {id: {...}})."""
    funds, date = {}, None
    with zipfile.ZipFile(path) as z:
        for name in z.namelist():
            if not name.endswith(".xml"):
                continue
            try:
                root = ET.fromstring(z.read(name))
            except ET.ParseError:
                continue
            ri = child(root, "Rapportinformation")
            if date is None and ri is not None and child(ri, "Kvartalsslut") is not None:
                date = child(ri, "Kvartalsslut").text.strip()
            fi = child(root, "Fondinformation")
            bi = child(root, "Bolagsinformation")
            if fi is None or child(fi, "Fond_institutnummer") is None:
                continue
            aum, cash = num(child(fi, "Fondförmögenhet")), num(child(fi, "Likvida_medel"))
            if not aum or aum <= 0 or cash is None:
                continue
            eq = se = other = 0.0
            instr = child(fi, "FinansiellaInstrument")
            for i in (instr if instr is not None else []):
                kind = (child(i, "Tillgångsslag_enligt_LVF_5_kap").text or "") if child(i, "Tillgångsslag_enligt_LVF_5_kap") is not None else ""
                mv = num(child(i, "Marknadsvärde_instrument")) or 0.0
                if kind == "DerivatinstrumentSamtTeknikerOchInstrument":
                    continue
                isin = (child(i, "ISIN-kod_instrument").text or "").strip() if child(i, "ISIN-kod_instrument") is not None else ""
                nm = (child(i, "Instrumentnamn").text or "").strip() if child(i, "Instrumentnamn") is not None else ""
                antal = num(child(i, "Antal"))
                nominal = num(child(i, "Nominellt_belopp"))
                is_eq = kind == "ÖverlåtbartVärdepapper" and len(isin) == 12 and antal and antal > 0 and not nominal and not BOND_RE.search(nm)
                if is_eq:
                    eq += mv
                    if isin.startswith("SE"):
                        se += mv
                elif mv > 0:
                    other += mv
            fid = child(fi, "Fond_institutnummer").text.strip()
            funds[fid] = {
                "name": (child(fi, "Fond_namn").text or "").strip(),
                "co": (child(bi, "Fondbolag_namn").text or "").strip() if bi is not None else "",
                "aum": aum, "cash": cash, "eq": eq, "se": se, "other": other, "ar": num(child(fi, "Aktiv_risk")),
            }
    return date, funds


def active_equity(f):
    invested = f["eq"] + f["other"]
    pct = f["cash"] / f["aum"]
    return (invested > 0 and f["eq"] / invested >= 0.85 and f["eq"] / f["aum"] >= 0.40 and f["aum"] >= MIN_AUM
            and pct <= MAX_CASH and not INDEX_RE.search(f["name"]) and not SKIP_CO_RE.search(f["name"] + " " + f["co"])
            and not (f.get("ar") is not None and 0 < f["ar"] < MIN_AR))


def agg(fs):
    aum = sum(f["aum"] for f in fs)
    return {"n": len(fs), "aum": round(aum), "pct": round(sum(f["cash"] for f in fs) / aum * 100, 2) if aum else None}


def main():
    old = {}
    if os.path.exists(OUT):
        try:
            old = {q["q"]: q for q in json.load(open(OUT, encoding="utf-8"))["quarters"]}
        except Exception as e:
            print("cash.json kunde inte läsas, bygger om:", e)
    zips = sorted(glob.glob(os.path.join(CACHE, "[12][0-9][0-9][0-9]Q[1-4].zip")))
    if not zips and not old:
        print("Inga kvartalsfiler i .cache/")
        return 1
    per_q = {}
    quarters = dict(old)
    for path in zips:
        q = os.path.basename(path)[:6]
        date, funds = read_quarter(path)
        if not date or not funds:
            print("  %s: kunde inte läsas" % q)
            continue
        act = {k: f for k, f in funds.items() if active_equity(f)}
        if len(act) < 50:
            print("  %s: bara %d aktiva aktiefonder, hoppas över" % (q, len(act)))
            continue
        per_q[q] = (date, act)
        a = agg(act.values())
        a.update({"q": q, "date": date, "median": round(statistics.median(f["cash"] / f["aum"] * 100 for f in act.values()), 2),
                  "se": agg([f for f in act.values() if f["eq"] and f["se"] / f["eq"] >= 0.8]),
                  "world": agg([f for f in act.values() if f["eq"] and f["se"] / f["eq"] < 0.8])})
        quarters[q] = a
        print("  %s: %d aktiva aktiefonder, kassa %.1f %% (median %.1f %%)" % (q, a["n"], a["pct"], a["median"]))
    qs = sorted(quarters)
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "quarters": [quarters[q] for q in qs]}
    # Senaste kvartalet per fond och fondbolag, med förra kvartalet som jämförelse
    last = max(per_q) if per_q else None
    if last:
        date, act = per_q[last]
        prev_q = max((q for q in per_q if q < last), default=None)
        prev = per_q[prev_q][1] if prev_q else {}
        fl = []
        for fid, f in act.items():
            p = prev.get(fid)
            fl.append([fid, f["name"], f["co"], round(f["aum"]), round(f["cash"] / f["aum"] * 100, 2),
                       round(p["cash"] / p["aum"] * 100, 2) if p else None, 1 if f["eq"] and f["se"] / f["eq"] >= 0.8 else 0])
        fl.sort(key=lambda r: -r[3])
        cos = {}
        for fid, f in act.items():
            c = cos.setdefault(f["co"], {"n": 0, "aum": 0.0, "cash": 0.0, "paum": 0.0, "pcash": 0.0})
            c["n"] += 1; c["aum"] += f["aum"]; c["cash"] += f["cash"]
            p = prev.get(fid)
            if p:
                c["paum"] += p["aum"]; c["pcash"] += p["cash"]
        cl = [[co, c["n"], round(c["aum"]), round(c["cash"] / c["aum"] * 100, 2), round(c["pcash"] / c["paum"] * 100, 2) if c["paum"] else None]
              for co, c in cos.items()]
        cl.sort(key=lambda r: -r[2])
        out["latest"] = {"q": last, "date": date, "prev": prev_q, "funds": fl, "companies": cl}
    elif os.path.exists(OUT):
        out["latest"] = json.load(open(OUT, encoding="utf-8")).get("latest")
    # Skriv bara om filen när siffrorna ändrats (den committas, så inga commits för bara en ny tidsstämpel)
    if os.path.exists(OUT):
        try:
            prev_out = json.load(open(OUT, encoding="utf-8"))
            if {k: v for k, v in prev_out.items() if k != "built"} == json.loads(json.dumps({k: v for k, v in out.items() if k != "built"})):
                print("Fondernas kassa: oförändrad, %d kvartal" % len(qs))
                return 0
        except Exception:
            pass
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print("Fondernas kassa: %d kvartal, senast %s" % (len(qs), qs[-1] if qs else "–"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
