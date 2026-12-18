#!/usr/bin/env bash
# Hämtar day-ahead-priser per elområde för EU + Norge från Energy-Charts
# (ENTSO-E/SMARD-härledd, CC BY 4.0, ingen API-nyckel) och aggregerar till
# månadsmedel per elområde -> viz/data/euprices-data.js.
#
# Ett anrop per zon för hela perioden (Energy-Charts klarar fleråriga intervall),
# sedan lokal aggregering. Energy-Charts rate-limitar hårt (HTTP 429) -> generös
# paus mellan zoner + exponentiell backoff. Icke-fatal per zon: saknas data
# hoppas zonen (null) utan att fälla bygget.
#
# Men icke-fatal per zon får inte bli "skriv vad som helst": 2026-12-17 låg
# Energy-Charts nere (timeout/502/503 på alla 38 zoner) och skriptet skrev en
# tom euprices-data.js som publicerades. Därför två spärrar:
#  - Kretsbrytare: efter EUPRICES_MAX_FAIL_I_RAD misslyckade zoner i rad ges
#    resten upp. Annars väntar varje zon ut hela backoffen - den körningen
#    drog ut byggsteget från ~13 till 107 min, nära GitHubs 6-timmarstak.
#  - Golv: ger färre än EUPRICES_MIN_ZONER zoner data skrivs OUT inte alls och
#    skriptet exitar 1. publish-pages.sh faller då tillbaka på den publicerade
#    docs/data/euprices-data.js - hellre gårdagens priser än en tom sida.
#
# Körs från projektroten: ./viz/export-euprices.sh
set -uo pipefail
cd "$(dirname "$0")/.."

START="${EUPRICES_START:-2020-01-01}"
END="${EUPRICES_END:-$(date -u +%Y-%m-%d)}"
OUT="viz/data/euprices-data.js"
TMP="$(mktemp -d)"
GAP="${EUPRICES_GAP:-4}"      # sekunder mellan zoner
WAIT0="${EUPRICES_WAIT:-6}"   # första backoff-pausen, dubblas per försök
MAX_FAIL="${EUPRICES_MAX_FAIL_I_RAD:-5}"
MIN_ZONER="${EUPRICES_MIN_ZONER:-19}"   # av 38 - hälften
SHARE="viz/data/raw-se-prices"   # delas med export-bess.sh
mkdir -p viz/data

# bzn|label|land(sv)|cc|är_sverige   – ENTSO-E-elområden, EU + Norge
ZONES='
SE1|SE1|Sverige|SE|1
SE2|SE2|Sverige|SE|1
SE3|SE3|Sverige|SE|1
SE4|SE4|Sverige|SE|1
NO1|NO1|Norge|NO|0
NO2|NO2|Norge|NO|0
NO3|NO3|Norge|NO|0
NO4|NO4|Norge|NO|0
NO5|NO5|Norge|NO|0
DK1|DK1|Danmark|DK|0
DK2|DK2|Danmark|DK|0
FI|FI|Finland|FI|0
EE|EE|Estland|EE|0
LV|LV|Lettland|LV|0
LT|LT|Litauen|LT|0
DE-LU|DE-LU|Tyskland/Lux|DE|0
FR|FR|Frankrike|FR|0
NL|NL|Nederländerna|NL|0
BE|BE|Belgien|BE|0
AT|AT|Österrike|AT|0
CH|CH|Schweiz|CH|0
PL|PL|Polen|PL|0
CZ|CZ|Tjeckien|CZ|0
SK|SK|Slovakien|SK|0
HU|HU|Ungern|HU|0
SI|SI|Slovenien|SI|0
RO|RO|Rumänien|RO|0
RS|RS|Serbien|RS|0
GR|GR|Grekland|GR|0
ES|ES|Spanien|ES|0
PT|PT|Portugal|PT|0
IT-North|IT-North|Italien|IT|0
IT-Centre-North|IT-CNorth|Italien|IT|0
IT-Centre-South|IT-CSouth|Italien|IT|0
IT-South|IT-South|Italien|IT|0
IT-Sardinia|IT-Sard|Italien|IT|0
IT-Sicily|IT-Sicily|Italien|IT|0
IT-Calabria|IT-Cala|Italien|IT|0
'

fetch_zone() {  # $1=bzn -> skriver $TMP/$1.json, returnerar 0 om unix_seconds finns
  local bzn="$1" try wait="$WAIT0"
  for try in 1 2 3 4; do
    local code
    code=$(curl -s --max-time 120 -o "$TMP/$bzn.json" -w '%{http_code}' \
      "https://api.energy-charts.info/price?bzn=$bzn&start=$START&end=$END")
    if [ "$code" = "200" ] && grep -q unix_seconds "$TMP/$bzn.json"; then return 0; fi
    echo "  $bzn: http $code (försök $try) – väntar ${wait}s" >&2
    perl -e "select(undef,undef,undef,$wait)"; wait=$((wait*2))
  done
  return 1
}

echo "Hämtar EU+Norge-priser $START..$END (Energy-Charts)..." >&2
: > "$TMP/zones.jsonl"
fel_i_rad=0
while IFS='|' read -r bzn label land cc se; do
  [ -z "$bzn" ] && continue
  if [ "$fel_i_rad" -ge "$MAX_FAIL" ]; then
    echo "  $MAX_FAIL zoner i rad utan data - Energy-Charts verkar nere, ger upp resten" >&2
    break
  fi
  if fetch_zone "$bzn"; then
    fel_i_rad=0
    # Spara SE-zonernas och DE-LU:s rådata åt export-bess.sh, som annars hämtar exakt samma
    # fyra zoner från samma rate-limitade endpoint i samma publiceringskörning.
    # Katalogen ligger under viz/data/ och är därmed gitignorerad.
    case "$bzn" in
      SE1|SE2|SE3|SE4|DE-LU)
        mkdir -p "$SHARE"
        cp "$TMP/$bzn.json" "$SHARE/$bzn.json" 2>/dev/null || true
        printf '%s..%s\n' "$START" "$END" > "$SHARE/range" ;;
    esac
    JSON="$TMP/$bzn.json" START="$START" ZLABEL="$label" ZLAND="$land" ZCC="$cc" ZSE="$se" ZCODE="$bzn" \
      python3 viz/euprices_agg.py >> "$TMP/zones.jsonl" \
      && echo "  $bzn ok" >&2 || echo "  $bzn: aggregering misslyckades" >&2
  else
    echo "  $bzn: ingen data (hoppas)" >&2
    fel_i_rad=$((fel_i_rad + 1))
  fi
  perl -e "select(undef,undef,undef,$GAP)"
done <<< "$ZONES"

antal="$(wc -l < "$TMP/zones.jsonl" | tr -d ' ')"
if [ "$antal" -lt "$MIN_ZONER" ]; then
  echo "FEL: bara $antal zoner med data (golv $MIN_ZONER) - skriver inte $OUT" >&2
  rm -rf "$TMP"
  exit 1
fi

UPDATED="$(date -u +%Y-%m-%d)" python3 viz/euprices_build.py "$TMP/zones.jsonl" "$OUT" \
  && echo "Skrev $OUT ($(wc -c < "$OUT") byte, $antal zoner)" >&2
rm -rf "$TMP"
