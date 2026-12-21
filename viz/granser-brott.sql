-- Nivåbrott (changepoints) i vindproduktionen per elområde, med tillägget cpt
-- (duck-changepoint, PELT med kostnaden l2 = skift i medelvärdet).
-- Läses av viz/export-granser.sh. Indata: temptabellen vd(zone, dag, mw) med
-- dygnsmedel i MW. Utdata: temptabellen brott, en rad per zon.
--
-- Två val avgör resultatet, och båda behövs:
--   * Serien delas med sin standardavvikelse. BIC-straffet i cpt_pelt förutsätter
--     brus med varians 1; på rå MW blir varje dygn ett eget segment.
--   * Straffet 2 ln(n) skalas med (1+phi)/(1-phi), phi = korrelationen mellan
--     intilliggande dygn. Blåsiga dygn kommer i följd, och utan skalningen
--     tolkas varje väderläge som ett brott. Simulerat på AR(1)-serier utan brott
--     (phi 0,6, tre år, årsvåg) ger det falskt utslag i 2 % av de uppmätta serierna
--     och under 1 % av de säsongsjusterade.
-- Kortaste segment är 5 dygn. Straffet avgör ändå nästan allt: en topp på bara
-- fem dygn måste avvika drygt fyra standardavvikelser för att ge utslag.
-- MW används, inte procent av installerad effekt:
-- effekten är ett årsvärde och skulle lägga in konstgjorda steg vid årsskiften.

-- Säsongsjusterad serie: en årsharmonik per zon, anpassad med minsta kvadrat.
-- Zoner med mindre än två års data utelämnas, där går säsong och nivå inte isär.
CREATE TEMP TABLE vh AS
SELECT zone, dag, mw,
       cos(2 * pi() * date_diff('day', DATE '2024-01-01', dag) / 365.25) AS c,
       sin(2 * pi() * date_diff('day', DATE '2024-01-01', dag) / 365.25) AS s
FROM vd
WHERE zone IN (SELECT zone FROM vd GROUP BY zone HAVING count(*) >= 730 AND stddev(mw) > 0);

CREATE TEMP TABLE vfit AS
WITH k AS (
  SELECT zone, avg(c) AS mc, avg(s) AS ms, var_pop(c) AS vc, var_pop(s) AS vs,
         covar_pop(c, s) AS cs, covar_pop(mw, c) AS yc, covar_pop(mw, s) AS ys
  FROM vh GROUP BY zone
)
SELECT zone, mc, ms,
       (yc * vs - ys * cs) / (vc * vs - cs * cs) AS bc,
       (ys * vc - yc * cs) / (vc * vs - cs * cs) AS bs
FROM k;

CREATE TEMP TABLE vser AS
SELECT zone, 'm' AS typ, dag, mw AS x FROM vh
UNION ALL
SELECT zone, 'j', dag, mw - bc * (c - mc) - bs * (s - ms) FROM vh JOIN vfit USING (zone);

CREATE TEMP TABLE vseg AS
WITH l AS (
  SELECT *, lag(x) OVER (PARTITION BY zone, typ ORDER BY dag) AS fx FROM vser
),
p AS (
  SELECT zone, typ, stddev(x) AS sd, greatest(corr(x, fx), 0) AS phi, count(*) AS n,
         list(x ORDER BY dag) AS xs, list(dag ORDER BY dag) AS ds
  FROM l GROUP BY ALL
),
b AS (
  SELECT *, cpt_pelt(list_transform(xs, lambda v: v / sd), 'l2',
                     2 * ln(n) * (1 + phi) / (1 - phi), 5) AS bkps
  FROM p
)
-- fr = första dygnet på den nya nivån, till = sista. Positionerna är 1-baserade.
SELECT zone, typ,
       list_transform(cpt_segment_stats(xs, bkps), lambda g: {
         'fr': strftime(ds[g."start"], '%Y-%m-%d'),
         'till': strftime(ds[g."end"], '%Y-%m-%d'),
         'mw': round(g.mean)::INTEGER}) AS seg
FROM b;

CREATE TEMP TABLE brott AS
SELECT v.zone AS z,
       list(date_diff('day', DATE '2024-01-01', v.dag) ORDER BY v.dag)
         FILTER (WHERE v.typ = 'm') AS doff,
       list(round(v.x)::INTEGER ORDER BY v.dag) FILTER (WHERE v.typ = 'm') AS m,
       list(round(v.x)::INTEGER ORDER BY v.dag) FILTER (WHERE v.typ = 'j') AS j,
       (SELECT seg FROM vseg WHERE vseg.zone = v.zone AND typ = 'm') AS seg_m,
       (SELECT seg FROM vseg WHERE vseg.zone = v.zone AND typ = 'j') AS seg_j
FROM vser v GROUP BY v.zone;
