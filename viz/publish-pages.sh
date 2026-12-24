#!/usr/bin/env bash
# Bygger och paketerar GitHub Pages-sajten i docs/ (interaktiv app +
# prerenderad rapport). Kor fran projektroten: ./viz/publish-pages.sh
set -euo pipefail
cd "$(dirname "$0")/.."

./viz/export-data.sh
./viz/export-round.sh
./viz/export-consumption.sh
# Årsvolym (tioårsvyn i energi.html) och dygnsprofil (klockorna i round.html).
# Båda läser bara elmix.duckdb, inget nät - alltså lika obligatoriska som
# exporten ovan och utan fallback.
./viz/export-annual.sh
./viz/export-diurnal.sh
# Gränsöverskridande handel + vindstatistik per zon (granser.html). Läser
# elmix.duckdb och, om den finns, A68-kapaciteten i data/raw/capacity.
./viz/export-granser.sh
# Förbrukningstrend SE (SCB) + Tyskland (Energy-Charts) – icke-fatal, ingen
# nyckel. Läser docs/data/forbrukning-data.js för Tysklands äldre månader och
# MÅSTE därför köras före `rm -rf docs` nedan. Fallback: publicerad data.
./viz/export-forbrukning.sh || echo "VARNING: export-forbrukning misslyckades – förbrukningssidan ej uppdaterad" >&2
[ -f viz/data/forbrukning-data.js ] || cp docs/data/forbrukning-data.js viz/data/ 2>/dev/null || true
# DE/FR-förbrukningsmix (fetcheu-data) – bygg bara om rådatan finns.
if ls data/raw/eu/generation/*.parquet >/dev/null 2>&1; then ./viz/export-consumption-eu.sh; fi
# Kina vs världen (statisk OWID-årsdata) – icke-fatal om OWID inte svarar.
# Fallback: återanvänd redan publicerad data så sidan inte raderas ur docs/
# (viz/data är gitignored och cachas inte i CI -> varje körning hämtar färskt).
./viz/export-china.sh || echo "VARNING: export-china misslyckades – Kina-sidan ej uppdaterad" >&2
# Fallbacken får inte nöja sig med att filen finns. En tidigare körning skrev
# en giltig men tom payload som passerade -f och skrev över den fungerande
# datan i docs/; sidan såg publicerad ut men visade tre tomma diagram.
china_ok() { [ -f "$1" ] && grep -q '"nameEn":"China"' "$1"; }
china_ok viz/data/ember-data.js || cp docs/data/ember-data.js viz/data/ 2>/dev/null || true
china_ok viz/data/ember-data.js || echo "VARNING: ingen användbar ember-data.js – Kina-sidan blir tom" >&2
# Elpris per elområde EU+Norge (Energy-Charts, ingen nyckel) – icke-fatal.
# Fallback: återanvänd redan publicerad data så sidan inte raderas ur docs/.
./viz/export-euprices.sh || echo "VARNING: export-euprices misslyckades – elpris-sidan ej uppdaterad" >&2
# Samma krav som för Kina-sidan: filen ska innehålla zoner, inte bara finnas.
# 2026-12-24 skrev exporten en tom payload när Energy-Charts låg nere, och den
# publicerades eftersom kontrollen var -f. Företagets elpris läser samma fil.
euprices_ok() { [ -f "$1" ] && grep -q '"code":"SE3"' "$1"; }
euprices_ok viz/data/euprices-data.js || cp docs/data/euprices-data.js viz/data/ 2>/dev/null || true
euprices_ok viz/data/euprices-data.js || echo "VARNING: ingen användbar euprices-data.js – elprissidan blir tom" >&2
# Betalar batteriet sig (Energy-Charts, ingen nyckel) – icke-fatalt. MASTE ligga
# fore `rm -rf docs` nedan: uttagets fallback laser docs/data/bess-data.js, och
# efter raderingen finns den inte kvar att falla tillbaka pa.
# Ingen rescue-rad har: export-bess.sh ager sin egen fallback och AVVISAR
# medvetet en oanvandbar docs-payload. En ovillkorlig kopia skulle aterinfora
# just den fil som guarden precis kastade.
./viz/export-bess.sh || echo "VARNING: export-bess misslyckades – batterisidan ej uppdaterad" >&2

# Obalanspris mot day-ahead (eSett, ingen nyckel) – icke-fatal. Fallback:
# återanvänd redan publicerad parquet så obalanssidans rullande vy inte dör.
# Den statiska SVG:n ligger i modell/obalans.html och påverkas inte av utfallet.
if ./viz/export-imbalance.sh; then
  ./viz/render-obalans.py || echo "VARNING: render-obalans misslyckades – statisk bild oförändrad" >&2
else
  echo "VARNING: export-imbalance misslyckades – obalansdata ej uppdaterad" >&2
  [ -f viz/data/imbalance.parquet ] || cp docs/data/imbalance.parquet viz/data/ 2>/dev/null || true
fi
# bootstrap-mill (funkar även i CI utan global mill). OBS: flera tasks måste
# separeras med `+` – `mill a.task b.task` tolkar b.task som ARGUMENT till
# a.task, bygger tyst bara den första och returnerar 0.
(cd viz && ../mill app.fullLinkJS + obalans.fullLinkJS + foretagspris.fullLinkJS + lang.fullLinkJS + bess.fullLinkJS)
(cd viz/ssr && node render.mjs)

rm -rf docs
mkdir -p docs/vendor docs/data
cp viz/out/app/fullLinkJS.dest/main.js docs/
cp viz/vendor/echarts.min.js docs/vendor/
cp viz/data/elmix-data.js docs/data/
cp viz/prerendered.html docs/
sed 's|out/app/fastLinkJS.dest/main.js|main.js|' viz/index.html > docs/index.html
# Runda experimentsidor (fristående, delar round.js, läser *-data.js direkt).
cp viz/round.html viz/consumption.html viz/round.js docs/
cp viz/data/round-data.js viz/data/consumption-data.js docs/data/
# Dygnsprofilen hör till round.html, årsvolymen till energi.html nedan.
cp viz/data/diurnal-data.js viz/data/annual-data.js docs/data/
# Multi-klock-sidor (delar multiclock.js + round.js). SE-alla-zoner alltid;
# DE/FR bara om fetcheu-datan byggts.
cp viz/multiclock.js viz/consumption-se.html viz/energi.html viz/energi.js docs/
# Investeringssignal (LCOE vs capture) – läser consumption-data.js, alltid byggd.
cp viz/investering.html viz/investering.js docs/
cp viz/uk.html docs/
# Lagring & varaktighet – statisk referensdata i lagring.js, ingen hämtning.
cp viz/lagring.html viz/lagring.js docs/
# Gränshandel & vind – läser granser-data.js, alltid byggd.
cp viz/granser.html viz/granser.js docs/
cp viz/data/granser-data.js docs/data/
# Minskad förbrukning – bara om datan finns (SCB/Energy-Charts kan ha strulat
# vid första körningen, innan någon fallback finns).
if [ -f viz/data/forbrukning-data.js ]; then
  cp viz/forbrukning.html viz/forbrukning.js docs/
  cp viz/data/forbrukning-data.js docs/data/
fi
# Modellsektionen – fristående sidor, ingen data och inga byggberoenden.
mkdir -p docs/modell
cp viz/modell/*.html docs/modell/
# Huvudbilden på se4-vind.html finns även som fil att ladda ner (render-se4-vind.py).
cp viz/modell/se4-vind-varaktighet.svg viz/modell/se4-vind-varaktighet.png docs/modell/ 2>/dev/null || true
# Obalanssidan är den enda modellsidan med ett bygge: Scala.js-modulen obalans
# plus ES-modulen som bootar DuckDB-WASM, och parquetten den frågar mot.
cp viz/out/obalans/fullLinkJS.dest/main.js docs/modell/obalans.js
# Sprakvaxlaren: liten egen modul utan Laminar, delad av de statiska sidorna.
cp viz/out/lang/fullLinkJS.dest/main.js docs/modell/lang.js
cp viz/modell/obalans-boot.mjs docs/modell/
[ -f viz/data/imbalance.parquet ] && cp viz/data/imbalance.parquet docs/data/
if [ -f viz/data/consumption-eu-data.js ]; then
  cp viz/consumption-eu.html docs/
  cp viz/data/consumption-eu-data.js docs/data/
fi
# Kina vs världen – bara om OWID-datan byggts.
if [ -f viz/data/ember-data.js ]; then
  cp viz/china.html viz/china.js docs/
  cp viz/data/ember-data.js docs/data/
fi
# Elpris EU+Norge – bara om Energy-Charts-datan byggts.
if [ -f viz/data/euprices-data.js ]; then
  cp viz/euprices.html viz/euprices.js docs/
  cp viz/data/euprices-data.js docs/data/
fi
if python3 viz/bess-payload-ok.py viz/data/bess-data.js; then
  sed 's|out/bess/fastLinkJS.dest/main.js|bess.js|' viz/bess.html > docs/bess.html
  cp viz/out/bess/fullLinkJS.dest/main.js docs/bess.js
  cp viz/data/bess-data.js docs/data/
fi

# Företagets elpris – Scala.js-modul som läser samma euprices-data.js, så den
# publiceras bara när den datan finns. Skripttaggen pekar på Mills fastLink-sökväg
# under utveckling och skrivs om till den länkade filen här, precis som index.html.
if [ -f viz/data/euprices-data.js ]; then
  sed 's|out/foretagspris/fastLinkJS.dest/main.js|foretagspris.js|' \
    viz/foretagspris.html > docs/foretagspris.html
  cp viz/out/foretagspris/fullLinkJS.dest/main.js docs/foretagspris.js
fi

echo "docs/ klar:"
ls docs/
