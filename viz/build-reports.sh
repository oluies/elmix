#!/usr/bin/env bash
# Byggsteget: rådata -> marts -> rapporter i docs/. Rör aldrig ENTSO-E och
# behöver därför ingen API-nyckel. Valfritt år som argument (default i år) -
# året styr bara vilken årgång golvkontrollen granskar.
#
#   ./viz/build-reports.sh        # bygg om rapporterna på rådatan som finns
#   ./viz/build-reports.sh 2025
#
# Separerat från hämtningen (viz/fetch-year.sh) så att ett trasigt bygge kan
# köras om utan att först riskera en ny hämtning mot ett ENTSO-E som svarar 503.
#
# Golvkontrollen ligger först och är hela skyddet för det här steget: den är
# absolut, inte relativ, så den fäller även när rådatan var ofullständig redan
# innan. Det gör steget säkert att köra ensamt - det kan inte publicera på
# halvfärdig data oavsett vad som hänt tidigare i sekvensen.
set -euo pipefail
cd "$(dirname "$0")/.."

YEAR="${1:-$(date +%Y)}"

./viz/check-raw-floor.sh "$YEAR" || {
  echo "FEL: golvkontroll $YEAR - rådatan duger inte att bygga på." >&2
  echo "Kör hämtningssteget först: ./viz/fetch-year.sh $YEAR" >&2
  exit 1
}

. "$(dirname "$0")/retry.sh"

# Grindade på utfallet: processen dör ibland efter "Klart." (se retry.sh), och
# då ska inte ett färdigt bygge köras om fyra gånger eller fälla steget.
retry grindad "Klart. Marts i data/marts/." \
  data/marts/mix_monthly.parquet data/marts/pris_vs_vind.parquet data/marts/capture.parquet \
  data/marts/balans_h.parquet data/marts/changepoints.parquet data/marts/kvartsvol.parquet \
  -- ./mill Elmix.scala transform || { echo "FEL: transform" >&2; exit 1; }
retry grindad "Klart. PCA-marts i data/marts/." \
  data/marts/pca_explained.parquet data/marts/pca_loadings.parquet data/marts/pca_scores.parquet \
  -- ./mill Elmix.scala pca || { echo "FEL: pca" >&2; exit 1; }
./viz/publish-pages.sh
echo "Klart – rapporterna ombyggda ($YEAR granskat av golvkontrollen)."
