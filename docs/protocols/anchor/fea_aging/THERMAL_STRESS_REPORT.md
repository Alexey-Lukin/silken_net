# HW.3.IS — Thermal Stress & PEEK Long-Term Integrity Report

> **Date:** 2026-05-28 · **synced to frozen geometry + 3 fixes 2026-06-21 · unified thick-wall Lamé 2026-06-22** | **Method:** Analytical Lamé
> + **stress relaxation** (constant strain) | **Script:** `tools/in_silico/scripts/50_thermal_stress_lame.py`
> (+ `51_gusak_degradation_model.py` for the H7/s6 window; `56_unified_press_fit_lame.py` + `lib/mechanics.py` for the combined worst-case) | **Geometry: FROZEN Ø11 / 2 mm wall (HW.33)**.

> ⊕ **2026-12-07 — Б2:** the three-zone anchor with its Ti↔PEEK lock left the product (⚖️ founder 2026-11-24, `01_03 §4` ⊕ Б2: the dendrometer stands on a thin Ti rod, the capsule on a mount of its own). The external FEA/Prony request this report hands the barb and Prony work to was closed on 2026-11-24 (CADFEM by our letter, Veryst by silence), and `00_07` HW.26 — the item it names for that request and for the event torque — is archived (§🗄️). Whether the PEEK sleeve comes back is left to the founder's verdict on the capsule-mount submission (leg «Б2 — подання», `00_07` DOC-T.131). What follows is the record of the state before Б2.

## Summary

> ⚠️ **The O-ring this report counts on as the seal of the Ti↔PEEK path does not exist in the ratified design** (noted 2026-09-18). The ONE O-ring of the anchor is the face seal on the flange's TOP face — the radome joint (`00_07` HW.33 branch (а), 2026-09-10) — and it does not see this path. And the requirement this report derived was answered on 2026-09-18 (`00_07` HW.34): **the Ti↔PEEK path is NOT sealed, by design** — the fit cannot seal at MIN fit, the PEEK gap is wet, and the capsule is to be guarded by the bus channel's own closure at its exit (required 2026-09-18; geometry after the pogo pin P/N, `00_07` HW.9 — not in any drawing yet). Read every «O-ring … essential» below as «the fit does not seal, and is not asked to».

Ti-6Al-4V ↔ PEEK 450G press-fit survives **20+ years** of seasonal cycling (-30°C to +40°C) — ⚠️ **as a STRESS verdict, i.e. at the band's MAX end** (noted 2026-09-18, `00_07` HW.3): at its MIN end the 5 µm interference opens to −3.45 µm at +40 °C (`gusak_degradation.json`), so the MIN of today's 5–34 µm band lies BELOW the window floor «the fit still holds at +40 °C»; ISO 286 is not ratified, and the band is to be solved from that window (`01_01 §4.2`, §2 below). 🔴 **This verdict is ALLOY-SPECIFIC and does NOT transfer** (noted 2026-09-08): every number below is Gr5's (α 8.6×10⁻⁶, E 110 GPa), Gr5 is the **baseline, not the chosen alloy** (`01_02 §2.5` six-alloy bake-off, `00_07` HW.24), and the candidates differ by exactly the properties this report divides by — Ta ≈ 6.3×10⁻⁶ / 186 GPa, Ti-13Nb-13Zr ≈ 79 GPa. **The SF 5.6× is not portable; re-run `56_unified_press_fit_lame.py` per alloy before quoting it for anything but Gr5.** (The sibling artifact already went per-alloy: `protocols/ebfc/in_silico/SUMMARY.md` §Per bake-off alloy.) The honest
**combined** worst-case stress (−30 °C + s6-max, unified thick-wall Lamé) stays well below PEEK yield
(**SF 5.6×**, von Mises 4.7×; thermal-only 14.6×) — the 2 mm wall is a **robust default, not stress-limited**
(the former "CTE-limited / SF 3.4×" was an over-stated-denominator artifact, Correction C). The press-fit contact pressure is far
lower than previously reported (see the 2026-06-21 correction): at the **minimum** H7/s6 interference the
relaxed P_c can fall **at or below** the sap pressure — so this fit **cannot seal the Ti↔PEEK path, and by
design it is not asked to** (`00_07` HW.34, 2026-09-18 — ⚠️ above). PEEK is a structural/thermal isolator whose contact pressure holds the fit;
barbs handle axial pull-out only (annular barbs do not resist rotation, and no form lock against wind is added: 01_01 §4.3 C was dropped on its wind ground, verdict 2026-10-03; a form lock against the event torque is an open subject, 00_07 HW.26) — the retaining ring as a backup was removed on both ends
2026-09-18 (`00_07` HW.26): in the shipped stack the Zone-3 groove ended up inside the PEEK (near flank 2.0 mm deep), and the
Zone-1 ring would only stop motion deeper into the sleeve, not pull-out.

**Unified thick-wall Lamé (2026-06-22, script 56).** The press-fit and the thermal stress are the
SAME interference and now go through ONE rigid-inner / free-outer thick-wall Lamé. The honest
**combined** worst case (−30 °C **and** s6-max fit, which stack additively in the cold) is
**σ_t 17.9 MPa → SF 5.6× (von Mises 4.7×)** — comfortable, *not* the naïve **1.4×** one gets by
adding the two PRE-FIX legacy numbers (the old 29.7 thermal + 40 thin-wall hoop ≈ 70). That sum was an
apples+oranges artifact — see **Correction C**: script 50's old *thermal-only* σ_t (29.7 MPa, the
former "SF 3.4×" headline) was **≈ 4.3× overstated** by a legacy denominator. ✅ Fixed at source
2026-06-22 (50/51 now share `lib/mechanics`) and the canon mirror `01_01 §4.2` corrected (geometry stays
frozen, HW.33); the latent "thinner wall = smaller wound" lever is logged in `00_07` HW.33.

> ⚠️ **Correction A (2026-05-28):** earlier used a **Findley creep** model (constant *stress*) reporting a
> "76 µm gap loss" — wrong physics. A press-fit is **constant *strain*** → **stress relaxation** (σ decays,
> geometry does not open a gap). Re-derived as stress relaxation.
>
> ⚠️ **Correction B (HW.3.IS, 2026-06-21) — geometry sync + 3 fixes (this is a large, honest correction):**
> 1. **Geometry** was on the stale baseline (Ø10 shaft / 3 mm wall); synced to the **frozen Ø11 / 2 mm**
>    (HW.33). σ_t @ -30°C: 10.1 → **29.7 MPa**, SF 9.9× → **3.4×**.
> 2. **contact_pressure bug:** P_c was computed at the wrong contact radius (`b = R_INNER` = the gyroid bus
>    bore, ~Ø1.6) instead of `R_INTERFACE` (the Ti shaft surface, Ø11) — over-stating P_c ~2.6×
>    (Shigley/RoyMech: `b` = the interface/bore radius). Fixed.
> 3. **Interference** was an unsourced 50 µm placeholder, inconsistent with the H7/s6 fit; replaced with the
>    **ISO 286 H7/s6 band** (Ø11 → 5-34 µm diametral). E_PEEK refined 3.6 → **4.0 GPa** (Victrex datasheet).
>
> Net: the headline P_c fell from a (buggy) **34.7 → 22.6 MPa** to an honest **0.49-3.32 → 0.32-2.16 MPa**.
> The 20-year verdict still holds on the thermal margin (the path is unsealed by design — ⚠️ above), but the PEEK contact pressure is
> **marginal at min fit**, not comfortable — which is why the fit is not asked to seal the path (⚠️ above).
>
> ⚠️ **Correction C (unified thick-wall Lamé, 2026-06-22):** §1's thermal σ_t (29.7 MPa, SF 3.4×) comes
> from `50 lame_interface_stress`, which divides by `(k²−1)` ≈ 0.86 — a residual of the dropped rigid-outer-
> shell baseline. The consistent rigid-inner / free-outer thick-wall Lamé (the *same* relation
> `contact_pressure` already uses, denominator `(k²+1)/(k²−1)+ν` ≈ 3.73) gives **thermal-only σ_t ≈ 6.9 MPa
> (SF ≈ 14.6×)** — i.e. §1 **overstates the thermal stress ≈ 4.3×**. Correction B fixed `contact_pressure`'s
> radius but **not** this denominator. The honest design number is the **combined** −30 °C + s6-max case:
> **σ_t 17.9 MPa, SF 5.6× / von Mises 4.7×** (script 56, §4). Consequence: the 2 mm wall is **not**
> "CTE-limited at 3.4×" — it carries far more thermal margin than §1 / `01_01 §4.2` state. Geometry stays
> frozen (HW.33). **✅ DONE 2026-06-22:** `50`'s thermal formula fixed at source (50/51/56 now share
> `lib/mechanics`) + §1 above shows the corrected thermal-only (6.86 MPa / 14.6×) + the `01_01 §4.2`
> rationale corrected; the "thinner wall = smaller wound" lever logged in `00_07` HW.33.

## Materials

| Property | Ti-6Al-4V | PEEK 450G | Mismatch |
|----------|-----------|-----------|----------|
| CTE α (1/K) | 8.6×10⁻⁶ | 47×10⁻⁶ | **5.5×** |
| Young's modulus E (GPa) | 110 | **4.0** (Victrex 450G datasheet, 23°C) | 27× |
| Yield stress (MPa) | 880 | ~98-100 | — |
| Poisson's ratio ν | 0.33 | 0.40 | — |

## Geometry (FROZEN, HW.33)

Coaxial press-fit: Ti shaft Ø11 (interface r = **5.5 mm**) → PEEK sleeve 2 mm wall (outer r = **7.5 mm**,
OD/wound Ø15). The PEEK OD sits in the **tree** (compliant wood + callus), **not** a rigid outer Ti shell —
Zone 3 is the **axial** cathode flange, not a coaxial outer cylinder (see §3).

## Results

### 1. Thermal Stress (Lamé Thick-Walled Cylinder)

| Temperature | ΔT (K) | σ_t (MPa) | Safety Factor |
|-------------|--------|-----------|---------------|
| -30°C (winter) | -50 | +6.86 | **14.6×** |
| -10°C | -30 | +4.11 | 24.3× |
| +20°C (assembly) | 0 | 0 | ∞ |
| +40°C (summer) | +20 | -2.74 (separation) | 36.5× |

**Worst case (thermal-only):** -30°C → σ_t = **6.86 MPa, SF 14.6×** vs PEEK yield (100 MPa) — thermal stress
alone is nowhere near a failure mode. _(The former "29.7 MPa / SF 3.4× / CTE-limited" was an artifact of an
over-stated `(k²−1)` denominator — see **Correction C**; fixed at source 2026-06-22, `lib/mechanics`.)_ The
**design** number is the combined thermal + press-fit worst case in **§4** (−30°C + s6-max → SF 5.6×).

### 2. Press-Fit Contact Pressure — Stress Relaxation (constant strain)

Contact pressure from the **H7/s6 fit** (ISO 286, Ø11 → 5-34 µm diametral), at the bug-fixed contact radius
`b = R_INTERFACE` = 5.5 mm. P_c spans the fit band; the **minimum** interference governs sealing:

| Time | P_c min (MPa) | P_c max (MPa) | min vs sap (0.5 MPa) |
|------|---------------|---------------|----------------------|
| 0 yr | 0.49 | 3.32 | ≈ sap |
| 1 yr | 0.38 | 2.58 | ≤ sap → O-ring |
| 20 yr | **0.32** | **2.16** | ≤ sap → **O-ring carries the seal** |

Model: `P_c(t) = P_c(0)·[E∞/E0 + (1−E∞/E0)·exp(−t/τ)]`, E∞/E0 ≈ 0.65, τ ≈ 1 yr — an **INTERIM
literature-Prony** estimate (the 2-term floor-plus-decay structure is ours — ⚠️ corrected 2026-11-17: the source once
cited for it, Drozdov & Christiansen 2021, Polymers 13:1779 (PMC8199459), tested KETRON 1000 PEEK, not 450G, and has a
continuous spectrum of activation energies, not two discrete terms, so it motivates a relaxed floor only — and kept **conservative**: at forest temps (≪ Tg 143°C)
PEEK relaxation is slow → real retention likely > 0.65, so this **under-states** residual P_c). The
authoritative multi-term Maxwell-Wiechert fit stays with an external commercial FEA executor (⚖️ ratified 2026-09-27; shortlist — `00_07` HW.26).

**The H7/s6 band is bounded at its MAX end only** (⚠️ 2026-09-18, `00_07` HW.3): at MAX fit the press-fit hoop
stress (script 51, thick-wall: σ_hoop ≈ **17.9 MPa** @ -30°C + max interference = the combined worst case, §4)
stays well < PEEK yield (**SF 5.6×**) — acceptable. At MIN fit the relaxed PEEK P_c (0.32 MPa) ≤ sap, so the fit
does not seal (and is not asked to — ⚠️ Summary), and at +40 °C the 5 µm minimum opens to −3.45 µm
(`gusak_degradation.json`): the band's MIN lies BELOW the window floor «the fit still holds at +40 °C» — that end
is NOT acceptable, and the band is to be solved from the Lamé window rather than read from ISO 286 (`01_01 §4.2`).

### 3. Winter behaviour — inner interface tightens; outer = tree

PEEK has 5.5× the CTE of Ti, so on cooling it shrinks more → at the **inner** Ti↔PEEK interface it grips
the shaft **tighter** (good; interference increases). A *hypothetical* rigid outer Ti shell would lose
≈ 14 µm of interference at -30°C — but the frozen anchor's PEEK OD is the **wound in the tree** (compliant
wood + callus), not a Ti shell, so the old "outer Ti cold-leak" was a **baseline modelling artifact**. The
Ti↔PEEK path is not sealed, by design (⚠️ above).

### 4. Combined worst-case — unified thick-wall Lamé (−30 °C + s6-max fit)

Scripts 50/51 computed the thermal and the press-fit stress through three different formulas, so they
could not legitimately be added. Script 56 puts BOTH the mechanical H7/s6 interference **and** the
thermal-mismatch interference through ONE rigid-inner / free-outer thick-wall Lamé. Contact pressure is
linear in interference, so the two superpose exactly — the combined number is meaningful.

| Component (−30 °C) | radial interference | σ_t (bore) |
|--------------------|--------------------:|-----------:|
| Thermal-only (unified) | 10.6 µm | 6.9 MPa |
| Press-fit s6-max (unified) | 17.0 µm | 11.0 MPa |
| **Combined (−30 °C + s6-max)** | **27.6 µm** | **17.9 MPa → SF 5.6× (von Mises 4.7×)** |
| _naïve add of legacy 50 + 51_ | _—_ | _29.7 + 40 ≈ 70 → SF 1.4× (artifact)_ |

The honest combined worst case is **comfortable** (SF > 4× even on von Mises), not the alarming 1.4×. At
the hot end (+40 °C + min fit) the effective interference goes **negative** — the press-fit gaps open
(P_c → 0) — and that is by design: the path is not sealed (⚠️ above). Cache:
`cache/kinetics/unified_press_fit_lame.json`.

## Conclusions

1. **Thermal stress is not a failure mode** — the honest **combined** −30 °C + s6-max case is **SF 5.6× /
   von Mises 4.7×** (§4); thermal-only 14.6×. The former "SF 3.4× / CTE-limited" was a ≈4.3× over-stated
   denominator (**Correction C**) — **fixed at source 2026-06-22**; `01_01 §4.2` rationale corrected (wall = robust default, not stress-limited).
2. **Press-fit relaxes, not creeps** — P_c decays toward a semicrystalline floor. But the honest frozen P_c
   (0.49-3.32 → 0.32-2.16 MPa) is **far lower** than the old buggy 34.7→22.6; at MIN fit relaxed P_c ≤ sap.
3. **The Ti↔PEEK path is not sealed, by design** (`00_07` HW.34, 2026-09-18) — the fit is marginal at min fit and is not
   asked to seal; the capsule's one seal is the face O-ring at the radome joint, and the bus channel gets its own closure
   at its exit (geometry after the pogo pin P/N, `00_07` HW.9).
4. **Barbs = axial pull-out only** (annular barbs do not resist rotation — no form lock against wind is added: 01_01 §4.3 C was dropped on its wind ground, verdict 2026-10-03; the event torque is an open subject, 00_07 HW.26) — they do not seal; the retaining ring as a backup was
   removed 2026-09-18 (`00_07` HW.26 — see Summary).
5. **Winter:** inner interface tightens; the "outer interface" is the tree, not a Ti shell (artifact dropped).
6. **No mesh-FEA** for the axisymmetric stress (analytic Lamé); barb-tip stress-concentration → external commercial FEA executor (`00_07` HW.26).

## Remaining Tasks

- [ ] **Prony-series stress-relaxation fit** for PEEK 450G (Maxwell-Wiechert, measured creep data) — the
  authoritative multi-term fit replacing the interim conservative 2-term estimate: item (А) of the FEA/Prony
  request, [`lock_fea_prony_brief`](../../outreach/lock_fea_prony_brief.md) §3 (00_07 HW.26).
- [ ] **Barb-tip stress-concentration FEA** — item (В) of the same request. Channel: the external
  commercial FEA executor (⚖️ founder 2026-09-27; addressees CADFEM Ukraine ∥ Veryst — the brief's §8/§8.1). ⛔ No parallel self-own FEA:
  two executors on one number is the class `00_03 §3.6` removed; the Lamé bound here stays the calibration case.
- ⚫ **MD ion-permeation** of Ti²⁺/V³⁺ through PEEK — **won't do** (founder-ratified 2026-09-26): a function with no carrier, since the Ti↔PEEK path is wet by design; verdict, cost and weakest link in [`01_01`](../../../01_01_Coaxial_Gyroid_Topology_and_PEEK.md) (FEA-валідація, ⚫ note).
- [x] **Unified thick-wall Lamé** combining interference + thermal stress in one model ✅ 2026-06-22
  (script 56 + `lib/mechanics.py`): combined −30 °C + s6-max **SF 5.6× / von Mises 4.7×**; surfaced + **fixed at
  source** the ≈4.3× over-stated thermal denominator in `50` (**Correction C**) — 50/51/56 now share `lib/mechanics`; canon corrected.

## Cross-References

- Coaxial topology + mechanical lock → `docs/01_01 §4.3`
- Frozen dims + ΔCTE window (combined SF 5.6×) → `docs/01_01 §1` + `§4.2`
- O-ring (the radome face seal) → `docs/02_02 §3.2`/`§3.5`; Flush Mount drilling + the flange seated on the bark, its catalytic strip above it → `docs/01_04 §3.1`
- Prony-series / barb-FEA outsource boundary → `docs/00_03 §3.6` (re-grounded 2026-09-27 on an external commercial FEA executor) · `docs/00_07` HW.26
- Script → `tools/in_silico/scripts/50_thermal_stress_lame.py` + `51_…` + `56_unified_press_fit_lame.py` (core `lib/mechanics.py`) · Cache → `cache/kinetics/{thermal_stress_lame,gusak_degradation,unified_press_fit_lame}.json`
