#!/usr/bin/env python3
"""Tysk vindkraft som dygnsmedel i MW (land + hav) till viz/data/vind-de.csv.

Källa: Energy-Charts public_power?country=de (SMARD/Bundesnetzagentur, CC BY 4.0),
ingen API-nyckel. Används av nivåbrotten i export-granser.sh.

Energy-Charts rate-limitar hårt. Därför tas redan publicerade dygn ur
granser-data.js (raden z = "DE" i brott) och bara de senaste två veckorna före
sista publicerade dygnet och framåt hämtas om. År med luckor (en tidigare hämtning
som fallerade) hämtas om i sin helhet, liksom allt från 2024 om raden saknas.

  python3 viz/vind_de_build.py viz/data/vind-de.csv docs/data/granser-data.js

Exit 1 bara om det varken finns hämtad eller publicerad data.
"""
import datetime as dt
import json
import re
import sys
from collections import defaultdict
from zoneinfo import ZoneInfo

from forbrukning_build import hamta

START = dt.date(2024, 1, 1)
OMTAG = dt.timedelta(days=14)
TZ = ZoneInfo("Europe/Berlin")


def las_publicerad(path):
    """{dygn: MW} ur den publicerade filen, tomt om raden saknas."""
    try:
        text = open(path, encoding="utf-8").read()
        rader = json.loads(re.search(r"\bbrott: (\[.*\])\s*\};?\s*$", text, re.S).group(1))
        de = next(r for r in rader if r["z"] == "DE")
        return {START + dt.timedelta(days=o): mw for o, mw in zip(de["doff"], de["m"], strict=True)}
    except (OSError, AttributeError, StopIteration, KeyError, ValueError):
        return {}


def dygnsmedel(svar):
    """{dygn: MW} för dygn med minst 23 timmars data (sommartid ger 23)."""
    ts = svar["unix_seconds"]
    serier = {p["name"]: p["data"] for p in svar["production_types"]}
    per_dygn = defaultdict(list)
    for t, land, hav in zip(ts, serier["Wind onshore"], serier["Wind offshore"], strict=True):
        if land is not None and hav is not None:
            per_dygn[dt.datetime.fromtimestamp(t, TZ).date()].append(land + hav)
    per_timme = 3600 / (ts[1] - ts[0])
    return {d: sum(v) / len(v) for d, v in per_dygn.items() if len(v) >= 23 * per_timme}


def hamta_period(fran, till):
    raw = hamta(f"https://api.energy-charts.info/public_power?country=de&start={fran}&end={till}")
    try:
        return dygnsmedel(json.loads(raw)) if raw else {}
    except (KeyError, IndexError, ValueError) as e:
        print(f"  oväntat svar från Energy-Charts {fran}-{till}: {e!r}", file=sys.stderr)
        return {}


def hamta_fran(ar, dygn):
    """Första dygnet att hämta för året, None om det publicerade räcker."""
    if not dygn:
        return dt.date(ar, 1, 1)
    grans = max(dygn) - OMTAG
    start, slut = dt.date(ar, 1, 1), min(grans, dt.date(ar, 12, 31))
    vantat = (slut - start).days + 1
    # Enstaka saknade dygn hos källan ska inte ge en helårshämtning varje dag.
    if sum(start <= d <= slut for d in dygn) < 0.97 * vantat:
        return start
    return max(grans, start) if grans.year <= ar else None


def main(ut, publicerad):
    idag = dt.datetime.now(TZ).date()
    dygn = las_publicerad(publicerad)
    # Ett anrop per kalenderår: ett år kvartsdata är redan ett stort svar.
    publicerat = dict(dygn)
    for ar in range(START.year, idag.year + 1):
        if fran := hamta_fran(ar, publicerat):
            print(f"  Energy-Charts {ar}: hämtar från {fran}")
            dygn |= hamta_period(fran, min(idag, dt.date(ar, 12, 31)))
    if not dygn:
        sys.exit("ingen tysk vinddata")
    with open(ut, "w", encoding="utf-8") as f:
        f.write("dag,mw\n")
        f.writelines(f"{d},{mw:.0f}\n" for d, mw in sorted(dygn.items()) if d >= START and d < idag)
    print(f"skrev {ut} ({len(dygn)} dygn)")


if __name__ == "__main__":
    main(*sys.argv[1:3])
