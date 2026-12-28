// Minskad elförbrukning: SE per elområde och sektor (SCB ElEO) och Tyskland
// (Energy-Charts nätlast). Läser window.elmixForbrukning
// (viz/export-forbrukning.sh). Orsakstabellen är statisk referensdata med
// källor, som i lagring.js - den ändras när ny forskning kommer, inte dagligen.
(function () {
  'use strict'

  const F = window.elmixForbrukning || { se: {}, de: {} }
  const $ = id => document.getElementById(id)
  const LANGS = ['sv', 'en']
  let lang = 'sv'
  const t = (sv, en) => lang === 'en' ? en : sv
  const nf = (x, d = 0) => x.toLocaleString(lang === 'en' ? 'en-GB' : 'sv-SE',
    { minimumFractionDigits: d, maximumFractionDigits: d })
  const pct = x => (x > 0 ? '+' : '') + nf(x) + ' %'
  const MAN = { sv: ['jan', 'feb', 'mar', 'apr', 'maj', 'jun', 'jul', 'aug', 'sep', 'okt', 'nov', 'dec'],
    en: ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'] }

  // Sektorer i SCB ElEO. "Övrigt" = energisektor + järnväg/spårväg/buss.
  const SEKTOR = [
    { k: 'MinUtvinn', sv: 'Industri', en: 'Industry', c: '#2a78d6' },
    { k: 'Bosts', sv: 'Bostäder och service', en: 'Homes and services', c: '#eb6834' },
    { k: 'Användning', sv: 'Totalt', en: 'Total', c: '#1f1f1d' }
  ]
  const ZONER = ['SE1', 'SE2', 'SE3', 'SE4', 'SE']
  let zon = 'SE4'

  // Serie för zon och sektor; 'SE' = summan av elområdena per månad.
  function serie (z, k) {
    if (z !== 'SE') return F.se[`${z}|${k}`] || {}
    const ut = {}
    ;['SE1', 'SE2', 'SE3', 'SE4'].forEach(e => Object.entries(F.se[`${e}|${k}`] || {})
      .forEach(([m, v]) => { ut[m] = (ut[m] || 0) + v }))
    return ut
  }
  const manader = s => Object.keys(s).sort()
  const ar = s => [...new Set(manader(s).map(m => +m.slice(0, 4)))]

  let seChart = null, deChart = null
  function render () {
    $('title').textContent = t('Minskad elförbrukning: Sverige och Tyskland', 'Falling electricity demand: Sweden and Germany')
    $('lead').textContent = t(
      'Elförbrukningen 2025 var omkring 10 % lägre än 2021 i SE4 och knappt 8 % lägre i Tyskland, men av olika skäl. Under 2026 har gapet krympt till 7–8 % i SE4 (januari–oktober) och omkring 7 % i Tyskland (januari–november). I SE4 är det främst industrin; i Tyskland ligger förbrukningen från nätet lägst under sommarhalvåret, vilket pekar på solceller på tak.',
      'Electricity demand in 2025 was about 10 % below 2021 in SE4 and just under 8 % below in Germany, for different reasons. In 2026 the gap has narrowed to 7–8 % in SE4 (January–October) and about 7 % in Germany (January–November). In SE4 it is mainly industry; in Germany grid load is lowest in the summer half-year, which points to rooftop solar.')

    // ---------------------------------------------------------- Sverige
    const zn = z => z === 'SE' ? t('Hela Sverige', 'All of Sweden') : z
    $('se-title').textContent = t('Sverige: elanvändning per sektor jämfört med 2021', 'Sweden: electricity use by sector compared with 2021')
    $('se-lead').textContent = t(
      'Förändring mot samma månad 2021, i procent. Industrin har legat stadigt lägre, medan bostäder och service minskade kraftigt vintern 2022/23 och sedan återhämtat sig. Januari–oktober 2026 låg bostäder och service i hela Sverige 3 % över samma månader 2021, medan industrin låg 13 % under (17 % i SE4).',
      'Change against the same month in 2021, in percent. Industry has stayed lower, while homes and services fell sharply in winter 2022/23 and have since recovered. In January–October 2026, homes and services in Sweden as a whole were 3 % above the same months of 2021, while industry was 13 % below (17 % in SE4).')
    $('se-zone-legend').textContent = t('Elområde', 'Bidding zone')
    const fs = $('se-zone')
    fs.querySelectorAll('button').forEach(b => b.remove())
    ZONER.forEach(z => {
      const b = document.createElement('button')
      b.textContent = z === 'SE' ? t('Sverige', 'Sweden') : z
      b.classList.toggle('active', z === zon)
      b.setAttribute('aria-pressed', String(z === zon))
      b.onclick = () => { zon = z; render() }
      fs.appendChild(b)
    })

    const tot = serie(zon, 'Användning')
    if (window.echarts && manader(tot).length) {
      seChart = seChart || echarts.init($('se-chart'))
      const series = SEKTOR.map(s => {
        const ser = serie(zon, s.k)
        const data = manader(ser).filter(m => m >= '2022-01').map(m => {
          const bas = ser[`2021${m.slice(4)}`]
          return [m + '-15', bas ? +((ser[m] / bas - 1) * 100).toFixed(1) : null]
        })
        return { name: t(s.sv, s.en), type: 'line', data, symbolSize: 4, color: s.c,
          lineStyle: { width: s.k === 'Användning' ? 1.5 : 2.2, type: s.k === 'Användning' ? 'dashed' : 'solid' } }
      })
      series[0].markLine = { silent: true, symbol: 'none', lineStyle: { color: '#999', width: 1 }, label: { show: false }, data: [{ yAxis: 0 }] }
      seChart.setOption({
        animation: false, useUTC: true,
        grid: { left: 52, right: 24, top: 40, bottom: 36 },
        legend: { top: 6 },
        tooltip: { trigger: 'axis', valueFormatter: v => v == null ? '–' : pct(v) },
        xAxis: { type: 'time' },
        yAxis: { type: 'value', axisLabel: { formatter: v => pct(v) } },
        series
      }, true)
      $('se-chart').setAttribute('aria-label', t(`${zn(zon)}: elanvändning per sektor mot 2021`, `${zn(zon)}: electricity use by sector against 2021`))
    }

    // Årstabell: hela år + innevarande år t.o.m. senaste månad.
    const ms = manader(tot), sista = ms[ms.length - 1] || ''
    const sistaM = +sista.slice(5, 7)
    const ars = ar(tot)
    const sum = (ser, y, n = 12) => Array.from({ length: n }, (_, i) => ser[`${y}-${String(i + 1).padStart(2, '0')}`] || 0).reduce((a, b) => a + b, 0)
    const helaAr = ars.filter(y => ms.filter(m => m.startsWith(y + '-')).length === 12)
    const rader = SEKTOR.map(s => {
      const ser = serie(zon, s.k)
      const v = helaAr.map(y => sum(ser, y))
      const delar = sistaM < 12 ? [ars[0], ars[ars.length - 1]].map(y => sum(ser, y, sistaM)) : null
      return [t(s.sv, s.en), ...v.map(x => nf(x / 1000, 1)), pct((v[v.length - 1] / v[0] - 1) * 100),
        ...(delar ? [pct((delar[1] / delar[0] - 1) * 100)] : [])]
    })
    const jamfor = sistaM < 12 ? [`${ars[ars.length - 1]} ${t('mot', 'vs')} ${ars[0]}, ${MAN[lang][0]}–${MAN[lang][sistaM - 1]}`] : []
    $('se-table').innerHTML = tabell(['TWh', ...helaAr, `${helaAr[0]}→${helaAr[helaAr.length - 1]}`, ...jamfor], rader)
    $('se-foot').textContent = t(
      `Källa: SCB, Elproduktion och elanvändning efter elområde (ElEO), data t.o.m. ${sista}. SCB:s siffror per elområde är modellbaserade och inte temperaturkorrigerade. Industri = mineralutvinning och tillverkning; Totalt omfattar även energisektor, järnväg och förluster.`,
      `Source: Statistics Sweden (SCB), electricity production and use by bidding zone (ElEO), data through ${sista}. SCB's per-zone figures are model-based and not temperature-corrected. Industry = mining and manufacturing; Total also includes the energy sector, railways and losses.`)

    // ---------------------------------------------------------- Tyskland
    const de = F.de || {}
    const dm = Object.keys(de).sort().filter(m => m !== F.de_aktuell_manad)
    const bas = mm => { const v = ['2019', '2021'].map(y => de[`${y}-${mm}`]).filter(x => x); return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null }
    $('de-title').textContent = t('Tyskland: förbrukning från elnätet per månad', 'Germany: grid load by month')
    $('de-lead').textContent = t(
      'Förändring mot snittet av samma månad 2019 och 2021 (2020 utesluten på grund av pandemin). Sommarhalvåret ligger 6–12 % lägre sedan 2023, vintern är nästan tillbaka – mönstret för solceller vars egenanvändning inte syns i nätlasten.',
      'Change against the average of the same month in 2019 and 2021 (2020 excluded because of the pandemic). The summer half-year has been 6–12 % lower since 2023 while winter has nearly recovered – the pattern of rooftop solar, whose self-consumption does not appear in grid load.')
    if (window.echarts && dm.length) {
      deChart = deChart || echarts.init($('de-chart'))
      const data = dm.filter(m => m >= '2022-01').map(m => {
        const b = bas(m.slice(5)); return [m + '-15', b ? +((de[m] / b - 1) * 100).toFixed(1) : null]
      })
      deChart.setOption({
        animation: false, useUTC: true,
        grid: { left: 52, right: 24, top: 24, bottom: 36 },
        tooltip: { trigger: 'axis', valueFormatter: v => v == null ? '–' : pct(v) },
        xAxis: { type: 'time' },
        yAxis: { type: 'value', axisLabel: { formatter: v => pct(v) } },
        series: [{ name: t('Mot 2019/2021', 'vs 2019/2021'), type: 'bar', data, barMaxWidth: 14,
          itemStyle: { color: p => { const mm = +p.value[0].slice(5, 7); return mm >= 4 && mm <= 9 ? '#eb6834' : '#2a78d6' }, borderRadius: [2, 2, 2, 2] } }]
      }, true)
      $('de-chart').setAttribute('aria-label', t('Tysk nätlast per månad mot 2019/2021', 'German grid load by month against 2019/2021'))
    }
    const deAr = [...new Set(dm.map(m => +m.slice(0, 4)))].filter(y => dm.filter(m => m.startsWith(y + '-')).length === 12)
    // Som i SE-tabellen: innevarande år t.o.m. senaste hela månad mot samma månader 2021.
    const deSista = dm[dm.length - 1] || '', deY = deSista.slice(0, 4), deM = +deSista.slice(5, 7)
    const deDelar = deM && deM < 12 ? [sum(de, 2021, deM), sum(de, deY, deM)] : null
    $('de-table').innerHTML = tabell(
      ['', ...deAr, ...(deDelar ? [`${deY} ${t('mot', 'vs')} 2021, ${MAN[lang][0]}–${MAN[lang][deM - 1]}`] : [])],
      [[t('Nätlast, TWh', 'Grid load, TWh'), ...deAr.map(y => nf(sum(de, y), 1)),
        ...(deDelar ? [pct((deDelar[1] / deDelar[0] - 1) * 100)] : [])]])
    $('de-foot').innerHTML = t(
      'Orange staplar = april–september, blå = oktober–mars. Källa: <a href="https://energy-charts.info">Energy-Charts</a> (SMARD/Bundesnetzagentur, CC BY 4.0), nätlast i Tyskland. Pågående månad visas inte.',
      'Orange bars = April–September, blue = October–March. Source: <a href="https://energy-charts.info">Energy-Charts</a> (SMARD/Bundesnetzagentur, CC BY 4.0), German grid load. The current month is not shown.')

    // ---------------------------------------------------------- Orsaker
    $('why-title').textContent = t('Varför? Det som går att belägga', 'Why? What the sources support')
    $('why-lead').textContent = t(
      'Förbrukningsdata visar hur mycket, inte varför. Tabellen samlar de orsaker som har kvantifierats i studier eller av företagen själva.',
      'Demand data show how much, not why. The table collects the causes that studies or the companies themselves have quantified.')
    const W = [
      ['DE', t('Krisbetingad minskning 2022–23 (pris, beteende och industri ihop, väderjusterad)', 'Crisis-driven reduction 2022–23 (price, behaviour and industry combined, weather-adjusted)'),
        t('34 TWh (4,3 %); borta i slutet av 2023', '34 TWh (4.3 %); gone by end of 2023'), '<a href="https://www.umweltbundesamt.de/publikationen/ex-post-evaluation-der-energieverbrauchsminderung">UBA 122/2025</a>'],
      ['DE', t('Lägre produktion i energiintensiv industri', 'Lower output in energy-intensive industry'),
        t('−17,8 % 2025 mot 2021; elmängden ej kvantifierad', '−17.8 % in 2025 vs 2021; electricity not quantified'), '<a href="https://www.destatis.de/DE/Presse/Pressemitteilungen/2026/02/PD26_043_421.html">Destatis</a>'],
      ['DE', t('BASF Ludwigshafen: ammoniak, kaprolaktam och gödsel stängda 2023', 'BASF Ludwigshafen: ammonia, caprolactam and fertiliser closed 2023'),
        t('−0,9 Mt CO₂/år; el och gas "betydligt" lägre, ingen TWh-siffra', '−0.9 Mt CO₂/yr; power and gas "significantly" lower, no TWh figure'), '<a href="https://www.icis.com/explore/resources/news/2023/02/24/10858299/basf-to-close-several-major-assets-at-ludwigshafen-on-high-production-costs">ICIS</a>'],
      ['DE', t('Egenanvändning av solel (syns inte i nätlasten)', 'Self-consumed solar (not visible in grid load)'),
        t('6,4 TWh 2023, 16,9 TWh 2025', '6.4 TWh 2023, 16.9 TWh 2025'), '<a href="https://www.ise.fraunhofer.de/de/presse-und-medien/presseinformationen/2026/oeffentliche-stromerzeugung-2025-wind-und-solar-erstmals-als-doppelspitze.html">Fraunhofer ISE</a>'],
      ['DE', t('Sparförordningen 2022 (simhallar, offentliga byggnader, belysning)', 'Saving ordinance 2022 (swimming pools, public buildings, lighting)'),
        t('Ingen kvantifiering hittad; ingår i UBA:s 34 TWh', 'No quantification found; part of UBA\'s 34 TWh'), '–'],
      ['SE4', t('Efterfrågerespons på pris (70 % rörliga avtal)', 'Demand response to price (70 % variable contracts)'),
        t('−11 till −12 % per månad vintern 2022/23, temperaturkorrigerat; −3 % dec 2023', '−11 to −12 % per month in winter 2022/23, temperature-corrected; −3 % Dec 2023'), '<a href="https://www.energimyndigheten.se/4913de/contentassets/764399b927754f06b462ddd94f969103/sveriges-elanvandning-uppfoljning-av--elanvandning-november-och-december-2022.pdf">Energimyndigheten</a>'],
      ['SE4', t('Industrins nedgång', 'Industrial decline'),
        t('−6 till −26 % per månad mot 2021 (se diagrammet); ingen enskild nedläggning hittad', '−6 to −26 % per month vs 2021 (see chart); no single closure identified'), 'SCB ElEO'],
      ['SE4', t('Växthus (Nordic Greens, Trelleborg) stängde vinterodlingen 2022/23', 'Greenhouse (Nordic Greens, Trelleborg) paused winter growing 2022/23'),
        t('Ingen volym angiven', 'No volume stated'), '<a href="https://www.greenhousegrower.com/?p=160781">Greenhouse Grower</a>']
    ]
    $('why-table').innerHTML = tabell([t('Område', 'Area'), t('Orsak', 'Cause'), t('Storlek', 'Size'), t('Källa', 'Source')], W, true)
    $('why-foot').textContent = t(
      'UBA skriver att de 34 TWh inte går att dela upp per sektor på grund av brist på offentliga data, så simhallarnas och de offentliga byggnadernas del går inte att skilja ut.',
      'UBA notes that the 34 TWh cannot be split by sector for lack of public data, so the share of swimming pools and public buildings cannot be separated.')
  }

  function tabell (head, rows, vansterAlla = false) {
    return `<table${vansterAlla ? ' class="text"' : ''}><thead><tr>` + head.map(h => `<th>${h}</th>`).join('') +
      '</tr></thead><tbody>' + rows.map(r => '<tr>' + r.map(c => `<td>${c}</td>`).join('') + '</tr>').join('') + '</tbody></table>'
  }

  // ---------------------------------------------------------- språk
  const sw = $('lang-switch')
  LANGS.forEach(l => {
    const b = document.createElement('button')
    b.textContent = l.toUpperCase()
    b.onclick = () => {
      lang = l; document.documentElement.setAttribute('data-lang', l)
      document.documentElement.lang = l
      for (const c of sw.children) {
        c.classList.toggle('active', c.textContent === l.toUpperCase())
        c.setAttribute('aria-pressed', String(c.textContent === l.toUpperCase()))
      }
      render()
    }
    sw.appendChild(b)
  })
  for (const c of sw.children) c.classList.toggle('active', c.textContent === lang.toUpperCase())
  window.addEventListener('resize', () => { seChart && seChart.resize(); deChart && deChart.resize() })
  render()
})()
