#!/usr/bin/env python3
"""AP-fonderna: Andra, Tredje och Fjärde AP-fondens innehav i svenska aktier, och AP7 Aktiefond.

AP2, AP3 och AP4 publicerar sina noterade aktier per 30 juni och 31 december som PDF på sina webbplatser.
Raderna läses med pypdfium2 och sparas bara när de klarar kontrollen: antal aktier gånger kursen samma dag
(ur FI:s kvartalsdata, där kursen finns i kronor även för utländska aktier) ska stämma med fondens marknadsvärde.
Talen i PDF:erna har mellanslag som tusentalsavgränsare, så "2 060 535 703" kan vara flera olika par av antal
och värde; kontrollen mot kursen avgör vilket. Rader som inte går att avgöra hoppas över (hellre inget än fel).

AP7 Aktiefond rapporterar till FI som andra fonder, så dess innehav tas ur FI:s senaste kvartal.
Första AP-fonden har förts över till AP3 och AP4 och redovisar inte längre egna innehav.

Ägarandelen räknas på antalet aktier i dag (site/data/shares.json), för bolagets alla aktieslag tillsammans.
Skriver site/data/ap.json (committad). Lästa PDF:er sparas i filen, så att bara nya läses.

    py scripts/build-ap.py
"""
import datetime as dt
import io
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request

import pypdfium2 as pdfium

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DATA = os.path.join(ROOT, "site", "data")
OUT = os.path.join(DATA, "ap.json")
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
PARSER = 3  # höj för att läsa om alla PDF:er

FUNDS = [
    {"id": "ap2", "short": "AP2", "name": "Andra AP-fonden", "page": "https://ap2.se/forvaltning/innehav/",
     "link": r'href="([^"]*Svenska_Aktier[^"]*\.pdf)"', "scale": 1e3},
    {"id": "ap3", "short": "AP3", "name": "Tredje AP-fonden", "page": "https://www.ap3.se/forvaltning/ap3s-portfolj/ap3s-vardepapper",
     "link": r'(https://a\.storyblok\.com/[^"\\ ]*swedish[^"\\ ]*\.pdf)', "scale": 1e3},
    {"id": "ap4", "short": "AP4", "name": "Fjärde AP-fonden", "page": "https://www.ap4.se/rapporter/innehavslistor/",
     "link": r'href="([^"]*(?<![a-z])(?:ap4-)?noterade-aktier-och-andelar-[^"]*\.pdf)"', "scale": 1e6},
]
AP7 = {"id": "ap7", "short": "AP7", "name": "AP7 Aktiefond", "fund": "60423"}
ISIN = re.compile(r"\b([A-Z]{2}[A-Z0-9]{9}\d)\b")


def fetch(url, binary=False, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=90) as r:
                raw = r.read()
                return raw if binary else raw.decode("utf-8", "replace")
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(5 * (i + 1))


def load(name):
    return json.load(open(os.path.join(DATA, name), encoding="utf-8"))


def quarter_files():
    """Kvartalsslut -> kvartal, för de kvartal som finns i site/data."""
    out = {}
    for q in load("index.json")["quarters"]:
        p = os.path.join(DATA, q["id"] + ".json")
        if os.path.exists(p):
            out[load(q["id"] + ".json")["meta"]["curr"]] = q["id"]
    return out


def prices(qid):
    """ISIN -> (kurs i kronor, namn) vid kvartalsslutet, svenska och globala aktier."""
    out = {}
    for suffix in ("", "-world"):
        p = os.path.join(DATA, qid + suffix + ".json")
        if os.path.exists(p):
            for s in json.load(open(p, encoding="utf-8"))["stocks"]:
                if s[3]:
                    out.setdefault(s[0], (float(s[3]), s[1]))
    return out


def groupings(tokens, k):
    """Alla sätt att dela sifferklungorna i k tal. Ett tal är en klunga på 1-3 siffror (utan inledande nolla)
    följd av klungor på exakt 3 siffror."""
    n = len(tokens)
    out = []

    def rec(i, acc):
        if len(acc) == k:
            if i == n:
                out.append(list(acc))
            return
        if i >= n:
            return
        first = tokens[i]
        if not (1 <= len(first) <= 3) or (len(first) > 1 and first[0] == "0"):
            return
        j = i + 1
        while True:
            acc.append(int("".join(tokens[i:j])))
            rec(j, acc)
            acc.pop()
            if j < n and len(tokens[j]) == 3:
                j += 1
            else:
                break
    rec(0, [])
    return out


def pick(cands, price, scale):
    """Det par (antal, värde) som stämmer med kursen. Värdet är avrundat till hela tusental eller miljoner."""
    ok = []
    for units, value in cands:
        if units <= 0:
            continue
        if price:
            calc = units * price
            if abs(calc - value * scale) <= 0.5 * scale + 0.04 * value * scale:
                ok.append((units, value))
        elif len(cands) == 1:
            ok.append((units, value))
    if len({u for u, _ in ok}) == 1:
        return ok[0]
    return None


def parse(fund, pdf_bytes, px_for):
    """Raderna i en PDF: {isin: [antal, mkr, kapitalandel i procent eller None]} och datumet listan avser.
    AP2 anger själv hur stor del av bolagets kapital den äger."""
    doc = pdfium.PdfDocument(pdf_bytes)
    lines = []
    for i in range(len(doc)):
        lines += doc[i].get_textpage().get_text_range().replace("\r", "").split("\n")
    head = " ".join(lines[:6])
    m = re.search(r"(20\d\d-\d\d-\d\d)", head)
    if not m:
        raise RuntimeError("inget datum i början av PDF:en")
    date = m.group(1)
    px = px_for(date)
    if px is None:
        return date, None, 0
    rows, skipped = {}, 0
    for line in lines:
        isins = ISIN.findall(line)
        if not isins:
            continue
        isin = isins[0]
        stated = None
        if fund["id"] == "ap3":
            # "ASSA ABLOY AB-B ASSAB SS Equity SEK 8,933,031 3,058,670 SE0007100581"
            # (listan per 31 december 2025 har decimaler på antalet: "3,710,143.00")
            nums = re.findall(r"(?<![\d.,])(\d{1,3}(?:,\d{3})*)(?:\.\d+)?(?=\s)", line.split(isin)[0] + " ")
            cands = [tuple(int(x.replace(",", "")) for x in nums[-2:])] if len(nums) >= 2 else []
            if " SS " not in line:
                continue
        elif fund["id"] == "ap2":
            # "ASSA ABLOY B SE0007100581 SE 5 314 136 1 819 560 0,48% 0,33%"
            tail = line.split(isin, 1)[1]
            m2 = re.match(r"\s+[A-Z]{2}\s+([\d ]+?)\s+(\d+,\d+)\s*%", tail)
            if not m2:
                skipped += 1
                continue
            cands = groupings(m2.group(1).split(), 2)
            stated = float(m2.group(2).replace(",", "."))
        else:
            # "ASSA ABLOY AB-B SE 4 444 425 1 522 SE0007100581 ASSAB SS"
            # (listan per 31 december 2025 har kapital- och röstandel efter kortnamnet)
            m3 = re.search(r"\sSS(?:\s+(\d+,\d+)\s+[\d,]+)?\s*$", line)
            if not m3:
                continue
            # Listan per 31 december har kapital- och röstandel, men kolumnerna hör inte ihop med raderna
            # i PDF:ens text (Addtech 5,70 % med 174 240 aktier), så de används inte
            m2 = re.search(r"\s[A-Z]{2}\s+([\d ]+?)\s+" + isin, line)
            if not m2:
                skipped += 1
                continue
            cands = groupings(m2.group(1).split(), 2)
        p = px.get(isin)
        got = pick(cands, p[0] if p else None, fund["scale"])
        if not got:
            skipped += 1
            print("    hoppar över:", line.strip()[:110], "(kurs %s)" % (p[0] if p else "saknas"))
            continue
        units, value = got
        was = rows.get(isin, [0, 0, None])
        rows[isin] = [was[0] + units, round(was[1] + value * fund["scale"] / 1e6, 1), stated if was[0] == 0 else None]
    return date, rows, skipped


MONTHS = {"jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "maj": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "okt": 10, "nov": 11, "dec": 12}


def half_of(url):
    """Halvåret en PDF avser, ur filnamnet ("2026_6_30", "dec31-2025", "june30-2026", "2025-12-31"): år*2 + halvår."""
    name = urllib.parse.unquote(url.rsplit("/", 1)[-1]).lower()
    y = re.findall(r"20\d\d", name)
    if not y:
        return None
    year = int(y[-1])
    m = re.search(r"20\d\d[-_](\d{1,2})[-_]\d{1,2}", name)
    if m:
        month = int(m.group(1))
    else:
        w = re.search(r"(jan|feb|mar|apr|may|maj|jun|jul|aug|sep|oct|okt|nov|dec)", name)
        if not w:
            return None
        month = MONTHS[w.group(1)]
    return year * 2 + (1 if month > 6 else 0)


_BASES = None


def classes_of(isin):
    """Bolagets alla aktieslag: ur bolagsfilen om den finns, annars de aktier hos Nasdaq som har samma kortnamnsstam
    ("ATCO A" och "ATCO B"). Samma regel som i build-nbim.py, så att båda källorna hamnar på samma bolag."""
    global _BASES
    if _BASES is None:
        book = load("shares.json").get("book", {})
        by_base, base_of = {}, {}
        for i, v in book.items():
            if len(v) > 1 and v[1]:
                b = v[1].upper().split(" ")[0]
                by_base.setdefault(b, []).append(i)
                base_of[i] = b
        _BASES = (by_base, base_of)
    by_base, base_of = _BASES
    p = os.path.join(DATA, "bolag", isin + ".json")
    if os.path.exists(p):
        try:
            c = json.load(open(p, encoding="utf-8")).get("classes")
            if c:
                return sorted(set(c) | {isin})
        except Exception:
            pass
    return sorted(set(by_base.get(base_of.get(isin), [])) | {isin})


def ap7(quarters):
    """AP7 Aktiefonds svenska aktier ur FI:s senaste kvartal: {isin: [antal, mkr]}."""
    idx = load("index.json")["quarters"]
    q = load(idx[0]["id"] + ".json")
    fund = next((f for f in q["funds"] if f[0] == AP7["fund"]), None)
    if not fund:
        raise RuntimeError("AP7 Aktiefond saknas i " + idx[0]["id"])
    rows = {}
    for h in fund[6]:
        s = q["stocks"][h[0]]
        units = h[2]
        if units and s[3]:
            rows[s[0]] = [units, round(units * float(s[3]) / 1e6, 1)]
    prev = load(idx[1]["id"] + ".json") if len(idx) > 1 else None
    prow = {}
    pf = next((f for f in prev["funds"] if f[0] == AP7["fund"]), None) if prev else None
    if pf:
        for h in pf[6]:
            s = prev["stocks"][h[0]]
            if h[2] and s[3]:
                prow[s[0]] = [h[2], round(h[2] * float(s[3]) / 1e6, 1)]
    return q["meta"]["curr"], rows, (prev["meta"]["curr"] if prev else None), prow


def main():
    old = {}
    if os.path.exists(OUT):
        try:
            old = json.load(open(OUT, encoding="utf-8"))
        except Exception as e:
            print("ap.json kunde inte läsas:", e)
    if old.get("parser") != PARSER:
        old = {"docs": {}}
    docs = old.get("docs", {})  # url -> {"fund", "date", "rows"}
    quarters = quarter_files()
    cache_px = {}

    def px_for(date):
        if date not in quarters:
            return None
        if date not in cache_px:
            cache_px[date] = prices(quarters[date])
        return cache_px[date]

    for fund in FUNDS:
        try:
            page = fetch(fund["page"])
            links = []
            for u in re.findall(fund["link"], page):
                u = urllib.parse.urljoin(fund["page"], u)
                if u not in links:
                    links.append(u)
            # Bara de två senaste halvåren (listor från ett halvår FI:s kvartal inte täcker kan ändå inte kontrolleras)
            halves = {u: half_of(u) for u in links}
            newest = sorted({h for h in halves.values() if h is not None}, reverse=True)[:2]
            for u in [u for u in links if halves[u] in newest]:
                if u in docs:
                    continue
                pdf = fetch(u, binary=True)
                date, rows, skipped = parse(fund, pdf, px_for)
                if rows is None:
                    print("  %s %s: FI:s kurser för %s finns inte än, väntar" % (fund["short"], u.rsplit("/", 1)[1], date))
                    continue
                if len(rows) < 30:
                    print("  %s %s: bara %d rader klarade kontrollen (%d hoppades över), sparas inte" % (fund["short"], date, len(rows), skipped))
                    continue
                docs[u] = {"fund": fund["id"], "date": date, "rows": rows, "skipped": skipped}
                print("  %s %s: %d aktier, %.1f mdkr, %d rader hoppades över" % (fund["short"], date, len(rows), sum(r[1] for r in rows.values()) / 1000, skipped))
                time.sleep(2)
        except Exception as e:
            print("  %s misslyckades: %s" % (fund["short"], e))

    shares = load("shares.json").get("shares", {})
    funds_out = []
    per_fund = {}  # fond -> (datum, rader, förra datum, förra rader, url)
    for fund in FUNDS:
        mine = sorted(((d["date"], u, d) for u, d in docs.items() if d["fund"] == fund["id"]), reverse=True)
        # En PDF per datum (den senast publicerade om fonden rättat en lista)
        seen, uniq = set(), []
        for date, u, d in mine:
            if date not in seen:
                seen.add(date)
                uniq.append((date, u, d))
        if not uniq:
            continue
        cur = uniq[0]
        prev = uniq[1] if len(uniq) > 1 else None
        per_fund[fund["id"]] = (cur[0], cur[2]["rows"], prev[0] if prev else None, prev[2]["rows"] if prev else {}, cur[1])
    try:
        d7, r7, p7, pr7 = ap7(quarters)
        per_fund["ap7"] = (d7, r7, p7, pr7, None)
        for d in (d7, p7):
            if d:
                px_for(d)
    except Exception as e:
        print("  AP7 misslyckades:", e)

    for date, _, pdate, _, _ in per_fund.values():
        for d in (date, pdate):
            if d:
                px_for(d)
    companies = {}
    for fid, (date, rows, pdate, prows, url) in per_fund.items():
        meta = next((f for f in FUNDS + [AP7] if f["id"] == fid))
        funds_out.append({"id": fid, "short": meta["short"], "name": meta["name"], "date": date, "prev": pdate, "url": url,
                          "n": len(rows), "mkr": round(sum(r[1] for r in rows.values()))})
        for isin in set(rows) | set(prows):
            if not isin.startswith("SE") and isin not in shares:
                continue
            cls = classes_of(isin)
            key = cls[0]
            c = companies.setdefault(key, {"isins": cls, "h": {}})
            h = c["h"].setdefault(fid, [0, 0.0, 0])
            if isin in rows:
                h[0] += rows[isin][0]
                h[1] = round(h[1] + rows[isin][1], 1)
            if isin in prows:
                h[2] += prows[isin][0]
    # Ägarandel av kapitalet: fondens aktier i alla aktieslag delat med bolagets alla aktier, även onoterade aktieslag.
    # Antalet aktier hos Nasdaq gäller bara de noterade slagen, så bolagets totala antal räknas fram ur de andelar
    # AP2 själv anger (antal / andel), annars ur oljefondens kapitalandel och värde. Den största andelen
    # ger minst avrundningsfel. Finns ingen sådan uppgift används de noterade aktierna.
    implied = {}  # isin -> [(andel, totalt antal aktier)]
    for d in docs.values():
        for isin, r in d["rows"].items():
            if len(r) > 2 and r[2] and r[2] >= 0.05 and r[0]:
                implied.setdefault(isin, []).append((r[2], r[0] / (r[2] / 100)))
    try:
        nb = load("nbim.json")
        per = nb["periods"][0]
        px = px_for(per["date"]) or {}
        for c in nb["companies"]:
            cur = c["p"][0]
            if not cur or not cur[0] or cur[0] < 0.3 or len(c["isins"]) != 1 or not cur[2]:
                continue
            pr = px.get(c["isins"][0])
            if pr and pr[0]:
                # Oljefondens värde delat med kursen ger antalet aktier om alla aktieslag har samma kurs (ett noterat slag)
                implied.setdefault(c["isins"][0], []).append((cur[0] - 0.01, cur[2] * 1e6 / pr[0] / (cur[0] / 100)))
    except Exception as e:
        print("  oljefondens andelar kunde inte användas:", e)
    out_rows = []
    fixed = 0
    for key, c in companies.items():
        listed = sum((shares.get(i) or [0])[0] for i in c["isins"])
        cands = sorted((x for i in c["isins"] for x in implied.get(i, [])), reverse=True)
        total = listed
        # Små andelar har stort avrundningsfel (0,06 % kan vara 0,055–0,065): de används bara när skillnaden är stor
        cands = [x for x in cands if x[0] >= 0.3 or (x[0] >= 0.1 and listed and abs(x[1] / listed - 1) > 0.15)]
        if cands:
            best = cands[0][1]
            if listed and not 0.5 < best / listed < 5:
                print("  %s: antalet aktier enligt fonderna (%d) stämmer inte med Nasdaq (%d), används inte" % (key, best, listed))
            else:
                total = best
                if listed and abs(best / listed - 1) > 0.03:
                    fixed += 1
        if not total:
            continue
        h = {}
        for fid, (units, mkr, punits) in c["h"].items():
            pct = round(100 * units / total, 2) if units else 0
            ppct = round(100 * punits / total, 2) if per_fund[fid][2] else None
            if pct > 50 or (ppct or 0) > 50:
                print("  orimlig ägarandel %s %s: %s %%, hoppas över" % (fid, key, pct))
                continue
            # Fondens egen uppgift om den finns (AP2)
            own = next((d["rows"][i][2] for i in c["isins"] for u, d in docs.items()
                        if d["fund"] == fid and d["date"] == per_fund[fid][0] and i in d["rows"] and len(d["rows"][i]) > 2 and d["rows"][i][2]), None)
            if own and len(c["isins"]) == 1:
                pct = own
            h[fid] = [pct, mkr, ppct]
        if h:
            # Namnet ur FI:s kvartal (för bolag som inte längre finns hos fonderna på sajten)
            name = next((d[i][1] for _, d in sorted(cache_px.items(), reverse=True) for i in c["isins"] if i in d), None)
            out_rows.append({"isins": c["isins"], "n": name, "h": h})
    out_rows.sort(key=lambda r: -sum(v[1] for v in r["h"].values()))
    if not funds_out:
        print("Ingen data alls, skriver inte filen")
        return 1
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "parser": PARSER, "funds": sorted(funds_out, key=lambda f: f["id"]),
           "rows": out_rows, "docs": docs}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print("  %d bolag har onoterade aktieslag eller annat antal aktier än Nasdaq och räknas på fondernas uppgift" % fixed)
    print("AP-fonderna: %d bolag, %s" % (len(out_rows), ", ".join("%s %s" % (f["short"], f["date"]) for f in out["funds"])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
