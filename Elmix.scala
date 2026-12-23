//| mvnDeps:
//| - org.duckdb:duckdb_jdbc:2.0.1.0
//| - org.scala-lang.modules::scala-xml:2.5.0

// Elmix.scala - Mill single-file script (Mill 1.1+).
//
// Hamtar elmarknadsdata for SE1-SE4 fran ENTSO-E och bygger analysunderlag
// med DuckDB. All analys ligger i transform.sql; det har skriptet gor bara
// hamtning, parsning och orkestrering.
//
//   export ENTSOE_API_KEY=...
//   ./mill Elmix.scala fetch --start 2016 --end 2026 --data all
//   ./mill Elmix.scala transform
//
// fetch ar inkrementell (befintliga Parquet hoppas over) och pausar 2 s
// mellan anrop. requests och mainargs ar bundlade i Mill-scripts. Med
// --inkrementell hamtas i stallet bara de senaste manaderna och slas ihop med
// arets befintliga fil, se manadsplan:
//
//   ./mill Elmix.scala fetch --data flows --inkrementell

import java.io.{ByteArrayInputStream, ByteArrayOutputStream}
import java.nio.charset.StandardCharsets
import java.nio.file.{Files, Path, StandardCopyOption}
import java.sql.{Connection, DriverManager}
import java.time.{Duration as JDuration, OffsetDateTime, YearMonth, ZoneOffset}
import java.time.format.DateTimeFormatter
import java.util.zip.ZipInputStream
import scala.xml.{Node, XML}

// ----------------------------------------------------------------- ENTSO-E

val Zones: Map[String, String] = Map(
  "SE_1" -> "10Y1001A1001A44P",
  "SE_2" -> "10Y1001A1001A45N",
  "SE_3" -> "10Y1001A1001A46L",
  "SE_4" -> "10Y1001A1001A47J"
)

/**
 * Kontinentala zoner for forbrukningsmix-jamforelsen (fetcheu): produktion, pris och total last.
 * Nettoimport = last - produktion (behover inga floden).
 */
val EuZones: Map[String, String] = Map(
  "DE_LU" -> "10Y1001A1001A82H",
  "FR" -> "10YFR-RTE------C"
)

/** Grannar per elomrade for fysiska floden (A11). */
val Neighbours: Map[String, Map[String, String]] = Map(
  "SE_1" -> Map("NO_4" -> "10YNO-4--------9", "FI" -> "10YFI-1--------U", "SE_2" -> Zones("SE_2")),
  "SE_2" -> Map(
    "NO_3" -> "10YNO-3--------J",
    "NO_4" -> "10YNO-4--------9",
    "SE_1" -> Zones("SE_1"),
    "SE_3" -> Zones("SE_3")
  ),
  "SE_3" -> Map(
    "NO_1" -> "10YNO-1--------2",
    "DK_1" -> "10YDK-1--------W",
    "FI" -> "10YFI-1--------U",
    "SE_2" -> Zones("SE_2"),
    "SE_4" -> Zones("SE_4")
  ),
  "SE_4" -> Map(
    "DK_2" -> "10YDK-2--------M",
    "DE_LU" -> "10Y1001A1001A82H",
    "PL" -> "10YPL-AREA-----S",
    "LT" -> "10YLT-1001A0008Q",
    "SE_3" -> Zones("SE_3")
  )
)

/** PSR-koder -> klartext, samma namn som dim_psr i transform.sql. */
val PsrNames: Map[String, String] = Map(
  "B01" -> "Biomass",
  "B02" -> "Fossil Brown coal/Lignite",
  "B03" -> "Fossil Coal-derived gas",
  "B04" -> "Fossil Gas",
  "B05" -> "Fossil Hard coal",
  "B06" -> "Fossil Oil",
  "B07" -> "Fossil Oil shale",
  "B08" -> "Fossil Peat",
  "B09" -> "Geothermal",
  "B10" -> "Hydro Pumped Storage",
  "B11" -> "Hydro Run-of-river and poundage",
  "B12" -> "Hydro Water Reservoir",
  "B13" -> "Marine",
  "B14" -> "Nuclear",
  "B15" -> "Other renewable",
  "B16" -> "Solar",
  "B17" -> "Waste",
  "B18" -> "Wind Offshore",
  "B19" -> "Wind Onshore",
  "B20" -> "Other"
)

final case class Row(ts: OffsetDateTime, key: String, value: Double)

val Base = "https://web-api.tp.entsoe.eu/api"
val ReqFmt = DateTimeFormatter.ofPattern("yyyyMMddHHmm")

def token: String =
  sys.env.getOrElse("ENTSOE_API_KEY", sys.error("Satt ENTSOE_API_KEY forst."))

/** Packar upp ENTSO-E:s zip-svar (t.ex. A85) till XML-strangar; en post per fil. */
def unzipXml(bytes: Array[Byte]): Seq[String] =
  val zis = new ZipInputStream(new ByteArrayInputStream(bytes))
  try
    Iterator
      .continually(zis.getNextEntry)
      .takeWhile(_ != null)
      .map { _ =>
        val out = new ByteArrayOutputStream()
        val buf = new Array[Byte](8192)
        var n = zis.read(buf)
        while n != -1 do { out.write(buf, 0, n); n = zis.read(buf) }
        new String(out.toByteArray, StandardCharsets.UTF_8)
      }
      .toList
  finally zis.close()

/**
 * Sammanfattar ett felsvar for loggen. ENTSO-E svarar pa fel med ett Acknowledgement_MarketDocument
 * dar sjalva forklaringen ligger i Reason/text - den kommer langt efter XML-deklaration och
 * namespace, sa en rak trunkering av kroppen visar bara boilerplate och aldrig orsaken. Plocka ut
 * Reason (code + text); falla tillbaka pa trunkering om kroppen inte ar den XML vi vantar oss.
 */
def describeFault(body: String): String =
  scala.util
    .Try {
      val xml = XML.loadString(body)
      val reasons = (xml \\ "Reason")
        .map { r =>
          val code = (r \ "code").text.trim
          val text = (r \ "text").text.trim
          if text.isEmpty then code else s"$code $text"
        }
        .filter(_.nonEmpty)
      if reasons.isEmpty then None else Some(reasons.mkString("; "))
    }
    .toOption
    .flatten
    .getOrElse(body.take(200).replace("\n", " ").trim)

/** Hur ett ENTSO-E-svar ska tolkas. */
enum ApiSvar:
  case Ok, IngenData, Transient, Permanent

/**
 * Vilket slags fel vi raknar forsok for. Budgeten ar PER SLAG: en timeout och ett 503 ska inte ata
 * ur samma pott. Med en delad raknare racker det att ett 503 foljs av en enda timeout for att
 * timeoutbudgeten (2) ska se ut som uttomd - och en belastad ENTSO-E producerar precis sadana
 * blandade sekvenser.
 */
enum Felslag:
  case Transient, Rate, Timeout, Permanent

/** Vad som ska handa efter ett misslyckat forsok. */
enum Beslut:
  case Vanta(ms: Long)
  case GeUpp

/**
 * ENTSO-E svarar 400 + Acknowledgement bade nar det genuint saknas data och nar anropet ar fel.
 * Koden ar 999 i bada fallen, sa det ar bara Reason-texten som skiljer dem at. Att som forr
 * behandla ALLA fel som "ingen data" gjorde att ett trasigt anrop tyst gav en tom parquet. Okanda
 * fel klassas darfor som Permanent - hellre ett hogljutt fel an tyst fel data.
 *
 * `harData` sager om ett 200-svar faktiskt bar marknadsdokument. Ett 200 vars enda innehall ar ett
 * Acknowledgement ar inte data och ska bedomas pa sin Reason precis som ett 400 - annars aterkommer
 * samma tysta bortfall som 2026-08-29, bara via status 200 i stallet.
 */
def klassificera(
    status: Int,
    orsak: String,
    harData: Boolean = true,
    franEntsoe: Boolean = true
): ApiSvar =
  if status == 200 && harData then ApiSvar.Ok
  else if orsak.toLowerCase.contains("no matching data") then ApiSvar.IngenData
  else if status == 429 || status >= 500 then ApiSvar.Transient
  // Ett felsvar som INTE ar ett ENTSO-E-dokument kommer fran infrastrukturen
  // framfor API:t, inte fran API:t sjalvt. Korningen 2026-09-02 fick
  // "<html><head><title>404 Not Found</title></head>" mitt i en rad 503:or, pa
  // samma endpoint och med samma parametrar som fungerat dagarna innan - en
  // lastbalanserare som svarar medan backend ligger nere. Det ar inte ett
  // avvisat anrop och ska forsokas om, inte hardfela direkt.
  else if status != 200 && !franEntsoe then ApiSvar.Transient
  // Ett 200 helt utan dokument har inget Acknowledgement att lasa och har alltid
  // betytt tomhet - behall det, det ar bara okand Acknowledgement-text som ska bli hogljudd.
  else if status == 200 && orsak.isEmpty then ApiSvar.IngenData
  else ApiSvar.Permanent

/**
 * Ser kroppen ut som ett svar fran ENTSO-E, eller som nagot en proxy skickade?
 *
 * Skiljer ett avvisat anrop (Acknowledgement med Reason) fran ett infrastrukturfel (HTML-sida fran
 * en lastbalanserare). describeFault gor redan samma atskillnad implicit nar den faller tillbaka pa
 * trunkering; har blir den explicit och styr om felet ska forsokas om.
 */
def arEntsoeSvar(body: String): Boolean =
  scala.util
    .Try {
      val xml = XML.loadString(body)
      xml.label.contains("MarketDocument") || (xml \\ "Reason").nonEmpty
    }
    .getOrElse(false)

/**
 * Vilket felslag ett Transient-svar raknas som. ENTSO-E:s gateway (uu-gateway-router) svarar 599
 * connectTimeout och 527 interruptedConnection nar backend inte svarar - forst efter att ha vantat
 * ut sin egen timeout, ca 2,5 min. Det ar en timeout i allt utom namnet och ska ha timeoutbudgeten,
 * inte 5xx-budgeten: korningen 2026-12-22 fick 52 st 599, och med fyra forsok per anrop ganger
 * fetch-year.sh:s fyra omkorningar vaxte hamtningen till 4-5,5 h och 2026-12-21 slog i GitHubs
 * 6-timmarstak.
 */
def transientSlag(status: Int): Felslag = status match
  case 429 => Felslag.Rate
  case 599 | 527 => Felslag.Timeout
  case _ => Felslag.Transient

/**
 * Forsoksbudget per felslag. Timeout far farst: ett 429 eller 503 svarar direkt, medan en timeout
 * kostar hela readTimeout (180 s). viz/fetch-year.sh kor dessutom om hela fetch fyra ganger, sa
 * forsoken multipliceras - med fyra timeout-forsok blir en hangande endpoint 16 x 180 s = nastan en
 * timme bara dar. Summan av budgetarna (4+4+2) taker aven det totala antalet anrop.
 */
val ApiForsok: Map[Felslag, Int] = Map(
  Felslag.Transient -> 4,
  Felslag.Rate -> 4,
  Felslag.Timeout -> 2,
  Felslag.Permanent -> 1
)

/**
 * Backoff per felslag. 429 far en egen, langre trappa: ENTSO-E:s dokumenterade straff for
 * overskriden anropstakt ar ett flerminutersblock, sa 5+15+45 s skulle lagga samtliga forsok inuti
 * blocket och hardfela - medan fetch-year.sh kor om efter bara 5 s och branner sina fyra skalforsok
 * i samma fonster.
 */
val ApiBackoffMs: Map[Felslag, Vector[Long]] = Map(
  Felslag.Transient -> Vector(5000L, 15000L, 45000L),
  Felslag.Rate -> Vector(60000L, 180000L, 300000L),
  Felslag.Timeout -> Vector(5000L)
)

/** Tak for Retry-After sa en trasig header inte parkerar jobbet i timmar. */
val ApiRetryAfterMaxS = 900L

/**
 * Ren beslutsfunktion: efter `gjorda` misslyckade forsok av `slag`, vanta eller ge upp. Bruten ur
 * apiGet for att den var invavd dar och darmed otestbar - och den blandade felsekvensen ar precis
 * det fall som inte gick att na fran testerna.
 */
def nastaForsok(slag: Felslag, gjorda: Int, retryAfterMs: Option[Long] = None): Beslut =
  if gjorda >= ApiForsok(slag) then Beslut.GeUpp
  else
    val tabell = ApiBackoffMs.getOrElse(slag, Vector(0L))
    val bas = tabell(math.min(gjorda - 1, tabell.length - 1))
    // Serverns Retry-After respekteras nar den ber om mer an var egen trappa.
    Beslut.Vanta(retryAfterMs.map(math.max(_, bas)).getOrElse(bas))

/** Antal misslyckade forsok per felslag under ett och samma apiGet-anrop. */
final case class Forsok(transient: Int = 0, rate: Int = 0, timeout: Int = 0):
  def inc(slag: Felslag): Forsok = slag match
    case Felslag.Transient => copy(transient = transient + 1)
    case Felslag.Rate => copy(rate = rate + 1)
    case Felslag.Timeout => copy(timeout = timeout + 1)
    case Felslag.Permanent => this
  def antal(slag: Felslag): Int = slag match
    case Felslag.Transient => transient
    case Felslag.Rate => rate
    case Felslag.Timeout => timeout
    case Felslag.Permanent => 1

/**
 * Retry-After i sekunder. HTTP-datumvarianten stods inte - den forekommer inte hos ENTSO-E - och
 * ett oparsbart varde ger None sa den egna trappan galler.
 */
def retryAfterMs(headers: Map[String, Seq[String]]): Option[Long] =
  headers
    .get("retry-after")
    .flatMap(_.headOption)
    .flatMap(_.trim.toLongOption)
    .map(sek => math.max(0L, math.min(sek, ApiRetryAfterMaxS)) * 1000)

/**
 * Hamtar ett API-svar. Stora svar (A85 m.fl.) levereras som zip med ett eller flera dokument -
 * returnerar ett Elem per dokument, och tomt bara nar ENTSO-E faktiskt saknar data (Acknowledgement
 * med "no matching data", eller ett 200 utan dokument). Transienta fel forsoks om med budget per
 * felslag; permanenta fel och uttomda forsok kastar i stallet for att tyst se ut som tomhet.
 */
def apiGet(params: Map[String, String]): Seq[scala.xml.Elem] =
  @annotation.tailrec
  def kor(forsok: Forsok): Seq[scala.xml.Elem] =
    val utfall: Either[(String, Felslag, Option[Long]), Seq[scala.xml.Elem]] =
      try
        val resp = requests.get(
          Base,
          params = (params + ("securityToken" -> token)).toSeq,
          connectTimeout = 30000,
          readTimeout = 180000,
          check = false
        )
        // Kroppen parsas fore klassificeringen: den behover veta om ett 200 bar
        // riktiga marknadsdokument eller bara ett Acknowledgement.
        val docs =
          if resp.statusCode == 200 then
            val bytes = resp.bytes
            val isZip = bytes.length >= 2 && bytes(0) == 'P'.toByte && bytes(1) == 'K'.toByte
            val rader =
              if isZip then unzipXml(bytes) else Seq(new String(bytes, StandardCharsets.UTF_8))
            rader.map(XML.loadString)
          else Nil
        val (ack, data) = docs.partition(_.label.startsWith("Acknowledgement"))
        val felKropp = if resp.statusCode == 200 then "" else resp.text()
        val orsak =
          if resp.statusCode == 200 then ack.map(a => describeFault(a.toString)).mkString("; ")
          else describeFault(felKropp)
        klassificera(
          resp.statusCode,
          orsak,
          harData = data.nonEmpty,
          franEntsoe = resp.statusCode == 200 || arEntsoeSvar(felKropp)
        ) match
          case ApiSvar.Ok => Right(data)
          case ApiSvar.IngenData =>
            if orsak.nonEmpty then println(s"  ingen data (ENTSO-E: $orsak)")
            else println("  ingen data (tomt svar)")
            Right(Nil)
          case ApiSvar.Transient =>
            Left(
              (
                s"HTTP ${resp.statusCode}: $orsak",
                transientSlag(resp.statusCode),
                retryAfterMs(resp.headers)
              )
            )
          case ApiSvar.Permanent =>
            Left((s"HTTP ${resp.statusCode}: $orsak", Felslag.Permanent, None))
      catch
        // requests-scala lindar anslutningsfel i egna typer som arver
        // requests.RequestsException (extends Exception), INTE java.io.IOException. Utan
        // grenen nedan slapper en DNS-blipp eller ett TLS-fel forbi oforsokt och river
        // hela korningen. TimeoutException ar ocksa en RequestsException, sa den maste
        // matchas forst for att fa sin egen, snalare budget.
        case e: requests.TimeoutException =>
          Left((s"timeout: ${e.getMessage}", Felslag.Timeout, None))
        case e: requests.RequestsException =>
          Left((s"anslutningsfel: ${e.getMessage}", Felslag.Timeout, None))
        case e: java.io.IOException =>
          Left((s"io-fel: ${e.getMessage}", Felslag.Timeout, None))

    utfall match
      case Right(docs) => docs
      case Left((vad, slag, retryAfter)) =>
        val nu = forsok.inc(slag)
        nastaForsok(slag, nu.antal(slag), retryAfter) match
          case Beslut.GeUpp if slag == Felslag.Permanent =>
            sys.error(s"ENTSO-E avvisade anropet: $vad")
          case Beslut.GeUpp =>
            sys.error(s"ENTSO-E svarade inte efter ${nu.antal(slag)} forsok ($slag): $vad")
          case Beslut.Vanta(ms) =>
            System.err.println(
              s"  $vad - forsok ${nu.antal(slag)}/${ApiForsok(slag)} ($slag), vantar ${ms / 1000}s"
            )
            Thread.sleep(ms)
            kor(nu)

  kor(Forsok())

def fmtReq(t: OffsetDateTime): String =
  t.withOffsetSameInstant(ZoneOffset.UTC).format(ReqFmt)

/**
 * Expandera en Period till (ts, varde) med forward-fill for curveType A03 dar positioner med
 * oforandrat varde utelamnas.
 */
def expandPeriod(p: Node, valueLabel: String): Seq[Row] =
  val start = OffsetDateTime.parse((p \ "timeInterval" \ "start").text.trim)
  val end = OffsetDateTime.parse((p \ "timeInterval" \ "end").text.trim)
  val resMin = (p \ "resolution").text.trim match
    case "PT15M" => 15
    case "PT30M" => 30
    case "PT60M" => 60
    case "P1D" => 1440
    case other => sys.error(s"Okand resolution: $other")
  val byPos: Map[Int, Double] = (p \ "Point").flatMap { pt =>
    val pos = (pt \ "position").text.trim.toInt
    (pt \ valueLabel).headOption.map(v => pos -> v.text.trim.toDouble)
  }.toMap
  val n = (JDuration.between(start, end).toMinutes / resMin).toInt
  var last: Option[Double] = None
  (1 to n).flatMap { i =>
    byPos.get(i).foreach(v => last = Some(v))
    last.map(v => Row(start.plusMinutes((i - 1).toLong * resMin), "", v))
  }

/**
 * Vid blandade upplosningar (MTU-bytet okt 2025): behall den finaste PER tidsintervall. Globalt
 * finaste-filter skulle slanga bort hela timupplosta manader (jan-sep) bara for att nagra
 * kvartsperioder finns (okt-dec).
 */
def finestPeriods(series: Seq[Node]): Seq[Node] =
  def resRank(p: Node): Int = (p \ "resolution").text.trim match
    case "PT15M" => 15
    case "PT30M" => 30
    case "PT60M" => 60
    case _ => 999
  series
    .flatMap(_ \ "Period")
    .groupBy(p => (p \ "timeInterval" \ "start").text.trim)
    .values
    .flatMap { grp =>
      val finest = grp.map(resRank).min
      grp.filter(p => resRank(p) == finest)
    }
    .toSeq

/** A75: faktisk produktion per kraftslag. key = psr_type-namn. */
def fetchGeneration(eic: String, from: OffsetDateTime, to: OffsetDateTime): Seq[Row] =
  apiGet(
    Map(
      "documentType" -> "A75",
      "processType" -> "A16",
      "in_Domain" -> eic,
      "periodStart" -> fmtReq(from),
      "periodEnd" -> fmtReq(to)
    )
  ).flatMap { xml =>
    (xml \ "TimeSeries")
      // produktion har inBiddingZone_Domain; konsumtion har outBiddingZone_Domain
      .filter(ts => (ts \ "inBiddingZone_Domain.mRID").nonEmpty)
      .flatMap { ts =>
        val psr = PsrNames.getOrElse((ts \ "MktPSRType" \ "psrType").text.trim, "Other")
        (ts \ "Period").flatMap(expandPeriod(_, "quantity")).map(_.copy(key = psr))
      }
  }

/** A44: day-ahead-priser i EUR/MWh. */
def fetchPrices(eic: String, from: OffsetDateTime, to: OffsetDateTime): Seq[Row] =
  apiGet(
    Map(
      "documentType" -> "A44",
      "in_Domain" -> eic,
      "out_Domain" -> eic,
      "periodStart" -> fmtReq(from),
      "periodEnd" -> fmtReq(to)
    )
  ).flatMap { xml =>
    finestPeriods(xml \ "TimeSeries").flatMap(expandPeriod(_, "price.amount"))
  }

/** A85: obalanspriser. key = priskategori. */
def fetchImbalance(eic: String, from: OffsetDateTime, to: OffsetDateTime): Seq[Row] =
  apiGet(
    Map(
      "documentType" -> "A85",
      "controlArea_Domain" -> eic,
      "periodStart" -> fmtReq(from),
      "periodEnd" -> fmtReq(to)
    )
  ).flatMap { xml =>
    (xml \ "TimeSeries").flatMap { ts =>
      val cat = (ts \\ "imbalance_Price.category").headOption
        .map(_.text.trim)
        .getOrElse("NA")
      (ts \ "Period")
        .flatMap(expandPeriod(_, "imbalance_Price.amount"))
        .map(_.copy(key = cat))
    }
  }

/** A65: faktisk total last (forbrukning) for en zon. key = "load". */
def fetchLoad(eic: String, from: OffsetDateTime, to: OffsetDateTime): Seq[Row] =
  apiGet(
    Map(
      "documentType" -> "A65",
      "processType" -> "A16",
      "outBiddingZone_Domain" -> eic,
      "periodStart" -> fmtReq(from),
      "periodEnd" -> fmtReq(to)
    )
  ).flatMap { xml =>
    (xml \ "TimeSeries")
      .flatMap(_ \ "Period")
      .flatMap(expandPeriod(_, "quantity"))
      .map(_.copy(key = "load"))
  }

/**
 * A68: installerad effekt per kraftslag (arsvarde, processType A33 = year ahead). Perioden har
 * resolution P1Y som expandPeriod inte hanterar, sa en rad per (period, psr) med periodens start
 * som ts. key = psr_type-namn, varde i MW.
 */
def parseCapacity(xml: Node): Seq[Row] =
  (xml \ "TimeSeries").flatMap { ts =>
    val psr = PsrNames.getOrElse((ts \ "MktPSRType" \ "psrType").text.trim, "Other")
    (ts \ "Period").flatMap { p =>
      val start = OffsetDateTime.parse((p \ "timeInterval" \ "start").text.trim)
      (p \ "Point" \ "quantity").headOption.map(q => Row(start, psr, q.text.trim.toDouble))
    }
  }

def fetchCapacity(eic: String, from: OffsetDateTime, to: OffsetDateTime): Seq[Row] =
  apiGet(
    Map(
      "documentType" -> "A68",
      "processType" -> "A33",
      "in_Domain" -> eic,
      "periodStart" -> fmtReq(from),
      "periodEnd" -> fmtReq(to)
    )
  ).flatMap(parseCapacity)

/** A11: fysiska floden for en riktning. key = gransnamn. */
def fetchFlows(
    inEic: String,
    outEic: String,
    border: String,
    from: OffsetDateTime,
    to: OffsetDateTime
): Seq[Row] =
  apiGet(
    Map(
      "documentType" -> "A11",
      "in_Domain" -> inEic,
      "out_Domain" -> outEic,
      "periodStart" -> fmtReq(from),
      "periodEnd" -> fmtReq(to)
    )
  ).flatMap { xml =>
    (xml \ "TimeSeries")
      .flatMap(_ \ "Period")
      .flatMap(expandPeriod(_, "quantity"))
      .map(_.copy(key = border))
  }

// ------------------------------------------------------------------ DuckDB

def withConn[A](db: String)(f: Connection => A): A =
  val conn = DriverManager.getConnection(s"jdbc:duckdb:$db")
  // Kapa DuckDB:s resurser sa native-lagret inte spranger CI-runnerns RAM (delas
  // med JVM-heapen) -> faerre OOM-relaterade kraschar. Overstyr via env vid behov.
  val st0 = conn.createStatement()
  st0.execute(s"SET memory_limit='${sys.env.getOrElse("DUCKDB_MEMORY_LIMIT", "3GB")}'")
  st0.execute(s"SET threads=${sys.env.getOrElse("DUCKDB_THREADS", "2")}")
  st0.close()
  try f(conn)
  finally conn.close()

val Iso = DateTimeFormatter.ISO_OFFSET_DATE_TIME

/** Skriver rader till en Parquet-fil via en temporar DuckDB-tabell. */
def writeParquet(path: Path, zone: String, keyCol: String, valCol: String, rows: Seq[Row]): Unit =
  if rows.isEmpty then
    println(s"  ingen data -> hoppar $path")
    return
  Files.createDirectories(path.getParent)
  withConn(":memory:") { conn =>
    val st = conn.createStatement()
    fyllTabell(conn, "t", keyCol, valCol, zone, rows)
    st.execute(s"COPY t TO ${sqlStr(path)} $ParquetOpt")
    println(s"  -> $path  (${rows.size} rader)")
  }

val ParquetOpt = "(FORMAT parquet, COMPRESSION zstd, COMPRESSION_LEVEL 22)"
def sqlStr(p: Path): String = "'" + p.toString.replace("'", "''") + "'"

/** Skapar tabellen i rawschemat (ts, nyckel, varde, zone) och fyller den batchvis. */
def fyllTabell(
    conn: Connection,
    tabell: String,
    keyCol: String,
    valCol: String,
    zone: String,
    rows: Seq[Row]
): Unit =
  conn
    .createStatement()
    .execute(
      s"CREATE TABLE $tabell (ts TIMESTAMPTZ, $keyCol VARCHAR, $valCol DOUBLE, zone VARCHAR)"
    )
  val ps = conn.prepareStatement(s"INSERT INTO $tabell VALUES (CAST(? AS TIMESTAMPTZ), ?, ?, ?)")
  var i = 0
  rows.foreach { r =>
    ps.setString(1, r.ts.format(Iso)); ps.setString(2, r.key)
    ps.setDouble(3, r.value); ps.setString(4, zone)
    ps.addBatch(); i += 1
    if i % 5000 == 0 then ps.executeBatch()
  }
  ps.executeBatch()

/**
 * Slar ihop nyhamtade manader med en befintlig arsfil. For varje manad (spann) och nyckel
 * (kraftslag, grans, kontrakt) som ENTSO-E faktiskt returnerade ersatts de gamla raderna i spannet;
 * allt annat ligger kvar. En manad eller grans som kom tillbaka tom raderar alltsa ingenting -
 * apiGet ger tomt bade vid "ingen data" och vid vissa fel, och da ar gammal data battre an ett hal.
 * Skrivs till en temporar fil som sedan flyttas pa plats, sa en krasch mitt i lamnar den gamla
 * filen orord.
 */
def mergeParquet(
    path: Path,
    zone: String,
    keyCol: String,
    valCol: String,
    delar: Seq[((OffsetDateTime, OffsetDateTime), Seq[Row])]
): Unit =
  delar.collect { case ((fr, _), rows) if rows.isEmpty => YearMonth.from(fr) }.foreach { ym =>
    println(s"  ingen data for $ym -> behaller den gamla i $path")
  }
  val nya = delar.filter(_._2.nonEmpty)
  if nya.nonEmpty then
    val tmp = path.resolveSibling(s"${path.getFileName}.tmp")
    withConn(":memory:") { conn =>
      val st = conn.createStatement()
      fyllTabell(conn, "n", keyCol, valCol, zone, nya.flatMap(_._2))
      st.execute("CREATE TABLE ers (nyckel VARCHAR, fr TIMESTAMPTZ, till TIMESTAMPTZ)")
      val ps = conn.prepareStatement(
        "INSERT INTO ers VALUES (?, CAST(? AS TIMESTAMPTZ), CAST(? AS TIMESTAMPTZ))"
      )
      for ((fr, till), rows) <- nya; k <- rows.map(_.key).distinct do
        ps.setString(1, k); ps.setString(2, fr.format(Iso)); ps.setString(3, till.format(Iso))
        ps.addBatch()
      ps.executeBatch()
      st.execute(
        s"""CREATE TABLE ut AS
           |SELECT ts, $keyCol, $valCol, zone FROM read_parquet(${sqlStr(path)}) o
           |WHERE NOT EXISTS (SELECT 1 FROM ers e
           |  WHERE e.nyckel = o.$keyCol AND o.ts >= e.fr AND o.ts < e.till)
           |UNION ALL
           |SELECT ts, $keyCol, $valCol, zone FROM n""".stripMargin
      )
      st.execute(s"COPY (SELECT * FROM ut ORDER BY ts, $keyCol) TO ${sqlStr(tmp)} $ParquetOpt")
      val rs = st.executeQuery("SELECT count(*) FROM ut")
      rs.next()
      val manader = nya.map(d => YearMonth.from(d._1._1)).mkString(", ")
      println(
        s"  -> $path  (${nya.map(_._2.size).sum} rader for $manader, ${rs.getLong(1)} totalt)"
      )
    }
    Files.move(tmp, path, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)

/** Kor ett SQL-skript sats for sats. Inga semikolon i SQL-kommentarer! */
def runScript(db: String, scriptPath: Path): Unit =
  val stripped = Files
    .readString(scriptPath)
    .linesIterator
    .map(l =>
      l.indexOf("--") match
        case -1 => l
        case ix => l.substring(0, ix)
    )
    .mkString("\n")
  withConn(db) { conn =>
    val st = conn.createStatement()
    stripped.split(";").map(_.trim).filter(_.nonEmpty).foreach { stmt =>
      print(s"  ${stmt.linesIterator.next().take(60)} ... ")
      st.execute(stmt)
      println("ok")
    }
  }

// ------------------------------------------------------------------ PCA
// Funktionell PCA på produktionsmixen. Rena transformationer (center ->
// kovarians -> Jacobi -> sortering); effekter (DuckDB) bara i kanterna.
// Kovariansmatrisen är liten och symmetrisk (kraftslag × kraftslag), så
// Jacobi-rotation ger exakta egenvärden utan externt linjäralgebra-beroende.

type Mat = Vector[Vector[Double]]

final case class Pca(
    mean: Vector[Double],
    eigenvalues: Vector[Double],
    loadings: Mat,
    explained: Vector[Double]
)

object LinAlg:
  def identity(n: Int): Mat =
    Vector.tabulate(n, n)((i, j) => if i == j then 1.0 else 0.0)

  def transpose(m: Mat): Mat = m.transpose

  def matmul(x: Mat, y: Mat): Mat =
    val yt = y.transpose
    x.map(row => yt.map(col => row.lazyZip(col).map(_ * _).sum))

  /** Centrera varje kolumn (dra bort kolumnmedelvärdet). */
  def center(rows: Mat): Mat =
    val means = rows.transpose.map(c => c.sum / c.size)
    rows.map(_.lazyZip(means).map(_ - _))

  /** Stickprovskovarians (kolumn × kolumn) för redan centrerad data. */
  def covariance(centered: Mat): Mat =
    val n = centered.size
    val cols = centered.transpose
    Vector.tabulate(cols.size, cols.size) { (i, j) =>
      cols(i).lazyZip(cols(j)).map(_ * _).sum / (n - 1)
    }

  /** Givens-rotation som identitet utom 2×2-blocket (p,q). */
  private def givens(n: Int, p: Int, q: Int, c: Double, s: Double): Mat =
    Vector.tabulate(n, n) { (i, j) =>
      if i == p && j == p then c
      else if i == q && j == q then c
      else if i == p && j == q then s
      else if i == q && j == p then -s
      else if i == j then 1.0
      else 0.0
    }

  /**
   * Egenvärden/-vektorer för symmetrisk matris via Jacobi-rotationer. Returnerar (egenvärden, V)
   * där kolumn i i V hör till egenvärde i.
   */
  def jacobi(a0: Mat, tol: Double = 1e-12, maxIter: Int = 1000): (Vector[Double], Mat) =
    val n = a0.size
    def largestOffDiag(a: Mat): (Int, Int, Double) =
      val pairs = for i <- 0 until n; j <- i + 1 until n yield (i, j, math.abs(a(i)(j)))
      pairs.maxByOption(_._3).getOrElse((0, 0, 0.0))
    @annotation.tailrec
    def loop(a: Mat, v: Mat, iter: Int): (Mat, Mat) =
      val (p, q, mx) = largestOffDiag(a)
      if mx < tol || iter >= maxIter then (a, v)
      else
        val phi = 0.5 * math.atan2(2 * a(p)(q), a(q)(q) - a(p)(p))
        val g = givens(n, p, q, math.cos(phi), math.sin(phi))
        loop(matmul(matmul(transpose(g), a), g), matmul(v, g), iter + 1)
    val (a, v) = loop(a0, identity(n), 0)
    (Vector.tabulate(n)(i => a(i)(i)), v)

/** PCA: centrera -> kovarians -> egendekomposition -> sortera fallande. */
def pca(rows: Mat): Pca =
  val means = rows.transpose.map(c => c.sum / c.size)
  val centered = rows.map(_.lazyZip(means).map(_ - _))
  val (eig, vecs) = LinAlg.jacobi(LinAlg.covariance(centered))
  val order = eig.indices.sortBy(i => -eig(i)).toVector
  val sortedEig = order.map(eig)
  val total = sortedEig.map(math.max(_, 0.0)).sum
  val explained = sortedEig.map(e => if total > 0 then math.max(e, 0.0) / total else 0.0)
  val loadings = order.map(idx => vecs.map(_(idx))) // kolumn idx = egenvektor
  Pca(means, sortedEig, loadings, explained)

/** Projektion av observationer på de k första komponenterna (PC-scores). */
def project(rows: Mat, p: Pca, k: Int): Mat =
  rows.map { r =>
    val c = r.lazyZip(p.mean).map(_ - _)
    Vector.tabulate(k)(j => c.lazyZip(p.loadings(j)).map(_ * _).sum)
  }

// ----------------------------------------------------------- Orkestrering

val Raw = Path.of("data", "raw")
val SleepMs = 2000L
val Kraftslag = Vector("Vind", "Sol", "Vattenkraft", "Kärnkraft", "Kraftvärme/övr")
// 15-min-eran: generationen rapporteras i kvart från 2 dec 2025 (priser från
// 1 okt, men generationen binder). Hela 15-min-rapporten utgår härifrån.
val FifteenMinStart = "2025-12-02 00:00:00+01"

def yearSpan(year: Int): (OffsetDateTime, OffsetDateTime) =
  val s = OffsetDateTime.of(year, 1, 1, 0, 0, 0, 0, ZoneOffset.UTC)
  val now = OffsetDateTime.now(ZoneOffset.UTC)
  (s, if s.plusYears(1).isAfter(now) then now else s.plusYears(1))

def skipIfExists(p: Path): Boolean =
  if Files.exists(p) then { println(s"  finns: $p"); true }
  else false

/** Manadsspann inom ett ar, klippt mot nutid (senaste ar ar partiellt). */
def monthlySpans(year: Int): Seq[(OffsetDateTime, OffsetDateTime)] =
  val now = OffsetDateTime.now(ZoneOffset.UTC)
  (1 to 12).flatMap { m =>
    val s = OffsetDateTime.of(year, m, 1, 0, 0, 0, 0, ZoneOffset.UTC)
    if s.isAfter(now) then None
    else Some((s, if s.plusMonths(1).isAfter(now) then now else s.plusMonths(1)))
  }

/**
 * Hamtar ett arsspann manad for manad och slar ihop raderna. ENTSO-E tar sedan hosten 2026 bara P1M
 * for A75 (AGGREGATED_GENERATION_PER_TYPE_R3) och A11 (NET_CROSS_BORDER_PHYSICAL_FLOWS_R3): ett
 * arsanrop ger HTTP 400 "larger than maximum allowed period 'P1M'" i stallet for data, aven for
 * gamla ar. A44 (pris) och A85 (obalans) tar fortfarande helar och rors inte. Spannen ar halvoppna
 * [manad, nasta manad) sa de moter varandra utan vare sig lucka eller dubblett.
 */
def fetchMonthly(year: Int, f: (OffsetDateTime, OffsetDateTime) => Seq[Row]): Seq[Row] =
  val spans = monthlySpans(year)
  spans.zipWithIndex.flatMap { case ((from, to), i) =>
    val rows = f(from, to)
    if i < spans.size - 1 then Thread.sleep(SleepMs)
    rows
  }

/**
 * zon = "all" eller en enskild zon ("SE_4"). load (A65) och maxbex (JAO) ingar inte i "all": ingen
 * mart eller dygnssida laser dem, och de hamtas bara for analyser som behover dem
 * (modell/se4-vind).
 */
def doFetch(start: Int, end: Int, data: String, zon: String = "all"): Unit =
  val kinds = data match
    case "all" => List("generation", "prices", "imbalance", "flows", "capacity")
    case k => List(k)
  val zoner = Zones.toSeq.sortBy(_._1).filter((z, _) => zon == "all" || z == zon)
  if zoner.isEmpty then sys.error(s"okand zon: $zon (${Zones.keys.toSeq.sorted.mkString(", ")})")
  for
    year <- start to end
    (zone, eic) <- zoner
    kind <- kinds
  do
    val (from, to) = yearSpan(year)
    if !from.isAfter(to) then
      println(s"$kind $zone $year")
      val p = Raw.resolve(kind).resolve(s"${zone}_$year.parquet")
      kind match
        case "generation" if !skipIfExists(p) =>
          // A75 tar bara en manad at gangen, se fetchMonthly.
          writeParquet(p, zone, "psr_type", "mw", fetchMonthly(year, fetchGeneration(eic, _, _)))
          Thread.sleep(SleepMs)
        case "prices" if !skipIfExists(p) =>
          writeParquet(p, zone, "kontrakt", "eur_mwh", fetchPrices(eic, from, to))
          Thread.sleep(SleepMs)
        case "capacity" if !skipIfExists(p) =>
          // A68 ar ett arsvarde per kraftslag - ett anrop per zon och ar. CI hamtar
          // den som valfri datamangd (fetch-year.sh), ingen mart laser den annu.
          writeParquet(p, zone, "psr_type", "mw", fetchCapacity(eic, from, to))
          Thread.sleep(SleepMs)
        case "imbalance" if !skipIfExists(p) =>
          writeParquet(p, zone, "category", "eur_mwh", fetchImbalance(eic, from, to))
          Thread.sleep(SleepMs)
        case "load" if !skipIfExists(p) =>
          // A65 manadsvis som for DE/FR: ett helt ar i ett anrop ar inte garanterat.
          writeParquet(p, zone, "kategori", "mw", fetchMonthly(year, fetchLoad(eic, _, _)))
          Thread.sleep(SleepMs)
        case "maxbex" if !skipIfExists(p) =>
          writeParquet(p, zone, "border", "mw", fetchMaxBexAr(zone, year))
        case "flows" if !skipIfExists(p) =>
          // A11 tar, som A75, bara en manad at gangen - se fetchMonthly.
          val rows = Neighbours(zone).toSeq.flatMap { (nb, nbEic) =>
            val imp = fetchMonthly(year, fetchFlows(eic, nbEic, s"$nb>$zone", _, _))
            Thread.sleep(SleepMs)
            val exp = fetchMonthly(year, fetchFlows(nbEic, eic, s"$zone>$nb", _, _))
              .map(r => r.copy(value = -r.value)) // export negativt
            Thread.sleep(SleepMs)
            imp ++ exp
          }
          writeParquet(p, zone, "border", "mw", rows)
        case _ => () // fanns redan

// ------------------------------------------------------------ JAO maxBex

/**
 * Nordisk flodesbaserad kapacitetsberakning (fran 2024-10-29): JAO:s publiceringsverktyg ger det
 * storsta bilaterala utbytet (maxBex) per grans och marknadstidsenhet. ENTSO-E publicerar inte
 * detta - A61 och A31 dag-fore svarar "No matching data" for SE4:s granser efter overgangen, och
 * B09 (flodesbaserade allokeringar) likasa. maxBex galler en grans i taget: summan over gransen ar
 * inte nodvandigtvis genomforbar samtidigt.
 */
val JaoMaxBex = "https://publicationtool.jao.eu/nordic/api/data/maxExchanges"

/** JAO:s zonnamn ("SE4", "DK2", "DE") till repots ("SE_4", "DK_2", "DE_LU"). */
def jaoZon(z: String): String = z match
  case "DE" => "DE_LU"
  case s if s.matches("[A-Z]{2}[0-9]") => s.take(2) + "_" + s.drop(2)
  case s => s

/**
 * Plockar ut zonens exportgranser ur ett maxExchanges-svar. Virtuella hjalpzoner (SE3SWL m.fl.,
 * SydVastlanken) hoppas over: de ar ingen handelsbar grans. key = "SE_4>DK_2".
 */
def parseMaxBex(json: String, zone: String): Seq[Row] =
  val jz = zone.replace("_", "")
  val pre = s"border_${jz}_"
  ujson.read(json)("data").arr.toSeq.flatMap { r =>
    val ts = OffsetDateTime.parse(r("dateTimeUtc").str)
    r.obj.toSeq.collect {
      case (k, v) if k.startsWith(pre) && !k.contains("SWL") && !v.isNull =>
        Row(ts, s"$zone>${jaoZon(k.stripPrefix(pre))}", v.num)
    }
  }

def fetchMaxBex(zone: String, from: OffsetDateTime, to: OffsetDateTime): Seq[Row] =
  @annotation.tailrec
  def hamta(forsok: Int): String =
    val resp = requests.get(
      JaoMaxBex,
      params = Seq("FromUtc" -> from.format(Iso), "ToUtc" -> to.format(Iso)),
      connectTimeout = 30000,
      readTimeout = 120000,
      check = false
    )
    if resp.statusCode == 200 then resp.text()
    else if forsok >= 4 then
      sys.error(s"JAO svarade ${resp.statusCode} for $from: ${resp.text().take(200)}")
    else
      System.err.println(s"  JAO ${resp.statusCode} - forsok $forsok/4, vantar ${5 * forsok}s")
      Thread.sleep(5000L * forsok)
      hamta(forsok + 1)
  parseMaxBex(hamta(1), zone)

/**
 * Dygn for dygn: langre fonster ger tomt svar fran JAO (uppmatt 2026-12-23, en vecka = 0 rader).
 */
def fetchMaxBexAr(zone: String, year: Int): Seq[Row] =
  val (from, to) = yearSpan(year)
  Iterator
    .iterate(from)(_.plusDays(1))
    .takeWhile(_.isBefore(to))
    .flatMap { d =>
      val rows = fetchMaxBex(zone, d, if d.plusDays(1).isAfter(to) then to else d.plusDays(1))
      Thread.sleep(SleepMs / 2)
      rows
    }
    .toSeq

/**
 * Hamtar DE/FR: produktion (A75), pris (A44) och total last (A65) till data/raw/eu/. Inga floden -
 * nettoimport = last - produktion i exporten.
 */
def doFetchEu(start: Int, end: Int): Unit =
  val base = Raw.resolve("eu")
  for
    year <- start to end
    (zone, eic) <- EuZones
  do
    val spans = monthlySpans(year)
    if spans.nonEmpty then
      // DE:s A75 for ett helt ar timeoutar (enormt svar) - och ENTSO-E tar
      // numera anda bara P1M - sa hamta manadsvis och sla ihop; en Parquet-fil
      // per zon/ar (skipIfExists pa arsniva).
      def w(
          kind: String,
          keyCol: String,
          valCol: String,
          f: (OffsetDateTime, OffsetDateTime) => Seq[Row]
      ): Unit =
        val p = base.resolve(kind).resolve(s"${zone}_$year.parquet")
        if !skipIfExists(p) then
          println(s"eu/$kind $zone $year (${spans.size} man)")
          writeParquet(p, zone, keyCol, valCol, fetchMonthly(year, f))
      w("generation", "psr_type", "mw", fetchGeneration(eic, _, _))
      w("prices", "kontrakt", "eur_mwh", fetchPrices(eic, _, _))
      w("load", "kategori", "mw", fetchLoad(eic, _, _))

// ------------------------------------------------- Inkrementell hamtning

/**
 * Manaderna som den dagliga korningen hamtar om: innevarande och foregaende manad, plus en
 * roterande aldre manad ur de tolv dessforinnan. Att hamta om hela aret varje dygn tog over tre
 * timmar i december (A75 och A11 tar bara en manad per anrop), och en dag med ett trogt ENTSO-E
 * slog i Actions sextimmarsgrans. ENTSO-E rattar ibland data i efterhand; med rotationen hamtas
 * varje manad det senaste aret om var tolfte dag i stallet for varje dag.
 */
def manadsplan(now: OffsetDateTime): Seq[YearMonth] =
  val nu = YearMonth.from(now.withOffsetSameInstant(ZoneOffset.UTC))
  Seq(nu.minusMonths(2 + now.toLocalDate.toEpochDay % 12), nu.minusMonths(1), nu)

/** Halvoppet manadsspann i UTC, klippt mot nutid - samma grans som monthlySpans. */
def manadsspann(ym: YearMonth, now: OffsetDateTime): (OffsetDateTime, OffsetDateTime) =
  val s = ym.atDay(1).atStartOfDay().atOffset(ZoneOffset.UTC)
  (s, if s.plusMonths(1).isAfter(now) then now else s.plusMonths(1))

/**
 * Hamtar planens manader for en zon och ett dataset och slar ihop dem med arsfilerna. Saknas
 * innevarande ars fil (nyar, kall cache) hamtas hela aret som forr. Saknas ett tidigare ars fil
 * hoppas det over: de aren ager backfillen, och en fil med bara en manad i skulle se ut som ett
 * klart ar.
 */
def uppdateraManader(
    dir: Path,
    zone: String,
    keyCol: String,
    valCol: String,
    plan: Seq[YearMonth],
    now: OffsetDateTime,
    skapa: Boolean = false
)(hamta: (OffsetDateTime, OffsetDateTime) => Seq[Row]): Unit =
  for (ar, manader) <- plan.groupBy(_.getYear).toSeq.sortBy(_._1) do
    val p = dir.resolve(s"${zone}_$ar.parquet")
    def delar = manader.sorted.map { ym =>
      val (fr, till) = manadsspann(ym, now)
      val rows = hamta(fr, till).filter(r => !r.ts.isBefore(fr) && r.ts.isBefore(till))
      Thread.sleep(SleepMs)
      (fr, till) -> rows
    }
    if Files.exists(p) then mergeParquet(p, zone, keyCol, valCol, delar)
    else if skapa then
      // Bara med uttryckliga --manader: en fil byggs upp manad for manad, sa ett
      // fel kostar en manad i stallet for ett helt ar. Filen kan alltsa vara
      // ofullstandig, vilket backfillen inte ser - anvand inte for CI-cachen.
      println(s"  $p saknas -> skapas av ${manader.sorted.mkString(", ")}")
      writeParquet(p, zone, keyCol, valCol, delar.flatMap(_._2))
    else if ar == now.getYear then
      println(s"  $p saknas -> hamtar hela $ar")
      writeParquet(p, zone, keyCol, valCol, fetchMonthly(ar, hamta))
    else println(s"  $p saknas -> hoppar over $ar (tidigare ar ags av backfillen)")

/**
 * manader tom = den dagliga planen (manadsplan). Med uttryckliga manader ("2025-01,2025-02") hamtas
 * just de, och en saknad arsfil skapas - for manuell hamtning dar en lang hamtning behover kunna
 * aterupptas manad for manad.
 */
def doFetchInkrementell(data: String, zon: String = "all", manader: Seq[YearMonth] = Nil): Unit =
  val now = OffsetDateTime.now(ZoneOffset.UTC)
  val plan = if manader.nonEmpty then manader else manadsplan(now)
  val skapa = manader.nonEmpty
  val kinds = data match
    case "all" => List("generation", "flows")
    case k @ ("generation" | "flows") => List(k)
    case k => sys.error(s"--inkrementell galler generation och flows, inte $k")
  val zoner = Zones.toSeq.sortBy(_._1).filter((z, _) => zon == "all" || z == zon)
  if zoner.isEmpty then sys.error(s"okand zon: $zon")
  for (zone, eic) <- zoner; kind <- kinds do
    println(s"$kind $zone ${plan.mkString(", ")}")
    kind match
      case "generation" =>
        uppdateraManader(Raw.resolve(kind), zone, "psr_type", "mw", plan, now, skapa)(
          fetchGeneration(eic, _, _)
        )
      case _ =>
        uppdateraManader(Raw.resolve(kind), zone, "border", "mw", plan, now, skapa) { (fr, till) =>
          Neighbours(zone).toSeq.flatMap { (nb, nbEic) =>
            val imp = fetchFlows(eic, nbEic, s"$nb>$zone", fr, till)
            Thread.sleep(SleepMs)
            val exp =
              fetchFlows(nbEic, eic, s"$zone>$nb", fr, till).map(r => r.copy(value = -r.value))
            Thread.sleep(SleepMs)
            imp ++ exp
          }
        }

def doFetchEuInkrementell(): Unit =
  val now = OffsetDateTime.now(ZoneOffset.UTC)
  val plan = manadsplan(now)
  for (zone, eic) <- EuZones.toSeq.sortBy(_._1) do
    def w(kind: String, keyCol: String, valCol: String)(
        f: (OffsetDateTime, OffsetDateTime) => Seq[Row]
    ): Unit =
      println(s"eu/$kind $zone ${plan.mkString(", ")}")
      uppdateraManader(Raw.resolve("eu").resolve(kind), zone, keyCol, valCol, plan, now)(f)
    w("generation", "psr_type", "mw")(fetchGeneration(eic, _, _))
    w("prices", "kontrakt", "eur_mwh")(fetchPrices(eic, _, _))
    w("load", "kategori", "mw")(fetchLoad(eic, _, _))

/**
 * SE4: stoppad vindkraft mot 70-procentsregeln -> viz/modell/se4-vind.html med huvudbilden som SVG
 * och PNG. SQL:en (viz/se4-vind.sql) kors med samma skriptkorare som transform, ritningen av
 * viz/render-se4-vind.py. Kravs SE4:s radata, hamtad med till exempel
 *
 * ./mill Elmix.scala fetch --start 2025 --end 2026 --data load --zon SE_4
 *
 * for generation, load, flows, capacity och maxbex (maxbex fran JAO, ingen nyckel). load och maxbex
 * ingar inte i den dagliga hamtningen, sa sidan byggs inte om automatiskt: kor om kommandot nar
 * analysen ska uppdateras och committa sidan med bilderna.
 */
def doSe4(): Unit =
  // Nagon fil per datamangd racker: A68 saknas for SE4 2025 hos ENTSO-E, och SQL:en faller da
  // tillbaka pa arets 99,9-percentil.
  val saknas = Seq("generation", "load", "flows", "capacity", "maxbex").filterNot { k =>
    val d = Raw.resolve(k)
    Files.isDirectory(d) && Files.list(d).anyMatch(_.getFileName.toString.startsWith("SE_4_"))
  }
  if saknas.nonEmpty then
    sys.error(s"SE4-radata saknas for ${saknas.mkString(", ")} - hamta med fetch --zon SE_4")
  Files.createDirectories(Path.of("viz", "data", "se4"))
  runScript(":memory:", Path.of("viz", "se4-vind.sql"))
  val r = os
    .proc("python3", "viz/render-se4-vind.py")
    .call(stdout = os.Inherit, stderr = os.Inherit, check = false)
  if r.exitCode != 0 then sys.error(s"render-se4-vind.py misslyckades (exit ${r.exitCode})")

def doTransform(): Unit =
  Files.createDirectories(Path.of("data", "marts"))
  runScript("elmix.duckdb", Path.of("transform.sql"))
  println("Klart. Marts i data/marts/.")

/**
 * PCA på timvis produktionsmix (kraftslagsandelar) per zon. Läser fct_gen ur elmix.duckdb (kräver
 * att transform körts) och skriver tre marts: pca_explained (förklarad varians per komponent),
 * pca_loadings (kraftslagens vikt per komponent) och pca_scores (varje timmes projektion på PC1/PC2
 * för biplot).
 */
def doPca(): Unit =
  Files.createDirectories(Path.of("data", "marts"))
  val filters = Kraftslag.zipWithIndex
    .map((k, i) => s"sum(mwh) FILTER (WHERE kraftslag='${k.replace("'", "''")}') AS f$i")
    .mkString(",\n        ")
  val shares = Kraftslag.indices
    .map(i => s"COALESCE(f$i, 0) / tot")
    .mkString(", ")
  val q =
    s"""
      WITH h AS (
        SELECT zone, ts AS hr, kraftslag, sum(mwh) AS mwh
        FROM fct_gen WHERE ts >= TIMESTAMPTZ '$FifteenMinStart' GROUP BY 1, 2, 3
      ),
      p AS (
        SELECT zone, hr,
        $filters,
        sum(mwh) AS tot
        FROM h GROUP BY 1, 2
      )
      SELECT zone, epoch_ms(hr) AS t, $shares
      FROM p WHERE tot > 0
      ORDER BY zone, hr
    """
  // Effektiv kant: läs (timestamp, andelsvektor) per zon ur DuckDB.
  val byZone = scala.collection.mutable.LinkedHashMap
    .empty[String, scala.collection.mutable.ArrayBuffer[(Long, Vector[Double])]]
  withConn("elmix.duckdb") { conn =>
    val rs = conn.createStatement().executeQuery(q)
    while rs.next() do
      val z = rs.getString(1)
      val t = rs.getLong(2)
      val row = Kraftslag.indices.map(i => rs.getDouble(i + 3)).toVector
      byZone.getOrElseUpdate(z, scala.collection.mutable.ArrayBuffer.empty) += (t -> row)
  }
  // Ren kärna: PCA + projektion per zon. Kraftslag som saknas i zonen (t.ex.
  // kärnkraft/sol i SE1, identiskt noll -> noll varians) utesluts; annars
  // skulle de bli triviala spök-egenvektorer med loading 1.0 på en komponent
  // som förklarar 0 % varians.
  val results = byZone.toSeq.map { (z, obs) =>
    val full = obs.map(_._2).toVector
    val present = Kraftslag.indices.filter(i => full.map(_(i)).distinct.size > 1).toVector
    val fuels = present.map(Kraftslag)
    val mat = full.map(r => present.map(r))
    val p = pca(mat)
    (z, fuels, p, obs.map(_._1).toVector, project(mat, p, 2))
  }
  val explainedRows = results.flatMap { (z, _, p, _, _) =>
    p.explained.zip(p.eigenvalues).zipWithIndex.map { case ((ratio, ev), k) =>
      Seq[Any](z, k + 1, ev, ratio)
    }
  }
  val loadingRows = results.flatMap { (z, fuels, p, _, _) =>
    p.loadings.zipWithIndex.flatMap { (vec, k) =>
      fuels.zip(vec).map((slag, w) => Seq[Any](z, k + 1, slag, w))
    }
  }
  val scoreRows = results.flatMap { (z, _, _, ts, sc) =>
    ts.lazyZip(sc).map((t, s) => Seq[Any](z, t, s(0), s(1)))
  }
  writeTable(
    Path.of("data", "marts", "pca_explained.parquet"),
    "zone VARCHAR, pc INTEGER, eigenvalue DOUBLE, explained DOUBLE",
    explainedRows
  )
  writeTable(
    Path.of("data", "marts", "pca_loadings.parquet"),
    "zone VARCHAR, pc INTEGER, kraftslag VARCHAR, loading DOUBLE",
    loadingRows
  )
  writeTable(
    Path.of("data", "marts", "pca_scores.parquet"),
    "zone VARCHAR, t BIGINT, pc1 DOUBLE, pc2 DOUBLE",
    scoreRows
  )
  // Loggar förklarad varians (sanity: summerar till ~1 per zon).
  results.foreach { (z, fuels, p, _, _) =>
    val pcts = p.explained.take(3).map(r => f"${r * 100}%.0f%%").mkString(", ")
    println(s"  ${z.replace("_", "")}: PC1-3 = $pcts  (kraftslag=${fuels.size})")
  }
  println("Klart. PCA-marts i data/marts/.")

/** Skriver godtyckliga rader till en Parquet-fil via en temporär DuckDB-tabell. */
def writeTable(path: Path, ddl: String, rows: Seq[Seq[Any]]): Unit =
  withConn(":memory:") { conn =>
    val st = conn.createStatement()
    st.execute(s"CREATE TABLE t ($ddl)")
    val cols = ddl.split(",").length
    val ph = Vector.fill(cols)("?").mkString(", ")
    val ps = conn.prepareStatement(s"INSERT INTO t VALUES ($ph)")
    var i = 0
    rows.foreach { r =>
      r.zipWithIndex.foreach((v, j) => ps.setObject(j + 1, v))
      ps.addBatch(); i += 1
      if i % 5000 == 0 then ps.executeBatch()
    }
    ps.executeBatch()
    st.execute(
      s"COPY t TO '${path.toString.replace("'", "''")}' (FORMAT parquet, COMPRESSION zstd, COMPRESSION_LEVEL 22)"
    )
    println(s"  -> $path  (${rows.size} rader)")
  }

// ----------------------------------------------------------------- Test
/**
 * Självtest av PCA-kärnan mot analytiskt kända egenvärden. Helt fristående (ingen DuckDB). Kör:
 * mill Elmix.scala test. Fångar bl.a. tecken-/vinkelfel i Jacobi-rotationen (test 2 har skild
 * diagonal).
 */
def runTests(): Unit =
  var fails = 0
  def check(name: String, cond: Boolean, detail: => String = ""): Unit =
    if cond then println(s"  PASS  $name")
    else { fails += 1; println(s"  FAIL  $name  $detail") }
  def approx(a: Double, b: Double, tol: Double = 1e-8): Boolean = math.abs(a - b) <= tol
  def sortedEig(m: Mat): Vector[Double] = LinAlg.jacobi(m)._1.sortBy(-_)

  // 1. Diagonalmatris -> egenvärden = diagonalen.
  val d = Vector(Vector(5.0, 0, 0), Vector(0.0, 3, 0), Vector(0.0, 0, 8))
  check("diagonal 3x3", sortedEig(d).lazyZip(Vector(8.0, 5, 3)).forall(approx(_, _)))

  // 2. 2x2 med skild diagonal: [[2,1],[1,3]] -> egenvärden (5 ± √5)/2.
  //    Med fel rotationsvinkel (a_pp-a_qq i st.f. a_qq-a_pp) blir det här fel.
  val m2 = Vector(Vector(2.0, 1.0), Vector(1.0, 3.0))
  val exp2 = Vector((5 + math.sqrt(5)) / 2, (5 - math.sqrt(5)) / 2)
  check(
    "2x2 distinkt diagonal",
    sortedEig(m2).lazyZip(exp2).forall(approx(_, _)),
    s"fick ${sortedEig(m2)}, väntade $exp2"
  )

  // 3. Rekonstruktion A ≈ V·diag(λ)·Vᵀ för en symmetrisk 3x3.
  val a3 = Vector(Vector(4.0, 1, 2), Vector(1.0, 5, 3), Vector(2.0, 3, 6))
  val (ev, v) = LinAlg.jacobi(a3)
  val lam = Vector.tabulate(3, 3)((i, j) => if i == j then ev(i) else 0.0)
  val recon = LinAlg.matmul(LinAlg.matmul(v, lam), LinAlg.transpose(v))
  val reconErr = (for i <- 0 until 3; j <- 0 until 3 yield math.abs(recon(i)(j) - a3(i)(j))).max
  check("rekonstruktion VΛVᵀ", reconErr < 1e-8, s"max fel $reconErr")

  // 4. Egenvektorer ortonormala: VᵀV = I.
  val vtv = LinAlg.matmul(LinAlg.transpose(v), v)
  val orthoErr = (for i <- 0 until 3; j <- 0 until 3
  yield math.abs(vtv(i)(j) - (if i == j then 1.0 else 0.0))).max
  check("ortonormala egenvektorer", orthoErr < 1e-8, s"max fel $orthoErr")

  // 5. Trace bevaras: Σλ = trace(A).
  check("trace bevaras", approx(ev.sum, a3.indices.map(i => a3(i)(i)).sum))

  // 6. Singulär matris (andelar summerar till 1 -> rangbrist): kovariansen av
  //    [s, 1-s] är [[v,-v],[-v,v]] med egenvärden 2v och 0.
  val xs = Vector(0.1, 0.4, 0.7, 0.2, 0.9, 0.5)
  val p = pca(xs.map(x => Vector(x, 1.0 - x)))
  check("singulär: nollegenvärde", approx(p.eigenvalues.min, 0.0), s"min ${p.eigenvalues.min}")
  check("singulär: inga NaN", (p.eigenvalues ++ p.loadings.flatten).forall(x => !x.isNaN))
  check("förklarad summerar till 1", approx(p.explained.sum, 1.0))

  // 7. describeFault plockar ut Reason ur ett Acknowledgement. ENTSO-E lagger forklaringen
  //    efter XML-deklaration och namespace, dvs. bortom de 200 tecken som loggen tidigare
  //    trunkerade till - "bortom 200 tecken" ar regressionsvakten for just det.
  val ackText = "No matching data found for Data item Day-ahead Prices [12.1.D]"
  val ack = s"""<?xml version="1.0" encoding="UTF-8"?>
<Acknowledgement_MarketDocument xmlns="urn:iec62325.351:tc57wg16:451-1:acknowledgementdocument:7:0">
  <mRID>60f0551b-b3bb-4</mRID>
  <createdDateTime>2026-08-29T12:37:58Z</createdDateTime>
  <Reason>
    <code>999</code>
    <text>$ackText</text>
  </Reason>
</Acknowledgement_MarketDocument>"""
  check("describeFault: kod och text", describeFault(ack) == s"999 $ackText", describeFault(ack))
  check(
    "describeFault: bortom 200 tecken",
    !ack.take(200).contains(ackText) && describeFault(ack).contains(ackText)
  )
  val ackUtanText = ack.replace(s"<text>$ackText</text>", "")
  check("describeFault: bara kod", describeFault(ackUtanText) == "999", describeFault(ackUtanText))
  val skrap = "<html><body>502 Bad Gateway</body></html>"
  check("describeFault: utan Reason -> trunkering", describeFault(skrap) == skrap)
  val fritext = "plain text fel"
  check("describeFault: icke-XML -> trunkering", describeFault(fritext) == fritext)

  // 8. klassificera skiljer legitim tomhet fran fel. ENTSO-E anvander kod 999 for
  //    bada, sa bara Reason-texten skiljer dem at - det var precis den harden som
  //    lat 2026-08-29 tyst publicera ett ar utan generation.
  check("klassificera: 200 -> Ok", klassificera(200, "") == ApiSvar.Ok)
  check(
    "klassificera: 400 no matching data -> IngenData",
    klassificera(400, s"999 $ackText") == ApiSvar.IngenData
  )
  check(
    "klassificera: 400 annan orsak -> Permanent",
    klassificera(400, "999 Please provide a valid period") == ApiSvar.Permanent
  )
  check(
    "klassificera: 429 -> Transient",
    klassificera(429, "too many requests") == ApiSvar.Transient
  )
  check("klassificera: 503 -> Transient", klassificera(503, "unavailable") == ApiSvar.Transient)
  check("klassificera: 401 -> Permanent", klassificera(401, "unauthorized") == ApiSvar.Permanent)
  check(
    "klassificera: versaler spelar ingen roll",
    klassificera(400, "999 NO MATCHING DATA FOUND") == ApiSvar.IngenData
  )
  // Ett 200 vars enda innehall ar ett Acknowledgement ar inte data. Utan de har
  // tre gar samma tysta bortfall som 2026-08-29 igenom, bara via status 200.
  check(
    "klassificera: 200 + ack no matching data -> IngenData",
    klassificera(200, s"999 $ackText", harData = false) == ApiSvar.IngenData
  )
  check(
    "klassificera: 200 + okand ack -> Permanent",
    klassificera(200, "999 Quota exceeded", harData = false) == ApiSvar.Permanent
  )
  check(
    "klassificera: 200 utan dokument alls -> IngenData",
    klassificera(200, "", harData = false) == ApiSvar.IngenData
  )

  // Ett felsvar som inte ar ett ENTSO-E-dokument ar infrastruktur, inte ett
  // avvisat anrop. Korningen 2026-09-02 fick en naken 404-sida fran en proxy
  // mitt i en rad 503:or och hardfelade direkt i stallet for att forsoka om.
  val proxy404 = "<html>\n<head><title>404 Not Found</title></head>\n</html>"
  check("arEntsoeSvar: Acknowledgement -> true", arEntsoeSvar(ack))
  check("arEntsoeSvar: proxy-HTML -> false", !arEntsoeSvar(proxy404))
  check("arEntsoeSvar: skrap -> false", !arEntsoeSvar("plain text fel"))
  check(
    "klassificera: 404 fran proxy -> Transient",
    klassificera(404, describeFault(proxy404), franEntsoe = false) == ApiSvar.Transient
  )
  check(
    "klassificera: 400 fran ENTSO-E -> Permanent",
    klassificera(400, "999 Please provide a valid period", franEntsoe = true) == ApiSvar.Permanent
  )
  check(
    "klassificera: 200 utan dokument paverkas inte av franEntsoe",
    klassificera(200, "", harData = false, franEntsoe = false) == ApiSvar.IngenData
  )

  // 9. Forsoksbudgeten ar per felslag. Med den tidigare delade raknaren racker
  //    det att ett 503 foljs av EN timeout for att timeoutbudgeten ska se ut som
  //    uttomd - blandade sekvenser ar precis vad en belastad ENTSO-E ger, och
  //    precis det fall de gamla testerna inte kunde na.
  val blandat = Forsok().inc(Felslag.Transient).inc(Felslag.Timeout)
  check("blandat: 503 ater inte ur timeoutbudgeten", blandat.antal(Felslag.Timeout) == 1)
  check(
    "blandat: forsta timeouten efter ett 503 vantar, ger inte upp",
    nastaForsok(Felslag.Timeout, blandat.antal(Felslag.Timeout)) != Beslut.GeUpp
  )
  check(
    "timeout ger upp pa sitt andra forsok",
    nastaForsok(Felslag.Timeout, 2) == Beslut.GeUpp
  )
  check(
    "transient ger upp pa sitt fjarde forsok",
    nastaForsok(Felslag.Transient, 4) == Beslut.GeUpp
  )
  check("transientSlag: 429 -> Rate", transientSlag(429) == Felslag.Rate)
  check("transientSlag: 503 -> Transient", transientSlag(503) == Felslag.Transient)
  check("transientSlag: gateway 599 -> Timeout", transientSlag(599) == Felslag.Timeout)
  check("transientSlag: gateway 527 -> Timeout", transientSlag(527) == Felslag.Timeout)
  check(
    "gateway-599 ger upp pa timeoutbudgeten, inte 5xx-budgeten",
    nastaForsok(transientSlag(599), ApiForsok(Felslag.Timeout)) == Beslut.GeUpp
  )
  check(
    "permanent ger upp direkt",
    nastaForsok(Felslag.Permanent, 1) == Beslut.GeUpp
  )
  check(
    "429 backar av langre an 5xx",
    (nastaForsok(Felslag.Rate, 1), nastaForsok(Felslag.Transient, 1)) match
      case (Beslut.Vanta(r), Beslut.Vanta(t)) => r > t
      case _ => false
  )
  check(
    "Retry-After vinner nar den ber om mer",
    nastaForsok(Felslag.Rate, 1, Some(600000L)) == Beslut.Vanta(600000L)
  )
  check(
    "Retry-After kortare an trappan ignoreras",
    nastaForsok(Felslag.Transient, 1, Some(1000L)) == Beslut.Vanta(
      ApiBackoffMs(Felslag.Transient)(0)
    )
  )
  check(
    "Retry-After: sekunder tolkas",
    retryAfterMs(Map("retry-after" -> Seq("30"))) == Some(30000L)
  )
  check(
    "Retry-After: skrap ger None",
    retryAfterMs(Map("retry-after" -> Seq("Wed, 21 Oct"))).isEmpty
  )
  check(
    "Retry-After klampas",
    retryAfterMs(Map("retry-after" -> Seq("99999"))) == Some(ApiRetryAfterMaxS * 1000)
  )

  // Backofftabellen indexeras direkt av nastaForsok, sa den maste racka for
  // budgeten. Och timeout maste ha strikt farre forsok an 429/5xx, annars ater
  // en hangande endpoint upp jobbet nar fetch-year.sh dessutom kor om fetch
  // fyra ganger.
  for slag <- Vector(Felslag.Transient, Felslag.Rate, Felslag.Timeout) do
    check(
      s"backoff $slag racker for budgeten",
      ApiBackoffMs(slag).nonEmpty && ApiForsok(slag) - 1 <= ApiBackoffMs(slag).length
    )
  check(
    "timeout far farre forsok an 429/5xx",
    ApiForsok(Felslag.Timeout) < ApiForsok(Felslag.Transient) &&
      ApiForsok(Felslag.Timeout) >= 1
  )

  // A68: P1Y-period -> en rad per kraftslag, ts = periodstart, okand psr -> Other.
  val capXml = XML.loadString(
    """<GL_MarketDocument>
      |<TimeSeries><MktPSRType><psrType>B19</psrType></MktPSRType>
      |<Period><timeInterval><start>2025-12-31T23:00Z</start><end>2026-12-31T23:00Z</end></timeInterval>
      |<resolution>P1Y</resolution><Point><position>1</position><quantity>1953</quantity></Point></Period></TimeSeries>
      |<TimeSeries><MktPSRType><psrType>B99</psrType></MktPSRType>
      |<Period><timeInterval><start>2025-12-31T23:00Z</start><end>2026-12-31T23:00Z</end></timeInterval>
      |<resolution>P1Y</resolution><Point><position>1</position><quantity>12</quantity></Point></Period></TimeSeries>
      |</GL_MarketDocument>""".stripMargin
  )
  val cap = parseCapacity(capXml)
  check(
    "A68 parsas till en rad per kraftslag",
    cap == Seq(
      Row(OffsetDateTime.parse("2025-12-31T23:00Z"), "Wind Onshore", 1953.0),
      Row(OffsetDateTime.parse("2025-12-31T23:00Z"), "Other", 12.0)
    ),
    s"fick $cap"
  )

  // Manadsplanen: alltid innevarande och foregaende manad, och den roterande
  // manaden gar runt alla tolv manader fore dem pa tolv dygn i foljd.
  val dag0 = OffsetDateTime.parse("2027-01-05T06:00Z")
  val planer = (0 until 12).map(d => manadsplan(dag0.plusDays(d)))
  check(
    "manadsplan: innevarande och foregaende manad (aven over arsskiftet)",
    planer.forall(p => p.takeRight(2) == Seq(YearMonth.of(2026, 12), YearMonth.of(2027, 1))),
    s"fick ${planer.head}"
  )
  val roterade = planer.map(_.head).toSet
  check(
    "manadsplan: rotationen tacker de tolv foregaende manaderna",
    roterade == (2 to 13).map(i => YearMonth.of(2027, 1).minusMonths(i)).toSet,
    s"fick ${roterade.toSeq.sorted}"
  )
  check(
    "manadsspann klipps mot nutid",
    manadsspann(YearMonth.of(2027, 1), dag0) == (OffsetDateTime.parse("2027-01-01T00:00Z"), dag0)
  )

  // mergeParquet: ersatter bara manad+nyckel som kom tillbaka, ror inget annat.
  val tmpDir = Files.createTempDirectory("elmix-merge")
  val mp = tmpDir.resolve("SE_1_2026.parquet")
  val t = (s: String) => OffsetDateTime.parse(s)
  val mar = (t("2026-03-01T00:00Z"), t("2026-04-01T00:00Z"))
  val apr = (t("2026-04-01T00:00Z"), t("2026-05-01T00:00Z"))
  writeParquet(
    mp,
    "SE_1",
    "border",
    "mw",
    Seq(
      Row(t("2026-03-10T00:00Z"), "A", 1),
      Row(t("2026-03-10T00:00Z"), "B", 2),
      Row(t("2026-04-10T00:00Z"), "A", 3)
    )
  )
  mergeParquet(
    mp,
    "SE_1",
    "border",
    "mw",
    Seq(mar -> Seq(Row(t("2026-03-11T00:00Z"), "A", 10)), apr -> Nil)
  )
  val efter = withConn(":memory:") { conn =>
    val rs = conn
      .createStatement()
      .executeQuery(
        s"SELECT strftime(ts AT TIME ZONE 'UTC', '%m-%d') || border || mw::INT FROM read_parquet(${sqlStr(mp)}) ORDER BY 1"
      )
    Iterator.continually(rs).takeWhile(_.next()).map(_.getString(1)).toList
  }
  check(
    "mergeParquet: A i mars ersatt, B i mars och tom april orörda",
    efter == List("03-10B2", "03-11A10", "04-10A3"),
    s"fick $efter"
  )
  val fore = Files.getLastModifiedTime(mp)
  mergeParquet(mp, "SE_1", "border", "mw", Seq(mar -> Nil))
  check(
    "mergeParquet: bara tomma manader -> filen rors inte",
    Files.getLastModifiedTime(mp) == fore && !Files.exists(tmpDir.resolve("SE_1_2026.parquet.tmp"))
  )
  Files.list(tmpDir).forEach(Files.delete(_)); Files.delete(tmpDir)

  // JAO maxBex: SE4:s exportgranser plockas ut, SydVastlanken och null hoppas over.
  val mbx = parseMaxBex(
    """{"data":[{"dateTimeUtc":"2025-06-01T00:00:00Z","border_SE4_DK2":1189.0,
      |"border_DK2_SE4":1419.0,"border_SE4_DE":615.0,"border_SE4_SE3SWL":0.0,
      |"border_SE4_PL":null,"border_SE3_SE4":3777.0}]}""".stripMargin,
    "SE_4"
  )
  check(
    "parseMaxBex: SE4-export, utan SWL och null",
    mbx.map(r => r.key -> r.value).toSet == Set("SE_4>DK_2" -> 1189.0, "SE_4>DE_LU" -> 615.0),
    s"fick $mbx"
  )

  if fails == 0 then println("\nAlla självtester gröna.")
  else { System.err.println(s"\n$fails test misslyckades."); sys.exit(1) }

@main
def main(
    @mainargs.arg(positional = true) command: String,
    start: Int = 2016,
    end: Int = 2026,
    data: String = "all",
    zon: String = "all",
    manader: String = "",
    inkrementell: mainargs.Flag = mainargs.Flag()
): Unit =
  command match
    case "fetch" if inkrementell.value =>
      doFetchInkrementell(
        data,
        zon,
        manader.split(",").map(_.trim).filter(_.nonEmpty).map(YearMonth.parse).toSeq
      )
    case "fetch" => doFetch(start, end, data, zon)
    case "fetcheu" if inkrementell.value => doFetchEuInkrementell()
    case "fetcheu" => doFetchEu(start, end)
    case "transform" => doTransform()
    case "pca" => doPca()
    case "se4" => doSe4()
    case "test" => runTests()
    case other =>
      System.err.println(s"Okant kommando: $other (fetch | fetcheu | transform | pca | se4 | test)")
      sys.exit(1)
  // DuckDB-native kraschar ibland i sitt shutdown-/teardown-lager i CI (efter att
  // arbetet ar klart och "Klart" skrivits) -> non-zero exit utan stacktrace, aven
  // med sys.exit(0) (som kor shutdown-hooks). halt(0) avslutar JVM:en OMEDELBART
  // utan hooks -> hoppar over den kraschande native-staedningen. Sakert har: alla
  // DuckDB-kopplingar ar redan stangda (withConn finally) och filer skrivna.
  // runTests har redan sys.exit(1) vid testfel, sa det maskeras inte.
  System.out.flush()
  Runtime.getRuntime.halt(0)
