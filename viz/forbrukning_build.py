#!/usr/bin/env python3
"""Bygger viz/data/forbrukning-data.js för forbrukning.html.

Två öppna källor utan API-nyckel:
  * SCB, tabell ElEO (EN0108A): elanvändning per elområde och sektor, GWh per
    månad från 2021-01. SCB kallar siffrorna per elområde modellbaserade.
  * Energy-Charts public_power?country=de, serien "Load": tysk nätlast
    (SMARD/Bundesnetzagentur, CC BY 4.0), summerad till TWh per månad.

Energy-Charts rate-limitar hårt och ett år kvartsdata är stort. Därför hämtas
bara innevarande och föregående år; äldre månader tas ur den redan publicerade
filen (argument 2). Saknas den (första körningen) hämtas allt från 2019.

  python3 viz/forbrukning_build.py viz/data/forbrukning-data.js [docs/data/forbrukning-data.js]

Exit 0 även om en källa fallerar, så länge något användbart finns att skriva;
annars exit 1 och anroparen faller tillbaka på den publicerade filen.
"""
import datetime as dt
import json
import sys
import time
import urllib.request
from collections import defaultdict

UA = {"User-Agent": "elmix (github.com/oluies/elmix)"}
SCB_URL = "https://api.scb.se/OV0104/v1/doris/sv/ssd/EN/EN0108/EN0108A/ElEO"
SEKTORER = ["Användning", "MinUtvinn", "Bosts", "ElGasVärm", "JärnSpårBuss", "FörLuster"]
DE_FORSTA_AR = 2019


def hamta(url, data=None, forsok=4, vanta=20):
    for i in range(forsok):
        try:
            req = urllib.request.Request(url, data=data, headers={**UA, "Content-Type": "application/json"} if data else UA)
            return urllib.request.urlopen(req, timeout=300).read()
        except Exception as e:  # noqa: BLE001 - nätfel av alla slag ska ge omförsök
            print(f"  {url[:70]}...: {e} (försök {i + 1})", file=sys.stderr)
            time.sleep(vanta * (i + 1))
    return None


def scb():
    q = {"query": [
        {"code": "ProdAnv", "selection": {"filter": "item", "values": SEKTORER}},
        {"code": "Elomrade", "selection": {"filter": "item", "values": ["SE1", "SE2", "SE3", "SE4"]}},
    ], "response": {"format": "json"}}
    raw = hamta(SCB_URL, json.dumps(q).encode())
    if not raw:
        return None
    ut = defaultdict(dict)  # "SE4|Bosts" -> {"2021-01": GWh}
    for r in json.loads(raw)["data"]:
        sektor, zon, tid = r["key"]
        v = r["values"][0]
        if v in ("..", "-", ""):
            continue
        ut[f"{zon}|{sektor}"][f"{tid[:4]}-{tid[5:7]}"] = round(float(v), 1)
    return dict(ut)


def de_ar(ar, idag):
    slut = f"{ar}-12-31" if ar < idag.year else idag.isoformat()
    raw = hamta(f"https://api.energy-charts.info/public_power?country=de&start={ar}-01-01&end={slut}")
    if not raw:
        return None
    d = json.loads(raw)
    ts = d["unix_seconds"]
    load = next(p for p in d["production_types"] if p["name"] == "Load")["data"]
    steg = (ts[1] - ts[0]) / 3600
    cet = dt.timezone(dt.timedelta(hours=1))
    m = defaultdict(float)
    for t, v in zip(ts, load):
        if v is not None:
            m[dt.datetime.fromtimestamp(t, cet).strftime("%Y-%m")] += v * steg / 1e6
    return {k: round(v, 3) for k, v in m.items()}


def las_publicerad(path):
    try:
        t = open(path, encoding="utf-8").read()
        return json.loads(t[t.index("=") + 1:].strip().rstrip(";"))
    except Exception:  # noqa: BLE001 - saknas eller trasig: hämta allt
        return None


def main():
    out = sys.argv[1]
    tidigare = las_publicerad(sys.argv[2]) if len(sys.argv) > 2 else None
    idag = dt.date.today()

    se = scb()
    if se is None and tidigare:
        print("  SCB svarade inte - behåller publicerad SCB-data", file=sys.stderr)
        se = tidigare.get("se")

    de = dict((tidigare or {}).get("de", {}))
    forsta = idag.year - 1 if de else DE_FORSTA_AR
    for ar in range(forsta, idag.year + 1):
        r = de_ar(ar, idag)
        if r is None:
            print(f"  Energy-Charts {ar}: ingen data - behåller tidigare månader", file=sys.stderr)
        else:
            de = {k: v for k, v in de.items() if not k.startswith(f"{ar}-")}
            de.update(r)
            print(f"  Energy-Charts {ar}: {len(r)} månader", file=sys.stderr)
        time.sleep(20)
    # Innevarande månad är ofullständig - markeras i sidan, inte här.

    if not se and not de:
        print("FEL: varken SCB eller Energy-Charts gav data", file=sys.stderr)
        return 1
    payload = {"updated": idag.isoformat(), "de_aktuell_manad": idag.strftime("%Y-%m"),
               "se": se or {}, "de": dict(sorted(de.items()))}
    with open(out, "w", encoding="utf-8") as f:
        f.write("window.elmixForbrukning = ")
        json.dump(payload, f, ensure_ascii=False, separators=(",", ":"))
        f.write(";\n")
    print(f"skrev {out}: SCB {len(se or {})} serier, DE {len(de)} månader", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
