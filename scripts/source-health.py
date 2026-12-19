#!/usr/bin/env python3
"""Hälsokoll för de nya källorna: kontrollerar att filen som steget skrev finns, är läsbar och inte är för gammal.

    python3 scripts/source-health.py <källa> <hälsokollen.json>

Källor: flags (FI:s flaggningar), owners (SCB och Euroclear), us-insider (Form 4), 13f (storförvaltarna),
riksgalden (statsskulden, auktionerna och statslåneräntan), us-owners (13D och 13G), macro (inflationen och kronan),
nordic-shorts (blankningen i Norden), fi-insider (insynshandeln i Finland), cash (fondernas kassa)
och index-changes (indexändringarna). Skriver {"problems": [...]} som scripts/company-alarm.sh läser.
Gränserna är generösa: larmet ska betyda att något verkligen har slutat fungera, inte att en källa är sen en dag.
"""
import json
import os
import sys
from datetime import date, datetime, timedelta

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TODAY = date.today()


def load(name):
    path = os.path.join(ROOT, "site", "data", name)
    if not os.path.exists(path):
        raise RuntimeError("%s saknas" % name)
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def day(text):
    return datetime.strptime(text[:10], "%Y-%m-%d").date()


def old(d, days):
    return (TODAY - d).days > days


def month_end(text):
    """'2026M10' eller '2026Q3' -> sista dagen i perioden."""
    y = int(text[:4])
    if "Q" in text:
        m = int(text[-1]) * 3
    else:
        m = int(text[5:7])
    first_next = date(y + (m == 12), m % 12 + 1, 1)
    return first_next - timedelta(days=1)


def built(d, name, problems, days=2):
    b = d.get("built")
    if not b:
        problems.append("%s saknar byggdatum" % name)
    elif old(day(b), days):
        problems.append("%s byggdes senast %s" % (name, b[:10]))


def check_flags():
    p = []
    d = load("flags.json")
    built(d, "flags.json", p)
    rows = d.get("rows") or []
    if not rows:
        p.append("flags.json har inga flaggningar")
    else:
        latest = max(r[1] for r in rows)
        # FI publicerar flaggningar nästan varje vardag; en vecka utan någon betyder att hämtningen står still
        if old(day(latest), 7):
            p.append("Senaste flaggningen publicerades %s (läget hi = %s)" % (latest[:10], d.get("hi")))
    return p


def check_owners():
    p = []
    d = load("owners.json")
    built(d, "owners.json", p, days=3)
    times = (d.get("scb") or {}).get("times") or []
    if not times:
        p.append("SCB:s ägarstatistik saknas i owners.json")
    elif old(month_end(times[-1]), 400):
        # SCB publicerar halvårsvis med några månaders fördröjning
        p.append("SCB:s ägarstatistik är från %s" % times[-1])
    reports = (d.get("euroclear") or {}).get("reports") or []
    if not reports:
        p.append("Euroclears kvartalsstatistik saknas i owners.json")
    else:
        q = max(r.get("q", "") for r in reports)
        # Euroclear släpper statistiken några veckor efter kvartalet
        if not q or old(month_end(q), 200):
            p.append("Euroclears senaste kvartalsstatistik är från %s" % (q or "okänt kvartal"))
    return p


def check_us_insider():
    p = []
    d = load("us-insider.json")
    built(d, "us-insider.json", p)
    rows = d.get("rows") or []
    if not rows:
        p.append("us-insider.json har inga affärer")
    else:
        latest = max(r[0] for r in rows)
        if old(day(latest), 6):
            p.append("Senaste anmälan till SEC är från %s" % latest)
    if d.get("complete") is False:
        p.append("Bakåtläsningen av Form 4 är inte klar (complete = false)")
    return p


def check_13f():
    p = []
    d = load("13f.json")
    built(d, "13f.json", p)
    managers = d.get("managers") or []
    if len(managers) < 10:
        p.append("13f.json har bara %d förvaltare" % len(managers))
    for m in managers:
        # 13F lämnas senast 45 dagar efter kvartalet; 200 dagar betyder att minst en rapport har missats
        if not m.get("period") or old(day(m["period"]), 200):
            p.append("%s: senaste 13F gäller %s" % (m.get("name", m.get("id")), m.get("period") or "okänd period"))
    return p


def check_riksgalden():
    p = []
    d = load("riksgalden.json")
    built(d, "riksgalden.json", p)
    debt = d.get("debt") or {}
    if not debt.get("time"):
        p.append("Statsskulden saknas i riksgalden.json")
    elif old(month_end(debt["time"]), 120):
        p.append("Statsskulden från SCB gäller %s" % debt["time"])
    auctions = d.get("auctions") or []
    if not auctions:
        p.append("Inga auktioner i riksgalden.json")
    else:
        latest = max(a["date"] for a in auctions)
        # Riksgälden auktionerar varje vecka utom kring jul och på sommaren
        if old(day(latest), 35):
            p.append("Senaste auktionen är från %s" % latest)
    slr = d.get("slr") or []
    if not slr:
        p.append("Statslåneräntan saknas i riksgalden.json")
    elif old(day(slr[-1][0]), 21):
        p.append("Statslåneräntan gäller %s" % slr[-1][0])
    return p


def check_us_owners():
    p = []
    d = load("us-owners.json")
    built(d, "us-owners.json", p)
    recent = d.get("recent") or []
    if not recent:
        p.append("us-owners.json har inga anmälningar")
    else:
        latest = max(r[0] for r in recent)
        # 13D och 13G kommer varje vecka för de stora bolagen
        if old(day(latest), 14):
            p.append("Senaste 13D eller 13G är från %s" % latest)
    return p


def check_macro():
    p = []
    d = load("macro.json")
    cpi = (d.get("cpi") or {}).get("kpif")
    if not cpi or not cpi.get("points"):
        p.append("KPIF saknas i macro.json")
    elif old(month_end(cpi["points"][-1][0]), 75):
        # SCB publicerar KPIF ungefär två veckor efter månaden
        p.append("KPIF gäller %s" % cpi["points"][-1][0])
    for k in ("kix", "eur", "usd"):
        s = (d.get("fx") or {}).get(k)
        if not s or not s.get("last"):
            p.append("%s saknas i macro.json" % k.upper())
        elif old(day(s["last"][0]), 10):
            p.append("%s gäller %s" % (k.upper(), s["last"][0]))
    return p


def check_nordic_shorts():
    p = []
    d = load("shorts-nordic.json")
    built(d, "shorts-nordic.json", p)
    names = {"no": "Norge", "dk": "Danmark", "fi": "Finland"}
    for cc, n in names.items():
        c = (d.get("countries") or {}).get(cc)
        if not c or not c.get("aggregate"):
            p.append("Blankningen i %s saknas" % n)
        elif old(day(c["built"][:10]), 4):
            p.append("Blankningen i %s hämtades senast %s" % (n, c["built"]))
    return p


def check_fi_insider():
    p = []
    d = load("insider-fi.json")
    built(d, "insider-fi.json", p)
    if not d.get("rows"):
        p.append("Inga affärer i insider-fi.json")
    elif old(day(d["rows"][0][0]), 21):
        p.append("Senaste insynsaffären i Finland publicerades %s" % d["rows"][0][0])
    return p


def check_cash():
    p = []
    d = load("cash.json")
    qs = d.get("quarters") or []
    if len(qs) < 8:
        p.append("cash.json har bara %d kvartal" % len(qs))
    # Kassan ska finnas för samma kvartal som fondinnehaven (filen skrivs bara om när siffrorna ändras)
    latest = load("index.json")["quarters"][0]["id"]
    if qs and qs[-1]["q"] < latest:
        p.append("Kassan finns bara till %s men fondinnehaven till %s" % (qs[-1]["q"], latest))
    if not (d.get("latest") or {}).get("funds"):
        p.append("cash.json saknar fonderna för senaste kvartalet")
    return p


def check_index_changes():
    p = []
    d = load("index-changes.json")
    built(d, "index-changes.json", p)
    reviews = d.get("reviews") or []
    if not reviews:
        p.append("index-changes.json har inga indexöversyner")
    # Nasdaq meddelar översynerna i slutet av maj och november; tio dagar in i juni och december ska båda finnas
    for m in (6, 12):
        if TODAY.month == m and TODAY.day >= 10 or TODAY.month == m + 1:
            want = "%d-%02d" % (TODAY.year, m)
            for ix in ("OMXS30", "OMXSB"):
                if not any(r["index"] == ix and r["effective"][:7] == want for r in reviews):
                    p.append("Översynen av %s som gäller från %s saknas" % (ix, want))
    return p


CHECKS = {
    "flags": check_flags,
    "owners": check_owners,
    "us-insider": check_us_insider,
    "13f": check_13f,
    "riksgalden": check_riksgalden,
    "us-owners": check_us_owners,
    "macro": check_macro,
    "nordic-shorts": check_nordic_shorts,
    "fi-insider": check_fi_insider,
    "cash": check_cash,
    "index-changes": check_index_changes,
}


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in CHECKS:
        print("användning: source-health.py {%s} <hälsokollen.json>" % ",".join(CHECKS))
        return 2
    try:
        problems = CHECKS[sys.argv[1]]()
    except Exception as e:
        problems = ["Filen gick inte att läsa: %s" % e]
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        json.dump({"problems": problems}, f, ensure_ascii=False)
    print("\n".join(problems) or "Inga problem.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
