#!/usr/bin/env python3
"""Ritar modell/se4-vind.html ur viz/data/se4/*.json (viz/se4-vind.sql) och skriver
in diagram och tabeller mellan markörerna SE4:BEGIN/END. Skriver dessutom huvudbilden
fristående som modell/se4-vind-varaktighet.svg och, om rsvg-convert finns, .png.

  ./mill Elmix.scala se4          # SQL:en och sedan det här skriptet

Den fristående SVG:n har fasta färger och svensk text: sidans SVG använder
CSS-variabler och språkväxling, som inte följer med en bild som sparas för sig."""
import json, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data", "se4")
PAGE = os.path.join(HERE, "modell", "se4-vind.html")
OUT_SVG = os.path.join(HERE, "modell", "se4-vind-varaktighet.svg")
OUT_PNG = os.path.join(HERE, "modell", "se4-vind-varaktighet.png")


def las(namn):
    return json.load(open(os.path.join(DATA, namn + ".json"), encoding="utf-8"))


TAB, MAN, VAR = las("tabell"), las("manad"), {r["serie"]: r["mw"] for r in las("varaktighet")}
KON, TRA, LUC, KAP = las("kontroll"), las("transit"), las("luckor"), las("kapacitet")


def esc(t): return str(t).replace("&", "&amp;").replace("<", "&lt;")
def sv(x, d=1): return f"{x:,.{d}f}".replace(",", " ").replace(".", ",")
def en(x, d=1): return f"{x:,.{d}f}"
def pct_sv(x, d=0): return sv(100 * x, d) + " %"
def pct_en(x, d=0): return en(100 * x, d) + "%"


def bi(x, y, cls, anchor, s_sv, s_en, extra=""):
    """Båda språken på samma koordinat, CSS döljer det som inte gäller (som obalans.html)."""
    a = f' text-anchor="{anchor}"' if anchor else ""
    return (f'<text x="{x}" y="{y}" class="{cls}"{a}{extra} lang="sv">{esc(s_sv)}</text>'
            f'<text x="{x}" y="{y}" class="{cls}"{a}{extra} lang="en">{esc(s_en)}</text>')


# ------------------------------------------------------------ varaktighetskurva
SERIER = [("netto", "var(--ink3)", "#7b8683", "faktiskt netto", "actual net"),
          ("netto_låg", "var(--ind)", "#94671c", "alla verk i drift, låg (1 769 MW)", "all turbines running, low (1,769 MW)"),
          ("netto_hög", "var(--gate)", "#0f6b80", "alla verk i drift, hög (2 437 MW)", "all turbines running, high (2,437 MW)"),
          ("netto_ledtid3_låg", "var(--ind)", "#94671c", "3 års ledtid, låg", "3-year lead time, low"),
          ("netto_ledtid3_hög", "var(--gate)", "#0f6b80", "3 års ledtid, hög", "3-year lead time, high")]
STRECK = lambda s: ' stroke-dasharray="6 4"' if "ledtid" in s else ""
E70 = VAR["export_70"]
E_P90, E_P50, E_P10 = E70[50], E70[250], E70[450]


def varaktighet(fristaende):
    W, X0, X1 = 1180, 86, 1150
    Y0, Y1 = (84, 524) if fristaende else (30, 470)
    alla = [v for s, *_ in SERIER for v in VAR[s]] + E70
    lo = min(alla) // 1000 * 1000
    hi = -(-max(alla) // 1000) * 1000
    sx = lambda i: X0 + i / 500 * (X1 - X0)
    sy = lambda v: Y1 - (v - lo) / (hi - lo) * (Y1 - Y0)
    H = Y1 + 92
    col = (lambda c: c[2]) if fristaende else (lambda c: c[1])
    ink3, rule = ("#7b8683", "#e2e6e2") if fristaende else ("var(--ink3)", "var(--rule)")
    o = [f'<svg viewBox="0 0 {W} {H}" width="100%" xmlns="http://www.w3.org/2000/svg" role="img" '
         f'aria-label="Varaktighetskurva för SE4:s nettoproduktion med och utan stoppad vindkraft">']
    if fristaende:
        o.append(f'<rect width="{W}" height="{H}" fill="#ffffff"/>'
                 '<style>text{font-family:ui-sans-serif,system-ui,-apple-system,Helvetica,sans-serif;fill:#161d1b}'
                 '.ax{font-size:12px;fill:#7b8683}.lab{font-size:13px;font-weight:700}.sub{font-size:11.5px;fill:#7b8683}</style>')
    t = (lambda x, y, cls, a, s, e, extra="": f'<text x="{x}" y="{y}" class="{cls}"' +
         (f' text-anchor="{a}"' if a else "") + f'{extra}>{esc(s)}</text>') if fristaende else bi
    if fristaende:
        o.append(f'<text x="{X0-50}" y="36" style="font-size:22px;font-weight:700">'
                 'SE4: nettoproduktion med och utan den stoppade vindkraften</text>')
        o.append(f'<text x="{X0-50}" y="60" class="sub" style="font-size:13px">Varaktighetskurva, timvis. '
                 'Över 0 = överskott, under 0 = underskott som importeras. Streckad linje: 70 % av handelsbar exportkapacitet.</text>')
    step = 1000 if hi - lo <= 8000 else 2000
    for g in range(int(lo), int(hi) + 1, step):
        o.append(f'<line x1="{X0}" y1="{sy(g):.1f}" x2="{X1}" y2="{sy(g):.1f}" stroke="{rule}"/>')
        o.append(f'<text x="{X0-10}" y="{sy(g)+4:.1f}" class="ax" text-anchor="end">{sv(g, 0)}</text>')
    o.append(f'<line x1="{X0}" y1="{sy(0):.1f}" x2="{X1}" y2="{sy(0):.1f}" stroke="{ink3}" stroke-width="1"/>')
    # export_70: band P10-P90 och linje vid medianen
    o.append(f'<rect x="{X0}" y="{sy(E_P90):.1f}" width="{X1-X0}" height="{sy(E_P10)-sy(E_P90):.1f}" '
             f'fill="{"#c0392b" if fristaende else "var(--neg)"}" fill-opacity="0.08"/>')
    o.append(f'<line x1="{X0}" y1="{sy(E_P50):.1f}" x2="{X1}" y2="{sy(E_P50):.1f}" '
             f'stroke="{"#c0392b" if fristaende else "var(--neg)"}" stroke-width="2" stroke-dasharray="7 4"/>')
    o.append(t(f"{X1-6}", f"{sy(E_P50)+18:.1f}", "lab", "end",
               f"70 % av exportkapaciteten, median {sv(E_P50, 0)} MW (band P10–P90)",
               f"70% of export capacity, median {en(E_P50, 0)} MW (band P10–P90)",
               ' fill="#c0392b"' if fristaende else ' fill="var(--neg)"'))
    for s, c_css, c_hex, l_sv, l_en in SERIER:
        pts = " ".join(f"{sx(i):.1f},{sy(v):.1f}" for i, v in enumerate(VAR[s]))
        o.append(f'<polyline points="{pts}" fill="none" stroke="{c_hex if fristaende else c_css}" '
                 f'stroke-width="{2 if s == "netto" else 2.6}"{STRECK(s)}/>')
    # teckenförklaring uppe till höger
    # Teckenförklaringen nere till vänster: där ligger kurvorna aldrig (SE4 är
    # nettoimportör, så de låga timmarna hamnar till höger), och uppe till höger
    # ligger 70 %-bandet.
    for k, (s, c_css, c_hex, l_sv, l_en) in enumerate(SERIER):
        y = Y1 - 20 * (len(SERIER) - k) - 4
        o.append(f'<line x1="{X0+30}" y1="{y-4}" x2="{X0+54}" y2="{y-4}" stroke="{c_hex if fristaende else c_css}" stroke-width="3"{STRECK(s)}/>')
        o.append(t(f"{X0+62}", f"{y}", "lab", None, l_sv, l_en))
    for p in (0, 20, 40, 60, 80, 100):
        o.append(f'<text x="{sx(p * 5):.1f}" y="{Y1+22}" class="ax" text-anchor="middle">{p} %</text>')
    o.append(t(f"{X0}", f"{Y1+48}", "sub", "start",
               "andel av timmarna, sorterade från högsta till lägsta nettoproduktion · MW, produktion minus last",
               "share of hours, sorted from highest to lowest net production · MW, production minus load"))
    if fristaende:
        k = KON[0]
        o.append(t(f"{X0}", f"{Y1+70}", "sub", "start",
                   f"SE4 {k['fran']}–{KON[-1]['till']} svensk tid. Källa: ENTSO-E (A75, A65), JAO Nordic maxBex. elmix · oluies.github.io/elmix",
                   ""))
    o.append("</svg>")
    return "\n".join(o)


# ------------------------------------------------------------ månadsstaplar
def manadsstaplar():
    rows = [r for r in MAN if r["variant"] == "profil"]
    man = sorted({r["manad"] for r in rows})
    v = {(r["manad"], r["niva"]): r["twh"] for r in rows}
    W, X0, X1, Y0, Y1 = 1180, 70, 1150, 20, 260
    hi = max(v.values()) * 1.12
    bw = (X1 - X0) / len(man)
    sy = lambda x: Y1 - x / hi * (Y1 - Y0)
    o = [f'<svg viewBox="0 0 {W} {Y1+56}" width="100%" xmlns="http://www.w3.org/2000/svg" role="img" '
         f'aria-label="Tillskott från stoppad vindkraft per månad i TWh, låg och hög nivå">']
    for g in [x / 10 for x in range(0, int(hi * 10) + 1)]:
        o.append(f'<line x1="{X0}" y1="{sy(g):.1f}" x2="{X1}" y2="{sy(g):.1f}" stroke="var(--rule)"/>')
        o.append(bi(f"{X0-10}", f"{sy(g)+4:.1f}", "ax", "end", sv(g, 1), en(g, 1)))
    for i, m in enumerate(man):
        x = X0 + i * bw
        for j, (niva, col) in enumerate((("låg", "var(--ind)"), ("hög", "var(--gate)"))):
            val = v.get((m, niva), 0)
            o.append(f'<rect x="{x + bw * (0.12 + 0.38 * j):.1f}" y="{sy(val):.1f}" width="{bw * 0.36:.1f}" '
                     f'height="{Y1 - sy(val):.1f}" fill="{col}" rx="1"><title>{m} {niva}: {sv(val, 3)} TWh</title></rect>')
        if m.endswith("-01") or i == 0:
            o.append(f'<text x="{x + 2:.1f}" y="{Y1+20}" class="ax">{m[:4]}</text>')
        o.append(f'<text x="{x + bw / 2:.1f}" y="{Y1+36}" class="ax" text-anchor="middle">{int(m[5:])}</text>')
    o.append(bi(f"{X1}", f"{Y0+4}", "lab", "end", "TWh per månad · ockra låg, blå hög",
                "TWh per month · ochre low, blue high"))
    o.append("</svg>")
    return "\n".join(o)


# ------------------------------------------------------------ tabeller
NIVA = {"utan": ("Faktiskt, utan tillskott", "Actual, no addition"),
        "låg": ("Låg, 4,5 MW/verk", "Low, 4.5 MW/turbine"), "hög": ("Hög, 6,2 MW/verk", "High, 6.2 MW/turbine")}
VARIANT = {"faktiskt": ("", ""), "profil": ("alla i drift", "all running"),
           "ledtid3": ("3 års ledtid", "3-year lead time"), "ledtid5": ("5 års ledtid", "5-year lead time"),
           "cf30": ("alla i drift, profil skalad till 30 %, kapad", "all running, profile scaled to 30%, capped")}


def dual(s_sv, s_en): return f'<span lang="sv">{esc(s_sv)}</span><span lang="en">{esc(s_en)}</span>'


def tabell():
    hd = ("<tr><th>" + dual("År", "Year") + "</th><th class=\"l\">" + dual("Scenario", "Scenario") + "</th><th>TWh</th><th>" +
          dual("Medel, GW", "Mean, GW") + "</th><th>" + dual("Timmar fylld", "Hours filled") +
          "</th><th>P10</th><th>P50</th><th>P90</th></tr>")
    rad = []
    for r in TAB:
        n_sv, n_en = NIVA[r["niva"]]
        v_sv, v_en = VARIANT[r["variant"]]
        namn = dual(n_sv + (f", {v_sv}" if v_sv else ""), n_en + (f", {v_en}" if v_en else ""))
        num = lambda x, d: "–" if x is None else dual(sv(x, d), en(x, d))
        rad.append(f'<tr class="{"bas" if r["niva"] == "utan" else ""}"><td>{r["ar"]}</td><td class="l">{namn}</td>'
                   f'<td>{num(r["twh"], 2)}</td><td>{num(r["medel_gw"], 2)}</td>'
                   f'<td>{dual(pct_sv(r["andel_fylld"], 1), pct_en(r["andel_fylld"], 1))}</td>'
                   f'<td>{num(r["p10_saknas"], 0)}</td><td>{num(r["p50_saknas"], 0)}</td><td>{num(r["p90_saknas"], 0)}</td></tr>')
    cap = dual("TWh och medel-GW gäller tillskottet. Med ledtid är beslutsåren ett antagande: 367 verk fördelade jämnt på 2021–2025. P10/P50/P90 är saknade MW till 70-procentsnivån över alla timmar, noll när nivån nås.",
               "TWh and mean GW refer to the addition. With lead time the decision years are an assumption: 367 turbines spread evenly over 2021–2025. P10/P50/P90 are the MW missing to the 70% level over all hours, zero when the level is reached.")
    return f'<div class="tw"><table class="t"><thead>{hd}</thead><tbody>{"".join(rad)}</tbody></table></div><p class="cap">{cap}</p>'


def kontroll():
    o = []
    for k in KON:
        if k["ref_vind_twh"] is None:
            continue
        ok = not k["flagga"]
        flagga_sv = "inom 5 %" if ok else "AVVIKER mer än 5 %"
        flagga_en = "within 5%" if ok else "DEVIATES by more than 5%"
        o.append(f'<li class="{"ok" if ok else "flag"}">' + dual(
            f'{k["ar"]}: vind {sv(k["vind_twh"], 2)} TWh mot {sv(k["ref_vind_twh"], 1)} ({sv(k["avvik_vind_pct"], 1)} %), '
            f'total produktion {sv(k["prod_twh"], 2)} TWh mot {sv(k["ref_prod_twh"], 1)} ({sv(k["avvik_prod_pct"], 1)} %) – {flagga_sv}.',
            f'{k["ar"]}: wind {en(k["vind_twh"], 2)} TWh against {en(k["ref_vind_twh"], 1)} ({en(k["avvik_vind_pct"], 1)}%), '
            f'total production {en(k["prod_twh"], 2)} TWh against {en(k["ref_prod_twh"], 1)} ({en(k["avvik_prod_pct"], 1)}%) – {flagga_en}.') + "</li>")
    for k in KON:
        o.append("<li>" + dual(
            f'{k["ar"]}: installerad vind {sv(k["inst_mw"], 0)} MW ({k["inst_kalla"]}), faktisk kapacitetsfaktor {pct_sv(k["cf_faktisk"], 1)}, '
            f'känslighetens skalfaktor {sv(k["cf30_k"], 3)}, {k["timmar"]} timmar.',
            f'{k["ar"]}: installed wind {en(k["inst_mw"], 0)} MW ({k["inst_kalla"]}), actual capacity factor {pct_en(k["cf_faktisk"], 1)}, '
            f'sensitivity scale factor {en(k["cf30_k"], 3)}, {k["timmar"]} hours.') + "</li>")
    return "<ul class=\"kl\">" + "".join(o) + "</ul>"


def transit():
    o = []
    for r in TRA:
        o.append("<li>" + dual(
            f'{r["ar"]}: export {sv(r["export_twh"], 2)} TWh, flöde SE3→SE4 {sv(r["se3_twh"], 2)} TWh. '
            f'Timme för timme motsvaras {pct_sv(r["andel_per_timme"], 0)} av exporten av inflödet från SE3 (kvot över året {pct_sv(r["kvot"], 0)}). '
            f'{r["timmar"]} timmar med flödesdata.',
            f'{r["ar"]}: export {en(r["export_twh"], 2)} TWh, flow SE3→SE4 {en(r["se3_twh"], 2)} TWh. '
            f'Hour by hour, {pct_en(r["andel_per_timme"], 0)} of the export is matched by the inflow from SE3 (annual ratio {pct_en(r["kvot"], 0)}). '
            f'{r["timmar"]} hours with flow data.') + "</li>")
    return "<ul class=\"kl\">" + "".join(o) + "</ul>"


def kapacitet():
    reserv = sum(r["reserv_timmar"] for r in KAP)
    rad = "".join(f'<tr><td class="l">{esc(r["border"])}</td><td>{r["maxbex_timmar"]}</td><td>{r["reserv_timmar"]}</td>'
                  f'<td>{dual(sv(r["median_mw"], 0), en(r["median_mw"], 0))}</td></tr>' for r in KAP)
    hd = ("<tr><th class=\"l\">" + dual("Gräns", "Border") + "</th><th>" + dual("Timmar maxBex", "Hours maxBex") + "</th><th>" +
          dual("Timmar NTC-reserv", "Hours NTC fallback") + "</th><th>" + dual("Median MW", "Median MW") + "</th></tr>")
    note = (dual(f"Fallback: {reserv} gränstimmar använder nominell max-NTC i stället för maxBex.",
                 f"Fallback: {reserv} border-hours use nominal maximum NTC instead of maxBex.")
            if reserv else dual("Alla timmar har maxBex från JAO, ingen NTC-reserv används.",
                                "Every hour has maxBex from JAO, no NTC fallback is used."))
    return (f'<div class="tw"><table class="t"><thead>{hd}</thead><tbody>{rad}</tbody></table></div>'
            f'<p class="cap{" flagtxt" if reserv else ""}">{note}</p>')


def luckor():
    rad = "".join(f'<tr><td class="l">{esc(r["serie"])}</td><td>{r["saknade"]}</td><td>{r["ofullstandiga"]}</td>'
                  f'<td>{esc(r["forsta"])}</td><td>{esc(r["sista"])}</td></tr>' for r in LUC)
    hd = ("<tr><th class=\"l\">" + dual("Serie", "Series") + "</th><th>" + dual("Saknade timmar", "Missing hours") + "</th><th>" +
          dual("Ofullständiga", "Incomplete") + "</th><th>" + dual("Första", "First") + "</th><th>" + dual("Sista", "Last") + "</th></tr>")
    return f'<div class="tw"><table class="t"><thead>{hd}</thead><tbody>{rad}</tbody></table></div>'


def fig(h_sv, h_en, body): return f'<div class="fig"><p class="figh">{dual(h_sv, h_en)}</p>{body}</div>'


block = "\n".join([
    fig("Varaktighetskurva · SE4 netto med och utan stoppad vindkraft", "Duration curve · SE4 net with and without stopped wind",
        varaktighet(False) + '<p class="cap">' + dual(
            "Över 0: SE4 producerar mer än elområdet förbrukar, och överskottet kan exporteras. "
            "Under 0: SE4 förbrukar mer än det producerar, och underskottet täcks av import, nästan helt från SE3. "
            "−1 500 betyder att 1 500 MW fattades den timmen.",
            "Above 0: SE4 produces more than the zone consumes, and the surplus can be exported. "
            "Below 0: SE4 consumes more than it produces, and the deficit is covered by imports, almost entirely from SE3. "
            "−1,500 means 1,500 MW was short in that hour.") + '</p>'
        '<p class="dl"><a href="se4-vind-varaktighet.svg" download>SVG</a> · '
        '<a href="se4-vind-varaktighet.png" download>PNG</a></p>'),
    fig("Tillskott per månad, alla verk i drift", "Addition by month, all turbines running", manadsstaplar()),
    fig("Per år och scenario", "By year and scenario", tabell()),
    fig("Kontroll mot Energiföretagen och antaganden", "Check against Energiföretagen and assumptions", kontroll()),
    fig("Transit genom SE4", "Transit through SE4", transit()),
    fig("Exportkapacitet per gräns", "Export capacity by border", kapacitet()),
    fig("Dataluckor per serie", "Data gaps by series", luckor()),
])

page = open(PAGE, encoding="utf-8").read()
if "<!-- SE4:BEGIN -->" not in page:
    sys.exit("FEL: markörerna SE4:BEGIN/END saknas i " + PAGE)
page = re.sub(r"(<!-- SE4:BEGIN -->).*?(<!-- SE4:END -->)", lambda m: m.group(1) + "\n" + block + "\n" + m.group(2),
              page, flags=re.S)
open(PAGE, "w", encoding="utf-8").write(page)
open(OUT_SVG, "w", encoding="utf-8").write(varaktighet(True))
if shutil.which("rsvg-convert"):
    subprocess.run(["rsvg-convert", "-z", "2", "-o", OUT_PNG, OUT_SVG], check=True)
else:
    print("VARNING: rsvg-convert saknas - PNG ej uppdaterad", file=sys.stderr)
for k in KON:
    if k["flagga"]:
        print(f"VARNING: {k['ar']} avviker mer än 5 % från Energiföretagen: vind {k['avvik_vind_pct']} %, "
              f"produktion {k['avvik_prod_pct']} %", file=sys.stderr)
print(f"render-se4-vind: {len(block)} tecken -> modell/se4-vind.html, {OUT_SVG}")
