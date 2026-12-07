#!/usr/bin/env bash
# Förbrukningstrend SE (SCB, sektor per elområde) och Tyskland (Energy-Charts
# nätlast) -> viz/data/forbrukning-data.js för forbrukning.html. Ingen
# API-nyckel. Tyskland hämtas inkrementellt mot den publicerade filen i docs/,
# se viz/forbrukning_build.py.
#
# Körs från projektroten: ./viz/export-forbrukning.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p viz/data
python3 viz/forbrukning_build.py viz/data/forbrukning-data.js docs/data/forbrukning-data.js
