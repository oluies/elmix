#!/usr/bin/env bash
# Exporterar gränsöverskridande handel (cross-border trade) och vindstatistik
# per elområde till viz/data/granser-data.js för granser.html.
#
#   trade: inkommande/utgående energi (TWh) per zon, granne och år ur de
#          FYSISKA flödena (A11, raw_flows). Import positiv, export negativ,
#          precis som i raw_flows. Timmedel först, så kvarts- och timdata
#          väger lika (samma grepp som export-consumption.sh).
#   tradeM: samma flöden per månad i GWh (zon, granne, månad).
#   wind:  timvis vindproduktion per zon och år: lägsta timme, timmar under
#          1/2/5 % av installerad effekt, antal perioder under 5 %, längsta.
#   daily: utfall per dygn i % av installerad effekt, vind och kärnkraft,
#          per zon och år (doff = dygn sedan 1 jan, bara hela dygn). cap:
#          effekten bakom.
#   brott: nivåbrott i vindens dygnsmedel per zon (viz/granser-brott.sql).
#          Kräver DuckDB-tillägget cpt; saknas det blir listan tom och sidan
#          döljer avsnittet. Tyskland (z = DE) kommer från Energy-Charts
#          (viz/vind_de_build.py) och utelämnas om hämtningen fallerar.
#
# Installerad effekt: ENTSO-E A68 (data/raw/capacity, Wind Onshore+Offshore)
# eller årets 99,9-percentil av timeffekten avrundad uppåt till närmaste 100 MW,
# det som är högst. cap_src: 'A68', 'p999' (A68 saknas) eller 'p999>A68' (A68
# finns men är lägre än det uppmätta; a68_mw visar då A68-värdet).
# A68 läses direkt ur rådatan: transform.sql rörs inte för en enda sida.
#
# Kör från projektroten efter transform: ./viz/export-granser.sh
set -euo pipefail
cd "$(dirname "$0")/.."

# read_parquet på en tom glob fäller hela skriptet, så kapacitetstabellen
# byggs tom när A68 inte hämtats än (lokalt, eller innan första CI-körningen).
if ls data/raw/capacity/*.parquet >/dev/null 2>&1; then
  CAP_SQL="SELECT zone, year(ts) AS y,
             CASE WHEN psr_type = 'Nuclear' THEN 'k' ELSE 'v' END AS slag,
             sum(mw) AS cap_mw
           FROM read_parquet('data/raw/capacity/*.parquet')
           WHERE psr_type IN ('Wind Onshore', 'Wind Offshore', 'Nuclear')
           GROUP BY ALL HAVING sum(mw) > 0"
else
  CAP_SQL="SELECT NULL::VARCHAR AS zone, NULL::INTEGER AS y, NULL::VARCHAR AS slag,
             NULL::DOUBLE AS cap_mw WHERE false"
fi

mkdir -p viz/data
duckdb -readonly elmix.duckdb <<SQL
-- År- och dygnsgränser i svensk tid, oavsett skalets TZ (CI kör UTC).
LOAD icu;
SET TimeZone = 'Europe/Stockholm';

CREATE TEMP TABLE cap AS $CAP_SQL;

-- Timvis medeleffekt per zon och kraftslag (v = vind, k = kärnkraft).
-- fct_gen.mwh är periodviktad, så summan per timme = timmens medeleffekt i MW
-- oavsett om källan är kvart eller timme.
CREATE TEMP TABLE hy AS
SELECT zone, CASE kraftslag WHEN 'Vind' THEN 'v' ELSE 'k' END AS slag,
       date_trunc('hour', ts) AS ts_h, year(date_trunc('hour', ts)) AS y,
       sum(mwh) AS mw
FROM fct_gen WHERE kraftslag IN ('Vind', 'Kärnkraft') AND year(ts) >= 2024
GROUP BY ALL;

-- Installerad effekt per zon, kraftslag och år.
CREATE TEMP TABLE capy AS
SELECT z.zone, z.slag, z.y,
  -- Det högsta av A68 och uppskattningen: A68 kan ligga efter utbyggnaden
  -- (SE1 2026: 2 278 MW i A68 mot ~2 700 MW uppmätt), och en effekt under
  -- det uppmätta ger utfall över 100 %.
  greatest(COALESCE(c.cap_mw, 0), ceil(z.p999 / 100) * 100) AS cap_mw,
  CASE WHEN c.cap_mw IS NULL THEN 'p999'
       WHEN c.cap_mw >= ceil(z.p999 / 100) * 100 THEN 'A68'
       ELSE 'p999>A68' END AS cap_src,
  CAST(c.cap_mw AS INTEGER) AS a68_mw
-- 99,9-percentilen i stället för max: enstaka felrapporterade spikar i
-- A75 (t.ex. en SE2-timme på 7 700 MW 2026) blåser annars upp effekten.
-- Zoner utan kraftslaget (kärnkraft utanför SE3) har p999 ~ 0 och filtreras.
FROM (SELECT zone, slag, y, quantile_cont(mw, 0.999) AS p999 FROM hy GROUP BY ALL) z
LEFT JOIN cap c ON c.zone = z.zone AND c.y = z.y AND c.slag = z.slag
WHERE z.p999 > 10;

COPY (
  -- Grannen är den del av gränssträngen som inte är zonen själv
  -- ("NO_1>SE_3" i SE_3 -> NO_1). Timmedel per gräns, sedan in/ut-summor.
  WITH h AS (
    SELECT zone, border, date_trunc('hour', ts) AS ts_h, avg(mw) AS mw
    FROM raw_flows WHERE year(ts) >= 2024 GROUP BY ALL
  ),
  nb AS (
    SELECT zone, year(ts_h) AS y, ts_h, mw,
      CASE WHEN split_part(border, '>', 1) = zone THEN split_part(border, '>', 2)
           ELSE split_part(border, '>', 1) END AS granne
    FROM h
  )
  SELECT zone AS z, y, granne AS nb,
         round(sum(greatest(mw, 0)) / 1e6, 3)  AS in_twh,
         round(sum(greatest(-mw, 0)) / 1e6, 3) AS ut_twh
  FROM nb GROUP BY ALL ORDER BY z, y, nb
) TO 'viz/data/granser-trade.json' (FORMAT json, ARRAY true);

COPY (
  -- Samma flöden per månad (GWh): in- och utgående per zon och granne.
  WITH h AS (
    SELECT zone, border, date_trunc('hour', ts) AS ts_h, avg(mw) AS mw
    FROM raw_flows WHERE year(ts) >= 2024 GROUP BY ALL
  ),
  nb AS (
    SELECT zone, strftime(ts_h, '%Y-%m') AS m, mw,
      CASE WHEN split_part(border, '>', 1) = zone THEN split_part(border, '>', 2)
           ELSE split_part(border, '>', 1) END AS granne
    FROM h
  )
  SELECT zone AS z, granne AS nb, m,
         round(sum(greatest(mw, 0)) / 1e3, 1)  AS in_gwh,
         round(sum(greatest(-mw, 0)) / 1e3, 1) AS ut_gwh
  FROM nb GROUP BY ALL ORDER BY z, nb, m
) TO 'viz/data/granser-trade-m.json' (FORMAT json, ARRAY true);

COPY (
  WITH hv AS (SELECT * FROM hy WHERE slag = 'v'),
  cv AS (SELECT * FROM capy WHERE slag = 'v'),
  f AS (
    SELECT hv.*, cv.cap_mw, cv.cap_src, cv.a68_mw, hv.mw < 0.05 * cv.cap_mw AS low,
      lag(hv.ts_h) OVER w AS pts,
      lag(hv.mw < 0.05 * cv.cap_mw) OVER w AS plow
    FROM hv JOIN cv USING (zone, y)
    WINDOW w AS (PARTITION BY hv.zone, hv.y ORDER BY hv.ts_h)
  ),
  -- Ö-numrering: en ny period börjar när timmen är låg och föregående inte
  -- var det, eller när det saknas timmar emellan.
  g AS (
    SELECT *, sum(CASE WHEN low AND (plow IS DISTINCT FROM true
                         OR ts_h - pts > INTERVAL 1 HOUR) THEN 1 ELSE 0 END)
              OVER (PARTITION BY zone, y ORDER BY ts_h) AS isl
    FROM f
  ),
  ep AS (
    SELECT zone, y, isl, count(*) AS len, min(ts_h) AS start
    FROM g WHERE low GROUP BY ALL
  ),
  eps AS (
    SELECT zone, y, count(*) AS ep5, count(*) FILTER (WHERE len >= 24) AS ep24,
           max(len) AS longest_h, first(start ORDER BY len DESC, start) AS longest_start
    FROM ep GROUP BY ALL
  ),
  st AS (
    SELECT zone, y, any_value(cap_mw) AS cap_mw, any_value(cap_src) AS cap_src,
      any_value(a68_mw) AS a68_mw,
      count(*) AS timmar, avg(mw) AS mean_mw,
      min(mw) AS min_mw, arg_min(ts_h, mw) AS min_ts,
      count(*) FILTER (WHERE mw <= 0.5)                AS h0,
      count(*) FILTER (WHERE mw < 0.01 * cap_mw)       AS h1,
      count(*) FILTER (WHERE mw < 0.02 * cap_mw)       AS h2,
      count(*) FILTER (WHERE mw < 0.05 * cap_mw)       AS h5,
      max(CAST(ts_h AS DATE))                          AS sista
    FROM g GROUP BY ALL
  )
  SELECT st.zone AS z, st.y, CAST(st.cap_mw AS INTEGER) AS cap_mw, st.cap_src, st.a68_mw,
         st.timmar, round(st.mean_mw) AS mean_mw, round(st.min_mw) AS min_mw,
         strftime(st.min_ts, '%Y-%m-%d %H:00') AS min_ts,
         st.h0, st.h1, st.h2, st.h5,
         COALESCE(eps.ep5, 0) AS ep5, COALESCE(eps.ep24, 0) AS ep24,
         COALESCE(eps.longest_h, 0) AS longest_h,
         strftime(eps.longest_start, '%Y-%m-%d %H:00') AS longest_start,
         strftime(st.sista, '%Y-%m-%d') AS sista
  FROM st LEFT JOIN eps USING (zone, y)
  ORDER BY z, y
) TO 'viz/data/granser-wind.json' (FORMAT json, ARRAY true);
COPY (
  -- Utfall per dygn i procent av årets installerade effekt, en rad per zon,
  -- kraftslag och år: doff = dygn sedan 1 jan, cf = utfall i %. Månadsmedel
  -- räknas i sidan.
  WITH d AS (
    SELECT hy.zone, hy.slag, hy.y, CAST(hy.ts_h AS DATE) AS dag,
           avg(hy.mw) / any_value(capy.cap_mw) * 100 AS cf
    FROM hy JOIN capy USING (zone, slag, y)
    GROUP BY ALL
    -- Bara (nästan) hela dygn: innevarande dygn vid uppdateringen har annars
    -- bara några timmar. 23 släpper igenom dygnet då sommartiden börjar.
    HAVING count(*) >= 23
  )
  SELECT zone AS z, slag AS k, y,
         -- doff = dygn sedan 1 januari år y. Saknade dygn blir luckor i
         -- stället för att resten av serien förskjuts.
         list(date_diff('day', CAST(make_date(y, 1, 1) AS DATE), dag) ORDER BY dag) AS doff,
         list(round(cf, 1) ORDER BY dag) AS cf
  FROM d GROUP BY ALL ORDER BY z, k, y
) TO 'viz/data/granser-daily.json' (FORMAT json, ARRAY true);

COPY (
  SELECT zone AS z, slag AS k, y, CAST(cap_mw AS INTEGER) AS cap_mw, cap_src, a68_mw
  FROM capy ORDER BY z, k, y
) TO 'viz/data/granser-cap.json' (FORMAT json, ARRAY true);
SQL

# Nivåbrotten körs i en egen session: cpt är ett community-tillägg som laddas
# ner, och ett nätfel där får inte stoppa resten av sidan.
. viz/retry.sh
python3 viz/vind_de_build.py viz/data/vind-de.csv docs/data/granser-data.js || {
  echo "VARNING: tysk vinddata saknas – nivåbrotten visas utan Tyskland" >&2
  echo 'dag,mw' > viz/data/vind-de.csv
}
brott() {
  duckdb -bail -readonly elmix.duckdb <<SQL
LOAD icu;
SET TimeZone = 'Europe/Stockholm';
INSTALL cpt FROM community;
LOAD cpt;
CREATE TEMP TABLE vd AS
WITH h AS (
  SELECT zone, date_trunc('hour', ts) AS ts_h, sum(mwh) AS mw
  FROM fct_gen WHERE kraftslag = 'Vind' AND year(ts) >= 2024 GROUP BY ALL
)
-- Bara (nästan) hela dygn, som i daily ovan.
SELECT zone, CAST(ts_h AS DATE) AS dag, avg(mw) AS mw
FROM h GROUP BY ALL HAVING count(*) >= 23
UNION ALL
SELECT 'DE', dag, mw FROM read_csv('viz/data/vind-de.csv', header = true,
                                   columns = {'dag': 'DATE', 'mw': 'DOUBLE'});
.read viz/granser-brott.sql
COPY (SELECT * FROM brott ORDER BY z = 'DE', z) TO 'viz/data/granser-brott.json' (FORMAT json, ARRAY true);
SQL
}
retry brott || {
  echo "VARNING: nivåbrotten (cpt) kunde inte beräknas – avsnittet döljs" >&2
  echo '[]' > viz/data/granser-brott.json
}

{
  printf 'window.elmixGranser = { updated: "%s", trade: ' "$(date -u +%Y-%m-%d)"
  cat viz/data/granser-trade.json
  printf ', tradeM: '
  cat viz/data/granser-trade-m.json
  printf ', wind: '
  cat viz/data/granser-wind.json
  printf ', daily: '
  cat viz/data/granser-daily.json
  printf ', cap: '
  cat viz/data/granser-cap.json
  printf ', brott: '
  cat viz/data/granser-brott.json
  printf ' };\n'
} > viz/data/granser-data.js

echo "skrev viz/data/granser-data.js ($(wc -c < viz/data/granser-data.js) byte)"
