# elmix

[![CI](https://github.com/oluies/elmix/actions/workflows/ci.yml/badge.svg)](https://github.com/oluies/elmix/actions/workflows/ci.yml)

Hämtar elmarknadsdata för de fyra svenska elområdena (SE1–SE4) från
ENTSO-E och bygger analysunderlag (Parquet-marts) med DuckDB, plus en
webbvisualisering i Scala.js/Laminar med ECharts.

Rapporterna publiceras via GitHub Pages: https://oluies.github.io/elmix/
(interaktiv) och https://oluies.github.io/elmix/prerendered.html (statisk).

## Struktur

```
Elmix.scala         Mill single-file-script: hämtning, parsning, orkestrering
transform.sql       All analys (frusen – delas med Python-varianten)
seed_testdata.sql   Syntetisk rådata för röktest utan API-nyckel
viz/                Visualisering (eget Mill-projekt, rör inte rotscriptet)
  app/src/          Laminar-app + minimal ECharts-facade (Scala.js)
  ssr/render.mjs    Prerenderering till statisk SVG (ECharts Node-SSR)
  index.html        Interaktiv app (fungerar från file://)
  prerendered.html  Statisk variant, noll JS vid visning
data/raw/           Hämtad/seedad rådata per zon och år (Parquet)
data/marts/         Sex analysmarts (Parquet)
```

## Pipeline

Kräver Mill 1.1+ och DuckDB CLI.

```bash
export ENTSOE_API_KEY=...                                # nyckel från transparency.entsoe.eu
./mill Elmix.scala fetch --start 2016 --end 2026 --data all
./mill Elmix.scala transform                             # bygger data/marts/*.parquet
./mill Elmix.scala pca                                   # PCA på produktionsmixen
```

`fetch` är inkrementell (befintliga Parquet hoppas över) och pausar 2 s
mellan API-anrop. Alla fyra zonerna hämtas alltid; varje zon/år blir en
egen Parquet-fil. Med `--inkrementell` hämtas bara de senaste månaderna
(plus en roterande äldre månad) och slås ihop med årets befintliga fil -
så sköter den dagliga uppdateringen innevarande år.

`pca` läser `fct_gen` ur `elmix.duckdb` (kör `transform` först) och gör en
PCA på den **kvartsvisa** produktionsmixen (kraftslagsandelar) per zon från
15-min-eran (2 dec 2025→). Eftersom DuckDB saknar egenvärdesberäkning ligger
detta som ett medvetet undantag i Elmix.scala – en ren, funktionell
Jacobi-rotation utan externt linjäralgebra-beroende (samma kärna återanvänds
klientsidan via Scala.js, se nedan).
Resultat: `data/marts/pca_explained.parquet` (förklarad varians per
komponent), `pca_loadings.parquet` (kraftslagens vikt per komponent) och
`pca_scores.parquet` (varje timmes projektion på PC1/PC2, för biplot).

`./mill Elmix.scala test` kör ett fristående självtest av PCA-kärnan
(egenvärden mot analytiskt kända värden, rekonstruktion VΛVᵀ, ortonormala
egenvektorer, singulära fall). Kräver ingen data.

### Röktest utan API-nyckel

```bash
mkdir -p data/raw/generation data/raw/prices data/raw/flows data/raw/imbalance data/marts
duckdb < seed_testdata.sql        # syntetisk data för SE1–SE4
./mill Elmix.scala transform
```

Förväntat: sex marts i `data/marts/`, `capture_rate < 1` för Vind och
~1 för Kärnkraft i `mart_capture`, icke-tom `mart_changepoints`.

## Visualisering

15-min-rapporten (från 2 dec 2025), två varianter:

- **Interaktiv** (`index.html`): zonväljare + tidslinje (pris & vindandel)
  med tidsreglage (`dataZoom`). PCA på den kvartsvisa produktionsmixen
  räknas om **i webbläsaren** för vald period – scree (förklarad varians),
  loadings-heatmap (kraftslag × komponent), biplot (PC1/PC2 färgad efter
  pris) och prisdrivande komponenter (varje PC:s R² mot priset).
- **Prerenderad** (`prerendered.html`): samma vyer som statisk SVG över hela
  perioden, noll JS vid visning.

Båda varianterna visar dessutom **kannibaliseringen** av förnybar energi som
två förberäknade per-zon-diagram (statiska marter, ej periodberoende):

- **Capture rate per kraftslag** (`mart_capture`): värdeviktat snittpris /
  baspris över åren, med referenslinje vid 1.0. Vindens capture rate faller
  under 1 och sjunker med ökande utbyggnad; jämn kraft (kärnkraft) ligger
  nära 1 – kannibaliseringen direkt i siffror.
- **Pris vs vindnivå** (`mart_pris_vs_vind`): medianpris per vind-percentil,
  en linje per år. Nedåtlutande kurva (brantare för senare år) är mekaniken
  bakom kannibaliseringen. En förklaringssektion med källor (bl.a. Lannhard,
  KTH 2023) följer med rapporten.

```bash
./viz/export-data.sh              # elmix.duckdb -> viz/data/elmix-data.js
cd viz
mill app.fastLinkJS               # bygg appen -> öppna viz/index.html
cd ssr && npm install && node render.mjs   # prerendera -> viz/prerendered.html
```

**Klientsidig PCA, ingen DuckDB i webbläsaren.** `export-data.sh`
förberäknar 15-min-mixen + priset som en statisk ögonblicksbild
(`elmix15`) samt kannibaliseringsmarterna (`elmixCapture`, `elmixPrisVind`)
som JS-globaler i `viz/data/elmix-data.js`, så `index.html` fungerar
utan webbserver. Själva PCA:n körs sedan *i webbläsaren*: den rena
funktionella Jacobi-kärnan (`PcaCore.scala`, samma algoritm som i
Elmix.scala) kompileras till Scala.js och räknas om för vald tidsperiod.
Ingen SQL/DuckDB i klienten. Den prerenderade vyn läser i stället de
färdiga `pca_*.json` direkt (ECharts Node-SSR).

### Årsvolym och dygnsprofil (`energi.html`, `round.html`)

Två vyer på samma `fct_gen`, från var sin ände av tidsskalan.

**Årsvolym per kraftslag** (nederst i `energi.html`): staplad TWh per år över
hela historiken ENTSO-E räcker till, ett diagram per elområde plus ett för
riket. De fyra elområdesdiagrammen delar y-skala – små multiplar med var sin
skala läses som jämförbara när de inte är det. Staplarna är **inhemsk
produktion**; nettoimport ingår inte, till skillnad från FBMC-vyn högst upp på
samma sida. Innevarande år märks med `*` och dygnsräkning i fotnoten, eftersom
hämtningen går fram till idag och den sista stapeln annars läses som ett
produktionsras.

**Dygnsprofil** (nederst i `round.html`): fem polära klockor – riket plus
SE1–SE4 – där varje stapel är **medeleffekten den timmen på dygnet**, snittad
över årets alla dygn, i GW. Alltså absoluta nivåer, till skillnad från
mix-klockan högst upp som normaliserar varje dag till 100 %. Det är här
kraftslagens dygnsrytm syns: solens middagspuckel, vattenkraftens lastföljning
mot morgon- och kvällstopparna, kärnkraftens platta bädd, och vindens frånvaro
av dygnsmönster.

Medeleffekten räknas som `Σ mwh / Σ h_len` och är därför
**upplösningsokänslig**: en kvart i 15-min-eran (från 2 dec 2025) väger lika
mycket per klocktimme som en timme i tim-eran. Båda uttagen sätter
`TimeZone = 'Europe/Stockholm'` explicit – CI kör UTC, och en dygnsprofil i UTC
lägger solmaxet en till två timmar fel.

```bash
./viz/export-annual.sh            # -> viz/data/annual-data.js (gitignorerad)
./viz/export-diurnal.sh           # -> viz/data/diurnal-data.js (gitignorerad)
```

Båda ingår i `publish-pages.sh` och läser bara `elmix.duckdb` – inget nät,
ingen nyckel.

### Företagets elpris: SE1–SE4 mot Kina (`foretagspris.html`)

Egen Scala.js-modul (`viz/foretagspris/`) som svarar på vad ett företag
faktiskt betalar, inte vad spot står i. Svensk sida byggs ur samma
`data/euprices-data.js` som elprissidan; kinesisk sida är statisk tariffdata
i `Data.scala` (nätbolagens agentköpspriser per provins, maj 2025) – Kina
publicerar ingen öppen tim- eller spotserie.

Priset staplas som spot + nätavgift + energiskatt, och energiskatten är
poängen: el i tillverkningsprocessen beskattas med 0,6 öre/kWh mot
normalsatsens 36,0 (2026). Nedsättningen på 35,4 öre/kWh är i samma
storleksordning som hela spannet mellan Kinas billigaste och dyraste
provins (56,1–98,9 öre, alltså 42,8), så den avgör jämförelsen. Tre
kundprofiler väljer svensk nättariff/skattesats och motsvarande kinesisk
tariffkolumn tillsammans; nätavgiften är ett antagande med reglage,
eftersom svenska nättariffer inte publiceras som jämförbara öre/kWh.

```bash
./viz/export-euprices.sh          # -> viz/data/euprices-data.js (gitignorerad)
cd viz
mill foretagspris.fastLinkJS      # -> öppna viz/foretagspris.html
```

Utan uttaget först byggs sidan felfritt men renderar sitt felmeddelande:
spotdatan kommer inte från `export-data.sh` utan från Energy-Charts-uttaget.

### Betalar batteriet sig? (`bess.html`)

Egen Scala.js-modul (`viz/bess/`) som svarar på om ett batteri betalar sig
per elområde, och hur svaret ändras med varaktigheten. Poängen är inte vad
batterier tjänade i fjol utan hur mycket av intäkten som hänger på lagrad
energi och hur mycket på tillgänglig effekt – bara det första växer med en
femte timme.

Arbitraget är proportionellt mot varaktigheten, men spreaden krymper när
fönstret vidgas: den femte billigaste timmen är dyrare än den första.
Kapacitetsintäkten innehåller ingen varaktighet alls, kostnaden gör det
linjärt, och där linjerna korsas slutar en timme till att löna sig. För 2025
sker det vid 1,0 h i SE3 och 4,5 h i SE4, medan SE1 och SE2 ligger under
kostnaden redan vid en timme. Sidan öppnar på det senaste året i payloaden,
så siffrorna där är andra – årtalet måste alltid följa med ett sådant tal.

Payloaden täcker 2020 till innevarande år, ett år per knapp i årsväljaren.

Reglaget **Driftprofil** byter mellan grundmodellens en cykel per dygn och en
optimal profil räknad med dynamisk programmering över hela året
(`viz/bess_optimal.py`), med effekt- och energigränser och utan dygnsgränser.
Skillnaden är 7–26 % och störst vid korta varaktigheter, eftersom ett
tvåtimmarsbatteri hinner flera cykler per dygn medan ett åttatimmars knappt
hinner en. Priset är cykler: optimum landar på 400–830 per år mot
grundmodellens 365, en takt vars cellslitage sidan inte prissätter. Läs de två
som undre och övre gräns – grundmodellen är för pessimistisk om cykling, optimum
för optimistiskt om framförhållning.

DP:n räknas i uttaget, inte i webbläsaren, så den optimala serien är låst vid
88 % verkningsgrad och 90 % urladdningsdjup. Sidan säger det, och säger också
att cykelreglaget inte rör den linjen.

DE-LU finns med som **referens** i varaktighets- och break-even-vyerna, men
går inte att välja i zonväljaren. Skälet är att reservpriserna i underlaget är
Svenska kraftnäts: en valbar DE-LU skulle rita svenska FCR-priser bredvid
tyskt arbitrage, vilket är precis det fel sidans egen not varnar för. För 2025
ger samma modell 112 k€/MW/år mot SE4:s 93, och korsningen ligger vid 6,9 h
mot SE3:s 1,0 – varaktighet fortsätter löna sig långt efter att den slutat
göra det i Sverige.

`viz/bess_agg.py` räknar dygnsvisa spreadar per zon, år och varaktighet –
per dygn först och medelvärde över dygn sedan, inte tvärtom, eftersom ett
medeldygn jämnar ut just den variation batteriet lever på. "H timmar" tas
som `round(H/24 × dygnets punkter)`, för day-ahead gick över till kvartar
2025-10-01. Allt reglagen rör räknas i webbläsaren, så payloaden är några kB.

Reservpriserna hämtas inte: Mimer har ett internt API bakom
webbgränssnittet men inget dokumenterat publikt, och månadsrapporterna
ligger som PDF bakom en JS-renderad länklista. De står därför handmatade i
`viz/bess-reserves.json`, där varje tal bär sin månad och källa och varje
produkt sin `basis` – FCR-D upphandlas nationellt, aFRR per elområde, och
ett nationellt pris får aldrig ritas som zonens.

```bash
./viz/export-bess.sh              # -> viz/data/bess-data.js (gitignorerad)
cd viz
mill bess.fastLinkJS              # -> öppna viz/bess.html
```

### CO₂-intensitet (metod)

CO₂-heatmapsen (förbrukningssidorna, `co2Heat`/`co2DayOption` i `round.js`) räknas
**klientsidan ur produktionsmixen** – ingen extra hämtning. Per intervall:

```
CO₂-intensitet (gCO₂eq/kWh) = Σ(produktion_kraftslag × faktor) / Σ produktion
```

Faktorerna är **livscykelmedianer från IPCC AR5** (WG3 2014, Annex III,
Table A.III.2), gCO₂eq/kWh:

| Kraftslag | Faktor | | Kraftslag | Faktor |
|---|---:|---|---|---:|
| Kärnkraft | 12 | | Gas (CCGT) | 490 |
| Vind (onshore) | 11 | | Kol | 820 |
| Sol-PV | 48 | | Biomassa | 230 |
| Vattenkraft | 24 | | | |

`Övrigt` (bio/olja/avfall) och SE `Kraftvärme/övr` (biomassa-CHP) approximeras som
biomassa (230). **Import exkluderas** (okänt ursprung) – siffran är intensiteten
för den *inhemska produktionen*. Färgskalan är **fast 0–600** så zonerna är
jämförbara (annars normaliseras varje heatmap mot sitt eget min/max). Typiska
värden 2025: DE ~300, FR ~32, SE1–3 ~20–26, SE4 ~58 gCO₂eq/kWh. Justera i
`CO2FACTOR` i `viz/round.js` (t.ex. biomassa 0 för biogen bokföring).

## Status

- Kompilerar, röktestat med syntetisk data och **skarpkört mot ENTSO-E**
  för 2023–2026 (alla fyra dokumenttyperna för SE1–SE4). EIC-koderna,
  MTU-bytet okt 2025 (tim → kvart) och Neighbours-kartan är därmed
  verifierade mot riktig data – nord/syd-prisgradienten, vindens
  capture rate < 1 och kärnkraftens ~1 (endast SE3) stämmer.
- Obalans (A85) levereras som zip-arkiv av ENTSO-E; `apiGet` packar upp
  zip-svar och returnerar ett dokument per fil. Datan hämtas och lagras
  i `data/raw/imbalance/` (kategori A04/A05, Sveriges enprismodell ger
  identiska värden) men används ännu inte i någon mart.

## Publicering

`./viz/publish-pages.sh` bygger den optimerade appen (`fullLinkJS`),
prerendrerar SVG-rapporten och paketerar allt i `docs/`, som GitHub
Pages serverar från `main`.

Den dagliga refreshen (`.github/workflows/refresh.yml`) kör tre steg som
felar av helt olika skäl och därför går att köra om var för sig:

| Steg | Skript | Faller på | Nyckel |
|---|---|---|---|
| Backfill | `./viz/bootstrap-backfill.sh` | inget – varnar bara | ja |
| Hämtning | `./viz/fetch-year.sh [år]` | ENTSO-E:s uppetid (503/400 ger tyst tappade dataset) | ja |
| Bygge | `./viz/build-reports.sh [år]` | DuckDB (transform/pca) | nej |

Backfillen fyller på historiken när rådata-cachen tappats. Den kan inte göras
i ett svep sedan ENTSO-E kapade A75 och A11 till en månad per anrop: ett spann
2016–i fjol är ~5 200 API-anrop och skulle spränga GitHubs 6-timmarstak. I
stället tas ett år i taget, nyast först, inom en tidsbudget (150 min), och
resten av nästa körning – ett kallt spann fylls alltså på ett par dygn. Steget
exitar alltid 0: ett trasigt 2019 får inte hindra att dagens data hämtas och
publiceras. Raden `kvar:` i loggen säger vad som återstår.

Faller hämtningen upprepat är det oftast ENTSO-E och inte pipelinen. Någon
live-statustavla finns inte – ingen `status.entsoe.eu` – men driftnotiser och
supportärenden går via [Transparency Platforms
helpcenter](https://transparencyplatform.zendesk.com/hc/en-us), och plattformen
i sig ligger på [transparency.entsoe.eu](https://transparency.entsoe.eu/).
Snabbaste egna kontrollen är att jämföra API:t med webbplatsen:

```bash
curl -s -o /dev/null -w '%{http_code}\n' \
  "https://web-api.tp.entsoe.eu/api?documentType=A75"   # 503/000 = API:t nere
curl -s -o /dev/null -w '%{http_code}\n' https://transparency.entsoe.eu/
```

Svarar webbplatsen 200 medan API:t inte gör det är det API-värden som är ur
funktion, inte ditt nät.

`./viz/refresh.sh [år]` kör båda i följd och är fortsatt den vanliga
lokala ingången. Vid manuell körning från Actions-fliken väljer indatan
`steg` mellan `allt`, `hamta` och `bygg`, så ett trasigt bygge inte
tvingar fram en ny 17-minutershämtning – och varje sådan hämtning är ett
nytt lotteri mot samma 503:or som fällde den förra.

Hämtningen rensar årets rådata innan den hämtar om, och kontrollerar
efteråt att inget som fanns före rensningen försvann. Bygget inleds med
`check-raw-floor.sh`, som är absolut i stället för relativ: varje zon och
dataset måste finnas, ha rader och vara färskt. Det är därför bygget är
säkert att köra ensamt – det kan inte publicera på halvfärdig data
oavsett vad som hänt tidigare i sekvensen.

## Utveckling och CI

`./mill` är ett bootstrap-skript (pinnar Mill via `.mill-version`), så
varken lokal installation eller CI behöver ha Mill förinstallerat.

GitHub Actions (`.github/workflows/ci.yml`) kör vid varje push/PR:
- **Bygg + test** – kompilerar rotscriptet och viz, kör PCA-självtestet och
  regressionstesterna för de tre skripten som annars bara skulle finnas:
  golvkontrollen, hämtningsvakten och backfillen.
- **Scalafmt** – formatkontroll (`.scalafmt.conf`).
- **Länkkontroll** – lychee mot README och rapporterna.

Beroenden hålls uppdaterade av **Renovate** (`renovate.json`): npm i
`viz/ssr` (echarts) och GitHub Actions stöds direkt; Mill-beroendena
(duckdb_jdbc, scala-xml, laminar) täcks via custom regex-managers
eftersom Renovate saknar inbyggt Mill-stöd. Aktivera genom att installera
Renovate-appen på repot.

---
© 2026 Örjan Lundberg
