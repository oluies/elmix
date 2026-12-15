/-
Formalisering av kannibaliseringsmodellen v5 (docs/modell/gate.html).

Tre nivåer:
1. Loopdiagrammet som tecknad graf. Kanterna är avlästa ur sidans två SVG:er.
   Loopens polaritet = produkten av kanternas tecken; satserna kontrollerar att
   etiketterna B1/B2/B3/R1 stämmer med pilarna.
2. De två grindarna. Flexibel last byggs bara om BÅDA är öppna (ett "och",
   inte en summa). Huvudsats: är grind 2 stängd hjälper ingen skatt eller
   koldioxidpolitik.
3. Kannibaliseringskanten (Capture price →− Investment incentive-loopen B1):
   fångat pris är antitont i installerad kapacitet om priset är monotont i
   residuallasten. Capture RATE är det inte – motexempel nedan.

Lean bevisar "om antagandena håller följer slutsatsen". Tecknet på varje kant
och monotonin hos prisfunktionen är empiriska antaganden, inte satser.
-/
import Mathlib

namespace Elmix

/-! ## 1. Loopdiagrammet -/

inductive Sign | pos | neg
  deriving DecidableEq, Repr

def Sign.mul : Sign → Sign → Sign
  | .pos, s => s
  | .neg, .pos => .neg
  | .neg, .neg => .pos

inductive Node
  | investment      -- Investment incentive
  | capacity        -- Weather-dependent capacity (sol + vind)
  | glut            -- Supply glut
  | capture         -- Capture price
  | hoursBelow      -- Hours below breakeven (grind 1)
  | breakeven       -- Breakeven price, elvärme mot gasvärme
  | taxTariff       -- Electricity tax + tariff
  | carbon          -- Carbon price on gas
  | gridGranted     -- Grid connection granted (grind 2)
  | queue           -- Connection queue
  | maturityRule    -- Maturity + allocation rule
  | dataCentres     -- Data centres
  | flexDemand      -- Flexible electrified demand
  | industry        -- Energy-intensive industry
  | gdp             -- GDP · tax · exports · jobs
  | industrialPrice -- Industrial power price (endast B3-diagrammet)
  deriving DecidableEq, Repr

open Node Sign

/-- Alla kanter i de två diagrammen, avlästa ur SVG:n (källa → mål, tecken). -/
def edges : List (Node × Node × Sign) :=
  [ (investment,      capacity,        pos)
  , (capacity,        glut,            pos)
  , (glut,            capture,         neg)
  , (capture,         investment,      pos)
  , (glut,            hoursBelow,      pos)
  , (breakeven,       hoursBelow,      pos)
  , (taxTariff,       breakeven,       neg)
  , (carbon,          breakeven,       pos)
  , (maturityRule,    queue,           neg)
  , (queue,           gridGranted,     neg)
  , (dataCentres,     queue,           pos)
  , (hoursBelow,      flexDemand,      pos)
  , (gridGranted,     flexDemand,      pos)
  , (flexDemand,      glut,            neg)
  , (flexDemand,      industry,        pos)
  , (industry,        gdp,             pos)
  , (gdp,             flexDemand,      pos)
  -- B3-diagrammet
  , (glut,            industrialPrice, neg)
  , (taxTariff,       industrialPrice, pos)
  , (industrialPrice, industry,        neg) ]

def edgeSign (a b : Node) : Option Sign :=
  (edges.find? (fun e => e.1 == a && e.2.1 == b)).map (·.2.2)

/-- Polariteten för en sluten loop `[n₀, n₁, …, nₖ]` (kanten nₖ → n₀ ingår).
`none` om någon kant saknas i diagrammet – då är loopen inte en loop. -/
def loopSign : List Node → Option Sign
  | [] => none
  | n :: ns =>
    let path := n :: ns ++ [n]
    (path.zip path.tail).foldlM (fun acc (a, b) => (edgeSign a b).map acc.mul) pos

/-- B1, fällan: mer kapacitet → djupare överskott → lägre capture → lägre incitament. -/
theorem B1_balancing : loopSign [investment, capacity, glut, capture] = some neg := by
  decide

/-- B2, utvägen: överskott → fler timmar under breakeven → flexibel last → mindre överskott. -/
theorem B2_balancing : loopSign [glut, hoursBelow, flexDemand] = some neg := by
  decide

/-- R1, spiralen: flexibel last → industri → BNP → finansierar mer flexibilitet. -/
theorem R1_reinforcing : loopSign [flexDemand, industry, gdp] = some pos := by
  decide

/-- B3, överkomlighet: överskott → lägre industripris → industrin lever →
BNP → flexibilitet → mindre överskott. -/
theorem B3_balancing :
    loopSign [glut, industrialPrice, industry, gdp, flexDemand] = some neg := by
  decide

/-- Kontroll av att `loopSign` inte godkänner vad som helst: kön ligger inte
i någon loop, så "loopen" kö → anslutning → kö finns inte. -/
theorem queue_not_in_loop : loopSign [queue, gridGranted] = none := by
  decide

/-! ## 2. De två grindarna -/

section Gates

open Classical

variable {T : Type*} [Fintype T]

/-- Antal timmar då spotpriset ligger under breakeven. -/
noncomputable def hoursBelowBreakeven (price : T → ℝ) (b : ℝ) : ℕ :=
  (Finset.univ.filter (fun t => price t < b)).card

theorem hoursBelowBreakeven_mono (price : T → ℝ) :
    Monotone (hoursBelowBreakeven price) := by
  intro b₁ b₂ hb
  apply Finset.card_le_card
  intro t ht
  simp only [Finset.mem_filter, Finset.mem_univ, true_and] at ht ⊢
  exact lt_of_lt_of_le ht hb

structure Policy where
  tax    : ℝ   -- elskatt + nättariff, €/MWh
  carbon : ℝ   -- koldioxidpris, €/t

/-- Breakeven för elpanna mot gaspanna: gaskostnad + koldioxidkostnad − elskatt.
`g` = gaspris per MWh värme, `e` = utsläpp t/MWh värme. Linjär förenkling. -/
def breakeven (g e : ℝ) (p : Policy) : ℝ := g + e * p.carbon - p.tax

/-- Flexibel last byggs omm grind 1 (tillräckligt många billiga timmar)
OCH grind 2 (anslutning beviljad) är öppna. -/
def flexBuilt (price : T → ℝ) (θ : ℕ) (connected : Prop) (g e : ℝ) (p : Policy) : Prop :=
  θ ≤ hoursBelowBreakeven price (breakeven g e p) ∧ connected

/-- Sidans huvudpoäng: är grind 2 stängd spelar ingen politik på grind 1 roll. -/
theorem gate2_blocks (price : T → ℝ) (θ : ℕ) {connected : Prop} (hc : ¬connected)
    (g e : ℝ) (p : Policy) : ¬flexBuilt price θ connected g e p :=
  fun h => hc h.2

/-- Med grind 2 öppen är grind 1 monoton i politiken: lägre skatt och högre
koldioxidpris kan aldrig stänga en grind som var öppen. -/
theorem gate1_policy_mono (price : T → ℝ) (θ : ℕ) {connected : Prop}
    {g e : ℝ} (he : 0 ≤ e) {p p' : Policy}
    (htax : p'.tax ≤ p.tax) (hco2 : p.carbon ≤ p'.carbon) :
    flexBuilt price θ connected g e p → flexBuilt price θ connected g e p' := by
  rintro ⟨h1, h2⟩
  refine ⟨le_trans h1 (hoursBelowBreakeven_mono price ?_), h2⟩
  unfold breakeven
  nlinarith [mul_le_mul_of_nonneg_left hco2 he]

/-- Djupare överskott (alla timpriser lägre) öppnar grind 1 lättare –
men byggs ändå inte utan grind 2. -/
theorem glut_opens_gate1 {price price' : T → ℝ} (hp : ∀ t, price' t ≤ price t)
    (b : ℝ) : hoursBelowBreakeven price b ≤ hoursBelowBreakeven price' b := by
  apply Finset.card_le_card
  intro t ht
  simp only [Finset.mem_filter, Finset.mem_univ, true_and] at ht ⊢
  exact lt_of_le_of_lt (hp t) ht

end Gates

/-! ## 3. Kannibalisering -/

section Capture

variable {T : Type*} [Fintype T]

/-- Volymvägt fångat pris för väderberoende kraft med profil `w` och kapacitet
`c`, när timpriset är `p` av residuallasten `D t − c·w t`. -/
noncomputable def capturePrice (D w : T → ℝ) (p : ℝ → ℝ) (c : ℝ) : ℝ :=
  (∑ t, w t * p (D t - c * w t)) / ∑ t, w t

/-- Tidsvägt baspris. -/
noncomputable def basePrice (D w : T → ℝ) (p : ℝ → ℝ) (c : ℝ) : ℝ :=
  (∑ t, p (D t - c * w t)) / Fintype.card T

noncomputable def captureRate (D w : T → ℝ) (p : ℝ → ℝ) (c : ℝ) : ℝ :=
  capturePrice D w p c / basePrice D w p c

/-- Kannibaliseringssatsen: om timpriset stiger med residuallasten (merit order)
och profilen är icke-negativ, faller fångat pris när kapaciteten ökar. -/
theorem capturePrice_antitone (D w : T → ℝ) {p : ℝ → ℝ} (hp : Monotone p)
    (hw : ∀ t, 0 ≤ w t) : Antitone (capturePrice D w p) := by
  intro c₁ c₂ hc
  unfold capturePrice
  apply div_le_div_of_nonneg_right _ (Finset.sum_nonneg fun t _ => hw t)
  apply Finset.sum_le_sum
  intro t _
  apply mul_le_mul_of_nonneg_left _ (hw t)
  apply hp
  nlinarith [mul_le_mul_of_nonneg_right hc (hw t)]

/-- Men capture RATE är inte antiton. Två timmar, last (1, 3), vindprofil (1, 2),
pris = max(residuallast, 0). Vid c = 0 är capture 7/3 och baspris 2 (rate 7/6);
vid c = 1 är capture 2/3 och baspris 1/2 (rate 4/3). Fångat pris faller till
under en tredjedel medan rate stiger: baspriset faller snabbare. -/
theorem captureRate_not_antitone :
    ¬Antitone (captureRate ![1, 3] ![1, 2] (fun x : ℝ => max x 0)) := by
  intro h
  have := h (show (0 : ℝ) ≤ 1 by norm_num)
  simp [captureRate, capturePrice, basePrice, Fin.sum_univ_two] at this
  norm_num at this

/-- Samma exempel: fångat pris faller faktiskt (7/3 → 2/3). -/
example : capturePrice ![1, 3] ![1, 2] (fun x : ℝ => max x 0) 1
    < capturePrice ![1, 3] ![1, 2] (fun x : ℝ => max x 0) 0 := by
  simp [capturePrice, Fin.sum_univ_two]
  norm_num

end Capture

end Elmix
