#!/usr/bin/env python3
"""Insynshandel i Finland: ledningens och styrelsens köp och sälj av aktier i det egna bolaget.

    py scripts/build-fi-insider.py [--max N] [--days N]

Källa: Nasdaqs nyhetsflöde (api.news.eu.nasdaq.com), kategorin Managers' Transactions på huvudmarknaden i Helsingfors.
Finska bolag publicerar anmälan (EU:s marknadsmissbruksförordning, artikel 19) i en gemensam mall i meddelandets text:
person, ställning, ISIN, typ av affär, varje delaffär och det sammanräknade antalet och snittpriset.

Danska och norska bolag bifogar anmälan som PDF i många olika utformningar, så de går inte att läsa tillförlitligt och
tas inte med.

Bara köp och sälj av aktier räknas (inte optioner, tilldelningar, gåvor, lån eller överföringar), och bara när
delaffärerna summerar till det sammanräknade antalet och snittpriset och kursen stämmer med aktiens kurs i FI:s
kvartal (omräknad från euro). Köp och sälj av samma antal till samma kurs mellan närstående samma dag är en
överföring och tas bort. Hellre inget än fel.

Läget: data/fi-insider-state.json (committat). Ut: site/data/insider-fi.json (gitignorerad):
  {built, from, complete, cols, rows: [[publicerad, affärsdag, isin, person, roll, "B"|"S", antal, kurs, valuta, belopp, url]]}
"""
import argparse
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
DATA = os.path.join(ROOT, "site", "data")
STATE = os.path.join(ROOT, "data", "fi-insider-state.json")
OUT = os.path.join(DATA, "insider-fi.json")
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
TODAY = dt.date.today()
PARSER = 1  # höj för att läsa om alla anmälningar

BUY_WORDS = r"\b(purchase|acquisition|buy)\b"
SELL_WORDS = r"\b(sale|disposal|sell)\b"
# Affärer som inte är köp eller sälj på marknaden
OTHER_WORDS = (r"option|exercise|warrant|grant|award|allot|vest|incentive|share[- ]based|program|subscription|"
               r"gift|inherit|pledge|loan|lending|swap|transfer|conversion|dividend|bonus|matching|merger|redemption")


def fetch(url, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read().decode("utf-8", "replace")
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(3 + 5 * i)
        finally:
            time.sleep(0.6)


def num(s, integer=False):
    """Mallen skriver "22,044" (tusental) och "17.71" (decimal). Antal är alltid heltal."""
    s = s.strip().replace(" ", "").replace(" ", "")
    if integer:
        return float(s.replace(",", "")) if re.fullmatch(r"\d{1,3}(,\d{3})*|\d+", s) else None
    if re.fullmatch(r"\d{1,3}(,\d{3})*(\.\d+)?|\d+(\.\d+)?", s):
        return float(s.replace(",", ""))
    return None


NUM = r"([\d][\d,.  ]*\d|\d)"


def kind_of(nature):
    t = nature.lower()
    if re.search(OTHER_WORDS, t):
        return None
    b, s = re.search(BUY_WORDS, t), re.search(SELL_WORDS, t)
    return "B" if b and not s else "S" if s and not b else None


def parse(text):
    """Ett eller flera block med Transaction date, ISIN, Nature of transaction, delaffärer och summa."""
    if "Transaction date:" not in text:
        return [], "ingen mall"
    head = text.split("Transaction date:", 1)[0]
    if re.search(r"Notification type:\s*AMENDMENT", head):
        amend = True
    else:
        amend = False
    names = re.findall(r"Name:\s*(.+)", head)
    roles = re.findall(r"Position:\s*(.+)", head)
    ref = re.search(r"Reference number:\s*(\S+)", head)
    if not names:
        return [], "inget namn"
    who = names[0].strip()
    role = roles[0].strip() if roles else ""
    if len(names) > 1 and "closely associated" in role.lower():
        role = "Närstående till %s%s" % (names[1].strip(), (", " + roles[1].strip().lower()) if len(roles) > 1 else "")
    out, why = [], "ingen affär"
    for blk in text.split("Transaction date:")[1:]:
        date = re.match(r"\s*(\d{4}-\d\d-\d\d)", blk)
        isin = re.search(r"ISIN:\s*([A-Z]{2}[A-Z0-9]{9}\d)", blk)
        inst = re.search(r"Instrument type:\s*(.+)", blk)
        nat = re.search(r"Nature of transaction:\s*(.+)", blk)
        agg = re.search(r"Aggregated transactions.*?Volume:\s*" + NUM + r"\s*Volume weighted average price:\s*" + NUM + r"\s*([A-Z]{3})", blk, re.S)
        if not (date and isin and inst and nat and agg):
            why = "fält saknas"
            continue
        if inst.group(1).strip().upper() != "SHARE":
            why = "inte aktie"
            continue
        k = kind_of(nat.group(1))
        if not k:
            why = "annan affär: " + nat.group(1).strip()[:40]
            continue
        v, p = num(agg.group(1), True), num(agg.group(2))
        details = re.findall(r"\(\d+\):\s*Volume:\s*" + NUM + r"\s*Unit price:\s*" + NUM, blk.split("Aggregated transactions")[0])
        if not v or not p or not details:
            why = "tal saknas"
            continue
        dv = [(num(a, True), num(b)) for a, b in details]
        if any(x is None or y is None for x, y in dv):
            why = "delaffär oläslig"
            continue
        tv = sum(x for x, _ in dv)
        tx = sum(x * y for x, y in dv)
        # Delaffärerna ska ge samma antal och samma snittpris som summeringen
        if abs(tv - v) > 0.5 or abs(tx / tv - p) > 0.005 * p + 0.0051:
            why = "summan stämmer inte"
            continue
        out.append([date.group(1), isin.group(1), who, role, k, v, p, agg.group(3), round(v * p, 2)])
    return out, ("rättelse" if amend else "") + (ref.group(1) if ref else "") if out else why


def fi_prices():
    """ISIN -> kurs i kronor vid de två senaste kvartalsslutens (FI), och euron i kronor samma dagar (Riksbanken)."""
    idx = json.load(open(os.path.join(DATA, "index.json"), encoding="utf-8"))["quarters"][:2]
    macro = json.load(open(os.path.join(DATA, "macro.json"), encoding="utf-8"))
    eur = macro["fx"]["eur"]["points"]
    out = {}
    for q in idx:
        p = os.path.join(DATA, q["id"] + "-world.json")
        if not os.path.exists(p):
            continue
        d = json.load(open(p, encoding="utf-8"))
        day = d["meta"]["curr"]
        rate = [v for t, v in eur if t <= day]
        if not rate:
            continue
        for s in d["stocks"]:
            if s[0].startswith("FI") and s[3]:
                out.setdefault(s[0], float(s[3]) / rate[-1])
    return out


def market_list(since):
    out, start = [], 0
    while True:
        q = {"type": "json", "showAttachments": "false", "showCnsSpecific": "true", "showCompany": "true", "countResults": "false",
             "freeText": "", "market": "Main Market, Helsinki", "cnscategory": "Managers' Transactions", "limit": "100",
             "start": str(start), "dir": "DESC", "dateMask": "yyyy-MM-dd HH:mm:ss"}
        d = json.loads(fetch("https://api.news.eu.nasdaq.com/news/query.action?" + urllib.parse.urlencode(q)))
        items = (d.get("results") or {}).get("item") or []
        out += [it for it in items if it["published"][:10] >= since and it.get("language") == "en"]
        if not items or items[-1]["published"][:10] < since or start > 8000:
            return out
        start += 100


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--max", type=int, default=400, help="högst så många anmälningar per körning")
    ap.add_argument("--days", type=int, default=120)
    args = ap.parse_args()
    state = {"parser": PARSER, "done": {}}
    if os.path.exists(STATE):
        try:
            state = json.load(open(STATE, encoding="utf-8"))
        except Exception as e:
            print("Läget kunde inte läsas, börjar om:", e)
    if state.get("parser") != PARSER:
        state = {"parser": PARSER, "done": {}}
    done = state["done"]
    since = (TODAY - dt.timedelta(days=args.days)).isoformat()

    items = market_list(since)
    todo = sorted((it for it in items if str(it["disclosureId"]) not in done), key=lambda it: it["published"], reverse=True)
    print("%d anmälningar senaste %d dagarna, %d nya, läser högst %d" % (len(items), args.days, len(todo), args.max))
    fails = 0
    for n, it in enumerate(todo[: args.max]):
        try:
            s = fetch(it["messageUrl"])
            t = re.sub(r"<script.*?</script>|<style.*?</style>", "", s, flags=re.S)
            t = html.unescape(re.sub(r"<br\s*/?>|</p>|</div>|</li>", "\n", t))
            rows, why = parse(re.sub(r"<[^>]+>", "", t))
            done[str(it["disclosureId"])] = {"pub": it["published"][:16], "url": it["messageUrl"], "rows": rows, "why": why}
        except Exception as e:
            fails += 1
            print("  ", it["disclosureId"], e)
            if fails > 25:
                print("För många fel, avbryter")
                break
        if n % 100 == 99:
            print("  %d lästa" % (n + 1))

    for k in [k for k, v in done.items() if v["pub"][:10] < since]:
        del done[k]
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE, "w", encoding="utf-8", newline="\n") as f:
        json.dump(state, f, ensure_ascii=False, separators=(",", ":"))

    px = fi_prices()
    rows, seen, bad_px, no_px = [], {}, 0, 0
    # En rättelse (Notification type: AMENDMENT) ersätter tidigare anmälan med samma referensnummer
    by_ref = {}
    for k, v in sorted(done.items(), key=lambda kv: kv[1]["pub"]):
        ref = (v.get("why") or "").replace("rättelse", "")
        if v["rows"] and ref:
            by_ref[ref] = k
    for k, v in done.items():
        ref = (v.get("why") or "").replace("rättelse", "")
        if not v["rows"] or (ref and by_ref.get(ref) != k):
            continue
        for r in v["rows"]:
            ref_px = px.get(r[1])
            if ref_px is None:
                no_px += 1
                continue
            # Kursen i euro mot kvartalets kurs: fel med en faktor tusen (decimaltecken) fångas, kursrörelser inte
            if r[7] != "EUR" or not 0.33 < r[6] / ref_px < 3:
                bad_px += 1
                continue
            same = (r[1], r[0], r[4], r[5], r[6], r[2])
            if same in seen:
                continue
            seen[same] = 1
            rows.append([v["pub"][:10], r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], v["url"]])
    # Köp och sälj av samma antal till samma kurs samma dag är en överföring mellan närstående: båda tas bort
    pair = {}
    for r in rows:
        pair.setdefault((r[2], r[1], r[6], r[7]), set()).add(r[5])
    rows = [r for r in rows if len(pair[(r[2], r[1], r[6], r[7])]) == 1]
    # Samma persons köp (eller sälj) samma dag på flera handelsplatser blir en rad med snittkurs
    merged = {}
    for r in rows:
        k = (r[2], r[1], r[3], r[5], r[8])
        if k in merged:
            m = merged[k]
            m[6] += r[6]
            m[9] = round(m[9] + r[9], 2)
            m[7] = round(m[9] / m[6], 4)
            m[0] = max(m[0], r[0])
        else:
            merged[k] = list(r)
    rows = list(merged.values())
    rows.sort(key=lambda r: (r[0], r[1]), reverse=True)
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M"), "from": since, "complete": len(todo) <= args.max,
           "cols": ["publicerad", "affarsdag", "isin", "person", "roll", "typ", "antal", "kurs", "valuta", "belopp", "url"], "rows": rows}
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    parsed = sum(1 for v in done.values() if v["rows"])
    print("Insyn i Finland: %d affärer i bolag på sajten, ur %d av %d anmälningar (%d utan kurs hos FI, %d med orimlig kurs)" %
          (len(rows), parsed, len(done), no_px, bad_px))
    return 0


if __name__ == "__main__":
    sys.exit(main())
