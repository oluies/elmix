#!/usr/bin/env bash
# Hämtningssteget: tvingar om-hämtning av ETT år från ENTSO-E och verifierar att
# inget dataset tappades på vägen. Skriver bara data/raw - rör varken marts,
# elmix.duckdb eller docs/. Valfritt år som argument (default i år).
#
#   ./viz/fetch-year.sh           # innevarande år, inkrementellt
#   ./viz/fetch-year.sh 2025      # tvinga om-hämtning av ett specifikt år
#   FETCH_HELT_AR=1 ./viz/fetch-year.sh   # hela innevarande år, som förr
#
# Innevarande år hämtas inkrementellt: generation, flöden och DE/FR (de som
# ENTSO-E bara lämnar en månad i taget) hämtas bara för innevarande och
# föregående månad plus en roterande äldre månad, och slås ihop med årets
# filer (se manadsplan i Elmix.scala). Att hämta om hela året varje dygn tog
# över tre timmar i december, och 2026-12-21 slog körningen i Actions
# sextimmarsgräns. Priser, obalans och kapacitet är ett anrop per år och
# hämtas fortfarande om helt.
#
# Separerat från bygget (viz/build-reports.sh) för att stegen felar av helt
# olika skäl: hämtningen faller på ENTSO-E:s uppetid, bygget på DuckDB. Går de
# i samma steg tvingar ett trasigt bygge fram en ny 17-minuters hämtning, och
# varje sådan hämtning är ett nytt lotteri mot samma 503:or som fällde den
# förra. Kör om det steg som faktiskt gick sönder i stället.
#
# Kräver ENTSOE_API_KEY i miljön; faller tillbaka till macOS-nyckelringen
# (service ENTSOE_API_KEY) om den finns.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -z "${ENTSOE_API_KEY:-}" ] && command -v security >/dev/null 2>&1; then
  ENTSOE_API_KEY="$(security find-generic-password -s ENTSOE_API_KEY -w 2>/dev/null || true)"
  export ENTSOE_API_KEY
fi
: "${ENTSOE_API_KEY:?Sätt ENTSOE_API_KEY (eller lägg den i macOS-nyckelringen som service ENTSOE_API_KEY)}"

YEAR="${1:-$(date +%Y)}"
# Inkrementellt bara för innevarande år: ett äldre år som anges uttryckligen
# ska hämtas om i sin helhet, det är hela poängen med argumentet.
INKR=0
if [ "$YEAR" = "$(date -u +%Y)" ] && [ -z "${FETCH_HELT_AR:-}" ]; then INKR=1; fi
# Datamängder som hämtas månadsvis och därför slås ihop i stället för att
# hämtas om. Filerna för dem rensas inte i det inkrementella läget.
MANADSVIS="generation flows"
flagga() { # --inkrementell för månadsvisa datamängder i inkrementellt läge
  [ "$INKR" = 1 ] || return 0
  case " $MANADSVIS " in *" $1 "*) echo "--inkrementell" ;; esac
}
if [ "$INKR" = 1 ]; then
  echo "Hämtning: $YEAR inkrementellt (senaste månaderna för generation/flöden/DE-FR, resten helt)"
else
  echo "Hämtning: tvingar om-hämtning av hela $YEAR (tidigare år hoppas över inkrementellt)"
fi

. "$(dirname "$0")/retry.sh"

# Vilka SE-filer fanns för året innan vi rensade? apiGet returnerar tomt både vid
# "ingen data" och vid HTTP-fel - ENTSO-E svarar 400 + Acknowledgement, eller 503
# + en HTML-underhållssida - och writeParquet hoppar då över filen UTAN att fetch
# felar. Ett dataset kan alltså försvinna tyst, och bygget skulle annars gå
# vidare på ofullständig data. Listan jämförs efter hämtningen; se kontrollen
# nedan.
# `|| true`: vid arsskiftet matchar globben inget, ls exitar 2, pipefail
# propagerar det och errexit dodar steget INNAN mill fetch hinner kora -
# och eftersom inget hamtas ser nasta dygn likadant ut. Tomt varde ar
# redan korrekt hanterat av `if [ -n "$fanns_innan" ]` nedan.
fanns_innan="$(ls data/raw/*/SE_*_"$YEAR".parquet 2>/dev/null | sort || true)"

# Flödena och installerad effekt är de enda hämtningarna som får misslyckas
# utan att fälla steget. Bara förbrukningsmixen läser raw_flows och ingen mart
# läser kapaciteten ännu, medan generation, pris och obalans bär resten av
# sajten - en ändpunkt som inte svarar ska inte blockera en ombyggnad av sidor
# som inte behöver den. Den 29-30 augusti 2026 låg datarefreshen två och en
# halv timme på just flödena och docs/ byggdes inte om alls. Per-slag-budgeten
# i apiGet kortar numera ned den väntan; det här gör att den inte heller fäller
# resten. Spara undan förra körningens filer före rensningen, så att ett
# misslyckande lämnar gammal data i stället för ett hål.
valfria="flows capacity"
backup="$(mktemp -d)"
for kind in $valfria; do
  mkdir -p "$backup/$kind"
  cp data/raw/"$kind"/SE_*_"$YEAR".parquet "$backup/$kind"/ 2>/dev/null || true
done

for kind in generation prices imbalance flows capacity; do
  [ -n "$(flagga "$kind")" ] && continue
  rm -f data/raw/"$kind"/SE_*_"$YEAR".parquet
done
[ "$INKR" = 1 ] || rm -f data/raw/eu/*/*_"$YEAR".parquet

# De tre datamängder bygget faktiskt står på, var för sig så felet pekar ut
# vilken som brast i stället för att bara säga "fetch".
for kind in generation prices imbalance; do
  # shellcheck disable=SC2046 # flaggan är tom eller ett ord
  retry ./mill Elmix.scala fetch --start "$YEAR" --end "$YEAR" --data "$kind" $(flagga "$kind") \
    || { echo "FEL: fetch $kind $YEAR" >&2; exit 1; }
done

for kind in $valfria; do
  # shellcheck disable=SC2046
  retry ./mill Elmix.scala fetch --start "$YEAR" --end "$YEAR" --data "$kind" $(flagga "$kind") && continue
  dir="data/raw/$kind"
  mkdir -p "$dir"
  # -n: återställ bara det som saknas. I det inkrementella läget ligger årets
  # filer kvar, och zoner som hann slås ihop före felet är nyare än backupen.
  if cp -n "$backup/$kind"/*.parquet "$dir"/ 2>/dev/null; then
    echo "VARNING: $kind-hämtningen för $YEAR misslyckades - förra körningens filer återställda." >&2
  else
    echo "VARNING: $kind-hämtningen för $YEAR misslyckades och det fanns inget att återställa." >&2
  fi
  echo "Bygget står inte på $kind och går vidare på färsk data." >&2
  # Kravet nedan får då inte gälla $kind, annars faller steget ändå på det vi
  # nyss bestämde oss för att överleva. grep lämnar inga tomma rader efter sig:
  # filtreras allt bort blir värdet tomt, vilket [ -n ] nedan redan hanterar.
  if [ -n "$fanns_innan" ]; then
    fanns_innan="$(printf '%s\n' "$fanns_innan" | grep -v "^$dir/" || true)"
  fi
done
rm -rf "$backup"

# Fetch kan lyckas (exit 0) och ändå ha tappat ett helt dataset, se kommentaren
# vid fanns_innan. Kräv att allt som fanns före rensningen finns igen.
saknas=""
if [ -n "$fanns_innan" ]; then
  while IFS= read -r f; do
    [ -f "$f" ] || saknas="$saknas  $f
"
  done <<< "$fanns_innan"
fi
if [ -n "$saknas" ]; then
  echo "FEL: hämtningen av $YEAR tappade filer som fanns före omhämtningen:" >&2
  printf '%s' "$saknas" >&2
  echo "ENTSO-E svarade sannolikt 400/Acknowledgement eller 503 för dessa (se HTTP-raderna ovan)." >&2
  echo "Kör om hämtningssteget - bygget rörs inte och behöver inte göras om." >&2
  echo "Ligger felet hos ENTSO-E? Det finns ingen live-statustavla, men driftnotiser och" >&2
  echo "supportärenden går via https://transparencyplatform.zendesk.com/hc/en-us" >&2
  exit 1
fi

# DE/FR (icke-fatal – bryt inte hela hämtningen om kontinentala strular)
# shellcheck disable=SC2046
retry ./mill Elmix.scala fetcheu --start "$YEAR" --end "$YEAR" $([ "$INKR" = 1 ] && echo --inkrementell) || echo "VARNING: fetcheu $YEAR misslyckades – DE/FR ej uppdaterat" >&2

# Regressionsvakten ovan ser bara vad som FORSVANN. Ar baslinjen redan
# trasig sager den inget, och en steg=hamta-korning skulle da rapportera
# "klart" trots att bygget kommer falla. Golvkontrollen ar absolut och
# svarar pa den fragan - radgivande har, avgorande i build-reports.sh.
./viz/check-raw-floor.sh "$YEAR" ||
  echo "VARNING: golvkontrollen faller - bygget kommer inte ga igenom" >&2

echo "Hämtning klar för $YEAR. Bygg med: ./viz/build-reports.sh $YEAR"
