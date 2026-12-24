#!/usr/bin/env bash
# Delad retry-hjälpare för hämtnings- och byggstegen. Sourcas, körs inte:
#
#   . "$(dirname "$0")/retry.sh"
#   retry ./mill Elmix.scala fetch ...
#   retry grindad "Klart. Marts" data/marts/a.parquet -- ./mill Elmix.scala transform
#
# Två sorters fel får omförsök här, och de har olika orsaker:
#   * fetch: ENTSO-E svarar inte (timeouts, 599/527 från gatewayen) och
#     apiGet ger upp. Ett nytt försök senare lyckas ofta.
#   * transform/pca: processen dör efter att arbetet är klart - "Klart." är
#     utskrivet och filerna skrivna - och Mill rapporterar bara "Subprocess
#     failed". Bara i CI (Linux), slumpvis, ungefär varannan körning har ett
#     sådant omförsök, och 2026-12-24 föll pca på alla fyra. Troligen DuckDB:s
#     inbyggda bibliotek vid processens slut, som Runtime.halt inte hoppar
#     över - inte bekräftat. grindad nedan godkänner det fallet direkt.
# Alla stegen är idempotenta - fetch är inkrementell, transform och pca skriver
# om sina marts - så en omkörning är säker.
#
# Låg här i en egen fil för att båda skripten hade var sin ordagranna kopia och
# kommentarerna ovanför dem redan hunnit glida isär. Två kopior av samma
# flaky-policy driver garanterat vidare första gången någon justerar antalet
# försök eller pausen.

RETRY_FORSOK="${RETRY_FORSOK:-4}"
RETRY_PAUS="${RETRY_PAUS:-5}"

retry() {
  local a
  for a in $(seq 1 "$RETRY_FORSOK"); do
    "$@" && return 0
    # Ingen paus efter sista försöket - det finns inget mer att vänta på.
    if [ "$a" -lt "$RETRY_FORSOK" ]; then
      echo "  retry $a/$RETRY_FORSOK (exit ≠0): $*" >&2
      sleep "$RETRY_PAUS"
    else
      echo "  gav upp efter $RETRY_FORSOK försök: $*" >&2
    fi
  done
  return 1
}

# grindad <markör> <fil>... -- <kommando>...
#
# Kör kommandot och godkänner det även vid felkod, om utdata innehåller
# markören och alla filer skrevs under just den här körningen. Samma princip
# som PCA-självtestet i ci.yml, som grindar på testutdatan i stället för
# felkoden. Ett fel mitt i arbetet når aldrig markören, och gamla filer från en
# tidigare körning räknas inte, så riktiga fel faller fortfarande.
grindad() {
  local markor="$1"; shift
  local filer=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do filer+=("$1"); shift; done
  [ "${1:-}" = "--" ] || { echo "grindad: saknar -- före kommandot" >&2; return 2; }
  shift
  [ "${#filer[@]}" -gt 0 ] || { echo "grindad: minst en fil krävs" >&2; return 2; }
  local logg start rc=0 nya=1 f
  logg="$(mktemp)"; start="$(mktemp)"
  # Startmarkeringen backdateras en sekund: find -newer kräver strikt senare
  # ändringstid, och Linux filtider har grövre upplösning än så - en fil som
  # skrivs direkt efter markeringen fick annars samma tid och räknades som
  # gammal (CI, #151). Ingen tidigare körning skriver filerna så nära inpå.
  perl -e 'my $t = time - 1; utime $t, $t, $ARGV[0]' "$start"
  # Utdata går genom tee så att den syns medan kommandot kör - en transform
  # som hänger sig ska inte ge en tom CI-logg - och sparas för markören.
  # Felkoden tas ur PIPESTATUS[0], som bara finns direkt efter pipelinen. Där
  # får set -e inte avbryta först, så det stängs av tillfälligt och återställs.
  local e=""
  case "$-" in *e*) e=1; set +e ;; esac
  "$@" 2>&1 | tee "$logg"
  rc=${PIPESTATUS[0]}
  [ -n "$e" ] && set -e
  if [ "$rc" -ne 0 ] && grep -qF -- "$markor" "$logg"; then
    for f in "${filer[@]}"; do
      [ -n "$(find "$f" -newer "$start" 2>/dev/null)" ] || { nya=0; break; }
    done
    if [ "$nya" = 1 ]; then
      echo "  VARNING: felkod $rc efter \"$markor\" med nyskrivna filer - processen dog vid nedstängningen, godkänd: $*" >&2
      rc=0
    fi
  fi
  rm -f "$logg" "$start"
  return "$rc"
}
