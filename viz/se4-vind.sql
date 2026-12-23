-- se4-vind.sql
-- SE4: kommunalt stoppad vindkraft mot 70-procentsregeln, timvis från
-- 2025-01-01 till senaste timme där produktion och last finns.
-- Körs av ./mill Elmix.scala se4 (samma skriptkörare som transform, som
-- tar bort allt efter två bindestreck på varje rad och delar på semikolon).
-- Skriv därför aldrig två bindestreck i en sträng.
-- Läser data/raw/{generation,load,flows,capacity,maxbex}/SE_4_*.parquet och
-- skriver JSON till viz/data/se4/, som viz/render-se4-vind.py ritar.
--
-- Tid: rådatan är TIMESTAMPTZ i UTC. Timmar bildas på epoch (heltal sekunder
-- / 3600), aldrig med date_trunc i lokal tid: när sommartiden slutar finns
-- lokal 02:00 två gånger, och en lokal trunkering kan slå ihop dem. Månad och
-- år räknas i svensk tid. Lägg aldrig semikolon i kommentarer (skriptkörarna
-- delar på dem).

LOAD icu;
SET TimeZone = 'Europe/Stockholm';

------------------------------------------------------------------
-- Antaganden
------------------------------------------------------------------
-- 393 stoppade verk: 367 för 2021-2025 (Green Power Sweden) och 26 för första
-- halvåret 2026. Effekt per verk 4,5 MW (låg) och 6,2 MW (hög).
CREATE OR REPLACE TABLE scen AS
SELECT * FROM (VALUES ('låg', 393 * 4.5), ('hög', 393 * 6.2)) t(niva, stoppad_mw);

-- Beslutsår för de stoppade verken. Bara totalen 2021-2025 är känd, så den
-- fördelas jämnt (antagande, märkt på sidan): 73,4 verk per år.
CREATE OR REPLACE TABLE kohort AS
SELECT ar, CASE WHEN ar = 2026 THEN 26.0 ELSE 367 / 5.0 END AS verk
FROM (VALUES (2021), (2022), (2023), (2024), (2025), (2026)) t(ar);

-- Varianter: 'profil' och 'cf30' räknar med alla 393 verk i drift (övre gräns).
-- 'ledtid3' och 'ledtid5' tar med byggtiden: en kohort antas beslutad jämnt
-- över sitt år och kommer därför i drift jämnt över året beslutsår + ledtid.
CREATE OR REPLACE TABLE variant AS
SELECT * FROM (VALUES ('profil', 'profil', 0), ('cf30', 'cf30', 0),
                      ('ledtid3', 'profil', 3), ('ledtid5', 'profil', 5)) t(variant, profil, ledtid);

-- Känsligheten skalar profilen till denna årskapacitetsfaktor.
CREATE OR REPLACE TABLE param AS SELECT 0.30 AS cf_mal, 0.70 AS regel;

-- Nominell max-NTC per exportgräns, används bara för timmar där JAO saknar
-- maxBex. Varje sådan timme räknas i kap_kalla och märks på sidan.
CREATE OR REPLACE TABLE ntc AS
SELECT * FROM (VALUES ('SE_4>DK_2', 1300.0), ('SE_4>DE_LU', 615.0),
                      ('SE_4>PL', 600.0), ('SE_4>LT', 700.0)) t(border, mw);

-- Energiföretagen, Energiåret 2025: SE4 vind och total produktion, TWh.
CREATE OR REPLACE TABLE referens AS
SELECT * FROM (VALUES (2025, 'vind', 5.5), (2025, 'produktion', 9.9)) t(ar, serie, twh);

CREATE OR REPLACE MACRO timme(ts) AS to_timestamp(floor(epoch(ts) / 3600) * 3600);

------------------------------------------------------------------
-- Timserier. Kvart -> timme som medel av periodens värden (MW).
------------------------------------------------------------------
CREATE OR REPLACE TABLE gen_h AS
WITH q AS (
  SELECT ts, psr_type, sum(mw) AS mw
  FROM read_parquet('data/raw/generation/SE_4_*.parquet') GROUP BY ALL
)
SELECT timme(ts) AS h, psr_type, avg(mw) AS mw, count(*) AS n FROM q GROUP BY ALL;

CREATE OR REPLACE TABLE load_h AS
SELECT timme(ts) AS h, avg(mw) AS mw, count(*) AS n
FROM read_parquet('data/raw/load/SE_4_*.parquet') GROUP BY ALL;

CREATE OR REPLACE TABLE flow_h AS
SELECT timme(ts) AS h, border, avg(mw) AS mw, count(*) AS n
FROM read_parquet('data/raw/flows/SE_4_*.parquet') GROUP BY ALL;

CREATE OR REPLACE TABLE maxbex_h AS
SELECT timme(ts) AS h, border, avg(mw) AS mw, count(*) AS n
FROM read_parquet('data/raw/maxbex/SE_4_*.parquet')
WHERE border IN (SELECT border FROM ntc) GROUP BY ALL;

-- Perioden: första UTC-timmen 2025 till sista timmen där både produktion och
-- last finns. 2025-filerna börjar 00:00 UTC, alltså 01:00 svensk tid.
CREATE OR REPLACE TABLE period AS
SELECT TIMESTAMPTZ '2025-01-01 00:00:00+00' AS fr,
       least((SELECT max(h) FROM gen_h), (SELECT max(h) FROM load_h)) AS till;

CREATE OR REPLACE TABLE grid AS
SELECT unnest(generate_series((SELECT fr FROM period), (SELECT till FROM period),
                              INTERVAL 1 HOUR)) AS h;

------------------------------------------------------------------
-- Installerad vind per år: A68, eller årets 99,9-percentil avrundad uppåt
-- till 100 MW om den är högre (samma regel som export-granser.sh).
------------------------------------------------------------------
CREATE OR REPLACE TABLE inst AS
WITH a68 AS (
  SELECT year(ts) AS ar, sum(mw) AS mw
  FROM read_parquet('data/raw/capacity/SE_4_*.parquet')
  WHERE psr_type = 'Wind Onshore' GROUP BY ALL
),
p AS (
  SELECT year(h) AS ar, quantile_cont(mw, 0.999) AS p999
  FROM gen_h WHERE psr_type = 'Wind Onshore' GROUP BY ALL
)
SELECT p.ar, greatest(COALESCE(a.mw, 0), ceil(p.p999 / 100) * 100) AS mw,
       CASE WHEN a.mw IS NULL THEN 'p999'
            WHEN a.mw >= ceil(p.p999 / 100) * 100 THEN 'A68'
            ELSE 'p999>A68' END AS kalla,
       a.mw AS a68_mw
FROM p LEFT JOIN a68 a USING (ar);

------------------------------------------------------------------
-- Timtabellen
------------------------------------------------------------------
CREATE OR REPLACE TABLE kap AS
SELECT g.h, n.border, COALESCE(m.mw, n.mw) AS mw, m.mw IS NULL AS reserv
FROM grid g CROSS JOIN ntc n LEFT JOIN maxbex_h m ON m.h = g.h AND m.border = n.border;

CREATE OR REPLACE TABLE h AS
WITH prod AS (
  SELECT h, sum(mw) AS prod, sum(mw) FILTER (WHERE psr_type = 'Wind Onshore') AS vind
  FROM gen_h GROUP BY h
),
fl AS (
  SELECT h,
    -- Export negativ i flows: utlandsexporten är minus summan av SE_4>X.
    -sum(mw) FILTER (WHERE border IN (SELECT border FROM ntc)) AS export_mw,
    sum(mw) FILTER (WHERE border = 'SE_3>SE_4') AS se3_mw
  FROM flow_h GROUP BY h
),
k AS (
  SELECT h, sum(mw) AS kap_mw, count(*) FILTER (WHERE reserv) AS reserv_granser
  FROM kap GROUP BY h
)
SELECT g.h, year(g.h) AS ar, strftime(g.h, '%Y-%m') AS manad,
       p.prod, p.vind, l.mw AS last, p.prod - l.mw AS netto,
       i.mw AS inst_mw, p.vind / i.mw AS cf,
       k.kap_mw, k.reserv_granser, (SELECT regel FROM param) * k.kap_mw AS export_70,
       f.export_mw, f.se3_mw
FROM grid g
LEFT JOIN prod p USING (h)
LEFT JOIN load_h l USING (h)
LEFT JOIN fl f USING (h)
LEFT JOIN k USING (h)
LEFT JOIN inst i ON i.ar = year(g.h);

------------------------------------------------------------------
-- Känslighetens skalfaktor per år: k så att medel(min(1, k*cf)) = cf_mal.
-- Rutnät 0,500-4,000 i steg 0,001, närmaste träff.
------------------------------------------------------------------
CREATE OR REPLACE TABLE skala AS
WITH kg AS (SELECT unnest(range(500, 4001)) / 1000.0 AS k),
s AS (
  SELECT ar, k, avg(least(1.0, k * cf)) AS cf_s
  FROM h CROSS JOIN kg WHERE cf IS NOT NULL GROUP BY ALL
)
SELECT s.ar, arg_min(k, abs(cf_s - (SELECT cf_mal FROM param))) AS k,
       arg_min(cf_s, abs(cf_s - (SELECT cf_mal FROM param))) AS cf_skalad,
       any_value(f.cf_faktisk) AS cf_faktisk
FROM s JOIN (SELECT ar, avg(cf) AS cf_faktisk FROM h GROUP BY ar) f USING (ar)
GROUP BY s.ar;

-- Andel av de 393 verken i drift per timme och ledtid. En kohort går från 0
-- till 1 linjärt över året beslutsår + ledtid (svensk tid).
CREATE OR REPLACE TABLE i_drift AS
SELECT g.h, l.ledtid,
       sum(k.verk * greatest(0.0, least(1.0,
         (epoch(g.h) - epoch(make_timestamptz(k.ar + l.ledtid, 1, 1, 0, 0, 0, 'Europe/Stockholm')))
         / (epoch(make_timestamptz(k.ar + l.ledtid + 1, 1, 1, 0, 0, 0, 'Europe/Stockholm'))
            - epoch(make_timestamptz(k.ar + l.ledtid, 1, 1, 0, 0, 0, 'Europe/Stockholm'))))))
         / (SELECT sum(verk) FROM kohort) AS andel
FROM grid g CROSS JOIN (SELECT DISTINCT ledtid FROM variant WHERE ledtid > 0) l CROSS JOIN kohort k
GROUP BY g.h, l.ledtid;

-- Scenario per timme. profil 'profil' = faktisk B19-profil skalad till
-- stoppad effekt. 'cf30' = profilen skalad till cf_mal och kapad vid 1.
-- Med ledtid skalas stoppad effekt dessutom med andelen verk i drift.
CREATE OR REPLACE TABLE sh AS
SELECT h.h, h.ar, h.manad, s.niva, v.variant, s.stoppad_mw,
       COALESCE(d.andel, 1.0) AS andel_i_drift,
       COALESCE(d.andel, 1.0) * CASE v.profil
         WHEN 'profil' THEN s.stoppad_mw * h.cf
         ELSE s.stoppad_mw * least(1.0, sk.k * h.cf) END AS tillskott,
       h.netto, h.export_70
FROM h
CROSS JOIN scen s
CROSS JOIN variant v
LEFT JOIN skala sk USING (ar)
LEFT JOIN i_drift d ON d.h = h.h AND d.ledtid = v.ledtid
WHERE h.netto IS NOT NULL AND h.cf IS NOT NULL;

CREATE OR REPLACE TABLE sh2 AS
SELECT *, netto + tillskott AS netto_scen,
       netto + tillskott >= export_70 AS fylld,
       greatest(0, export_70 - (netto + tillskott)) AS saknas_mw
FROM sh;

------------------------------------------------------------------
-- Utdata
------------------------------------------------------------------
-- Tabell per år och scenario. Raden 'utan' är dagens netto utan tillskott.
COPY (
  WITH bas AS (
    SELECT ar, 'utan' AS niva, 'faktiskt' AS variant, NULL::DOUBLE AS stoppad_mw,
           NULL::DOUBLE AS twh, NULL::DOUBLE AS medel_gw,
           avg((netto >= export_70)::INT) AS andel_fylld,
           quantile_cont(greatest(0, export_70 - netto), [0.1, 0.5, 0.9]) AS p, count(*) AS timmar
    FROM h WHERE netto IS NOT NULL AND export_70 IS NOT NULL GROUP BY ar
  ),
  sc AS (
    SELECT ar, niva, variant, avg(stoppad_mw * andel_i_drift),
           sum(tillskott) / 1e6, avg(tillskott) / 1e3,
           avg(fylld::INT), quantile_cont(saknas_mw, [0.1, 0.5, 0.9]), count(*)
    FROM sh2 WHERE export_70 IS NOT NULL GROUP BY ar, niva, variant
  )
  SELECT ar, niva, variant, round(stoppad_mw, 1) AS stoppad_mw, round(twh, 3) AS twh, round(medel_gw, 3) AS medel_gw,
         round(andel_fylld, 4) AS andel_fylld,
         round(p[1]) AS p10_saknas, round(p[2]) AS p50_saknas, round(p[3]) AS p90_saknas, timmar
  FROM (SELECT * FROM bas UNION ALL SELECT * FROM sc)
  ORDER BY ar, niva = 'utan' DESC, niva,
           list_position(['profil', 'ledtid3', 'ledtid5', 'cf30'], variant)
) TO 'viz/data/se4/tabell.json' (FORMAT json, ARRAY true);

-- Tillskott per månad (svensk tid), TWh.
COPY (
  SELECT manad, niva, variant, round(sum(tillskott) / 1e6, 4) AS twh, count(*) AS timmar
  FROM sh2 GROUP BY ALL ORDER BY manad, niva, variant
) TO 'viz/data/se4/manad.json' (FORMAT json, ARRAY true);

-- Varaktighetskurvor över hela perioden, varje serie sorterad för sig och
-- samplad i 501 punkter (0 = högsta timmen). export_70 som P10/P50/P90.
COPY (
  WITH s AS (
    SELECT 'netto' AS serie, netto AS v FROM h WHERE netto IS NOT NULL AND cf IS NOT NULL
    UNION ALL
    SELECT 'netto_' || niva, netto_scen FROM sh2 WHERE variant = 'profil'
    UNION ALL
    SELECT 'netto_cf30_' || niva, netto_scen FROM sh2 WHERE variant = 'cf30'
    UNION ALL
    SELECT 'netto_ledtid3_' || niva, netto_scen FROM sh2 WHERE variant = 'ledtid3'
    UNION ALL
    SELECT 'netto_ledtid5_' || niva, netto_scen FROM sh2 WHERE variant = 'ledtid5'
    UNION ALL
    SELECT 'export_70', export_70 FROM h WHERE netto IS NOT NULL AND cf IS NOT NULL AND export_70 IS NOT NULL
  ),
  r AS (
    SELECT serie, v, row_number() OVER (PARTITION BY serie ORDER BY v DESC) - 1 AS i,
           count(*) OVER (PARTITION BY serie) AS n
    FROM s
  ),
  q AS (SELECT unnest(range(0, 501)) AS j)
  -- Punkt j av 500 = timmen på plats round(j/500 x (n-1)) i fallande ordning.
  SELECT serie, list(round(v) ORDER BY j) AS mw
  FROM r JOIN q ON r.i = round(q.j / 500.0 * (r.n - 1))
  GROUP BY serie ORDER BY serie
) TO 'viz/data/se4/varaktighet.json' (FORMAT json, ARRAY true);

-- Kontroll mot Energiföretagen, perioden, installerad effekt och skalning.
COPY (
  WITH ar AS (
    SELECT ar, sum(vind) / 1e6 AS vind_twh, sum(prod) / 1e6 AS prod_twh,
           sum(last) / 1e6 AS last_twh, count(*) AS timmar,
           count(*) FILTER (WHERE vind IS NOT NULL) AS timmar_vind,
           quantile_cont(export_70, [0.1, 0.5, 0.9]) AS e70,
           sum(reserv_granser) AS reserv_granstimmar
    FROM h GROUP BY ar
  )
  SELECT a.ar, a.timmar, a.timmar_vind,
         round(a.vind_twh, 3) AS vind_twh, round(a.prod_twh, 3) AS prod_twh,
         round(a.last_twh, 3) AS last_twh,
         rv.twh AS ref_vind_twh, rp.twh AS ref_prod_twh,
         round(100 * (a.vind_twh / rv.twh - 1), 1) AS avvik_vind_pct,
         round(100 * (a.prod_twh / rp.twh - 1), 1) AS avvik_prod_pct,
         abs(a.vind_twh / rv.twh - 1) > 0.05 OR abs(a.prod_twh / rp.twh - 1) > 0.05 AS flagga,
         i.mw AS inst_mw, i.kalla AS inst_kalla, i.a68_mw,
         sk.k AS cf30_k, round(sk.cf_faktisk, 4) AS cf_faktisk, round(sk.cf_skalad, 4) AS cf_skalad,
         round(a.e70[1]) AS e70_p10, round(a.e70[2]) AS e70_p50, round(a.e70[3]) AS e70_p90,
         a.reserv_granstimmar,
         strftime((SELECT fr FROM period), '%Y-%m-%d %H:%M') AS fran,
         strftime((SELECT till FROM period), '%Y-%m-%d %H:%M') AS till
  FROM ar a
  LEFT JOIN referens rv ON rv.ar = a.ar AND rv.serie = 'vind'
  LEFT JOIN referens rp ON rp.ar = a.ar AND rp.serie = 'produktion'
  LEFT JOIN inst i ON i.ar = a.ar
  LEFT JOIN skala sk ON sk.ar = a.ar
  ORDER BY a.ar
) TO 'viz/data/se4/kontroll.json' (FORMAT json, ARRAY true);

-- Transit: hur stor del av SE4:s fysiska utlandsexport som motsvaras av
-- flödet SE3->SE4. 'per_timme' tar min(SE3->SE4, export) timme för timme,
-- 'kvot' är totalerna rakt av.
COPY (
  SELECT ar, round(sum(export_mw) / 1e6, 3) AS export_twh, round(sum(se3_mw) / 1e6, 3) AS se3_twh,
         round(sum(least(greatest(se3_mw, 0), greatest(export_mw, 0))) / nullif(sum(greatest(export_mw, 0)), 0), 4) AS andel_per_timme,
         round(sum(se3_mw) / nullif(sum(export_mw), 0), 4) AS kvot,
         count(*) FILTER (WHERE export_mw IS NOT NULL AND se3_mw IS NOT NULL) AS timmar
  FROM h GROUP BY ar ORDER BY ar
) TO 'viz/data/se4/transit.json' (FORMAT json, ARRAY true);

-- Dataluckor per serie: timmar utan värde i perioden, och ofullständiga timmar
-- (färre perioder än dygnets högsta antal, t.ex. 3 av 4 kvartar).
COPY (
  WITH serier AS (
    SELECT 'produktion ' || psr_type AS serie, h, n FROM gen_h
    UNION ALL SELECT 'last', h, n FROM load_h
    UNION ALL SELECT 'flöde ' || border, h, n FROM flow_h
    UNION ALL SELECT 'maxBex ' || border, h, n FROM maxbex_h
  ),
  inom AS (
    SELECT s.* FROM serier s, period p WHERE s.h BETWEEN p.fr AND p.till
  ),
  ofull AS (
    SELECT serie, count(*) FILTER (WHERE n < maxn) AS ofullstandiga
    FROM (SELECT *, max(n) OVER (PARTITION BY serie, CAST(h AS DATE)) AS maxn FROM inom)
    GROUP BY serie
  )
  SELECT i.serie, (SELECT count(*) FROM grid) AS forvantade,
         (SELECT count(*) FROM grid) - count(DISTINCT i.h) AS saknade,
         any_value(o.ofullstandiga) AS ofullstandiga,
         strftime(min(i.h), '%Y-%m-%d %H:%M') AS forsta, strftime(max(i.h), '%Y-%m-%d %H:%M') AS sista
  FROM inom i JOIN ofull o USING (serie)
  GROUP BY i.serie ORDER BY i.serie
) TO 'viz/data/se4/luckor.json' (FORMAT json, ARRAY true);

-- Kapacitetskälla per gräns: timmar med maxBex respektive NTC-reserv.
COPY (
  SELECT border, count(*) FILTER (WHERE NOT reserv) AS maxbex_timmar,
         count(*) FILTER (WHERE reserv) AS reserv_timmar,
         round(avg(mw)) AS medel_mw, round(quantile_cont(mw, 0.5)) AS median_mw
  FROM kap GROUP BY border ORDER BY border
) TO 'viz/data/se4/kapacitet.json' (FORMAT json, ARRAY true);
