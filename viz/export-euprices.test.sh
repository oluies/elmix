#!/usr/bin/env bash
# Test av spärrarna i viz/export-euprices.sh. Stubbar curl så att Energy-Charts
# kan simuleras uppe, nere eller delvis nere utan nätverk.
#
#   ./viz/export-euprices.test.sh
#
# 2026-12-17 låg Energy-Charts nere och skriptet skrev en tom euprices-data.js
# som publicerades. Testerna nedan låser fast att det inte händer igen, och att
# kretsbrytaren faktiskt bryter i stället för att vänta ut backoffen per zon.
set -uo pipefail
VIZ="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/viz/data" "$T/bin"
cp "$VIZ/export-euprices.sh" "$VIZ/euprices_agg.py" "$VIZ/euprices_build.py" "$T/viz/"
OUT="$T/viz/data/euprices-data.js"

fails=0
pass() { echo "  PASS  $1"; }
fail() { fails=$((fails + 1)); echo "  FAIL  $1  $2"; }

# curl-stub: zoner som matchar STUB_OK (ERE mot bzn) får 200 + giltig JSON,
# övriga 503. Varje anrop loggas så att kretsbrytaren kan mätas.
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w|--max-time) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
bzn="$(printf '%s' "$url" | sed -E 's/.*bzn=([^&]*).*/\1/')"
echo "$bzn" >> "$STUB_LOG"
if printf '%s' "$bzn" | grep -qE "^(${STUB_OK})$"; then
  # Två timmar i januari 2024 räcker för en månad och ett år.
  printf '{"unix_seconds":[1704067200,1704070800],"price":[40.0,60.0]}' > "$out"
  printf '200'
else
  printf 'Service Unavailable' > "$out"
  printf '503'
fi
STUB
chmod +x "$T/bin/curl"

kor() { # STUB_OK-mönster -> exitkod i $RC, stderr i $UT, antal curl-anrop i $ANROP
  : > "$T/curl.log"
  echo SENTINEL > "$OUT"
  UT="$(cd "$T" && STUB_OK="$1" STUB_LOG="$T/curl.log" PATH="$T/bin:$PATH" \
        EUPRICES_GAP=0 EUPRICES_WAIT=0 EUPRICES_START=2024-01-01 EUPRICES_END=2024-01-02 \
        bash viz/export-euprices.sh 2>&1)"
  RC=$?
  ANROP="$(wc -l < "$T/curl.log" | tr -d ' ')"
}
orord() { [ "$(cat "$OUT")" = "SENTINEL" ]; }
zoner() { grep -o '"code": *"[^"]*"' "$OUT" | wc -l | tr -d ' '; }

echo "export-euprices.sh:"

# 1. Energy-Charts helt nere: exit 1, OUT orörd, och kretsbrytaren stoppar efter
#    5 zoner x 4 försök = 20 anrop i stället för 38 x 4 = 152.
kor 'INGEN'
if [ "$RC" -ne 0 ] && orord; then pass "helt nere -> exit $RC, gammal fil kvar"
else fail "helt nere" "exit $RC, OUT=$(head -c 80 "$OUT")"; fi
if [ "$ANROP" -le 20 ]; then pass "kretsbrytaren bröt efter $ANROP anrop"
else fail "kretsbrytaren" "$ANROP anrop (väntat <= 20)"; fi

# 2. Allt uppe: OUT skrivs med alla 38 zoner.
kor '.*'
if [ "$RC" -eq 0 ] && ! orord && [ "$(zoner)" -eq 38 ]; then pass "allt uppe -> 38 zoner skrivna"
else fail "allt uppe" "exit $RC, zoner=$(zoner)"; fi

# 3. Bara SE-zonerna svarar, sedan avbrott: kretsbrytaren slår till efter NO1-DK1,
#    4 zoner är under golvet -> OUT orörd.
kor 'SE[1-4]'
if [ "$RC" -ne 0 ] && orord; then pass "4 zoner + avbrott -> under golvet, gammal fil kvar"
else fail "4 zoner + avbrott" "exit $RC, OUT=$(head -c 80 "$OUT")"; fi

# 4. Spridda fel (en zon i taget) utlöser inte kretsbrytaren, och över golvet
#    skrivs filen med de zoner som svarade.
kor 'SE[1-4]|NO[1-5]|DK[12]|FI|EE|LV|LT|FR|NL|AT|PL|SK|SI|RS|ES|IT-North|IT-Centre-South|IT-Sardinia'
if [ "$RC" -eq 0 ] && ! orord && [ "$(zoner)" -ge 19 ]; then pass "spridda fel -> $(zoner) zoner skrivna"
else fail "spridda fel" "exit $RC, zoner=$(zoner)"; printf '%s\n' "$UT" | tail -5; fi

[ "$fails" -eq 0 ] && echo "Alla gröna." || { echo "$fails fel."; exit 1; }
