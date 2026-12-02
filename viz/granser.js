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

  // ---------------------------------------------------------- rendering
  let chart = null
  function render () {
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
      b.onclick = () => { year = y; render() }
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
  window.addEventListener('resize', () => chart && chart.resize())
  render()
})()
