#!/usr/bin/env bash
# SE4: stoppad vindkraft mot 70-procentsregeln -> modell/se4-vind.html.
#
#   ./viz/export-se4-vind.sh
#
# Kräver SE4:s rådata för 2025 och 2026 i data/raw. Saknas den, hämta den
# (ENTSOE_API_KEY krävs för allt utom maxbex, som kommer från JAO):
#
#   for k in generation load flows capacity maxbex; do
#     ./mill Elmix.scala fetch --start 2025 --end 2026 --data $k --zon SE_4
#   done
#
# load och maxbex ingår inte i den dagliga hämtningen, så sidan byggs inte om
# automatiskt. Kör om skriptet när analysen ska uppdateras och committa
# viz/modell/se4-vind.html med bilderna.
set -euo pipefail
cd "$(dirname "$0")/.."

# Någon fil per datamängd räcker: A68 saknas för SE4 2025 hos ENTSO-E, och
# SQL:en faller då tillbaka på årets 99,9-percentil.
for k in generation load flows capacity maxbex; do
  ls data/raw/"$k"/SE_4_*.parquet >/dev/null 2>&1 ||
    { echo "FEL: data/raw/$k/SE_4_*.parquet saknas - se hämtningen ovan" >&2; exit 1; }
done

mkdir -p viz/data/se4
duckdb < viz/se4-vind.sql
python3 viz/render-se4-vind.py
