// Gränsöverskridande handel (cross-border trade) och vindkraft per elområde.
// Läser window.elmixGranser (viz/export-granser.sh). Rankningen av länder är
// statisk referensdata (Ember, Eurostat) och uppdateras för hand, som i
// lagring.js - den publiceras en gång om året och kräver ingen hämtning.
(function () {
  'use strict'

  const G = window.elmixGranser || { trade: [], wind: [] }
  const $ = id => document.getElementById(id)
  const LANGS = ['sv', 'en']
  let lang = 'sv'
  const t = (sv, en) => lang === 'en' ? en : sv
  const nf = (x, d = 1) => x.toLocaleString(lang === 'en' ? 'en-GB' : 'sv-SE',
    { minimumFractionDigits: d, maximumFractionDigits: d })

  // ---------------------------------------------------------- statisk rankning
  // Nettoposition (utgående minus inkommande), TWh. Ember yearly electricity
  // data, hämtad 2026-11-26. 2025 är preliminärt och saknar ~hälften av länderna
  // (bl.a. Laos), därför visas 2024 som huvudrankning.
  const RANK_NET = {
    2024: [['Frankrike', 'France', 90.0], ['Laos', 'Laos', 36.7], ['Sverige', 'Sweden', 33.4],
      ['Norge', 'Norway', 18.4], ['Kina', 'China', 17.0], ['Ryssland', 'Russia', 16.4],
      ['Paraguay', 'Paraguay', 16.0], ['Schweiz', 'Switzerland', 14.4]],
    2025: [['Frankrike', 'France', 93.8], ['Sverige', 'Sweden', 33.7], ['Norge', 'Norway', 22.8],
      ['Kina', 'China', 19.5], ['Ryssland', 'Russia', 16.7], ['Paraguay', 'Paraguay', 15.7],
      ['Nederländerna', 'Netherlands', 14.1], ['Spanien', 'Spain', 12.8]]
  }
  // Eurostat nrg_cb_e 2024: utgående/inkommande, TWh.
  const RANK_GROSS = [['Frankrike', 'France', 105.1, 15.1], ['Tyskland', 'Germany', 55.4, 81.7],
    ['Sverige', 'Sweden', 42.2, 8.7], ['Norge', 'Norway', 33.1, 14.7],
    ['Österrike', 'Austria', 25.7, 18.9], ['Spanien', 'Spain', 24.6, 14.4]]

  // ---------------------------------------------------------- grannar
  const COUNTRY = nb =>
    nb.startsWith('NO') ? ['Norge', 'Norway']
      : nb.startsWith('DK') ? ['Danmark', 'Denmark']
        : nb === 'FI' ? ['Finland', 'Finland']
          : nb.startsWith('DE') ? ['Tyskland', 'Germany']
            : nb === 'PL' ? ['Polen', 'Poland']
              : nb === 'LT' ? ['Litauen', 'Lithuania'] : [nb, nb]
  const isForeign = nb => !nb.startsWith('SE')
  const zname = z => z.replace('_', '')
  const nbname = nb => isForeign(nb) ? `${t(...COUNTRY(nb))} (${nb.replace('_LU', '')})` : zname(nb)

  const years = [...new Set([...G.trade, ...G.wind].map(r => r.y))].sort()
  let year = years[years.length - 1]

  const table = (head, rows, cls = []) =>
    '<table><thead><tr>' + head.map(h => `<th>${h}</th>`).join('') + '</tr></thead><tbody>' +
    rows.map((r, i) => `<tr${cls[i] ? ` class="${cls[i]}"` : ''}>` + r.map(c => `<td>${c}</td>`).join('') + '</tr>').join('') +
    '</tbody></table>'

  // ---------------------------------------------------------- spara som bild
  // Knapp under varje diagram som laddar ner det som PNG med rubrik och källa.
  // ECharts egen saveAsImage duger inte: den slår ihop alla diagram i en
  // kopplad grupp (nivåbrotten) till en enda bild och saknar rubrik.
  function sparaKnapp (id, diagram, rubrik, kalla, fil) {
    let b = $(id + '-spara')
    if (!b) {
      b = document.createElement('button')
      b.id = id + '-spara'; b.type = 'button'; b.className = 'spara'
      $(id).insertAdjacentElement('afterend', b)
    }
    b.textContent = t('Spara som bild', 'Save as image')
    b.setAttribute('aria-label', `${b.textContent}: ${rubrik}`)
    b.onclick = () => sparaBild(diagram, rubrik, kalla, fil)
  }

  function sparaBild (diagram, rubrik, kalla, fil) {
    const SKALA = 2, KANT = 20
    const b = diagram.getWidth()
    // Zoomreglaget tas bort ur bilden, och dess tomma remsa kapas.
    const h = diagram.getHeight() - (diagram.getOption().dataZoom?.length ? 44 : 0)
    const img = new Image()
    img.onload = () => {
      const c = document.createElement('canvas'), g = c.getContext('2d')
      const typsnitt = (px, vikt = '') => `${vikt} ${px}px -apple-system, system-ui, sans-serif`
      const bredd = b + 2 * KANT
      // Bryter texten på ordgränser så att den ryms även på smala skärmar.
      const bryt = (text, font) => {
        g.font = font
        return text.split(' ').reduce((rader, ord) => {
          const ny = rader[rader.length - 1] + ' ' + ord
          if (g.measureText(ny).width <= b) rader[rader.length - 1] = ny.trim()
          else rader.push(ord)
          return rader
        }, [''])
      }
      const fr = typsnitt(20, '600'), fk = typsnitt(12)
      const rr = bryt(rubrik, fr), kr = bryt(kalla, fk)
      const topp = KANT + rr.length * 26 + 8
      c.width = bredd * SKALA
      c.height = (topp + h + 10 + kr.length * 17 + KANT) * SKALA
      g.scale(SKALA, SKALA)
      g.fillStyle = '#fff'; g.fillRect(0, 0, bredd, c.height / SKALA)
      g.textBaseline = 'top'
      g.fillStyle = '#222'; g.font = fr
      rr.forEach((r, i) => g.fillText(r, KANT, KANT + i * 26))
      g.drawImage(img, 0, 0, b * SKALA, h * SKALA, KANT, topp, b, h)
      g.fillStyle = '#777'; g.font = fk
      kr.forEach((r, i) => g.fillText(r, KANT, topp + h + 10 + i * 17))
      c.toBlob(blob => {
        const a = document.createElement('a')
        a.href = URL.createObjectURL(blob); a.download = `elmix-${fil}.png`
        a.click()
        setTimeout(() => URL.revokeObjectURL(a.href), 1000)
      }, 'image/png')
    }
    img.src = diagram.getDataURL({ type: 'png', pixelRatio: SKALA, backgroundColor: '#fff', excludeComponents: ['dataZoom'] })
  }
  const KALLA = 'Data: ENTSO-E · oluies.github.io/elmix'

  // ---------------------------------------------------------- rendering
  let chart = null
  // arsbyte: årsväljaren påverkar inte dygnsdiagrammet, så det ritas inte om.
  function render (arsbyte = false) {
    $('title').textContent = t('Gränsöverskridande handel & vindkraft', 'Cross-border trade & wind power')
    $('lead').textContent = t(
      'Inom EU:s inre elmarknad heter det inte export och import utan gränsöverskridande handel (cross-border trade) mellan elområden. Nettoposition = utgående minus inkommande flöden under året; positivt värde betyder nettoutflöde.',
      'In the EU internal electricity market, flows between bidding zones are cross-border trade rather than exports and imports. Net position = outgoing minus incoming flows over the year; a positive value is a net outflow.')

    // Rankning
    $('rank-title').textContent = t('Sverige i världen', 'Sweden in the world')
    $('rank-lead').textContent = t(
      'Sverige har Europas näst största nettoutflöde efter Frankrike och ligger trea i världen 2024. Nettoutflödet motsvarar ungefär en fjärdedel av den svenska elanvändningen.',
      'Sweden has the second-largest net outflow in Europe after France and ranked third in the world in 2024. The net outflow equals roughly a quarter of Swedish electricity use.')
    const r25 = name => RANK_NET[2025].find(x => x[0] === name)
    const rn = RANK_NET[2024].map((r, i) => [`${i + 1}. ${t(r[0], r[1])}`, nf(r[2]), r25(r[0]) ? nf(r25(r[0])[2]) : '–'])
    $('rank-net').innerHTML = table([t('Nettoposition, TWh', 'Net position, TWh'), '2024', t('2025 (prel.)', '2025 (prelim.)')],
      rn, RANK_NET[2024].map(r => r[0] === 'Sverige' ? 'se' : ''))
    $('rank-gross').innerHTML = table([t('Europa 2024, TWh', 'Europe 2024, TWh'), t('Utgående', 'Outgoing'), t('Inkommande', 'Incoming'), t('Totalt', 'Total')],
      RANK_GROSS.map((r, i) => [`${i + 1}. ${t(r[0], r[1])}`, nf(r[2]), nf(r[3]), nf(r[2] + r[3])]),
      RANK_GROSS.map(r => r[0] === 'Sverige' ? 'se' : ''))
    $('rank-foot').innerHTML = t(
      'Källor: <a href="https://ember-energy.org/data/yearly-electricity-data/">Ember</a> (nettoposition, 2025 preliminärt och utan bl.a. Laos), <a href="https://ec.europa.eu/eurostat/statistics-explained/index.php/Electricity_and_heat_statistics">Eurostat nrg_cb_e</a> (utgående/inkommande). Electricity Maps redovisar mycket högre siffror eftersom de även räknar flöden mellan svenska elområden.',
      'Sources: <a href="https://ember-energy.org/data/yearly-electricity-data/">Ember</a> (net position; 2025 preliminary and missing e.g. Laos), <a href="https://ec.europa.eu/eurostat/statistics-explained/index.php/Electricity_and_heat_statistics">Eurostat nrg_cb_e</a> (outgoing/incoming). Electricity Maps reports much higher figures because it also counts flows between Swedish bidding zones.')

    // Årsväljare
    $('year-legend').textContent = t('År', 'Year')
    const yp = $('year-picker')
    yp.querySelectorAll('button').forEach(b => b.remove())
    years.forEach(y => {
      const b = document.createElement('button')
      b.textContent = y; b.classList.toggle('active', y === year)
      b.setAttribute('aria-pressed', String(y === year))
      b.onclick = () => { year = y; render(true) }
      yp.appendChild(b)
    })
    const wy = G.wind.filter(r => r.y === year)
    const sista = wy.length ? wy.map(r => r.sista).sort().pop() : null
    const partial = sista && !sista.endsWith('12-31') ? t(` (t.o.m. ${sista})`, ` (through ${sista})`) : ''

    // Sverige per grannland
    const tr = G.trade.filter(r => r.y === year)
    const byC = {}
    tr.filter(r => isForeign(r.nb)).forEach(r => {
      const k = t(...COUNTRY(r.nb))
      byC[k] = byC[k] || { in: 0, ut: 0 }
      byC[k].in += r.in_twh; byC[k].ut += r.ut_twh
    })
    const cs = Object.entries(byC).sort((a, b) => (b[1].ut - b[1].in) - (a[1].ut - a[1].in))
    const sIn = cs.reduce((s, [, v]) => s + v.in, 0), sUt = cs.reduce((s, [, v]) => s + v.ut, 0)
    const harFloden = cs.length > 0
    for (const id of ['se-lead', 'se-chart', 'se-table', 'se-foot', 'zone-title', 'zone-lead', 'zone-tables']) $(id).hidden = !harFloden
    $('se-title').textContent = t(`Sveriges gränsöverskridande handel ${year}${partial}`, `Sweden's cross-border trade ${year}${partial}`)
    $('se-lead').textContent = t(
      `Fysiska flöden över landets gränser, summerat över SE1–SE4. Utgående ${nf(sUt)} TWh, inkommande ${nf(sIn)} TWh, nettoutflöde ${nf(sUt - sIn)} TWh.`,
      `Physical flows across the national border, summed over SE1–SE4. Outgoing ${nf(sUt)} TWh, incoming ${nf(sIn)} TWh, net outflow ${nf(sUt - sIn)} TWh.`)
    $('se-table').innerHTML = table(
      [t('Grannland', 'Neighbour'), t('Inkommande, TWh', 'Incoming, TWh'), t('Utgående, TWh', 'Outgoing, TWh'), t('Nettoutflöde, TWh', 'Net outflow, TWh')],
      [...cs.map(([k, v]) => [k, nf(v.in), nf(v.ut), nf(v.ut - v.in)]), [t('Summa', 'Total'), nf(sIn), nf(sUt), nf(sUt - sIn)]],
      [...cs.map(() => ''), 'sum'])
    $('se-foot').textContent = t(
      `Transit: el som kommer in från ett land och går vidare till ett annat räknas både som inkommande och utgående och tar ut sig själv i nettot. Högst ${nf(sIn)} TWh (allt inkommande) kan vara transit; nettoutflödet är svenskt överskott.`,
      `Transit: power entering from one country and leaving to another counts as both incoming and outgoing and cancels in the net. At most ${nf(sIn)} TWh (all incoming) can be transit; the net outflow is Swedish surplus.`)
    if (!harFloden) $('se-title').textContent += t(' – inga flöden i datan', ' – no flows in the data')
    if ($('se-chart-spara')) $('se-chart-spara').hidden = !harFloden
    if (window.echarts && harFloden) {
      chart = chart || echarts.init($('se-chart'))
      const names = cs.map(([k]) => k).reverse()
      chart.setOption({
        animation: false,
        grid: { left: 90, right: 30, top: 36, bottom: 30 },
        legend: { top: 6, data: [t('Utgående', 'Outgoing'), t('Inkommande', 'Incoming')] },
        tooltip: { trigger: 'axis', axisPointer: { type: 'shadow' }, valueFormatter: v => nf(Math.abs(v)) + ' TWh' },
        xAxis: { type: 'value', name: 'TWh', axisLabel: { formatter: v => Math.abs(v) } },
        yAxis: { type: 'category', data: names },
        series: [
          { name: t('Utgående', 'Outgoing'), type: 'bar', stack: 'x', color: '#eb6834', barWidth: 16,
            itemStyle: { borderRadius: [0, 4, 4, 0] }, data: cs.map(([, v]) => +v.ut.toFixed(2)).reverse() },
          { name: t('Inkommande', 'Incoming'), type: 'bar', stack: 'x', color: '#2a78d6', barWidth: 16,
            itemStyle: { borderRadius: [4, 0, 0, 4] }, data: cs.map(([, v]) => -(+v.in.toFixed(2))).reverse() }
        ]
      }, true)
      sparaKnapp('se-chart', chart, $('se-title').textContent, KALLA, `handel-${year}`)
      $('se-chart').setAttribute('aria-label', t('Utgående och inkommande flöden per grannland', 'Outgoing and incoming flows by neighbour'))
    }

    // Per elområde
    $('zone-title').textContent = t('Per elområde', 'By bidding zone')
    $('zone-lead').textContent = t(
      'Alla gränser för varje elområde, även de inom Sverige. Det mesta av flödet går norrifrån och söderut genom landet.',
      'Every border of each bidding zone, including those inside Sweden. Most of the flow runs from north to south through the country.')
    $('zone-tables').innerHTML = ['SE_1', 'SE_2', 'SE_3', 'SE_4'].map(z => {
      const rs = tr.filter(r => r.z === z).sort((a, b) => (b.ut_twh - b.in_twh) - (a.ut_twh - a.in_twh))
      if (!rs.length) return ''
      const si = rs.reduce((s, r) => s + r.in_twh, 0), su = rs.reduce((s, r) => s + r.ut_twh, 0)
      return `<div class="zone"><h3>${zname(z)}</h3><div class="tablewrap">` + table(
        [t('Gräns mot', 'Border with'), t('In', 'In'), t('Ut', 'Out'), t('Netto ut', 'Net out')],
        [...rs.map(r => [nbname(r.nb), nf(r.in_twh), nf(r.ut_twh), nf(r.ut_twh - r.in_twh)]), [t('Summa', 'Total'), nf(si), nf(su), nf(su - si)]],
        [...rs.map(() => ''), 'sum']) + '</div></div>'
    }).join('')

    // Vind
    const W = z => wy.find(r => r.z === z)
    const zs = ['SE_1', 'SE_2', 'SE_3', 'SE_4'].filter(W)
    $('wind-title').textContent = t(`Vindkraften per elområde ${year}${partial}`, `Wind power by bidding zone ${year}${partial}`)
    $('wind-lead').textContent = t(
      'Timvis vindproduktion mot installerad effekt. En period är sammanhängande timmar under 5 % av installerad effekt.',
      'Hourly wind output against installed capacity. A period is consecutive hours below 5 % of installed capacity.')
    const pct = (h, r) => `${nf(h, 0)} h (${nf(h / r.timmar * 100, 0)} %)`
    const rows = [
      [t('Installerad effekt', 'Installed capacity'), r => `${nf(r.cap_mw, 0)} MW` +
        (r.cap_src === 'p999' ? '*' : r.cap_src === 'p999>A68' ? `** (A68: ${nf(r.a68_mw, 0)})` : '')],
      [t('Medelutfall', 'Mean output'), r => `${nf(r.mean_mw, 0)} MW (${nf(r.mean_mw / r.cap_mw * 100, 0)} %)`],
      [t('Lägsta timme', 'Lowest hour'), r => `${nf(r.min_mw, 0)} MW (${r.min_ts.slice(0, 10)})`],
      [t('Timmar helt utan produktion', 'Hours with zero output'), r => nf(r.h0, 0)],
      [t('Under 1 %', 'Below 1 %'), r => pct(r.h1, r)],
      [t('Under 2 %', 'Below 2 %'), r => pct(r.h2, r)],
      [t('Under 5 %', 'Below 5 %'), r => pct(r.h5, r)],
      [t('Perioder under 5 %', 'Periods below 5 %'), r => nf(r.ep5, 0)],
      [t('Perioder på minst ett dygn', 'Periods of 24 h or more'), r => nf(r.ep24, 0)],
      [t('Längsta perioden', 'Longest period'), r => r.longest_h ? `${nf(r.longest_h, 0)} h (${t('från', 'from')} ${r.longest_start.slice(0, 10)})` : '–']
    ]
    $('wind-table').innerHTML = table(['', ...zs.map(zname)], rows.map(([lbl, f]) => [lbl, ...zs.map(z => f(W(z)))]))
    $('wind-foot').textContent = t(
      'Installerad effekt från ENTSO-E (A68, land- och havsbaserad vind), eller årets 99,9-percentil av timproduktionen avrundad uppåt till 100 MW om den är högre.' +
        (wy.some(r => r.cap_src === 'p999') ? ' * A68 saknas för året; effekten är uppskattad ur produktionen, vilket underskattar den något och överskattar utfallet i procent.' : '') +
        (wy.some(r => r.cap_src === 'p999>A68') ? ' ** A68 är lägre än vad zonen faktiskt producerat och ligger sannolikt efter utbyggnaden; uppskattningen används i stället.' : '') + ' Tider i svensk tid.',
      'Installed capacity from ENTSO-E (A68, onshore and offshore wind), or the 99.9th percentile of hourly output rounded up to 100 MW if that is higher.' +
        (wy.some(r => r.cap_src === 'p999') ? ' * A68 is missing for the year; capacity is estimated from output, which slightly understates it and so overstates output in percent.' : '') +
        (wy.some(r => r.cap_src === 'p999>A68') ? ' ** A68 is lower than what the zone actually produced and probably lags the build-out; the estimate is used instead.' : '') + ' Times are Swedish local time.')
    if (!arsbyte) { renderCf(); renderTm(); renderCp() }
  }

  // ---------------------------------------------------------- handel per månad
  // Staplar per månad och granne: utgående uppåt, inkommande nedåt, plus
  // nettolinje. Färgen följer grannen (fast per land), inte ordningen;
  // grannar inom Sverige får gråskala så att utlandsflödena sticker ut.
  const NB_FARG = { Norge: '#2a78d6', Danmark: '#eb6834', Finland: '#1baf7a', Tyskland: '#eda100',
    Polen: '#e87ba4', Litauen: '#008300', SE1: '#5f5e58', SE2: '#86857e', SE3: '#a9a8a1', SE4: '#c9c8c1' }
  let tmZon = 'SE_4', tmChart = null
  const nbNyckel = nb => isForeign(nb) ? COUNTRY(nb)[0] : zname(nb)
  const nbNamn = k => { const e = Object.entries({ Norge: 'Norway', Danmark: 'Denmark', Finland: 'Finland', Tyskland: 'Germany', Polen: 'Poland', Litauen: 'Lithuania' }); const h = e.find(x => x[0] === k); return h ? t(h[0], h[1]) : k }

  function renderTm () {
    const TM = G.tradeM || []
    const visa = TM.length > 0
    for (const id of ['tm-title', 'tm-lead', 'tm-zone', 'tm-chart', 'tm-foot']) $(id).hidden = !visa
    if (!visa) return
    $('tm-title').textContent = t('Utgående och inkommande per månad', 'Outgoing and incoming by month')
    $('tm-lead').textContent = t(
      'Fysiska flöden per månad och granne i GWh: utgående uppåt, inkommande nedåt. Linjen är nettoutflödet. "Sverige" visar bara flöden över landets gränser, per grannland.',
      'Physical flows by month and neighbour in GWh: outgoing up, incoming down. The line is the net outflow. "Sweden" shows only flows across the national border, by neighbouring country.')
    $('tm-zone-legend').textContent = t('Elområde', 'Bidding zone')
    knappar('tm-zone', [['SE_1', 'SE1'], ['SE_2', 'SE2'], ['SE_3', 'SE3'], ['SE_4', 'SE4'], ['SE', t('Sverige', 'Sweden')]], tmZon,
      () => true, z => { tmZon = z; renderTm() })

    // Summera per granne (land för utlandsgränser) och månad.
    const rs = tmZon === 'SE' ? TM.filter(r => isForeign(r.nb)) : TM.filter(r => r.z === tmZon)
    const man = [...new Set(rs.map(r => r.m))].sort()
    const per = {}
    rs.forEach(r => {
      const k = nbNyckel(r.nb)
      per[k] = per[k] || {}
      const c = per[k][r.m] = per[k][r.m] || { in: 0, ut: 0 }
      c.in += r.in_gwh; c.ut += r.ut_gwh
    })
    const ordning = Object.keys(NB_FARG).filter(k => per[k])
    const netto = man.map(m => ordning.reduce((s, k) => s + ((per[k][m] || {}).ut || 0) - ((per[k][m] || {}).in || 0), 0))

    if (window.echarts && man.length) {
      tmChart = tmChart || echarts.init($('tm-chart'))
      const etikett = m => `${MAN_KORT[lang][+m.slice(5) - 1]} ${m.slice(2, 4)}`
      const series = []
      ordning.forEach(k => {
        const c = NB_FARG[k]
        series.push({ name: nbNamn(k), type: 'bar', stack: 'tm', color: c, barMaxWidth: 22,
          data: man.map(m => +((per[k][m] || {}).ut || 0).toFixed(0)) })
        series.push({ name: nbNamn(k), type: 'bar', stack: 'tm', color: c, barMaxWidth: 22,
          data: man.map(m => -(+((per[k][m] || {}).in || 0).toFixed(0))) })
      })
      series.push({ name: t('Netto ut', 'Net out'), type: 'line', color: '#1f1f1d', symbolSize: 5,
        lineStyle: { width: 2 }, z: 10, data: netto.map(v => +v.toFixed(0)) })
      tmChart.setOption({
        animation: false,
        grid: { left: 64, right: 24, top: 44, bottom: 40 },
        legend: { top: 6, data: [...ordning.map(nbNamn), t('Netto ut', 'Net out')] },
        tooltip: {
          trigger: 'axis', axisPointer: { type: 'shadow' },
          formatter: ps => {
            const m = man[ps[0].dataIndex]
            const rad = ordning.map(k => {
              const c = per[k][m] || { in: 0, ut: 0 }
              return `<span style="color:${NB_FARG[k]}">●</span> ${nbNamn(k)}: ${t('ut', 'out')} ${nf(c.ut, 0)}, ${t('in', 'in')} ${nf(c.in, 0)}`
            })
            return `${etikett(m)}<br>${rad.join('<br>')}<br><b>${t('Netto ut', 'Net out')}: ${nf(netto[ps[0].dataIndex], 0)} GWh</b>`
          }
        },
        xAxis: { type: 'category', data: man.map(etikett) },
        yAxis: { type: 'value', name: 'GWh', axisLabel: { formatter: v => nf(Math.abs(v), 0) } },
        series
      }, true)
      sparaKnapp('tm-chart', tmChart, `${$('tm-title').textContent}, ${tmZon === 'SE' ? t('Sverige', 'Sweden') : zname(tmZon)}`, KALLA, `handel-manad-${zname(tmZon).toLowerCase()}`)
      $('tm-chart').setAttribute('aria-label', t(`Utgående och inkommande flöden per månad, ${tmZon === 'SE' ? 'Sverige' : zname(tmZon)}`,
        `Outgoing and incoming flows by month, ${tmZon === 'SE' ? 'Sweden' : zname(tmZon)}`))
    }
    const sista = man[man.length - 1]
    $('tm-foot').textContent = t(
      `Fysiska flöden (ENTSO-E A11), timmedel summerade till GWh per månad. Staplar uppåt = utgående, nedåt = inkommande. Grå = grannar inom Sverige. Senaste månaden (${sista}) kan vara ofullständig.`,
      `Physical flows (ENTSO-E A11), hourly means summed to GWh per month. Bars up = outgoing, down = incoming. Grey = neighbours inside Sweden. The latest month (${sista}) may be incomplete.`)
  }
  const MAN_KORT = { sv: ['jan', 'feb', 'mar', 'apr', 'maj', 'jun', 'jul', 'aug', 'sep', 'okt', 'nov', 'dec'],
    en: ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'] }

  // ---------------------------------------------------------- dygn & månad
  // Utfall i % av installerad effekt per dygn (tunn linje) och månad (tjock),
  // hela perioden i datan. Effekten är ett årsvärde, så utbyggnad under året
  // syns inte i nämnaren.
  const SLAG = { v: ['Vind', 'Wind', '#eb6834'], k: ['Kärnkraft', 'Nuclear', '#1baf7a'] }
  let cfZone = 'SE_4', cfSlag = 'v', cfChart = null
  const harSerie = (z, k) => (G.daily || []).some(r => r.z === z && r.k === k)

  function knappar (id, val, aktiv, ok, klick) {
    const fs = $(id)
    fs.querySelectorAll('button').forEach(b => b.remove())
    val.forEach(([v, lbl]) => {
      const b = document.createElement('button')
      b.textContent = lbl
      b.disabled = !ok(v)
      b.classList.toggle('active', v === aktiv)
      b.setAttribute('aria-pressed', String(v === aktiv))
      b.onclick = () => klick(v)
      fs.appendChild(b)
    })
  }

  function renderCf () {
    if (!harSerie(cfZone, cfSlag)) cfSlag = 'v'
    $('cf-title').textContent = t('Utfall mot installerad effekt per dygn och månad', 'Output against installed capacity by day and month')
    $('cf-lead').textContent = t(
      'Medeleffekt i procent av installerad effekt. Tunn linje = dygnsmedel, tjock = månadsmedel. Dra i reglaget under diagrammet för att zooma.',
      'Mean output as a percentage of installed capacity. Thin line = daily mean, thick = monthly mean. Drag the slider below the chart to zoom.')
    $('cf-zone-legend').textContent = t('Elområde', 'Bidding zone')
    $('cf-slag-legend').textContent = t('Kraftslag', 'Source')
    knappar('cf-zone', ['SE_1', 'SE_2', 'SE_3', 'SE_4'].map(z => [z, zname(z)]), cfZone,
      z => harSerie(z, 'v') || harSerie(z, 'k'), z => { cfZone = z; renderCf() })
    // Ett kraftslag som saknas i vald zon är ändå valbart: klicket byter till
    // första zonen som har det (kärnkraft finns bara i SE3). Gråad knapp
    // gjorde kärnkraften lätt att missa eftersom diagrammet öppnar på SE4.
    const ZONER = ['SE_1', 'SE_2', 'SE_3', 'SE_4']
    knappar('cf-slag', Object.entries(SLAG).map(([k, v]) => [k, t(v[0], v[1])]), cfSlag,
      k => ZONER.some(z => harSerie(z, k)), k => {
        cfSlag = k
        if (!harSerie(cfZone, k)) cfZone = ZONER.find(z => harSerie(z, k))
        renderCf()
      })

    const rs = (G.daily || []).filter(r => r.z === cfZone && r.k === cfSlag).sort((a, b) => a.y - b.y)
    const dag = [], man = {}
    rs.forEach(r => r.doff.forEach((o, i) => {
      const d = new Date(Date.UTC(r.y, 0, 1 + o))
      dag.push([d.getTime(), r.cf[i]])
      const m = Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 15)
      ;(man[m] = man[m] || []).push(r.cf[i])
    }))
    // Månader med under 7 dygn data (pågående månad) ritas inte - ett par
    // dygns medel ser annars ut som ett språng i månadskurvan.
    const manad = Object.entries(man).filter(([, xs]) => xs.length >= 7)
      .map(([m, xs]) => [+m, +(xs.reduce((a, b) => a + b, 0) / xs.length).toFixed(1)])
      .sort((a, b) => a[0] - b[0])
    const farg = SLAG[cfSlag][2]
    const ymax = Math.max(100, ...dag.map(p => p[1]))

    if (window.echarts && dag.length) {
      cfChart = cfChart || echarts.init($('cf-chart'))
      // Dygnen är UTC-midnatt för svenskt kalenderdygn: visa dem i UTC, annars
      // flyttas varje datum ett dygn bakåt för besökare väster om UTC.
      const fmtDag = ms => new Date(ms).toLocaleDateString(lang === 'en' ? 'en-GB' : 'sv-SE', { timeZone: 'UTC' })
      // Behåll zoomen när diagrammet ritas om (byte av zon, kraftslag, språk).
      const dz = cfChart.getOption()?.dataZoom?.[0]
      const zoom = dz ? { start: dz.start, end: dz.end } : {}
      cfChart.setOption({
        useUTC: true,
        animation: false,
        grid: { left: 52, right: 24, top: 40, bottom: 76 },
        legend: { top: 6, data: [t('Dygnsmedel', 'Daily mean'), t('Månadsmedel', 'Monthly mean')] },
        tooltip: {
          trigger: 'axis',
          formatter: ps => fmtDag(ps[0].value[0]) + '<br>' +
            ps.map(p => `${p.marker}${p.seriesName}: ${nf(p.value[1])} %`).join('<br>')
        },
        xAxis: { type: 'time' },
        yAxis: { type: 'value', min: 0, max: Math.ceil(ymax / 10) * 10, axisLabel: { formatter: '{value} %' } },
        dataZoom: [{ type: 'slider', bottom: 18, height: 22, ...zoom }, { type: 'inside', ...zoom }],
        series: [
          { name: t('Dygnsmedel', 'Daily mean'), type: 'line', data: dag, showSymbol: false,
            lineStyle: { width: 1, color: farg, opacity: 0.45 }, itemStyle: { color: farg },
            markLine: cfSlag === 'v' ? {
              silent: true, symbol: 'none', lineStyle: { type: 'dashed', color: '#1f1f1d', width: 1 },
              label: { formatter: '5 %', position: 'insideEndTop' }, data: [{ yAxis: 5 }]
            } : undefined },
          { name: t('Månadsmedel', 'Monthly mean'), type: 'line', data: manad, symbolSize: 6,
            lineStyle: { width: 2.5, color: farg }, itemStyle: { color: farg } }
        ]
      }, true)
      sparaKnapp('cf-chart', cfChart, `${t(SLAG[cfSlag][0], SLAG[cfSlag][1])}, ${zname(cfZone)}: ${t('utfall mot installerad effekt', 'output against installed capacity')}`,
        KALLA, `utfall-${cfSlag === 'v' ? 'vind' : 'karnkraft'}-${zname(cfZone).toLowerCase()}`)
      $('cf-chart').setAttribute('aria-label', t(`${SLAG[cfSlag][0]} i ${zname(cfZone)}: utfall i procent av installerad effekt`,
        `${SLAG[cfSlag][1]} in ${zname(cfZone)}: output as a percentage of installed capacity`))
    }

    const caps = (G.cap || []).filter(r => r.z === cfZone && r.k === cfSlag).sort((a, b) => a.y - b.y)
    const kalla = r => r.cap_src === 'A68' ? 'A68' : r.cap_src === 'p999>A68'
      ? t(`uppskattad, A68 ${nf(r.a68_mw, 0)} MW för lågt`, `estimated, A68 ${nf(r.a68_mw, 0)} MW too low`)
      : t('uppskattad', 'estimated')
    $('cf-foot').textContent = t('Installerad effekt: ', 'Installed capacity: ') +
      caps.map(r => `${r.y} ${nf(r.cap_mw, 0)} MW (${kalla(r)})`).join(', ') + '. ' + t(
      'Effekten är ett årsvärde (ENTSO-E A68, eller årets 99,9-percentil av timproduktionen om den är högre), så utbyggnad under året syns inte i nämnaren.',
      'Capacity is an annual value (ENTSO-E A68, or the 99.9th percentile of hourly output if higher), so build-out during the year is not reflected in the denominator.')
  }

  // ---------------------------------------------------------- nivåbrott
  // Ett diagram i full bredd per elområde plus Tyskland, under varandra med
  // gemensam tidsaxel (zoom och tooltip är kopplade): dygnsmedel (tunn), segmentens medelnivå (trappa)
  // och ett streck där nivån bryts. Beräknas i viz/granser-brott.sql.
  let cpTyp = 'm'
  const cpCharts = {}
  const DAG_MS = 864e5, CP_START = Date.UTC(2024, 0, 1)

  function renderCp () {
    const B = G.brott || []
    $('cp').hidden = !B.length
    if (!B.length) return
    $('cp-title').textContent = t('Nivåbrott i vindproduktionen: elområdena och Tyskland', 'Changepoints in wind output: Swedish zones and Germany')
    $('cp-lead').textContent = t(
      'Dagar då vindkraftens medelnivå skiftar och sedan ligger kvar i minst fem dagar. "Uppmätt" fångar även skiften mellan vinter och sommar. "Säsongsjusterad" drar bort det normala årsmönstret, så att det som återstår är mer varaktiga förändringar. Dra i reglaget under ett diagram för att zooma alla.',
      'Days when the mean level of wind output shifts and then holds for at least five days. "Measured" also picks up shifts between winter and summer. "Seasonally adjusted" removes the usual yearly pattern, leaving longer-lasting changes. Drag the slider below any chart to zoom all of them.')
    $('cp-typ-legend').textContent = t('Serie', 'Series')
    knappar('cp-typ', [['m', t('Uppmätt', 'Measured')], ['j', t('Säsongsjusterad', 'Seasonally adjusted')]], cpTyp,
      () => true, v => { cpTyp = v; renderCp() })
    $('cp-foot').innerHTML = t(
      'Dygnsmedel i MW, land- och havsbaserad vind. Elområdena: ENTSO-E. Tyskland: <a href="https://www.energy-charts.info/">Energy-Charts</a> (SMARD, CC BY 4.0). Skalan skiljer sig mellan diagrammen. Brotten är beräknade i DuckDB med <a href="https://duckdb.org/community_extensions/extensions/cpt">cpt</a> (PELT, skift i medelvärdet), med ett straff som tar hänsyn till att blåsiga dygn kommer i följd. Datumen är ungefärliga, svagare brott kan försvinna med ett något strängare straff, och metoden säger inte varför nivån ändrades: utbyggnad, väder, nedreglering och ändrad rapportering ser likadana ut. Med bara några års data är säsongsmönstret osäkert. Säsongsjusterade dygn kan bli negativa.',
      'Daily means in MW, onshore and offshore wind. Swedish zones: ENTSO-E. Germany: <a href="https://www.energy-charts.info/">Energy-Charts</a> (SMARD, CC BY 4.0). The scale differs between charts. Changepoints are computed in DuckDB with <a href="https://duckdb.org/community_extensions/extensions/cpt">cpt</a> (PELT, shift in mean), using a penalty that accounts for windy days coming in runs. Dates are approximate, weaker changepoints can disappear under a slightly stricter penalty, and the method does not say why the level changed: build-out, weather, curtailment and reporting changes all look alike. With only a few years of data the seasonal pattern is uncertain. Seasonally adjusted days can be negative.')

    B.forEach(r => {
      const id = `cp-${r.z}`
      const namn = r.z === 'DE' ? t('Tyskland', 'Germany') : zname(r.z)
      if (!$(id)) {
        $('cp-charts').insertAdjacentHTML('beforeend',
          `<div class="zone"><h3 id="${id}-namn"></h3><div id="${id}" class="chart" role="img" style="height: 460px"></div><p class="foot" id="${id}-text"></p></div>`)
      }
      const seg = r['seg_' + cpTyp]
      const skift = seg.slice(1).map((s, i) => ({ dag: s.fr, fran: seg[i].mw, till: s.mw }))
      const text = skift.length
        ? skift.map(s => `${s.dag}: ${nf(s.fran, 0)} → ${nf(s.till, 0)} MW`).join(' · ')
        : t(`Inget brott, medelnivå ${nf(seg[0].mw, 0)} MW.`, `No changepoint, mean level ${nf(seg[0].mw, 0)} MW.`)
      $(id + '-namn').textContent = namn
      $(id + '-text').textContent = text
      $(id).setAttribute('aria-label', `${namn}. ${text}`)
      if (!window.echarts) return

      const ms = d => Date.parse(d + 'T00:00:00Z')
      const niva = d => seg.find(s => d <= ms(s.till))?.mw
      const fmtDag = d => new Date(d).toLocaleDateString(lang === 'en' ? 'en-GB' : 'sv-SE', { timeZone: 'UTC' })
      const dagar = r.doff.map(o => CP_START + o * DAG_MS)
      const dygn = t('Dygnsmedel', 'Daily mean'), nivaNamn = t('Nivå', 'Level')
      const ch = cpCharts[r.z] = cpCharts[r.z] || echarts.init($(id))
      ch.group = 'cp'
      // Behåll zoomen vid byte av serie eller språk. Bara reglage, ingen
      // zoom med hjulet: det skulle fånga sidans rullning.
      const dz = ch.getOption()?.dataZoom?.[0]
      ch.setOption({
        useUTC: true,
        animation: false,
        grid: { left: 64, right: 24, top: 56, bottom: 76 },
        dataZoom: [{ type: 'slider', bottom: 18, height: 22, ...(dz ? { start: dz.start, end: dz.end } : {}) }],
        legend: { top: 4, data: [dygn, nivaNamn] },
        tooltip: {
          trigger: 'axis',
          formatter: ps => fmtDag(ps[0].value[0]) + '<br>' +
            ps.map(p => `${p.marker}${p.seriesName}: ${nf(p.value[1], 0)} MW`).join('<br>')
        },
        xAxis: { type: 'time' },
        yAxis: { type: 'value', name: 'MW', axisLabel: { formatter: v => nf(v, 0) } },
        series: [
          { name: dygn, type: 'line', data: dagar.map((d, i) => [d, r[cpTyp][i]]), showSymbol: false,
            lineStyle: { width: 1, color: SLAG.v[2], opacity: 0.45 }, itemStyle: { color: SLAG.v[2] } },
          { name: nivaNamn, type: 'line', step: 'end', data: dagar.map(d => [d, niva(d)]), showSymbol: false,
            lineStyle: { width: 2.5, color: '#1f1f1d' }, itemStyle: { color: '#1f1f1d' },
            markLine: { silent: true, symbol: 'none', lineStyle: { type: 'dashed', color: '#2a78d6', width: 1.5 },
              label: { formatter: p => p.name, color: '#2a78d6', fontSize: 11 },
              data: skift.map(s => ({ name: s.dag, xAxis: ms(s.dag) })) } }
        ]
      }, true)
      const serie = cpTyp === 'j' ? t('säsongsjusterad', 'seasonally adjusted') : t('uppmätt', 'measured')
      sparaKnapp(id, ch, `${t('Vindkraft', 'Wind power')}, ${namn} (${serie})`,
        `${text.replace(/\.$/, '')} · ${t('Nivåbrott', 'Changepoints')}: DuckDB cpt (PELT) · ` + (r.z === 'DE'
          ? 'Data: Energy-Charts (SMARD, CC BY 4.0) · oluies.github.io/elmix' : KALLA),
        `nivabrott-${zname(r.z).toLowerCase()}-${cpTyp === 'j' ? 'sasongsjusterad' : 'uppmatt'}`)
    })
    if (window.echarts) echarts.connect('cp')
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
  window.addEventListener('resize', () => { chart && chart.resize(); cfChart && cfChart.resize(); tmChart && tmChart.resize(); Object.values(cpCharts).forEach(c => c.resize()) })
  render()
})()
