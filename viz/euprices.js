// Elpris (day-ahead månadsmedel) per elområde för EU + Norge. Två vyer på samma
// data (window.euPrices, byggd av export-euprices.sh från Energy-Charts):
//   1. Rangordnade staplar för vald månad – sorteras fallande, Sverige framhävt,
//      snittlinje för alla zoner. Månadsreglaget sorterar om live.
//   2. Värmekarta zon × månad – rader sorterade på totalmedel (fallande),
//      svenska rader markerade. Grön = billigt, rött = dyrt.
(function () {
  'use strict'
  const E = window.euPrices
  if (!E || !E.zones || !E.months.length) return

  const SE = '#1a6b54', OTHER = '#9fb0c0', AVG = '#e07b39'
  const LANGS = ['sv', 'en']
  const MON = {
    sv: ['jan', 'feb', 'mar', 'apr', 'maj', 'jun', 'jul', 'aug', 'sep', 'okt', 'nov', 'dec'],
    en: ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
  }
  const TXT = {
    title: ['Elpris per elområde – EU & Norge', 'Electricity price by bidding zone – EU & Norway'],
    lead: ['Day-ahead-priser (månadsmedel, EUR/MWh) för Europas elområden inklusive alla norska och svenska zoner. Staplarna rangordnar vald månad från dyrast till billigast och sorterar om när du drar i reglaget – svenska zoner (SE1–SE4) är framhävda, den streckade linjen är snittet för alla zoner. Värmekartan visar hela tidsserien: rader sorterade på totalmedel, grönt billigt och rött dyrt. Sverige – särskilt norra SE1/SE2 – ligger nästan alltid i den billiga änden.',
      'Day-ahead prices (monthly mean, EUR/MWh) for Europe’s bidding zones including every Norwegian and Swedish zone. The bars rank the selected month from dearest to cheapest and re-sort as you drag the slider – Swedish zones (SE1–SE4) are highlighted and the dashed line is the all-zone average. The heatmap shows the whole time series: rows sorted by overall mean, green cheap and red dear. Sweden – especially the northern SE1/SE2 – sits almost always at the cheap end.'],
    barsH: ['Rangordning för vald månad', 'Ranking for the selected month'],
    barsSub: ['Fallande pris. Svenska zoner framhävda; streckad linje = snitt alla zoner.',
      'Descending price. Swedish zones highlighted; dashed line = all-zone average.'],
    heatH: ['Hela tidsserien (zon × månad)', 'Full time series (zone × month)'],
    heatSub: ['Rader sorterade på totalmedel. Grön = billigt, röd = dyrt. ★ = svensk zon. Grå cell = data saknas hos källan (t.ex. IT-zonerna jan–aug 2025; IT-Calabria fanns ej före 2021).',
      'Rows sorted by overall mean. Green = cheap, red = dear. ★ = Swedish zone. Grey cell = no data at source (e.g. the Italian zones Jan–Aug 2025; IT-Calabria did not exist before 2021).'],
    month: ['Månad', 'Month'],
    price: ['Pris', 'Price'], avg: ['snitt alla zoner', 'all-zone average'],
    rank: ['plats', 'rank'], showing: ['Visar', 'Showing'],
    noData: ['ingen data denna månad', 'no data this month'],
    elecH: ['Timmar under elektrifieringströskeln', 'Hours below the electrification threshold'],
    elecSub: ['Andel av året då day-ahead-priset ligger under tröskeln – alltså hur ofta elektrifierad industriånga är billigare än gaseldad. 54 EUR/MWh är breakeven för elpanna mot gasånga enligt Hannula; 0 visar negativpristimmar. Tröskeln är ett antagande, inte en mätning: nätavgift och elskatt skiljer sig mellan länder, så jämför zoner med varandra snarare än mot en absolut nivå. Zoner som täcker mindre än 80 % av det bästa dataunderlaget för året utelämnas (t.ex. IT-zonerna 2025). Pågående år märks med *.',
      'Share of the year when the day-ahead price sits below the threshold, that is, how often electrified industrial steam beats gas-fired steam. 54 EUR/MWh is Hannula’s electric-boiler breakeven against gas steam; 0 shows negative-price hours. The threshold is an assumption rather than a measurement: grid fees and electricity tax differ by country, so compare zones against each other rather than against an absolute level. Zones covering less than 80 % of the best available data for that year are omitted (e.g. the Italian zones in 2025). A year still in progress is marked with *.'],
    thrL: ['Tröskel', 'Threshold'], yearL: ['År', 'Year'],
    share: ['Andel av året', 'Share of year'],
    shareP: ['Andel av perioden', 'Share of period'],
    ofSoFar: ['av året hittills, inte ett helår', 'of the year so far, not a full year'],
    negp: ['negativt pris', 'negative price'],
    negH: ['Timmar med negativt elpris per elområde', 'Hours with a negative electricity price by bidding zone'],
    negSub: ['Antal timmar per månad då day-ahead-priset var under 0 EUR/MWh. Alla fyra diagram har samma skala, så höjderna går att jämföra mellan elområdena. Kvartspriser (från oktober 2025) räknas som kvarts timmar. Senaste månaden är ofullständig, och * markerar ett pågående år.',
      'Hours per month when the day-ahead price was below 0 EUR/MWh. All four charts share one scale, so the heights can be compared across zones. Quarter-hour prices (from October 2025) count as quarter hours. The latest month is incomplete, and * marks a year in progress.'],
    negHrs: ['timmar', 'hours'],
    negYear: ['Timmar per år', 'Hours per year'],
    partialNote: [(yr, mo) => `* ${yr} är ett pågående år: andelarna gäller januari–${mo} och är inte jämförbara med helåren. Vinterns dyra timmar och vårflodens billiga väger inte lika förrän året är slut.`,
      (yr, mo) => `* ${yr} is a year in progress: the shares cover January–${mo} and are not comparable with the full years. Winter’s dear hours and the spring melt’s cheap ones do not carry equal weight until the year is complete.`]
  }

  let lang = 'sv'
  let mi = E.months.length - 1               // vald månadsindex (senaste)
  const hasElec = !!(E.years && E.years.length && E.thresholds && E.thresholds.length)
  let thr = hasElec ? String(E.thresholds.includes(54) ? 54 : E.thresholds[0]) : null
  let yi = hasElec ? E.years.length - 1 : 0  // valt årsindex (senaste)
  // Ett partiellt år (innevarande, eller år med källgap hos alla zoner) är
  // korrekt för sin period men inte jämförbart med ett helt år - säsongerna
  // väger olika. Märks med * i knappen och en not under diagrammet.
  const isPartial = () => !!(E.partial && E.partial[yi])
  // Sista månaden som finns för året, t.ex. "2026-07" -> "jul".
  const lastMonthOf = y => {
    const ms = E.months.filter(m => m.slice(0, 4) === y)
    return ms.length ? MON[lang][+ms[ms.length - 1].slice(5) - 1] : ''
  }
  const yearLabel = i => E.years[i] + (E.partial && E.partial[i] ? '*' : '')
  const shareLabel = () => (isPartial() ? TXT.shareP : TXT.share)[li()]
  const li = () => LANGS.indexOf(lang)
  const $ = id => document.getElementById(id)
  const isNarrow = () => window.innerWidth < 620
  const fmtMonth = ym => { const [y, m] = ym.split('-'); return MON[lang][+m - 1] + ' ' + y }
  const star = z => (z.se ? '★ ' : '') + z.label

  const barsChart = echarts.init($('bars'))
  const heatChart = echarts.init($('heat'))
  if (hasElec) $('elec-section').hidden = false
  const elecChart = hasElec ? echarts.init($('elec')) : null
  // Ett diagram per svensk zon med negativa timmar per månad. Utan n-serie
  // (en äldre payload) döljs avsnittet.
  const negZones = E.zones.filter(z => z.se && z.n && z.n.some(v => v != null))
    .sort((a, b) => a.label.localeCompare(b.label))
  if (negZones.length) $('neg-section').hidden = false
  const negCharts = negZones.map(z => {
    const id = 'neg-' + z.code
    $('neg-charts').insertAdjacentHTML('beforeend',
      `<div class="neg"><h3>${z.label}</h3><div id="${id}" class="chart neg-chart" role="img"></div>` +
      `<p class="sub" id="${id}-ar"></p></div>`)
    return echarts.init($(id))
  })
  window.addEventListener('resize', () => {
    barsChart.resize(); heatChart.resize(); if (elecChart) elecChart.resize()
    negCharts.forEach(c => c.resize())
  })

  // --- Rangordnade staplar för månad mi -------------------------------------
  function barsOption() {
    const nar = isNarrow()
    const rows = E.zones
      .map(z => ({ label: z.label, land: z.land, se: z.se, val: z.v[mi] }))
      .filter(r => r.val != null)
      .sort((a, b) => a.val - b.val)          // stigande -> yAxis (default) sätter dyrast överst? nej
    // yAxis category (ej inverse): index 0 nederst. Vi vill dyrast överst ->
    // sortera stigande så dyrast hamnar sist = överst.
    const avg = rows.reduce((s, r) => s + r.val, 0) / (rows.length || 1)
    return {
      grid: { top: 12, bottom: nar ? 46 : 34, left: nar ? 58 : 70, right: 54 },
      tooltip: {
        trigger: 'axis', axisPointer: { type: 'shadow' },
        formatter: p => { const r = rows[p[0].dataIndex]
          const rank = rows.length - p[0].dataIndex
          return `<b>${r.label}</b> · ${r.land}<br/>${TXT.price[li()]}: <b>${r.val}</b> ${E.unit}` +
            `<br/>${TXT.rank[li()]}: ${rank}/${rows.length} · ${(r.val / avg * 100).toFixed(0)}% ${TXT.avg[li()]}` }
      },
      xAxis: { type: 'value', name: E.unit, nameGap: 22, axisLabel: { fontSize: 11 } },
      yAxis: {
        type: 'category', data: rows.map(star),
        axisLabel: {
          fontSize: nar ? 9 : 11, margin: 8,
          formatter: v => v, rich: {},
          color: '#333'
        }
      },
      series: [{
        type: 'bar',
        data: rows.map(r => ({ value: r.val, itemStyle: { color: r.se ? SE : OTHER } })),
        label: { show: true, position: 'right', fontSize: nar ? 9 : 11, formatter: p => Math.round(p.value) },
        markLine: {
          symbol: 'none', silent: true, lineStyle: { color: AVG, type: 'dashed', width: 2 },
          label: { formatter: `${TXT.avg[li()]} ${Math.round(avg)}`, position: 'insideEndTop', color: AVG, fontSize: 11 },
          data: [{ xAxis: Math.round(avg) }]
        }
      }]
    }
  }

  // --- Värmekarta zon × månad -----------------------------------------------
  function heatOption() {
    const nar = isNarrow()
    const zones = E.zones            // redan sorterade fallande på totalmedel
    const data = [], gaps = []
    let vmax = 0
    zones.forEach((z, yi) => z.v.forEach((val, xi) => {
      if (val != null) { data.push([xi, yi, val]); if (val > vmax) vmax = val }
      else { gaps.push([xi, yi, 0]) }   // källan saknar data -> grå "ingen data"-cell
    }))
    return {
      grid: { top: 10, bottom: 70, left: nar ? 58 : 74, right: 14 },
      tooltip: {
        position: 'top',
        formatter: p => { const z = zones[p.value[1]], m = fmtMonth(E.months[p.value[0]])
          return p.seriesIndex === 1
            ? `<b>${z.label}</b> · ${z.land}<br/>${m}: <i>${TXT.noData[li()]}</i>`
            : `<b>${z.label}</b> · ${z.land}<br/>${m}: <b>${p.value[2]}</b> ${E.unit}` }
      },
      xAxis: {
        type: 'category', data: E.months, splitArea: { show: false },
        axisLabel: { fontSize: 10, interval: 0, formatter: v => v.endsWith('-01') ? v.slice(0, 4) : '' },
        axisTick: { alignWithLabel: true }
      },
      yAxis: {
        type: 'category', inverse: true, data: zones.map(z => z.label),
        axisLabel: {
          fontSize: nar ? 9 : 11,
          formatter: v => /^SE\d/.test(v) ? `{se|★ ${v}}` : v,
          rich: { se: { color: SE, fontWeight: 'bold' } }
        }
      },
      visualMap: {
        seriesIndex: 0,   // färgskalan gäller bara pris-cellerna, ej grå-cellerna
        min: 0, max: Math.min(250, Math.round(vmax)), calculable: true,
        orient: 'horizontal', left: 'center', bottom: 12, itemWidth: 14, itemHeight: 160,
        text: [`${TXT.price[li()]} ${E.unit}`, ''],
        inRange: { color: ['#1a9850', '#a6d96a', '#ffffbf', '#fdae61', '#d73027'] }
      },
      series: [
        { type: 'heatmap', data, progressive: 3000,
          emphasis: { itemStyle: { borderColor: '#222', borderWidth: 1 } } },
        { type: 'heatmap', data: gaps, silent: true, progressive: 3000,
          itemStyle: { color: '#e6e9ee' } }   // ingen data hos källan
      ]
    }
  }

  // --- Andel av året under vald priströskel ---------------------------------
  function elecRows() {
    return E.zones
      .map(z => ({ label: z.label, land: z.land, se: z.se, hrs: z.h ? z.h[yi] : null,
                   val: z.b && z.b[thr] ? z.b[thr][yi] : null }))
      .filter(r => r.val != null)
      .sort((a, b) => a.val - b.val)          // stigande -> störst andel överst
  }

  function elecOption() {
    const nar = isNarrow()
    const rows = elecRows()
    const avg = rows.reduce((s, r) => s + r.val, 0) / (rows.length || 1)
    const thrTxt = thr === '0' ? TXT.negp[li()] : `< ${thr} ${E.unit}`
    return {
      grid: { top: 12, bottom: nar ? 46 : 34, left: nar ? 58 : 70, right: 60 },
      tooltip: {
        trigger: 'axis', axisPointer: { type: 'shadow' },
        formatter: p => { const r = rows[p[0].dataIndex]
          // Timmarna räknas mot zonens faktiskt täckta timmar, inte mot 8760 -
          // annars skulle ett pågående år få ett påhittat helårstal.
          const base = r.hrs || 8760
          return `<b>${r.label}</b> · ${r.land}<br/>${shareLabel()}: <b>${r.val.toFixed(1)} %</b>` +
            `<br/>≈ ${Math.round(r.val / 100 * base)} h ${thrTxt}` +
            (isPartial() ? `<br/><i>${TXT.ofSoFar[li()]}</i>` : '') }
      },
      xAxis: { type: 'value', name: '%', nameGap: 22, max: 100, axisLabel: { fontSize: 11 } },
      yAxis: {
        type: 'category', data: rows.map(star),
        axisLabel: { fontSize: nar ? 9 : 11, margin: 8, color: '#333' }
      },
      series: [{
        type: 'bar',
        data: rows.map(r => ({ value: +r.val.toFixed(1), itemStyle: { color: r.se ? SE : OTHER } })),
        label: { show: true, position: 'right', fontSize: nar ? 9 : 11, formatter: p => p.value + ' %' },
        markLine: {
          symbol: 'none', silent: true, lineStyle: { color: AVG, type: 'dashed', width: 2 },
          label: { formatter: `${TXT.avg[li()]} ${avg.toFixed(0)} %`, position: 'insideEndTop', color: AVG, fontSize: 11 },
          data: [{ xAxis: +avg.toFixed(1) }]
        }
      }]
    }
  }

  // --- Negativa timmar per månad, ett diagram per svensk zon --------------------
  // Gemensam y-axel: hela poängen är att kunna jämföra zonerna.
  function renderNeg() {
    if (!negZones.length) return
    $('neg-h').textContent = TXT.negH[li()]
    $('neg-sub').textContent = TXT.negSub[li()]
    const nf = v => v.toLocaleString(lang === 'en' ? 'en-GB' : 'sv-SE', { maximumFractionDigits: 0 })
    const ymax = Math.max(...negZones.flatMap(z => z.n.filter(v => v != null)))
    const axel = E.months.map(m => m.slice(5) === '01' ? m.slice(0, 4) : '')
    const sista = E.months[E.months.length - 1].slice(0, 4)
    negZones.forEach((z, i) => {
      const perAr = {}
      E.months.forEach((m, j) => {
        if (z.n[j] != null) perAr[m.slice(0, 4)] = (perAr[m.slice(0, 4)] || 0) + z.n[j]
      })
      const arText = Object.entries(perAr)
        .map(([y, h]) => `${y}${y === sista ? '*' : ''}: ${nf(h)} h`).join(' · ')
      $('neg-' + z.code + '-ar').textContent = TXT.negYear[li()] + ': ' + arText
      $('neg-' + z.code).setAttribute('aria-label',
        `${z.label}, ${TXT.negH[li()].toLowerCase()}. ${TXT.negYear[li()]}: ${arText}`)
      negCharts[i].setOption({
        animation: false,
        grid: { top: 30, bottom: 30, left: 54, right: 16 },
        tooltip: {
          trigger: 'axis', axisPointer: { type: 'shadow' },
          formatter: p => p[0].value == null
            ? `${fmtMonth(E.months[p[0].dataIndex])}: ${TXT.noData[li()]}`
            : `<b>${z.label}</b> · ${fmtMonth(E.months[p[0].dataIndex])}<br/>` +
              `${nf(p[0].value)} ${TXT.negHrs[li()]} ${TXT.negp[li()]}`
        },
        xAxis: { type: 'category', data: E.months, axisTick: { show: false },
          axisLabel: { interval: 0, formatter: (v, j) => axel[j], fontSize: 11 } },
        yAxis: { type: 'value', max: Math.ceil(ymax / 50) * 50, name: TXT.negHrs[li()],
          axisLabel: { fontSize: 11 } },
        series: [{ type: 'bar', data: z.n.map(v => v == null ? null : +v.toFixed(1)),
          barCategoryGap: '20%', itemStyle: { color: SE } }]
      }, true)
    })
  }

  // Not under diagrammet, bara när det valda året är pågående.
  function syncPartial() {
    const el = $('elec-partial')
    if (!el) return
    el.hidden = !isPartial()
    if (isPartial()) el.textContent = TXT.partialNote[li()](E.years[yi], lastMonthOf(E.years[yi]))
  }

  function renderTable() {
    const ym = E.months[mi]
    const rows = E.zones.map(z => ({ label: z.label, land: z.land, se: z.se, val: z.v[mi], mean: z.mean }))
      .filter(r => r.val != null).sort((a, b) => b.val - a.val)
    const head = '<tr><th>#</th><th>' + (lang === 'en' ? 'Zone' : 'Elområde') + '</th><th>' +
      (lang === 'en' ? 'Country' : 'Land') + '</th><th>' + fmtMonth(ym) + ' ' + E.unit +
      '</th><th>' + (lang === 'en' ? 'overall mean' : 'totalmedel') + '</th></tr>'
    const body = rows.map((r, i) => '<tr><td>' + (i + 1) + '</td><th>' + (r.se ? '★ ' : '') + r.label +
      '</th><td>' + r.land + '</td><td>' + r.val + '</td><td>' + (r.mean ?? '–') + '</td></tr>').join('')
    let html = '<table><caption>' + TXT.title[li()] + ' · ' + fmtMonth(ym) +
      '</caption><thead>' + head + '</thead><tbody>' + body + '</tbody></table>'
    if (hasElec) {
      const er = elecRows().slice().reverse()   // störst andel först
      html += '<table><caption>' + TXT.elecH[li()] + ' · ' + yearLabel(yi) + ' · < ' + thr + ' ' +
        E.unit + '</caption><thead><tr><th>#</th><th>' +
        (lang === 'en' ? 'Zone' : 'Elområde') + '</th><th>' +
        (lang === 'en' ? 'Country' : 'Land') + '</th><th>' + shareLabel() +
        ' %</th></tr></thead><tbody>' +
        er.map((r, i) => '<tr><td>' + (i + 1) + '</td><th>' + (r.se ? '★ ' : '') + r.label +
          '</th><td>' + r.land + '</td><td>' + r.val.toFixed(1) + '</td></tr>').join('') +
        '</tbody></table>'
    }
    $('chart-data').innerHTML = html
    $('chart-status').textContent = TXT.showing[li()] + ' ' + fmtMonth(ym)
  }

  function render() {
    $('ep-title').textContent = TXT.title[li()]
    $('ep-lead').textContent = TXT.lead[li()]
    $('month-legend').textContent = TXT.month[li()]
    $('bars-h').textContent = TXT.barsH[li()]
    $('bars-sub').textContent = TXT.barsSub[li()]
    $('heat-h').textContent = TXT.heatH[li()]
    $('heat-sub').textContent = TXT.heatSub[li()]
    $('month-label').textContent = fmtMonth(E.months[mi])
    barsChart.setOption(barsOption(), true); barsChart.resize()
    heatChart.setOption(heatOption(), true); heatChart.resize()
    if (hasElec) {
      $('elec-h').textContent = TXT.elecH[li()]
      $('elec-sub').textContent = TXT.elecSub[li()]
      $('thr-legend').textContent = TXT.thrL[li()] + ' (' + E.unit + ')'
      $('year-legend').textContent = TXT.yearL[li()]
      elecChart.setOption(elecOption(), true); elecChart.resize()
      syncPartial()
    }
    renderNeg()
    renderTable()
  }

  // Segmenterade knappar (tröskel + år) för elektrifieringspanelen.
  function segment(host, values, current, onPick, fmt) {
    host.innerHTML = ''
    values.forEach(v => {
      const b = document.createElement('button')
      b.type = 'button'; b.textContent = fmt ? fmt(v) : String(v)
      b.classList.toggle('active', String(v) === String(current()))
      b.setAttribute('aria-pressed', String(String(v) === String(current())))
      b.onclick = () => {
        onPick(v)
        for (const c of host.children) {
          const on = c.textContent === (fmt ? fmt(v) : String(v))
          c.classList.toggle('active', on); c.setAttribute('aria-pressed', String(on))
        }
        elecChart.setOption(elecOption(), true); syncPartial(); renderTable()
      }
      host.appendChild(b)
    })
  }

  // Reglage + stegknappar
  const slider = $('month-slider')
  slider.max = String(E.months.length - 1); slider.value = String(mi)
  const setMi = v => { mi = Math.max(0, Math.min(E.months.length - 1, v)); slider.value = String(mi)
    $('month-label').textContent = fmtMonth(E.months[mi]); barsChart.setOption(barsOption(), true); renderTable() }
  slider.oninput = () => setMi(+slider.value)
  $('prev').onclick = () => setMi(mi - 1)
  $('next').onclick = () => setMi(mi + 1)

  const sw = $('lang-switch')
  LANGS.forEach(l => {
    const b = document.createElement('button'); b.textContent = l.toUpperCase()
    b.setAttribute('aria-pressed', String(l === lang))
    b.onclick = () => {
      lang = l; document.documentElement.setAttribute('data-lang', l)
      for (const c of sw.children) { const on = c.textContent === l.toUpperCase(); c.classList.toggle('active', on); c.setAttribute('aria-pressed', String(on)) }
      render()
    }
    sw.appendChild(b)
  })
  document.documentElement.setAttribute('data-lang', lang)
  for (const c of sw.children) c.classList.toggle('active', c.textContent === lang.toUpperCase())
  if (hasElec) {
    segment($('thr-switch'), E.thresholds, () => thr, v => { thr = String(v) })
    segment($('year-switch'), E.years.map((_, i) => i), () => yi, v => { yi = v }, yearLabel)
  }
  render()
})()
