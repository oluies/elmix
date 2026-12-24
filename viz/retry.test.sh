#!/usr/bin/env bash
# Test av grindad i viz/retry.sh: när en process som dör efter "Klart." ska
# godkännas, och när den inte ska det.
#
#   ./viz/retry.test.sh
#
# grindad är det enda som står mellan en färdig transform/pca och ett fällt
# byggsteg, och mellan ett riktigt fel och ett tyst godkänt. Båda riktningarna
# provas.
set -uo pipefail
VIZ="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
cd "$T" || exit 1
# shellcheck source=viz/retry.sh
. "$VIZ/retry.sh"

fails=0
pass() { echo "  PASS  $1"; }
fail() { fails=$((fails + 1)); echo "  FAIL  $1  ($2)"; }

# steg <skriv fil 0/1> <markör 0/1> <felkod>: efterliknar transform/pca.
steg() {
  [ "$1" = 1 ] && echo ny > ut.parquet
  [ "$2" = 1 ] && echo "Klart. Marts i data/marts/."
  return "$3"
}
kor() { grindad "Klart. Marts i data/marts/." ut.parquet -- steg "$@" >/dev/null 2>&1; echo $?; }

rm -f ut.parquet
[ "$(kor 1 1 0)" = 0 ] && pass "lyckad körning -> 0" || fail "lyckad körning -> 0" "fick $(kor 1 1 0)"

rm -f ut.parquet
[ "$(kor 1 1 1)" = 0 ] && pass "dör efter Klart med ny fil -> godkänd" || fail "dör efter Klart med ny fil -> godkänd" ""

rm -f ut.parquet
[ "$(kor 1 0 1)" = 1 ] && pass "dör före Klart -> felkoden behålls" || fail "dör före Klart -> felkoden behålls" ""

# Filen finns men från en tidigare körning: en process som skriver markören
# utan att skriva filen ska inte godkännas på gamla data.
echo gammal > ut.parquet; touch -t 202001010000 ut.parquet
[ "$(kor 0 1 1)" = 1 ] && pass "Klart men gammal fil -> faller" || fail "Klart men gammal fil -> faller" ""

rm -f ut.parquet
[ "$(kor 0 1 3)" = 3 ] && pass "Klart men ingen fil -> felkoden behålls (3)" || fail "Klart men ingen fil -> felkoden behålls (3)" ""

out="$(grindad "Klart. Marts i data/marts/." ut.parquet -- steg 1 1 1 2>&1)"
echo "$out" | grep -q "Klart. Marts" && echo "$out" | grep -q "VARNING: felkod 1" &&
  pass "utdata och varning skrivs ut" || fail "utdata och varning skrivs ut" "$out"

[ "$(grindad "x" -- true >/dev/null 2>&1; echo $?)" = 2 ] && pass "utan filer -> användningsfel" || fail "utan filer -> användningsfel" ""

# Utdata ska synas medan kommandot kör, inte först när det är klart.
rm -f ut.parquet lopande.txt
grindad "Klart. Marts i data/marts/." ut.parquet -- \
  sh -c 'echo först; sleep 2; echo "Klart. Marts i data/marts/."; echo ny > ut.parquet; exit 1' \
  > lopande.txt 2>&1 &
pid=$!
sleep 1
grep -q först lopande.txt && ! grep -q Klart lopande.txt &&
  pass "utdata syns medan kommandot kör" || fail "utdata syns medan kommandot kör" "$(cat lopande.txt)"
wait "$pid"
[ "$?" = 0 ] && pass "löpande körning godkänns efter Klart" || fail "löpande körning godkänns efter Klart" ""

# En anropare med set -euo pipefail ska få grindads svar, inte avbrytas av
# den misslyckade pipelinen inuti funktionen.
rm -f ut.parquet
out="$(bash -c '. "$1"; steg() { echo ny > ut.parquet; echo "Klart. Marts i data/marts/."; return 1; }
  set -euo pipefail; grindad "Klart. Marts i data/marts/." ut.parquet -- steg >/dev/null 2>&1; echo kom-hit' _ "$VIZ/retry.sh")"
[ "$out" = kom-hit ] && pass "set -euo pipefail: godkänt dödsfall avbryter inte anroparen" ||
  fail "set -euo pipefail: godkänt dödsfall avbryter inte anroparen" "fick '$out'"
out="$(bash -c '. "$1"; set -euo pipefail; grindad "x" ut.parquet -- false >/dev/null 2>&1 || echo "rc=$?"' _ "$VIZ/retry.sh")"
[ "$out" = rc=1 ] && pass "set -euo pipefail: riktigt fel ger rc 1" || fail "set -euo pipefail: riktigt fel ger rc 1" "fick '$out'"

# Genom retry: ett godkänt dödsfall ska inte ge något omförsök.
rm -f ut.parquet
out="$(RETRY_PAUS=0 retry grindad "Klart. Marts i data/marts/." ut.parquet -- steg 1 1 1 2>&1)"
! echo "$out" | grep -q "retry 1/" && pass "retry: godkänt dödsfall ger inget omförsök" || fail "retry: godkänt dödsfall ger inget omförsök" "$out"

if [ "$fails" = 0 ]; then echo "Alla retry-tester gröna."
else echo "$fails test misslyckades." >&2; exit 1; fi
