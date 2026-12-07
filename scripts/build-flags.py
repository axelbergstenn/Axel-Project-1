#!/usr/bin/env python3
"""
Bygger site/data/flags.json: flaggningar, alltså när en ägare passerar 5, 10, 15, 20, 25, 30, 50, 66⅔ eller 90 procent
av aktierna eller rösterna i ett börsbolag. Ägaren anmäler det till Finansinspektionen, som publicerar anmälan i sitt
register för börsinformation (finanscentralen.fi.se) senast klockan tolv nästa handelsdag.

Varje flaggning har en egen sida (EditFlagging.aspx?id=N) med löpande nummer. Skriptet läser FI:s RSS-flöde för att
se vilket nummer som är det senaste och hämtar sedan alla nummer som inte lästs än. Nummerserien delas med annat i
registret, så nummer som inte är flaggningar hoppas över. Läget (högsta och lägsta lästa nummer) sparas i filen, och
flaggningar äldre än ett år tas bort.

Från sidan sparas emittent, ägare, ISIN, skäl, datum, gränsvärde, andelen efter (det innehav som passerade gränsen)
och den totala andelen med finansiella instrument. Kontaktpersonen
sparas inte. En flaggning sparas bara när ISIN, datum, gränsvärde och andelen efter går att läsa (hellre inget än fel).

  py scripts/build-flags.py              # nya flaggningar
  py scripts/build-flags.py --back 3000  # fyll på bakåt med 3000 nummer (görs en gång)
"""
import argparse
import datetime as dt
import html
import json
import os
import re
import sys
import time
import urllib.request

FC = "https://finanscentralen.fi.se/search/"
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
OUT = os.path.join(os.path.dirname(__file__), "..", "site", "data", "flags.json")
LATEST = os.path.join(os.path.dirname(OUT), "flags-latest.json")
BOLAG = os.path.join(os.path.dirname(OUT), "bolag")
KEEP_DAYS = 370


def sibling_classes(isins):
    """Bolagets andra aktieslag (ur site/data/bolag/<ISIN>.json), så att en flaggning i A-aktien syns på B-aktiens sida."""
    out = {}
    for i in sorted(isins):
        try:
            cl = json.load(open(os.path.join(BOLAG, i + ".json"), encoding="utf-8")).get("classes") or []
        except Exception:
            continue
        other = [c for c in cl if c != i]
        if other:
            out[i] = other
    return out
PAUSE = 1.0           # sekunder mellan anropen till FI
MAX_PER_RUN = 600     # högst så här många nummer per vanlig körning


def fetch(url, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read().decode("utf-8", "replace")
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(5 * (i + 1))


def cells(page):
    page = re.sub(r"(?s)<script.*?</script>", "", page)
    out = []
    for td in re.findall(r"(?s)<t[dh][^>]*>(.*?)</t[dh]>", page):
        t = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", td))).replace("\xa0", " ").strip()
        if t:
            out.append(t)
    return out


def num(s):
    """"21 710 327" -> 21710327, "4,99716 %" -> 4.99716"""
    if s is None:
        return None
    s = s.replace("%", "").replace(" ", "").replace(" ", "").replace(",", ".").strip()
    try:
        return float(s)
    except ValueError:
        return None


def after(c, label, start=0):
    """Cellen efter den första cellen med texten label (från position start)."""
    for i in range(start, len(c) - 1):
        if c[i] == label:
            return c[i + 1], i + 1
    return None, -1


def parse(fid, page):
    c = cells(page)
    if "Emittent" not in c or "Innehavare" not in c:
        return None
    issuer, _ = after(c, "Emittent")
    holder, _ = after(c, "Innehavare")
    instr = next((x for x in c if re.search(r"\b[A-Z]{2}[A-Z0-9]{9}\d\b", x) and x != "Instrument"), "")
    m = re.search(r"\b([A-Z]{2}[A-Z0-9]{9}\d)\b", instr)
    isin = m.group(1) if m else None
    reason, _ = after(c, "Skäl för flaggning")
    date, _ = after(c, "Datum")
    thr, _ = after(c, "Gränsvärde för antal rösträtter")
    if thr is None:
        thr, _ = after(c, "Gränsvärde för antal aktier")
    _, pos = after(c, "Före transaktionen")
    before_votes = None
    if pos >= 0:
        v, _ = after(c, "Antal rösträtter", pos)
        before_votes = num(v)
    _, pos_t = after(c, "TOTALT")
    total_pct = total_cnt = None
    if pos_t >= 0:
        total_pct = num(c[pos_t])
        total_cnt = num(c[pos_t + 1]) if pos_t + 1 < len(c) else None
    # Koncernens samlade andel går före, när den finns (moderbolaget räknas ihop med dotterbolagen)
    grp, _ = after(c, "Andel av rösträtter")
    if grp is not None and num(grp) is not None:
        total_pct = num(grp)
    # Andelen genom aktier (första raden i fördelningen) och totalt, med finansiella instrument
    sh_pct = sh_cnt = None
    for i, x in enumerate(c):
        if x.startswith("Aktier, samt övriga instrument") and i + 2 < len(c):
            sh_pct, sh_cnt = num(c[i + 1]), num(c[i + 2])
            break
    pub, _ = after(c, "Publicerad")
    # Varje anmälan finns också som ett utkast utan publiceringsdatum (0001-01-01), som hoppas över
    if not pub or not re.match(r"(19|20)\d\d-\d\d-\d\d", pub):
        return None
    thr_v = num(thr)
    if not (isin and date and re.match(r"\d{4}-\d\d-\d\d$", date or "") and thr_v and total_pct is not None and issuer and holder):
        return None
    if not (0 <= total_pct <= 100 and 0 < thr_v <= 100) or (sh_pct is not None and not 0 <= sh_pct <= 100):
        return None
    # Vilket innehav passerade gränsvärdet? Aktierna om andelen före (räknad ur antalet) och efter ligger på var sin
    # sida om gränsen, annars det totala innehavet med instrument.
    crossed = None
    if sh_pct is not None and sh_cnt and before_votes is not None:
        before_pct = before_votes * sh_pct / sh_cnt if sh_pct else None
        if before_pct is not None and (before_pct - thr_v) * (sh_pct - thr_v) <= 0 and before_pct != sh_pct:
            crossed = sh_pct
    if crossed is None:
        crossed = total_pct
    up = crossed >= thr_v
    # Privatpersoner anges bara med födelsedatum (till exempel "198111")
    holder = holder.strip()
    if re.fullmatch(r"\d{4,8}", holder):
        holder = "Privatperson"
    return [fid, pub[:16], date, isin, issuer.strip(), holder, (reason or "").strip(), thr_v,
            round(crossed, 3), 1 if up else -1, round(total_pct, 3)]


def latest_id():
    rss = fetch(FC + "rss/rss.aspx")
    ids = [int(x) for x in re.findall(r"EditFlagging\.aspx\?id=(\d+)", rss)]
    return max(ids) if ids else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--back", type=int, default=0, help="läs så här många nummer bakåt från det lägsta lästa")
    ap.add_argument("--max", type=int, default=MAX_PER_RUN)
    args = ap.parse_args()

    state = {"rows": [], "hi": None, "lo": None}
    if os.path.exists(OUT):
        try:
            state.update(json.load(open(OUT, encoding="utf-8")))
        except Exception as e:
            print("flags.json kunde inte läsas, börjar om:", e)
    rows = {r[0]: r for r in state["rows"]}

    top = latest_id()
    if top is None:
        print("Hittade inga flaggningar i FI:s RSS-flöde")
        return 1
    hi, lo = state.get("hi"), state.get("lo")
    if hi is None:
        hi, lo = top - 1, top
    todo = list(range(hi + 1, top + 1))[: args.max]
    if args.back:
        todo += list(range(lo - 1, lo - 1 - args.back, -1))
    cutoff = (dt.date.today() - dt.timedelta(days=KEEP_DAYS)).isoformat()
    added = fails = 0
    for n, fid in enumerate(todo):
        try:
            r = parse(fid, fetch(FC + "EditFlagging.aspx?id=%d" % fid))
        except Exception as e:
            fails += 1
            print("  %d: %s" % (fid, e))
            if fails > 20:
                print("För många fel, avbryter")
                break
            continue
        if r:
            rows[fid] = r
            added += 1
        if fid > hi:
            hi = fid
        if fid < lo:
            lo = fid
        # Stoppa på publiceringsdatum: sena anmälningar kan ha ett gammalt transaktionsdatum
        if args.back and r and fid < hi and r[1][:10] < cutoff:
            print("  nådde", r[1][:10], "– klart bakåt")
            break
        if n % 100 == 99:
            print("  %d av %d nummer lästa, %d flaggningar" % (n + 1, len(todo), added))
        time.sleep(PAUSE)

    # Rättelser publiceras som nya anmälningar med samma innehåll: den senast publicerade gäller
    seen, keep = set(), []
    for r in sorted((r for r in rows.values() if r[2] >= cutoff), key=lambda r: (r[1], r[0]), reverse=True):
        key = (r[3], r[5], r[2], r[7], r[9])
        if key in seen:
            continue
        seen.add(key)
        keep.append(r)
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "hi": hi, "lo": lo,
           "cols": ["id", "publicerad", "datum", "isin", "emittent", "agare", "skal", "grans", "andel", "riktning", "totalt"],
           "rows": keep}
    out["classes"] = sibling_classes({r[3] for r in keep})
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    # De senaste två veckorna i en liten fil för startsidan
    recent = (dt.date.today() - dt.timedelta(days=14)).isoformat()
    lat = [r for r in keep if r[2] >= recent]
    latest = {"built": out["built"], "cols": out["cols"], "rows": lat,
              "classes": {k: v for k, v in out["classes"].items() if k in {r[3] for r in lat}}}
    with open(LATEST, "w", encoding="utf-8", newline="\n") as f:
        json.dump(latest, f, ensure_ascii=False, separators=(",", ":"))
    print("flags.json: %d flaggningar (%d nya), nummer %s–%s; %d de senaste 14 dagarna" % (len(keep), added, lo, hi, len(lat)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
