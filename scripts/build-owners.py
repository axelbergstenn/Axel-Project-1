#!/usr/bin/env python3
"""
Bygger site/data/owners.json: vem som äger svenska aktier, ur två officiella källor.

SCB (öppet API, två gånger per år sedan 1999):
  - ägarsektorernas andel av börsvärdet och rösterna (hushåll, fonder, utlandet, staten med flera)
  - utländska ägare per land
  - andelen av befolkningen som äger aktier, efter ålder och kön

Euroclear (värdepapperscentralen, aktieägarstatistiken varje kvartal, som PDF via Cision):
  - antalet aktieägare i de tio mest ägda bolagen
  - bolagen som fick och förlorade flest aktieägare, i antal och procent
  - fördelningen mellan privatpersoner, juridiska personer och utländska ägare, snittportföljen, antalet bolag per
    aktieägare och andelen som bara äger ett bolag
Varje rapport läses en gång och sparas i filen. Bolagsnamnen kopplas till sajtens aktier via MFN:s namn för bolaget
(site/data/bolag). En lista sparas bara när den går att läsa helt: rätt antal rader, i rätt ordning (hellre inget
än fel). Om Euroclear ändrar layouten blir rapporten utan listor, och felet skrivs ut.

  py scripts/build-owners.py
"""
import datetime as dt
import glob
import html
import io
import json
import os
import re
import sys
import time
import urllib.request

ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT = os.path.join(ROOT, "site", "data", "owners.json")
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
SCB = "https://api.scb.se/OV0104/v1/doris/sv/ssd/FM/FM0201/"
NEWSROOM = "https://news.cision.com/se/euroclear-sweden-ab"

try:
    import pypdfium2 as pdfium
except ImportError:
    pdfium = None


def fetch(url, data=None, raw=False, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, data=data, headers={"User-Agent": UA, "Content-Type": "application/json"} if data else {"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=90) as r:
                b = r.read()
                return b if raw else b.decode("utf-8-sig", "replace")
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(5 * (i + 1))


# ---------- SCB ----------

SECTORS = [("S14", "Hushåll"), ("S123+124", "Fonder"), ("S128+129", "Försäkring och pension"), ("S1254", "Investmentbolag"),
           ("S11", "Icke-finansiella bolag"), ("S12X", "Övriga finansiella bolag"), ("S13", "Offentlig sektor"),
           ("S15", "Organisationer och stiftelser"), ("S2", "Utlandet")]


def scb(table, query):
    body = json.dumps({"query": query, "response": {"format": "json"}}).encode()
    d = json.loads(fetch(SCB + table, data=body))
    return d["data"]


def q(code, values):
    return {"code": code, "selection": {"filter": "item", "values": values}}


def build_scb():
    out = {}
    # Sektorernas andel av börsvärdet (ställningsvärden) och av rösterna, alla aktieserier
    rows = scb("FM0201A/AktieAgarSerieN", [q("Sektor", [s for s, _ in SECTORS] + ["S0"]), q("Aktieserie", ["Totalt"]),
                                           q("ContentsCode", ["000001OH", "000001OI", "000001OG"])])
    times = sorted({r["key"][2] for r in rows})
    val = {}
    for r in rows:
        v = r["values"]
        val[(r["key"][0], r["key"][2])] = [None if x in ("..", "-", "") else float(x) for x in v]
    out["times"] = times
    out["sectors"] = [{"code": c, "name": n, "share": [val.get((c, t), [None, None, None])[1] for t in times],
                       "votes": [val.get((c, t), [None, None, None])[2] for t in times]} for c, n in SECTORS]
    out["total_mnkr"] = [val.get(("S0", t), [None])[0] for t in times]
    # Hushållens och fondernas andel ska tillsammans med de andra bli ungefär 100 procent; annars stämmer något inte
    last = times[-1]
    tot = sum(s["share"][-1] or 0 for s in out["sectors"])
    if not 97 <= tot <= 103:
        raise ValueError("sektorandelarna summerar till %.1f %% för %s" % (tot, last))
    # Utländska ägare: regioner och de största länderna (USA och Kanada är sekretessbelagda hos SCB och ingår bara i
    # Nordamerika), senaste tiden
    meta = json.loads(fetch(SCB + "FM0201C/AktieAgarUtlandN"))
    names = {v: t for var in meta["variables"] if var["code"] == "Agarland" for v, t in zip(var["values"], var["valueTexts"])}
    rows = scb("FM0201C/AktieAgarUtlandN", [q("Agarland", [c for c in names if c != "OVR"]), q("ContentsCode", ["000004EG", "000004EH"]),
                                             {"code": "Tid", "selection": {"filter": "top", "values": ["1"]}}])
    got = {r["key"][0]: [float(r["values"][0]), float(r["values"][1])] for r in rows if r["values"][0] not in ("..", "-")}
    out["regions"] = [[n, got[c][0], got[c][1]] for c, n in (("NAM", "Nordamerika"), ("EU", "EU"), ("EURejEU", "Europa utanför EU"), ("ASI4", "Asien"))
                      if c in got]
    out["countries"] = sorted([[names[c], v[0], v[1]] for c, v in got.items() if c not in ("NAM", "EU", "EURejEU", "NORD", "ASI4")], key=lambda x: -x[1])
    out["countries_time"] = rows[0]["key"][1] if rows else None
    return out


# ---------- Euroclear ----------

def pdf_text(b):
    doc = pdfium.PdfDocument(io.BytesIO(b))
    pages = []
    for i in range(len(doc)):
        # Avstavade ord ("aktie-\nägare") sätts ihop
        t = doc[i].get_textpage().get_text_range().replace("\r", "")
        # Pilsymbolerna i tabellerna (privata tecken i typsnittet) tas bort
        pages.append(re.sub("[-]", "", re.sub("[￾­]\n?", "", t)))
    return pages


def n_int(s):
    s = s.replace(" ", " ").replace("\xa0", " ").replace("−", "-").replace("–", "-")
    return int(re.sub(r"[ ]", "", s))


NUM = r"[-−–]?\s?\d{1,3}(?: \d{3})*"


def parse_top10(text):
    """"1 (1) Investor 768 939", ibland med förändringen efter ("745 260 +20 190"), och "10 Ny Atlas Copco 205 474".
    Tabellerna med procent (kvinnor och män) har decimaltal och tas inte med."""
    rows = []
    for m in re.finditer(r"(?m)^\s*(\d{1,2})\s*(\((\d{1,3})\)|Ny|ny)\s+(.+?)\s+(\d{1,3}(?: \d{3})+)(?:\s+[+\-−–]\s?\d{1,3}(?: \d{3})*)?\s*$", text):
        rows.append([int(m.group(1)), int(m.group(3)) if m.group(3) else None, re.sub(r"\s+", " ", m.group(4)).strip(), n_int(m.group(5))])
    for i in range(len(rows)):
        seq = rows[i:i + 10]
        if len(seq) == 10 and [r[0] for r in seq] == list(range(1, 11)) and all(seq[k][3] >= seq[k + 1][3] for k in range(9)) and seq[9][3] >= 10000:
            return seq
    return None


def n_num(s):
    s = s.replace(" ", " ").replace(" ", " ").replace("−", "-").replace("–", "-").replace(" ", "").replace(",", ".")
    return float(s) if "." in s else int(s)


def movers_after(page, marker, pct):
    """Diagrammet med flest nya och flest förlorade ägare: raderna efter en rad med bara "Antal" eller "%".
    Positiva rader "Investor 23 679", negativa "-10 898 Evolution". En rad med bara ett tal (namnet har brutits
    till en egen rad) gör listan ofullständig, och då används den inte."""
    lines = page.split("\n")
    out = None
    for i, line in enumerate(lines):
        if line.strip() != marker:
            continue
        ups, downs, broken = [], [], False
        numre = r"\d{1,3}(?:,\d)?" if pct else r"\d{1,3}(?: \d{3})*"
        for ln in lines[i + 1:]:
            t = ln.replace(" ", " ").strip().rstrip("%").strip()
            if not t:
                continue
            m = re.fullmatch(r"([-−–]\s?" + numre + r")\s+(\D.*?)", t)
            if m:
                downs.append([m.group(2).strip(), n_num(m.group(1))])
                continue
            m = re.fullmatch(r"(\D.*?)\s+(" + numre + r")", t)
            if m and not downs:
                ups.append([m.group(1).strip(), n_num(m.group(2))])
                continue
            if re.fullmatch(numre, t):
                broken = True
            break
        if broken or not 3 <= len(ups) <= 5 or len(ups) != len(downs):
            continue
        if not all(ups[k][1] >= ups[k + 1][1] for k in range(len(ups) - 1)) or not all(downs[k][1] <= downs[k + 1][1] for k in range(len(downs) - 1)):
            continue
        if any(d[1] >= 0 for d in downs) or any(u[1] <= 0 for u in ups):
            continue
        out = {"up": ups, "down": downs}
        break
    return out


def parse_quarter(pages):
    full = "\n".join(pages)
    out = {}
    m = re.search(r"Aktieägar\W*statistik\s*Q([1-4])[\s\S]{0,200}?(20\d\d)", full)
    if not m:
        return None
    out["q"] = "%sQ%s" % (m.group(2), m.group(1))
    top = parse_top10(full)
    if top:
        out["top"] = top
    for p in pages:
        if "antal" not in out:
            r = movers_after(p, "Antal", False)
            if r:
                out["antal"] = r
        if "pct" not in out:
            r = movers_after(p, "%", True)
            if r:
                out["pct"] = r
    # Fördelningen av aktieägarna
    def pct_before(label):
        mm = re.search(r"(\d{1,2},\d{1,2})\s?%\s*\n?\s*" + label, full)
        return float(mm.group(1).replace(",", ".")) if mm else None
    split = [pct_before(r"Privat\W*personer"), pct_before(r"Juridiska"), pct_before(r"Utländska\s*\n?\s*ägare")]
    if all(x is not None for x in split) and 99 <= sum(split) <= 101:
        out["split"] = split
    flat = re.sub(r"\s+", " ", full)
    mm = re.search(r"genomsnitt[^.]{0,80}?marknadsvärdet[^.]{0,80}?cirka (\d{3}(?: \d{3}))\s*kr", flat)
    if mm:
        out["portfolio"] = n_int(mm.group(1))
    mm = re.search(r"ägde aktier i (\d,\d\d) bolag", flat)
    if mm:
        out["companies"] = float(mm.group(1).replace(",", "."))
    mm = re.search(r"endast äger aktier i ett bolag uppgick[^0-9]{0,40}(\d{2},\d) procent", flat)
    if mm:
        out["one"] = float(mm.group(1).replace(",", "."))
    mm = re.search(r"antalet (?:unika )?aktieägare (?:nu )?uppgår till ((?:knappt|drygt|cirka|närmare|nästan)? ?\d(?:,\d)? miljoner)", flat)
    if mm:
        out["owners"] = mm.group(1).strip()
    mm = re.search(r"Totalt antal ägare\s+([-+−–]\s?\d{1,3}(?: \d{3})*)\s+([-+−–]\s?\d{1,3}(?: \d{3})*)", full)
    if mm:
        out["owners_change"] = n_int(mm.group(2).replace("+", ""))
    return out


def releases():
    page = fetch(NEWSROOM)
    rel = []
    for slug, cid in re.findall(r'href="https://news\.cision\.com/se/euroclear-sweden-ab/r/([^",]+),c(\d+)"', page):
        # Rubrikerna säger inte alltid att det är aktieägarstatistik, så alla pressmeddelanden läses (en gång var)
        rel.append((int(cid), slug))
    return sorted(set(rel), reverse=True)


def name_index():
    """MFN:s namn för bolaget (site/data/bolag) -> bolagets aktieslag"""
    idx = {}
    for f in glob.glob(os.path.join(ROOT, "site", "data", "bolag", "SE*.json")):
        try:
            d = json.load(open(f, encoding="utf-8"))
        except Exception:
            continue
        slug = d.get("mfn")
        if not slug:
            continue
        isins = d.get("classes") or [os.path.basename(f)[:-5]]
        idx.setdefault(norm(slug), set()).update(isins)
    return idx


ALIAS = {"hm": "handm", "sbb": "samhallsbyggnadsbolagetinorden", "seb": "seb", "abb": "abb", "sca": "sca",
         "ericsson": "ericsson", "telia": "telia", "essityabb": "essity", "embracergroup": "embracer"}


def norm(s):
    s = (s or "").lower().replace("å", "a").replace("ä", "a").replace("ö", "o").replace("é", "e").replace("ü", "u")
    s = re.sub(r"\(publ\)|\bab\b", "", s)
    return re.sub(r"[^a-z0-9]", "", s)


def match(name, idx):
    n = norm(name)
    n = ALIAS.get(n, n)
    if n in idx:
        return sorted(idx[n])
    for suffix in ("group", "holding", "ab"):
        if n.endswith(suffix) and n[: -len(suffix)] in idx:
            return sorted(idx[n[: -len(suffix)]])
        if n + suffix in idx:
            return sorted(idx[n + suffix])
    cands = [k for k in idx if len(n) >= 4 and (k.startswith(n) or n.startswith(k)) and min(len(k), len(n)) >= 4]
    if len(cands) == 1:
        return sorted(idx[cands[0]])
    return None


def build_euroclear(old):
    reports = {r["q"]: r for r in old.get("reports", [])}
    done = set(old.get("done", []))
    if pdfium is None:
        print("  pypdfium2 saknas: Euroclears rapporter läses inte")
        return list(reports.values()), sorted(done)
    for cid, slug in releases():
        if cid in done:
            continue
        try:
            page = fetch("https://news.cision.com/se/euroclear-sweden-ab/r/%s,c%d" % (slug, cid))
            pdfs = sorted(set(re.findall(r'https://mb\.cision\.com/(?:Main|Public)/16902/%d/[^"\s<>]+?\.pdf' % cid, page)))
            parsed = None
            for u in pdfs:
                b = fetch(u, raw=True)
                if len(b) > 20e6:
                    continue
                r = parse_quarter(pdf_text(b))
                if r:
                    r["url"] = u
                    r["release"] = "https://news.cision.com/se/euroclear-sweden-ab/r/%s,c%d" % (slug, cid)
                    parsed = r
                    break
                time.sleep(1)
            done.add(cid)
            if parsed:
                parts = [k for k in ("top", "antal", "pct", "split", "portfolio", "companies", "one") if k in parsed]
                print("  Euroclear %s: %s" % (parsed["q"], ", ".join(parts) or "inga listor"))
                if parsed["q"] not in reports or len(parts) >= len([k for k in reports[parsed["q"]] if k in ("top", "antal", "pct", "split", "portfolio", "companies", "one")]):
                    reports[parsed["q"]] = parsed
        except Exception as e:
            print("  Euroclear c%d: %s" % (cid, e))
        time.sleep(1)
    return sorted(reports.values(), key=lambda r: r["q"]), sorted(done)


def attach_isins(reports):
    idx = name_index()
    miss = set()
    for r in reports:
        for key in ("top",):
            for row in r.get(key, []):
                m = match(row[2], idx)
                if m:
                    row[4:] = [m]
                else:
                    row[4:] = [None]
                    miss.add(row[2])
        for key in ("antal", "pct"):
            for side in ("up", "down"):
                for row in r.get(key, {}).get(side, []):
                    m = match(row[0], idx)
                    row[2:] = [m]
                    if not m:
                        miss.add(row[0])
    if miss:
        print("  utan aktie på sajten:", ", ".join(sorted(miss)))


def main():
    old = {}
    if os.path.exists(OUT):
        try:
            old = json.load(open(OUT, encoding="utf-8"))
        except Exception as e:
            print("owners.json kunde inte läsas:", e)
    out = {"built": dt.date.today().isoformat()}
    try:
        out["scb"] = build_scb()
        print("  SCB: %s, %d sektorer" % (out["scb"]["times"][-1], len(out["scb"]["sectors"])))
    except Exception as e:
        print("  SCB kunde inte läsas, behåller den förra:", e)
        if old.get("scb"):
            out["scb"] = old["scb"]
    try:
        reports, done = build_euroclear(old.get("euroclear", {}))
    except Exception as e:
        print("  Euroclear kunde inte läsas, behåller det förra:", e)
        reports, done = old.get("euroclear", {}).get("reports", []), old.get("euroclear", {}).get("done", [])
    attach_isins(reports)
    out["euroclear"] = {"reports": reports, "done": done}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print("owners.json: SCB %s, Euroclear %s" % ("ja" if out.get("scb") else "nej", ", ".join(r["q"] for r in reports) or "inget"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
