#!/usr/bin/env python3
"""Inflationen och kronan, till sidan Räntor.

Inflationen: KPIF, KPIF exklusive energi och KPI, årsförändring per månad, ur SCB:s prisstatistik (PxWeb, PR0101).
Riksbankens mål är att KPIF ska öka med 2 procent per år.
Kronan: kronindex KIX (Konjunkturinstitutet, via Riksbanken) och kursen mot euro och dollar, ur Riksbankens
öppna API (SWEA). En punkt per vecka för diagrammen, plus den senaste noteringen.

Skriver site/data/macro.json (committad). Går en källa inte att nå behålls den förra datan för just den delen.

    py scripts/build-macro.py
"""
import datetime as dt
import json
import os
import sys
import time
import urllib.error
import urllib.request

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "site", "data", "macro.json")
UA = "Fondinsyn/1.0 (https://www.fondinsyn.se)"
SCB = "https://api.scb.se/OV0104/v1/doris/sv/ssd/PR/PR0101/"
# (nyckel, tabell, innehållskod, namn)
CPI = [("kpif", "PR0101G/KPIF2020", "000007ZM", "KPIF"),
       ("kpifxe", "PR0101J/KPIFXE2020", "000007ZV", "KPIF exkl. energi"),
       ("kpi", "PR0101A/KPI2020M", "00000804", "KPI")]
CPI_FROM = "1995M01"
FX = [("kix", "SEKKIX92", "Kronindex (KIX)"), ("eur", "SEKEURPMI", "Euro"), ("usd", "SEKUSDPMI", "Dollar")]
FX_YEARS = 20


def fetch(url, data=None, tries=4):
    for i in range(tries):
        try:
            headers = {"User-Agent": UA}
            if data:
                headers["Content-Type"] = "application/json"
            req = urllib.request.Request(url, data=data, headers=headers)
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read().decode("utf-8")
        except urllib.error.HTTPError as e:
            if i == tries - 1:
                raise
            # Riksbanken och SCB begränsar antalet anrop per minut
            time.sleep(65 if e.code == 429 else 5 * (i + 1))
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(5 * (i + 1))


def cpi():
    out = {}
    for key, table, code, label in CPI:
        q = {"query": [{"code": "ContentsCode", "selection": {"filter": "item", "values": [code]}}], "response": {"format": "json"}}
        d = json.loads(fetch(SCB + table, json.dumps(q).encode("utf-8")))
        pts = []
        for r in d["data"]:
            t = r["key"][-1]
            v = r["values"][0]
            if t >= CPI_FROM and v not in ("..", "", None):
                pts.append([t, round(float(v), 1)])
        pts.sort()
        if len(pts) < 100:
            raise RuntimeError("för få månader för " + label)
        # Rimlighetskontroll: årsförändringen ska ligga mellan -5 och 15 procent
        if any(not -5 < p[1] < 15 for p in pts[-24:]):
            raise RuntimeError("orimligt värde i " + label)
        out[key] = {"label": label, "points": pts}
        time.sleep(1)
    return out


def fx():
    out = {}
    start = (dt.date.today() - dt.timedelta(days=365 * FX_YEARS + 14)).isoformat()
    end = dt.date.today().isoformat()
    for key, sid, label in FX:
        obs = json.loads(fetch("https://api.riksbank.se/swea/v1/Observations/%s/%s/%s" % (sid, start, end)))
        obs = sorted((o["date"], float(o["value"])) for o in obs if o.get("value") is not None)
        if len(obs) < 200:
            raise RuntimeError("för få noteringar för " + label)
        # Veckans sista notering
        weekly, last_week = [], None
        for k, (d, v) in enumerate(obs):
            day = dt.date.fromisoformat(d)
            wk = (day - dt.timedelta(days=day.weekday())).isoformat()
            nxt = None
            if k + 1 < len(obs):
                d2 = dt.date.fromisoformat(obs[k + 1][0])
                nxt = (d2 - dt.timedelta(days=d2.weekday())).isoformat()
            if wk != nxt:
                weekly.append([d, round(v, 4)])
        out[key] = {"label": label, "points": weekly, "last": [obs[-1][0], round(obs[-1][1], 4)]}
        time.sleep(15)  # Riksbanken tillåter bara några anrop per minut utan nyckel
    return out


def main():
    old = {}
    if os.path.exists(OUT):
        try:
            old = json.load(open(OUT, encoding="utf-8"))
        except Exception as e:
            print("macro.json kunde inte läsas:", e)
    out = {"built": dt.datetime.now().strftime("%Y-%m-%d %H:%M")}
    for key, fn, name in (("cpi", cpi, "inflationen från SCB"), ("fx", fx, "kronan från Riksbanken")):
        try:
            out[key] = fn()
            out[key + "Built"] = out["built"]
            print(name + ":", ", ".join("%s %s" % (v["label"], v["points"][-1]) for v in out[key].values()))
        except Exception as e:
            print(name, "misslyckades:", e)
            if old.get(key):
                out[key] = old[key]
                out[key + "Built"] = old.get(key + "Built", old.get("built"))
    if not (out.get("cpi") or out.get("fx")):
        print("Ingen data alls, skriver inte filen")
        return 1
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
