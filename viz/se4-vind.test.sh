#!/usr/bin/env bash
# Test av viz/se4-vind.sql på syntetisk rådata med kända svar. Kräver bara
# duckdb CLI, ingen API-nyckel.
#
#   ./viz/se4-vind.test.sh
#
# Rådatan är byggd så att varje kontroll har ett exakt facit:
#   vind  kvartsdata, var femte UTC-timme 1600 MW (kvartar 1500/1600/1700/1600),
#         övriga 100 MW (93,75/100/106,25/100). Installerad effekt (A68) 2000 MW, så
#         cf = 0,8 respektive 0,05 och årsmedel 0,2.
#   övrigt 500 MW, last 2000 MW (timdata), flöden SE3->SE4 800, export 600+300.
#   maxBex 1000+615+600+700 = 2915 MW utom 2025-02-01 (UTC), då NTC-reserven
#         1300+615+600+700 = 3215 MW ska gälla.
# Perioden 2025-01-01 00:00 UTC till 2025-10-31 23:00 UTC täcker båda
# sommartidsbytena.
set -uo pipefail
VIZ="$(cd "$(dirname "$0")" && pwd)"
# SE4_TEST_DIR=<katalog> behåller testdatan och utdata, t.ex. för att provrita sidan.
if [ -n "${SE4_TEST_DIR:-}" ]; then T="$SE4_TEST_DIR"; mkdir -p "$T"
else T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; fi
cd "$T" || exit 1
mkdir -p viz/data/se4 data/raw/{generation,load,flows,capacity,maxbex}

duckdb <<'SQL' >/dev/null
LOAD icu; SET TimeZone = 'UTC';
CREATE TABLE q AS
SELECT unnest(generate_series(TIMESTAMPTZ '2025-01-01 00:00+00', TIMESTAMPTZ '2025-10-31 23:45+00',
                              INTERVAL 15 MINUTE)) AS ts;
CREATE TABLE hh AS
SELECT unnest(generate_series(TIMESTAMPTZ '2025-01-01 00:00+00', TIMESTAMPTZ '2025-10-31 23:00+00',
                              INTERVAL 1 HOUR)) AS ts;
COPY (
  SELECT ts, 'Wind Onshore' AS psr_type,
         CASE WHEN (floor(epoch(ts) / 3600)::BIGINT % 5) = 0 THEN 1600 ELSE 100 END
           * [0.9375, 1.0, 1.0625, 1.0][(minute(ts) // 15) + 1] AS mw, 'SE_4' AS zone
  FROM q
  UNION ALL SELECT ts, 'Other', 500.0, 'SE_4' FROM q
) TO 'data/raw/generation/SE_4_2025.parquet' (FORMAT parquet);
COPY (SELECT ts, 'load' AS kategori, 2000.0 AS mw, 'SE_4' AS zone FROM hh)
  TO 'data/raw/load/SE_4_2025.parquet' (FORMAT parquet);
COPY (
  SELECT ts, 'SE_3>SE_4' AS border, 800.0 AS mw, 'SE_4' AS zone FROM hh
  UNION ALL SELECT ts, 'SE_4>DK_2', -600.0, 'SE_4' FROM hh
  UNION ALL SELECT ts, 'SE_4>DE_LU', -300.0, 'SE_4' FROM hh
) TO 'data/raw/flows/SE_4_2025.parquet' (FORMAT parquet);
COPY (SELECT TIMESTAMPTZ '2024-12-31 23:00+00' AS ts, 'Wind Onshore' AS psr_type, 2000.0 AS mw, 'SE_4' AS zone)
  TO 'data/raw/capacity/SE_4_2025.parquet' (FORMAT parquet);
COPY (
  SELECT q.ts, b.border, b.mw, 'SE_4' AS zone
  FROM q, (VALUES ('SE_4>DK_2', 1000.0), ('SE_4>DE_LU', 615.0), ('SE_4>PL', 600.0),
                  ('SE_4>LT', 700.0), ('SE_4>SE_3', 2000.0)) b(border, mw)
  WHERE CAST(q.ts AS DATE) <> DATE '2025-02-01'
) TO 'data/raw/maxbex/SE_4_2025.parquet' (FORMAT parquet);
SQL

# Samma förbehandling som Elmix.scala:s runScript, som kör SQL:en i
# ./mill Elmix.scala se4: allt efter två bindestreck på en rad tas bort.
sed 's/--.*$//' "$VIZ/se4-vind.sql" | duckdb t.db > sql.log 2>&1 || { echo "FEL: SQL:en föll"; cat sql.log; exit 1; }

fails=0
pass() { echo "  PASS  $1"; }
fail() { fails=$((fails + 1)); echo "  FAIL  $1  ($2)"; }
# q <sql> -> ett värde
q() { duckdb -noheader -list t.db "LOAD icu; SET TimeZone='Europe/Stockholm'; $1" | tail -1; }
kolla() { # namn, sql, förväntat
  local v; v="$(q "$2")"
  if [ "$v" = "$3" ]; then pass "$1"; else fail "$1" "fick '$v', väntade '$3'"; fi
}

# 15 min -> timme: timmens medel av fyra kvartar.
kolla "kvart till timme: 1500/1600/1700/1600 blir 1600" \
  "SELECT vind FROM h WHERE (floor(epoch(h) / 3600)::BIGINT % 5) = 0 LIMIT 1" "1600.0"
kolla "kvart till timme: last i timdata oförändrad" \
  "SELECT DISTINCT last FROM h" "2000.0"

# Sommartid: perioden är 7 296 UTC-timmar, och i svensk tid har dygnet då
# sommartiden börjar 23 timmar och dygnet då den slutar 25.
kolla "sommartid: 7 296 timmar, inga dubbletter" "SELECT count(DISTINCT h) || '/' || count(*) FROM h" "7296/7296"
kolla "sommartid: 30 mars har 23 timmar" "SELECT count(*) FROM h WHERE CAST(h AS DATE) = DATE '2025-03-30'" "23"
kolla "sommartid: 26 oktober har 25 timmar" "SELECT count(*) FROM h WHERE CAST(h AS DATE) = DATE '2025-10-26'" "25"
kolla "sommartid: mars 743 och oktober 745 timmar" \
  "SELECT string_agg(manad || ':' || n, ' ' ORDER BY manad) FROM (SELECT manad, count(*) n FROM h WHERE manad IN ('2025-03','2025-10') GROUP BY manad)" \
  "2025-03:743 2025-10:745"

# Skalning: tillskott = B19-profil x stoppad MW / installerad MW.
kolla "skalning: hög timme, låg nivå = 1768,5 x 0,8" \
  "SELECT round(tillskott, 3) FROM sh2 WHERE variant = 'profil' AND niva = 'låg' AND (floor(epoch(h) / 3600)::BIGINT % 5) = 0 LIMIT 1" "1414.8"
kolla "skalning: låg timme, hög nivå = 2436,6 x 0,05" \
  "SELECT round(tillskott, 3) FROM sh2 WHERE variant = 'profil' AND niva = 'hög' AND (floor(epoch(h) / 3600)::BIGINT % 5) = 1 LIMIT 1" "121.83"

# Kapning: medel(min(1, k x cf)) = 0,30 ger k = 2,5 (0,2 + 0,04k), och höga
# timmar kapas vid stoppad effekt.
# Var femte timme är 1460 av 7296 (0,2001), så k blir 2,5 inom rutnätets steg.
kolla "kapning: k = 2,5" "SELECT abs(k - 2.5) <= 0.002 FROM skala" "true"
kolla "kapning: skalad cf 0,30" "SELECT round(cf_skalad, 4) FROM skala" "0.3"
kolla "kapning: hög timme = stoppad effekt" \
  "SELECT round(max(tillskott), 1) FROM sh2 WHERE variant = 'cf30' AND niva = 'hög'" "2436.6"

# 70-procentsregeln och fylld: 0,7 x 2915 = 2040,5. Hög timme hög nivå:
# netto 100 + 1949,28 = 2049,28 >= 2040,5. Låg nivå: 100 + 1414,8 < 2040,5.
kolla "export_70 med maxBex" "SELECT DISTINCT round(export_70, 1) FROM h WHERE CAST(h AT TIME ZONE 'UTC' AS DATE) <> DATE '2025-02-01'" "2040.5"
kolla "fylld: hög nivå ja, låg nivå nej" \
  "SELECT string_agg(niva || ':' || fylld, ' ' ORDER BY niva) FROM (SELECT DISTINCT niva, fylld FROM sh2 WHERE variant = 'profil' AND (floor(epoch(h) / 3600)::BIGINT % 5) = 0 AND CAST(h AT TIME ZONE 'UTC' AS DATE) <> DATE '2025-02-01')" \
  "hög:true låg:false"
kolla "saknas_MW: låg nivå hög timme = 2040,5 - 1514,8" \
  "SELECT round(saknas_mw, 1) FROM sh2 WHERE variant = 'profil' AND niva = 'låg' AND (floor(epoch(h) / 3600)::BIGINT % 5) = 0 LIMIT 1" "525.7"

# Ledtid med jämn fördelning, 73,4 verk per beslutsår: med 3 år står
# 2021 års kohort i drift 2025 och 2022 års kommer in linjärt under året. Med
# 5 år är inget verk i drift 2025.
kolla "ledtid 3 år: årets första timme 73,4 av 393 verk" \
  "SELECT round(andel_i_drift * 393, 1) FROM sh2 WHERE variant = 'ledtid3' AND niva = 'låg' ORDER BY h LIMIT 1" "73.4"
kolla "ledtid 3 år: 1 juli halvvägs för 2022 års kohort" \
  "SELECT round(andel_i_drift * 393)::INT FROM sh2 WHERE variant = 'ledtid3' AND niva = 'låg' AND h = TIMESTAMPTZ '2025-07-02 12:00:00+02'" "110"
# Årets första UTC-timme är en timme in i 2022 års rampning (svensk nyårsnatt
# är 23:00 UTC), därav 73,4/8760 extra.
kolla "ledtid 3 år: tillskott = andel x profil (låg vindtimme, cf 0,05)" \
  "SELECT round(tillskott, 3) FROM sh2 WHERE variant = 'ledtid3' AND niva = 'låg' ORDER BY h LIMIT 1" \
  "$(duckdb -noheader -list -c "SELECT round((73.4 + 73.4 / 8760) / 393 * 1768.5 * 0.05, 3)" | tail -1)"
kolla "ledtid 5 år: inget i drift 2025" \
  "SELECT max(tillskott) FROM sh2 WHERE variant = 'ledtid5'" "0.0"

# NTC-reserven och luckloggen: 2025-02-01 saknar maxBex för fyra gränser.
kolla "NTC-reserv: 0,7 x 3215 det dygnet" \
  "SELECT DISTINCT round(export_70, 1) FROM h WHERE CAST(h AT TIME ZONE 'UTC' AS DATE) = DATE '2025-02-01'" "2250.5"
kolla "NTC-reserv: 24 timmar per gräns" \
  "SELECT string_agg(DISTINCT reserv_timmar::VARCHAR, ',') FROM read_json('viz/data/se4/kapacitet.json')" "24"
kolla "luckor: maxBex SE_4>DK_2 saknar 24 timmar" \
  "SELECT saknade FROM read_json('viz/data/se4/luckor.json') WHERE serie = 'maxBex SE_4>DK_2'" "24"
kolla "luckor: SE_3-gränsen räknas inte som export" \
  "SELECT count(*) FROM read_json('viz/data/se4/luckor.json') WHERE serie = 'maxBex SE_4>SE_3'" "0"

# Transit: min(800, 900) / 900.
kolla "transit: andel per timme 0,8889" "SELECT andel_per_timme FROM read_json('viz/data/se4/transit.json')" "0.8889"

# Kontrollen mot Energiföretagen ska flagga avvikelser över 5 %.
kolla "kontroll: syntetiska siffror flaggas" "SELECT flagga FROM read_json('viz/data/se4/kontroll.json')" "true"

if [ "$fails" = 0 ]; then echo "Alla SE4-tester gröna."
else echo "$fails test misslyckades." >&2; exit 1; fi
