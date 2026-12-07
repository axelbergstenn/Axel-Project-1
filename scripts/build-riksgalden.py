#!/usr/bin/env python3
"""Statens upplåning: statsskulden (SCB, Riksgäldens officiella statistik), auktionerna av statspapper och statslåneräntan (Riksgälden).

Skriver site/data/riksgalden.json. Riksgälden visar bara de senaste auktionerna per slag på sin webbplats,
så historiken byggs upp här: auktioner som redan sparats behålls (två år bakåt).

    py scripts/build-riksgalden.py
"""
import datetime as dt
import html
import json
import os
import re
import sys
import time
import urllib.request

OUT = os.path.join(os.path.dirname(__file__), "..", "site", "data", "riksgalden.json")
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
RG = "https://www.riksgalden.se/sv/var-verksamhet/"
AUCTIONS = {
    "nominal": RG + "statens-upplaning/emissioner/senaste-auktionsresultat-for-statspapper/nominella-statspapper/",
    "real": RG + "statens-upplaning/emissioner/senaste-auktionsresultat-for-statspapper/realobligationer/",
    "tbill": RG + "statens-upplaning/emissioner/senaste-auktionsresultat-for-statspapper/statsskuldvaxlar/",
}
SLR = RG + "statslanerantan/statslanerantan-per-vecka/"
SCB = "https://api.scb.se/OV0104/v1/doris/sv/ssd/OE/OE0202/OE0202A/StatsskuldNy"
# Statsskuldens delar (SCB:s koder), i den ordning de visas
PARTS = [("SO", "Statsobligationer"), ("RSO", "Reala statsobligationer"), ("GO", "Gröna obligationer"),
         ("PO", "Obligationer i utländsk valuta"), ("SSVX", "Statsskuldväxlar"), ("LF", "Likviditetsförvaltning"),
         ("PREMIE", "Premieobligationer"), ("SPAR", "Riksgäldsspar")]
KEEP_DAYS = 730


def fetch(url, data=None):
    req = urllib.request.Request(url, data=data, headers={"User-Agent": UA, "Content-Type": "application/json"} if data else {"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read().decode("utf-8", "replace")


def text_of(page):
    t = re.sub(r"<script.*?</script>|<style.*?</style>", " ", page, flags=re.S)
    t = re.sub(r"<[^>]+>", " ", t)
    return html.unescape(re.sub(r"\s+", " ", t)).replace(" ", " ")


def num(s):
    s = (s or "").replace(" ", "").replace(" ", "").replace(",", ".")
    try:
        return float(s)
    except ValueError:
        return None


def field(block, label):
    m = re.search(re.escape(label) + r"\s*:\s*(.+?)(?=\s+[A-ZÅÄÖ][A-Za-zåäö/ %.]{2,40}\s*:|$)", block)
    return m.group(1).strip() if m else None


def rate_price(s):
    """'2,7340(97,235)' -> (2.734, 97.235)"""
    m = re.match(r"(-?[\d,]+)\s*\(([\d,]+)\)", s or "")
    return (num(m.group(1)), num(m.group(2))) if m else (None, None)


def auctions(kind, page):
    t = text_of(page)
    end = t.find("Dela gärna")
    t = t[: end if end > 0 else len(t)]
    out = []
    for block in re.split(r"(?=(?:Försäljning|Uppköp|Byte)\s+Auktionsdatum\s*:)", t)[1:]:
        date = field(block, "Auktionsdatum")
        isin = field(block, "ISINkod")
        if not date or not re.match(r"\d{4}-\d\d-\d\d$", date) or not isin or not re.match(r"SE\d{10}$", isin):
            continue
        avg = rate_price(field(block, "Snittränta") or field(block, "Tilldelad ränta"))
        row = {
            "kind": kind, "side": block.split()[0], "date": date, "isin": isin, "loan": field(block, "Lån"),
            "coupon": num(field(block, "Kupong %")), "maturity": field(block, "Förfall"),
            "volume": num(field(block, "Auktions/uppköpsvolym")), "bids": num(field(block, "Total budvolym")),
            "cover": num(field(block, "Teckningskvot")), "rate": avg[0], "price": avg[1],
        }
        # Rimlighetskontroll: teckningskvoten ska stämma med budvolym / volym
        if row["volume"] and row["bids"] and row["cover"] and abs(row["bids"] / row["volume"] - row["cover"]) > 0.02:
            print("  teckningskvoten stämmer inte, hoppar över", kind, date, isin)
            continue
        if row["rate"] is None or row["volume"] is None:
            continue
        out.append(row)
    return out


def slr(page):
    m = re.search(r"<table.*?</table>", page, re.S)
    if not m:
        return []
    rows = []
    for tr in re.findall(r"<tr.*?</tr>", m.group(0), re.S):
        c = [html.unescape(re.sub(r"<[^>]+>", "", x)).strip() for x in re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", tr, re.S)]
        if len(c) >= 2 and re.match(r"\d{4}-\d\d-\d\d$", c[0]) and num(c[1]) is not None:
            rows.append([c[0], num(c[1])])
    return sorted(rows)


def statsskuld():
    q = {"query": [{"code": "Marknad", "selection": {"filter": "item", "values": ["SSTot"] + [p[0] for p in PARTS]}}],
         "response": {"format": "json"}}
    d = json.loads(fetch(SCB, json.dumps(q).encode("utf-8")))
    by = {}
    for r in d["data"]:
        code, t = r["key"][0], r["key"][1]
        v = num(r["values"][0])
        if v is not None:
            by.setdefault(t, {})[code] = v
    times = sorted(by)
    total = [[t, round(by[t]["SSTot"] / 1000, 1)] for t in times if "SSTot" in by[t]]  # mdkr
    last = times[-1]
    parts = [[name, round(by[last].get(code, 0) / 1000, 1)] for code, name in PARTS if by[last].get(code)]
    # Rimlighetskontroll: delarna ska tillsammans ligga nära totalen (valutaeffekter på derivat räknas inte med)
    s = sum(p[1] for p in parts)
    if not (0.85 < s / total[-1][1] < 1.15):
        raise ValueError("statsskuldens delar summerar till %.0f av %.0f" % (s, total[-1][1]))
    return {"time": last, "total": total, "parts": parts}


def main():
    old = {}
    if os.path.exists(OUT):
        try:
            old = json.load(open(OUT, encoding="utf-8"))
        except Exception as e:
            print("riksgalden.json kunde inte läsas:", e)
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M")}
    try:
        out["debt"] = statsskuld()
        print("statsskulden:", out["debt"]["time"], out["debt"]["total"][-1][1], "mdkr")
    except Exception as e:
        print("statsskulden från SCB misslyckades:", e)
        if old.get("debt"):
            out["debt"] = old["debt"]

    keep = {(a["kind"], a["date"], a["isin"], a["side"]): a for a in old.get("auctions", [])}
    for kind, url in AUCTIONS.items():
        try:
            got = auctions(kind, fetch(url))
            print("auktioner", kind, len(got))
            for a in got:
                keep[(a["kind"], a["date"], a["isin"], a["side"])] = a
        except Exception as e:
            print("auktioner", kind, "misslyckades:", e)
        time.sleep(2)  # Riksgäldens robots.txt: Crawl-delay 2
    cutoff = (dt.date.today() - dt.timedelta(days=KEEP_DAYS)).isoformat()
    out["auctions"] = sorted((a for a in keep.values() if a["date"] >= cutoff), key=lambda a: (a["date"], a["kind"], a["maturity"] or ""), reverse=True)

    try:
        rows = slr(fetch(SLR))
        merged = {r[0]: r for r in old.get("slr", [])}
        merged.update({r[0]: r for r in rows})
        out["slr"] = sorted(merged.values())[-260:]
        print("statslåneräntan:", len(rows), "veckor, senast", rows[-1] if rows else None)
    except Exception as e:
        print("statslåneräntan misslyckades:", e)
        if old.get("slr"):
            out["slr"] = old["slr"]

    if not (out.get("debt") or out["auctions"] or out.get("slr")):
        print("Ingen data alls, skriver inte filen")
        return 1
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
