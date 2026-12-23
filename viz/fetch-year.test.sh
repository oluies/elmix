#!/usr/bin/env bash
# Test av viz/fetch-year.sh:s regressionsvakt. Stubbar mill i en temp-katalog så
# hela hämtningen kan simuleras utan API-nyckel och utan att röra ENTSO-E.
#
#   ./viz/fetch-year.test.sh
#
# Vakten är hela skälet till att skriptet finns - den fångar att apiGet returnerar
# tomt både vid "ingen data" och vid HTTP-fel - men den hade ingen täckning, till
# skillnad från check-raw-floor.sh. Den tredje testet nedan är det som skulle ha
# fångat årsskiftesbuggen: tom glob under pipefail dödade steget innan mill kördes.
set -uo pipefail
VIZ="$(cd "$(dirname "$0")" && pwd)"
# Innevarande år: det är det enda som hämtas inkrementellt.
Y="$(date -u +%Y)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/viz"
cp "$VIZ/fetch-year.sh" "$VIZ/retry.sh" "$T/viz/"
# Golvkontrollen körs rådgivande i slutet av fetch-year.sh och ska inte påverka
# utfallet här - stubba den som en no-op så testet mäter bara vakten.
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/viz/check-raw-floor.sh"
chmod +x "$T/viz/check-raw-floor.sh"
cd "$T"
for s in generation prices flows imbalance capacity; do mkdir -p "data/raw/$s"; done
mkdir -p data/raw/eu/generation

fails=0
pass() { echo "  PASS  $1"; }
fail() { fails=$((fails + 1)); echo "  FAIL  $1  $2"; }

# mill-stub: skriver de filer som listas i STUB_SKRIVER, ignorerar allt annat.
# Efterliknar writeParquet, som hoppar över filen utan att fetch felar.
# STUB_FALLER=<slag> får `fetch --data <slag>` att exita 1 utan att skriva något.
cat > mill <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$PWD/anrop.log"
case "${2:-}" in
  fetch)
    slag="$(printf '%s\n' "$@" | grep -A1 -x -- --data | tail -1)"
    [ -n "${STUB_FALLER:-}" ] && [ "$slag" = "$STUB_FALLER" ] && exit 1
    for f in $STUB_SKRIVER; do
      case "$f" in data/raw/"$slag"/*) mkdir -p "$(dirname "$f")"; echo new > "$f" ;; esac
    done ;;
  fetcheu) : ;;
esac
exit 0
STUB
chmod +x mill

ALLA=""
for s in generation prices flows imbalance capacity; do
  for z in SE_1 SE_2 SE_3 SE_4; do ALLA="$ALLA data/raw/$s/${z}_$Y.parquet"; done
done

# Utgångsläge: alla filer finns före körningen.
lagg_upp() { rm -f data/raw/*/*.parquet; for f in $ALLA; do echo x > "$f"; done; }

kor() { # STUB_SKRIVER-lista [STUB_FALLER] [år] -> exitkod + stderr i $UT, anrop i anrop.log
  rm -f anrop.log
  UT="$(STUB_SKRIVER="$1" STUB_FALLER="${2:-}" RETRY_PAUS=0 ENTSOE_API_KEY=dummy PATH="$T:$PATH" \
        FETCH_HELT_AR="${HELT:-}" bash viz/fetch-year.sh "${3:-$Y}" 2>&1)"
  echo "$?" > exitkod
}

# 1. Allt kommer tillbaka -> vakten ska släppa igenom.
lagg_upp
kor "$ALLA"
if [ "$(cat exitkod)" = 0 ]; then pass "alla filer återskapade -> exit 0"
else fail "alla filer återskapade -> exit 0" "exit $(cat exitkod): $UT"; fi

# 2. En fil kommer inte tillbaka -> vakten ska fälla OCH namnge filen. Det här
#    är precis det som hände 2026-08-30: ENTSO-E svarade 503 för prices SE_2.
lagg_upp
UTAN="$(echo "$ALLA" | tr ' ' '\n' | grep -v "prices/SE_2_$Y" | tr '\n' ' ')"
kor "$UTAN"
if [ "$(cat exitkod)" != 0 ] && echo "$UT" | grep -q "prices/SE_2_$Y.parquet"; then
  pass "tappad fil -> fäller och namnger filen"
else
  fail "tappad fil -> fäller och namnger filen" "exit $(cat exitkod): $UT"
fi

# 3. Årsskifte: inga filer för året finns innan. Globben matchar inget, och utan
#    `|| true` dödar pipefail+errexit steget innan mill ens körs. Kräv att mill
#    faktiskt anropades och att skriptet gick igenom.
rm -f data/raw/*/*.parquet
kor "$ALLA"
if [ "$(cat exitkod)" = 0 ] && [ -f "data/raw/prices/SE_1_$Y.parquet" ]; then
  pass "årsskifte: tom glob stoppar inte hämtningen"
else
  fail "årsskifte: tom glob stoppar inte hämtningen" "exit $(cat exitkod): $UT"
fi

# 4. Valfri datamängd (capacity) faller -> steget går igenom och förra
#    körningens filer återställs i stället för att lämna ett hål.
lagg_upp
kor "$ALLA" capacity
if [ "$(cat exitkod)" = 0 ] && [ "$(cat "data/raw/capacity/SE_4_$Y.parquet")" = x ] &&
   [ "$(cat "data/raw/prices/SE_4_$Y.parquet")" = new ] && echo "$UT" | grep -q "capacity-hämtningen"; then
  pass "valfri capacity faller -> exit 0, gamla filer återställda"
else
  fail "valfri capacity faller -> exit 0, gamla filer återställda" "exit $(cat exitkod): $UT"
fi

# 6. Inkrementellt (innevarande år): generation och flöden rensas inte före
#    hämtningen utan slås ihop av mill, så de ligger kvar även när stubben inte
#    skriver dem. Priserna hämtas fortfarande om helt.
lagg_upp
UTAN_MANAD="$(echo "$ALLA" | tr ' ' '\n' | grep -v -e /generation/ -e /flows/ | tr '\n' ' ')"
kor "$UTAN_MANAD"
if [ "$(cat exitkod)" = 0 ] && [ "$(cat "data/raw/generation/SE_1_$Y.parquet")" = x ] &&
   [ "$(cat "data/raw/prices/SE_1_$Y.parquet")" = new ] &&
   grep -q -- "--data generation --inkrementell" anrop.log &&
   grep -q -- "--data flows --inkrementell" anrop.log &&
   ! grep -q -- "--data prices --inkrementell" anrop.log &&
   grep -q -- "fetcheu .*--inkrementell" anrop.log; then
  pass "inkrementellt: generation/flöden behålls och slås ihop, priser helt"
else
  fail "inkrementellt: generation/flöden behålls och slås ihop, priser helt" "exit $(cat exitkod): $(cat anrop.log): $UT"
fi

# 7. FETCH_HELT_AR=1 ger det gamla beteendet: allt rensas och hämtas om, och en
#    generationsfil som inte kommer tillbaka fäller steget.
lagg_upp
HELT=1 kor "$(echo "$ALLA" | tr ' ' '\n' | grep -v "generation/SE_1_$Y" | tr '\n' ' ')"
if [ "$(cat exitkod)" != 0 ] && echo "$UT" | grep -q "generation/SE_1_$Y.parquet" &&
   ! grep -q -- "--inkrementell" anrop.log; then
  pass "FETCH_HELT_AR=1: hela året, vakten fäller tappad generation"
else
  fail "FETCH_HELT_AR=1: hela året, vakten fäller tappad generation" "exit $(cat exitkod): $(cat anrop.log): $UT"
fi

# 8. Ett äldre år som anges uttryckligen hämtas alltid om helt.
P=$((Y - 1))
for f in $ALLA; do echo x > "${f%_"$Y".parquet}_$P.parquet"; done
kor "" "" "$P"
if [ ! -f "data/raw/generation/SE_1_$P.parquet" ] && ! grep -q -- "--inkrementell" anrop.log; then
  pass "äldre år: hämtas om helt, inte inkrementellt"
else
  fail "äldre år: hämtas om helt, inte inkrementellt" "$(cat anrop.log)"
fi
rm -f data/raw/*/*_"$P".parquet

# 9. Flödena faller i inkrementellt läge: årets filer ligger kvar orörda och
#    skrivs inte över av backupen (cp -n).
lagg_upp
echo nyare > "data/raw/flows/SE_2_$Y.parquet"
kor "$ALLA" flows
if [ "$(cat exitkod)" = 0 ] && [ "$(cat "data/raw/flows/SE_2_$Y.parquet")" = nyare ] &&
   echo "$UT" | grep -q "flows-hämtningen"; then
  pass "inkrementellt: flöden faller -> befintliga filer orörda"
else
  fail "inkrementellt: flöden faller -> befintliga filer orörda" "exit $(cat exitkod): $UT"
fi

# 5. Årsvalideraren ska avvisa skräp och släppa igenom tomt/giltigt.
ok_ar() { bash "$VIZ/kontrollera-ar.sh" "$1" >/dev/null 2>&1; }
if ok_ar "" && ok_ar "$Y" && ! ok_ar "2026; echo pwned" && ! ok_ar "2026 2025" &&
   ! ok_ar "-rf" && ! ok_ar 1999; then
  pass "kontrollera-ar: släpper igenom tomt/2026, avvisar skräp"
else
  fail "kontrollera-ar: släpper igenom tomt/2026, avvisar skräp" "se ovan"
fi

if [ "$fails" = 0 ]; then echo "Alla hämtningstester gröna."
else echo "$fails test misslyckades." >&2; exit 1; fi
