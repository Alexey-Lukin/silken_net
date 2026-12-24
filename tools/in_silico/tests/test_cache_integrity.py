# SPDX-License-Identifier: AGPL-3.0-or-later
"""
Verify integrity of committed in-silico cache files.

Runs without conda env — uses only stdlib + json. Safe for CI.
"""
import functools
import itertools
import json
import math
import re
import sys
from pathlib import Path

import numpy as np
import pytest

REPO = Path(__file__).resolve().parents[3]
CACHE = REPO / "tools/in_silico/cache"
KINETICS = CACHE / "kinetics"
MECHANICAL = CACHE / "mechanical"
CHEMISTRY = CACHE / "chemistry"
THERMAL = CACHE / "thermal"


# ── Kinetics cache ──

ALLOY_SKUS = ("Ti-6Al-4V", "Ti-6Al-7Nb", "CP-Ti-Gr4", "beta-Ti-13Nb-13Zr", "Ta", "Ti-15Zr")


def test_gusak_degradation_multi_alloy():
    """Script 51 outputs V/Al/Nb/Zr release per candidate alloy (Stage-2 bake-off, 01_02 §2.5).
    Sanity: 4V control ≈ 1.12 µg/cm²/yr V (the in-silico baseline — order of magnitude on an unsourced D, 01_02 §2.5);
    every V-free alloy releases ~0. Nb and Zr: a channel per alloy, zero where the alloy carries none, and — their D
    being a placeholder equal to D(V) — the same release per wt% as V. CAN catch a lost channel or a channel fed by
    the wrong element's wt%; CANNOT say the placeholder D is right, which only a measured release can."""
    path = KINETICS / "gusak_degradation.json"
    if not path.exists():
        pytest.skip("gusak_degradation.json not computed")
    from lib.constants import ALLOY_PROPERTIES
    kd = json.loads(path.read_text())["kirkendall_diffusion"]
    for alloy in ALLOY_SKUS:
        assert alloy in kd, f"missing alloy {alloy}"
        assert "20" in kd[alloy] and "V_ug_cm2" in kd[alloy]["20"]
        for el in ("Nb", "Zr"):
            wt = ALLOY_PROPERTIES[alloy][f"{el}_wt"]
            assert (kd[alloy]["20"][f"{el}_ug_cm2_placeholder_D"] > 0) == (wt > 0), (alloy, el)
            v_per_wt = (kd["Ti-6Al-4V"]["20"]["V_ug_cm2"] / ALLOY_PROPERTIES["Ti-6Al-4V"]["V_wt"]
                        * ALLOY_PROPERTIES[alloy]["rho_kg_m3"] / ALLOY_PROPERTIES["Ti-6Al-4V"]["rho_kg_m3"])
            assert abs(kd[alloy]["20"][f"{el}_ug_cm2_placeholder_D"] - v_per_wt * wt) <= 1e-5 + 1e-6 * v_per_wt * wt, (alloy, el)
    assert abs(kd["Ti-6Al-4V"]["1"]["V_ug_cm2"] - 1.12) < 0.05   # control baseline preserved
    for vfree in ALLOY_SKUS[1:]:
        assert kd[vfree]["20"]["V_ug_cm2"] == 0.0, f"{vfree} should release zero V"
    assert kd["Ti-6Al-7Nb"]["20"]["Al_ug_cm2"] > 0       # 7Nb still leaks Al (its toxicity to the tree has no source in canon — 01_02 §2.5 ⊕)
    assert kd["CP-Ti-Gr4"]["20"]["Al_ug_cm2"] == 0.0     # zero-Al alloy doesn't


def test_edlc_endurance_hours_hw37():
    """Script 51 (HW.37) outputs EDLC endurance-hours life for both SKUs the canon has
    weighed (Eaton KR-5R5H474-R, KEMET FG0H474ZF — `02_01 §3` поз.3; the KEMET one is
    geometrically EXCLUDED since ⚖️ 2026-09-22, kept because this electrical equivalence
    is what let geometry decide). Sanity: confirms the
    2026-09-09 hand-calc (00_07 HW.37) — life@25°C ≈ 2.6 yr / life@10°C ≈ 7.3 yr at
    full 5.5V. Since 2026-11-07 the Eaton row is read on BOTH datasheet Life rows: the
    bound's voltage step is reproduced from those rows here, the bound is the SHORTEST
    reading at every derated point (a measured order, not a name — §When Modifying #45),
    its brute-force control never lands below the closed form, and PS-5006 Figure 1's cell
    voltage effect stays flagged inadmissible for the KR while it under-predicts row B."""
    path = KINETICS / "gusak_degradation.json"
    if not path.exists():
        pytest.skip("gusak_degradation.json not computed")
    edlc = json.loads(path.read_text())["edlc_endurance_hours"]
    for sku in ("Eaton_KR-5R5H474-R", "KEMET_FG0H474ZF"):
        assert sku in edlc, f"missing SKU {sku}"
        at_rated = edlc[sku]["at_rated_voltage"]
        assert abs(at_rated["25.0"]["life_years"] - 2.6) < 0.1
        assert abs(at_rated["10.0"]["life_years"] - 7.3) < 0.1
        for v_target, row in edlc[sku]["voltage_derating"].items():
            assert row["unsourced_0v2_part_yr"] > row["unsourced_0v4_part_yr"], (
                f"{sku}@{v_target}V: the smaller voltage step must out-live the larger one below rated voltage"
            )
    kr = edlc["Eaton_KR-5R5H474-R"]
    (h_a, t_a, v_a), (h_b, t_b, v_b) = kr["life_rows"]
    dt = kr["readings"]["two_row_bound"]["dt_double_c"]
    dv_rows = (v_a - v_b) / (math.log2(h_b / h_a) + (t_b - t_a) / dt)
    assert abs(kr["readings"]["two_row_bound"]["dv_double_v"] - dv_rows) < 1e-3, "the bound's step is not the two rows'"
    assert kr["cells_in_series"] * 1.8 == v_b, "the cell count no longer reproduces the +85 °C row"
    for block in ("voltage_derating", "ratified_vbat_ov"):
        for t, row in kr[block].items():
            if isinstance(row, dict):
                assert row["two_row_bound_yr"] == min(row.values()), f"{block} {t}: the bound is not the shortest reading"
    for c in kr["bound_control"]:
        assert c["grid_min_years"] >= c["closed_form_years"] - 0.01, f"{c}: a pair honouring both rows lives shorter"
    assert min(c["v"] for c in kr["bound_control"]) < v_b, "the control never ran below row B's voltage"
    years = kr["vbat_ov_for_service_life"]["years"]
    for t, row in kr["vbat_ov_for_service_life"].items():
        if not isinstance(row, dict):
            continue
        plateau_yr = h_b * 2.0 ** ((t_b - float(t)) / dt) / (365.25 * 24.0)   # the bound below row B's voltage
        assert (row["two_row_bound"] is None) == (plateau_yr < years), f"{t}: None must mean the plateau misses {years} yr"
        assert row["two_row_bound"] is None or row["two_row_bound"] >= v_b, f"{t}: a bound threshold below row B's voltage"
    cell = kr["ps5006_fig1"]["cell_voltage_check"]
    assert cell["admissible_with_rated_anchor"] == (cell["predicts_row_b_hours"] >= cell["row_b_rated_hours"])
    assert cell["admissible_with_rated_anchor"] is False, "the prose says Figure 1's cell effect is no reading of the KR"


def test_capsule_thermal_envelope_hw37():
    """Script 71 (HW.37): the capsule thermal envelope against the surviving EDLC's operating rating.

    Every flag and every judging clause is DERIVED from the rows, and these checks fail when one stops
    matching them (in-silico §When Modifying #5/#8): the exceedance flag and the margins, the physical
    signs the lump model must keep, Jensen on the aging average, the reference points against `51`'s
    own cache, and the verdict's «every case» sentence against every case. What they CANNOT catch is a
    wrong input bracket — absorptance, convection correlation, sky view, climate — which the cache
    declares as its own and a field reading has to settle.
    """
    path = THERMAL / "capsule_envelope.json"
    if not path.exists():
        pytest.skip("capsule_envelope.json not computed")
    d = json.loads(path.read_text())
    r_max = d["rating_c"]["edlc_operating_max"]
    r_min = d["rating_c"]["edlc_operating_min"]
    hot = d["hot_bound"]
    sens = d["hot_bound_h_c_sensitivity"]["sunlit_still_air"]
    rows = [r for by_a in hot.values() for by_k in by_a.values() for r in by_k.values()] + list(sens.values())
    # 1. The flag and every margin are the rows' own arithmetic; absorbed sun can only heat the lump.
    assert d["rating_exceeded"] == any(r["t_cap_max_c"] > r_max for r in rows)
    for r in rows:
        assert abs(r["margin_to_rating_k"] - (r_max - r["t_cap_max_c"])) <= 0.051
    for by_a in hot.values():
        for by_k in by_a.values():
            for r in by_k.values():
                assert r["t_cap_max_c"] >= r["t_air_c"] - 0.05, "the lump came out colder than air in the sun"
    # 2. Signs the model must keep: hotter with α at fixed wind, cooler with wind at fixed α, the beam
    #    never cooling the capsule, and a smaller h_c never cooling it either.
    alphas = sorted(hot["sunlit"], key=float)
    ks = sorted(hot["sunlit"][alphas[0]], key=float)
    assert ks[0] == "0.0", "the still-air BOUND is missing from the wind bracket"
    for case in ("sunlit", "shaded"):
        for k in ks:
            by_alpha = [hot[case][a][k]["t_cap_max_c"] for a in alphas]
            assert by_alpha == sorted(by_alpha), f"{case} k={k}: hotter at lower α"
        for a in alphas:
            by_wind = [hot[case][a][k]["t_cap_max_c"] for k in ks]
            assert by_wind == sorted(by_wind, reverse=True), f"{case} α={a}: hotter in wind"
    for a in alphas:
        for k in ks:
            assert hot["sunlit"][a][k]["t_cap_max_c"] >= hot["shaded"][a][k]["t_cap_max_c"]
    for a, r in sens.items():
        assert r["t_cap_max_c"] >= hot["sunlit"][a]["0.0"]["t_cap_max_c"], f"h_c × scale cooled α={a}"
    # 3. Aging: an exponential rate's effective temperature is never below the plain mean (Jensen), the
    #    radome never ages the EDLC slower than open air, and the reference points reproduce `51`.
    aging = d["aging"]
    for name, r in aging.items():
        assert r["t_eff_c"] >= r["mean_c"], f"{name}: T_eff below the mean — not a doubling-rule average"
        life = r["life_at_ratified_vbat_ov"]
        assert life["two_row_bound_yr"] == min(life.values()), f"{name}: the bound is not the shortest reading"
        if name != "air":
            assert r["t_eff_c"] >= aging["air"]["t_eff_c"], f"{name}: the radome aged the EDLC slower than air"
    own = json.loads((KINETICS / "gusak_degradation.json").read_text())[
        "edlc_endurance_hours"]["Eaton_KR-5R5H474-R"]["ratified_vbat_ov"]
    for t, ref in d["aging_reference_points_02_03"].items():
        assert set(ref) == {k for k in own[f"{float(t):.1f}"] if k.endswith("_yr")}, f"{t} °C: 71 and 51 carry different readings"
        for end in ref:
            assert abs(ref[end] - own[f"{float(t):.1f}"][end]) <= 0.051, f"{t} °C {end}: 71 and 51 disagree"
    # 4. The verdict's «every case» sentence, held to every case it summarises — on the lower bound.
    years = d["service_life_years"]
    bound = [r["life_at_ratified_vbat_ov"]["two_row_bound_yr"] for r in aging.values()]
    assert ("holds in every case on the lower bound" in d["verdict_aging"]) == (min(bound) >= years)
    assert ("fails in every case on the lower bound" in d["verdict_aging"]) == (max(bound) < years)
    # A bound threshold is a number only where some voltage at or above row B's reaches the years; elsewhere None.
    out_of_reach = [name for name, r in aging.items() if r["vbat_ov_for_service_life_v"]["two_row_bound"] is None]
    for name, r in aging.items():
        v = r["vbat_ov_for_service_life_v"]["two_row_bound"]
        plateau_yr = 2000.0 * 2.0 ** ((85.0 - r["t_eff_c_by_reading"]["two_row_bound"]) / 10.0) / (365.25 * 24.0)
        assert (v is None) == (plateau_yr < years), f"{name}: None must mean row B's plateau misses {years} yr"
        assert v is None or v >= 3.6, f"{name}: a bound threshold below row B's voltage"
    if out_of_reach:
        assert f"({', '.join(out_of_reach)})" in d["verdict_aging"], "the verdict does not name the out-of-reach cases"
    else:
        assert "no VBAT_OV holds it" not in d["verdict_aging"]
    # 5. Cold side: hours under the floor exist only if the coldest hour is under it.
    cold = d["cold_hours_below_edlc_floor"]
    assert (cold["hours"] > 0) == (cold["coldest_air_c"] < r_min)
    assert cold["days"] <= cold["hours"]




def test_gdl_breakthrough():
    """Script 57: PTFE-GDL liquid-entry pressure + O2 budget (01_04 §5.3/§5.6, HW.25).

    Sanity is DIRECTIONAL, not numeric — the exact values are pinned by test_doc_cache_sync:
    the spec must clear its own acceptance bar; the prescribed water column must be unable to
    challenge the widest specified pore (that is the finding, not an accident); and O2 transport
    must not be the bottleneck anywhere in the canon pore window.
    """
    path = KINETICS / "gdl_breakthrough.json"
    if not path.exists():
        pytest.skip("gdl_breakthrough.json not computed")
    d = json.loads(path.read_text())
    bench = d["bench_inversion"]
    assert d["worst_case_spec"]["margin_vs_acceptance_x"] > 1.0        # spec clears its own bar
    assert bench["pore_failed_by_apparatus_um"] > max(d["inputs"]["pore_spec_um"])
    assert bench["canon_prose_optimism_x"] > 1.0                       # ">15 um" was optimistic
    assert bench["pore_demanded_by_acceptance_um"] < bench["canon_prose_upper_pore_um"]
    assert min(v["margin_x"] for v in d["o2_budget"]["per_pore"].values()) > 100.0
    # a hydrophobic pore must get HARDER to wet as it narrows and as the contact angle grows
    lep = d["liquid_entry_pressure"]
    assert lep["0.2um"]["CA_110"]["pressure_Pa"] > lep["1.0um"]["CA_110"]["pressure_Pa"]
    assert lep["1.0um"]["CA_120"]["pressure_Pa"] > lep["1.0um"]["CA_110"]["pressure_Pa"]

    # The stand's positive control (gdl_rain_dew_stand §4.3 p. 4). CAN catch: a bound not equal to 4γ/(ρ·g·h) of the
    # cache's own inputs, a layer that is not the hand-set submersion, a contact-angle pore at or above the any-angle
    # bound, a punch that does not clear it, a margin or layer floor not derived from the punch. CANNOT catch: a wrong
    # punch Ø in the sheet (the doc pin ties the sheet to this mirror) or the as-cut hole differing from the tool.
    pc, inp = d["stand_positive_control"], d["inputs"]
    assert abs(pc["pressure_Pa"] - d["field_pressures_Pa"]["submersion_50mm"]) < 1e-9
    bound = 4.0 * inp["gamma_water_N_m"] / pc["pressure_Pa"] * 1e6
    assert abs(pc["aperture_passing_at_any_theta_above_um"] - bound) < 1e-9
    assert all(v < bound for v in pc["pore_held_by_theta_um"].values())
    assert pc["punch_mm"] * 1000.0 > bound and abs(pc["punch_over_bound_x"] - pc["punch_mm"] * 1000.0 / bound) < 1e-9
    floor_mm = 4.0 * inp["gamma_water_N_m"] / (inp["rho_water_kg_m3"] * inp["g_m_s2"] * pc["punch_mm"] * 1e-3) * 1e3
    assert abs(pc["punch_passes_any_layer_from_mm"] - floor_mm) < 1e-9 and floor_mm < pc["layer_m"] * 1e3
    stop = pc["pressure_Pa"] - 4.0 * inp["gamma_water_N_m"] / (pc["punch_mm"] * 1e-3)   # the cavity overpressure that halts it
    assert abs(pc["cavity_overpressure_stopping_the_punch_Pa"] - stop) < 1e-9 and 0.0 < stop < pc["pressure_Pa"]

    # The RATIFIED flood (02_02 §3.3) stands BESIDE the hand-set set, never inside it. CAN catch: the
    # flood folded into field_pressures_Pa (the headline would then be recomputed from it and move),
    # a head not equal to ρ·g·depth of the cache's own inputs, a threshold not on the Young–Laplace
    # inverse, a flood threshold that does not sit between the hand-set one and the spec floor.
    # CANNOT catch: a wrong DEPTH — 1.5 m mirrors canon, and the doc↔code value pin was refused (HW.45).
    inp = d["inputs"]
    field = d["field_pressures_Pa"]
    flood = d["ratified_flood_scenario"]
    headline = d["theta_at_which_worst_field_load_breaks_through_deg"]

    def theta_at(p_pa, pore_key):
        pore_m = float(pore_key.removesuffix("um")) * 1e-6
        return math.degrees(math.acos(-min(p_pa * pore_m / (4.0 * inp["gamma_water_N_m"]), 1.0)))

    assert flood["pressure_Pa"] > max(field.values())
    assert abs(flood["pressure_Pa"] - inp["rho_water_kg_m3"] * inp["g_m_s2"]
               * flood["immersion_depth_m"]) < 1e-6
    floor = min(inp["contact_angle_deg"])
    for pore, th_flood in flood["theta_at_which_it_breaks_through_deg"].items():
        assert abs(headline[pore] - theta_at(max(field.values()), pore)) < 1e-9   # headline = hand-set max
        assert abs(th_flood - theta_at(flood["pressure_Pa"], pore)) < 1e-9
        assert 90.0 < headline[pore] < th_flood < floor
    assert flood["spec_worst_case_head_over_flood_x"] > 1.0                  # the spec holds the flood
    assert flood["acceptance_criterion_below_flood"] is (
        d["bench_inversion"]["acceptance_column_m"] < flood["immersion_depth_m"])


def test_thermal_install_field():
    """Script 58: 2D axisymmetric thermal-install field + the orphan-cache generator (HW.6).

    Three things must hold, and each fails loudly if the model regresses:
      1. the committed thermal_penetration.json is still reproduced inside its pinned tolerance;
      2. the solver still conserves enthalpy in a closed box and still matches the independent
         1D march — an unverified solver is a claim, not a measurement;
      3. the DISCRIMINATING pair survives: the canon procedure cooks the cambium, selective deep
         heating does not. A model where both pass (or both fail) is measuring nothing.
    """
    path = REPO / "tools/in_silico/cache/mechanical/thermal_install_field.json"
    if not path.exists():
        pytest.skip("thermal_install_field.json not computed")
    d = json.loads(path.read_text())
    leg = d["legacy_cache_regeneration"]
    assert leg["reproduced"] is True
    assert abs(leg["delta_time_s"]) / 60.0 < 0.1       # the tolerance test_doc_cache_sync pins
    assert abs(leg["delta_alpha_m2s"]) * 1e6 < 0.01
    ver = d["numerical_controls"]["solver_verification"]
    assert ver["passed"] is True
    assert ver["closed_box_enthalpy_drift"] < 1e-9
    for axis in ("closed_box_enthalpy_drift", "column_2d_vs_1d_delta_C",
                 "radial_annulus_max_err_C", "two_layer_interface_max_err_C"):
        assert axis in ver, f"solver verification lost the {axis} axis"
    canon = d["scenarios"]["S1a_uniform_Ti_200C"]
    selective = d["scenarios"]["S2_anode_only_200C"]
    gate = d["thresholds_C"]["cambium_gate"]
    assert canon["cambium_peak_C"] > gate               # the finding
    assert selective["cambium_peak_C"] < gate           # ... and its control
    assert canon["thermal_wound_dia_50C_mm"] > d["geometry_mm"]["sleeve_od_wound"]
    # the PEEK break must still block the axial path it was designed to block
    assert d["scenarios"]["S1b_flange_only_200C"]["cauterisation_dwell_s"] == 0.0
    # 🔴 The whole-domain metric exists because a cambium-only one let the "surviving" variant
    # score a clean zero while cooking a wider ring. Pin BOTH halves of that lesson.
    assert canon["killed_living_dia_anywhere_mm"] >= canon["thermal_wound_dia_50C_mm"]
    assert selective["thermal_wound_dia_50C_mm"] == 0.0
    assert selective["killed_living_dia_anywhere_mm"] > 0.0
    # duration is the axis the canon inherited from the model this script supersedes: damage must
    # rise monotonically with the hold, and a short hold must exist that stays under the gate.
    holds = d["duration_sweep"]
    assert [h["hold_s"] for h in holds] == sorted(h["hold_s"] for h in holds)
    peaks = [h["cambium_peak_C"] for h in holds]
    assert peaks == sorted(peaks), "cambium damage must grow with hold length"
    assert any(h["cambium_peak_C"] < gate and h["cauterisation_dwell_s"] > 0 for h in holds), \
        "the constructive half of the finding — a hold that coagulates and spares — is gone"


def test_bus_mechanical_liner_axial_thermal():
    """Script 55 (HW.34): the liner's axial thermal term stays tied to the geometry it claims.

    ⛔ This docstring used to say the axial term «must stay the LARGER of the two» — which is what the
    body's own comment retracts two lines down as a comparison of reference LENGTHS dressed as a
    mechanical finding. The docstring outlived the assertion it described, which is the same class the
    block below pins: a file disagreeing with itself while every individual sentence reads fine.
    What is checkable is that the length is the RATIFIED one (channel + protrusion, ⚖️ 2026-09-12) and
    that the ΔT sweep keeps its points.
    """
    path = MECHANICAL / "bus_mechanical.json"
    if not path.exists():
        pytest.skip("bus_mechanical.json not computed")
    ax = json.loads(path.read_text())["clearance_regime"]["axial_thermal"]
    by_dt = ax["differential_axial_um_by_dT_K"]
    assert ax["alpha_peek_1K"] > ax["alpha_ti_1K"], "PEEK must be the faster-expanding half"
    # ⛔ Two assertions stood here and both were vacuous (2026-09-12, adversarial review): the ΔT
    #    linearity is true BY CONSTRUCTION of the dict comprehension, and «axial > radial» reduces
    #    to `17 > 1.30`, i.e. it compares two reference LENGTHS while both terms carry the SAME
    #    strain. That second one was worse than useless — it dressed a unit ratio as a mechanical
    #    finding. What is checkable is that the two terms stay tied to the geometry they claim.
    assert ax["liner_length_mm"] > 0.0
    assert set(by_dt) == {"20", "40", "60", "80"}, "the ΔT sweep lost or gained a point"
    # ⛔ The axial ⚖️ was RATIFIED 2026-09-12 (01_01 §1.4) and this key called itself an assumption
    #    for hours afterwards, feeding canon a length that excluded the ratified protrusion. A flag
    #    that says «assumed» about a settled dimension is worse than no flag: it tells the reader the
    #    number is soft when it is the spec.
    assert ax["liner_length_is_ratified"] is True
    assert "protrusion" in ax["liner_length_provenance"], "the length stopped citing the CEM field"


def test_bus_mechanical_sf_ranges_are_outward_of_the_raw_ratios():
    """The SF ranges over the alloys are the raw ends rounded OUTWARD to 0.01 — the least down, the greatest up
    (in-silico §When Modifying #43). CAN catch: a generator turned back to round-to-nearest (four of the eight ends
    differ on the shipped inputs), or a range that leaves a raw ratio outside. CANNOT catch: a wrong raw ratio."""
    import math

    path = MECHANICAL / "bus_mechanical.json"
    if not path.exists():
        pytest.skip("bus_mechanical.json not computed")
    branches = json.loads(path.read_text())["fabrication_branches"]
    nearest_differs = 0
    for name, b in branches.items():
        for kind in ("unsupported", "supported"):
            lo, hi = b[f"sf_{kind}_range"]
            raw_lo, raw_hi = b[f"sf_{kind}_range_raw"]
            assert lo == math.floor(raw_lo * 100 + 1e-9) / 100, (name, kind, lo, raw_lo)
            assert hi == math.ceil(round(raw_hi * 100, 9)) / 100, (name, kind, hi, raw_hi)
            assert lo <= raw_lo <= raw_hi <= hi, (name, kind)
            nearest_differs += (round(raw_lo, 2) != lo) + (round(raw_hi, 2) != hi)
    assert nearest_differs > 0, "no end separates outward from nearest on these inputs — the control above is blind"


def test_bus_mechanical_interference_window():
    """Script 55 (HW.34): the liner↔wire fit is BOUNDED, and its two vendor inputs stay ABSENT.

    The 2026-09-11 direction verdict asserts the tube is tight on the wire; every stiffness bound and
    the whole wear axis inherit that sentence, and no interference existed anywhere in the tree until
    this block. Its honesty condition is the same as the weld seam's: nobody may quietly type a
    tolerance into a sentinel and let the corpus read it as measured.
    """
    path = MECHANICAL / "bus_mechanical.json"
    if not path.exists():
        pytest.skip("bus_mechanical.json not computed")
    iw = json.loads(path.read_text())["interference_window"]
    # 1. Honesty: both vendor bands absent, and µ declared a sweep rather than a value.
    vendor = iw["vendor_inputs_measured"]
    assert vendor["liner_bore_tolerance_um"] is None, "a tube tolerance was typed in — NOT MEASURED"
    assert vendor["wire_od_tolerance_um"] is None, "a wire tolerance was typed in — NOT MEASURED"
    assert iw["axial_friction_lock"]["mu_is_swept_not_measured"] is True
    # 2. The window must be a window. A non-positive one would mean the geometry admits no fit at
    #    all, which is a finding — not something to report as a budget.
    assert iw["window_radial_um"] > 0.0
    assert iw["floor"]["radial_um"] < iw["ceiling"]["radial_um"]
    # 3. The free-outer premise of the Lamé model, CHECKED rather than assumed: the tube's OD grows
    #    under the fit, and if that growth ever closed the channel play the whole model would be the
    #    wrong one (a contained cylinder, not a free-outer sleeve).
    #    ⚠️ Honest about when this can fire (adversarial read 2026-09-18): on the BORE-carried rows the play
    #    never falls below play_zero (k < 1), so those rows cannot red it; the WIRE-carried rows can — they are
    #    the ones where the growth is not paid back — and they are why this assertion is not vacuous.
    play = iw["od_growth_eats_channel_play"]
    rows = play["rows"]
    assert rows, "the play coupling lost its rows"
    assert all(r["outer_surface_still_free"] for r in rows), \
        "OD growth closed the channel play — free-outer Lamé no longer describes this pair"
    assert all(r["channel_radial_play_um"] > 0.0 for r in rows)
    # 3a. BOTH attributions of the interference are published, and they bracket the zero-interference play
    #     the way the physics says: k in (0, 1); the bore-carried ceiling ABOVE play_zero, the wire-carried
    #     ceiling BELOW it; the published range is the rows' own extremes. Dropping the wire rows (the
    #     one-sided reading that shipped first) or flipping a sign reds here.
    k = play["k_od_growth_per_interference"]
    assert 0.0 < k < 1.0, f"k = {k}: a free-outer sleeve pays back less than all of a bore-carried interference"
    by_at = {r["at"]: r["channel_radial_play_um"] for r in rows}
    assert {"ceiling", "ceiling (wire carries)", "floor (wire carries)"} <= set(by_at), \
        "one attribution of the interference is missing — the play is set mostly by the WIRE"
    p0 = play["nominal_radial_play_um"]
    assert by_at["ceiling"] > p0 > by_at["ceiling (wire carries)"], \
        "the two attributions must bracket play_zero at the window ceiling"
    assert play["play_range_radial_um"] == [min(by_at.values()), max(by_at.values())]
    # 4. 🔴 The headline — and this REPLACED a tautology (adversarial review 2026-09-12). It used to
    #    read `nominal_fit_is_zero_interference is True`, computed as `abs(x - x) < 1e-9` from a
    #    constant defined AS the rod diameter: identically true, unfalsifiable from the model side,
    #    i.e. the repo's own «приклад, що не може ВПАСТИ». What is checkable is the honesty of the
    #    INPUT: the tube's bore nominal is specified NOWHERE (canon freezes the wall and says the
    #    supplier holds ID/OD), so the sentinel must stay absent and the window must declare itself
    #    computed at an assumption. Typing a bore nominal in flips both and reds this.
    # ⚖️ 2026-09-18 (00_07 HW.34) the nominal was RATIFIED — bore = wire − 11.41 µm, wall 0.15, fitted hot —
    #    so the honesty condition flips: the sentinel must now carry exactly the ratified value, and that
    #    value must land INSIDE the window the block recomputes at that very bore. Reverting to None, or a
    #    typed bore whose interference falls outside [floor, ceiling], reds this.
    wire = iw["pair_mm"]["wire_dia"]
    assert iw["bore_nominal_specified_mm"] == pytest.approx(wire - 11.41e-3, abs=1e-9), \
        "the bore nominal is not the ratified wire − 11.41 µm"
    assert iw["bore_nominal_is_assumed"] is False
    nominal_radial_um = (wire - iw["bore_nominal_specified_mm"]) * 1e3 / 2.0
    assert iw["floor"]["radial_um"] <= nominal_radial_um <= iw["ceiling"]["radial_um"], \
        "the ratified nominal interference sits outside the window recomputed at its own bore"
    # ⚠️ The next line is an ARITHMETIC-CONSISTENCY check between two cache keys computed from the same
    #    variables — it cannot catch a modelling error, only a mis-wired key (adversarial read 2026-09-18).
    assert iw["nominal_vs_window_centre_diametral_um"] == pytest.approx(
        2.0 * nominal_radial_um - iw["required_nominal_offset_diametral_um"], abs=0.01)


def test_gusak_press_fit_flags_follow_their_own_numbers():
    """Script 51 (HW.3): each temperature row judges TWO mechanisms, and each flag must follow its number.

    ⛔ A single `safe` judged the hoop stress at the band MAX only, so +40 °C read «safe» while the band
    MIN had already opened to a clearance. The flags are split; this pins that neither can drift off the
    quantity it is computed from, and that the single flag does not come back.
    """
    path = KINETICS / "gusak_degradation.json"
    if not path.exists():
        pytest.skip("gusak_degradation.json not computed")
    rows = json.loads(path.read_text())["press_fit_H7s6"]
    for t, r in rows.items():
        assert "safe" not in r, f"{t} °C: a single `safe` flag is back — it hides one mechanism"
        assert r["interference_retained_at_band_min"] == (r["eff_min_um"] > 0), t


# The insulation branch the ⚖️ 2026-09-11 verdict ratified. Named once: the assertions below
# are about THAT branch, not about whichever row happens to be first.
SHIPPED_INSULATION = "PEEK liner 0.15 mm"


def test_bus_mechanical_weld_seam():
    """Script 55 (HW.34): the seam at the root is NOT priced — and the cache says so in every carrier.

    Until 2026-09-14 the block inverted SF_seam = k·SF_wire on ONE fully-reversed stress that no equilibrium
    configuration produces (a free cantilever whose length was a free-shape crossing station) and reported a
    break-even k. The equilibrium gives the root two regimes — a capped fully-reversed drag on a coaxial
    channel, a static MEAN plus the drag under a channel offset — and the model has no mean-stress
    correction. So the honesty condition is DOUBLE: the vendor input stays absent AND no break-even k is
    manufactured in its place. What is pinned is the shape of the inputs a seam acceptance needs (amplitude
    and mean at the root per regime and geometry), their agreement with the regime block, and that the
    regime block's quantifiers follow their own per-µ rows.
    """
    path = MECHANICAL / "bus_mechanical.json"
    if not path.exists():
        pytest.skip("bus_mechanical.json not computed")
    d = json.loads(path.read_text())
    seam, fm, cr = d["weld_seam"], d["fatigue_model"], d["clearance_regime"]
    # 1. Both absences, each with its own flag. ⛔ A typed k reds the first; a re-derived break-even k — the
    #    2026-09-12 shape — reds the second, because its ground (one fully-reversed stress at the root) is gone.
    assert seam["knockdown_k_measured"] is None, "a knockdown was typed in — it is NOT MEASURED"
    assert seam["break_even_k"] is None, "a break-even k came back — the root has two regimes, not one stress"
    assert fm["weld_seam_break_even_k_derived"] is False
    assert fm["weld_seam_geometry_modelled"] is False
    assert fm["weld_seam_sensitivity_modelled"] is True
    assert fm["mean_stress_correction_modelled"] is False
    assert "mean" in seam["break_even_k_not_derived_because"], "the reason stopped naming the mean stress"
    for key in ("per_alloy", "binding_candidate", "span", "span_provenance"):
        assert key not in seam, f"the drift-picture seam bound is back under `{key}`"
    # 2. The inputs a seam acceptance needs: one row per geometry, coaxial mean zero, and the coaxial amplitude
    #    EQUAL to the regime block's cap at the worst swept µ — one quantity, two owners, and they must agree.
    rl = seam["root_section_loading"]
    assert [r["geometry"] for r in rl] == [g["label"] for g in cr["geometries"]]
    for r in rl:
        regime = next(b for b in cr["branches"] if b["geometry"] == r["geometry"] and b["play_side"] == "channel")
        worst = str(max(float(m) for m in regime["by_mu"]))
        assert r["coaxial"]["mean_MPa"] == 0.0
        # 🔴 The coaxial amplitude is a BRACKET with signed ends: the rigid-wall figure is the LOWER end (a
        #    compliant wall raises the root moment), the Ti-bore stop / free cantilever the upper. A single
        #    `amplitude_MPa` — the 2026-09-14 morning shape, read downstream as «≤ 8.04» — is refused.
        assert "amplitude_MPa" not in r["coaxial"], "a single coaxial amplitude is back — the bracket lost its sign"
        assert r["coaxial"]["amplitude_MPa_lower_rigid_wall"] == regime["by_mu"][worst]["sigma_root_MPa_bonded"], r["geometry"]
        assert r["coaxial"]["amplitude_MPa_upper_end"] == regime["by_mu"][worst]["sigma_root_MPa_upper_end"], r["geometry"]
        assert r["coaxial"]["amplitude_MPa_upper_end"] >= r["coaxial"]["amplitude_MPa_lower_rigid_wall"]
        assert r["coaxial"]["bound"].startswith("the rigid-wall figure is the LOWER end")
        assert r["offset"]["mean_MPa_per_um_past_play"] > 0.0
        assert r["offset"]["amplitude_MPa_max_over_swept_offsets"] == max(a["amplitude_MPa"] for a in r["offset"]["by_offset"])
        assert r["offset"]["bound"].startswith("rigid-wall figures: the static mean is an UPPER bound")
        assert r["peak_moment_at_root_in_every_solve"] is True
    # 3. The regime block: the QUANTIFIER is derived from the per-µ rows, the station is the exit when touched
    #    down, the mouth is never reached coaxially, and every row carries the SIGN of its rigid-wall figure with
    #    an upper end inside [rigid wall, free cantilever]. ⛔ «free cantilever (never reaches the wall)» once
    #    stood on branches that touched on three of four µ, because an else-branch read «not every µ» as «no µ».
    n_mu = len(cr["branches"][0]["by_mu"])
    for br in cr["branches"]:
        touch = [mu for mu, v in br["by_mu"].items() if v["touches_down"]]
        assert [str(m) for m in br["touches_down_on_mus"]] == touch, br["branch"]
        assert br["touches_down_on_every_mu"] == (len(touch) == n_mu), br["branch"]
        assert br["regime"].startswith("touches down at the EXIT on every") == br["touches_down_on_every_mu"], br["branch"]
        assert br["regime"].startswith("free cantilever on every") == (not touch), br["branch"]
        assert br["mouth_reached_on_any_mu"] is False
        assert br["coaxial_root_bound"].startswith("LOWER end"), br["branch"]
        for v in br["by_mu"].values():
            assert v["contact_station_mm"] in (None, br["contact_station_when_touched_down_mm"])
            assert (v["contact_station_mm"] is not None) == v["touches_down"]
            assert abs(v["deflection_at_mouth_um"]) < br["radial_play_mm"] * 1e3, "the mouth was reached coaxially"
            # raw since the #6 pass (00_07 HW.43): the script's own bound, not a display-rounding slack
            assert v["sigma_root_MPa_bonded"] <= v["sigma_root_MPa_upper_end"] <= v["sigma_root_MPa_free_cantilever"] * 1.0001, br["branch"]
            assert v["upper_end_is"].startswith(("Ti-bore stop", "free cantilever"))
    shipped = [b for b in cr["branches"] if b["play_side"] == "channel"]
    assert cr["shipped_exit_contact_forced_on_every_mu_and_geometry"] == all(b["touches_down_on_every_mu"] for b in shipped)
    for g in cr["by_geometry"]:
        rows = [b for b in cr["branches"] if b["geometry"] == g["geometry"]]
        assert g["forced_on_every_mu_branches"] == [b["branch"] for b in rows if b["touches_down_on_every_mu"]]
        assert g["free_on_every_mu_branches"] == [b["branch"] for b in rows if not b["touches_down_on_mus"]]
    assert SHIPPED_INSULATION in cr["by_geometry"][0]["forced_on_every_mu_branches"]
    # 4. The §2 supported column against the BRACKET: the sign of the rigid-wall comparison and the column's
    #    position in [rigid, upper] are derived from the numbers, never typed; the bracket's lower end IS the
    #    rigid-wall figure and its upper end is not below it.
    sc = cr["supported_column_vs_equilibrium"]
    assert sc["coaxial_cap_bound"].startswith("LOWER")
    assert sc["coaxial_sign"].startswith("against a RIGID wall the column OVERSTATES") == all(g["column_over_cap_nominal"] > 1.0 for g in sc["by_geometry"])
    assert {g["geometry"] for g in sc["by_geometry"]} == {g["label"] for g in cr["geometries"]}
    col = sc["supported_column_sigma_MPa"]

    def position(x, lo, hi):
        return "below the rigid-wall end" if x < lo else ("inside the bracket" if x <= hi else "above the upper end")
    for g in sc["by_geometry"]:
        lo_n, hi_n = g["bracket_MPa_nominal_mu"]
        lo_w, hi_w = g["bracket_MPa_worst_mu"]
        assert lo_n == lo_w == g["coaxial_cap_MPa_bonded"] and hi_n >= lo_n and hi_w >= lo_w, g["geometry"]
        assert g["column_position_nominal_mu"] == position(col["nominal_mu"], lo_n, hi_n), g["geometry"]
        assert g["column_position_worst_mu"] == position(col["worst_mu"], lo_w, hi_w), g["geometry"]
        assert g["binding_alloy_sf_shipped_at_upper_end"] <= g["binding_alloy_sf_shipped_at_rigid_end"]
    # 5. Edge bearing: every branch × geometry; at the reference excess the mouth is the ONLY contact; coaxially
    #    it is never reached; the protrusion floor is NOT typed (its two terms are unmeasured) while the ratified
    #    value is carried from the CEM; the exit contact names no radius.
    edge = cr["edge_bearing"]
    assert {(r["geometry"], r["branch"]) for r in edge["rows"]} == {(b["geometry"], b["branch"]) for b in cr["branches"]}
    for row in edge["rows"]:
        assert row["at_reference"]["contacts"], row["branch"]
        assert all(abs(z["station_mm"] - row["mouth_mm"]) < 1e-9 for z in row["at_reference"]["contacts"]), row["branch"]
        assert row["coaxial_regime_reaches_mouth"] is False
        assert 0.0 < row["at_reference"]["approach_angle_deg"] < 1.0 <= row["lead_in_chamfer_deg"][0]
    ls = edge["liner_start"]
    assert ls["min_protrusion_from_geometry_mm"] is None, "a protrusion floor was typed — its terms are unmeasured"
    assert ls["ratified_protrusion_mm"] == d["assembly_clearance"]["frozen_dims_mm"]["liner_protrusion"]
    for x in edge["exit_contact"]:
        assert x["exit_radius_specified_mm"] is None
        assert x["reaction_N_over_swept_mu_upper_rigid_wall"][0] < x["reaction_N_over_swept_mu_upper_rigid_wall"][1]
        assert x["reaction_bound"].startswith("UPPER")
    # 6. Both markers are OUR OWN numbers, so they must still match the model they came from.
    markers = {m["label"]: m["k"] for m in seam["markers"]}
    assert fm["as_printed_derate"] in markers.values()
    assert fm["wrought_derate"] in markers.values()


def test_bus_mechanical_endurance_ratio_band():
    """Script 55 (HW.34): the fatigue ratio is swept, and the sweep stays what it can honestly be.

    `ENDURANCE_OVER_YIELD` is a band whose midpoint was the only point entering the model, while
    every SF scales linearly with it. Since 2026-09-14 the sweep covers the §2 free-cantilever column
    only — the seam column it carried was priced on the retired drift-picture stress, and no seam k
    exists to sweep — so the pin is that the seam column does NOT come back, beside the bracket.
    """
    path = MECHANICAL / "bus_mechanical.json"
    if not path.exists():
        pytest.skip("bus_mechanical.json not computed")
    d = json.loads(path.read_text())
    band = d["endurance_ratio_band"]
    # 1. The band stays declared-unmeasured and must actually BRACKET the point the model runs at —
    #    a sweep sitting entirely to one side of the operating value is not a sensitivity.
    assert band["band_is_measured"] is False
    assert min(band["band"]) <= band["model_runs_at"] <= max(band["band"])
    assert {r["endurance_over_yield"] for r in band["rows"]} == set(band["band"])
    # 2. No seam column: a break-even k has no ground since the root stopped being one fully-reversed stress.
    for r in band["rows"]:
        assert "seam_break_even_k_worst_corner" not in r, "the seam column is back — it stood on the drift picture"
    assert "our_marker_covers_seam_is_invariant" not in band
    # 3. Monotonicity with a KNOWN sign: the binding SF rises with the ratio.
    ordered = sorted(band["rows"], key=lambda r: r["endurance_over_yield"])
    sfs = [r["binding_sf_unsupported"] for r in ordered]
    assert sfs == sorted(sfs), "the binding SF stopped rising with the fatigue ratio"
    # 4. The invariance flag DERIVED from the rows, never typed — that is the block's whole output.
    assert band["bare_infinite_life_for_all_is_invariant"] == \
        (len({r["unsupported_infinite_life_for_all"] for r in band["rows"]}) == 1)


def test_bus_mechanical_wear_budget():
    """Script 55 (HW.34): the ground the liner STANDS on is bounded at the EQUILIBRIUM stations.

    ⚖️ 2026-09-11 made WEAR the liner's ground; since 2026-09-14 the station is the contact solver's — the
    exit under coaxial drag, the mouth under a channel offset — instead of a prop scanned along a free-shape
    crossing. The honesty condition is the same as the weld seam's and the fit's: nobody may quietly type a
    wear rate, nor a cycle count, and let the corpus read either as measured. What the equilibrium adds is a
    sign the old block could not carry: the touched-down shape does not rotate with the drag, so the coaxial
    sliding is a CEILING and the rigid-kinematics sliding is zero — pinned so the ceiling cannot be quoted as
    a kinematic result.
    """
    path = MECHANICAL / "bus_mechanical.json"
    if not path.exists():
        pytest.skip("bus_mechanical.json not computed")
    d = json.loads(path.read_text())
    w = d["wear_budget"]
    geos = {g["label"]: g for g in d["clearance_regime"]["geometries"]}
    # 1. Honesty on BOTH unmeasured inputs. The rate is the obvious one; the cycle count is the one
    #    that could be faked without looking like a fake, so it must still name its source file.
    assert w["specific_wear_rate_measured"] is None, "a wear rate was typed in — it is NOT MEASURED"
    assert w["duty_source"] and w["duty_source"].endswith("wind_duty_cycle.json"), \
        "the cycle count stopped citing script 62's cache and is now a literal"
    assert len(w["duty_anchors"]) >= 2, "the duty collapsed to a single number — it is a bracket"
    # 2. The flow pressure is SWEPT, and the headline area must be the TIGHTEST of the sweep.
    assert len(w["contact_constraint_factors_swept"]) >= 2
    contact = [r for r in w["rows"] if r["contact"]]
    assert contact, "every branch lost contact — the wear axis has nothing to price"
    for r in contact:
        by_factor = r["area_by_constraint_factor_mm2"]
        assert r["area_material_bound_mm2"] == min(by_factor.values())
        assert 0.0 < r["area_material_bound_mm2"] <= r["area_projected_full_run_mm2"]
        for p in r["by_duty_anchor"]:
            assert 0.0 < p["k_rigid_wall_figure_edge_mm3_per_Nm"] < p["k_rigid_wall_figure_conformal_mm3_per_Nm"]
    # 3. The stations are the equilibrium's, and the coaxial rows carry a sliding BRACKET with signed ends: a zero
    #    rigid-kinematics sliding, the rigid-wall rotation demoted to a figure (it happens out of contact), and a
    #    positive in-contact sliding at the upper end — with the BOUND priced on the upper end. ⛔ A row that calls
    #    the rigid rotation a ceiling again (`slip_ceiling_per_cycle_um`) is refused: quoted without its sign it read
    #    as an upper bound for an afternoon while a compliant contact can slide six times more.
    coax = [r for r in contact if r["regime"] == "coaxial"]
    assert coax
    for r in coax:
        assert r["station_mm"] == geos[r["geometry"]]["pad_mm"], f"{r['geometry']}/{r['branch']}: coaxial station is not the exit"
        assert "slip_ceiling_per_cycle_um" not in r, "the rigid-wall rotation is called a ceiling again"
        assert r["sliding_in_contact_um_rigid_kinematics"] == 0.0
        assert r["out_of_contact_rotation_per_cycle_um_rigid_wall"] > 0.0
        assert r["sliding_in_contact_per_cycle_um_upper"] > 0.0
        assert r["reaction_bound"].startswith("UPPER")
        for p in r["by_duty_anchor"]:
            assert 0.0 < p["k_bound_edge_mm3_per_Nm"] < p["k_bound_conformal_mm3_per_Nm"]
    # The RIGID-wall figure's tight end is µ-invariant per (geometry, branch) — the reaction cancels and the
    # touched-down slope does not depend on the drag; the BOUND's tight end may fall with µ but never rise,
    # because the in-contact sliding at the upper end grows with the drag until the Ti-bore stop saturates it.
    for key in {(r["geometry"], r["branch"]) for r in coax}:
        rows_k = sorted((r for r in coax if (r["geometry"], r["branch"]) == key), key=lambda r: r["mu"])
        rigid = {round(min(p["k_rigid_wall_figure_edge_mm3_per_Nm"] for p in r["by_duty_anchor"]), 15) for r in rows_k}
        assert len(rigid) == 1, f"{key}: the rigid-wall tight end depends on µ — the reaction or the slope crept back in"
        bounds = [min(p["k_bound_edge_mm3_per_Nm"] for p in r["by_duty_anchor"]) for r in rows_k]
        assert all(b >= a * (1 - 1e-9) for a, b in itertools.pairwise(bounds)) or \
            all(a >= b * (1 - 1e-9) for a, b in itertools.pairwise(bounds)), f"{key}: the bound's tight end is not monotone in µ"
    offset = [r for r in contact if r["regime"] == "offset"]
    assert offset, "the offset regime lost its rows"
    for r in offset:
        assert r["station_mm"] == geos[r["geometry"]]["gap_mm"], f"{r['geometry']}: offset station is not the mouth"
        assert r["mouth_loaded_through_the_cycle"] == (min(r["mouth_reaction_N"].values()) > 0.0)
        assert r["reaction_N_upper_rigid_wall"] == max(r["mouth_reaction_N"].values())
        assert r["bound_note"].startswith("rigid-wall FIGURES")
    # 4. 🔴 The SUBSTANTIVE claim canon leaned on — «a thinner wall demands a stricter rate» — holds on the
    #    RIGID-wall figures and NOT on the bounds (the in-contact sliding scales with the polymer's own wall),
    #    and the cache must say so with flags DERIVED from its own rows, never typed.
    by_key = {(r["geometry"], r["branch"], r["mu"]): r for r in coax}
    assert any(b == SHIPPED_INSULATION for _, b, _ in by_key), "the shipped liner branch is absent from the wear table"
    stricter_rigid, stricter_bound = [], []
    for (geo, branch, mu), row in by_key.items():
        peer = by_key.get((geo, SHIPPED_INSULATION, mu))
        if peer is None or branch == SHIPPED_INSULATION or row["wall_allowance_mm"] >= peer["wall_allowance_mm"]:
            continue
        stricter_rigid.append(min(p["k_rigid_wall_figure_edge_mm3_per_Nm"] for p in row["by_duty_anchor"])
                              < min(p["k_rigid_wall_figure_edge_mm3_per_Nm"] for p in peer["by_duty_anchor"]))
        stricter_bound.append(min(p["k_bound_edge_mm3_per_Nm"] for p in row["by_duty_anchor"])
                              < min(p["k_bound_edge_mm3_per_Nm"] for p in peer["by_duty_anchor"]))
    disc = w["branch_discrimination"]
    assert disc["films_stricter_on_rigid_wall_figures"] == (bool(stricter_rigid) and all(stricter_rigid))
    assert disc["films_stricter_on_bounds"] == (bool(stricter_bound) and all(stricter_bound))
    assert disc["films_stricter_on_bounds_anywhere"] == any(stricter_bound)
    assert all(stricter_rigid), "a thinner wall no longer demands a stricter rate on the rigid-wall figures"
    # 5. The second driver is priced so «sway dominates» stays a measurement.
    thermal_max = max(t["sliding_distance_m"] for t in w["thermal_driver"]["rows"])
    sway_max = max(p.get("sliding_distance_m_upper", p.get("sliding_distance_m", 0.0)) for r in contact for p in r["by_duty_anchor"])
    assert w["thermal_driver"]["cycles_per_year_is_swept"] is True
    assert thermal_max * 100.0 < sway_max, "the thermal driver stopped being negligible — re-read §7"
    # 6. The binding row is the SHIPPED branch's worst corner on the BOUND: the tight end ties across the
    #    coaxial µ rows once the Ti-bore stop saturates the sliding (compared at six significant figures — the
    #    rows differ at the 1e-10 level through the solve, and a raw min once picked the row by that noise), and
    #    the tie is broken by the worn-in end (the largest reaction), never by list order.
    assert w["binding"]["branch"] == SHIPPED_INSULATION and w["binding"]["regime"] == "coaxial"
    shipped_rows = [r for r in coax if r["branch"] == SHIPPED_INSULATION]
    expected = min(shipped_rows, key=lambda r: (float(f"{min(p['k_bound_edge_mm3_per_Nm'] for p in r['by_duty_anchor']):.6e}"),
                                               min(p["k_bound_conformal_mm3_per_Nm"] for p in r["by_duty_anchor"])))
    assert (w["binding"]["geometry"], w["binding"]["mu"]) == (expected["geometry"], expected["mu"])










def test_bus_contact_equilibrium():
    """Script 68 (HW.34 / HW.23): the bus rod in the cathode channel as a contact problem.

    Sanity is STRUCTURAL — the quoted table is pinned by test_doc_cache_sync. What must hold:
      1. under coaxial drag the shipped liner meets the wall ONLY at its geometry's pad plane, on every µ and play;
      2. the liner caps the root below every conformal film on the same geometry (the ratio the tracker quotes);
      3. an offset inside the play bends nothing, and past it the static root stress rises monotonically;
      4. the offset secant falls as the unsupported gap grows — the shipped geometry (whole shank inserted, the
         shortest gap, HW.26 G1) prices it above the lock window's shallow end;
      5. a tilt the play can take up about its pivot bends nothing;
      6. the peak-moment section is READ per solve, its exceptions listed, and the tilt rows carry the station;
      7. scripts 55 and 68 — one solver, two caches — agree on the coaxial cap (one quantity, two owners).
    """
    path = MECHANICAL / "bus_contact_equilibrium.json"
    if not path.exists():
        pytest.skip("bus_contact_equilibrium.json not computed")
    d = json.loads(path.read_text(encoding="utf-8"))
    pad = {g["label"]: round(g["pad_mm"], 2) for g in d["inputs"]["geometries"]}
    inp = d["inputs"]
    i_rod = math.pi / 64.0 * (inp["rod_dia_mm"] * 1e-3) ** 4
    for row in d["drag_coaxial"]:
        # 🔴 Every drag row carries the SIGN of its rigid-wall figure and an upper end that stays inside
        #    [rigid wall, free cantilever F·L·c/I] — the free end is recomputed here from the inputs, not read.
        assert row["coaxial_cap_bound"].startswith("LOWER end"), f"{row['geometry']}/{row['branch']}"
        for mu, v in row["by_mu"].items():
            free = float(mu) * inp["pogo_force_N"] * (pad[row["geometry"]] * 1e-3) * (inp["rod_dia_mm"] * 0.5e-3) / i_rod / 1e6
            assert v["sigma_root_MPa_bonded"] <= v["sigma_root_MPa_upper_end"] <= free + 0.01, f"{row['geometry']}/{row['branch']}/µ={mu}"
        if row["branch"].startswith("PEEK liner"):
            for mu, v in row["by_mu"].items():
                assert [z["station_mm"] for z in v["contacts_bonded"]] == [pad[row["geometry"]]], f"{row['geometry']}/{row['play']}/µ={mu}"
    for geo in pad:
        liner = [r for r in d["drag_coaxial"] if r["geometry"] == geo and r["branch"].startswith("PEEK liner")]
        films = [r for r in d["drag_coaxial"] if r["geometry"] == geo and not r["branch"].startswith("PEEK liner")]
        for mu in ("0.2", "0.3", "0.4", "0.5"):
            assert max(r["by_mu"][mu]["sigma_root_MPa_bonded"] for r in liner) < min(r["by_mu"][mu]["sigma_root_MPa_bonded"] for r in films), f"{geo} µ={mu}"
    for o in d["offset_static_shipped_branch"]:
        inside = [p_ for p_ in o["by_offset"] if p_["offset_um"] <= o["radial_play_um"]]
        past = [p_["sigma_root_MPa"] for p_ in o["by_offset"] if p_["offset_um"] > o["radial_play_um"]]
        assert all(p_["sigma_root_MPa"] == 0.0 and not p_["contacts"] for p_ in inside), f"{o['geometry']}/{o['play']}"
        assert past == sorted(past) and past[0] < past[-1], f"{o['geometry']}/{o['play']}: not monotone"
    secant = {o["geometry"]: o["secant_MPa_per_um"] for o in d["offset_static_shipped_branch"] if o["play"] == "zero interference"}
    by_gap = [secant[g["label"]] for g in sorted(d["inputs"]["geometries"], key=lambda g: g["gap_mm"])]
    assert len(by_gap) >= 2 and by_gap == sorted(by_gap, reverse=True) and by_gap[0] > by_gap[-1], secant
    for t in d["tilt_static_shipped_branch"]:
        for row in t["by_tilt"]:
            if row["tilt_mrad"] <= t["tilt_taken_up_by_play_mrad"]:
                assert row["sigma_root_MPa"] == 0.0, f"{t['geometry']}/{t['pivot']} {row['tilt_mrad']} mrad"
    # 6. ⛔ «in every configuration computed here the root is the peak-moment section» was PROSE in this cache
    #    and false for two lock-window classes; read from the moment field it is a flag plus a list, and every
    #    tilt row whose peak left the root must appear in that list (and vice versa).
    peak = d["peak_moment_section"]
    assert peak["root_is_peak_in_every_drag_offset_and_reversing_row"] is True
    assert set(peak["rows_where_the_peak_leaves_the_root"]) == {"tilt", "pad_moment"}
    listed = {(p["geometry"], p["peak_moment_station_mm"]) for p in peak["rows_where_the_peak_leaves_the_root"]["tilt"]}
    from_rows = {(t["geometry"], row["peak_moment_station_mm"]) for t in d["tilt_static_shipped_branch"]
                 for row in t["by_tilt"] if row["peak_moment_station_mm"] != 0.0}
    assert listed == from_rows, "the tilt exceptions and the tilt rows disagree about where the peak sits"
    # 7. One solver, two caches: the coaxial cap script 55 writes must equal the one this script writes.
    side = d["script55_side_by_side"]
    assert side["caps_agree"] is True and side["upper_ends_agree"] is True
    # both scripts cache the root sigmas raw (00_07 HW.43 — 68 since 2026-11-05, 55 since its #6 pass): one solver on one
    # set of inputs reproduces the float, so the two owners of the bracket ends agree to 1e-9 relative (bit for bit on
    # one machine; a few ULPs if one script is re-run on another platform) — never to a display (§When Modifying #6)
    def agree(a, b):
        return a.keys() == b.keys() and all(abs(a[k] - b[k]) <= 1e-9 * abs(b[k]) for k in b)
    assert agree(side["script55_coaxial_cap_MPa_at_worst_mu_bonded"], side["equilibrium_coaxial_cap_MPa_at_worst_mu_bonded"])
    assert agree(side["script55_upper_end_MPa_at_worst_mu"], side["equilibrium_upper_end_MPa_at_worst_mu"])
    assert side["coaxial_cap_bound"].startswith("LOWER")
    for g, lo in side["equilibrium_coaxial_cap_MPa_at_worst_mu_bonded"].items():
        assert side["equilibrium_upper_end_MPa_at_worst_mu"][g] >= lo, g
    bus55 = MECHANICAL / "bus_mechanical.json"
    if bus55.exists():
        by_geo = json.loads(bus55.read_text())["clearance_regime"]["supported_column_vs_equilibrium"]["by_geometry"]
        caps55 = {g["geometry"]: g["coaxial_cap_MPa_bonded"] for g in by_geo}
        upper55 = {g["geometry"]: g["bracket_MPa_worst_mu"][1] for g in by_geo}
        assert agree(caps55, side["equilibrium_coaxial_cap_MPa_at_worst_mu_bonded"]), "scripts 55 and 68 drifted apart on the coaxial cap"
        assert agree(upper55, side["equilibrium_upper_end_MPa_at_worst_mu"]), "scripts 55 and 68 drifted apart on the upper end"


def test_coaxiality_allocation():
    """Script 86 (HW.34, ⚖️ 2026-10-12 exception to the crown pause): a channel offset priced as a Soderberg MEAN.

    CAN catch: the zero-mean SF drifting off script 55's one quantity; a mean appearing inside the smallest play; a row
    that stops being monotone in the offset (mean up, SF down, break-even k up); a branch whose budget is not the zone's
    half; a break-even k recomputed by hand that disagrees with the formula on the cached inputs. CANNOT catch: whether
    Soderberg, the upper-end amplitude or the rigid-wall mean are the right choices — the docstring names each one.
    """
    path = MECHANICAL / "coaxiality_allocation.json"
    if not path.exists():
        pytest.skip("coaxiality_allocation.json not computed")
    d = json.loads(path.read_text(encoding="utf-8"))
    ctl = d["controls"]["zero_mean_sf_equals_script55"]
    assert abs(ctl["sf"] - ctl["script55"]) <= 0.01
    target = d["inputs"]["sf_target"]
    for geo, g in d["by_geometry"].items():
        assert g["amplitude_MPa"] >= g["amplitude_zero_interference_MPa"], geo   # the worst play, never a friendlier one
        for name, a in g["by_alloy"].items():
            rows = a["by_offset"]
            for r in rows:
                if r["offset_um"] < d["inputs"]["smallest_swept_play_um"]:
                    assert r["mean_MPa"] == 0.0, (geo, name, r)
                sf = 1.0 / (g["amplitude_MPa"] / a["endurance_MPa"] + r["mean_MPa"] / a["yield_MPa"])
                assert abs(sf - r["sf_wire"]) <= 1e-9, (geo, name, r)   # raw since 2026-11-05 (00_07 HW.43)
                room = 1.0 / target - r["mean_MPa"] / a["yield_MPa"]
                if r["k_break_even"] is not None:
                    assert abs(g["amplitude_MPa"] / (a["endurance_MPa"] * room) - r["k_break_even"]) <= 1e-9, (geo, name, r)
            for x, y in itertools.pairwise(rows):
                assert y["mean_MPa"] >= x["mean_MPa"] and y["sf_wire"] <= x["sf_wire"], (geo, name, y)
    for b in d["branches"].values():
        assert b["iso1101_coaxiality_zone_mm"] == round(2 * b["radial_offset_budget_um"] / 1000.0, 3)


def test_pogo_sway_transfer():
    """Script 87 (HW.43): how trunk sway reaches the pogo pins — rim condition (A), stack inertia (B), centre pad (C).

    CAN catch, each recomputed from the cache's own inputs and the radome CEM rather than copied from the script: the
    copper ceiling drifting off `radome.json`; the weakest pin's unloading mass losing the static share of the weight
    (the first version dropped it); the rim demand losing the capsule's weight; the centre-pad ratio per 1000 µε
    leaving μ_LR·Δx/x_min; a centre-pad term that starts depending on the stem reading per µε. CANNOT catch: whether
    the Figure-9 reading, the copper ceiling or the canopy-top drag are the right inputs — the docstring names each.
    """
    path = MECHANICAL / "pogo_sway_transfer.json"
    if not path.exists():
        pytest.skip("pogo_sway_transfer.json not computed")
    d = json.loads(path.read_text(encoding="utf-8"))
    inp, g = d["inputs"], 9.80665
    cem = json.loads((REPO / "tools/cad/cem/radome.json").read_text(encoding="utf-8"))
    dia, h = cem["dome_diameter_mm"], cem["cavity_height_mm"] + cem["bell_radius_mm"]
    assert inp["capsule_envelope_mm"] == [dia, h]
    assert abs(inp["mass_ceiling_g"] - math.pi * (dia / 2) ** 2 * h * 1e-3 * 8.96) <= 1e-9   # cached unrounded
    ctl = d["controls"]["slope_times_flux_reproduces_12m_tilt"]
    assert abs(ctl["deg"] - ctl["text_deg"]) <= 1.0
    sin_i, cos_i = math.sin(math.radians(inp["install_angle_deg"])), math.cos(math.radians(inp["install_angle_deg"]))
    m, f = inp["mass_ceiling_g"] * 1e-3, inp["pin_force_min_N"]
    mus = inp["mu_lr_pines"].values()
    per1000 = (min(mus) * 1e-3 * inp["depth_span_m"]["nominal_anode_centroid_to_flange_77"] * 1e3 / inp["working_compression_min_mm"],
               max(mus) * 1e-3 * inp["depth_span_m"]["ceiling_full_depth_77"] * 1e3 / inp["working_compression_min_mm"])
    for name, r in d["by_slope_reading"].items():
        a = r["stem_at_anchor_h_le_2m"]["accel_m_s2"]
        b, c, rim = r["B_inertia_coaxial"], r["C_centre_pad_poisson"], r["A_rim"]
        # cached unrounded since 2026-11-03 (in-silico §When Modifying #43): the tolerances that were the display
        # rounding (1 g · 0.1 g · 0.1 N · 0.002 N) tighten to what the same arithmetic reproduces (#6)
        assert abs(b["stack_mass_g_where_weakest_pin_unloads"] - f / ((a + g * sin_i) * 1e-3)) <= 1e-9, name
        demand = math.hypot(m * g * cos_i, inp["drag_ceiling_N"] + m * a)       # the weight must be in it
        assert abs(rim["demand_N_at_ceiling"] - demand) <= 1e-9, name
        normal = demand / inp["mu_rim"]                                           # end of life: capacity µ·N
        assert abs(rim["normal_force_N_needed_at_end_of_life"] - normal) <= 0.01, name
        push, f_r = inp["pin_count"] * f, inp["rim_relax_fraction_at_service_from_52"]
        needs = rim["o_ring_reaction_N_needed"]
        assert abs(needs["initial_with_clamp_at_52_requirement"] - max(0.0, normal - push)) <= 1e-9, name      # N ≥ L0
        assert abs(needs["after_20_years_with_a_weaker_clamp"] - max(0.0, normal - push)) <= 1e-9, name  # lifted: N = L(20)
        assert set(needs) == {"initial_with_clamp_at_52_requirement", "after_20_years_with_a_weaker_clamp"}, name
        c0 = inp["rim_required_initial_clamp_N_from_52"]["with_generous_o_ring"]
        early = inp["mu_rim"] * (2 * c0 - c0 * f_r)                              # 2C − L with the lift C was sized for
        assert abs(rim["capacity_N_initial_at_52_requirement"] - early) <= 1e-9, name
        m10 = 0.1 * f / ((a + 0.1 * g * sin_i) * 1e-3)                           # 10 % over the REDUCED mean
        assert abs(b["stack_mass_g_for_ratio_10pct"] - m10) <= 1e-9, name
        assert b["stack_mass_g_for_ratio_10pct"] < 0.1 / b["force_ratio_per_gram"], name   # the slope is not a bound
        assert abs(c["ratio_per_1000_microstrain"]["mu_lr_lo_dx_nominal"] - per1000[0]) <= 1e-4, name
        assert abs(c["ratio_per_1000_microstrain"]["mu_lr_hi_dx_ceiling"] - per1000[1]) <= 1e-4, name
        if not b["unloads_at_mass_ceiling"]:
            assert b["ratio_at_mass_ceiling_over_reduced_mean"] < 1.0, name
        est = b["at_estimated_stack_mass"]                                        # the part-by-part stack, low … high
        for k, ms in enumerate(est["stack_mass_g"]):
            assert abs(est["ratio_over_reduced_mean"][k] - ms * 1e-3 * a / (f - ms * 1e-3 * g * sin_i)) <= 1e-9, name
    pcb = inp["fr4_board"]
    area = math.pi * (pcb["disc_diameter_mm_rim_cavity_52"] / 2) ** 2
    boards = [pcb["count"] * area * (pcb["thickness_mm"] * rho + pcb["copper_layers"] * pcb["copper_thickness_mm"] * fill
                                     * (8.96 - rho)) * 1e-3
              for rho, fill in zip(pcb["rho_g_cm3"], pcb["copper_fill"], strict=True)]
    assert all(abs(x - y) <= 0.001 for x, y in zip(inp["fr4_boards_g"], boards, strict=True))
    stack = [sum(v[k] for v in inp["stack_parts_g"].values()) + boards[k] for k in (0, 1)]
    for r in d["by_slope_reading"].values():
        assert all(abs(x - y) <= 1e-9 for x, y in zip(r["B_inertia_coaxial"]["at_estimated_stack_mass"]["stack_mass_g"],
                                                       stack, strict=True))
    z52 = json.loads((MECHANICAL / "z_stack_tolerance.json").read_text(encoding="utf-8"))
    assert pcb["disc_diameter_mm_rim_cavity_52"] == z52["applied_gland"]["rim_cavity_mm"]
    med, wh = d["by_slope_reading"]["median"], d["by_slope_reading"]["upper_whisker"]
    assert wh["stem_at_anchor_h_le_2m"]["accel_m_s2"] > med["stem_at_anchor_h_le_2m"]["accel_m_s2"]
    assert wh["C_centre_pad_poisson"]["ratio_per_1000_microstrain"] == med["C_centre_pad_poisson"]["ratio_per_1000_microstrain"]


def test_pogo_sway_transfer_wire_behind_liner():
    """Script 87 (HW.43 · HW.34), (C) behind the liner: the ceiling the liner wall puts on the axial force at the wire's
    root, and 86's seam requirement and wire SF at that ceiling.

    CAN catch, recomputed from 55's and 86's CURRENT caches rather than copied from the script: the ceiling leaving
    σ_y,PEEK·A_tube; the list of μ where a grip slips first leaving 55's rows (nominal as fitted, nominal relaxed to lib's
    PEEK_RELAX_FLOOR, window floor); the seam k or the wire SF leaving 86's Soderberg (written here from 86's docstring,
    not imported) with the wall's stress added to 86's amplitude, at ⌀0.10 and at each branch; 86's own k and SF on 86's
    inputs no longer matching 86's binding row; an added amplitude that stops dividing by each branch's own room (the
    branch ratios would move); the verdict's numbers drifting off the cache, a requirement rounded down or an SF floor
    rounded up; the verdict losing its condition (the load the root carries is not computed). CANNOT catch: the axial load
    the root actually carries, the wire's slip in the liner, the capture, PEEK in the cold or in compression, a parallel
    tie in the wet gap — the docstring names each as outside the ceiling.
    """
    from lib.constants import ALLOY_BASELINE, PEEK_RELAX_FLOOR

    path = MECHANICAL / "pogo_sway_transfer.json"
    if not path.exists():
        pytest.skip("pogo_sway_transfer.json not computed")
    d = json.loads(path.read_text(encoding="utf-8"))
    b55 = json.loads((MECHANICAL / "bus_mechanical.json").read_text(encoding="utf-8"))
    d86 = json.loads((MECHANICAL / "coaxiality_allocation.json").read_text(encoding="utf-8"))
    cp = b55["interference_window"]["cold_press_fit"]
    rows55 = {r["at"]: r for r in cp["rows"]}
    f_wall = cp["peek_yield_MPa"] * cp["tube_section_mm2"]
    a_wire = math.pi * b55["geometry_mm"]["bus_dia"] ** 2 / 4.0
    key = next(k for k in d86["by_geometry"] if k.startswith("shipped"))
    g86, e86 = d86["by_geometry"][key], d86["branches"]["loose_50"]["radial_offset_budget_um"]
    sf_t = d86["inputs"]["sf_target"]

    def sod(amp, mean, se, sy):              # 86: SF = 1/(σa/σe + σm/σy); k = σ_a / (σ_e · (1/SF_t − σ_m/σ_y))
        room = 1.0 / sf_t - mean / sy
        return 1.0 / (amp / se + mean / sy), (amp / (se * room) if room > 0 else None)

    w = d["C_wire_behind_liner"]
    r = w["route"]
    assert abs(r["wall_capacity_N_at_23C"] - f_wall) <= 1e-9                 # cached unrounded (#43): no display step
    assert abs(r["wire_stress_at_wall_capacity_MPa"] - f_wall / a_wire) <= 1e-9
    nominal = {m: v["friction_N"] for m, v in rows55["ratified_nominal"]["by_mu"].items()}
    assert r["grip_friction_N_by_mu_ratified_nominal_as_fitted"] == nominal and r["relax_floor"] == PEEK_RELAX_FLOOR
    assert r["mu_where_the_grip_slips_first"] == {
        "ratified_nominal_as_fitted": sorted(m for m, f in nominal.items() if f < f_wall),
        "ratified_nominal_relaxed_to_floor": sorted(m for m, f in nominal.items() if f * PEEK_RELAX_FLOOR < f_wall),
        "window_floor": sorted(m for m, v in rows55["window_floor"]["by_mu"].items() if v["friction_N"] < f_wall)}
    assert w["sf_target"] == sf_t and w["amplitude_86_MPa"] == g86["amplitude_MPa"] and w["offset_86_um"] == e86
    assert set(w["by_alloy"]) == set(g86["by_alloy"])
    for name, x in w["by_alloy"].items():
        r86 = g86["by_alloy"][name]
        own, capped = {}, {}
        for bname, br in d86["branches"].items():
            m_b = next(p["mean_MPa"] for p in r86["by_offset"] if p["offset_um"] == br["radial_offset_budget_um"])
            own[bname] = sod(g86["amplitude_MPa"], m_b, r86["endurance_MPa"], r86["yield_MPa"])
            capped[bname] = sod(g86["amplitude_MPa"] + f_wall / a_wire, m_b, r86["endurance_MPa"], r86["yield_MPa"])
            assert abs(x["seam_k_at_route_capacity_by_branch"][bname] - capped[bname][1]) <= 1e-9, (name, bname)
        b0 = next(b for b, br in d86["branches"].items() if br["radial_offset_budget_um"] == e86)
        assert abs(x["seam_k_86"] - own[b0][1]) <= 1e-9 and abs(x["seam_k_at_route_capacity"] - capped[b0][1]) <= 1e-9
        assert abs(x["sf_wire_86"] - own[b0][0]) <= 1e-9 and abs(x["sf_wire_at_route_capacity"] - capped[b0][0]) <= 1e-9
        assert all(abs(capped[b][1] / capped["tight"][1] - own[b][1] / own["tight"][1]) <= 1e-9 for b in own), name
    b86 = d86["branches"]["loose_50"]["by_geometry"][key]
    assert abs(w["by_alloy"][b86["binding_alloy"]]["seam_k_86"] - b86["k_break_even_binding"]) <= 1e-9   # 86 raw since 2026-11-05

    def up(v):
        return math.ceil(v * 100 - 1e-9) / 100

    def down(v):
        return math.floor(v * 100 + 1e-9) / 100

    def up_n(v, n):                          # a ceiling or a requirement at n decimals — UP (#43)
        return math.ceil(v * 10 ** n - 1e-9) / 10 ** n

    v, ba = d["verdict"], w["by_alloy"]
    kr = {n: x["seam_k_at_route_capacity"] for n, x in ba.items()}
    bind = max(kr, key=kr.get)
    # each one-sided number of the verdict on its own side: the wall's cap and its stress UP, 86's own k UP, its SF DOWN
    assert (f"the wall caps it at {up_n(r['wall_capacity_N_at_23C'], 1):.1f} N "
            f"({up_n(r['wire_stress_at_wall_capacity_MPa'], 1):.1f} MPa on the wire") in v
    assert (f"from k ≥ {up_n(ba[ALLOY_BASELINE]['seam_k_86'], 4):.4f} to {up(kr[ALLOY_BASELINE]):.2f} on {ALLOY_BASELINE} "
            f"and from {up_n(ba[bind]['seam_k_86'], 4):.4f} to {up(kr[bind]):.2f} on {bind}") in v
    assert (f"drops the wire's SF from {down(ba[bind]['sf_wire_86']):.2f} to "
            f"{down(ba[bind]['sf_wire_at_route_capacity']):.2f} on {bind}") in v
    above = [n for n, k in kr.items() if k > 1.0]
    assert (f"on {' and '.join(above)} not even an unweakened wire keeps SF" in v) == bool(above)
    assert f"even the tightest coaxiality branch needs k ≥ {up(min(ba[bind]['seam_k_at_route_capacity_by_branch'].values())):.2f}" in v
    assert "the requirement lies between 86's own k and that reading" in v and "16 %" not in v


def test_oring_reaction_band():
    """Script 88 (HW.43 · HW.33): the O-ring reaction from Parker Figure 2-4 + Table 2-3 over 52's squeeze window.

    CAN catch, recomputed from the cache's chart rows and the upstream caches rather than copied from the script: the
    seal length drifting off 52's groove; the bar leaving log-load-linear-in-squeeze between the bracketing rows; the
    band leaving Table 2-3's portion for a ring under 1" (the bottom of the bar's middle third, in log scale, to its
    top); the requirement bracket leaving R + p at assembly and (R + p) / f for a ring that never relaxes; the lug
    margins, the share of R0 the ring must have lost by each year (on 52's f(t), not its 20-year value) and the
    strength-sized wall leaving 73's linear shear rows; the binding squeeze not reproducing the binding reaction; (A)'s
    margin (initial need only) and retained share leaving 87's two needs over the floor's low end. CANNOT catch: the transcription itself (the pt table lives in the script, read from the PDF's
    vector paths — only the page catches an error made there), nor whether Parker's bar describes our compound.
    """
    path = MECHANICAL / "oring_reaction_band.json"
    if not path.exists():
        pytest.skip("oring_reaction_band.json not computed")
    d = json.loads(path.read_text(encoding="utf-8"))
    z52 = json.loads((MECHANICAL / "z_stack_tolerance.json").read_text(encoding="utf-8"))
    c73 = json.loads((MECHANICAL / "collar_wall_inversion.json").read_text(encoding="utf-8"))
    s87 = json.loads((MECHANICAL / "pogo_sway_transfer.json").read_text(encoding="utf-8"))
    inp, lbf_n = d["inputs"], 4.4482216152605
    assert inp["ring_id_mm"] < 25.4                                       # Table 2-3's rows for rings under 1"
    length_in = math.pi * (2 * z52["applied_gland"]["flange_groove_r_mm"][0] + z52["springs"]["oring"]["cs_mm"]) / 25.4
    assert abs(inp["seal_length_in"] - length_in) <= 1e-4
    to_n = length_in * lbf_n
    chart = {int(k): v for k, v in d["chart_70_shore_a_lbf_per_in"].items()}
    rows = sorted(chart)
    for lo_row, hi_row in itertools.pairwise(rows):
        assert chart[hi_row][0] > chart[lo_row][0] and chart[hi_row][1] > chart[lo_row][1], (lo_row, hi_row)
    assert all(lo < hi for lo, hi in chart.values())

    def bar(pct, end):
        a, b = max(r for r in rows if r <= pct), min(r for r in rows if r >= pct)
        if a == b:
            return chart[a][end]
        w = (pct - a) / (b - a)
        return 10 ** (math.log10(chart[a][end]) + w * (math.log10(chart[b][end]) - math.log10(chart[a][end])))

    def band(pct):
        lo, hi = bar(pct, 0), bar(pct, 1)
        return lo * (hi / lo) ** (1 / 3), hi

    rim = z52["rim_datum_creep"]
    p52, f_t, cap = rim["pogo_pair_force_N_upper_bound"], rim["relax_fraction_at_service"], c73["verdict"]["capacity_at_print_floor_N"]
    assert min(r for r in c73["case_b_lug_root_shear"]["rows"] if r["wall_mm"] == 0.2)["breakeven_force_N"] == cap
    for name, b in d["band"].items():
        pct = b["squeeze_pct"]
        lo, hi = band(pct)
        # the chart and the band are cached raw (2026-11-04, 00_07 HW.43): the rebuild reproduces them to the float — the
        # rounded chart let a floor of 57.99 N rebuild as 58.03, so the test could not tell the 57 cell from 58
        assert abs(b["bar_lbf_per_in"][0] - bar(pct, 0)) <= 1e-9 and abs(b["lbf_per_in"][1] - hi) <= 1e-9, name
        assert abs(b["lbf_per_in"][0] - lo) <= 1e-9, name                      # Table 2-3: no lower third under 1"
        assert abs(b["reaction_N"][0] - lo * to_n) <= 1e-9 and abs(b["reaction_N"][1] - hi * to_n) <= 1e-9, name
        asm, n20 = hi * to_n + p52, (hi * to_n + p52) / f_t
        req, mar = b["required_clamp_N_at_band_high"], b["lug_root_margin_x_at_print_floor"]
        assert abs(req["at_assembly"] - asm) <= 0.2 and abs(req["after_20_years_ring_never_relaxes"] - n20) <= 0.2, name
        assert abs(mar["at_assembly"] - cap / asm) <= 0.01 and abs(mar["after_20_years_ring_never_relaxes"] - cap / n20) <= 0.01, name
        lost = b["ring_must_have_lost_share_of_R0_by_year"]
        for y, share in lost.items():                                       # f(t) of 52, not its 20-year value alone
            f_y = rim["relax_floor"] + (1 - rim["relax_floor"]) * math.exp(-float(y) / rim["relax_tau_years"])
            assert abs(share - max(0.0, 1 - (cap * f_y - p52) / (hi * to_n))) <= 0.002, (name, y)
        shares = [lost[y] for y in sorted(lost, key=float)]
        assert shares == sorted(shares) and max(float(y) for y in lost) == rim["service_years"], name
        assert abs(shares[-1] - max(0.0, 1 - (cap * f_t - p52) / (hi * to_n))) <= 0.002, name
        assert abs(b["collar_wall_strength_asks_mm_ring_never_relaxes"] - 0.2 * n20 / cap) <= 0.002, name  # 73: linear shear
    pts = [b["squeeze_pct"] for b in d["band"].values()]
    assert pts == sorted(pts) and pts[0] == inp["window_pct"][0] and pts[-1] == inp["window_pct"][1]
    inv = d["inversion"]
    r_bind = cap * f_t - p52
    assert abs(inv["reaction_N_at_which_lug_binds_ring_never_relaxes"] - r_bind) <= 0.1
    assert abs(band(inv["squeeze_pct_band_high_binds"])[1] * to_n - r_bind) <= 0.5
    lo_b, hi_b = inv["squeeze_pct_band_high_binds_over_transcription"]
    assert lo_b < inv["squeeze_pct_band_high_binds"] < hi_b                 # +4 % binds earlier, −4 % later
    a = d["rim_premise_A"]
    needs87 = {}
    for r in s87["by_slope_reading"].values():
        for k, v in r["A_rim"]["o_ring_reaction_N_needed"].items():
            needs87[k] = max(needs87.get(k, 0.0), v)
    assert a["needs_87"] == needs87
    # (A) divides by the floor taken BEFORE its display rounding (#6) — read it raw, and the margin and the share then
    # reproduce exactly; the band caches the same floor raw (2026-11-04), so the two copies are one number
    floor_lo = a["reaction_N_low_at_window_floor"]
    assert d["band"]["window_floor"]["reaction_N"][0] == floor_lo
    assert set(a["margin_x"]) == {"initial_with_clamp_at_52_requirement"}    # a margin only on an INITIAL need
    assert abs(a["margin_x"]["initial_with_clamp_at_52_requirement"]
               - floor_lo / needs87["initial_with_clamp_at_52_requirement"]) <= 1e-9
    assert abs(a["share_retained_needed_with_a_weaker_clamp"]
               - needs87["after_20_years_with_a_weaker_clamp"] / floor_lo) <= 1e-9



def test_pogo_thermal_gap():
    """Script 90 (HW.43): the pogo gap's thermal travel — seasonal swing against 52's window, daily stroke, radial slide.

    CAN catch, recomputed from the inputs and the upstream caches rather than copied from the script: the chain no
    longer closing (gap + 2 decks + standoff = the radome's pocket floor); the coefficients leaving α·L sums with lib's
    CTEs; the seasonal gap changes leaving coefficient × (T − T_asm) on 82's readings; the window check leaving
    nominal ± 52's residual + the thermal compression; the daily stroke, force ratio and radial slide leaving
    coefficient × the daily range; the tolerated radome lead leaving margin / (stack + pin) coefficient; the working
    stroke leaving the gap less the brass pin body's α·L over 52's free length (lib's C36000), and the radome alone when it leads; the FR-4
    in-plane slide readings leaving lib's in-plane CTE. CANNOT catch: the daily range itself (it needs 71's hourly run —
    the script checks 71 against its own cache), the gasket term (not computed), or the stack's centring.
    """
    path = MECHANICAL / "pogo_thermal_gap.json"
    if not path.exists():
        pytest.skip("pogo_thermal_gap.json not computed")
    from lib.constants import (
        ALLOY_BASELINE,
        ALLOY_PROPERTIES,
        ALPHA_BRASS_C36000_1K,
        ALPHA_FR4_XY_1K,
        ALPHA_FR4_Z_1K,
        ALPHA_PEEK_1K,
        ALPHA_SS302_1K,
        ALPHA_STEEL_MILD_1K,
    )
    d = json.loads(path.read_text(encoding="utf-8"))
    z52 = json.loads((MECHANICAL / "z_stack_tolerance.json").read_text(encoding="utf-8"))
    c82 = json.loads((MECHANICAL / "collar_running_clearance.json").read_text(encoding="utf-8"))
    radome = json.loads((REPO / "tools/cad/cem/radome.json").read_text(encoding="utf-8"))
    inp = d["inputs"]
    h = radome["pocket_floor_over_rim_mm"]
    assert inp["pocket_floor_over_rim_mm_placeholder"] == h
    assert abs(inp["gap_mm_52"] + 2 * inp["fr4_deck_mm_52"] + inp["standoff_mm_52"] - h) < 1e-6
    assert inp["alpha_fr4_z_1K"] == list(ALPHA_FR4_Z_1K) and inp["alpha_peek_1K"] == ALPHA_PEEK_1K
    co = d["coefficients_um_per_K"]
    radome_k = ALPHA_PEEK_1K * h * 1e3
    stack_lo = 2 * inp["fr4_deck_mm_52"] * ALPHA_FR4_Z_1K[0] * 1e3 + inp["standoff_mm_52"] * ALPHA_STEEL_MILD_1K * 1e3
    stack_hi = 2 * inp["fr4_deck_mm_52"] * ALPHA_FR4_Z_1K[1] * 1e3 + inp["standoff_mm_52"] * ALPHA_SS302_1K * 1e3
    assert abs(co["radome"] - radome_k) <= 1e-4
    assert abs(co["stack"]["low"] - stack_lo) <= 1e-4 and abs(co["stack"]["high"] - stack_hi) <= 1e-4
    gap = {"isothermal_low_stack": radome_k - stack_hi, "isothermal_high_stack": radome_k - stack_lo,
           "radome_leads_reading": radome_k}
    for k, v in gap.items():
        assert abs(co["gap"][k] - v) <= 1e-4, k
    assert gap["isothermal_low_stack"] < gap["isothermal_high_stack"] < gap["radome_leads_reading"]
    pin = inp["pin_free_length_mm"] * ALPHA_BRASS_C36000_1K * 1e3   # the free length moves the tip: stroke = free − gap
    assert inp["pin_free_length_mm"] == z52["springs"]["pogo"]["free_mm"] > inp["gap_mm_52"]
    assert abs(co["pin_body"] - pin) <= 1e-4
    stroke = {"isothermal_low_stack": gap["isothermal_low_stack"] - pin,
              "isothermal_high_stack": gap["isothermal_high_stack"] - pin, "radome_leads_reading": radome_k}
    for k, v in stroke.items():
        assert abs(co["working_stroke"][k] - v) <= 1e-4, k
    t_asm = c82["inputs"]["t_ref_c"]
    travel, win, nom = inp["pogo_travel_mm"], inp["window"], inp["nominal_pct"]
    mitig = {m["label"]: m["residual_pz"] for m in z52["mitigation_escalation"]}
    assert inp["mitigation_residual_mm_52"] == mitig
    for rname, (t_min, t_max) in inp["temperature_readings_c"].items():
        for cname, v in d["seasonal"][rname].items():
            cold, hot = -gap[cname] * (t_asm - t_min), gap[cname] * (t_max - t_asm)
            assert abs(v["gap_um_cold"] - cold) <= 0.06 and abs(v["gap_um_hot"] - hot) <= 0.06, (rname, cname)
            cold, hot = -stroke[cname] * (t_asm - t_min), stroke[cname] * (t_max - t_asm)   # the pins follow the stroke
            assert abs(v["stroke_um_cold"] - cold) <= 0.06 and abs(v["stroke_um_hot"] - hot) <= 0.06, (rname, cname)
            for label, res in mitig.items():
                hi = nom + res / travel - cold * 1e-3 / travel                  # the cold closes the gap → more stroke
                lo = nom - res / travel - hot * 1e-3 / travel
                w = v["window"][label]
                assert w["holds_window"] == (win[0] <= lo and hi <= win[1]), (rname, cname, label)
                assert abs(w["margin_um"][0] - (lo - win[0]) * travel * 1e3) <= 0.06
                assert abs(w["margin_um"][1] - (win[1] - hi) * travel * 1e3) <= 0.06
    rng = d["daily_capsule_range_K"]
    assert 0 < rng["median"] < rng["p95"] < rng["max"] and d["daily_days"] > 10000
    for cname, per in d["daily"].items():
        for st, v in per.items():
            assert abs(v["stroke_um"] - stroke[cname] * rng[st]) <= 0.02, (cname, st)
            assert abs(v["force_ratio_over_min_preload"] - stroke[cname] * rng[st] * 1e-3 / inp["x_preload_min_mm"]) <= 1e-4
    a_ti, sl = ALLOY_PROPERTIES[ALLOY_BASELINE]["alpha_1K"], d["radial_slide_um_per_mm_radius_per_K"]
    want = {"isothermal": ALPHA_PEEK_1K - a_ti, "flange_held": ALPHA_PEEK_1K, "board_isothermal_low": ALPHA_FR4_XY_1K[0] - a_ti,
            "board_isothermal_high": ALPHA_FR4_XY_1K[1] - a_ti, "board_flange_held_high": ALPHA_FR4_XY_1K[1]}
    assert set(sl) == set(want) and all(abs(sl[k] - v * 1e3) <= 1e-4 for k, v in want.items())
    for k, per in d["radial_slide_daily_um_per_mm_radius"].items():
        for st, v in per.items():
            assert abs(v - d["radial_slide_um_per_mm_radius_per_K"][k] * rng[st]) <= 0.002, (k, st)
    req = d["seasonal"]["capsule_requirement"]
    case_stack = {"isothermal_low_stack": stack_hi + pin, "isothermal_high_stack": stack_lo + pin}   # the pin lags with the stack
    lead = min(min(req[c]["window"]["L1 spacer only"]["margin_um"]) / st for c, st in case_stack.items())
    assert abs(d["radome_lead_tolerated_by_L1_K"] - lead) <= 0.1
    t_min, t_max = inp["temperature_readings_c"]["capsule_requirement"]
    room = ((win[1] - nom) * travel - mitig["L1 spacer only"]) * 1e3
    allowed = min(room / (t_max - t_asm), room / (t_asm - t_min))
    for a in ALPHA_FR4_Z_1K:                                                  # both FR-4 ends, not the kinder one
        alpha0 = (radome_k - 2 * inp["fr4_deck_mm_52"] * a * 1e3 - pin - allowed) / (inp["standoff_mm_52"] * 1e3)
        assert abs(d["spacer_alpha_1K_at_zero_L1_margin"][f"fr4_{int(a * 1e6)}"] - alpha0) <= 1e-8


def test_field_strain_campaign():
    """Script 98 (HW.43): the field strain campaign's length, replayed year by year from ERA5 wind, and its battery trips.
    CAN catch: the power arithmetic leaving the primaries' figures (receiver + sensors; the control — ten sensors on 60 Ah
    must give Nickl 2022's 152 h), battery days leaving Ah / A / 24, a quantile that is not an actual year's value at
    numpy's «higher» index or that interpolates (p50 ≤ p75 ≤ p90 must hold and each must equal a sorted replay value), a
    censored start not ranking last, a «within N days» share leaving the replay, trips leaving ceil(days / battery days)
    + 1, the best start not being the smallest median, monthly rates that do not fall as the threshold rises, a month
    with no strong hour that still claims a storm. CANNOT catch: the ERA5 hourly counts themselves (they need the
    262 992-hour series — the script reads it through 71's loader, and its own control checks the storm runs against
    the strong hours), nor whether 10 hours suffice."""
    path = MECHANICAL / "field_strain_campaign.json"
    if not path.exists():
        pytest.skip("field_strain_campaign.json not computed")
    d = json.loads(path.read_text(encoding="utf-8"))
    pw = d["power"]
    cur = pw["receiver_A"] + pw["n_tss"] * pw["tss_A"] + pw["n_trs"] * pw["trs_A"]
    assert abs(pw["current_A"] - cur) < 1e-4
    assert abs(60.0 / (pw["receiver_A"] + 10 * pw["tss_A"]) - pw["control_paper_h"]) <= 0.02 * pw["control_paper_h"]
    ah = {"60_Ah_as_in_the_papers": 60.0, "100_Ah_ours": 100.0}
    for k, a in ah.items():
        assert abs(d["battery_days"][k] - a * pw["usable_fraction_ours"] / cur / 24.0) <= 0.005, k
    th = d["thresholds_ms"]
    order = sorted(th, key=th.get)                                     # rates must fall as the threshold rises
    n_years = d["years"][1] - d["years"][0] + 1
    for m, r in d["by_month"].items():
        rates = [r["hours_per_day"][k] for k in order]
        assert rates == sorted(rates, reverse=True), (m, rates)
        if r["hours_per_day"]["beaufort_5"] == 0:
            assert r["beaufort_5_storms_30y"] == 0 and r["years_without_beaufort_5"] == n_years, m
        runs = r["replay_days_by_year"]
        assert len(runs) == n_years and r["censored_years"] == sum(1 for x in runs if x is None)
        ranked = sorted(x if x is not None else math.inf for x in runs)
        for q in (50, 75, 90):
            want = ranked[math.ceil(q / 100 * (n_years - 1))]      # numpy «higher»: an actual year's value
            got = r["replay_days"][f"p{q}"]
            assert (got is None) if math.isinf(want) else abs(got - want) <= 0.06, (m, q)
        for days, share in r["share_within_days"].items():
            assert abs(share - sum(1 for x in ranked if x <= float(days)) / n_years) <= 0.0006, (m, days)
        for at, key in (("trips_at_median", "p50"), ("trips_at_p75", "p75")):
            days = r["replay_days"][key]
            for bk, bd in d["battery_days"].items():
                want = None if days is None else math.ceil(days / bd) + 1
                assert r[at][bk] == want or (days is not None and r[at][bk] in
                                             {math.ceil((days + e) / bd) + 1 for e in (-0.05, 0.05)}), (m, at, bk)
    med = {m: r["replay_days"]["p50"] for m, r in d["by_month"].items() if r["replay_days"]["p50"] is not None}
    assert d["best_start_month"] == min(med, key=med.get)
    for m, c in d["capped_by_start_month"].items():               # the 1-May cap, recomputed from its season list
        ss = c["seasons"]
        assert c["n_seasons"] == len(ss) and c["seasons_not_reached"] == sum(1 for s in ss if not s["reached"]), m
        assert all(s["reached"] == (s["beaufort_5_hours_by_cap"] >= d["target_beaufort_5_hours_ours"]) for s in ss), m
        assert abs(c["share_reached_by_cap"] - (1 - c["seasons_not_reached"] / len(ss))) <= 0.0006, m
        assert c["seasons_with_zero_by_cap"] == sum(1 for s in ss if s["beaufort_5_hours_by_cap"] == 0), m
        hrs = sorted(s["beaufort_5_hours_by_cap"] for s in ss)
        used = sorted(s["days_used"] for s in ss)
        assert c["beaufort_5_hours_by_cap_median"] == hrs[math.ceil(0.5 * (len(ss) - 1))], m
        assert abs(c["days_used_median"] - used[math.ceil(0.5 * (len(ss) - 1))]) <= 0.006 and c["days_used_max"] == used[-1]
        for bk, bd in d["battery_days"].items():
            assert c["trips_max"][bk] == math.ceil(c["days_used_max"] / bd) + 1, (m, bk)
            assert c["trips_median"][bk] == math.ceil(c["days_used_median"] / bd) + 1, (m, bk)
        by_year = dict(zip(range(d["years"][0], d["years"][1] + 1), d["by_month"][m]["replay_days_by_year"], strict=True))
        for s in ss:                                   # a reached season used no more days than its uncapped replay
            full = by_year[s["start_year"]]
            assert (not s["reached"]) or (full is not None and abs(s["days_used"] - full) <= 0.006), (m, s["start_year"])
    th = d["set_with_third_tss"]
    cur3 = pw["receiver_A"] + th["n_tss"] * pw["tss_A"] + pw["n_trs"] * pw["trs_A"]
    assert th["n_tss"] == pw["n_tss"] + 1 and abs(th["current_A"] - cur3) < 1e-4
    dec = d["capped_by_start_month"]["12"]
    for k, a in ah.items():
        bd3 = th["battery_days"][k]
        assert abs(bd3 - a * pw["usable_fraction_ours"] / cur3 / 24.0) <= 0.005, k
        assert th["december_capped_trips_max"][k] == math.ceil(dec["days_used_max"] / bd3) + 1, k
        assert th["december_capped_trips_median"][k] == math.ceil(dec["days_used_median"] / bd3) + 1, k
    # (5) the battery type. CAN catch: the set's current or battery days leaving the third-TSS variant, the swap fraction
    # leaving 14 / battery days, a threshold or a fortnight's battery days leaving its sheet's piecewise line (extrapolated
    # along the coldest segment), a derated chain giving FEWER trips than the full rating in the same season, a quantile
    # that is not an actual season's value, a per-type range leaving its readings, a season count leaving its per-season
    # list, an AGM state of charge or freezing point at a swap leaving the table, a reading without its «basis», the
    # 14-day cap or calendar that REMOVES batteries, a shorter calendar with MORE cut-offs, the 14-day calendar leaving
    # ceil(days / 14) + 1, the ratified rule's chain leaving the Victron reading's trips or cutting off on its own
    # reading, a longer coldest mean that is colder, the cache calling a reading a floor or the air the cold side again,
    # and verdict prose without the computed counts. CANNOT catch: the hourly ERA5 counts themselves (the cut-off and
    # freezing counts need the 262 992-hour series), nor the sheets' transcriptions.
    bt = d["battery_type"]
    bd = th["battery_days"]["100_Ah_ours"]
    assert abs(bt["current_A"] - th["current_A"]) < 1e-4 and bt["battery_days_full_rating"] == bd
    assert abs(bt["capacity_fraction_needed_for_swap"] - bt["swap_days_ratified_ours"] / bd) <= 0.0006
    n = bt["seasons"]
    assert n == dec["n_seasons"]

    def frac(points, t):
        ts, fs = [p[0] for p in points], [p[1] for p in points]
        if t < ts[0]:
            return fs[0] + (fs[1] - fs[0]) / (ts[1] - ts[0]) * (t - ts[0])
        for (t0, f0), (t1, f1) in itertools.pairwise(points):
            if t0 <= t <= t1:
                return f0 + (f1 - f0) * (t - t0) / (t1 - t0)
        return fs[-1]

    def higher(xs, q):
        return sorted(xs)[math.ceil(q * (len(xs) - 1))]

    def interp(x, table):
        i = next(j for j in range(1, len(table)) if table[j][0] >= x)
        return table[i - 1][1] + (x - table[i - 1][0]) * (table[i][1] - table[i - 1][1]) / (table[i][0] - table[i - 1][0])

    c14 = bt["coldest_fortnight_mean_C"]
    assert len(c14["by_season"]) == n and c14["min"] == min(c14["by_season"])
    assert abs(c14["median"] - higher(c14["by_season"], 0.5)) <= 0.051
    full_trips = [math.ceil(s["days_used"] / bd) + 1 for s in dec["seasons"]]
    need = bt["capacity_fraction_needed_for_swap"]
    for name, ty in bt["types"].items():
        for src, fl in ty["discharge_floors"].items():
            for r, v in fl["hours_below_by_season"].items():
                assert len(v) == n and fl["seasons_with_hours_below"][r] == sum(1 for x in v if x > 0), (name, src, r)
        for rn, rd in ty["cold_readings"].items():
            assert rd.get("basis"), (name, rn)                            # every reading names what kind it is
            pts = rd["points"]
            ts, fs = [p[0] for p in pts], [p[1] for p in pts]
            assert fs == sorted(fs), (name, rn)                           # capacity rises with temperature
            i = next(j for j in range(1, len(pts)) if fs[j] >= need)
            want = ts[i - 1] + (need - fs[i - 1]) * (ts[i] - ts[i - 1]) / (fs[i] - fs[i - 1])
            assert abs(rd["threshold_mean_C_for_14_day_swap"] - want) <= 0.15, (name, rn)
            for key, t in (("battery_days_at_median_coldest_fortnight", c14["median"]),
                           ("battery_days_at_coldest_fortnight", c14["min"])):
                assert abs(rd[key] - frac(pts, t) * bd) <= 0.15, (name, rn, key)
            tr = rd["trips_by_season"]
            assert len(tr) == n and all(c >= f for c, f in zip(tr, full_trips, strict=True)), (name, rn)
            assert rd["trips_median"] == higher(tr, 0.5) and rd["trips_max"] == max(tr), (name, rn)
            assert rd["shortest_battery_days"] is None or rd["shortest_battery_days"] <= bd, (name, rn)
        rr, rs = ty["readings_range"], ty["cold_readings"].values()
        for key in ("battery_days_at_median_coldest_fortnight", "battery_days_at_coldest_fortnight", "trips_median",
                    "trips_max"):
            assert rr[key] == [min(r[key] for r in rs), max(r[key] for r in rs)], (name, key)
    fz = bt["types"]["agm_lead_acid"]["freezing"]
    assert fz["maker_on_freezing"]
    for days, f in fz["by_swap_days"].items():
        assert abs(f["soc_at_swap_pct"] - 100 * (1 - int(days) / bd)) <= 0.06, days
        assert abs(f["freezing_point_at_swap_C"] - interp(f["soc_at_swap_pct"], fz["freezing_point_C_by_soc"])) <= 0.1, days
        for r, v in f["freeze_hours_by_season"].items():
            assert len(v) == n and f["seasons_with_freeze_hours"][r] == sum(1 for x in v if x > 0), (days, r)
    full14 = [math.ceil(s["days_used"] / bt["swap_days_ratified_ours"]) + 1 for s in dec["seasons"]]
    assert bt["trips_every_14_days"] == {"median": higher(full14, 0.5), "max": max(full14)}
    for name, ty in bt["types"].items():                         # the 14-day cap can only add batteries
        for rn, rd in ty["cold_readings"].items():
            rr = rd["ratified_rule"]
            assert all(a >= b for a, b in zip(rr["trips_by_season"], rd["trips_by_season"], strict=True)), (name, rn)
            assert all(a >= b for a, b in zip(rr["trips_by_season"], full14, strict=True)), (name, rn)
            assert rr["trips_median"] == higher(rr["trips_by_season"], 0.5) and rr["trips_max"] == max(rr["trips_by_season"])
    rules = bt["swap_rules_lifepo4"]
    assert rules["every_14_days"]["trips_by_season"] == full14
    for rname, ru in rules.items():
        assert ru["trips_median"] == higher(ru["trips_by_season"], 0.5) and ru["trips_max"] == max(ru["trips_by_season"]), rname
    for rn in bt["types"]["lifepo4"]["cold_readings"]:           # shorter intervals can only remove cut-offs
        risk = [rules[k]["at_risk_by_lifepo4_reading"][rn]["seasons"]
                for k in ("every_10_days", "december_to_march_every_10_else_14", "december_to_february_every_10_else_14",
                          "every_14_days")]
        assert risk == sorted(risk), (rn, risk)
    inc = rules["ratified_rule_on_victron_reading"]
    vic = bt["types"]["lifepo4"]["cold_readings"]["victron_pack_le_1c"]["ratified_rule"]
    assert inc["trips_by_season"] == vic["trips_by_season"]       # one rule, two codes
    assert inc["at_risk_by_lifepo4_reading"]["victron_pack_le_1c"]["seasons"] == 0   # swapped when its own reading empties
    cm = bt["coldest_mean_air_over_days_C"]
    assert [cm[k] for k in sorted(cm, key=int)] == sorted(cm.values())   # a longer mean is never colder
    assert abs(cm["14"] - c14["min"]) <= 0.051 and cm["1"] >= bt["air_min_C"]
    for dd, fr in bt["capacity_fraction_needed_for_swap_days"].items():
        assert abs(fr - int(dd) / bd) <= 0.0006, dd
    rh = bt["air_rh_above_spec"]
    ft = bt["freezer_test"]                                       # the pass/fail stop and the band's ends
    stop = bt["swap_days_ratified_ours"] * 24 * bt["current_A"]
    assert abs(ft["stop_Ah_for_14_days_at_this_current"] - stop) <= 0.06
    assert ft["stop_Ah_rounded_up"] == math.ceil(stop) and ft["stop_Ah_with_10_pct_current_margin"] == math.ceil(stop * 1.1)
    assert ft["accepted_mean_C"][1] <= bt["coldest_mean_air_over_days_C"]["10"], "the freezer window misses the 10-day mean"
    be = ft["band_ends_under_the_ratified_rule"]
    lo, hi = sorted(be, key=float)
    assert be[hi]["trips_by_season"] == full14, "at the band's top end the ratified rule must give 14-day swaps"
    assert be[hi]["intervals_shorter_than_14_days"] == 0 and be[hi]["shortest_full_interval_h"] == 24 * bt["swap_days_ratified_ours"]
    assert be[lo]["intervals_shorter_than_14_days"] >= be[hi]["intervals_shorter_than_14_days"]
    assert all(a >= b for a, b in zip(be[lo]["trips_by_season"], be[hi]["trips_by_season"], strict=True))
    for k, v in be.items():
        assert v["trips_median"] == higher(v["trips_by_season"], 0.5) and v["trips_max"] == max(v["trips_by_season"]), k
    f14 = fz["by_swap_days"][str(bt["swap_days_ratified_ours"])]
    v = bt["verdict"]
    ph = f14["seasons_with_freeze_hours_over_first_swap_day"]["air_24h_mean"]
    assert f"in {ph[0]}–{ph[1]} of {n} campaigns on the 24-hour mean" in v
    lfp = next(iter(bt["types"]["lifepo4"]["discharge_floors"].values()))
    assert f"crosses in {lfp['seasons_with_hours_below']['air_24h_mean']} campaigns on the 24-hour mean" in v
    assert f"above it {rh['share_of_campaign_hours'] * 100:.0f} % of the campaign hours" in v
    blob = json.dumps(d, ensure_ascii=False)
    for allowed in ("not a proven floor", "no reading is a proven floor", "not shown to be a floor"):
        blob = blob.replace(allowed, "")
    assert not re.search(r"each a floor|shown to be a floor|(?:reading|curve)s? (?:is|are) a floor|the cold side", blob), \
        "the cache calls a reading a floor or the air the cold side"


def test_sap_recipe_saturation():
    """Script 67 (HW.3): calcium oxalate saturation of the `01_02 §2.1` synthetic sap.

    Sanity is STRUCTURAL — the headline numbers are pinned by test_doc_cache_sync, and only a subset of what the
    docs quote is. Five things must hold:
      1. the verdict: every pre-verdict corner supersaturated, in both tests, under every constant reading evaluated;
      2. the window rests on the HARD BOUND, which needs no calcium or magnesium malate constant — so the margins
         the script computed must stay non-negative (they cover only the readings and the swept constants the
         script evaluates; a reading it never runs is invisible here), the sweep must still reach a strong
         constant, and the bound's window must stay the narrowest;
      3. the window moves the right way: more of the held ion leaves less room for the other;
      4. the malic-acid equation coefficients in the cache still reproduce the 25 °C constants in the cache — two
         transcriptions checked against each other, so an error made the same way in both passes; only the page
         image of the primary catches that;
      5. both points are what their derivations say — Q6 (⚖️ 2026-09-17, history): no oxalate, the other four at the
         geometric mid of the pre-verdict range; Q7 (⚖️ 2026-10-18, live): no oxalate, Ca · Mg at the geometric mid
         of the cache's measured trunk-base rows minus the excluded fertilized row, nitrate at its measured mid,
         malate at the cache's solve — and each prices a preparable medium: base positive and larger at the higher
         pH, potassium = KNO3 + base, gypsum undersaturated, buffer capacity positive. CANNOT catch: a wrong solve
         (`malic_solved_mM` is checked only against the point it rounds to, and the potassium it gives against the
         measured mid — a solve at the wrong pH or temperature that lands near that mid passes; the script asserts
         the solve itself), or a mis-transcribed row (only the page images in the scratch tree catch that).
    """
    path = CHEMISTRY / "sap_recipe_saturation.json"
    if not path.exists():
        pytest.skip("sap_recipe_saturation.json not computed")
    d = json.loads(path.read_text(encoding="utf-8"))
    per_test = d["q1_corners"]["per_test"]
    assert set(per_test) == {"coin", "accelerated"}
    for test, readings in per_test.items():
        for key, s in readings.items():
            assert s["every_corner_supersaturated"] and s["si_whewellite_min"] > 0.0, f"{test}/{key}"
            assert s["si_range_other_solids"]["gypsum CaSO4·2H2O"][1] < 0.0, "gypsum reached saturation"
    assert d["verification"]["hard_bound_min_si_margin_over_every_reading"] >= 0.0
    assert d["verification"]["hard_bound_min_si_margin_over_swept_malate_constants"] >= 0.0
    assert max(d["verification"]["dominance_sweep_log_k"]) >= 8.0, "the dominance sweep no longer reaches a strong constant"
    windows = d["q2_window"]["per_scenario"]
    for key, per_scenario in windows.items():
        for test in per_test:
            for fixed in ("Ca", "Ox"):
                limits = [w["partner_max_total_uM"] for w in per_scenario[test][fixed]]
                assert limits == sorted(limits, reverse=True), f"{key}/{test}/{fixed}: window not monotone"
                bound = [w["partner_max_total_uM"] for w in windows["hard_bound"][test][fixed]]
                assert all(b <= x * (1.0 + 1e-6) for b, x in zip(bound, limits, strict=True)), \
                    f"{key}/{test}/{fixed}: narrower than the hard bound"
    malic, t_k = d["constants"]["malic_acid"], 298.15
    for (a3, a1, a2), k25 in zip((malic["pk1_equation"], malic["pk2_equation"]), malic["k_25c_printed"], strict=True):
        assert abs(a3 / t_k + a1 + a2 * t_k + math.log10(k25)) < 2e-3, "malic-acid equation ≠ its printed constant"
    q6, q7 = d["q6_point_2026_09_17_superseded"], d["q7_revised_point"]
    for q in (q6, q7):
        assert q["recipe_mM"]["oxalic"] == 0.0, "oxalate stays out"
    for key, (lo, hi) in d["recipe_ranges_mM"].items():   # Q6 — history: the 2026-09-17 derivation
        if key != "oxalic":
            assert q6["recipe_mM"][key] == float(f"{math.sqrt(lo * hi):.2g}"), f"{key}: not the geometric mid"
    # Q7 — the live point re-derived from the rows the cache carries (the script asserts the same; this catches a cache
    # whose recorded rows and point disagree — a hand-edited cache or a script that stopped asserting).
    meas = q7["measured"]
    used = [r for k, r in meas["rows_mg_per_l"].items() if k not in meas["rows_excluded"]]
    assert set(meas["rows_excluded"]) == {"this_study_podzol_fertilized"}, meas["rows_excluded"]
    for key, ion in (("cacl2", "Ca"), ("mgso4", "Mg"), ("k_total", "K")):
        lo, hi = min(r[ion] for r in used), max(r[ion] for r in used)
        assert meas["trunk_base_mg_per_l"][key] == [lo, hi], key
        mid = math.sqrt(lo * hi) / {"Ca": 40.078, "Mg": 24.305, "K": 39.098}[ion]
        assert abs(meas["geometric_mid_mM"][key] - mid) < 1e-4, key
        if key != "k_total":
            assert q7["recipe_mM"][key] == float(f"{mid:.2g}"), f"{key}: not the measured trunk-base mid"
    no3 = meas["nitrate_mM"]
    assert q7["recipe_mM"]["kno3"] == float(f"{math.sqrt(no3[0] * no3[1]):.2g}"), "kno3: not the nitrate mid"
    assert q7["recipe_mM"]["malic"] == float(f"{meas['malic_solved_mM']:.2g}"), "malic: not the solve"
    assert abs(meas["potassium_total_at_point_mM"] - meas["geometric_mid_mM"]["k_total"]) < 0.02, \
        "the rounded malate moved potassium off the measured mid by more than rounding"
    for q in (q6, q7):
        for name, c in q["conditions"].items():
            base_lo, base_hi = c["base_koh_mM"]
            assert 0.0 < base_lo <= base_hi, name
            for k_total, base in zip(c["potassium_total_mM"], c["base_koh_mM"], strict=True):
                assert abs(k_total - (base + q["recipe_mM"]["kno3"])) < 2e-3, f"{name}: K+ total ≠ KNO3 + base"
            assert c["si_gypsum_max"] < 0.0 and c["buffer_capacity_mM_per_pH_25c"] > 0.0, name
        setpoint, side = q["conditions"]["setpoint"], q["conditions"]["side_series"]
        assert setpoint["ph"] > side["ph"] and setpoint["base_koh_mM"][0] > side["base_koh_mM"][1], \
            "more malic acid is dissociated at the higher pH, so it must take more base"
    vs = q7["against_point_2026_09_17_setpoint"]
    assert vs["ionic_strength_ratio"] < 1.0 and vs["buffer_capacity_ratio"] < 1.0 and vs["potassium_total_ratio"] < 1.0, vs
    assert (CHEMISTRY / "sap_recipe_saturation.png").stat().st_size > 10_000


def test_sap_recipe_q8_crown_twig_readings():
    """Script 67, Q8: the two crown-twig readings beside the broadleaf point (00_07 HW.3 (А)) — Soper 2018 and
    Schneider 1996 — re-derived from what the cache itself carries: the Soper means (µg/mL), Q8's dated medians and
    their read-off error. The read-off envelope is rebuilt HERE, independently of the script's: each end of each ion's
    range moved by −e, 0 or +e (the end itself, not one date — so a «re-take the extremes» rule would red here).

    CAN catch: a hand-edited mM, mid or ratio; a month counted inside or outside the dated beech range against the
    numbers; a count or a flip list that holds only on the nominal medians; a low month or a mid without it that
    disagrees with the means; a ±1 SD benchmark that is not erf(1/√2); an «upper arm only» label on a bar that does not
    reach the axis; a Schneider flag that disagrees with the dated nitrate the cache prints. CANNOT catch a mis-read
    figure — the means and the symmetric SDs are a transcription of Soper's Fig. 1 vectors, held only by the verifier's
    independent extraction in the scratch tree, and the three upper-arm-only Mg SDs not even by that (it checked them
    only as a share of the mean) — and it does not judge whether crown twigs may stand for the trunk base (the
    script's prose says they may not)."""
    import itertools
    path = CHEMISTRY / "sap_recipe_saturation.json"
    if not path.exists():
        pytest.skip("sap_recipe_saturation.json not computed")
    q8 = json.loads(path.read_text(encoding="utf-8"))["q8_broadleaf_point"]
    cr, med = q8["crown_twig_readings"], q8["measured"]["medians_by_date"]
    molar = {"K": 39.098, "Ca": 40.078, "Mg": 24.305}
    beech = {ion: (min(r[f"{ion}_mg_l"] for r in med.values()) / molar[ion], max(r[f"{ion}_mg_l"] for r in med.values()) / molar[ion])
             for ion in molar}
    s = cr["soper_2018"]
    months, upper = s["months"], {tuple(c) for c in s["sd_upper_arm_only"]}
    assert set(s["by_species"]) == {"Quercus rubra", "Quercus prinus", "Acer saccharum"}
    oak_in = oak_n = with_sd = 0
    shares, oak_within = [], []
    for sp, ions in s["means_ug_ml"].items():
        for ion, means in ions.items():
            mm = [v / molar[ion] for v in means]
            p = s["by_species"][sp][ion]
            assert p["monthly_mM"] == {m: round(x, 4) for m, x in zip(months, mm, strict=True)}, (sp, ion)
            mid = math.sqrt(min(mm) * max(mm))
            q8_mid = math.sqrt(beech[ion][0] * beech[ion][1])
            assert abs(p["q8_rule_mid_mM"] - mid) < 1e-4 and abs(p["over_q8_mid"] - mid / q8_mid) < 1e-3, (sp, ion)
            out = [m for m, x in zip(months, mm, strict=True) if not beech[ion][0] <= x <= beech[ion][1]]
            assert p["months_outside_dated_beech_range"] == out, (sp, ion)
            if sp.startswith("Quercus"):
                oak_n += len(months)
                oak_in += len(months) - len(out)
            for m, v, sd in zip(months, means, s["sd_ug_ml"][sp][ion], strict=True):
                within = None if sd is None else (v - sd) / molar[ion] <= q8_mid <= (v + sd) / molar[ion]
                assert p["q8_mid_within_one_sd"][m] == within, (sp, ion, m)
                if sd is not None:
                    with_sd += 1
                    shares.append(sd / v)
                    assert ((sp, ion, m) in upper) == (sd >= v), f"{sp} {ion} {m}: an upper-arm-only SD is one that reaches the mean"
                    if sp.startswith("Quercus"):
                        oak_within.append(within)
    assert s["oak_cells_inside_dated_beech_range"] == [oak_in, oak_n]
    assert s["oak_cells_q8_mid_within_one_sd"] == [sum(oak_within), len(oak_within)]
    assert s["sd_over_mean_range"] == [round(min(shares), 3), round(max(shares), 3)]
    assert s["cells_with_sd"] == [with_sd, 3 * 3 * len(months)]
    from scipy.stats import t as student_t
    cov = math.erf(1.0 / math.sqrt(2.0))
    n_tr = s["trees_per_species"]
    cov_t = 2.0 * student_t.cdf(1.0 / math.sqrt(1.0 + 1.0 / n_tr), n_tr - 1) - 1.0   # new tree in the SAMPLE mean ± SD
    assert n_tr == 8 and s["one_sd_coverage_if_normal"] == round(cov, 3) and s["one_sd_coverage_new_tree_t"] == round(cov_t, 3)
    assert s["oak_expected_within_if_normal"] == round(cov * len(oak_within), 1)
    assert s["oak_expected_within_new_tree_t"] == round(cov_t * len(oak_within), 1)
    assert s["cells_with_sd_at_or_above_mean"] == len(upper)
    # the read-off envelope, rebuilt from the cache's medians and error
    err = s["read_off_error_mg_l"]
    ends = {ion: [((min(r[f"{ion}_mg_l"] for r in med.values()) + a) / molar[ion],
                   (max(r[f"{ion}_mg_l"] for r in med.values()) + b) / molar[ion])
                  for a, b in itertools.product((-err[f"{ion}_mg_l"], 0.0, err[f"{ion}_mg_l"]), repeat=2)] for ion in molar}
    readings = [dict(zip(ends, c, strict=True)) for c in itertools.product(*ends.values())]
    assert s["read_off_readings"] == len(readings) == 9 ** 3

    def tally(rng):
        out = {}
        for sp, ions in s["means_ug_ml"].items():
            ins, wit = set(), set()
            for ion, means in ions.items():
                lo_, hi_ = rng[ion]
                mid_ = math.sqrt(lo_ * hi_)
                for m, v, sd in zip(months, means, s["sd_ug_ml"][sp][ion], strict=True):
                    if lo_ <= v / molar[ion] <= hi_:
                        ins.add(f"{ion} {m}")
                    if sd is not None and (v - sd) / molar[ion] <= mid_ <= (v + sd) / molar[ion]:
                        wit.add(f"{ion} {m}")
            out[sp] = (ins, wit)
        return out
    nominal, tallies = tally(beech), [tally(r) for r in readings]
    oaks = ("Quercus rubra", "Quercus prinus")
    oak_i = [sum(len(t[sp][0]) for sp in oaks) for t in tallies]
    oak_w = [sum(len(t[sp][1]) for sp in oaks) for t in tallies]
    assert s["oak_cells_inside_under_read_off"] == [min(oak_i), max(oak_i)]
    assert s["oak_cells_q8_mid_within_one_sd_under_read_off"] == [min(oak_w), max(oak_w)]
    for sp, t in s["tally_by_species"].items():
        ins, wit = [len(x[sp][0]) for x in tallies], [len(x[sp][1]) for x in tallies]
        assert t["cells_inside_dated_beech_range"][0] == len(nominal[sp][0]), sp
        assert t["cells_inside_under_read_off"] == [min(ins), max(ins)], sp
        assert t["cells_q8_mid_within_one_sd"][0] == len(nominal[sp][1]), sp
        assert t["cells_q8_mid_within_one_sd_under_read_off"] == [min(wit), max(wit)], sp
        assert t["cells_that_flip_under_read_off"] == {
            "inside": sorted({c for x in tallies for c in x[sp][0] ^ nominal[sp][0]}),
            "within_one_sd": sorted({c for x in tallies for c in x[sp][1] ^ nominal[sp][1]})}, sp

    def side(lo_r, hi_r):
        return "above" if lo_r > 1.0 else "below" if hi_r < 1.0 else "straddles"
    for sp, ions in s["means_ug_ml"].items():
        for ion, means in ions.items():
            p, mm = s["by_species"][sp][ion], [v / molar[ion] for v in means]
            q8s = [math.sqrt(r[ion][0] * r[ion][1]) for r in readings]
            loo = {}
            for out_m in months:   # every exclusion — a «lowest month only» would lift the mid one-sidedly
                rest = [x for m, x in zip(months, mm, strict=True) if m != out_m]
                loo[out_m] = math.sqrt(min(rest) * max(rest))
            assert p["q8_rule_mid_leave_one_month_out_mM"] == {m: round(v, 5) for m, v in loo.items()}, (sp, ion)
            assert p["leave_one_month_out_mM"] == [round(min(loo.values()), 5), round(max(loo.values()), 5)], (sp, ion)
            r_loo = (min(loo.values()) / max(q8s), max(loo.values()) / min(q8s))
            assert p["over_q8_mid_leave_one_month_out_under_read_off"] == [round(r_loo[0], 3), round(r_loo[1], 3)], (sp, ion)
            assert p["leave_one_month_out_side_under_read_off"] == side(*r_loo), (sp, ion)
            mid = math.sqrt(min(mm) * max(mm))
            r_mid = (mid / max(q8s), mid / min(q8s))
            assert p["over_q8_mid_under_read_off"] == [round(r_mid[0], 3), round(r_mid[1], 3)], (sp, ion)
            assert p["side_under_read_off"] == side(*r_mid), (sp, ion)
    n = cr["schneider_1996"]
    no3 = q8["measured"]["nitrate"]
    lo, hi = no3["range_mM"]
    assert n["dated_beech_nitrate_range_mM"] == [lo, hi] and n["dated_beech_nitrate_mid_mM"] == no3["geometric_mid_mM"]
    assert n["inside_dated_beech_range"] == (lo <= n["nitrate_mM"][0] and n["nitrate_mM"][1] <= hi)
    assert n["below_point_mid"] == (n["nitrate_mM"][1] < no3["geometric_mid_mM"])
    assert ("no evidence against the point" in n["why_a_reading_not_a_point"]) == n["inside_dated_beech_range"]


# ── Constants consistency ──

def test_constants_importable():
    """Verify shared constants module can be imported."""
    import sys
    sys.path.insert(0, str(REPO / "tools/in_silico"))
    from lib.constants import (
        BASELINE_DELTA_T_S,
        F_CONST,
        J_MAX_25C,
        J_MAX_25C_SD,
        KM_GLUCOSE,
        R_GAS,
    )
    assert abs(F_CONST - 96485.33) < 1
    assert abs(R_GAS - 8.314) < 0.01
    assert BASELINE_DELTA_T_S == 60
    assert KM_GLUCOSE == 13.9
    assert abs(J_MAX_25C - 881e-6) < 1e-6
    # ⛔ These two are NOT independent literals, so do not pin them as such: the asymptote is DERIVED
    # through K_M from the same Zafar 2012 Table-1 row (dgrGcGDH, 520 ± 20 µA/cm² at 20 mM). Pinning
    # the RELATION reds when one is moved without re-deriving the other (00_07 HW.5.IS).
    j_from_km = 520e-6 * (KM_GLUCOSE + 20.0) / 20.0
    assert abs(J_MAX_25C - j_from_km) < 1e-6, (J_MAX_25C, j_from_km)
    # …and its 1σ is propagated from the source's own error bars, not typed:
    sd_propagated = (((KM_GLUCOSE + 20.0) / 20.0 * 20e-6) ** 2 + (520e-6 / 20.0 * 3.1) ** 2) ** 0.5
    assert abs(J_MAX_25C_SD - sd_propagated) < 1e-6, (J_MAX_25C_SD, sd_propagated)


def test_no_cache_records_a_machine_path():
    """A cache records a path relative to the repo root, never by this machine's absolute path.
    Two committed caches — 32b's and 96's — carried the home directory into the paper-SI bundle until 2026-10-19, and
    the three chain caches would have on their first commit.
    CAN catch: in any COMMITTED cache JSON, a POSIX path under a machine root (/Users · /home · /private · /tmp · /var ·
    /opt · /Volumes · /mnt · /root) or a Windows drive path, anywhere in a string. CANNOT catch: a path under another root,
    or a relative path that resolves nowhere."""
    import subprocess
    pattern = re.compile(r'(?<![\w.])/(?:Users|home|private|tmp|var|opt|Volumes|mnt|root)/|\b[A-Za-z]:[\\/]{1,2}[\w.-]')
    listed = subprocess.run(["git", "-C", str(REPO), "ls-files", "-z", "--", "tools/in_silico/cache/*.json",
                             "tools/in_silico/cache/**/*.json"], capture_output=True, check=True).stdout.decode().split("\0")
    hits = [f for f in listed if f and pattern.search((REPO / f).read_text(encoding="utf-8"))]
    assert listed and not hits, f"caches recording a machine path: {hits}"


# ── Constants vs documentation consistency ──

def test_constants_match_mechanical_output():
    """Pin the mechanical caches to the constants their scripts were run from.

    ⚠️ Says what it CAN and CANNOT catch (in-silico §When Modifying #8). CATCHES: a constant
    edited in `lib/constants.py` while the committed cache still carries the value the script
    computed from the OLD one — i.e. an edit without the re-run its consumers need. Does NOT
    catch a value that is arithmetically right but bound to the WRONG REFERENT (`HW.45`), and
    does NOT judge the canon: doc↔cache is `test_doc_cache_sync`'s axis, a different pin. Born of the
    2026-09-21 mutation measurement (00_07 DOC-T.117): each of these constants reaches a committed
    cache field and each cache is densely pinned to canon by `test_doc_cache_sync` — yet editing the
    constant reddened NOTHING, because a doc↔cache pin cannot see a cache that was never re-run.

    ⛔ `D_BUS_ROD_MM` is deliberately ABSENT and must stay absent: pinning the frozen anchor geometry
    mirrored in this file was MEASURED and REFUSED (⚖️ founder 2026-09-09, `HW.45`, `00_06 §2`) —
    both live discrepancies of that class carried a TRUE canon number under a foreign referent, so
    every form of the pin is green on them. Adding it here rebuilds what was declined.
    """
    import sys
    sys.path.insert(0, str(REPO / "tools/in_silico"))
    from lib.constants import (
        SLM_MIN_WALL_DEFAULT_MM,
        SWAY_F0_HZ_HIGH_READING,
        SWAY_F0_HZ_LOW_READING,
    )

    # The two named readings are a BRACKET, and both ends carry the cycle budget (in-silico
    # §When Modifying #11) — pinning one end would turn a bracket into a point in disguise.
    wind = json.loads((MECHANICAL / "wind_duty_cycle.json").read_text())
    assert tuple(wind["sway_frequency"]["low_reading_hz"]) == tuple(SWAY_F0_HZ_LOW_READING)
    assert wind["sway_frequency"]["high_reading_hz"] == SWAY_F0_HZ_HIGH_READING

    # `52` writes the print floor in mm (its µm twin left with `66`, cut by Б2).
    z_stack = json.loads((MECHANICAL / "z_stack_tolerance.json").read_text())
    assert z_stack["collar_radial_budget"]["printability_floor_mm"] == SLM_MIN_WALL_DEFAULT_MM


def test_delta_t_aux_power_cache_on_ratified_window():
    """Pin script 63's cache to the EDLC window it must be computed from (00_07 HW.37 → HW.42).

    Born of a ratified derate that never reached the model: `VBAT_OV` went to 4.822 V on 2026-09-09
    while 63 kept dividing a typed 3.87 J built on the part's 5.5 V rating — green across the suite,
    because nothing tied that literal to `VBAT_OV`. The window is now DERIVED in `lib/constants.py`.
    CATCHES: (a) a C / VBAT_OV / VBAT_OK / η_buck edit without re-running 63 (the cached window and
    every absolute delta_t still carry the old one); (b) an absolute delta_t that is not the VSTOR
    window over P·η — e.g. the post-buck window back in the charging role, where η_buck does not
    act; (c) a percentage shift that stops being its window-FREE closed form — HW.42's verdict rests
    on the shift not depending on the window. Does NOT catch: a doc quoting a different window (canon's own row,
    `02_03 §8`, left with the cut of 2026-12-24, and its pin with it), nor which floor — VBAT_OK ON or OFF — is right.
    """
    import sys
    sys.path.insert(0, str(REPO / "tools/in_silico"))
    from lib.constants import (
        C_EDLC_F,
        EDLC_WINDOW_USABLE_J,
        EDLC_WINDOW_VSTOR_J,
        ETA_BUCK_ACTIVE,
        VBAT_OK_ON_V,
        VBAT_OV_RATIFIED_V,
    )

    data = json.loads((KINETICS / "delta_t_aux_power_sensitivity.json").read_text())
    const = data["constants"]
    assert const["C_EDLC_F"] == C_EDLC_F
    assert const["VBAT_OV_V"] == VBAT_OV_RATIFIED_V
    assert const["VBAT_OK_ON_V"] == VBAT_OK_ON_V
    assert const["eta_buck_active"] == ETA_BUCK_ACTIVE
    assert const["E_window_vstor_J"] == EDLC_WINDOW_VSTOR_J
    assert const["E_window_usable_J"] == EDLC_WINDOW_USABLE_J

    e_j = const["E_window_vstor_J"]
    for name, season in data["seasons"].items():
        p_gen_w, eta = season["P_gen_uW"] * 1e-6, season["eta_boost"]
        assert season["delta_t_baseline_s"] == pytest.approx(e_j / (p_gen_w * eta), abs=0.006), name
        for row in season["sweep"]:
            p_aux_uw = row["P_aux_uW"]
            assert row["delta_t_A_s"] == pytest.approx(e_j / ((p_gen_w + p_aux_uw * 1e-6) * eta), abs=0.006)
            assert row["pct_shift_A"] == pytest.approx(
                p_aux_uw / (season["P_gen_uW"] + p_aux_uw) * 100.0, abs=0.0051), (name, p_aux_uw)
            assert row["pct_shift_B"] == pytest.approx(
                p_aux_uw / (season["P_gen_uW"] * eta + p_aux_uw) * 100.0, abs=0.0051), (name, p_aux_uw)


def test_shared_lib_modules():
    """Verify all shared lib modules importable."""
    import sys
    sys.path.insert(0, str(REPO / "tools/in_silico"))
    from lib.constants import REPO_ROOT

    # навмисний import-smoke: тест падає на ImportError, якщо lib/ не експортує символ
    from lib.utils import banner  # noqa: F401
    assert REPO_ROOT.exists()


# ── Script existence ──

EXPECTED_SCRIPTS = [
    # The anchor-mechanics block and its successors. A curated list, not the roster (`ls scripts/`
    # is): it guards against a listed script vanishing, and says nothing about unlisted ones.
    "51_gusak_degradation_model.py",
    "52_z_stack_tolerance.py",
    "55_bus_mechanical.py",
    "57_gdl_breakthrough.py",
    "58_thermal_install_field.py",
    "62_wind_duty_cycle.py",
    "63_delta_t_aux_power_sensitivity.py",
    "67_sap_recipe_saturation.py",
    "68_bus_contact_equilibrium.py",
    "71_capsule_thermal_envelope.py",
    "74_site_rain_dew.py",
]


@pytest.mark.parametrize("script", EXPECTED_SCRIPTS)
def test_script_exists(script):
    path = REPO / "tools/in_silico/scripts" / script
    assert path.exists(), f"Missing script: {script}"
    assert path.stat().st_size > 500, f"Script too small: {script}"


def test_anchor_torque_path_invariants():
    """77 (HW.26): invariants that hold whatever the inputs move to.

    CAN catch: a sign flip in the thermal term (the floor would grip at +40 °C instead of opening a gap); a
    capacity that stops being μ·P_c·2π·a²·ℓ (the PEEK cap and the friction would part); a threshold that stops
    rising with μ and with the band; the summer extreme not costing capacity at the band top.
    CANNOT catch: whether the wind torsion is large — no measured value is read by 77 — nor whether μ is right
    (an unmeasured bracket); those are its declared ceilings.
    """
    d = json.loads((MECHANICAL / "anchor_torque_path.json").read_text(encoding="utf-8"))
    v, rows = d["verdict"], d["grid"]
    assert v["wind_path_exists"] is True
    assert v["capacity_zero_at_band_floor_at_summer_extreme"] is True
    hot_floor = [r for r in rows if r["temperature_C"] == 40.0 and r["band_edge"] == "band floor"]
    assert hot_floor and all(r["P_c_relaxed_MPa"] == 0.0 and r["tau_s_star_MPa"] == 0.0 for r in hot_floor)
    for r in rows:
        assert abs(r["peek_bore_shear_cap_MPa"] - r["mu"] * r["P_c_relaxed_MPa"]) < 1e-3
    def tau(t, edge, mu, ins):
        return next(r["tau_s_star_MPa"] for r in rows if (r["temperature_C"], r["band_edge"], r["mu"],
                                                          r["insertion_mm"]) == (t, edge, mu, ins))
    mus = sorted({r["mu"] for r in rows})
    ins = sorted({r["insertion_mm"] for r in rows})
    for t, edge, l_s in itertools.product((20.0, 40.0), ("band top",), ins):
        assert tau(t, edge, mus[0], l_s) < tau(t, edge, mus[-1], l_s)
    for mu, l_s in itertools.product(mus, ins):
        assert tau(20.0, "band floor", mu, l_s) < tau(20.0, "band top", mu, l_s)
        assert tau(40.0, "band top", mu, l_s) < tau(20.0, "band top", mu, l_s)


def test_anchor_torque_path_wind_bracket_invariants():
    """77 Q2 (HW.26): the wind bracket at its CAP, re-derived from its own fields and lib, never typed.

    CAN catch: a broken link of the chain γ = τ_cap/G_LT → Δθ = ½·γ·Δx/R → slip = Δθ·a_s → hex threshold
    c* = Δθ·s/(2√3) → preload-free band Δθ/(√3·Δα) (mutation: Δθ ×10 in wind_bracket() reds on the Δθ identity); the
    sleeve decay length λ = √(G_PEEK·J/4πG_LT·a²) and the rigid-part ceiling it carries (λ ≪ the sleeve length); the
    bark-end peak factor (l2 + l1/2)/Δx and every figure it scales; the rigid-demand flag disagreeing with the grid's
    τ_s*; the hex at the WRITTEN MAXIMUM clearance of 01_01 §4.3 C engaging even at the bark-end peak (mutation:
    C_HEX_MAX_RADIAL_CLEARANCE_M 0.05e-3 → 0.002e-3 reds on «c* < clearance»); the thermal swing no longer exceeding
    the peak threshold; the strain factors the verdict quotes as its margins.
    CANNOT catch: whether the Wood Handbook values are right for P. sylvestris (US pines, species means), whether the
    12 % G_LT/E_L ratio holds for green wood, how much the compliant parts lower the demand (only that they do), how
    compliant the gyroid really is (the factor is carried at its rigid limit), or how large τ_s is under ordinary
    wind — the declared ceilings.
    """
    import sys
    sys.path.insert(0, str(REPO / "tools/in_silico"))
    from lib.constants import ALLOY_BASELINE, ALLOY_PROPERTIES, ALPHA_PEEK_1K, E_PEEK_PA, NU_PEEK, R_INTERFACE_M
    d = json.loads((MECHANICAL / "anchor_torque_path.json").read_text(encoding="utf-8"))
    g, w, rows = d["geometry"], d["wind_bracket"], d["grid"]
    d_alpha = ALPHA_PEEK_1K - ALLOY_PROPERTIES[ALLOY_BASELINE]["alpha_1K"]
    s_hex = w["hex_across_flats_mm"] * 1e-3
    assert abs(s_hex - 2.0 * g["shank_radius_m"] * math.cos(math.radians(30.0))) < 1e-6
    for sp in w["species"]:
        gamma = sp["tau_cap_MPa"] / sp["G_LT_green_est_MPa"]
        assert abs(sp["surface_shear_strain_at_cap"] - gamma) < 1e-5
        dtheta = 0.5 * gamma * g["centroid_separation_m"] / g["stem_radius_m"]
        assert abs(sp["rotation_gyroid_vs_sleeve_rad"] - dtheta) < 1e-6
        assert abs(sp["slip_at_shank_surface_um"] - dtheta * g["shank_radius_m"] * 1e6) < 0.02
        assert abs(sp["hex_engages_below_radial_clearance_um"] - dtheta * s_hex / (2.0 * math.sqrt(3.0)) * 1e6) < 0.02
        assert abs(sp["engagement_band_without_preload_K"] - dtheta / (math.sqrt(3.0) * d_alpha)) < 0.1
        a2 = g["sleeve_outer_radius_m"]
        j = 0.5 * math.pi * (a2 ** 4 - R_INTERFACE_M ** 4)
        lam = math.sqrt(E_PEEK_PA / (2.0 * (1.0 + NU_PEEK)) * j / (4.0 * math.pi * sp["G_LT_green_est_MPa"] * 1e6 * a2 ** 2))
        assert abs(sp["sleeve_torsional_decay_length_mm"] - lam * 1e3) < 0.02
        assert lam < 0.2 * g["sleeve_length_m"]      # the rigid-part ceiling is real: the sleeve follows its local wood
    tau_star_max = max(r["tau_s_star_MPa"] for r in rows)
    assert w["rigid_part_demand_at_cap_exceeds_every_tau_s_star"] is (tau_star_max < w["tau_cap_MPa_range"][0])
    l1, l2, dx = g["gyroid_length_m"], g["sleeve_length_m"], g["centroid_separation_m"]
    pk = w["bark_end_peak_factor"]
    assert abs(pk["rigid_gyroid"] - (l2 + l1 / 2.0) / dx) < 1e-3 and abs(pk["compliant_gyroid"] - l2 / dx) < 1e-3
    assert pk["compliant_gyroid"] < pk["rigid_gyroid"]
    for peak_key, centroid_key, tol in (("slip_at_bark_end_um_range", "slip_at_shank_surface_um_range", 0.05),
                                        ("hex_engages_below_radial_clearance_um_bark_end_range",
                                         "hex_engages_below_radial_clearance_um_range", 0.05),
                                        ("engagement_band_without_preload_K_bark_end_range",
                                         "engagement_band_without_preload_K_range", 0.5)):
        for k in (0, 1):
            assert abs(w[peak_key][k] - w[centroid_key][k] * pk["rigid_gyroid"]) < tol
    c_peak = w["hex_engages_below_radial_clearance_um_bark_end_range"][1]
    band_peak = w["engagement_band_without_preload_K_bark_end_range"][1]
    span = w["thermal_range_C"][1] - w["thermal_range_C"][0]
    assert c_peak < w["c_hex_max_radial_clearance_um"]      # the decisive half of ground (2): the written hex never engages
    assert w["hex_clearance_thermal_swing_um"] > c_peak
    assert band_peak < span
    assert abs(w["strain_factor_to_engage_written_hex_at_bark_end"] - w["c_hex_max_radial_clearance_um"] / c_peak) < 0.02
    assert abs(w["strain_factor_to_fill_forest_span_at_bark_end"] - span / band_peak) < 0.02
    assert w["ordinary_wind"]["tau_s_MPa"] is None


def test_flange_cambium_heat_invariants():
    """78 (HW.6): orderings the physics fixes whatever the inputs move to.

    CAN catch: a broken scheme (its own closed-form check, recorded in the cache); thinner bark not running hotter;
    a darker finish not running hotter; sun not beating shade; the flange-driven column running colder than bark
    without it under a crown (the capsule is never below air); the cambium exceeding the surface that drives it;
    a dead-bark floor outside the bracket's thin end.
    CANNOT catch: whether 50 °C is the right gate (58's isotherm), nor sunlit bark or frost — the declared ceilings.
    """
    d = json.loads((THERMAL / "flange_cambium_heat.json").read_text(encoding="utf-8"))
    v, runs, ref = d["verdict"], d["runs"], d["reference_no_flange_surface_at_air"]
    assert d["scheme_check_rel_error"] < 0.01
    cell = {(r["case"], r["alpha"], r["wind_k"], r["bark_side"]): r["cambium_max_C"] for r in runs}
    alphas, winds = d["inputs"]["alphas"], d["inputs"]["wind_k"]
    for case, k in itertools.product(d["inputs"]["cases"], winds):
        for a in alphas:
            assert cell[(case, a, k, "thin")] > cell[(case, a, k, "thick")]
            assert cell[("sunlit", a, k, "thin")] >= cell[("shaded", a, k, "thin")]
        for side in ("thin", "thick"):
            row = [cell[(case, a, k, side)] for a in alphas]
            assert row == sorted(row)
            assert cell[("shaded", alphas[0], k, side)] >= ref[side]["cambium_max_C"]
    assert all(r["cambium_max_C"] <= r["flange_max_C"] for r in runs)
    floor = v["dead_bark_floor_mm_at_specified_alpha"]
    assert floor is None or 0.0 <= floor <= d["bark"]["thin_mm"]
    a_star = v["alpha_crossing_sunlit_still_air"]
    assert a_star["thin"] is None or a_star["thick"] is None or a_star["thin"] <= a_star["thick"]


def test_flange_cambium_heat_low_h_c_reading():
    """78's second h_c reading (h_c × 0.7, the band 71 counts in its own uncertainty), against physics and against 111.

    CAN catch: a lower h_c not running hotter at every α and on both bark sides; a crossing at a HIGHER α than the
    nominal one; a dead-bark floor thinner than the nominal one; the α sweep not rising; the block's scale not 71's
    cached sensitivity scale; and — across two scripts — 78's α 0.50 thin-contact maximum at × 0.7 not equal to 111's
    no-window cell at × 0.7 (the same column reached by two code paths).
    CANNOT catch: whether × 0.7 is the right end of the band (71's own ceiling), nor anything the nominal test covers.
    """
    d = json.loads((THERMAL / "flange_cambium_heat.json").read_text(encoding="utf-8"))
    c71 = json.loads((THERMAL / "capsule_envelope.json").read_text(encoding="utf-8"))
    low, v = d["verdict"]["h_c_x0_7"], d["verdict"]
    assert low["h_c_scale"] == c71["hot_bound_h_c_sensitivity"]["h_c_scale"]
    alphas = [f"{a:.2f}" for a in d["inputs"]["alphas"]]
    nominal = {(r["alpha"], r["bark_side"]): r["cambium_max_C"] for r in d["runs"]
               if r["case"] == "sunlit" and r["wind_k"] == 0.0}
    for side in ("thin", "thick"):
        row = [low["cambium_max_C_sunlit_still_by_alpha"][side][a] for a in alphas]
        assert row == sorted(row)
        for a, x in zip(d["inputs"]["alphas"], row, strict=True):
            assert x >= nominal[(a, side)], (side, a)
        lo_x, nom_x = low["alpha_crossing_sunlit_still_air"][side], v["alpha_crossing_sunlit_still_air"][side]
        assert lo_x is not None and (nom_x is None or lo_x <= nom_x), (side, lo_x, nom_x)
    for side in ("thin",):
        assert low["cambium_max_C_sunlit_still_by_alpha"][side][alphas[0]] == low["specified_alpha_thin"]["cambium_max_C"]
    f_lo, f_nom = low["dead_bark_floor_mm_at_specified_alpha"], v["dead_bark_floor_mm_at_specified_alpha"]
    assert f_lo is None or f_nom is None or f_lo >= f_nom
    pv = json.loads((THERMAL / "pv_window_thermal.json").read_text(encoding="utf-8"))
    assert pv["crossing_worst_cell_thin_sunlit_still"]["1.00"]["h_c_x0_7"]["cambium_max_C_at_no_window"] == \
        low["cambium_max_C_sunlit_still_by_alpha"]["thin"][alphas[0]]


def test_flange_cambium_frost_invariants():
    """79 (HW.6, the frost half): areas, sky, gates and the declared directions re-derived from the cache and the CEMs.

    CAN catch: a fin ratio not equal to its areas over the ring (mutation: the band dropped from the tied fin reds on
    the tied ratio); a ring or band not read from the flange and sleeve CEMs, or a capsule area that has drifted from
    71's cache; the Brutsaert units turned; any of the three scheme gates past its threshold; a regime summary that is
    not the min/max of its own runs; a verdict text whose sign words disagree with the medians it quotes; the
    directions the docstring declares — overcast colder under the flange than clear, diffuse sun colder than none, the
    median monotone along the coupling axis, the store and trunk sensitivities raising the tied tail, and equal h_c
    turning the clear-sky tied median colder — failing in any cell.
    CANNOT catch: whether ε, F, α_bark or the trunk correlation are right for this site, real cloud cover, beam sun,
    the real radome↔flange coupling, snow, or any frost-injury threshold — the declared ceilings.
    """
    d = json.loads((THERMAL / "flange_cambium_frost.json").read_text(encoding="utf-8"))
    ar, runs, reg, v = d["areas"], d["runs"], d["regimes"], d["verdict"]
    fl = json.loads((REPO / "tools/cad/cem/cathode_flange.json").read_text(encoding="utf-8"))
    sl = json.loads((REPO / "tools/cad/cem/zone2_sleeve.json").read_text(encoding="utf-8"))
    d_fl, wound = fl["flange_diameter_mm"], sl["bore_diameter_mm"] + 2.0 * sl["wall_thickness_mm"]
    ring = math.pi / 4.0 * (d_fl ** 2 - wound ** 2)
    band = math.pi * d_fl * fl["flange_thickness_mm"]
    a_exp = json.loads((THERMAL / "capsule_envelope.json").read_text(encoding="utf-8"))["geometry"]["a_exp_mm2"]
    assert abs(ar["contact_ring_mm2"] - ring) < 0.01 and abs(ar["flange_band_mm2"] - band) < 0.01
    assert abs(ar["capsule_exposed_mm2"] - a_exp) < 0.01
    assert abs(ar["fin_ratio"]["decoupled"] - band / ring) < 1e-3
    assert abs(ar["fin_ratio"]["tied"] - (band + a_exp) / ring) < 1e-3
    unit = d["inputs"]["brutsaert"]["unit_check"]
    assert 0.6 < unit["emissivity_at_10hPa_283K"] < 0.9 and unit["same_with_e_in_Pa"] > 1.0
    assert d["scheme_check_rel_error"] < 0.02 and d["diurnal_check_cambium_min_error_K"] < 0.05
    assert d["timestep_check"]["daily_min_err_K"] <= 0.15 and d["timestep_check"]["shift_err_K"] <= 0.05
    cell = {(r["regime"], r["coupling"], r["wind_k"], r["bark_side"]): r["shift_K"] for r in runs}
    regimes = [x["name"] for x in d["inputs"]["regimes"]]
    for name in regimes:
        for cp in ("decoupled", "tied"):
            med = [s["median"] for (rg, c, _, _), s in cell.items() if rg == name and c == cp]
            assert reg[name][cp]["median_K_range"] == [min(med), max(med)]
            assert reg[name][cp]["max_K"] == max(s["max"] for (rg, c, _, _), s in cell.items() if rg == name and c == cp)
    for (rg, cp, k, side), s in cell.items():
        assert s["min"] <= s["median"] <= s["p95"] <= s["max"]
        if cp == "tied":
            assert s["median"] >= cell[(rg, "decoupled", k, side)]["median"]          # monotone along the coupling axis
            sky, sun = rg.split("_", 1)
            if sky == "clear":
                assert cell[(f"overcast_{sun}", cp, k, side)]["median"] > s["median"]   # cloud: colder under the flange
            if sun == "no_sun":
                assert cell[(f"{sky}_diffuse_sun", cp, k, side)]["median"] > s["median"]  # sun: colder under the flange
    for name in regimes:
        lo, hi = reg[name]["tied"]["median_K_range"]
        assert v["tied_median_K_range_by_regime"][name] == [lo, hi]
        assert f"{lo:+.1f}…{hi:+.1f} K" in v["text"]
    base = cell[("clear_no_sun", "tied", 0.0, "thin")]
    sens = d["sensitivity_thin_bark_still_air_clear_no_sun"]
    for name in ("sapwood_190mm", "trunk_height_0.3m"):
        assert sens[name]["tied"]["max"] > base["max"]                 # the docstring's declared direction
    assert sens["capsule_h_c_as_bark"]["tied"]["median"] > base["median"]   # the mechanism: h_c, not area
    mech = d["mechanism"]
    assert mech["bark"]["equilibrium_minus_air_K"] < mech["capsule"]["equilibrium_minus_air_K"] < 0.0
    assert mech["capsule"]["h_c_W_m2K"] > mech["bark"]["h_c_W_m2K"]


def test_flange_cambium_frost_real_cloud_sits_between_the_ends():
    """79's real-cloud block (2026-10-12): ERA5 cover mixes the clear and overcast ends through two long-wave forms.

    CAN catch: a cloud form that leaves the bracket of the two sky ends it mixes (per cell: clear ≤ B82 ≤ linear ≤
    overcast medians, at both sun ends — B82 at C 0.22 stays below the linear mix for every clear-sky emissivity the
    winter carries, 0.62–0.76); a colder-share that is not a share or disagrees with the sign of its median; a month
    split that loses frost days or months; a summary not the min/max of its own runs; a verdict that stopped quoting
    the shares. CANNOT catch: which form holds at the site, or whether ERA5 total cover is the right cloud measure
    for either — the declared role substitution.
    """
    d = json.loads((THERMAL / "flange_cambium_frost.json").read_text(encoding="utf-8"))
    rc, base = d["real_cloud"], {(r["regime"], r["coupling"], r["wind_k"], r["bark_side"]): r for r in d["runs"]}
    cl = {(r["regime"], r["coupling"], r["wind_k"], r["bark_side"]): r for r in rc["runs"]}
    assert 0.0 <= rc["climate"]["winter_share_below_0.2"] <= 1.0 and 0.0 <= rc["climate"]["winter_share_above_0.8"] <= 1.0
    for (rg, cp, k, side), r in cl.items():
        sun = "no_sun" if rg.endswith("no_sun") else "diffuse_sun"
        meds = [base[(f"clear_{sun}", cp, k, side)]["shift_K"]["median"], cl[(f"cloud_b82_{sun}", cp, k, side)]["shift_K"]["median"],
                cl[(f"cloud_linear_{sun}", cp, k, side)]["shift_K"]["median"], base[(f"overcast_{sun}", cp, k, side)]["shift_K"]["median"]]
        assert meds == sorted(meds), ((rg, cp, k, side), meds)
        assert 0.0 <= r["colder_share"] <= 1.0
        assert 0.0 <= r["warmer_share"] <= 1.0 - r["colder_share"] + 1e-9, r
        if r["shift_K"]["median"] > 0.1:     # the dead band (COLDER_BAND_K) separates the share from the median's sign
            assert r["colder_share"] > 0.5, r
        if r["shift_K"]["median"] < -0.1:
            assert r["warmer_share"] > 0.5, r
        assert sum(m["frost_days"] for m in r["by_month"].values()) == r["shift_K"]["frost_days"]
        assert set(r["by_month"]) <= {str(m) for m in range(1, 13)}
    for name, by_cp in rc["regimes"].items():
        for cp, s in by_cp.items():
            rows = [r for (rg, c, _, _), r in cl.items() if rg == name and c == cp]
            assert s["median_K_range"] == [min(r["shift_K"]["median"] for r in rows), max(r["shift_K"]["median"] for r in rows)]
            assert s["colder_share_range"] == [min(r["colder_share"] for r in rows), max(r["colder_share"] for r in rows)]
            if cp == "tied":
                lo, hi = s["colder_share_range"]
                assert f"{lo:.0%}–{hi:.0%}" in d["verdict"]["text"], name


def test_flange_cambium_frost_beam_by_azimuth():
    """79's beam block (2026-10-14): open-field ERA5 DNI on a trunk face swept over the face's azimuth.

    CAN catch: the sun off the data's clock (at the declared convention no DNI energy may fall in hours the sun never
    clears the horizon, and every ½- or 1-hour shift must hold some — mutation: the UTC offset's sign flipped moves
    sunrise DNI into the dark and reds here); a solar series off the obliquity, the equation-of-time extremes or the
    June noon; silhouette coefficients not re-derivable from the flange CEM and 71's capsule geometry; the beam
    timestep check past its gates on either window, or a warm window in which no flange hour crosses DEHARDEN_C (its
    hour gate would be vacuous); a north face that does not reproduce the diffuse-only cell it rides on (the winter
    beam barely reaches it); the declared directions failing in any cell — the shift and the bark's hours above
    DEHARDEN_C not rising from north through east and west to south, a winter total with the flange spot above it
    more often than the bark beside it, the coldest hour under the flange not warmer on the south face than on the
    north; a south-minus-north floor or a list of month exceptions that is not re-derivable from the runs; a month
    split that loses hours; a summary not the min/max of its runs; a verdict that stopped quoting the north and south
    medians and the south hours, or that stopped saying the axis does not choose an azimuth by itself; the series
    timestep check past the shift band anywhere in the 30 years.
    CANNOT catch: crown, neighbour or horizon shading (open-field DNI is the upper end of beam), whether ERA5 DNI holds
    at trunk height, the real coupling, or a dose behind the hour counts. Ground-reflected light — the next test.
    """
    d = json.loads((THERMAL / "flange_cambium_frost.json").read_text(encoding="utf-8"))
    bs = d["beam_sun"]
    clock = bs["sun_clock_check_dni_share_in_sun_down_hours"]
    assert clock["+0.0"] == 0.0 and all(v > 1e-4 for k, v in clock.items() if k != "+0.0"), clock
    g = bs["sun_geometry_check"]
    assert all(abs(abs(x) - 23.44) < 0.1 for x in g["declination_deg"])
    assert abs(g["equation_of_time_min"][0] + 14.2) < 0.3 and abs(g["equation_of_time_min"][1] - 16.4) < 0.3
    assert abs(g["june_noon_altitude_deg"] - (90.0 - bs["site"]["lat_deg"] + 23.44)) < 0.1
    fl = json.loads((REPO / "tools/cad/cem/cathode_flange.json").read_text(encoding="utf-8"))
    g71 = json.loads((THERMAL / "capsule_envelope.json").read_text(encoding="utf-8"))["geometry"]
    side_band = fl["flange_diameter_mm"] * fl["flange_thickness_mm"]
    a_tied = math.pi * side_band + g71["a_exp_mm2"]
    proj = bs["silhouette_per_fin_area_cos_sin"]
    assert proj["bark"] == [1.0, 0.0] and proj["decoupled"][0] == 0.0 and abs(proj["decoupled"][1] - 1.0 / math.pi) < 1e-5
    assert abs(proj["tied"][0] - math.pi * g71["dome_diameter_mm"] ** 2 / 4.0 / a_tied) < 1e-4
    assert abs(proj["tied"][1] - (g71["dome_diameter_mm"] * g71["h_over_bark_mm"] + side_band) / a_tied) < 1e-4
    for ts in bs["timestep_check"].values():
        assert ts["daily_min_err_K"] <= 0.15 and ts["shift_err_K"] <= 0.05 and ts["daily_max_err_K"] <= 0.2
        for c, ref in ts["hours_above_deharden_reference"].items():
            assert abs(ts["hours_above_deharden"][c] - ref) <= max(2, 0.02 * ref), (c, ts)
    warm = bs["timestep_check"]["warmest_winter_hour"]["hours_above_deharden"]
    assert any(v for c, v in warm.items() if not c.endswith("/bark")), warm
    for name, v in bs["timestep_check_series"].items():
        assert v["shift_err_K_max"] <= 0.05 and v["frost_day_pairs"] > 0, (name, v)
    cell ={(r["form"], r["azimuth_deg"], r["coupling"], r["wind_k"], r["bark_side"]): r for r in bs["runs"]}
    diffuse = {(r["regime"], r["coupling"], r["wind_k"], r["bark_side"]): r["shift_K"]["median"] for r in d["real_cloud"]["runs"]}
    for (form, a, cp, k, side), r in cell.items():
        h = r["winter_hours_above_deharden"]
        assert h["flange"] <= h["no_flange"], r
        for key in ("no_flange", "flange"):
            assert sum(m[key] for m in r["winter_hours_above_deharden_by_month"].values()) == h[key]
        if a == 0:
            assert abs(r["shift_K"]["median"] - diffuse[(f"cloud_{form}_diffuse_sun", cp, k, side)]) <= 0.02, r
            run = [cell[(form, az, cp, k, side)] for az in (0, 90, 180)], [cell[(form, az, cp, k, side)] for az in (0, 270, 180)]
            for path in run:
                for key in (lambda x: x["shift_K"]["median"], lambda x: x["winter_hours_above_deharden"]["no_flange"]):
                    vals = [key(x) for x in path]
                    assert vals == sorted(vals), (form, cp, k, side, vals)
    for cp in ("decoupled", "tied"):
        dd = [cell[(f, 180, cp, k, sd)]["cambium_min_C"]["flange"] - cell[(f, 0, cp, k, sd)]["cambium_min_C"]["flange"]
              for (f, a, c, k, sd) in cell if a == 0 and c == cp]
        assert bs["coldest_hour_under_flange_south_minus_north_K"][cp] == [round(min(dd), 2), round(max(dd), 2)]
        assert min(dd) > 0.0, cp          # in absolute terms the beam warms the spot — the declared reading
    exceptions = [(r["form"], r["azimuth_deg"], r["coupling"], r["wind_k"], r["bark_side"], mo)
                  for r in bs["runs"] for mo, v in r["winter_hours_above_deharden_by_month"].items() if v["flange"] > v["no_flange"]]
    assert exceptions == [(x["form"], x["azimuth_deg"], x["coupling"], x["wind_k"], x["bark_side"], x["month"])
                          for x in bs["month_cells_flange_above_bark"]]
    assert "does not choose an azimuth by itself" in d["verdict"]["text"]
    years = bs["years"]
    for a, by_cp in bs["by_azimuth"].items():
        for cp, s in by_cp.items():
            rows = [r for (_, az, c, _, _), r in cell.items() if az == int(a) and c == cp]
            med = [r["shift_K"]["median"] for r in rows]
            assert s["median_K_range"] == [min(med), max(med)]
            hb = [r["winter_hours_above_deharden"]["no_flange"] / years for r in rows]
            assert s["winter_hours_above_deharden_per_year"]["no_flange"] == [round(min(hb), 1), round(max(hb), 1)]
    n, so = bs["by_azimuth"]["0"]["tied"], bs["by_azimuth"]["180"]["tied"]
    for s, face in ((n, "north face"), (so, "south one")):
        assert f"{s['median_K_range'][0]:+.1f}…{s['median_K_range'][1]:+.1f} K on a {face}" in d["verdict"]["text"]
    hs = so["winter_hours_above_deharden_per_year"]
    assert f"on a south face {hs['no_flange'][0]:.0f}–{hs['no_flange'][1]:.0f} hours a winter" in d["verdict"]["text"]


def test_flange_cambium_frost_ground_reflected():
    """79's ground-reflected light (2026-10-17, revised 2026-10-18): ρ·GHI through the ground's view share, open field, two
    ends of snow × albedo.

    CAN catch: a snow check whose κ is not its own agreement and shares (κ re-derived), a reanalysis below the κ gate, a
    «never snow» agreement that is not 1 − the station's share; ends whose albedo is not the one read in Baker et al. 1990 /
    Baker & Ruschy 1988 or whose snow source is not the declared reanalysis; a high end not above the low one in reflected
    light; the declared directions failing in any cell — more reflected light making the bark's or the flange spot's
    winter hours above DEHARDEN_C FEWER, or the coldest hour under the flange COLDER (none ≤ low ≤ high, cell by cell; a
    sign error on the new term reds here); runs that are not the same cells as the records without it; a summary not
    the min/max of its runs, a south-minus-north floor or an azimuth reading not re-derivable from them — the declared
    range reading, its margin, and the cell-wise ratio added after the data; an end whose reanalysis is not the least
    (low) or most (high) snowy at its depth; cell checks (low ≤ high per cell; hours rising over the records without it)
    not re-derivable; a whole-series timestep gate missing a set or past its own tolerances; a verdict that stopped
    quoting the two ends' size, that claims the declared azimuth readings hold when they do not, or that drops the
    cell-wise ratio or the declared reading's margin without reflected light.
    CANNOT catch: whether either reanalysis holds at the cell, whether St. Paul's albedo holds on a forest floor or under a
    crown, or the real coupling — the declared ceilings.
    """
    d = json.loads((THERMAL / "flange_cambium_frost.json").read_text(encoding="utf-8"))
    bs, gr = d["beam_sun"], d["beam_sun"]["ground_reflected"]
    chk = gr["snow_check"]
    for z, row in chk["depths_m"].items():
        ss = row["station_snow_share"]
        assert abs(row["never_snow_agreement"] - (1.0 - ss)) <= 0.0015, (z, row)
        for name in gr["snow_sources"]:
            r = row[name]
            pe = r["snow_share"] * ss + (1.0 - r["snow_share"]) * (1.0 - ss)
            assert abs(r["kappa"] - (r["agreement"] - pe) / (1.0 - pe)) <= 0.01, (z, name, r)
            assert r["kappa"] >= 0.4, (z, name, r)
    ends = gr["ends"]
    assert (ends["low"]["snow_source"], ends["low"]["snow_depth_m_at_least"], ends["low"]["albedo_snow"],
            ends["low"]["albedo_ground"]) == ("era5_land", 0.11, 0.5, 0.18)
    assert (ends["high"]["snow_source"], ends["high"]["snow_depth_m_at_least"], ends["high"]["albedo_snow"],
            ends["high"]["albedo_ground"]) == ("era5_land", 0.01, 0.8, 0.24)
    share = gr["end_source_check_winter_daylight_snow_share"]
    for e, pick in (("low", min), ("high", max)):
        z = ends[e]["snow_depth_m_at_least"]
        assert share[f"{ends[e]['snow_source']}/{z:g}"] == pick(share[f"{s}/{z:g}"] for s in gr["snow_sources"]), (e, share)
        assert abs(share[f"{ends[e]['snow_source']}/{z:g}"] - ends[e]["winter_daylight_hours_with_snow_share"]) <= 0.0015, e
        assert f"{z:g}" in chk["depths_m"], (e, z)   # the κ gate ran at the depth the end uses
    assert 0.0 < ends["low"]["reflected_on_vertical_over_model_diffuse"] < ends["high"]["reflected_on_vertical_over_model_diffuse"]
    key = lambda r: (r["form"], r["azimuth_deg"], r["coupling"], r["wind_k"], r["bark_side"])  # noqa: E731
    none = {key(r): r for r in bs["runs"]}
    by_end = {e: {key(r): r for r in gr["runs"] if r["reflect"] == e} for e in ("low", "high")}
    assert set(by_end["low"]) == set(none) == set(by_end["high"])
    for k, r0 in none.items():
        r1, r2 = by_end["low"][k], by_end["high"][k]
        for side in ("no_flange", "flange"):
            assert (r0["winter_hours_above_deharden"][side] <= r1["winter_hours_above_deharden"][side]
                    <= r2["winter_hours_above_deharden"][side]), (k, side)
        assert r0["cambium_min_C"]["flange"] <= r1["cambium_min_C"]["flange"] <= r2["cambium_min_C"]["flange"], k
    years = bs["years"]
    for e, cells in by_end.items():
        for a, by_cp in gr["by_azimuth"][e].items():
            for cp, s in by_cp.items():
                rows = [r for (_, az, c, _, _), r in cells.items() if az == int(a) and c == cp]
                assert s["median_K_range"] == [min(r["shift_K"]["median"] for r in rows), max(r["shift_K"]["median"] for r in rows)]
                hb = [r["winter_hours_above_deharden"]["no_flange"] / years for r in rows]
                assert s["winter_hours_above_deharden_per_year"]["no_flange"] == [round(min(hb), 1), round(max(hb), 1)]
        for cp in ("decoupled", "tied"):
            dd = [cells[(f, 180, cp, k, sd)]["cambium_min_C"]["flange"] - cells[(f, 0, cp, k, sd)]["cambium_min_C"]["flange"]
                  for (f, a, c, k, sd) in cells if a == 0 and c == cp]
            assert gr["coldest_hour_under_flange_south_minus_north_K"][e][cp] == [round(min(dd), 2), round(max(dd), 2)]
        fl = "winter_hours_above_deharden_per_year"
        by = gr["by_azimuth"][e]
        assert gr["readings"][e]["floor_south_warmer_every_cell"] == (gr["coldest_hour_under_flange_south_minus_north_K"][e]["tied"][0] > 0)
        assert gr["readings"][e]["deharden_fewer_north_than_south_under_tied_flange"] == (
            by["0"]["tied"][fl]["flange"][1] < by["180"]["tied"][fl]["flange"][0])
    cw = "deharden_south_over_north_under_tied_flange_min_cellwise_added_after_data"
    for e, cells in (("none", none), *by_end.items()):
        by = bs["by_azimuth"] if e == "none" else gr["by_azimuth"][e]
        rd = gr["readings"][e]
        assert rd["deharden_range_margin_south_min_minus_north_max_per_year"] == round(
            by["180"]["tied"][fl]["flange"][0] - by["0"]["tied"][fl]["flange"][1], 1), e
        pairs = [(cells[(f, 180, "tied", k, sd)]["winter_hours_above_deharden"]["flange"], r["winter_hours_above_deharden"]["flange"])
                 for (f, a, c, k, sd), r in cells.items() if a == 0 and c == "tied"]
        assert rd[cw] == round(min(s / n for s, n in pairs if n > 0), 3), e
        assert rd["cells_with_no_north_hours"] == sum(1 for _, n in pairs if n == 0), e
    cc = gr["cell_checks"]
    q = {"hours_above_deharden_flange": lambda r: r["winter_hours_above_deharden"]["flange"],
         "hours_above_deharden_bark": lambda r: r["winter_hours_above_deharden"]["no_flange"],
         "coldest_hour_flange": lambda r: r["cambium_min_C"]["flange"], "median_shift": lambda r: r["shift_K"]["median"]}
    assert cc["monotone_low_to_high_every_cell"] == {
        n: all(f(by_end["low"][k]) <= f(by_end["high"][k]) + 1e-9 for k in none) for n, f in q.items()}
    assert all(cc["monotone_low_to_high_every_cell"].values()), cc   # 01_04 §3.1 says each of the four moves one way in every cell
    assert cc["hours_above_deharden_rise_over_no_reflection_every_cell"] == {
        e: all(by_end[e][k]["winter_hours_above_deharden"][s] >= none[k]["winter_hours_above_deharden"][s]
               for k in none for s in ("no_flange", "flange")) for e in by_end}
    series = bs["timestep_check_series"]
    assert set(series) == {"beam_high_linear", "beam_high_b82", "diffuse_b82"}, set(series)
    for name, v in series.items():
        assert v["shift_err_K_max"] <= 0.05 and v["floor_err_K_max"] <= 0.15 and v["hours_within_tolerance"], (name, v)
    text = d["verdict"]["text"]
    lo, hi = ends["low"]["reflected_on_vertical_over_model_diffuse"], ends["high"]["reflected_on_vertical_over_model_diffuse"]
    assert f"adds {lo:.2f}–{hi:.2f}× the model's diffuse term" in text
    declared = ("floor_south_warmer_every_cell", "deharden_fewer_north_than_south_under_tied_flange")
    hold = all(r[k] for r in gr["readings"].values() for k in declared)
    assert ("both declared readings of the azimuth axis hold at both ends" in text) == hold
    ratio = math.floor(min(gr["readings"][e][cw] for e in by_end) * 100 + 1e-9) / 100
    assert f"the south has at least {ratio:.2f}× the north's hours under the tied flange at either end" in text
    assert (f"without reflected light the declared reading held by "
            f"{gr['readings']['none']['deharden_range_margin_south_min_minus_north_max_per_year']:.1f} h a winter") in text


def test_capsule_cold_edge_sky_invariants():
    """81 (HW.37, the cold edge 71 leaves open): controls, physical signs and every verdict clause re-derived.

    CAN catch: an air count that is not `71`'s (another file or another clock); a geometry drifted from `71`'s; the
    reference hour off `79`'s cached depression; overcast with no sun not EQUAL to the air in every field and wind
    (mutation: dropping the exact-root branch of `solve` tips the record's hours that sit on the floor below it and
    reds here); the declared directions failing in any cell — a clear sky colder and longer below the floor than
    overcast, no sun than diffuse sun, more wind pulling the sky-cooled capsule up and the sun-warmed one down (these
    four signs also FIX which runs the edges are); edges that are not the extremes of their own runs; a verdict whose
    numbers or edge words are not those edges.
    CANNOT catch: whether ε, F, α or the cylinder correlations are right for a short tilted capsule, real cloud cover,
    the capsule's heat capacity, the bark's heat through the flange, or ERA5's smoothing of station minima — the
    declared ceilings.
    """
    d = json.loads((THERMAL / "capsule_cold_edge_sky.json").read_text(encoding="utf-8"))
    runs, air, e, v = d["runs"], d["air"], d["edges"], d["verdict"]
    c71 = json.loads((THERMAL / "capsule_envelope.json").read_text(encoding="utf-8"))
    cold71 = c71["cold_hours_below_edlc_floor"]
    assert (air["hours_below_floor"], air["days_below_floor"], air["coldest_c"]) == (
        cold71["hours"], cold71["days"], cold71["coldest_air_c"])
    assert d["inputs"]["geometry"] == c71["geometry"]
    mech79 = json.loads((THERMAL / "flange_cambium_frost.json").read_text(encoding="utf-8"))["mechanism"]
    ctl = d["controls"]["mechanism_vs_79"]
    assert ctl["depression_in_79_K"] == mech79["capsule"]["equilibrium_minus_air_K"]
    assert abs(ctl["depression_here_K"] - ctl["depression_in_79_K"]) <= 0.01
    assert set(runs) == {"clear_no_sun", "overcast_no_sun", "clear_diffuse_sun", "overcast_diffuse_sun"}
    winds = [f"k={k}" for k in d["inputs"]["wind_k"]]
    for k in winds:
        assert {f: runs["overcast_no_sun"][k][f] for f in air} == air      # 71's lump without gain IS the air
        for sun in ("no_sun", "diffuse_sun"):
            clear, over = runs[f"clear_{sun}"][k], runs[f"overcast_{sun}"][k]
            assert clear["hours_below_floor"] >= over["hours_below_floor"] and clear["coldest_c"] <= over["coldest_c"]
        for sky in ("clear", "overcast"):
            dark, lit = runs[f"{sky}_no_sun"][k], runs[f"{sky}_diffuse_sun"][k]
            assert dark["hours_below_floor"] >= lit["hours_below_floor"] and dark["coldest_c"] <= lit["coldest_c"]
    cool, warm = runs["clear_no_sun"], runs["overcast_diffuse_sun"]   # always below / always above the air
    for a, b in itertools.pairwise(winds):
        assert cool[a]["hours_below_floor"] >= cool[b]["hours_below_floor"] and cool[a]["coldest_c"] <= cool[b]["coldest_c"]
        assert warm[a]["hours_below_floor"] <= warm[b]["hours_below_floor"] and warm[a]["coldest_c"] >= warm[b]["coldest_c"]
    flat = [(n, k, r) for n, by_k in runs.items() for k, r in by_k.items()]
    for _, _, r in flat:
        assert r["days_below_floor"] <= r["hours_below_floor"] and r["longest_spell_below_floor_h"] <= r["hours_below_floor"]
        assert (r["longest_spell_below_floor_h"] > 0) == (r["hours_below_floor"] > 0)
    hours = [r["hours_below_floor"] for _, _, r in flat]
    for name, pick in (("deep", max(hours)), ("shallow", min(hours))):
        edge = e[name]
        assert edge["hours_below_floor"] == pick
        assert {f: edge[f] for f in air} == runs[edge["regime"]][edge["wind"]]
    assert abs(e["coldest_c"] - min(r["coldest_c"] for _, _, r in flat)) <= 0.005   # edges keep the raw minimum
    assert e["longest_spell_below_floor_h"] == max(r["longest_spell_below_floor_h"] for _, _, r in flat)
    assert e["max_hours_below_capsule_requirement"] == max(r["hours_below_capsule_requirement"] for _, _, r in flat)
    assert e["deep_over_air"] == round(e["deep"]["hours_below_floor"] / air["hours_below_floor"], 2)
    for name in ("shallow", "deep"):
        edge = e[name]
        sky, sun = edge["regime"].split("_", 1)
        assert f"{edge['hours_below_floor']} h on {edge['days_below_floor']} days ({sky} sky every hour, " \
               f"{sun.replace('_', ' ')}, " in v
    assert f"against the air's {air['hours_below_floor']} h on {air['days_below_floor']} days" in v
    assert f"up to ×{e['deep']['hours_below_floor'] / air['hours_below_floor']:.1f}" in v
    assert f"the longest spell below the floor is {e['longest_spell_below_floor_h']} h" in v
    quoted = re.search(r"coldest capsule hour ([−-]?[\d.]+) °C", v)
    assert quoted and abs(float(quoted.group(1).replace("−", "-")) - e["coldest_c"]) <= 0.05
    assert ("no run crosses" in v) == (e["max_hours_below_capsule_requirement"] == 0)
    sky = d["sky_on_cold_days"]
    floor = sky["days_with_air_min_below"][f"{d['inputs']['edlc_floor_c']:.0f}"]
    base, wind = sky["all_winter_days"], sky["u10_median_m_s"]
    assert 0 < floor["daylight_hours"] < base["daylight_hours"] and 0.0 <= floor["sunshine_share"] <= 1.0
    assert f"sunny for {floor['sunshine_share']:.2f} of its hours against {base['sunshine_share']:.2f}" in v
    lean = "leans to the clear end" if floor["sunshine_share"] > base["sunshine_share"] else "does not lean"
    assert f"the site {lean}" in v
    assert f"a median of {wind['hours_air_below_floor']:.1f} m/s against {wind['all_winter_hours']:.1f} m/s" in v


def test_pv_window_thermal_invariants():
    """111 (HW.54): the two-zone dome re-derived by another arithmetic, the identities, the orderings, the crossing.

    CAN catch: a beam absorptance that is not the largest absorbed projection over the beam angle (re-derived here by a
    brute force over ψ, not the closed form — mutation: the side wall's α_r dropped from the hypot reds here); a diffuse
    absorptance that is not the area-weighted one; named apertures that are not `110`'s, or a cell outline classed as a
    window; plumbing identities that no longer equal `71`'s and `78`'s cached rows; a larger or darker window, or the
    lower h_c, running colder; sun not beating shade; the thick bark side running hotter than the thin one; a margin
    that is not the rating minus the hottest hour; a crossing aperture that is not floored, or that disagrees with the
    named windows' gate hours on either side of it, on either h_c reading.
    CANNOT catch: the window's optics, a cell's real absorptance, the R5 edge's curvature — the declared ceilings;
    nor whether 71's worst-orientation lump and 78's 1D column are the right models (their own ceilings).
    """
    d = json.loads((THERMAL / "pv_window_thermal.json").read_text(encoding="utf-8"))
    c71 = json.loads((THERMAL / "capsule_envelope.json").read_text(encoding="utf-8"))
    c78 = json.loads((THERMAL / "flange_cambium_heat.json").read_text(encoding="utf-8"))
    c110 = json.loads((CACHE / "kinetics/winter_pv_autonomy.json").read_text(encoding="utf-8"))
    inp, geo = d["inputs"], d["inputs"]["geometry_71"]
    assert geo == c71["geometry"]
    assert d["controls"]["two_zone_beam_closed_form_vs_brute_force_rel"] < 1e-6
    ar = inp["alpha_radome"]
    dd, hh = geo["dome_diameter_mm"], geo["h_over_bark_mm"]
    a_crown = math.pi * (dd / 2) ** 2
    psi = np.radians(np.linspace(0.0, 90.0, 180001))
    proj = a_crown * np.cos(psi) + dd * hh * np.sin(psi)
    named = d["named_windows"]
    assert {k: round(v["area_cm2"], 4) for k, v in named.items()} == {
        k: round(v["area_cm2"], 4) for k, v in c110["measured_form_r"]["r_below_which_it_cannot_by_cell_area"].items()}
    kinds = {k: v["kind"] for k, v in named.items()}
    assert {k for k, v in kinds.items() if v == "cell_outline"} == {
        "one_package_in_the_crown_KXOB25-07X1TF", "four_dies_in_the_crown_XOD17-04B"}, kinds
    hc_keys = ["nominal", "h_c_x0_7"]
    for v in named.values():
        a_dark = v["area_cm2"] * 100.0
        for ac, row in v["by_alpha_cell"].items():
            gain = ar * proj + (float(ac) - ar) * a_dark * np.cos(psi)
            assert row["alpha_beam"] == pytest.approx(gain.max() / proj.max(), abs=2e-6)
            assert row["alpha_diffuse"] == pytest.approx(ar + (float(ac) - ar) * a_dark / geo["a_exp_mm2"], abs=2e-6)
            nom, low, sh = row["sunlit_nominal"], row["sunlit_h_c_x0_7"], row["shaded"]
            for r in (nom, low):
                assert r["margin_to_rating_k"] == pytest.approx(inp["edlc_rating_c"] - r["t_cap_max_c"], abs=0.11)
            assert low["t_cap_max_c"] >= nom["t_cap_max_c"] >= sh["t_cap_max_c"]
            assert low["cambium_thin"]["cambium_max_C"] >= nom["cambium_thin"]["cambium_max_C"]
            for r in (nom, low, sh):
                assert r["cambium_thin"]["cambium_max_C"] > r["cambium_thick"]["cambium_max_C"]
    ctl = d["controls"]
    assert ctl["plumbing_capsule_no_window_c"] == c71["hot_bound"]["sunlit"][f"{ar:.2f}"]["0.0"]["t_cap_max_c"]
    ua = ctl["uniform_control_alpha"]
    assert ctl["plumbing_capsule_uniform_c"] == c71["hot_bound"]["sunlit"][f"{ua:.2f}"]["0.0"]["t_cap_max_c"]
    sens = c71["hot_bound_h_c_sensitivity"]
    assert sens["h_c_scale"] == inp["h_c_readings"][1]
    assert ctl["plumbing_capsule_no_window_low_h_c_c"] == sens["sunlit_still_air"][f"{ar:.2f}"]["t_cap_max_c"]
    thin78 = next(r for r in c78["runs"] if (r["case"], r["alpha"], r["wind_k"], r["bark_side"])
                  == ("sunlit", ar, 0.0, "thin"))["cambium_max_C"]
    by_area = sorted(named.values(), key=lambda v: v["area_cm2"])
    for ac in inp["alpha_cell_readings"]:
        key = f"{ac:.2f}"
        for hk in hc_keys:
            cam = [v["by_alpha_cell"][key][f"sunlit_{hk}"]["cambium_thin"]["cambium_max_C"] for v in by_area]
            cap = [v["by_alpha_cell"][key][f"sunlit_{hk}"]["t_cap_max_c"] for v in by_area]
            assert cam == sorted(cam) and cap == sorted(cap)
            x = d["crossing_worst_cell_thin_sunlit_still"][key][hk]
            if hk == "nominal":
                assert x["cambium_max_C_at_no_window"] == thin78
            lim = x["largest_dark_aperture_under_gate_cm2"]
            if lim is not None:
                raw = x["crossing_interpolated_mm2"]
                assert lim == math.floor(raw) / 100.0, ("the crossing is not floored to 0.01 cm²", lim, raw)
                assert lim * 100.0 <= raw, "the published crossing sits above the interpolated one"
            for v in by_area:
                hours = v["by_alpha_cell"][key][f"sunlit_{hk}"]["cambium_thin"]["hours_above_gate"]
                if lim is not None and v["area_cm2"] <= lim:
                    assert hours == 0, (v["area_cm2"], key, hk)
                if lim is not None and v["area_cm2"] > lim + 0.11:
                    assert hours > 0, (v["area_cm2"], key, hk)
    for v in named.values():
        for hk in hc_keys:
            assert v["by_alpha_cell"]["1.00"][f"sunlit_{hk}"]["cambium_thin"]["cambium_max_C"] >= \
                v["by_alpha_cell"]["0.90"][f"sunlit_{hk}"]["cambium_thin"]["cambium_max_C"]


def test_collar_running_clearance_invariants():
    """82 (HW.33 · HW.9 root package): the collar's running clearance re-derived from its inputs and its sibling caches.

    CAN catch: an interface diameter not taken from `73`'s socket band; a thermal member that does not follow from
    the inputs (mutation: entering the interface the other way round — PEEK inside the Ti — flips every sign and reds
    on the hot-edge opening and on the closing at the cold edge); the gradient bound smaller than the isothermal
    closing; ISO 286 grades off the published 18–30 mm values; a route row whose design clearance or ceiling is not
    its own sum or `52`'s chain; the chain at the slot clearance not reproducing `52`'s cached ceiling; a verdict whose
    numbers are not the rows.
    CANNOT catch: whether the routes' grades and roundness are what a vendor holds (ours until they answer), the
    radome PEEK grade's CTE, capillary water in the gap — the declared ceilings.
    """
    d = json.loads((MECHANICAL / "collar_running_clearance.json").read_text(encoding="utf-8"))
    inp, th, v = d["inputs"], d["thermal_closing_mm"], d["verdict"]
    c73 = json.loads((MECHANICAL / "collar_wall_inversion.json").read_text(encoding="utf-8"))
    c52 = json.loads((MECHANICAL / "z_stack_tolerance.json").read_text(encoding="utf-8"))["collar_radial_budget"]
    assert d["interface"]["diameter_mm"] == round(2.0 * c73["geometry"]["band_r_inner_mm"], 3)
    r = d["interface"]["diameter_mm"] / 2.0
    a_p, a_t, t0 = inp["alpha_peek_1K"], inp["alpha_ti_1K"], inp["t_ref_c"]
    t_lo, t_hi = inp["t_min_requirement_c"], inp["t_max_requirement_c"]
    assert abs(th["isothermal_requirement"] - r * (a_p - a_t) * (t0 - t_lo)) < 1e-4
    assert abs(th["isothermal_model_edge"] - r * (a_p - a_t) * (t0 - inp["t_min_model_edge_c"])) < 1e-4
    assert abs(th["gradient_bound_requirement"] - r * a_p * (t0 - t_lo)) < 1e-4
    assert abs(th["hot_edge_requirement"] - r * (a_p - a_t) * (t0 - t_hi)) < 1e-4
    assert th["hot_edge_requirement"] < 0.0 < th["isothermal_model_edge"] < th["isothermal_requirement"]
    assert th["isothermal_requirement"] < th["gradient_bound_requirement"]
    assert abs(d["floor_closing_mm"] - max(th["gradient_bound_requirement"],
                                           th["isothermal_requirement_alpha_sensitivity"])) < 1e-4
    assert d["iso286_grades_18_30_um"] == {"IT5": 9, "IT6": 13, "IT7": 21, "IT8": 33, "IT9": 52, "IT10": 84,
                                           "IT11": 130, "IT12": 210}
    t_floor, design_to = inp["collar_wall_print_floor_mm"], inp["design_to_mm"]
    assert (t_floor, design_to) == (c52["printability_floor_mm"], c52["design_to_mm"])
    want = next(x["ceiling_mm_if_collar_needs_running_clearance"] for x in c52["rows"] if x["collar_wall_mm"] == t_floor)
    assert d["controls"]["chain_equals_52"]["ceiling_mm"] == want
    assert abs(design_to - 2.0 * (t_floor + inp["slot_clearance_mm"]) - want) < 0.006
    prev = 0.0
    for row in d["routes"]:
        tol = (row["it_collar_um"] + row["it_band_um"]) / 2000.0
        base = sum(row["roundness_mm"]) + tol
        assert abs(row["design_clearance_isothermal_mm"] - (th["isothermal_requirement"] + base)) < 6e-4
        assert abs(row["design_clearance_bound_mm"] - (d["floor_closing_mm"] + base)) < 6e-4
        for kind in ("isothermal", "bound"):
            assert abs(row[f"ceiling_{kind}_mm"] - (design_to - 2.0 * (t_floor + row[f"design_clearance_{kind}_mm"]))) < 0.006
        assert row["design_clearance_bound_mm"] > prev       # rows run from the tightest route to the coarsest
        prev = row["design_clearance_bound_mm"]
    lo, hi = d["routes"][0], d["routes"][-1]
    assert f"{th['isothermal_requirement'] * 1e3:.0f} µm" in v and f"{th['gradient_bound_requirement'] * 1e3:.0f} µm" in v
    assert f"{lo['design_clearance_isothermal_mm']:.3f}–{lo['design_clearance_bound_mm']:.3f} mm" in v
    assert f"{hi['design_clearance_isothermal_mm']:.3f}–{hi['design_clearance_bound_mm']:.3f} mm" in v
    assert f"{hi['ceiling_bound_mm']:.2f}–{lo['ceiling_isothermal_mm']:.2f} mm instead of {want:.2f}" in v
    assert ("every row stays below" in v) == all(x["design_clearance_bound_mm"] < inp["slot_clearance_mm"] for x in d["routes"])


def test_anchor_wood_share_invariants():
    """103 (00_07 HW.43, the share leg): every stiffness and share recomputed HERE from the lib, the `55`/`77`/`78`/`86`/
    `87` caches and the script's named literature readings — by the CLOSED FORMS of each state, not the script's 3-node
    solver — and every threshold checked by LANDING on its target.

    CAN catch: G_eff off √(G_LR·G_RT); a sleeve, bond or bearing stiffness off its form; a state-2 share off k_c/(k_c +
    k_sleeve), its CTE off the series chain against the wood's growth to the bond's depth less the anode metal's; a
    state-3 share or CTE at a rigid tie off its two segments (bearing released, or a rigid bark); a state-2 bearing
    threshold that does not land its event, a 0 not already reached with no bearing or a None a rigid bark would reach; a
    state-3 depth threshold that does not land its event with no bearing, a «deepest» not reached at the install-day
    cambium or a None reached at the shallowest tie; the state-2 / state-3 readings off their definitions; Ta's seam
    (rebuilt here on `102`'s own `Pair` and `soderberg_k`, the share scaled to `102`'s shift) off in state 1, at the
    air-dry readings or at its state-3 least; an at-share-1 seam off `102`'s grid; the CTE's floor over the ends of every
    axis and the depth axis, the travel's sign-change CTE or the fully coupled floor off their forms, or the «wood only
    shortens the travel» flag not following; the cached controls out of tolerance (a hand-edited cache — the script
    raises before it writes). CANNOT: judge the literature readings, the bond's shear-lag form or a rigid tie as a model of a callus
    ring; it re-implements what each state IS, so a wrong idea of a state reaches both.
    """
    import importlib.util

    from lib.constants import ALLOY_BASELINE, ALLOY_PROPERTIES, ALPHA_PEEK_1K, E_PEEK_PA, PEEK_RELAX_FLOOR
    d = json.loads((MECHANICAL / "anchor_wood_share.json").read_text(encoding="utf-8"))
    spec = importlib.util.spec_from_file_location("s103_share", REPO / "tools/in_silico/scripts/103_anchor_wood_share.py")
    s103 = importlib.util.module_from_spec(spec)
    sys.modules["s103_share"] = s103
    spec.loader.exec_module(s103)
    g77 = json.loads((MECHANICAL / "anchor_torque_path.json").read_text(encoding="utf-8"))["geometry"]
    b78 = json.loads((REPO / "tools/in_silico/cache/thermal/flange_cambium_heat.json").read_text(encoding="utf-8"))
    d87 = json.loads((MECHANICAL / "pogo_sway_transfer.json").read_text(encoding="utf-8"))
    d102 = json.loads((MECHANICAL / "wire_liner_shear_lag.json").read_text(encoding="utf-8"))
    d86 = json.loads((MECHANICAL / "coaxiality_allocation.json").read_text(encoding="utf-8"))
    aw, ap, aa = s103.ALPHA_XYLEM_GREEN_1K, ALPHA_PEEK_1K, ALLOY_PROPERTIES[ALLOY_BASELINE]["alpha_1K"]
    for k, (lr, rt) in s103.G_PAIRS_MPA.items():
        assert d["inputs"]["G_eff_MPa"][k] == pytest.approx(math.sqrt(lr * rt), abs=0.006), k
    r_s, r_b = g77["sleeve_outer_radius_m"] * 1e3, g77["shank_radius_m"] * 1e3
    s55 = s103.s55
    span = s55.PEEK_GAP_MM + s55.SHANK_LEN_MM
    ks = {"sway": E_PEEK_PA / 1e6 * math.pi * (r_s ** 2 - r_b ** 2) / span}
    ks["slow"] = ks["sway"] * PEEK_RELAX_FLOOR
    st = d["stiffness_N_per_mm"]
    assert (st["sleeve"]["sway"], st["sleeve"]["slow"]) == pytest.approx((ks["sway"], ks["slow"]), abs=0.1)
    ann = math.pi / 4 * (b78["bark"]["flange_diameter_mm"] ** 2 - (2 * r_s) ** 2)
    barks = {"thin_contact_78": b78["bark"]["thin_mm"], "thick_side_78": b78["bark"]["thick_mm"]}
    tie = {t: tv + b78["inputs"]["phloem_mm"] for t, tv in barks.items()}
    dvs = {k: v * 1e3 for k, v in d87["inputs"]["depth_span_m"].items()}
    dv_ceil, d_deep = max(dvs.values()), max(tie.values())
    assert d["geometry"]["flange_seat_to_install_day_cambium_mm"] == pytest.approx(tie)
    kf_read = {f"{e}__{t}": ev * ann / tv for e, ev in s103.E_BARK_RADIAL_MPA.items() for t, tv in barks.items()}
    for k, v in kf_read.items():
        assert st["bark_bearing_at_air_dry_readings"][k] == pytest.approx(v, abs=0.002), k
    k_a = {f"{g}__ln{ln:g}": 2 * math.pi * math.sqrt(lr * rt) * g77["gyroid_length_m"] * 1e3 / ln
           for g, (lr, rt) in s103.G_PAIRS_MPA.items() for ln in s103.LN_R_OVER_R}
    for k, v in k_a.items():
        assert st["anode_bond"][k] == pytest.approx(v, abs=0.1), k
    bonds = {"anode_bond_stiff": max(k_a.values()), "anode_bond_soft": min(k_a.values())}
    # the anode's shank pressed into the sleeve, read bonded over its run (the fits' one rule): its free CTE by mixtures
    lock1 = json.loads((REPO / "tools/cad/cem/mechanical_lock.zone1.json").read_text(encoding="utf-8"))
    l_z1 = lock1["shank_length_mm"]
    ea1_ti = ALLOY_PROPERTIES[ALLOY_BASELINE]["E_GPa"] * 1e3 * math.pi / 4 * (lock1["shank_diameter_mm"] ** 2 - lock1["bore_diameter_mm"] ** 2)
    ea1_p = E_PEEK_PA / 1e6 * PEEK_RELAX_FLOOR * math.pi * (r_s ** 2 - r_b ** 2)
    al_z1 = (ea1_ti * aa + ea1_p * ap) / (ea1_ti + ea1_p)
    assert d["geometry"]["zone1_shank_in_sleeve"]["alpha_bonded_ppm_K"] == pytest.approx(al_z1 * 1e6, abs=1e-6)

    def w_a(dv, ax=aw, bonded=True):
        return ax * dv - (al_z1 if bonded else aa) * l_z1 - aa * (dv - span - l_z1)

    def kc_of(kf, ka):
        return 0.0 if kf == 0 else 1 / (1 / ka + 1 / kf)

    def sh2(kf, ka):
        kc = kc_of(kf, ka)
        return kc / (kc + ks["sway"])

    def ae2(kf, ka, dv, ax=aw, bonded=True):
        kc, e0 = kc_of(kf, ka), ap * span
        return (e0 + (w_a(dv, ax, bonded) - e0) * kc / (kc + ks["slow"])) / span * 1e6

    def seg(ka, dd, load):
        return ka / (ka + ks[load] * span / (span - dd))

    def sh3(ka, dd, dv, rigid_bark=False):
        return (dd / dv if rigid_bark else 0.0) + seg(ka, dd, "sway") * (dv - dd) / dv

    def ae3(ka, dd, dv, rigid_bark=False, ax=aw, bonded=True):
        e_lo = ap * (span - dd)
        upper = ax * dd if rigid_bark else ap * dd
        return (upper + e_lo + (w_a(dv, ax, bonded) - ax * dd - e_lo) * seg(ka, dd, "slow")) / span * 1e6

    sh = d["share"]
    read2 = [sh2(kf, ka) for kf in kf_read.values() for ka in k_a.values()]
    assert (sh["state2_at_air_dry_readings"]["min"], sh["state2_at_air_dry_readings"]["max"]) == pytest.approx((min(read2), max(read2)), abs=1e-6)
    depths = {t: [s103.DEPTH_MIN + (dd - s103.DEPTH_MIN) * i / 40 for i in range(41)] for t, dd in tie.items()}
    for b, ka in bonds.items():
        assert sh["state2_cap_rigid_bark"][b] == pytest.approx(ka / (ka + ks["sway"]), abs=1e-6), b
        free = [sh3(ka, dd, dv) * dv / dv_ceil for ds in depths.values() for dd in ds for dv in dvs.values()]
        got = sh["state3_no_bearing_any_depth_of_102_shift"][b]
        assert (got["min"], got["max"]) == pytest.approx((min(free), max(free)), abs=1e-6), b
        assert sh["state3_cap_rigid_bark_of_102_shift"][b] == pytest.approx(
            max(sh3(ka, dd, dv, True) * dv / dv_ceil for ds in depths.values() for dd in ds for dv in dvs.values()), abs=1e-6), b

    # Ta's seam rebuilt on `102`'s own closed form and cached inputs
    geo = d102["geometry"]
    shipped = d86["by_geometry"][next(k for k in d86["by_geometry"] if k.startswith("shipped"))]["by_alloy"]
    amp86, off86 = d102["seam_86_inputs"]["amplitude_MPa"], d102["seam_86_inputs"]["offset_um"]
    grips = d102["grip"]["by_part_N_per_mm_at_20C"]["window_ceiling"]
    shift_hi = max(d102["sway_input"]["shift_um_87"]["upper_whisker"]) * 1e-3

    def seam(alloy, share, preload, reversed_=True):
        row86 = shipped[alloy]
        mean86 = next(o["mean_MPa"] for o in row86["by_offset"] if o["offset_um"] == off86)
        pair = s103.s102.Pair(grips[max(grips, key=float)], ALLOY_PROPERTIES[alloy]["E_GPa"] * 1e3 * geo["wire_area_mm2"],
                              geo["liner_EA_N"], geo["bare_run_mm"], geo["liner_run_mm"], geo["wall_cap_N_23C"])
        c = pair.cycle(share * shift_hi, 0.0) if reversed_ else pair.cycle(share * shift_hi / 2, share * shift_hi / 2)
        f_amp, f_mean = c["F_amp"], c["F_mean"]
        if preload:
            f_mean = min(f_mean + d102["seam_by_alloy"][alloy]["hot_preload"]["F_N_relaxed_liner"], pair.cap - f_amp)
        return s103.s102.soderberg_k(amp86, mean86, f_amp, f_mean, geo["wire_area_mm2"], row86)
    assert seam("Ta", 0.0, True) == pytest.approx(d102["seam_by_alloy"]["Ta"]["by_share"]["0"]["seam_k_adverse_with_preload"], abs=1e-6)

    def event(name, share, cte):
        if name.startswith("share_"):
            return share - float(name.split("_")[1])
        if name.startswith("ta_k1_"):
            return seam("Ta", share, name.endswith("hot_preload")) - 1.0
        return flip_cte[name] - cte                       # the threshold rides beside its label, never parsed out of it
    thr_flip = d102["thermal"]["flip_vs_larger_margin_ppm_K"]
    flip_cte = {**{f"hot_flip_{x:g}": x for x in thr_flip["hot_floor_part_flange_on_bark"]},
                **{f"cold_flip_{x:g}": x for x in thr_flip["cold_flange_on_bark"]}}
    names = {f"share_{r:g}" for r in s103.SHARE_ROWS} | {"ta_k1_sway_alone", "ta_k1_hot_preload"} | \
        {f"hot_flip_{x:g}" for x in thr_flip["hot_floor_part_flange_on_bark"]} | {f"cold_flip_{x:g}" for x in thr_flip["cold_flange_on_bark"]}
    T2, T3 = d["state2_bearing_N_per_mm"], d["state3_tie_depth_mm_no_bearing"]
    assert set(T2) == names == set(T3)
    keys = {f"{dk}__{b}" for dk in dvs for b in bonds}
    for name in names:
        assert set(T2[name]) == keys == set(T3[name]), name
        for key in keys:
            dk, b = key.split("__")
            ka, dv = bonds[b], dvs[dk]

            def ev2(kf, ka=ka, dv=dv, name=name):
                return event(name, sh2(kf, ka) * dv / dv_ceil, ae2(kf, ka, dv))

            def ev3(dd, ka=ka, dv=dv, name=name):
                return event(name, sh3(ka, dd, dv) * dv / dv_ceil, ae3(ka, dd, dv))
            v2, v3 = T2[name][key], T3[name][key]
            if v2 is None:
                assert ev2(1e12) < 0, (name, key)
            elif v2 == 0.0:
                assert ev2(s103.KF_LO) >= 0, (name, key)
            else:
                assert abs(ev2(v2)) < 2e-3, (name, key, v2)
            if v3 is None:
                assert ev3(s103.DEPTH_MIN) < 0, (name, key)
            elif v3 == "deepest":
                assert ev3(d_deep) >= 0, (name, key)
            else:
                assert ev3(v3 - 1e-3) >= -2e-3 and ev3(v3 + 1e-3) <= 2e-3, (name, key, v3)

    # the readings by their definitions
    def group(thr, name):
        return {f"{x}__{k}": v for x, vals in thr.items() if x == name or x.startswith(name + "_flip_") for k, v in vals.items()}
    for name, cell in d["readings"]["state2"].items():
        stiff = [v for k, v in group(T2, name).items() if k.endswith("anode_bond_stiff")]
        soft = [v for k, v in group(T2, name).items() if k.endswith("anode_bond_soft")]
        assert cell == {"no_below": None if None in stiff else min(stiff), "yes_above": None if None in soft else max(soft)}, name
    for name, cell in d["readings"]["state3"].items():
        dep = [v for k, v in group(T3, name).items() if k.endswith("anode_bond_stiff")]
        assert cell["reached_at_any_depth"] == ("deepest" in dep), name
        want = None if "deepest" in dep or all(v is None for v in dep) else max(v for v in dep if v is not None)
        assert cell["holds_only_deeper_than_mm"] == want, name

    # the seam values
    sv = d["seam_on_102_closed_form"]
    for alloy in ("Ta", ALLOY_BASELINE):
        assert sv[alloy]["state1"]["sway"] == d102["seam_by_alloy"][alloy]["seam_k_86"]
        assert sv[alloy]["state1"]["hot_preload"] == pytest.approx(seam(alloy, 0.0, True), abs=1e-6)
        r = sv[alloy]["state2_at_air_dry_readings_max"]
        assert (r["adverse_reversed"], r["adverse_reversed_hot_preload"], r["adverse_one_sided"]) == pytest.approx(
            (seam(alloy, max(read2), False), seam(alloy, max(read2), True), seam(alloy, max(read2), False, False)), abs=1e-6)
        for b, ka in bonds.items():
            least = sv[alloy]["state3_least_any_depth_and_bearing"][b]
            for corner, pre in (("adverse_reversed", False), ("adverse_reversed_hot_preload", True)):
                assert least[corner] == pytest.approx(min(seam(alloy, sh3(ka, d_deep, dv) * dv / dv_ceil, pre) for dv in dvs.values()), abs=1e-6)
        one = d102["seam_by_alloy"][alloy]["by_share"]["1"]["adverse"]
        a1 = sv[alloy]["at_share_1"]
        assert (a1["adverse_reversed"], a1["adverse_reversed_hot_preload"], a1["adverse_one_sided"]) == pytest.approx(
            (one["sway_reversed"]["seam_k"], one["sway_reversed_hot_preload"]["seam_k"], one["sway_one_sided"]["seam_k"]), abs=1e-6)

    # the heat floor over the ends of every axis (state 2: no tie; state 3: a rigid tie, bearing released or rigid) and
    # the depth axis, against the travel's sign change on `102`'s span; the floor of the span following the wood outright
    h = d["heat"]
    grid_d = [s103.DEPTH_MIN + (d_deep - s103.DEPTH_MIN) * i / 40 for i in range(41)]
    ctes = [ae2(kf, ka, dv) for kf in (0.0, 1e12) for ka in bonds.values() for dv in dvs.values()]
    ctes += [ae3(ka, dd, dv, rb) for rb in (False, True) for ka in bonds.values() for dd in grid_d for dv in dvs.values()]
    rev = aa * (s55.PEEK_GAP_MM - s55.LINER_PROTRUSION_MM + s55.LINER_LENGTH_MM - s55.FLANGE_THK_MM) / span * 1e6
    floor = min(w_a(dv) for dv in dvs.values()) / span * 1e6
    assert (h["cte_min_ppm_K_over_the_model"], h["cte_travel_reverses_ppm_K_102"]) == pytest.approx((min(ctes), rev), abs=2e-3)
    assert h["wood_only_shortens_the_pad_travel"] == (min(ctes) > rev)
    assert h["cte_floor_span_follows_the_wood_ppm_K"] == pytest.approx(floor, abs=1e-5)
    assert h["reversed_shift_per_K_at_most_of_free_sleeve"] == pytest.approx((rev - floor) / (ap * 1e6 - rev), abs=1e-5)
    at = h["cte_min_at"]
    assert (at["bearing"], at["tie"], at["anode_bond"], at["tie_depth_mm"], at["bond_depth_mm"]) == ("rigid", "rigid", "stiff", pytest.approx(d_deep), dv_ceil)
    gd = h["deeper_tie_reaching_the_sign_change_mm_from_flange_seat"]          # a channel grip: the crossing lands on rev
    assert d_deep < gd < span and ae3(bonds["anode_bond_stiff"], gd, dv_ceil, True) == pytest.approx(rev, abs=2e-3)
    for side in ("cold", "hot"):                                                # the verdict quotes the depths floored
        v = d["readings"]["state3"][side]["holds_only_deeper_than_mm"]
        assert f"deeper than {math.floor(v * 10) / 10:g} mm" in d["verdict"], side
    assert h["thresholds_102_ppm_K"] == {"cold": thr_flip["cold_flange_on_bark"], "hot": thr_flip["hot_floor_part_flange_on_bark"]}

    def cte_min(ax=aw, bonded=True):
        v = [ae2(kf, ka, dv, ax, bonded) for kf in (0.0, 1e12) for ka in bonds.values() for dv in dvs.values()]
        return min(v + [ae3(ka, dd, dv, rb, ax, bonded) for rb in (False, True) for ka in bonds.values() for dd in grid_d for dv in dvs.values()])
    ax_rev = h["xylem_cte_at_which_the_wood_reverses_the_travel_ppm_K"] * 1e-6        # lands on the sign change
    assert cte_min(ax_rev) == pytest.approx(rev, abs=2e-3)
    ti_end = h["zone1_shank_held_at_its_end"]                                          # the favourable end, Ti alone
    floor_ti = min(w_a(dv, bonded=False) for dv in dvs.values()) / span * 1e6
    assert (ti_end["cte_min_ppm_K"], ti_end["cte_floor_span_follows_the_wood_ppm_K"]) == pytest.approx((cte_min(bonded=False), floor_ti), abs=2e-3)
    assert ti_end["cte_min_ppm_K"] >= h["cte_min_ppm_K_over_the_model"] and floor_ti >= floor
    c = d["controls"]
    assert c["solver_vs_closed_forms_max_miss"] < 1e-6 and max(c["monotone_worst_step"].values()) < 1e-8
    assert c["pad_travel_monotone_in_shift_worst_step"] <= 1e-12
    assert c["seam_vs_102_grid_max_miss"] < 2e-4


def test_wire_liner_shear_lag_invariants():
    """102 (00_07 HW.43, the shear-lag leg): what must hold whatever the inputs move to — recomputed HERE from the lib's
    constants, `55`'s spans and grip rows, and the `77`/`79`/`86`/`87`/`90` caches, not from the script's algebra.

    CAN catch: a thermal shift per kelvin off (α_PEEK·L_PEEK + α_flange·L_Ti − α_wire·L_wire); a window-floor part that
    still grips at the hot edge; a root force that does not invert δ(F) = share·shift through the closed form
    re-implemented here; a seam k off Soderberg — re-implemented here on `86`'s cached amplitude, mean, endurance and
    yield — in every uncapped cell, and a capped cell off `87`'s ceiling reading; a requirement that falls as the share
    grows, or a gentle corner above the adverse; a grip row off `55`; a force past the wall's cap; the exact cap share and
    the wire's stretch at the cap off the closed form; a pad fraction outside [0, 1] or a floor part passing less than a
    gripping one; `79` (at `90`'s surface α)/`86`/`87`/`90` inputs stale against their caches; a sleeve ratio off E·A/L
    over the secant; a cold CTE flip threshold whose protrusion is not the margin (closed form re-implemented) or a hot one
    off its analytic value α_Ti + m/(L_PEEK·ΔT), its `None` included; a row maximum that is not the max of its cells; the
    controls drifting past 0.2 %, or stick compliance pointing the non-conservative way at either grip. CANNOT catch: the share at any bond state (sway or heat), the
    compressive half, a tie of ice or resin, the capture, the wall's creep — the script's declared ceilings.
    """
    import importlib.util

    from lib.constants import (
        ALLOY_BASELINE,
        ALLOY_PROPERTIES,
        ALPHA_PEEK_1K,
        D_BUS_ROD_MM,
        E_PEEK_PA,
        PEEK_RELAX_FLOOR,
    )
    d = json.loads((MECHANICAL / "wire_liner_shear_lag.json").read_text(encoding="utf-8"))
    spec = importlib.util.spec_from_file_location("s55_shear", REPO / "tools/in_silico/scripts/55_bus_mechanical.py")
    s55 = importlib.util.module_from_spec(spec)
    sys.modules["s55_shear"] = s55          # 55 declares dataclasses, which look their module up here
    spec.loader.exec_module(s55)
    a, L = s55.PEEK_GAP_MM - s55.LINER_PROTRUSION_MM, s55.LINER_LENGTH_MM
    assert (d["geometry"]["bare_run_mm"], d["geometry"]["liner_run_mm"]) == pytest.approx((a, L), abs=1e-9)
    cp = json.loads((MECHANICAL / "bus_mechanical.json").read_text(encoding="utf-8"))["interference_window"]["cold_press_fit"]
    rows = {r["at"]: r for r in cp["rows"]}
    ea_l = E_PEEK_PA / 1e6 * cp["tube_section_mm2"]
    cap = cp["peek_yield_MPa"] * cp["tube_section_mm2"]
    area = math.pi * D_BUS_ROD_MM ** 2 / 4

    def delta_of(f, q, ea_w):                  # the docstring's closed form, re-implemented
        s_sum = ea_w + ea_l
        r = ea_l / s_sum
        s_top, s_bot = f * (1 - r) / q, f * r / q
        return (f * a / ea_w + s_bot * f * (1 - r / 2) / ea_w + (L - s_top - s_bot) * f / s_sum
                + s_top * f * (1 + r) / (2 * ea_l))

    # inputs against their homes
    d86 = json.loads((MECHANICAL / "coaxiality_allocation.json").read_text(encoding="utf-8"))
    shipped = d86["by_geometry"][next(k for k in d86["by_geometry"] if k.startswith("shipped"))]
    d87 = json.loads((MECHANICAL / "pogo_sway_transfer.json").read_text(encoding="utf-8"))
    d90 = json.loads((MECHANICAL / "pogo_thermal_gap.json").read_text(encoding="utf-8"))
    th = d["thermal"]
    assert th["l1_margin_um_90_model_edges"] == {c: d90["seasonal"]["model_edges"][c]["window"]["L1 spacer only"]["margin_um"]
                                                 for c in ("isothermal_low_stack", "isothermal_high_stack")}
    assert th["temperatures_c"]["capsule_model_edges_90"] == d90["inputs"]["temperature_readings_c"]["model_edges"]
    heat = json.loads((REPO / "tools/in_silico/cache/thermal/flange_cambium_heat.json").read_text(encoding="utf-8"))["runs"]
    frost = json.loads((REPO / "tools/in_silico/cache/thermal/flange_cambium_frost.json").read_text(encoding="utf-8"))["runs"]
    cam = th["temperatures_c"]["cambium_under_flange_79"]
    assert cam[0] == min(x["cambium_min_C_model_lower_bound"]["flange"] for x in frost)
    spec90 = importlib.util.spec_from_file_location("s90_shear", REPO / "tools/in_silico/scripts/90_pogo_thermal_gap.py")
    s90 = importlib.util.module_from_spec(spec90)
    sys.modules["s90_shear"] = s90
    spec90.loader.exec_module(s90)
    assert cam[1] == max(x["cambium_max_C"] for x in heat if x["case"] == s90.DAILY_CASE and x["alpha"] == s90.DAILY_ALPHA)
    shift_hi = max(d87["by_slope_reading"]["upper_whisker"]["C_centre_pad_poisson"]["imposed_shift_um_at_source_strain"])
    sf = s55.INFINITE_LIFE_SF

    def k_sod(f_amp, f_mean, r86, mean86):     # Soderberg's break-even k, re-implemented on 86's cached inputs
        sa = shipped["amplitude_MPa"] + f_amp / area
        sm = mean86 + max(f_mean, 0.0) / area
        room = 1.0 / sf - sm / r86["yield_MPa"]
        return sa / (r86["endurance_MPa"] * room) if room > 0 else None

    q_gentle = rows["ratified_nominal"]["by_mu"]["0.1"]["friction_N"] / L * PEEK_RELAX_FLOOR
    for alloy, row in d["seam_by_alloy"].items():
        r86 = shipped["by_alloy"][alloy]
        mean86 = next(o["mean_MPa"] for o in r86["by_offset"] if o["offset_um"] == 50)
        k86 = next(o["k_break_even"] for o in r86["by_offset"] if o["offset_um"] == 50)
        assert row["gentle_grip_N_per_mm"] == pytest.approx(q_gentle, abs=1e-6)
        assert row["seam_k_86"] == pytest.approx(k86, abs=1e-4), alloy     # 86 caches its k to four decimals (left so: 87 reads it in a control only)
        assert row["seam_k_at_wall_ceiling_87"] == d87["C_wire_behind_liner"]["by_alloy"][alloy]["seam_k_at_route_capacity"]
        ea_w = ALLOY_PROPERTIES[alloy]["E_GPa"] * 1e3 * area
        q_adv = rows["window_ceiling"]["by_mu"]["0.4"]["friction_N"] / L
        assert row["adverse_grip_N_per_mm"] == pytest.approx(q_adv, abs=1e-3)
        ks, prev = [], None
        for sh, g in row["by_share"].items():
            rev = g["adverse"]["sway_reversed"]
            assert rev["F_amp_N"] <= cap + 1e-6 and g["adverse"]["sway_reversed_hot_preload"]["F_amp_N"] <= cap + 1e-6
            if not rev["wall_or_slip_reached"] and rev["F_amp_N"] > 0:
                assert delta_of(rev["F_amp_N"], q_adv, ea_w) == pytest.approx(float(sh) * shift_hi * 1e-3, rel=2e-4), (alloy, sh)
            assert g["gentle_one_sided"]["seam_k"] <= g["seam_k_adverse_sway"] + 1e-9, (alloy, sh)
            for cname, cell in g["adverse"].items():
                if cname.startswith("sway_reversed") and cell["wall_or_slip_reached"] and cell["F_mean_N"] == 0.0:
                    assert cell["seam_k"] == pytest.approx(row["seam_k_at_wall_ceiling_87"], abs=1e-6), (alloy, sh, cname)
                expected = k_sod(cell["F_amp_N"], cell["F_mean_N"], r86, mean86)
                assert (cell["seam_k"] is None) == (expected is None), (alloy, sh, cname)
                if expected is not None:
                    assert cell["seam_k"] == pytest.approx(expected, abs=1e-6), (alloy, sh, cname)
            adv = g["adverse"]
            assert g["seam_k_adverse_sway"] == max(adv["sway_reversed"]["seam_k"], adv["sway_one_sided"]["seam_k"])
            assert g["seam_k_adverse_with_preload"] == max(c["seam_k"] for c in adv.values())
            gen = g["gentle_one_sided"]
            assert gen["seam_k"] == pytest.approx(k_sod(gen["F_amp_N"], gen["F_mean_N"], r86, mean86), abs=1e-6), (alloy, sh)
            if prev is not None:
                assert g["seam_k_adverse_sway"] >= prev - 1e-9, (alloy, sh)
            prev = g["seam_k_adverse_sway"]
            ks.append(g["seam_k_adverse_sway"])
        assert ks[0] == pytest.approx(row["seam_k_86"], abs=1e-6)
        assert row["wire_stretch_at_wall_cap_um_max"] == pytest.approx(cap * (a + L) / ea_w * 1e3, abs=1e-6), alloy
        if row["adverse_share_at_wall_cap_exact"] is not None:
            assert row["adverse_share_at_wall_cap_exact"] == pytest.approx(delta_of(cap, q_adv, ea_w) / (shift_hi * 1e-3), abs=1e-6)
    # the pad
    pads = d["pad_sway_share1_upper_whisker_high"]
    assert all(0.0 <= v["fraction_of_shift"] <= 1.0 for v in pads.values())
    assert min(v["fraction_of_shift"] for k, v in pads.items() if k.startswith("window_floor")) >= \
        max(v["fraction_of_shift"] for k, v in pads.items() if not k.startswith("window_floor"))
    # heat
    a_fl = ALLOY_PROPERTIES[ALLOY_BASELINE]["alpha_1K"]
    spans = {"gap_and_shank_disc_on_sleeve_top": (s55.PEEK_GAP_MM + s55.SHANK_LEN_MM, s55.FLANGE_THK_MM),
             "gap_only_shank_held_at_its_end": (s55.PEEK_GAP_MM, s55.SHANK_LEN_MM + s55.FLANGE_THK_MM)}
    for key, v in th["by_reading"].items():
        peek, ti = spans[key.split("__")[0]]
        per_k = (ALPHA_PEEK_1K * peek + a_fl * ti - a_fl * (a + L)) * 1e3
        assert v["shift_um_per_K"] == pytest.approx(per_k, abs=1e-4), key
        if "__window_floor__" in key:
            assert v["hot"]["grip_N_per_mm"] == 0.0 and v["hot"]["root_F_N"] == 0.0, key
            assert v["hot"]["pad_recedes_um"] == pytest.approx(v["hot"]["shift_um"], abs=0.011), key
    al = th["against_l1"]
    floor_hot = [v["hot"]["pad_recedes_um"] for k, v in th["by_reading"].items() if "__window_floor__" in k]
    assert al["hot_floor_part_past_smaller_lower_margin"] == sum(x > th["l1_margin_to_lower_edge_min_um"] for x in floor_hot)
    assert al["cold_min_protrusion_um"] == min(v["cold"]["pad_protrudes_um"] for v in th["by_reading"].values())
    # the sleeve and the controls
    g77 = json.loads((MECHANICAL / "anchor_torque_path.json").read_text(encoding="utf-8"))["geometry"]
    a_sl = math.pi * ((g77["sleeve_outer_radius_m"] * 1e3) ** 2 - (g77["shank_radius_m"] * 1e3) ** 2)
    k_sl = E_PEEK_PA / 1e6 * a_sl / (s55.PEEK_GAP_MM + s55.SHANK_LEN_MM)
    assert d["sleeve_vs_wire"]["sleeve_k_N_per_mm"] == pytest.approx(k_sl, abs=0.1)
    k_wire = min(cap, rows["window_ceiling"]["by_mu"]["0.4"]["friction_N"]) / (shift_hi * 1e-3)
    assert d["sleeve_vs_wire"]["ratio"] == pytest.approx(k_sl / k_wire, abs=0.06)
    t_ref = d90["inputs"]["assembly_temperature_c"]
    dalpha_r = (ALPHA_PEEK_1K - a_fl) * D_BUS_ROD_MM / 2 * 1e3
    temps = th["temperatures_c"]
    # the flip keys are the margins' DISPLAY (a label); the margin itself is the cached unrounded value (in-silico
    # §When Modifying #6 — a label is not a number to compute from)
    margin_of = {f"{m:.1f}": m for pair in th["l1_margin_um_90_model_edges"].values() for m in pair}
    assert len(margin_of) == 2 * len(th["l1_margin_um_90_model_edges"])
    for key, v in th["flip_effective_cte_ppm_K"].items():
        sname, tname = key.split("__")
        peek = spans[sname][0]
        t_lo, t_hi = temps[tname]
        cold = v["cold_tightest_grip_vs_upper_margin_ppm_K"]
        lo_m, hi_m = sorted(cold, key=float)
        assert a_fl * 1e6 < cold[lo_m] <= cold[hi_m] < ALPHA_PEEK_1K * 1e6
        # cold: at the threshold the tightest grip's protrusion equals the margin — the closed form re-implemented here
        i20 = rows["window_ceiling"]["interference_radial_um"]
        q_cold = rows["window_ceiling"]["by_mu"]["0.4"]["friction_N"] / L * (i20 - dalpha_r * (t_lo - t_ref)) / i20
        ea_wb = ALLOY_PROPERTIES[ALLOY_BASELINE]["E_GPa"] * 1e3 * area
        ea_lr = ea_l * PEEK_RELAX_FLOOR
        for m_key, alpha in cold.items():
            dlt = abs((alpha * 1e-6 - a_fl) * peek * (t_lo - t_ref))
            s_sum = ea_wb + ea_lr
            r = ea_lr / s_sum
            quad = (r * (1 - r / 2) / ea_wb - 1 / s_sum + (1 - r ** 2) / (2 * ea_lr)) / q_cold
            lin = a / ea_wb + L / s_sum
            f = (-lin + math.sqrt(lin ** 2 + 4 * quad * dlt)) / (2 * quad)
            assert f < cap
            pad = f * (1 - r) / q_cold * f * ((1 + r) / (2 * ea_lr) - (1 - r) / (2 * ea_wb)) * 1e3
            assert pad == pytest.approx(margin_of[m_key], abs=1e-6), (key, m_key)
        # hot: a floor part grips with nothing there, so the threshold is analytic — α_Ti + m/(L_PEEK·ΔT)
        for m_key, alpha in v["hot_floor_part_vs_lower_margin_ppm_K"].items():
            exact = (a_fl + margin_of[m_key] * 1e-3 / (peek * (t_hi - t_ref))) * 1e6
            if exact > ALPHA_PEEK_1K * 1e6:
                assert alpha is None, (key, m_key)
            else:
                assert alpha == pytest.approx(exact, abs=1e-6), (key, m_key)
    c = d["controls"]
    for v in c["virgin"]:
        assert v["F_fe_wall_shear_N"] <= v["F_closed_N"] * (1 + 1e-3) and v["pad_fe_wall_shear_um"] >= v["pad_closed_um"] * (1 - 1e-3)
        assert v["F_fe_rigid_N"] == pytest.approx(v["F_closed_N"], rel=2e-3)
        assert v["pad_fe_rigid_um"] == pytest.approx(v["pad_closed_um"], rel=2e-3, abs=1e-3)
    m = c["masing_loop"]
    assert m["F_amp_fe_N"] == pytest.approx(m["F_amp_masing_N"], rel=2e-3)
    assert abs(m["F_mean_fe_N"] - m["F_mean_masing_N"]) <= 2e-3 * m["F_amp_masing_N"]
    assert 0.0 < c["stick_compliance_effect_on_F_max"] < 0.05
    assert all(s["F_rel"] <= 1e-3 and s["pad_rel"] >= -1e-3 for s in c["stick_compliance_at_tightest_grip"])
    # the hot preload on both spans — `103`'s seam input for each premise: the relaxed liner's virgin force at the span's
    # hot shift, by the closed form re-implemented here; and the gap-only span's hot threshold row
    t_hot = temps["capsule_model_edges_90"][1]
    i20c = rows["window_ceiling"]["interference_radial_um"]
    q_hot = rows["window_ceiling"]["by_mu"]["0.4"]["friction_N"] / L * max(0.0, i20c - dalpha_r * (t_hot - t_ref)) / i20c
    ea_lr = ea_l * PEEK_RELAX_FLOOR

    def delta_relaxed(f, ea_w):
        s_sum = ea_w + ea_lr
        r = ea_lr / s_sum
        s_top, s_bot = f * (1 - r) / q_hot, f * r / q_hot
        return (f * a / ea_w + s_bot * f * (1 - r / 2) / ea_w + (L - s_top - s_bot) * f / s_sum
                + s_top * f * (1 + r) / (2 * ea_lr))
    for alloy, row in d["seam_by_alloy"].items():
        hp, ea_w = row["hot_preload"], ALLOY_PROPERTIES[alloy]["E_GPa"] * 1e3 * area
        fl = s55.cem("cathode_flange")
        ea3_ti = ALLOY_PROPERTIES[ALLOY_BASELINE]["E_GPa"] * 1e3 * math.pi / 4 * (fl["shank_diameter_mm"] ** 2 - fl["bore_diameter_mm"] ** 2)
        ea3_p = E_PEEK_PA / 1e6 * PEEK_RELAX_FLOOR * a_sl
        al3 = (ea3_ti * a_fl + ea3_p * ALPHA_PEEK_1K) / (ea3_ti + ea3_p)      # the shank's run bonded, by mixtures
        assert hp["zone3_fit_bonded_shank"]["alpha_shank_run_ppm_K"] == pytest.approx(al3 * 1e6, abs=1e-4)
        peek32, ti32 = spans["gap_and_shank_disc_on_sleeve_top"]
        for cell, shift_key, grow in ((hp, "shift_um_span32", ALPHA_PEEK_1K * peek32 + a_fl * ti32),
                                      (hp["zone3_fit_bonded_shank"], "shift_um",
                                       ALPHA_PEEK_1K * s55.PEEK_GAP_MM + al3 * s55.SHANK_LEN_MM + a_fl * s55.FLANGE_THK_MM)):
            shift = (grow - ALLOY_PROPERTIES[alloy]["alpha_1K"] * (a + L)) * (t_hot - t_ref)
            assert cell[shift_key] == pytest.approx(shift * 1e3, abs=0.006), (alloy, shift_key)
            assert not cell["capped"] and cell["F_N_relaxed_liner"] < min(q_hot * L, cap), alloy
            assert delta_relaxed(cell["F_N_relaxed_liner"], ea_w) == pytest.approx(shift, rel=1e-3), (alloy, shift_key)
    gap_hot = [v["hot_floor_part_vs_lower_margin_ppm_K"] for k, v in th["flip_effective_cte_ppm_K"].items()
               if k.startswith("gap_only")]
    big = max(gap_hot[0], key=float)
    vals = [x[big] for x in gap_hot if x[big] is not None]
    assert th["flip_vs_larger_margin_ppm_K"]["hot_floor_part_zone3_fit_gap_only"] == ([min(vals), max(vals)] if vals else [])




def test_anchor_wood_share_cte_share_front():
    """103's (CTE, share) fronts (2026-10-21, read by 104): per premise, the configurations no other beats on both axes,
    kept every FRONT_STEP of share. CAN catch: a front that is not non-dominated (a CTE that rises along it, a share that
    does not); ends off the model's own extremes (the free sleeve at share 0; the larger rigid-bark cap of states 2 and 3;
    a CTE below the model's floor); kept points closer than the declared step. CANNOT: see a configuration
    the grids do not visit — the front is the grids' front."""
    d = json.loads((MECHANICAL / "anchor_wood_share.json").read_text(encoding="utf-8"))
    for block, sh, cte_free, cte_min in ((d, d["share"], 47.0, d["heat"]["cte_min_ppm_K_over_the_model"]),
                                         (d["zone3_fit"], d["zone3_fit"]["share"], d["zone3_fit"]["cte_free_sleeve_ppm_K"],
                                          d["zone3_fit"]["heat"]["cte_min_ppm_K_over_the_model"])):
        fr = block["cte_share_front"]
        ctes, shs = fr["cte_ppm_K"], fr["share_of_102_shift"]
        assert len(ctes) == len(shs) >= 2
        assert all(b < a + 1e-9 for a, b in itertools.pairwise(ctes))
        assert all(b > a for a, b in itertools.pairwise(shs))
        assert all(b - a >= fr["step"] - 1e-9 for a, b in itertools.pairwise(shs[:-1]))
        assert ctes[0] == pytest.approx(cte_free, abs=1e-3) and shs[0] == 0.0
        cap = max(*sh["state2_cap_rigid_bark"].values(), *sh["state3_cap_rigid_bark_of_102_shift"].values())
        assert shs[-1] == pytest.approx(cap, abs=1e-6)
        assert min(ctes) >= cte_min - 1e-3


def test_anchor_wood_share_zone3_fit_invariants():
    """103's `zone3_fit` block (00_07 HW.43, the heat with the flange on a Zone-3 fit, closed 2026-10-20): the sleeve as
    TWO sections — the Zone-3 shank's run, the CEM's Ti shank (less the bus channel) bonded to the PEEK around it, and the
    PEEK gap below it — recomputed HERE from the CEM, the lib and the caches by the closed forms of each state, not by
    the script's 3-node solver or its element chain.

    CAN catch: the composite's section, stiffness or CTE off its rule of mixtures; the CTE read over the wrong length
    (`102`'s gap-only convention: the shank's run at the flange alloy's CTE); a state-2 share or CTE off the series chain
    over the two sections; a state-3 share or CTE at a rigid tie off its segments when the tie sits inside or below the
    shank's run; a threshold that does not land its event (Ta's seam on `102`'s gap-only preload); a reading off its
    definition; the CTE floor, the sign-change CTE, the coupled floor, the reversed fraction or the «only shortens» flag
    off their forms on the gap; the element-chain control or the monotone controls out of tolerance. CANNOT: judge the
    rigid fit (its holding force is not in the tree), the CEM's placeholder shank, or a rigid tie on the Ti run as a
    model of a callus ring — the script's declared ceilings.
    """
    import importlib.util

    from lib.constants import ALLOY_BASELINE, ALLOY_PROPERTIES, ALPHA_PEEK_1K, E_PEEK_PA, PEEK_RELAX_FLOOR
    d = json.loads((MECHANICAL / "anchor_wood_share.json").read_text(encoding="utf-8"))
    z = d["zone3_fit"]
    spec = importlib.util.spec_from_file_location("s103_z3", REPO / "tools/in_silico/scripts/103_anchor_wood_share.py")
    s103 = importlib.util.module_from_spec(spec)
    sys.modules["s103_z3"] = s103
    spec.loader.exec_module(s103)
    s55 = s103.s55
    g77 = json.loads((MECHANICAL / "anchor_torque_path.json").read_text(encoding="utf-8"))["geometry"]
    b78 = json.loads((REPO / "tools/in_silico/cache/thermal/flange_cambium_heat.json").read_text(encoding="utf-8"))
    d87 = json.loads((MECHANICAL / "pogo_sway_transfer.json").read_text(encoding="utf-8"))
    d102 = json.loads((MECHANICAL / "wire_liner_shear_lag.json").read_text(encoding="utf-8"))
    d86 = json.loads((MECHANICAL / "coaxiality_allocation.json").read_text(encoding="utf-8"))
    fl = json.loads((REPO / "tools/cad/cem/cathode_flange.json").read_text(encoding="utf-8"))
    ti = ALLOY_PROPERTIES[ALLOY_BASELINE]
    aw, ap, aa = s103.ALPHA_XYLEM_GREEN_1K, ALPHA_PEEK_1K, ti["alpha_1K"]
    l_sh = fl["shank_length_mm"]
    span = s55.PEEK_GAP_MM + l_sh
    gap = span - l_sh
    r_s, r_b = g77["sleeve_outer_radius_m"] * 1e3, g77["shank_radius_m"] * 1e3
    a_p = math.pi * (r_s ** 2 - r_b ** 2)
    a_sh = math.pi / 4 * (fl["shank_diameter_mm"] ** 2 - fl["bore_diameter_mm"] ** 2)
    ea_p = {"sway": E_PEEK_PA / 1e6 * a_p, "slow": E_PEEK_PA / 1e6 * PEEK_RELAX_FLOOR * a_p}
    ea_ti = ti["E_GPa"] * 1e3 * a_sh
    ea_c = {ld: ea_ti + v for ld, v in ea_p.items()}
    al_c = (ea_ti * aa + ea_p["slow"] * ap) / ea_c["slow"]
    assert z["shank"]["ti_section_mm2"] == pytest.approx(a_sh, abs=1e-6)
    assert z["alpha_composite_ppm_K"] == pytest.approx(al_c * 1e6, abs=1e-6)
    assert z["composite_vs_102_gap_only_offset_ppm_K"] == pytest.approx((al_c - aa) * l_sh / gap * 1e6, abs=1e-4)

    def comp(d1, d2, ld):
        return max(0.0, min(d2, l_sh) - d1) / ea_c[ld] + max(0.0, d2 - max(d1, l_sh)) / ea_p[ld]

    def free(d1, d2):
        return max(0.0, min(d2, l_sh) - d1) * al_c + max(0.0, d2 - max(d1, l_sh)) * ap

    def cte(s):                                        # `102`'s gap-only convention: the shank's run at the Ti's CTE
        return (s - aa * l_sh) / gap * 1e6
    ks = {ld: 1 / comp(0.0, span, ld) for ld in ("sway", "slow")}
    assert z["stiffness_N_per_mm"]["sleeve_whole"] == pytest.approx(ks, abs=0.1)
    assert z["cte_free_sleeve_ppm_K"] == pytest.approx(cte(free(0.0, span)), abs=1e-4)
    ann = math.pi / 4 * (b78["bark"]["flange_diameter_mm"] ** 2 - (2 * r_s) ** 2)
    barks = {"thin_contact_78": b78["bark"]["thin_mm"], "thick_side_78": b78["bark"]["thick_mm"]}
    tie = {t: tv + b78["inputs"]["phloem_mm"] for t, tv in barks.items()}
    dvs = {k: v * 1e3 for k, v in d87["inputs"]["depth_span_m"].items()}
    dv_ceil, d_deep = max(dvs.values()), max(tie.values())
    assert min(tie.values()) < l_sh < d_deep        # the two install-day cambium readings sit either side of the shank's end
    kf_read = [ev * ann / tv for ev in s103.E_BARK_RADIAL_MPA.values() for tv in barks.values()]
    k_a = [2 * math.pi * math.sqrt(lr * rt) * g77["gyroid_length_m"] * 1e3 / ln
           for lr, rt in s103.G_PAIRS_MPA.values() for ln in s103.LN_R_OVER_R]
    bonds = {"anode_bond_stiff": max(k_a), "anode_bond_soft": min(k_a)}

    lock1 = json.loads((REPO / "tools/cad/cem/mechanical_lock.zone1.json").read_text(encoding="utf-8"))
    l_z1 = lock1["shank_length_mm"]
    ea1_ti = ti["E_GPa"] * 1e3 * math.pi / 4 * (lock1["shank_diameter_mm"] ** 2 - lock1["bore_diameter_mm"] ** 2)
    al_z1 = (ea1_ti * aa + ea_p["slow"] * ap) / (ea1_ti + ea_p["slow"])

    def w_a(dv, ax=aw):
        return ax * dv - al_z1 * l_z1 - aa * (dv - span - l_z1)

    def kc_of(kf, ka):
        return 0.0 if kf == 0 else 1 / (1 / ka + 1 / kf)

    def sh2(kf, ka):
        kc = kc_of(kf, ka)
        return kc / (kc + ks["sway"])

    def ae2(kf, ka, dv, ax=aw):
        kc, e0 = kc_of(kf, ka), free(0.0, span)
        return cte(e0 + (w_a(dv, ax) - e0) * kc / (kc + ks["slow"]))

    def seg(ka, dd, ld):
        return ka / (ka + 1 / comp(dd, span, ld))

    def sh3(ka, dd, dv, rigid_bark=False):
        return (dd / dv if rigid_bark else 0.0) + seg(ka, dd, "sway") * (dv - dd) / dv

    def ae3(ka, dd, dv, rigid_bark=False, ax=aw):
        e_lo = free(dd, span)
        upper = ax * dd if rigid_bark else free(0.0, dd)
        return cte(upper + e_lo + (w_a(dv, ax) - ax * dd - e_lo) * seg(ka, dd, "slow"))

    sh = z["share"]
    read2 = [sh2(kf, ka) for kf in kf_read for ka in k_a]
    assert (sh["state2_at_air_dry_readings"]["min"], sh["state2_at_air_dry_readings"]["max"]) == pytest.approx((min(read2), max(read2)), abs=1e-6)
    depths = [s103.DEPTH_MIN + (dd - s103.DEPTH_MIN) * i / 40 for dd in tie.values() for i in range(41)]
    for b, ka in bonds.items():
        assert sh["state2_cap_rigid_bark"][b] == pytest.approx(ka / (ka + ks["sway"]), abs=1e-6), b
        free3 = [sh3(ka, dd, dv) * dv / dv_ceil for dd in depths for dv in dvs.values()]
        got = sh["state3_no_bearing_any_depth_of_102_shift"][b]
        assert (got["min"], got["max"]) == pytest.approx((min(free3), max(free3)), abs=1e-6), b
        assert sh["state3_cap_rigid_bark_of_102_shift"][b] == pytest.approx(
            max(sh3(ka, dd, dv, True) * dv / dv_ceil for dd in depths for dv in dvs.values()), abs=1e-6), b

    # Ta's seam on `102`'s own closed form with `102`'s preload on the gap-only span
    geo = d102["geometry"]
    shipped = d86["by_geometry"][next(k for k in d86["by_geometry"] if k.startswith("shipped"))]["by_alloy"]
    amp86, off86 = d102["seam_86_inputs"]["amplitude_MPa"], d102["seam_86_inputs"]["offset_um"]
    grips = d102["grip"]["by_part_N_per_mm_at_20C"]["window_ceiling"]
    shift_hi = max(d102["sway_input"]["shift_um_87"]["upper_whisker"]) * 1e-3

    def seam(alloy, share, preload):
        row86 = shipped[alloy]
        mean86 = next(o["mean_MPa"] for o in row86["by_offset"] if o["offset_um"] == off86)
        pair = s103.s102.Pair(grips[max(grips, key=float)], ALLOY_PROPERTIES[alloy]["E_GPa"] * 1e3 * geo["wire_area_mm2"],
                              geo["liner_EA_N"], geo["bare_run_mm"], geo["liner_run_mm"], geo["wall_cap_N_23C"])
        c = pair.cycle(share * shift_hi, 0.0)
        f_amp, f_mean = c["F_amp"], c["F_mean"]
        if preload:
            f_mean = min(f_mean + d102["seam_by_alloy"][alloy]["hot_preload"]["zone3_fit_bonded_shank"]["F_N_relaxed_liner"], pair.cap - f_amp)
        return s103.s102.soderberg_k(amp86, mean86, f_amp, f_mean, geo["wire_area_mm2"], row86)

    def event(name, share, c):
        if name.startswith("share_"):
            return share - float(name.split("_")[1])
        if name.startswith("ta_k1_"):
            return seam("Ta", share, name.endswith("hot_preload")) - 1.0
        return flip_cte[name] - c                         # the threshold rides beside its label, never parsed out of it
    thr_flip = d102["thermal"]["flip_vs_larger_margin_ppm_K"]
    flip_cte = {**{f"hot_flip_{x:g}": x for x in thr_flip["hot_floor_part_zone3_fit_gap_only"]},
                **{f"cold_flip_{x:g}": x for x in thr_flip["cold_zone3_fit_gap_only"]}}
    names = {f"share_{r:g}" for r in s103.SHARE_ROWS} | {"ta_k1_sway_alone", "ta_k1_hot_preload"} | \
        {f"hot_flip_{x:g}" for x in thr_flip["hot_floor_part_zone3_fit_gap_only"]} | \
        {f"cold_flip_{x:g}" for x in thr_flip["cold_zone3_fit_gap_only"]}
    T2, T3 = z["state2_bearing_N_per_mm"], z["state3_tie_depth_mm_no_bearing"]
    assert set(T2) == names == set(T3)
    for name in names:
        for key, v2 in T2[name].items():
            dk, b = key.split("__")
            ka, dv = bonds[b], dvs[dk]

            def ev2(kf, ka=ka, dv=dv, name=name):
                return event(name, sh2(kf, ka) * dv / dv_ceil, ae2(kf, ka, dv))

            def ev3(dd, ka=ka, dv=dv, name=name):
                return event(name, sh3(ka, dd, dv) * dv / dv_ceil, ae3(ka, dd, dv))
            v3 = T3[name][key]
            if v2 is None:
                assert ev2(1e12) < 0, (name, key)
            elif v2 == 0.0:
                assert ev2(s103.KF_LO) >= 0, (name, key)
            else:
                assert abs(ev2(v2)) < 2e-3, (name, key, v2)
            if v3 is None:
                assert ev3(s103.DEPTH_MIN) < 0, (name, key)
            elif v3 == "deepest":
                assert ev3(d_deep) >= 0, (name, key)
            else:
                assert ev3(v3 - 1e-3) >= -2e-3 and ev3(v3 + 1e-3) <= 2e-3, (name, key, v3)

    def group(thr, name):
        return {f"{x}__{k}": v for x, vals in thr.items() if x == name or x.startswith(name + "_flip_") for k, v in vals.items()}
    for name, cell in z["readings"]["state2"].items():
        stiff = [v for k, v in group(T2, name).items() if k.endswith("anode_bond_stiff")]
        soft = [v for k, v in group(T2, name).items() if k.endswith("anode_bond_soft")]
        assert cell == {"no_below": None if None in stiff else min(stiff), "yes_above": None if None in soft else max(soft)}, name
    for name, cell in z["readings"]["state3"].items():
        dep = [v for k, v in group(T3, name).items() if k.endswith("anode_bond_stiff")]
        assert cell["reached_at_any_depth"] == ("deepest" in dep), name
    sv = z["seam_on_102_closed_form"]["Ta"]
    assert sv["state1"]["hot_preload"] == pytest.approx(seam("Ta", 0.0, True), abs=1e-6)
    for b, ka in bonds.items():
        least = sv["state3_least_any_depth_and_bearing"][b]
        for corner, pre in (("adverse_reversed", False), ("adverse_reversed_hot_preload", True)):
            assert least[corner] == pytest.approx(min(seam("Ta", sh3(ka, d_deep, dv) * dv / dv_ceil, pre) for dv in dvs.values()), abs=1e-6)

    # the heat: the CTE floor over the ends of every axis and the depth axis, against the sign change on the gap
    h = z["heat"]
    grid_d = [s103.DEPTH_MIN + (d_deep - s103.DEPTH_MIN) * i / 40 for i in range(41)]
    ctes = [ae2(kf, ka, dv) for kf in (0.0, 1e12) for ka in bonds.values() for dv in dvs.values()]
    ctes += [ae3(ka, dd, dv, rb) for rb in (False, True) for ka in bonds.values() for dd in grid_d for dv in dvs.values()]
    rev = aa * (s55.PEEK_GAP_MM - s55.LINER_PROTRUSION_MM + s55.LINER_LENGTH_MM - s55.FLANGE_THK_MM - l_sh) / gap * 1e6
    floor = cte(min(w_a(dv) for dv in dvs.values()))
    assert (h["cte_min_ppm_K_over_the_model"], h["cte_travel_reverses_ppm_K_102"]) == pytest.approx((min(ctes), rev), abs=2e-3)
    assert h["wood_only_shortens_the_pad_travel"] == (min(ctes) > rev)
    assert h["cte_floor_span_follows_the_wood_ppm_K"] == pytest.approx(floor, abs=1e-5)
    assert h["reversed_shift_per_K_at_most_of_free_sleeve"] == pytest.approx((rev - floor) / (cte(free(0.0, span)) - rev), abs=1e-5)
    gd = h["deeper_tie_reaching_the_sign_change_mm_from_flange_seat"]
    assert d_deep < gd < span and ae3(bonds["anode_bond_stiff"], gd, dv_ceil, True) == pytest.approx(rev, abs=2e-3)
    assert h["thresholds_102_ppm_K"] == {"cold": thr_flip["cold_zone3_fit_gap_only"], "hot": thr_flip["hot_floor_part_zone3_fit_gap_only"]}
    ax_rev = h["xylem_cte_at_which_the_wood_reverses_the_travel_ppm_K"] * 1e-6        # lands on the sign change
    ctes_rev = [ae2(kf, ka, dv, ax_rev) for kf in (0.0, 1e12) for ka in bonds.values() for dv in dvs.values()]
    ctes_rev += [ae3(ka, dd, dv, rb, ax_rev) for rb in (False, True) for ka in bonds.values() for dd in grid_d for dv in dvs.values()]
    assert min(ctes_rev) == pytest.approx(rev, abs=2e-3)
    assert f"never falls below {math.floor(round(min(ctes) * 100, 9)) / 100:.2f} ppm/K" in z["verdict"]
    c = d["controls"]
    assert c["solver_vs_element_chain_max_miss_of_load_scale"] < 1e-8 and max(c["monotone_worst_step_zone3_fit"].values()) < 1e-8




















RADIO = CACHE / "radio"


def _shadow_direct_homogeneous(eps, a, rho, pol, n_max, f_hz, phi_deg):
    """The homogeneous stem in its DIRECT closed form — c_n with q = k₁/β (TM) or k₁/(β·ε_r) (TE) — not 107's layered
    admittance recursion, and not its interior amplitudes: a second road to the same cells. TM's source is an electric
    line along the stem (H_n, J_n); TE's is a line of dipoles tangential to the bark (H_n′, J_n′)."""
    from scipy.special import h2vp, hankel2, jv, jvp
    beta = 2 * math.pi * f_hz / 299_792_458.0
    k1 = beta * np.sqrt(complex(eps))
    k1 = k1.conjugate() if k1.imag > 0 else k1          # e^{jωt}: the decaying branch
    q = k1 / beta if pol == "TM" else k1 / beta / complex(eps)
    ns = np.arange(-n_max, n_max + 1)
    alpha, tau = ((hankel2(ns, beta * rho), jv(ns, beta * rho)) if pol == "TM"
                  else (h2vp(ns, beta * rho), jvp(ns, beta * rho)))
    num = jvp(ns, beta * a) * jv(ns, k1 * a) - q * jv(ns, beta * a) * jvp(ns, k1 * a)
    den = h2vp(ns, beta * a) * jv(ns, k1 * a) - q * hankel2(ns, beta * a) * jvp(ns, k1 * a)
    c = -alpha * num / den
    p0 = float(np.sum(np.abs(tau) ** 2))
    p_in = (p0 + float(np.real(np.sum(c * alpha)))) / p0
    p_rad = float(np.sum(np.abs(tau + c) ** 2)) / p0
    phi = np.deg2rad(np.asarray(phi_deg, float))
    F = np.exp(1j * np.outer(phi, ns)) @ ((1j ** ns) * (tau + c))
    front_free = abs(np.sum((1j ** ns) * tau)) ** 2
    field = np.abs(F) ** 2 / front_free
    return p_in, p_rad, 10 * np.log10(field / p_in), 10 * np.log10(field)




def test_stem_radio_shadow_invariants():
    """107 (00_07 HW.6, the trunk-shadow leg): every homogeneous row against the DIRECT closed form computed here, and
    every row's derived fields against its own powers and gains.

    CAN catch: a wrong matching across the surface (a swapped q between TM and TE, a dropped derivative, a sign in the
    Hankel term) — the direct form shares no code with the script's recursion; a far-field phase or a normalisation
    that moved; a reaction term that drifted from P_in; an efficiency, an absorbed share, a front-minus-back, a
    front-minus-side or a 3-dB sector that does not follow from the cached gains and powers; a cache whose energy
    balance or truncation control was recorded above its own tolerance; a reading whose layers no longer reach the
    stem's radius. CANNOT catch: a wrong INPUT (a permittivity, a radius, a standoff — their readings carry their
    sources), a defect that only a layered row would show beyond the energy balance the script gates at runtime, or
    anything the two-dimensional idealization drops (the declared ceilings).
    """
    pytest.importorskip("scipy")
    d = json.loads((RADIO / "stem_radio_shadow.json").read_text(encoding="utf-8"))
    f_hz = d["frequency_Hz"]
    tol = d["tolerances"]
    homogeneous = 0
    for row in d["cases"]:
        g = row["gain_dB"]
        assert row["front_minus_back_dB"] == pytest.approx(g["0"] - g["180"], abs=2e-3)
        assert row["front_minus_side_dB"] == pytest.approx(g["0"] - g["90"], abs=2e-3)
        assert row["efficiency"] == pytest.approx(row["p_rad_over_p0"] / row["p_in_over_p0"], abs=2e-5)
        absorbed = sum(row["absorbed_by_layer_axis_out"])
        assert absorbed == pytest.approx(1 - row["efficiency"], abs=1e-4), "the energy balance does not close"
        assert abs(row["controls"]["balance_rel_miss"]) <= tol["balance"]
        assert row["controls"]["truncation_max_dF"] <= tol["truncation"]
        assert row["gain_dB_min"] <= min(g.values()) + 1e-9, "the fine-grid null must not sit above a report cell"
        assert row["layers_axis_out"][-1][0] == pytest.approx(row["dbh_m"] / 2, abs=1e-6)
        assert row["rho_src_m"] == pytest.approx(row["dbh_m"] / 2 + row["standoff_mm"] / 1e3, abs=1e-6)
        if len(row["layers_axis_out"]) == 1:
            homogeneous += 1
            r, e_re, e_im = row["layers_axis_out"][0]
            p_in, p_rad, gdb, fdb = _shadow_direct_homogeneous(complex(e_re, -e_im), r, row["rho_src_m"],
                                                               row["polarization"], row["n_max"], f_hz,
                                                               [int(k) for k in g])
            assert row["p_in_over_p0"] == pytest.approx(p_in, rel=2e-5)
            assert row["p_rad_over_p0"] == pytest.approx(p_rad, rel=2e-5)
            for k, v, w in zip(g, gdb, fdb, strict=True):
                assert g[k] == pytest.approx(float(v), abs=2e-3), f"{row['polarization']} {k}°"
                assert row["field_same_current_dB"][k] == pytest.approx(float(w), abs=2e-3)
    assert homogeneous > 0, "no homogeneous row — the direct closed form checked nothing"
    c = d["controls"]
    assert c["free_space_max_abs_F_minus_free"] <= tol["free_space"]
    assert c["lossless_max_rel_power_miss"] <= tol["lossless"]


def test_stem_radio_shadow_dbh_sweep():
    """107's stem-diameter sweep (00_07 HW.6; the width sweep's review of 2026-10-22 night, F1): the diameter is the
    second resonant axis, so the sweep over canon's whole DBH range — not the three named stems — carries the sector's
    floor and the ratified rule's margin.

    CAN catch: an axis that does not start at canon's smallest host or end at the bark table's last stem; a bark per
    stem that is not the table's value at a named stem or not linear between them; a sweep that skipped a width, bark,
    standoff or polarization cell; a recorded identity miss above zero or fewer named-stem rows revisited than the
    width sweep has; a rule block whose flag, floors or attaining rows do not follow from the per-stem envelope; a
    beyond-table probe whose assumptions are unlabelled, whose per-assumption first failing stem contradicts its own
    envelope, or whose overall rule is not the worst of them; per-polarization monotonicity counts that do not sum to the
    total or exceed the cells. CANNOT catch: an extreme between two grid stems or widths (the step is the ground), a wrong
    input, or what the 2-D model drops."""
    d = json.loads((RADIO / "stem_radio_shadow.json").read_text(encoding="utf-8"))
    ds, sw = d["dbh_sweep"], d["width_sweep"]
    dbh_min_cm = round(d["readings"]["geometry"]["dbh_m"]["values"][0] * 100, 2)
    named_cm = sorted(round(v * 100, 2) for v in d["readings"]["geometry"]["dbh_m"]["values"])
    assert ds["axis_cm"][0] == dbh_min_cm and ds["axis_cm"][1] == max(named_cm), "the DBH axis does not span canon's range"
    assert ds["bark_named_stems_cm"] == named_cm
    stems = [float(k) for k in ds["bark_mm_by_dbh_cm"]]
    assert stems == [ds["axis_cm"][0] + i * ds["step_cm"] for i in range(ds["n_stems"])]
    # the bark per stem: the named readings' own bark at a named stem, linear between the named stems
    bark_at = {round(r["dbh_m"] * 100, 2): r["layers_axis_out"][-1][0] - r["layers_axis_out"][-2][0]
               for r in d["cases"] if r["permittivity"].startswith("scots_sapwood_")}
    for cm, mm in ds["bark_mm_by_dbh_cm"].items():
        cm = float(cm)
        if cm in bark_at:
            assert mm == pytest.approx(bark_at[cm] * 1e3, abs=1e-6), f"bark at the named stem {cm} cm"
        else:
            lo = max(x for x in named_cm if x < cm)
            hi = min(x for x in named_cm if x > cm)
            want = bark_at[lo] + (bark_at[hi] - bark_at[lo]) * (cm - lo) / (hi - lo)
            assert mm == pytest.approx(want * 1e3, abs=6e-4), f"bark at {cm} cm is not linear between {lo} and {hi}"  # the cache keeps 3 decimals
    assert ds["widths_cm"] == [v[0] for v in sw["by_width"]["TM"]["within_3dB_of_front_to_deg"]], "not the width axis"
    assert ds["n_rows"] == ds["n_stems"] * len(ds["widths_cm"]) * 3 * len(ds["standoffs_mm"]) * 2, "a cell was skipped"
    c = ds["controls"]
    assert c["named_stems_reproduce_the_width_sweep_max_abs_miss"] == 0.0 and c["named_stems_rows_revisited"] == sw["n_rows"]
    assert isinstance(c["standoff_monotone_crossing_violations"], int) and c["standoff_monotone_crossing_violations"] >= 0
    bp = c["standoff_monotone_by_polarization"]
    assert set(bp) == {"TM", "TE"}
    assert sum(v["crossing_narrower_at_higher_deck"] for v in bp.values()) == c["standoff_monotone_crossing_violations"]
    assert all(0 <= v["sector_narrower_at_higher_deck"] <= v["crossing_narrower_at_higher_deck"] <= v["cells"] for v in bp.values())
    assert sum(v["cells"] for v in bp.values()) == c["standoff_monotone_cells"]
    # the rule block follows from the per-stem envelope, and the sector is the crossing's floor everywhere
    for pol in ("TM", "TE"):
        env = ds["by_dbh"][pol]
        assert [v[0] for v in env["within_3dB_of_front_to_deg"]] == stems
        for sec, cro in zip(env["within_3dB_of_front_to_deg"], env["crossing_3dB_deg"], strict=True):
            assert sec[1] == math.floor(cro[1] + 1e-9) or sec[1] == math.floor(cro[1]), (pol, sec, cro)
        for key, e in ds["extremes"][pol].items():
            if key in env:
                assert e["min"] == min(v[1] for v in env[key]) and e["max"] == max(v[2] for v in env[key]), (pol, key)
            assert all(round(a["dbh_m"] * 100, 2) in stems for a in e["min_at"] + e["max_at"])
    r = ds["rule"]
    tm = ds["by_dbh"]["TM"]
    assert r["min_sector_deg"] == min(v[1] for v in tm["within_3dB_of_front_to_deg"])
    assert r["min_crossing_deg"] == min(v[1] for v in tm["crossing_3dB_deg"])
    assert r["holds_on_1deg_grid"] == (r["min_sector_deg"] >= r["sector_deg"])
    assert r["margin_deg_fine"] == pytest.approx(r["min_crossing_deg"] - r["sector_deg"], abs=1e-9)
    assert {a["dbh_m"] for a in r["min_sector_at"]} == {v[0] / 100 for v in tm["within_3dB_of_front_to_deg"] if v[1] == r["min_sector_deg"]}
    failing = [v[0] for v in tm["within_3dB_of_front_to_deg"] if v[1] < r["sector_deg"]]
    assert r["first_stem_cm_failing_on_1deg_grid"] == (failing[0] if failing else None)
    for rows in ds["tm_sector_floor_by_bark"]["TM"].values():
        assert [v[0] for v in rows] == stems and min(v[1] for v in rows) >= r["min_sector_deg"]
    assert min(min(v[1] for v in rows) for rows in ds["tm_sector_floor_by_bark"]["TM"].values()) == r["min_sector_deg"]
    # the probe beyond the table: three labelled bark assumptions, each with its own rule block; the overall rule the worst
    b = ds["beyond_bark_table"]
    assert b["axis_cm"][0] == ds["axis_cm"][1] + ds["step_cm"]
    assert b["standoffs_mm"] == ds["standoffs_mm"]
    assert c["standoff_monotone_cells"] == ds["n_rows"] // len(ds["standoffs_mm"])
    assert c["sector_floor_rows_all_at_low_standoff"] == all(a["standoff_mm"] == min(ds["standoffs_mm"]) for a in r["min_sector_at"])
    assert set(b["assumptions"]) == {"thin_end_held", "thin_end_slope", "thick_end_slope"}
    last = str(float(ds["axis_cm"][1]))
    for name, blk in b["assumptions"].items():
        assert "ASSUMPTION" in blk["what"], name
        beyond_stems = [float(k) for k in blk["bark_mm_by_dbh_cm"]]
        assert beyond_stems == [b["axis_cm"][0] + i * ds["step_cm"] for i in range(len(beyond_stems))]
        if name == "thin_end_held":
            assert all(v == pytest.approx(ds["bark_mm_by_dbh_cm"][last], abs=1e-9) for v in blk["bark_mm_by_dbh_cm"].values())
        btm = blk["by_dbh"]["within_3dB_of_front_to_deg"]
        assert blk["rule"]["min_sector_deg"] == min(v[1] for v in btm)
        bfail = [v[0] for v in btm if v[1] < blk["rule"]["sector_deg"]]
        assert blk["rule"]["first_stem_cm_failing_on_1deg_grid"] == (bfail[0] if bfail else None)
        assert blk["rule"]["holds_on_1deg_grid"] == (not bfail)
        assert b["first_stem_cm_failing_by_assumption"][name] == blk["rule"]["first_stem_cm_failing_on_1deg_grid"]
    assert b["rule"]["min_crossing_deg"] == min(blk["rule"]["min_crossing_deg"] for blk in b["assumptions"].values())
    assert b["n_rows"] == sum(blk["n_rows"] for blk in b["assumptions"].values())
    # the A.36 spans: one value per alternative reading, the span the min/max of the single readings
    for span_key in ("rule_floor_under_a36_readings", "tm_back_floor_under_a36_readings"):
        sp = ds[span_key]
        singles = {k: v for k, v in sp["by_reading"].items() if k.startswith("single_reading_")}
        assert len(singles) == 4 and sp["span_over_single_readings"] == [min(singles.values()), max(singles.values())]


def test_stem_radio_shadow_r2_blocks():
    """The adversary-2 blocks of `107`: the report grid carries the rule angle (50°) so the loss at ±50° is a cache number;
    the rule blocks carry that loss on the floor rows; the refinements report a node no HIGHER than the grid floor (the grid
    minimum is an upper bound); the deck rows are a monotone family around the floor row; the probe past the thick end has
    its eight rows; the bark axis' TM back floor carries an A.36 span that contains the floor."""
    d = json.loads((RADIO / "stem_radio_shadow.json").read_text(encoding="utf-8"))
    for row in d["cases"]:
        assert "50" in row["gain_dB"] and row["gain_dB"]["50"] <= row["gain_dB"]["0"] + 1e-9
    for blk in (d["dbh_sweep"]["rule"], d["bark_sweep"]["rule"]):
        loss = blk["loss_at_rule_deg_dB"]
        assert len(loss["at_crossing_floor"]) == len(blk["min_crossing_at"]) and loss["n_sector_floor_rows"] == len(blk["min_sector_at"])
        assert loss["n_sector_floor_cells"] <= loss["n_sector_floor_rows"]
        assert loss["over_sector_floor_rows"][0] <= loss["over_sector_floor_rows"][1]
        # the letter and the grid agree: a sector below the rule angle means a loss above 3 dB at that angle on every floor row
        assert all((v > 3.0) == (blk["min_sector_deg"] < blk["sector_deg"]) for v in loss["at_crossing_floor"])
    for blk in (d["dbh_sweep"]["rule_floor_refinement"], d["bark_sweep"]["rule_floor_refinement"]):
        assert blk["below_the_grid_node_deg"] >= 0.0, "a finer grid found a HIGHER floor than the node it surrounds — the refinement does not surround the node"
        assert blk["n_solves"] > 1
    bs = d["bark_sweep"]
    deck = bs["deck_sensitivity_at_floor_row"]["rows"]
    assert [row[0] for row in deck] == sorted(row[0] for row in deck) and any(row[0] == 0.0 for row in deck)
    at0 = next(row for row in deck if row[0] == 0.0)
    assert at0[3] == bs["rule"]["min_crossing_deg"], "the deck family's zero row must reproduce the floor row"
    assert [row[3] for row in deck] == sorted(row[3] for row in deck), "the crossing is expected monotone in the deck on this row — if it stops being, the texts' «±1 mm ≈ 0.2°» need re-reading"
    bt = bs["beyond_thick_end_at_floor_stem"]
    floor_cm = str(round(bs["rule"]["min_crossing_at"][0]["dbh_m"] * 100, 2))
    assert len(bt["rows"]) == 8 and bt["rows"][0][0] > bs["bark_mm_by_dbh_cm"][floor_cm][1] - 1e-9, "the probe past the thick end must start past the FLOOR STEM's thick end"
    ref = bs["rule_floor_refinement"]["at"]
    # the table at the refinement's (fractional) stem: linear between the two grid stems around it, as `bark_by_dbh` derives it
    cm = ref["dbh_m"] * 100
    lo_cm, hi_cm = math.floor(cm + 1e-9), math.ceil(cm - 1e-9)
    ends = [bs["bark_mm_by_dbh_cm"][f"{float(s)}"] for s in (lo_cm, hi_cm)]
    f = 0.0 if hi_cm == lo_cm else (cm - lo_cm) / (hi_cm - lo_cm)
    lo_b, hi_b = (ends[0][k] + f * (ends[1][k] - ends[0][k]) for k in (0, 1))
    assert lo_b - 1e-6 <= ref["bark_mm"] <= hi_b + 1e-6, f"the refinement's node ({ref['bark_mm']} mm at DBH {cm:g}) lies outside the bark table ({lo_b:.3f}–{hi_b:.3f})"
    tab = bs["canon_bark_table"]
    for cm, (thin, thick) in bs["bark_mm_by_dbh_cm"].items():
        if cm in tab["single_bark_ridge_mm_by_dbh_cm"]:
            s = tab["single_bark_ridge_mm_by_dbh_cm"][cm]
            assert abs(thin - (s[0] - tab["live_phloem_mm"]["thin_end"])) < 1e-6 and abs(thick - (s[1] - tab["live_phloem_mm"]["thick_end_reading"])) < 1e-6
    assert bt["thick_end_is_an_edge_not_an_extremum"] == any(row[2] < bs["rule"]["min_crossing_deg"] for row in bt["rows"])
    a36 = bs["tm_back_floor_under_a36_readings"]["span_over_single_readings"]
    assert a36[0] <= a36[1]
    la = bs["loss_at_rule_under_a36_readings"]["span_over_single_readings"]
    assert la[0] <= max(bs["rule"]["loss_at_rule_deg_dB"]["at_crossing_floor"]) + 0.05 and la[0] <= la[1]


def test_stem_radio_shadow_bark_sweep():
    """107's dead-bark sweep (00_07 HW.6; the DBH sweep's review of 2026-10-23): the bark is the third resonant length, so
    the sweep from canon's thin to thick end — not the thin end alone — carries the rule's floor on the «phloem» reading.

    CAN catch: a bark axis whose ends are not the thin/thick table values at a named stem or not linear between them; a
    step above 1 mm; a sweep that skipped a stem, width or deck; a recorded identity miss above zero or fewer thin-end
    rows revisited than the DBH sweep has; a rule block whose floors or attaining rows do not follow from the per-stem
    envelope or the floor table; a dry/wet thick-end floor whose sector is not its crossing's floor. CANNOT catch: a bark
    between two 1 mm steps, a bark outside canon's table, a furrow, or what the 2-D model drops."""
    d = json.loads((RADIO / "stem_radio_shadow.json").read_text(encoding="utf-8"))
    ds, bs = d["dbh_sweep"], d["bark_sweep"]
    assert bs["polarization"] == "TM" and bs["bark_reading"] == "bark_phloem" and bs["step_mm"] <= 1.0
    stems = [float(k) for k in ds["bark_mm_by_dbh_cm"]]
    assert [float(k) for k in bs["bark_mm_by_dbh_cm"]] == stems
    named = sorted(float(k) for k in bs["thick_end_named_stems_mm"])
    assert named == [float(k) for k in ds["bark_named_stems_cm"]]
    for cm, (thin, thick) in bs["bark_mm_by_dbh_cm"].items():
        assert thin == pytest.approx(ds["bark_mm_by_dbh_cm"][cm], abs=1e-9), f"thin end at {cm} is not the DBH sweep's bark"
        assert thick > thin, cm
        if cm in bs["thick_end_named_stems_mm"]:
            assert thick == pytest.approx(bs["thick_end_named_stems_mm"][cm], abs=1e-9)
        else:
            lo = max(x for x in named if x < float(cm))
            hi = min(x for x in named if x > float(cm))
            t_lo, t_hi = bs["thick_end_named_stems_mm"][str(lo)], bs["thick_end_named_stems_mm"][str(hi)]
            assert thick == pytest.approx(t_lo + (t_hi - t_lo) * (float(cm) - lo) / (hi - lo), abs=6e-4), f"thick end at {cm} not linear"
    # the axis per stem: the thin end, every full step below the thick end, the thick end — recounted here from the ends
    def axis_len(thin, thick):
        inner = [thin + i * bs["step_mm"] for i in range(1, int((thick - thin) / bs["step_mm"] + 1e-9) + 1)]
        return 2 + sum(1 for x in inner if x < thick - 1e-6)
    n_bark = sum(axis_len(thin, thick) for thin, thick in bs["bark_mm_by_dbh_cm"].values())
    assert bs["n_bark_values"] == n_bark
    assert bs["n_rows"] == n_bark * len(ds["widths_cm"]) * len(ds["standoffs_mm"]), "a (stem, bark) × width × deck cell was skipped"
    c = bs["controls"]
    assert c["thin_end_rows_reproduce_the_dbh_sweep_max_abs_miss"] == 0.0
    assert c["thin_end_rows_revisited"] == ds["n_stems"] * len(ds["widths_cm"]) * len(ds["standoffs_mm"])
    env = bs["by_dbh"]
    assert [v[0] for v in env["within_3dB_of_front_to_deg"]] == stems
    r = bs["rule"]
    assert r["min_sector_deg"] == min(v[1] for v in env["within_3dB_of_front_to_deg"])
    assert r["min_crossing_deg"] == min(v[1] for v in env["crossing_3dB_deg"])
    assert r["holds_on_1deg_grid"] == (r["min_sector_deg"] >= r["sector_deg"])
    failing = [v[0] for v in env["within_3dB_of_front_to_deg"] if v[1] < r["sector_deg"]]
    assert r["first_stem_cm_failing_on_1deg_grid"] == (failing[0] if failing else None)
    fb = bs["floor_by_dbh"]
    assert fb["columns"] == ["dbh_cm", "bark_mm", "w_cm", "standoff_mm", "sector_deg", "crossing_deg"]
    assert [row[0] for row in fb["rows"]] == stems
    assert min(row[5] for row in fb["rows"]) == r["min_crossing_deg"]
    assert all(row[5] == next(v[1] for v in env["crossing_3dB_deg"] if v[0] == row[0]) for row in fb["rows"])
    for row in fb["rows"]:
        thin, thick = bs["bark_mm_by_dbh_cm"][str(row[0])]
        assert thin - 1e-9 <= row[1] <= thick + 1e-9
    assert {a["bark_mm"] for a in r["min_crossing_at"]} <= {row[1] for row in fb["rows"]}
    sp = bs["rule_floor_under_a36_readings"]
    singles = {k: v for k, v in sp["by_reading"].items() if k.startswith("single_reading_")}
    assert len(singles) == 4 and sp["span_over_single_readings"] == [min(singles.values()), max(singles.values())]
    for b, v in bs["thick_end_dry_wet"].items():
        assert b in ("bark_dry", "bark_wet") and v["n_rows"] == ds["n_stems"] * len(ds["widths_cm"]) * len(ds["standoffs_mm"])
        assert v["min_sector_deg"] == math.floor(v["min_crossing_deg"] + 1e-9) or v["min_sector_deg"] == math.floor(v["min_crossing_deg"])


def test_stem_radio_shadow_width_sweep():
    """107's sapwood-width sweep (00_07 HW.6; the adversarial review of 2026-10-22, F1): the width is a resonant input,
    so the sweep — not the three named widths — carries each consumer's extreme.

    CAN catch: an axis that no longer reaches the measured ends (Björklund 1999's 22 mm, the cache's own thin reading;
    past ≈ 13.4 cm, Bieker & Rust 2010 Fig. 2's widest radius); a step that is not much finer than half the sapwood's
    in-medium wavelength; a sweep that skipped a named width or a bark × stem × standoff × polarization cell; a
    recorded reproduction miss above zero; an extreme that is not the extreme of the per-width envelope it sits beside,
    or whose attaining rows do not carry it; a named reading's row outside the sweep's span at its own width. CANNOT
    catch: an extreme BETWEEN two grid widths (the step is its ground), a wrong input, or what the 2-D model drops.
    """
    d = json.loads((RADIO / "stem_radio_shadow.json").read_text(encoding="utf-8"))
    sw = d["width_sweep"]
    thin_cm = round(d["readings"]["permittivity"]["scots_sapwood_2cm_bark_dry"]["sapwood_width_m"] * 100, 2)
    assert sw["axis_cm"][0] <= thin_cm, "the axis starts above the thinnest measured stem"
    assert sw["axis_cm"][1] >= 13.4, "the axis stops short of Bieker & Rust's widest radius (Fig. 2, ≈ 13.4 cm)"
    assert sw["step_cm"] <= 0.2 and sw["step_cm"] <= sw["half_wavelength_cm"] / 10
    assert sw["controls"]["named_widths_reproduce_the_readings_max_abs_miss"] == 0.0
    named = {round(r["sapwood_width_m"] * 100, 2) for n, r in d["readings"]["permittivity"].items()
             if n.startswith("scots_sapwood_")}
    assert named <= set(sw["named_widths_cm"]), "a named width is not in the sweep"
    cells = len(d["readings"]["geometry"]["dbh_m"]["values"]) * len(d["readings"]["geometry"]["standoff_m"]["values"])
    assert sw["n_rows"] == sw["n_widths"] * 3 * 2 * cells, "the sweep skipped a bark, stem, standoff or polarization cell"
    for pol, by_key in sw["by_width"].items():
        for key, env in by_key.items():
            assert len(env) == sw["n_widths"]
            e = sw["extremes"][pol][key]
            assert e["min"] == min(v[1] for v in env) and e["max"] == max(v[2] for v in env), f"{pol} {key}"
            assert {a["w_cm"] for a in e["min_at"]} == {v[0] for v in env if v[1] == e["min"]}, f"{pol} {key} min_at"
            assert {a["w_cm"] for a in e["max_at"]} == {v[0] for v in env if v[2] == e["max"]}, f"{pol} {key} max_at"
            at = {v[0]: v for v in env}
            for r in d["cases"]:
                if r["polarization"] == pol and r["permittivity"].startswith("scots_sapwood_"):
                    w = round(d["readings"]["permittivity"][r["permittivity"]]["sapwood_width_m"] * 100, 2)
                    assert at[w][1] <= r[key] <= at[w][2], f"{r['permittivity']} {pol} {key} outside the sweep at {w}"


def test_winter_pv_autonomy_invariants():
    """Script 110: the necessary effective aperture of a PV cell on the dome (00_07 HW.54 Р3(б)(2)). Recomputes the
    corners' inputs from lib, and checks what the published sentences stand on: every threshold rounded DOWN from a
    closed bracket, the corners ordered favourable ≤ nominal ≤ adverse and the demands Standby ≤ C ≤ STOP2 on every
    field, the stand summaries being the minima of their rows, and the verdict quoting the numbers it summarises."""
    sys.path.insert(0, str(REPO / "tools/in_silico"))
    from lib.constants import (
        C_EDLC_EOL_DROP,
        C_EDLC_F,
        C_EDLC_TOLERANCE_HIGH,
        C_EDLC_TOLERANCE_LOW,
        E_CYCLE,
        E_CYCLE_HIGH,
        E_CYCLE_LOW,
        EDLC_WINDOW_VSTOR_J,
        ETA_BOOST_TABLE_UW,
        ETA_BQ,
        ETA_BQ_10UA_READING,
        ETA_BQ_PLATEAU_READING,
        ETA_TABLE_READ_ERROR,
        I_ETA_10UA,
        P_EDLC_LEAK_1UA_ILLUSTRATION,
        P_GEN_SUMMER_UW,
        P_SLEEP_VSTOR,
        P_SLEEP_VSTOR_STOP2,
        V_OP,
        V_OP_02_03_TABLE,
        VBAT_OK_OFF_V,
        VBAT_OK_OFF_WORST_CASE_V,
        VBAT_OV_RATIFIED_V,
        VBAT_OV_WORST_CASE_V,
    )

    d = json.loads((KINETICS / "winter_pv_autonomy.json").read_text(encoding="utf-8"))
    corners, demands = ("favourable", "nominal", "adverse"), ("standby_sleep", "cadence_c", "stop2_cadence_c")
    cap = {"favourable": C_EDLC_F * (1 + C_EDLC_TOLERANCE_HIGH), "nominal": C_EDLC_F,
           "adverse": C_EDLC_F * (1 - C_EDLC_TOLERANCE_LOW) * (1 - C_EDLC_EOL_DROP)}
    window = {"favourable": (VBAT_OV_WORST_CASE_V[1], VBAT_OK_OFF_WORST_CASE_V[0]),
              "nominal": (VBAT_OV_RATIFIED_V, VBAT_OK_OFF_V),
              "adverse": (VBAT_OV_WORST_CASE_V[0], VBAT_OK_OFF_WORST_CASE_V[1])}
    wake = {"favourable": E_CYCLE_LOW, "nominal": E_CYCLE, "adverse": E_CYCLE_HIGH}
    leak = {"favourable": 0.0, "nominal": 0.0, "adverse": P_EDLC_LEAK_1UA_ILLUSTRATION}
    h_c = E_CYCLE / (ETA_BQ * P_GEN_SUMMER_UW * 1e-6 - P_SLEEP_VSTOR)
    sleep = {"standby_sleep": P_SLEEP_VSTOR, "cadence_c": P_SLEEP_VSTOR, "stop2_cadence_c": P_SLEEP_VSTOR_STOP2}

    def demand(dk, c):
        return (0.0 if dk == "standby_sleep" else wake[c] / h_c) + sleep[dk]

    assert d["inputs"]["cadence_c_interval_s"] == pytest.approx(h_c, rel=1e-12)     # cached unrounded: 114 computes from it
    for c in corners:
        k = d["inputs"]["corners"][c]
        top, floor = window[c]
        assert k["capacitance_f"] == round(cap[c], 4) and k["window_v"] == [top, floor]
        assert k["e_max_j"] == round(0.5 * cap[c] * (top**2 - floor**2), 4)
        assert k["leak_uw"] == round(leak[c] * 1e6, 3) and k["wake_energy_mj"] == round(wake[c] * 1e3, 3)
        for dk in demands:
            assert d["inputs"]["demand_uw"][dk][c] == round(demand(dk, c) * 1e6, 3)
            days = 0.5 * cap[c] * (top**2 - floor**2) / (demand(dk, c) + leak[c]) / 86400.0
            assert d["autonomy_days_without_sun"][dk][c] == math.floor(days * 100) / 100   # one-sided: rounded down

    for dk in demands:
        days = EDLC_WINDOW_VSTOR_J / (demand(dk, "nominal") + P_EDLC_LEAK_1UA_ILLUSTRATION) / 86400.0
        assert d["autonomy_days_without_sun"][dk]["canon_window_8_nominal_with_1uA_leak"] == math.floor(days * 100) / 100

    rows = {(r["field"], r["demand"], r["corner"]): r for r in d["thresholds"]}
    assert all(r["a_eff_lo_cm2"] is not None for r in rows.values()), "a lane with no aperture: the verdict needs a sentence"
    fields = sorted({r["field"] for r in d["thresholds"]})
    assert len(rows) == len(fields) * len(demands) * len(corners)
    for r in rows.values():
        assert 0.0 < r["a_eff_lo_cm2"] < r["a_eff_hi_cm2"]
        assert (r["a_eff_hi_cm2"] - r["a_eff_lo_cm2"]) / r["a_eff_hi_cm2"] < 2e-4
        assert 0.0 < r["below_this_it_cannot_cm2"] <= r["a_eff_lo_cm2"], "a one-sided number rounded the wrong way"
        assert d["necessary_a_eff_cm2"][r["demand"]][r["corner"]][r["field"]] == r["below_this_it_cannot_cm2"]
    for f in fields:
        for dk in demands:
            v = [rows[(f, dk, c)]["a_eff_lo_cm2"] for c in corners]
            assert v[0] <= v[1] <= v[2], f"{f}/{dk}: corners out of order {v}"
        for c in corners:
            v = [rows[(f, dk, c)]["a_eff_lo_cm2"] for dk in demands]
            assert v[0] <= v[1] <= v[2], f"{f}/{c}: demands out of order {v}"

    for dk, by in d["stands"].items():
        for key, s in by.items():
            c, end = key.split(".")
            faces = {az: rows[(f"open_face_{az}.{end}", dk, c)]["below_this_it_cannot_cm2"] for az in s["open_field_by_face"]}
            assert s["open_field_by_face"] == faces and s["open_field_lower"] == min(faces.values())
            assert s["closed_stand_isotropic"] == rows[(f"closed_stand.{end}", dk, c)]["below_this_it_cannot_cm2"]
            assert s["closed_stand_lower"] == min(s["closed_stand_isotropic"], s["open_field_lower"])

    # the boost: the EBFC anchors the nominal and adverse corners read, rebuilt from lib; the favourable corner reads
    # none — it sits at the plateau's top at any input (a PV cell's input voltage is not the EBFC's)
    anchors_ua = [(I_ETA_10UA, *ETA_BQ_10UA_READING)] + [
        (p / V_OP_02_03_TABLE, max(0.0, e - ETA_TABLE_READ_ERROR), min(1.0, e + ETA_TABLE_READ_ERROR))
        for p, e in ETA_BOOST_TABLE_UW]
    for c, v in (("nominal", V_OP_02_03_TABLE), ("adverse", V_OP)):
        k = d["inputs"]["corners"][c]
        assert k["boost_eta_v_op_v"] == v
        assert np.allclose(k["boost_eta_anchors_uw"], [(i * v, lo, hi) for i, lo, hi in anchors_ua], rtol=0, atol=1e-12)
    assert d["inputs"]["corners"]["favourable"]["boost_eta_anchors_uw"] is None
    assert d["inputs"]["boost_eta_ceiling"] == ETA_BQ_PLATEAU_READING[1]

    # the desk's bracket recomputed from its inputs: η_pv · T · the dome face
    k = d["inputs"]
    face = k["dome_face_cm2"]
    (e0, e1), (t0, t1) = k["desk_eta_pv_assumed"], k["desk_canopy_t"]
    # the cache prints the face rounded to 3 decimals (in-silico §When Modifying #6 — a display number is not an input),
    # which moves the recomputed bracket by < 1e-4: compare within that, never to equality
    assert np.allclose(d["desk_bracket_a_eff_cm2"]["closed_stand"], [e0 * t0 * face, e1 * t1 * face], rtol=0, atol=1e-4)
    assert np.allclose(d["desk_bracket_a_eff_cm2"]["open_field"], [e0 * face, e1 * face], rtol=0, atol=1e-4)

    # the verdict: each number in its own sentence, each placement recomputed (not «the number appears somewhere»)
    def place(x, kind):
        lo_b, hi_b = d["desk_bracket_a_eff_cm2"][kind]
        return "below the whole" if x < lo_b else ("inside the" if x <= hi_b else "above the whole")

    fav = d["stands"]["cadence_c"]["favourable.high"]
    adv = d["stands"]["cadence_c"]["adverse.low"]
    sleep = d["stands"]["standby_sleep"]["favourable.high"]
    v = d["verdict"]
    for frag in (f"below {fav['closed_stand_lower']:g} cm² under the closed stand ({fav['closed_stand_lower_form']}) — "
                 f"{place(fav['closed_stand_lower'], 'closed_stand')} desk bracket",
                 f"below {fav['open_field_lower']:g} cm² in the open (",
                 f"— {place(fav['open_field_lower'], 'open_field')} desk bracket",
                 f"below {adv['closed_stand_lower']:g} cm² closed ({adv['closed_stand_lower_form']}) — "
                 f"{place(adv['closed_stand_lower'], 'closed_stand')} bracket",
                 f"and {adv['open_field_lower']:g} cm² open — {place(adv['open_field_lower'], 'open_field')} bracket",
                 f"favourable end: below {sleep['closed_stand_lower']:g} cm² closed"):
        assert frag in v, f"the verdict lost or misplaced: {frag!r}"

    # ── the measured form (00_07 HW.54 Р3(б)(4), before the data): R* = A_eff*(GHI) / (η·A) from its own bracket, rounded
    #    DOWN (a «below it cannot» sentence), ordered like the A_eff rows, the two η scaling it exactly; the sentence
    #    composed from the cells ──
    mf = d["measured_form_r"]
    a_x = mf["dome_face_cm2_exact"]
    assert round(a_x, 3) == face and mf["eta_pv_readings"] == [0.03, 0.08]

    def floor3(x):
        k = 2 - math.floor(math.log10(x))
        return math.floor(x * 10**k) / 10**k

    rs = {}
    for dk in demands:
        for c in corners:
            r = mf["by_demand"][dk][c]
            assert 0.0 < r["a_eff_lo_cm2"] < r["a_eff_hi_cm2"]
            assert (r["a_eff_hi_cm2"] - r["a_eff_lo_cm2"]) / r["a_eff_hi_cm2"] < 2e-4
            for e in mf["eta_pv_readings"]:
                x = r["below_this_r_it_cannot"][f"{e:g}"]
                assert x * e * a_x <= r["a_eff_lo_cm2"] * (1 + 1e-5), "R* rounded the wrong way"   # 6-figure lo
                assert x == floor3(r["a_eff_lo_cm2"] / (e * a_x)), (dk, c, e)
                rs[(dk, c, e)] = x
    for e in mf["eta_pv_readings"]:
        for dk in demands:
            v = [rs[(dk, c, e)] for c in corners]
            assert v[0] <= v[1] <= v[2], f"R*: corners out of order {dk} {v}"
        for c in corners:
            v = [rs[(dk, c, e)] for dk in demands]
            assert v[0] <= v[1] <= v[2], f"R*: demands out of order {c} {v}"
    vr = d["verdict_measured_form"]
    for c, lead in (("favourable", "below R "), ("nominal", "the nominal one needs "), ("adverse", "the adverse ")):
        frag = lead + " ⊥ ".join(f"{rs[('cadence_c', c, e)]:#.3g} at η {e * 100:g} %" for e in mf["eta_pv_readings"])
        assert frag in vr, f"the measured-form verdict lost {frag!r}"
    assert mf["flat_crown_diameter_mm"] < 2 * math.sqrt(a_x * 100 / math.pi), "the crown is not inside the dome face"
    assert mf["flat_crown_cm2"] == pytest.approx(math.pi * (mf["flat_crown_diameter_mm"] / 2) ** 2 / 100, rel=1e-12)
    assert (f"({face:.3f} cm² — an upper bound: a cell sits inside behind a window, and the flat crown is "
            f"Ø{mf['flat_crown_diameter_mm']:g} mm, {mf['flat_crown_cm2']:.2f} cm², before any glue land;") in vr
    # the per-area thresholds (01_03 §4 ⊕ «короткий список»): each from its lane's bracket and its area; the crown and the
    # bore from their diameters; the open-vertical bound under the diffuse-only adverse stretch is ½(1 + ρ) ∈ (½, 1)
    pa = mf["r_below_which_it_cannot_by_cell_area"]
    assert pa["flat_crown_circle"]["area_cm2"] == pytest.approx(mf["flat_crown_cm2"], rel=1e-12)
    assert pa["bore_circle"]["area_cm2"] == pytest.approx(math.pi * (mf["bore_diameter_mm"] / 2) ** 2 / 100, rel=1e-12)
    assert mf["flat_crown_diameter_mm"] < mf["bore_diameter_mm"] < 2 * math.sqrt(a_x * 100 / math.pi)
    for k, v in pa.items():
        for e, by in v["cadence_c"].items():
            for c, x in by.items():
                assert x == floor3(mf["by_demand"]["cadence_c"][c]["a_eff_lo_cm2"] / (float(e) * v["area_cm2"])), (k, e, c)
    assert mf["binding_stretches"]["cadence_c"]["adverse"]["dni_after_last_full_Wh_m2"] == 0.0
    assert all(0.5 < b < 1.0 for b in mf["r_bound_open_vertical_diffuse_only"].values())
    # the lanes named as binding from November are exactly those whose last full hour falls in November
    nov = sorted(f"{dk}/{c}" for dk, by in mf["binding_stretches"].items() for c, v in by.items() if v["last_full"][5:7] == "11")
    assert mf["binding_stretch_last_full_in_november"] == nov
    assert {(dk, c) for dk, by in mf["binding_stretches"].items() for c in by} == {(dk, c) for dk in demands for c in corners}

    ctl = d["controls"]
    assert abs(ctl["december_ghi_Wh_m2_day"] / np.mean(list(ctl["december_ghi_sources"].values())) - 1) <= 0.10
    here = ctl["desk_worst_7d_dec_jan"]["here"]
    for k, v in ctl["desk_worst_7d_dec_jan"]["desk"].items():
        assert abs(here[k] - v) <= (0 if k == "seasons" else 1.0), f"the desk number {k} is not reproduced"


def _den_base(d):
    """114's base row of its sensor table, as the base tables (2) · (2b) and the (2c) block read it: ONE offset-drift row
    (typ ⊥ max) for every axis and both branches — asserted, since those blocks price one δB — the mismatch totals and
    the angle errors per pair."""
    r = d["inputs"]["sensors"][d["inputs"]["base_sensor"]]
    typ, mx = r["offset_T_per_K"]["x"]["hot"]
    assert all(r["offset_T_per_K"][ax][br] == [typ, mx] for ax in ("x", "z") for br in ("cold", "hot"))
    return {"offset_drift_T_per_K": {"typ": typ, "max": mx}, "angle_error_deg": r["angle_error_deg"],
            "sens_mismatch_drift": {p: r["mismatch"][p]["hot"][0] for p in ("x_y", "x_z")}}


def _den_factors(d, fam, corner):
    """The weakest unit's B_r where each branch binds, over B_r at its reference: the hot branch at the hottest hour, the
    cold one at 25 °C, where its band's field is weakest."""
    mt = d["scale_magnet_temperature"]
    c, inp = mt["corners"][corner], mt["inputs"]
    if c is None:
        return {"hot": 1.0, "cold": 1.0}
    a = inp["coefficients_per_K_kind_adverse"][fam][c["coefficient_end"]]
    return {"hot": 1 + a * (inp["t_hot_C"][c["hot"]] - c["t_ref_need_C"]),
            "cold": 1 + a * (d["sensor_table"]["branch_binds_at_C"]["cold"] - c["t_ref_need_C"])}


def _den_read_j(inp, i_a, t_s):
    """What a read costs VSTOR: the part's current beside the core's, for the read's time, through the buck — off the cache's inputs."""
    return (i_a + inp["core_run_A"]) * inp["v_out"] * t_s / inp["eta_buck_active"]


def _den_hall_j(inp, row, n):
    return _den_read_j(inp, row["i_active_A"], n * (row["t_conv_one_ch_s"] + row["t_add_ch_s"]) + sum(row["t_wake_s"]))


def _den_lane(d, row, pair, with_mismatch=True):
    """The pair's guaranteed offset and mismatch drift per kelvin, per branch, off the row's raw datasheet fields."""
    b = "x" if pair == "x_y" else "z"
    sp = row.get("branch_span_K", d["inputs"]["branch_span_K"])   # a band that ends short of +125 °C spreads over its own span
    dbp, eps = {}, {}
    for br in ("cold", "hot"):
        if row["offset_basis"] == "per_K":
            oa, ob = row["offset_T_per_K"]["x"][br][1], row["offset_T_per_K"][b][br][1]
        else:
            oa, ob = row["offset_T_total"]["x"][br][1] / sp[br], row["offset_T_total"][b][br][1] / sp[br]
        dbp[br] = math.hypot(oa, ob)
        m = row["mismatch"][pair][br][1] if row["mismatch"][pair][br][1] is not None else row["mismatch"][pair][br][0]
        eps[br] = (m if row["mismatch_basis"] == "per_K" else m / sp[br]) if with_mismatch else 0.0
    return dbp, eps


def test_dendrometer_budget_is_self_consistent():
    """114 (HW.54 Р3(в)) — the cache's derived fields against the fields they derive from, so a hand edit or a partial
    re-run cannot leave a doc pin agreeing with one half of the record.

    CAN catch: a period requirement that is not twice its basis's worst change · an unwrap margin that is not P* over the
    requirement · a worst |A| that is not the maximum over the named points of its shank reading · a «× frames» that is not
    |A| / 0.3 · a read share that is not the read's energy over E_CYCLE · a bearing band that is not the min/max of its rows ·
    the shallowest tie or the frames' crossing out of the depth order the text states.
    CANNOT catch: a wrong input (`103`'s sections, the datasheet rows, ERA5) — the script's own controls carry those.
    """
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    un = d["unwrap"]
    for b, ch in un["worst_change_mm_by_basis"].items():
        assert un["period_required_mm_by_basis"][b] == pytest.approx(2 * ch, abs=1e-9), b
        for k, v in d["scale"].items():
            assert un["margin_by_geometry"][k][b] == pytest.approx(v["best_period_mm"] / (2 * ch), abs=0.002), (k, b)
    frames = d["inputs"]["frame_sensitivity_um_per_K"]
    for shank in ("bonded", "shoulder"):
        worst = max(abs(pt["anchor_term_um_per_K"]) for k, r in d["support"].items() if k.endswith(shank)
                    for pt in r["points"].values())
        assert d["support_worst_abs_um_per_K"][shank] == pytest.approx(worst, abs=1e-9), shank
    for r in d["support"].values():
        for name, pt in r["points"].items():
            assert pt["x_frames"] == pytest.approx(abs(pt["anchor_term_um_per_K"]) / frames, abs=0.051), name
            if abs(pt["anchor_term_um_per_K"]) < frames:
                assert pt["z_f_mm"] < r["frames_crossing_depth_mm"] + 1e-9, name
    e = d["energy"]
    for blk in (e, e["convention_to_2026_11_15"]):
        assert blk["hall_read_share_of_E_cycle_pct"] == pytest.approx(
            100 * blk["hall_read_vstor_uJ"] * 1e-6 / d["inputs"]["e_cycle_J"], abs=0.006)
    # N from the verdict lane (the guaranteed drift); the old convention took the maximum over both lanes
    assert e["samples_verdict_lane"] == max(v["two_channel_samples_for_1um_at_needed_b_r"]["max"] for v in d["scale"].values())
    assert e["convention_to_2026_11_15"]["samples_worst_lane"] == max(
        n for v in d["scale"].values() for n in v["two_channel_samples_for_1um_at_needed_b_r"].values())
    U = list(d["bark_bearing"]["U_rows_premise_b"].values())
    assert d["bark_bearing"]["fraction_lost_U_at_air_dry_bark_readings"] == [min(U), max(U)]
    assert d["bark_bearing"]["growth_under_reported_um_per_yr_at_795"] == pytest.approx(
        [d["inputs"]["growth"]["yr_um"] * u for u in (min(U), max(U))], abs=0.06)


def test_dendrometer_thickness_knob_and_linear_range_cap_are_recomputed():
    """114 (HW.54 Р3(в)) — the thickness knob and the sensor's linear-range cap against the fields they derive from.

    CAN catch: a knob ratio that is not the row's B_r (or P*) over the t 2 mm row's at the same gap · an unwrap margin
    that is not P*/2 over its basis · a period cap that is not 2π·target·B_lin/(√2·δB) · a «best period within the cap»
    above the cap, or a `capped` flag that disagrees with it · a magnet-family list that disagrees with the cached family
    table at the cached need (judged outside a ±0.001 T band, since the need is cached rounded) · a thicker scale that
    does not need strictly less B_r at its own P* · angle or mismatch errors that are not proportional to the period used.
    CANNOT catch: a wrong input (the datasheet rows, the families' transcription in the canon) or the idealised field form —
    the script's controls 4 and 8 carry the form.
    """
    import itertools
    import math
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    inp, hall = d["inputs"], _den_base(d)
    target, fam = inp["frame_sensitivity_um_per_K"], inp["magnet_families_br_T"]
    knob = d["scale_thickness_knob"]["rows"]
    bases = d["unwrap"]["worst_change_mm_by_basis"]

    def families_agree(listed, need):
        for name, (_lo, hi) in fam.items():
            if hi >= need + 0.001:
                assert name in listed, (name, need, listed)
            elif hi < need - 0.001:
                assert name not in listed, (name, need, listed)

    for key, row in knob.items():
        ref = d["scale"][f"t2:g{row['g_mm']:g}"]
        for drift in ("typ", "max"):
            assert row["b_r_needed_over_t2_same_gap"][drift] == pytest.approx(
                row["b_r_needed_T_offset_term_only"][drift] / ref["b_r_needed_T_offset_term_only"][drift], abs=0.008), key
            # the script divides the UNROUNDED needs; the cache holds them rounded to 0.001 T, so this ratio of rounded
            # needs differs from the cached one by up to ≈ 0.5e-3/b + 0.5e-3·a/b² + 0.5e-3 — ≈ 0.007 at the smallest needs
        assert row["best_period_over_t2_same_gap"] == pytest.approx(row["best_period_mm"] / ref["best_period_mm"], abs=0.002)
        for b, ch in bases.items():
            assert row["unwrap_margin_by_basis"][b] == pytest.approx(row["half_period_mm"] / ch, abs=0.002), (key, b)
    for key, row in [*d["scale"].items(), *knob.items()]:
        for drift, need in row["b_r_needed_T_offset_term_only"].items():
            families_agree(row["magnet_families_meeting_at_p_star"][drift], need)
        for lane, w in row["within_sensor_linear_range"].items():
            lin_mt, drift = lane.split("mT:")
            cap = 2 * math.pi * target * 1e-3 * float(lin_mt) * 1e-3 / (math.sqrt(2) * hall["offset_drift_T_per_K"][drift])
            assert w["period_cap_mm"] == pytest.approx(cap, abs=0.006), (key, lane)
            assert w["best_period_within_cap_mm"] <= cap + 1e-9, (key, lane)
            assert w["capped"] == (w["best_period_within_cap_mm"] < row["best_period_mm"]), (key, lane)
            if not w["capped"]:
                assert w["b_r_needed_T"] == pytest.approx(row["b_r_needed_T_offset_term_only"][drift], abs=0.0011), (key, lane)
            families_agree(w["magnet_families_meeting"], w["b_r_needed_T"])
            for pair in ("x_y", "x_z"):
                p = w["best_period_within_cap_mm"]
                assert w["angle_error_static_cyclic_um"][pair] == pytest.approx(
                    p * hall["angle_error_deg"][pair] / 360 * 1e3, abs=0.051), (key, lane, pair)
                assert w["mismatch_drift_cyclic_peak_um"][pair] == pytest.approx(
                    p / (2 * math.pi) * hall["sens_mismatch_drift"][pair] / 2 * 1e3, abs=0.051), (key, lane, pair)
    rows = {**d["scale"], **knob}
    for g in inp["gaps_mm"]:
        ts = sorted({r["t_mm"] for r in rows.values()})
        for drift in ("typ", "max"):
            needs = [rows[f"t{t:g}:g{g:g}"]["b_r_needed_T_offset_term_only"][drift] for t in ts]
            assert all(a > b for a, b in itertools.pairwise(needs)), (g, drift, needs)


def test_dendrometer_magnet_temperature_is_recomputed():
    """114 (HW.54 Р3(в), (2c)) — the magnet's temperature block against the fields it derives from, and against the caches
    it copies.

    CAN catch: a copied hot hour or cold edge that is not `78`'s or `81`'s · a thermal cap that is not the isothermal cap
    × f(T_hot)/f(T_cold) at the corner's own T_ref, coefficient and temperatures · a «holds» list that disagrees with the
    cached need against the cached family maximum · «holds with the unwrap floor» admitting a cell «holds» refuses · a
    corner out of order (isothermal ≤ kind ≤ adverse need; the reverse for the gap limit; the same for the thickness
    limit) · a grid cell's «holds» that disagrees with its row's solved gap limit · a solved root (gap or thickness) whose
    need, recomputed here from the closed form with P* on a fine grid, is not its family's maximum · the isothermal need
    off the base table's grid need by more than the grid step's worth (the table caches its need rounded to 0.001 T).
    CANNOT catch: a wrong coefficient or temperature input, the field form or the size validity — the script's control 9
    and its WHAT IT CANNOT SEE carry those.
    """
    import math

    import numpy as np
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    mt, hall, target = d["scale_magnet_temperature"], _den_base(d), d["inputs"]["frame_sensitivity_um_per_K"]
    inp, lane = mt["inputs"], mt["lane"]
    z78 = json.loads((CACHE / "thermal/flange_cambium_heat.json").read_text())["verdict"]["worst_cell"]
    z81 = json.loads((CACHE / "thermal/capsule_cold_edge_sky.json").read_text())
    for k, v in inp["t_hot_C"].items():
        assert v == z78[k]["flange_max_C"], k
    assert inp["t_hot_shaded_alpha_0_5_C_78"] == z78["shaded_0.50"]["flange_max_C"]
    assert inp["t_cold_C"]["capsule_sky_edge_81"] == z81["edges"]["deep"]["coldest_c"]
    assert inp["t_cold_C"]["air_era5_min"] == pytest.approx(z81["air"]["coldest_c"], abs=0.05)
    assert inp["t_cold_at"] == z81["air"]["at"] == z81["edges"]["deep"]["at"]
    lin_mt, drift = lane.split("mT:")
    lin, db = float(lin_mt) * 1e-3, hall["offset_drift_T_per_K"][drift]
    cap_iso = 2 * math.pi * target * 1e-3 * lin / (math.sqrt(2) * db)

    def args(fam, corner):
        c = mt["corners"][corner]
        if c is None:
            return 0.0, 20.0, 20.0, 20.0, 20.0
        return (inp["coefficients_per_K_kind_adverse"][fam][c["coefficient_end"]], c["t_ref_need_C"], c["t_ref_cap_C"],
                inp["t_hot_C"][c["hot"]], inp["t_cold_C"][c["cold"]])

    f = lambda a, t, t_ref: 1 + a * (t - t_ref)  # noqa: E731

    def cap_of(fam, corner, spread=0.0, lane_cap=None):
        a, tn, tcap, th, tc = args(fam, corner)
        return (lane_cap or cap_iso) * f(a, th, tn) / f(a, tc, tcap) / (1 + spread)

    def need(t, g, fam, corner, spread=0.0, drift_db=None, lane_cap=None):   # closed form, P* on a fine grid — independent
        a, tn, _tcap, th, _tc = args(fam, corner)                          # of the script's minimiser
        dbb = drift_db or db
        p = np.arange(0.5, 60.0, 0.0005)
        k = 2 * np.pi / p
        cost = 2 * p / (2 * np.pi) * math.sqrt(2) * dbb / (target * 1e-3 * (1 - np.exp(-k * t)) * np.exp(-k * g))
        p_use = min(float(p[int(np.argmin(cost))]), cap_of(fam, corner, spread, lane_cap))
        k1 = 2 * math.pi / p_use
        return (2 * p_use / (2 * math.pi) * math.sqrt(2) * dbb / (target * 1e-3 * (1 - math.exp(-k1 * t)) * math.exp(-k1 * g))
                / f(a, th, tn))

    for fam, caps in mt["period_cap_mm"].items():
        assert caps["isothermal"] == pytest.approx(cap_iso, rel=1e-12), fam
        for c in ("kind", "adverse"):
            assert caps[c] == pytest.approx(cap_of(fam, c), rel=1e-12), (fam, c)
    maxima = inp["family_maxima_T"]
    for key, cell in mt["cells"].items():
        for c, listed in cell["holds"].items():
            assert listed == [fam for fam, b_max in maxima.items() if b_max >= cell["need_T"][f"{fam}:{c}"]], (key, c)
            assert set(cell["holds_with_unwrap_floor"][c]) <= set(listed), (key, c)
        for fam in maxima:
            n = [cell["need_T"][f"{fam}:{c}"] for c in ("isothermal", "kind", "adverse")]
            assert n[0] <= n[1] <= n[2], (key, fam, n)
        base = {**d["scale"], **d["scale_thickness_knob"]["rows"]}[key]["within_sensor_linear_range"][lane]["b_r_needed_T"]
        assert base * (1 - 2e-3) - 0.0005 <= cell["need_T"]["REFeB_sintered:isothermal"] <= base + 0.0005 + 1e-12, key
    for fam, by_t in mt["gap_limit_mm"].items():
        for tk, lim in by_t.items():
            vals = [lim[c] for c in ("isothermal", "kind", "adverse")]
            assert all(v is not None for v in vals) and vals[0] >= vals[1] >= vals[2], (fam, tk, vals)
            for c, glim in lim.items():
                assert need(float(tk[1:]), glim, fam, c) == pytest.approx(maxima[fam], rel=2e-5), (fam, tk, c)
                for g in d["inputs"]["gaps_mm"]:
                    assert (fam in mt["cells"][f"{tk}:g{g:g}"]["holds"][c]) == (g <= glim), (fam, tk, g, c)
        th = mt["thickness_limit_mm_at_realistic_gap"][fam]
        for c, tlim in th.items():
            if tlim is not None:
                assert need(tlim, inp["realistic_gap_mm"], fam, c) == pytest.approx(maxima[fam], rel=2e-5), (fam, c)
        if th["isothermal"] is not None:
            assert th["isothermal"] <= th["kind"] <= th["adverse"], (fam, th)
        for s_key, by_f in mt["thickness_limit_mm_at_realistic_gap_adverse_by_class_spread"].items():
            if by_f[fam] is not None:   # the spread roots return the family's maximum too
                assert need(by_f[fam], inp["realistic_gap_mm"], fam, "adverse", float(s_key)) == pytest.approx(maxima[fam], rel=2e-5)
    fe = mt["ferrite_isothermal"]
    for fl, v in fe["by_lane"].items():   # the ferrite roots, isothermal, on their own lane's drift and cap
        dl = hall["offset_drift_T_per_K"][fl.split("mT:")[1]]
        cap_l = 2 * math.pi * target * 1e-3 * float(fl.split("mT:")[0]) * 1e-3 / (math.sqrt(2) * dl)
        for tk, glim in v["gap_limit_mm"].items():
            assert need(float(tk[1:]), glim, "RECo5", "isothermal", 0.0, dl, cap_l) == pytest.approx(fe["family_max_T_typical"], rel=2e-5)
        for gk, tlim in v["thickness_limit_mm"].items():
            if tlim is not None:
                assert need(tlim, float(gk[1:]), "RECo5", "isothermal", 0.0, dl, cap_l) == pytest.approx(fe["family_max_T_typical"], rel=2e-5)


def test_dendrometer_sensor_table_holds_the_sum_rule():
    """114 (HW.54 Р3(в), (2d)) — the sensor table's verdict against the SUM rule written out here from the cache's raw
    rows: at each temperature edge P·δB_pair/(2π·(0.3 µm/K − P·ε/4π)) over f(edge) must put the family's strongest class
    on the sensor, δB_pair = √(δa² + δb²), ε per kelvin by the row's declared basis.

    The cold branch is judged at 25 °C (the warm end of its band, where the field within it is weakest), asserted here.
    CAN catch: a verdict that DROPS the mismatch term (a lever's gap limit would then sit where the offset term alone
    reaches the family's maximum, and the sum rule written here would miss it; a «no thickness» cell would carry the
    offset-only need) · a per-kelvin drift that is not the row's datasheet value over its declared span · a branch
    judged at the wrong edge · an infinite-thickness need that is not the sum rule at its recorded period · a «no
    thickness» that disagrees with that need · the base row's offset-only limits drifting from (2c)'s (the old verdict,
    reproduced) · a limit with the mismatch or the floor below the offset-only one.
    CANNOT catch: a datasheet value transcribed wrong (the row's comment cites its section; the read is the control),
    whether a minimum over the period was missed (the script's control 10 holds it against a brute force), or the
    idealised field form.
    """
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    mt, st, sensors = d["scale_magnet_temperature"], d["sensor_table"], d["inputs"]["sensors"]
    target = d["inputs"]["frame_sensitivity_um_per_K"] * 1e-3
    maxima = mt["inputs"]["family_maxima_T"]
    assert st["branch_binds_at_C"]["cold"] == 25.0
    factors, lane = functools.partial(_den_factors, d), functools.partial(_den_lane, d)

    def need(p, t, g, ln, f):
        dbp, eps = ln
        k = 2 * math.pi / p
        geom = (1 - math.exp(-k * t)) * math.exp(-k * g)
        return max(2 * p * dbp[e] / (2 * math.pi * (target - p * eps[e] / (4 * math.pi)) * geom * f[e]) for e in ("cold", "hot"))

    base = st["rows"][d["inputs"]["base_sensor"]]["pairs"]["x_y"]["cells"]
    for fam, by_c in mt["thickness_limit_mm_at_realistic_gap"].items():
        for c, t_old in by_c.items():
            t_new = base[f"{fam}:{c}:g3"]["offset_only"]["t_min_mm"]
            assert (t_old is None and t_new is None) or t_new == pytest.approx(t_old, abs=1e-9), (fam, c)
    for name, s in st["rows"].items():
        row = sensors[name]
        for pair, pr in s["pairs"].items():
            ln, ln0 = lane(row, pair), lane(row, pair, False)
            g_pk = pr["per_K"]["guaranteed"]
            for br in ("cold", "hot"):
                assert g_pk["dbp_T_per_K"][br] == pytest.approx(ln[0][br], rel=1e-12) and g_pk["eps_per_K"][br] == pytest.approx(ln[1][br], rel=1e-12)
            for key, cell in pr["cells"].items():
                fam, c, gk = key.split(":")
                g, f, b_max = float(gk[1:]), factors(fam, c), maxima[fam]
                ts = [cell[v]["t_min_mm"] for v in ("offset_only", "with_mismatch", "with_mismatch_and_unwrap_floor")]
                inf = [math.inf if t is None else t for t in ts]
                # within the roots' precision: where the floor does not bind the two limits coincide
                assert inf[0] <= inf[1] + 1e-9 and inf[1] <= inf[2] + 1e-9, (name, pair, key)
                for v in ("with_mismatch", "with_mismatch_and_unwrap_floor"):
                    blk = cell[v]
                    if blk["need_T_at_infinite_thickness"] is not None:
                        n = need(blk["p_mm_at_infinite_thickness"], 1e4, g, ln, f)
                        assert n == pytest.approx(blk["need_T_at_infinite_thickness"], rel=1e-9), (name, pair, key, v)
                        assert (blk["t_min_mm"] is None) == (n >= b_max), (name, pair, key, v)
                    else:
                        assert blk["t_min_mm"] is None, (name, pair, key, v)
                    if blk["t_min_mm"] is not None:
                        assert need(blk["p_mm"], blk["t_min_mm"], g, ln, f) == pytest.approx(b_max, rel=1e-9), (name, pair, key, v)
            for key, lv in pr["levers"].items():
                fam, c = key.split(":")
                g_m, f = lv["gap_limit_mm_at_t10"]["with_mismatch"], factors(fam, c)
                if g_m is None:
                    continue
                p = lv["p_mm_at_the_gap_limit_with_mismatch"]
                assert need(p, 10.0, g_m, ln, f) == pytest.approx(maxima[fam], rel=1e-9), (name, pair, key)
                assert need(p, 10.0, g_m, ln0, f) < maxima[fam] * (1 - 1e-6), (name, pair, key, "the mismatch term carries nothing")
                assert g_m <= lv["gap_limit_mm_at_t10"]["offset_only"], (name, pair, key)
    # the screen rows (2f): the same sum rule on their two drift bounds, held to their recorded cells
    for name, s in d["sensor_screen"]["rows"].items():
        row = d["inputs"]["screen_rows"][name]
        for pair, pr in s["pairs"].items():
            ln = lane(row, pair)
            for br in ("cold", "hot"):
                assert pr["per_K_guaranteed"]["dbp_T_per_K"][br] == pytest.approx(ln[0][br], rel=1e-12), (name, pair)
                assert pr["per_K_guaranteed"]["eps_per_K"][br] == pytest.approx(ln[1][br], rel=1e-12), (name, pair)
            for key, cell in pr["cells"].items():
                fam, c, gk = key.split(":")
                if cell["need_T_at_infinite_thickness"] is None:
                    assert cell["t_min_mm"] is None, (name, pair, key)
                    continue
                n = need(cell["p_mm_at_infinite_thickness"], 1e4, float(gk[1:]), ln, factors(fam, c))
                assert n == pytest.approx(cell["need_T_at_infinite_thickness"], rel=1e-9), (name, pair, key)
                assert (cell["t_min_mm"] is None) == (n >= maxima[fam]), (name, pair, key)
            assert pr["holds_any_cell"] == any(v["t_min_mm"] is not None for v in pr["cells"].values()), (name, pair)


def test_dendrometer_drift_linearity_reading_is_recomputed():
    """114 (HW.54 Р3(в), (2e)) — the drift-linearity readings (TI case CS3699089) against the row's raw fields.

    CAN catch: a reading whose per-kelvin mismatch drift is not k·LIN over the window edge's distance from 25 °C · an
    offset that is not compensated as k·L_off/ΔT where the reading says so — L_off our full-scale reading, or, for TI's
    reading of 2026-11-18, LIN's share of the total offset drift over the full operating range, both rebuilt here from the
    row's raw fields — or not the raw guaranteed row where it does not · a «holds» list or a count that disagrees with the
    cells, TI's reading counted among ours or ours among TI's · a verdict that calls the compensation a guarantee. CANNOT catch: TI's definition read wrong (the script's `DRIFT_LIN_DEFINITION`
    cites the case), a value transcribed wrong, or a cell off its sum rule (the script's control 12 holds it).
    """
    import math
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    lin, sensors, st = d["sensor_drift_linearity"], d["inputs"]["sensors"], d["sensor_table"]["rows"]
    assert lin["definition"]["per_kelvin"] is False and lin["rows"], "no row read"
    holds, total, ti_holds, ti_total, floor_holds = [], 0, [], 0, []
    assert set(lin["offset_readings"]) == {"raw", "from_25C", "best_fit", "ti_total_drift"}
    assert lin["offset_readings"]["ti_total_drift"] == [2.0, "total_drift"]   # TI: the line is not held to 25 °C
    for name, r in lin["rows"].items():
        row = sensors[name]
        pct = dict(row["drift_linearity"]["offset_pct_of_range_by_range_T"])[row["verdict_range_T"]]
        l_by = {"range": pct * row["verdict_range_T"],
                "total_drift": pct * max(v[1] for ax in row["offset_T_per_K"].values() for v in ax.values())
                * (row["operating_C"][1] - row["operating_C"][0])}
        assert r["offset_residual_T_by_basis"] == pytest.approx(l_by, rel=1e-12), name
        for pair, pr in r["pairs"].items():
            raw = st[name]["pairs"][pair]["per_K"]["guaranteed"]["dbp_T_per_K"]
            raw_eps = st[name]["pairs"][pair]["per_K"]["guaranteed"]["eps_per_K"]
            for key, blk in pr.items():
                _c, ro, rm = key.split(":")
                off, k_mis = lin["offset_readings"][ro[len("offset_"):]], lin["readings_k"][rm[len("mismatch_"):]]
                k_off, l_off = (None, None) if off is None else (off[0], l_by[off[1]])
                is_ti = ro == "offset_ti_total_drift"
                for br in ("cold", "hot"):
                    dt = blk["edge_distance_K"][br]
                    want_e = raw_eps[br] if k_mis is None else k_mis * row["drift_linearity"]["mismatch"][pair] / dt
                    assert blk["eps_per_K"][br] == pytest.approx(want_e, rel=1e-12), (name, pair, key)
                    want = raw[br] if k_off is None else math.hypot(k_off * l_off / dt, k_off * l_off / dt)
                    assert blk["dbp_T_per_K"][br] == pytest.approx(want, rel=1e-12), (name, pair, key, br)
                total, ti_total = total + (not is_ti), ti_total + is_ti
                if blk["cells"]["REFeB_sintered:g3"]["t_min_mm"] is not None:
                    (ti_holds if is_ti else holds).append(f"{name} {pair} {key}")
                if blk["cells"]["REFeB_sintered:g3"]["t_min_mm_with_unwrap_floor"] is not None:
                    floor_holds.append(f"{name} {pair} {key}")
    assert sorted(holds) == lin["holds_3mm_REFeB"] and total == lin["cells_total"]
    assert f"in {len(holds)} of {total}" in lin["verdict"]
    ti = lin["ti_total_drift_reading"]
    ti_floor = sorted(h for h in floor_holds if ":offset_ti_total_drift:" in h)
    assert sorted(ti_holds) == ti["holds_3mm_REFeB"] and ti_total == ti["cells_total"]
    assert ti_floor == ti["holds_3mm_REFeB_with_unwrap_floor"] and set(ti_floor) <= set(ti_holds)
    assert f"in {len(ti_holds)} of {ti_total} of its cells, {len(ti_floor)} with the unwrap floor" in lin["verdict"]
    ours = lin["best_fit_full_scale_ours"]
    n_ours = sum(1 for r in lin["rows"].values() for pr in r["pairs"].values() for k in pr if ":offset_best_fit:" in k)
    ours_floor = sorted(h for h in floor_holds if ":offset_best_fit:" in h)
    assert ours["holds_3mm_REFeB"] == [h for h in sorted(holds) if ":offset_best_fit:" in h] and ours["cells_total"] == n_ours
    assert ours["holds_3mm_REFeB_with_unwrap_floor"] == ours_floor
    assert f"it holds in {len(ours['holds_3mm_REFeB'])} of {n_ours}, {len(ours_floor)} with the floor" in lin["verdict"]
    # the adverse bound: ours is the larger residual on every row, by exactly the two bases' ratio; TI's sits under the noise
    for name, r in lin["rows"].items():
        byb = r["offset_residual_T_by_basis"]
        assert ti["residual_ours_over_ti"][name] == pytest.approx(byb["range"] / byb["total_drift"], rel=1e-12) and byb["range"] > byb["total_drift"]
        assert ti["one_read_noise_over_residual"][name] == pytest.approx(min(sensors[name]["noise_T"].values()) / byb["total_drift"], rel=1e-12)
        assert ti["one_read_noise_over_residual"][name] > 1.0
    # the offset's «from 25 °C» cells — a control since TI's answer — are named apart from the count they sit in
    ctrl = lin["offset_from_25C_control"]
    n_ctrl = sum(1 for r in lin["rows"].values() for pr in r["pairs"].values() for k in pr if ":offset_from_25C:" in k)
    ctrl_holds = [h for h in sorted(holds) if ":offset_from_25C:" in h]
    assert ctrl["holds_3mm_REFeB"] == ctrl_holds and ctrl["cells_total"] == n_ctrl
    assert (ctrl["holds_without_it"], ctrl["cells_without_it"]) == (len(holds) - len(ctrl_holds), total - n_ctrl)
    assert f"{len(ctrl_holds)} of the {len(holds)} holds above; without them {len(holds) - len(ctrl_holds)} of {total - n_ctrl}" in lin["verdict"]
    assert "excludes a share of the full-scale range" in lin["verdict"] and "kept as the adverse bound" in lin["verdict"]


def test_dendrometer_angle_rows_are_recomputed():
    """114 (HW.54 Р3(в), (2g)) — the angle (saturation) rows against their raw fields: per reading the per-kelvin
    field-angle drift per branch, the frames' cap P_max = 0.3 µm/K · 360°/δθ, the thick scale's saturation period and
    field-maximum periods in closed form, the unwrap floor (doubled for a 180° row), the row's own minimum gap (the
    radome's wall plus the die's depth) and the windows they leave.

    CAN catch: a size reading that is not the limit (or the limit plus the 25 °C bound, twice the limit without one) · a
    spread that is not the band's ends or the corner's own hours · a curve read off its transcribed points or a degree
    reading not applied · a cap off its formula or judged on the smaller drift · a saturation period off 2πg/ln(B_r/2B_min)
    at the family's strongest class and the corner's hot hour · a window not closed by the weakest class's field maximum
    at the coldest hour · a floor not doubled · a minimum gap that is not the wall plus the die depth, or a cell below it
    counted as holding · a «holds» list, a count or a verdict that disagrees with the cells. CANNOT catch: a value
    transcribed wrong (each row cites its source; KMZ60's curves are read off images), the finite-thickness root (the
    script's control 13 holds it) or the idealised field form.
    """
    import math

    import numpy as np
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    ang, rows_in = d["sensor_angle"], d["inputs"]["angle_rows"]
    mt = d["scale_magnet_temperature"]
    inp = mt["inputs"]
    fam_br = d["inputs"]["magnet_families_br_T"]
    floor, target = d["sensor_table"]["unwrap_floor_mm"], d["inputs"]["frame_sensitivity_um_per_K"] * 1e-3
    wall = json.loads((REPO / "tools/cad/cem/radome.json").read_text())["wall_thickness_mm"]
    assert ang["wall_mm"] == wall and set(ang["rows"]) == set(rows_in) and ang["rows"], "no angle row"

    def p_root(b_r, g, b_lim):
        return None if 0.5 * b_r <= b_lim else 2 * math.pi * g / math.log(0.5 * b_r / b_lim)

    holds = {"g3": [], "g4": [], "gmin": []}
    total = 0
    for name, r in ang["rows"].items():
        row = rows_in[name]
        floor_eff = floor * 360.0 / row["range_deg"]
        g_min = wall + row["die_to_edge_mm"]
        assert r["unwrap_floor_mm_effective"] == pytest.approx(floor_eff, rel=1e-12)
        assert r["min_gap_mm"] == pytest.approx(g_min, rel=1e-12) == ang["min_gap_mm"][name]
        for key, blk in r["readings"].items():
            c, size, spread = key.split(":")
            size, spread = size[len("size_"):], spread[len("spread_"):]
            cc = mt["corners"][c]
            edge = {"cold": inp["t_cold_C"][cc["cold"]], "hot": inp["t_hot_C"][cc["hot"]]}
            if spread == "band_ends":
                span = {"cold": 25.0 - row["operating_C"][0], "hot": row["operating_C"][1] - 25.0}
            else:
                span = {br: abs(edge[br] - 25.0) for br in edge}
            if "curves_deg" in row:
                cv, dg = size.rsplit("_", 1)
                xs, ys = zip(*row["curves_deg"][cv], strict=True)
                dth = {br: row["degree_readings"][dg] * float(np.interp(edge[br], xs, ys)) / span[br] for br in edge}
            else:
                extra = row["at_25C_deg"] if row["at_25C_deg"] is not None else row["total_deg"]
                size_deg = row["total_deg"] + (0.0 if size == "limit" else extra)
                dth = {br: size_deg / span[br] for br in edge}
            for br in edge:
                assert blk["span_K"][br] == pytest.approx(span[br], rel=1e-12), (name, key, br)
                assert blk["drift_deg_per_K"][br] == pytest.approx(dth[br], rel=1e-12), (name, key, br)
            p_max = target * 360.0 / max(dth.values())
            assert blk["p_max_mm"] == pytest.approx(p_max, rel=1e-12), (name, key)
            total += 1
            for ck, cell in blk["cells"].items():
                fam, gk = ck.split(":")
                coeff = inp["coefficients_per_K_kind_adverse"][fam][cc["coefficient_end"]]
                lo_cls, hi_cls = fam_br[fam]
                g = {"g3": 3.0, "g4": 4.0, "gmin": g_min}[gk]
                assert cell["g_mm"] == pytest.approx(g, rel=1e-12) and cell["reachable"] == (g >= g_min - 1e-9), (name, key, ck)
                p_sat = p_root(hi_cls * (1.0 + coeff * (edge["hot"] - cc["t_ref_need_C"])), g, row["field_min_T"])
                if p_sat is None:
                    assert cell["p_sat_mm_thick"] is None, (name, key, ck)
                else:
                    assert cell["p_sat_mm_thick"] == pytest.approx(p_sat, rel=1e-9), (name, key, ck)
                over_lo = (None if row["field_max_T"] is None else
                           p_root(lo_cls * (1.0 + coeff * (edge["cold"] - cc["t_ref_cap_C"])), g, row["field_max_T"]))
                got = cell["p_over_field_max_mm_thick_cold_weakest"]
                assert (got is None) == (over_lo is None) and (got is None or got == pytest.approx(over_lo, rel=1e-9)), (name, key, ck)
                top = min(p_max, math.inf if over_lo is None else over_lo)
                ok = p_sat is not None and max(p_sat, floor_eff) <= top
                assert cell["holds_thick_with_floor"] == ok, (name, key, ck)
                if ok:
                    assert cell["window_thick_with_floor_mm"] == pytest.approx([max(p_sat, floor_eff), top], rel=1e-9)
                else:
                    assert cell["window_thick_with_floor_mm"] is None
                if fam == "REFeB_sintered" and ok and cell["reachable"]:
                    holds[gk].append(f"{name} {key}")
    assert sorted(holds["g3"]) == ang["holds_3mm_REFeB_with_floor"] and sorted(holds["g4"]) == ang["holds_4mm_REFeB_with_floor"]
    assert sorted(holds["gmin"]) == ang["holds_at_own_min_gap_REFeB_with_floor"]
    assert total == ang["cells_total"] and f"holds in {len(holds['gmin'])} of {total}" in ang["verdict"]


def test_dendrometer_package_reach_is_recomputed():
    """114 (HW.54 Р3(в), (2h)) — the gap each Hall row's package can reach (the radome's wall plus the elements' depth:
    under the top for X–Z, flat; from the lead-free end for X–Y, edge-on) against the sensor table's and the linear
    compensation's holds.

    CAN catch: an interval not built from the row's package entry and the CEM wall · a pair given the other mount's depth
    · a reach verdict off its interval · a 3 mm hold list or a best gap at t 10 mm that drifted from (2d) · (2e) · a
    «held but unreachable» or «reachable» list that disagrees with the rows. CANNOT catch: a position read wrong off a
    figure (each package entry cites its figure) or the mounting itself.
    """
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    rch, pk_in, st = d["sensor_package_reach"], d["inputs"]["package_reach"], d["sensor_table"]["rows"]
    lin = d["sensor_drift_linearity"]["rows"]
    wall = json.loads((REPO / "tools/cad/cem/radome.json").read_text())["wall_thickness_mm"]
    assert rch["wall_mm"] == wall and set(rch["rows"]) == set(st)
    unreach, reach_lin, reach_ti, reach_ti_floor = [], [], [], []
    for name, r in rch["rows"].items():
        pk = pk_in[r["package"]]
        assert name in pk["rows"]
        for pair, e in r["pairs"].items():
            depth = pk["x_y_mm" if pair == "x_y" else "x_z_mm"]
            lo, hi = wall + depth[0], wall + depth[1]
            assert e["min_gap_mm"] == pytest.approx([lo, hi], rel=1e-12) and e["mount"] == ("edge-on" if pair == "x_y" else "flat")
            for g, key in ((3.0, "reach_3mm"), (4.0, "reach_4mm")):
                assert e[key] == ("yes" if g >= hi - 1e-9 else "no" if g < lo - 1e-9 else "tolerance"), (name, pair, g)
            cells = st[name]["pairs"][pair]["cells"]
            for g in (3, 4):
                assert e["sensor_table_holds"][f"g{g}"] == sorted(
                    k for k, v in cells.items() if k.endswith(f":g{g}") and v["with_mismatch"]["t_min_mm"] is not None)
            fav = max((lv["gap_limit_mm_at_t10"]["with_mismatch"] or 0.0) for lv in st[name]["pairs"][pair]["levers"].values())
            assert e["sensor_table_best_gap_t10_mm"] == pytest.approx(fav, rel=1e-12)
            assert e["sensor_table_best_gap_t10_reachable"] == ("yes" if fav >= hi - 1e-9 else "no" if fav < lo - 1e-9 else "tolerance")
            assert e["budget_left_at_3mm_mm"] == pytest.approx(3.0 - hi, rel=1e-12)
            if e["sensor_table_holds"]["g3"] and e["reach_3mm"] == "no":
                unreach.append(f"{name} {pair}")
            if name in lin:
                # our readings of the offset ⊥ TI's total-drift one (2026-11-18) — two populations, never one list
                lp = {k: b for k, b in lin[name]["pairs"][pair].items() if ":offset_ti_total_drift:" not in k}
                lp_ti = {k: b for k, b in lin[name]["pairs"][pair].items() if ":offset_ti_total_drift:" in k}
                holds = sorted(k for k, b in lp.items() if b["cells"]["REFeB_sintered:g3"]["t_min_mm"] is not None)
                assert e["linearity_holds_3mm_REFeB"] == holds
                best = max((b["gap_limit_mm_at_t10_REFeB"] or 0.0) for b in lp.values())
                assert e["linearity_best_gap_t10_mm"] == pytest.approx(best, rel=1e-12)
                if holds and e["reach_3mm"] == "yes":
                    reach_lin.append(f"{name} {pair}")
                ti = e["linearity_ti_total_drift"]
                ti_holds = sorted(k for k, b in lp_ti.items() if b["cells"]["REFeB_sintered:g3"]["t_min_mm"] is not None)
                gaps = [b["gap_limit_mm_at_t10_REFeB"] or 0.0 for b in lp_ti.values()]
                assert lp_ti and ti["cells"] == len(lp_ti) and ti["holds_3mm_REFeB"] == ti_holds
                assert ti["gap_t10_mm_min_max"] == pytest.approx([min(gaps), max(gaps)], rel=1e-12)
                assert ti["worst_gap_t10_reachable"] == ("yes" if min(gaps) >= hi - 1e-9 else "no" if min(gaps) < lo - 1e-9 else "tolerance")
                ti_floor = sorted(k for k, b in lp_ti.items() if b["cells"]["REFeB_sintered:g3"]["t_min_mm_with_unwrap_floor"] is not None)
                assert ti["holds_3mm_REFeB_with_unwrap_floor"] == ti_floor
                if len(ti_holds) == len(lp_ti) and e["reach_3mm"] == "yes":
                    reach_ti.append(f"{name} {pair}")
                if len(ti_floor) == len(lp_ti) and e["reach_3mm"] == "yes":
                    reach_ti_floor.append(f"{name} {pair}")
                # without the offset's «from 25 °C» control cells
                lp_nc = {k: b for k, b in lp.items() if ":offset_from_25C:" not in k}
                nc = e["linearity_without_offset_from_25C"]
                best_nc = max((b["gap_limit_mm_at_t10_REFeB"] or 0.0) for b in lp_nc.values())
                assert nc["holds_3mm_REFeB"] == sorted(k for k, b in lp_nc.items() if b["cells"]["REFeB_sintered:g3"]["t_min_mm"] is not None)
                assert nc["best_gap_t10_mm"] == pytest.approx(best_nc, rel=1e-12) and best_nc <= best + 1e-12
                assert nc["best_gap_t10_reachable"] == ("yes" if best_nc >= hi - 1e-9 else "no" if best_nc < lo - 1e-9 else "tolerance")
    assert sorted(unreach) == rch["held_at_3mm_but_unreachable"] and sorted(reach_lin) == rch["linearity_3mm_reachable"]
    assert sorted(reach_ti) == rch["linearity_ti_total_drift_3mm_reachable_on_every_mismatch_reading"]
    assert sorted(reach_ti_floor) == rch["linearity_ti_total_drift_3mm_reachable_on_every_mismatch_reading_with_unwrap_floor"]


def test_dendrometer_verdicts_are_read_on_both_forms_of_the_field():
    """114 (HW.54 Р3(в), (2j)) — what (2c), (2d) and (2h) conclude, recomputed here on the two forms of the field (2i) judges
    its blocks on (½·B_r ⊥ (2/π)·B_r), off the raw rows by the sum rule and a scan of the period — not by the script's solver.

    CAN catch: a verdict stated on one form while the other turns it and the cache does not say so — in the lists the prose quotes or
    in `turned`, the list of everything that differs · a second pass that copies the first, or whose prefactor reached one bound
    and not the other · a lever, a thickness limit or a reach verdict off its own reading. CANNOT catch: which form a real
    scale has (the session measures its amplitude), a value transcribed wrong.
    """
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    inp, mt, reach = d["inputs"], d["scale_magnet_temperature"], d["sensor_package_reach"]
    fam_max, target = mt["inputs"]["family_maxima_T"], inp["frame_sensitivity_um_per_K"] * 1e-3
    forms = d["sensor_session_block_scale"]["prefactors"]
    hours = d["second_readings"]["coldest_hour"]["read_C"] if "second_readings" in d else {"capsule_sky_edge_81": mt["inputs"]["t_cold_C"]["capsule_sky_edge_81"]}
    p = np.arange(0.5, 40.0, 0.004)
    k = 2 * np.pi / p

    def over(t, g, row, pair, fam, corner, form, with_mismatch, t_cold):
        """The least class remanence over the periods the coldest hour leaves inside the range, less the family's maximum."""
        c, ti = mt["corners"][corner], mt["inputs"]
        f_cold = 1.0 if c is None else 1 + ti["coefficients_per_K_kind_adverse"][fam][c["coefficient_end"]] * (t_cold - c["t_ref_cap_C"])
        f, (dbp, eps) = _den_factors(d, fam, corner), _den_lane(d, row, pair, with_mismatch)
        left = {e: target - p * eps[e] / (4 * np.pi) for e in dbp}
        ok = np.minimum(left["cold"], left["hot"]) > 0
        at_ref = np.max([np.where(ok, p * dbp[e] / (2 * np.pi * np.where(ok, left[e], 1.0) * f[e]), np.inf) for e in dbp], axis=0)
        need = at_ref / (forms[form] * (1 - np.exp(-k * t)) * np.exp(-k * g))
        return float(np.min(np.where(at_ref * f_cold <= row["verdict_range_T"], need, np.inf))) - fam_max[fam]

    def root(f, lo, hi):   # the crossing of a monotone f, None where it keeps its sign
        above = f(lo) > 0
        if (f(hi) > 0) == above:
            return None
        for _ in range(45):
            mid = 0.5 * (lo + hi)
            lo, hi = (mid, hi) if (f(mid) > 0) == above else (lo, mid)
        return 0.5 * (lo + hi)

    @functools.cache
    def offset_only(name, pair, fam, g, c, form, t_cold):   # (2d)'s offset-only columns: the offset and range bounds alone
        return root(lambda t: over(t, g, inp["sensors"][name], pair, fam, c, form, False, t_cold), 0.05, 1e4)

    def thickness(fam, c, form, t_cold):   # (2c): the base row on 3 mm
        return offset_only(inp["base_sensor"], "x_y", fam, 3.0, c, form, t_cold)

    @functools.cache
    def gap(name, pair, c, form, t_cold):  # (2d): with the mismatch term, a 10 mm REFeB scale
        return root(lambda g: over(10.0, g, inp["sensors"][name], pair, "REFeB_sintered", c, form, True, t_cold), 0.2, 12.0)

    @functools.cache
    def thickness_at_the_package(name, pair, g, c, form, t_cold):   # (2h): the same sum rule, at a gap the package reaches
        return root(lambda t: over(t, g, inp["sensors"][name], pair, "REFeB_sintered", c, form, True, t_cold), 0.05, 1e4)

    thermal, pairs = ("kind", "adverse"), [(n, q) for n in inp["sensors"] for q in ("x_y", "x_z")]
    air = mt["inputs"]["t_cold_C"][mt["corners"]["kind"]["cold"]]
    held = [(n, q) for n, q in pairs if reach["rows"][n]["pairs"][q]["sensor_table_holds"]["g3"]]

    def best(form, n, q, hour):
        return max(gap(n, q, c, form, air if c == "kind" else hours[hour]) or 0.0 for c in thermal)

    unreachable = {(h, form): sorted(f"{n} {q}" for n, q in held if best(form, n, q, h) < reach["rows"][n]["pairs"][q]["min_gap_mm"][0])
                   for h in hours for form in forms}
    (half, square), h81 = forms, "capsule_sky_edge_81"
    assert unreachable[h81, half] == reach["no_reachable_gap_even_at_t10"]
    t81 = {(form, fam): thickness(fam, "adverse", form, hours[h81]) for form in forms for fam in fam_max}
    turned = [f"{fam} on 3 mm: no thickness → {t81[square, fam]:.2f} mm" for fam in fam_max if t81[half, fam] is None and t81[square, fam] is not None]
    turned += [f"{x}: no gap its package reaches → holds up to {best(square, *x.split(), h81):.2f} mm" for x in unreachable[h81, half] if x not in unreachable[h81, square]]
    assert not turned or "second_readings" in d, f"the verdicts stand on ½·B_r alone; on (2/π)·B_r they turn and the cache is silent: {turned}"
    # the whole table's offset-only cells, the isothermal corner among them: what the stronger form begins to hold is what `turned` lists
    begins = {f"st {n} pairs {q} cells {f}:{c}:g{g:g} offset_only t_min_mm" for n, q in pairs for f in fam_max for g in (3.0, 4.0)
              for c, t_cold in (("isothermal", None), ("kind", air), ("adverse", hours[h81]))
              if offset_only(n, q, f, g, c, half, t_cold) is None and offset_only(n, q, f, g, c, square, t_cold) is not None}
    listed = d["second_readings"].get("turned", {}).get("square_wave_against_half", {}).get("adds", [])
    silent = sorted(begins - set(listed))
    assert not silent, f"{len(silent)} offset-only cells begin to hold on (2/π)·B_r and the cache does not list them: {silent[:3]} …"
    assert begins == {x for x in listed if x.startswith("st ") and " offset_only " in x}
    for h, by_form in d["second_readings"]["verdicts"].items():
        for form, view in by_form.items():
            assert view["no_reachable_gap_even_at_t10"] == unreachable[h, form], (h, form)
            for c in thermal:
                t_cold = air if c == "kind" else hours[h]
                cells = [(thickness(fam, c, form, t_cold), view["thickness_limit_mm_at_realistic_gap"][fam][c], fam) for fam in fam_max]
                cells += [(gap(n, q, c, form, t_cold), view["sensor_table_gap_mm_at_t10_REFeB"][f"{n} {q}"][c], f"{n} {q}") for n, q in pairs]
                for n, q in held:   # the package's own interval: its favourable end, its middle, its other end
                    lo, hi = reach["rows"][n]["pairs"][q]["min_gap_mm"]
                    ends = view["t_min_mm_at_the_package_gap_REFeB"][f"{n} {q}"].values()
                    assert [x["gap_mm"] for x in ends] == pytest.approx([lo, (lo + hi) / 2, hi], rel=1e-12)
                    cells += [(thickness_at_the_package(n, q, x["gap_mm"], c, form, t_cold), x[c], f"{n} {q} at {x['gap_mm']:.3f} mm") for x in ends]
                for want, got, what in cells:
                    assert (got is None) == (want is None) and (want is None or got == pytest.approx(want, rel=2e-3)), (h, form, c, what)


def test_dendrometer_adverse_corner_reads_every_named_cold_hour():
    """114 (HW.54 Р3(в), (2j)) — the corner called adverse judges the range at the coldest hour, and the tree reads that hour many
    ways: `81`'s capsule edge on ERA5's air, `122`'s on MERRA-2's — per sky, dew column, kernel and day. So the second pass must
    stand at the coldest of them the sensors are still specified for, and the colder ones be named as outside every row. The
    readings are walked off `122`'s cache, not listed here: a list by hand is how a colder one gets missed.

    CAN catch: a colder named reading appearing upstream while the corner stays where it was · a reading below the rows' range
    judged, or left out. CANNOT catch: which air the plot follows — the capsule's logger is the judge.
    """
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    z81, z122 = (json.loads((CACHE / f"thermal/{f}.json").read_text()) for f in ("capsule_cold_edge_sky", "capsule_cold_edge_second_reading"))

    def capsule(node, path=()):   # every capsule temperature by path; the air's own summaries and the requirement are not one
        if isinstance(node, dict):
            for k, v in node.items():
                yield from capsule(v, (*path, k))
        elif isinstance(node, list):
            for v in node:
                yield from capsule(v, path)
        elif not {"air", "model"} & set(path) and (path[-1] == "coldest_C" or any(k.startswith("capsule_") and k.endswith("_C") for k in path)):
            yield path, node

    read = list(capsule(z122))
    coldest = min(z81["edges"]["deep"]["coldest_c"], *(t for _, t in read))
    hour, floor_c = d["second_readings"]["coldest_hour"], max(r["operating_C"][0] for r in d["inputs"]["sensors"].values())
    judged = min(hour["read_C"].values())
    assert judged == pytest.approx(max(coldest, floor_c), abs=1e-12), \
        f"the corner called adverse stops at {judged:.2f} °C, while the tree reads the same edge down to {coldest:.2f} °C and the sensors are specified to {floor_c:g} °C"
    assert hour["sensors_operating_min_C"] == floor_c and set(d["second_readings"]["verdicts"]) == set(hour["read_C"])
    named = hour["named_by_122_C"].values()
    assert {t for path, t in read if path[-1] == "coldest_C"} <= set(named) and min(named) == min(t for _, t in read), "a reading of the coldest hour is not among the named"


def test_dendrometer_session_scale_prints_what_the_gap_leaves_for_the_phase():
    """114 (HW.54, (2i)) — the sum rule has two members, the offset and the axes' mismatch; the drift of the phase between the two
    channels, which no Hall row prints and the bench judges at full weight, is taken as zero. So the main line must print
    what it leaves of the frames at the realistic gap and the phase drift that spends it.

    CAN catch: a remainder that is not the least over the corner inputs, the forms of the field and the branches · a phase
    allowance off its weight (P/2π)·δφ′ or spread over another branch · a held grade left without one. CANNOT catch: the
    chip's own phase drift — the bench measures it.
    """
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    b, target = d["sensor_session_block_scale"], d["inputs"]["frame_sensitivity_um_per_K"] * 1e-3
    row, p, g = d["inputs"]["sensors"][b["row"]], b["period_mm"], b["realistic_gap_mm"]
    k, main = 2 * math.pi / p, b["main_line"]
    pct = dict(row["drift_linearity"]["offset_pct_of_range_by_range_T"])[row["verdict_range_T"]]
    l_off = {"best_fit": pct * row["verdict_range_T"],
             "ti_total_drift": pct * max(v[1] for ax in row["offset_T_per_K"].values() for v in ax.values()) * (row["operating_C"][1] - row["operating_C"][0])}
    for tk, by_grade in main["held_at_realistic_gap_by_reading"].items():
        geom = (1 - math.exp(-k * float(tk[1:]))) * math.exp(-k * g)
        for grade, readings in by_grade.items():
            for ro in readings:
                left = {}
                for ck, (alpha, ref, _cap, hot, cold, _s) in main["corner_inputs"].items():
                    for e, t_far, t_weak in (("hot", hot, hot), ("cold", cold, 25.0)):   # the branch's end ⊥ the hour its field is weakest at
                        off = math.sqrt(2) * 2 * l_off[ro] / abs(t_far - 25.0)
                        for form, pf in b["prefactors"].items():
                            field = pf * b["grades_br_T"][grade][0] * (1 + alpha * (t_weak - ref)) * geom
                            left[ck, e, form, abs(t_far - 25.0)] = target - p / (2 * math.pi) * (off / field + row["mismatch"]["x_y"][e][1] / 2)
                at, least = min(left.items(), key=lambda kv: kv[1])
                got = main["readings"][ro].get("left_at_realistic_gap", {}).get(tk, {}).get(grade)
                assert got, (f"{grade} at {tk} holds {g:g} mm with {least * 1e3:.3f} µm/K to spare ({ro}), a phase drift of "
                             f"{math.degrees(least * k) * at[3]:.3f}° over {at[3]:.1f} K spends it, and the cache says neither")
                assert got["um_per_K"] == pytest.approx(least * 1e3, rel=1e-9) and got["branch"] == at[1] and got["branch_K"] == pytest.approx(at[3], rel=1e-12)
                assert got["phase_drift_that_spends_it_deg_per_K"] * math.pi / 180 * p / (2 * math.pi) == pytest.approx(least, rel=1e-9)
                assert got["phase_drift_that_spends_it_deg"] == pytest.approx(got["phase_drift_that_spends_it_deg_per_K"] * got["branch_K"], rel=1e-12)
    assert main["readings"]["best_fit"]["left_at_realistic_gap"]["t2"]["N38"]["um_per_K"] < main["readings"]["ti_total_drift"]["left_at_realistic_gap"]["t2"]["N38"]["um_per_K"]


def test_dendrometer_limits_print_the_read_they_ask_for():
    """114 (HW.54, (2i) · (2e)) — «holds» there is the drift rule's word alone, and the limits on TI's reading of the offset sit where
    the field is almost gone: beside each such limit stands one read's noise and what averaging it to the noise target costs.

    CAN catch: a limit left without its read · a noise that is not (P/2π)·σ/B on the weakest unit in its weakest hour · a sample
    count or a share of E_CYCLE off that noise and the row's own timing. CANNOT catch: a noise row transcribed wrong.
    """
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    inp, b, lin = d["inputs"], d["sensor_session_block_scale"], d["sensor_drift_linearity"]["rows"]

    def one_read(row, pair, p, field_t, got, what):
        noise = p / (2 * math.pi) * max(row["noise_T"][ax] for ax in ("x", "x" if pair == "x_y" else "z")) / field_t * 1e3
        n = max(1, math.ceil((noise / inp["noise_target_um"]) ** 2))
        share = 100 * _den_hall_j(inp, row, n) / inp["e_cycle_J"]
        assert got, f"{what}: {field_t * 1e3:.2f} mT on the sensor, {noise:.1f} µm in one read, {n} reads and {share:.0f} % of E_CYCLE for 1 µm — called held without a word"
        assert (got["field_mT"], got["one_read_noise_um"], got["read_share_of_E_cycle_pct"]) == pytest.approx((field_t * 1e3, noise, share), rel=1e-9), what
        assert got["samples_for_1um"] == n, what

    row, p, k, ml = inp["sensors"][b["row"]], b["period_mm"], 2 * math.pi / b["period_mm"], b["main_line"]
    f_weak = min(1 + al * (t - ref) for al, ref, _c, hot, _cold, _s in ml["corner_inputs"].values() for t in (hot, 25.0))
    geom = lambda t, g: (1 - math.exp(-k * t)) * math.exp(-k * g)  # noqa: E731
    for ro in ("ti_total_drift", "best_fit"):   # TI's reading first: its tops are the ones that reach the weak field
        r = ml["readings"][ro]
        for tk, by_grade in r["gap_window_mm"].items():
            for grade, win in by_grade.items():
                if win is not None:
                    field = min(b["prefactors"].values()) * b["grades_br_T"][grade][0] * f_weak * geom(float(tk[1:]), win[1])
                    one_read(row, "x_y", p, field, r.get("read_at_the_window_top", {}).get(tk, {}).get(grade), f"{grade} {tk}, the top {win[1]:.2f} mm on {ro}")
    for grade, (lo, _hi) in b["grades_br_T"].items():
        one_read(row, "x_y", p, min(b["prefactors"].values()) * lo * f_weak * geom(b["thickness_mm"][0], b["realistic_gap_mm"]), b["read_at_realistic_gap"][grade], grade)
    b_max, seen = d["scale_magnet_temperature"]["inputs"]["family_maxima_T"]["REFeB_sintered"], 0
    for name, r in lin.items():
        for pair, blocks in r["pairs"].items():
            for key, blk in blocks.items():
                if ":offset_ti_total_drift:" not in key:
                    continue
                f = _den_factors(d, "REFeB_sintered", key.split(":")[0])
                for limit, t, g in (("t_min_on_3mm", blk["cells"]["REFeB_sintered:g3"]["t_min_mm"], 3.0), ("gap_limit_at_t10", 10.0, blk["gap_limit_mm_at_t10_REFeB"])):
                    got = blk["one_read_at_its_limits_REFeB"][limit]
                    assert (got is None) == (None in (t, g)), (name, pair, key, limit)
                    if got is None:
                        continue
                    kk, target, seen = 2 * math.pi / got["p_mm"], inp["frame_sensitivity_um_per_K"] * 1e-3, seen + 1
                    g_ = 0.5 * (1 - math.exp(-kk * t)) * math.exp(-kk * g)
                    need = max(got["p_mm"] * blk["dbp_T_per_K"][e] / (2 * math.pi * (target - got["p_mm"] * blk["eps_per_K"][e] / (4 * math.pi)) * f[e]) for e in f) / g_
                    assert need <= b_max * (1 + 1e-9) and (t <= 0.05 or need == pytest.approx(b_max, rel=1e-6)), (name, pair, key, limit)   # the period is the limit's own
                    one_read(inp["sensors"][name], pair, got["p_mm"], b_max * min(f.values()) * g_, got, f"{name} {pair} {key} {limit}")
    assert seen > 0


def test_dendrometer_energy_control_stands_on_the_reads_own_buck():
    """114's control (5) promises to catch «a buck applied the wrong way» because every read goes through the function it judges.
    So the efficiency is named three times — the import, the division in `vstor_j`, the input's record — the control stops when
    that division is a multiplication, and every read the cache prices, the encoder's too, is the closed form of its inputs.

    CAN catch: a read priced past the shared function, with the efficiency on the wrong side or left out · a control that divides
    by η on its own. CANNOT catch: a wrong η or a wrong current or timing row.
    """
    import types
    path = REPO / "tools/in_silico/scripts/114_dendrometer_support_budget.py"
    src = path.read_text()
    assert src.count("ETA_BUCK_ACTIVE") == 3 and src.count("/ ETA_BUCK_ACTIVE") == 1, \
        "the buck's efficiency enters somewhere besides `vstor_j` — control (5) does not judge that read"
    flipped = types.ModuleType("s114_flipped")
    flipped.__file__ = str(path)
    exec(compile(src.replace("/ ETA_BUCK_ACTIVE", "* ETA_BUCK_ACTIVE"), str(path), "exec"), flipped.__dict__)
    with pytest.raises(AssertionError):
        flipped.control_energy()
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    inp, e, enc = d["inputs"], d["energy"], d["inputs"]["encoder_2mm"]
    base, old = inp["sensors"][inp["base_sensor"]], e["convention_to_2026_11_15"]
    priced = [(e["hall_read_vstor_uJ"] * 1e-6, _den_hall_j(inp, base, e["samples_verdict_lane"]), 5e-8, "the base row"),
              (old["hall_read_vstor_uJ"] * 1e-6, _den_hall_j(inp, base, old["samples_worst_lane"]), 5e-8, "the old convention")]
    priced += [(e["encoder_2mm_read_vstor_mJ"][k] * 1e-3, _den_read_j(inp, i, enc["t_power_up_s"]), 5e-7, f"the encoder, {k}") for k, i in enc["i_supply_A"].items()]
    priced += [(e["encoder_2mm_share_of_E_cycle_pct"][k] / 100 * inp["e_cycle_J"], _den_read_j(inp, i, enc["t_power_up_s"]), 5e-5 * inp["e_cycle_J"], f"the encoder's share, {k}")
               for k, i in enc["i_supply_A"].items()]
    priced += [(pr["read"]["vstor_uJ"] * 1e-6, _den_hall_j(inp, inp["sensors"][n], pr["read"]["samples"]), 5e-8, f"{n} {q}")
               for n, r in d["sensor_table"]["rows"].items() for q, pr in r["pairs"].items()]
    for got, want, rounding, what in priced:
        assert got == pytest.approx(want, abs=rounding * 1.001), what


def test_dendrometer_travel_carries_the_install_tilt():
    """114 (HW.54 Р3(в), (4)) — the travel block along the TILTED axis, rebuilt from `78`'s raw facing spread, the flange
    and radome CEMs: θ = asin(spread/Ø), the install-day bark over the flange's top along the axis (spread/cos θ apart
    between the seat's edges), the radial travel (h − b₀)·cos θ to the dome's top, its years, and the one-sided rate
    threshold rounded UP.

    CAN catch: the old reading coming back (a radial spread subtracted from an axial height, or no cos θ) · years that
    are not the radial travel over the rate ends · a threshold rounded the wrong way · a stale tilt (78 or a CEM moved).
    CANNOT catch: whether the seat is faced square to the axis, or the install angle canon's ceiling (`119` holds it to the
    design point).
    """
    import math
    d = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    tr = d["travel"]
    bark78 = json.loads((CACHE / "thermal/flange_cambium_heat.json").read_text())["bark"]
    radome = json.loads((REPO / "tools/cad/cem/radome.json").read_text())
    flange_t = json.loads((REPO / "tools/cad/cem/cathode_flange.json").read_text())["flange_thickness_mm"]
    spread, dia = bark78["facing_spread_mm"], bark78["flange_diameter_mm"]
    theta = math.asin(spread / dia)
    assert tr["tilt"]["facing_spread_mm_78"] == spread and tr["tilt"]["flange_diameter_mm_78"] == dia
    assert tr["tilt"]["install_angle_rad"] == pytest.approx(theta, abs=1e-15) and tr["tilt"]["cos"] == pytest.approx(math.cos(theta), abs=1e-15)
    cos_t, top = math.cos(theta), radome["cavity_height_mm"] + radome["bell_radius_mm"]
    install = {"flange_top": 0.0, "deep_edge": spread / cos_t - flange_t, "mid_seat": spread / (2 * cos_t) - flange_t,
               "shallow_edge": -flange_t}
    assert tr["install_bark_over_flange_top_mm"] == pytest.approx(install, abs=1e-12)
    assert tr["radome_height_over_flange_top_mm"] == top and tr["of_which_flange_thickness_placeholder_mm"] == flange_t
    slow, fast = d["inputs"]["radial_rate_mm_per_yr"]
    for ref, b0 in install.items():
        climb = (top - b0) * cos_t
        assert tr["outer_bark_climb_to_dome_top_mm"][ref] == round(climb, 3), ref
        if ref != "flange_top":
            assert tr["outer_bark_to_dome_top_yr_by_edge_fast_slow"][ref] == [round(climb / fast, 1), round(climb / slow, 1)], ref
    assert tr["radial_travel_flange_top_to_dome_top_mm"] == pytest.approx(top * cos_t, abs=1e-12)
    assert tr["outer_bark_flange_top_to_dome_top_yr_fast_slow"] == [round(top * cos_t / fast, 1), round(top * cos_t / slow, 1)]
    thr = tr["flange_top_to_dome_top_inside_life_above_mm_per_yr"]
    assert top * cos_t / 20.0 <= thr < top * cos_t / 20.0 + 0.01, "the one-sided threshold is rounded UP"


def test_stem_face_cover_rules_rehearsal_summary_is_recomputed():
    """117 (HW.54 Р3(б)(4)) — the summary against the per-winter table it is built from.

    CAN catch: a median, minimum or count that is not the table's · a share outside [0, 1] · a winter whose draft candidates
    outnumber the written ones (the draft only narrowed) or whose judged share exceeds its judgeable share · a bound with
    intermediate ground below the bare one.
    CANNOT catch: a wrong rule or a wrong input (ERA5, the thresholds) — the script's controls carry those.
    """
    import numpy as np
    d = json.loads((KINETICS / "stem_face_cover_rules_rehearsal.json").read_text())
    pw, s = d["per_winter"], d["summary"]
    assert len(pw) == s["winters"] == 29
    dj = np.array([v["draft_judged_share"] for v in pw.values()])
    for w, v in pw.items():
        for x in (v["draft_candidate_share"], v["old_candidate_share"]["all"], v["old_candidate_share"]["frost"],
                  v["judgeable_share"], v["old_judged_share"], v["draft_judged_share"]):
            assert 0.0 <= x <= 1.0, w
        assert v["draft_candidate_share"] <= v["old_candidate_share"]["all"] + 1e-9, w
        assert v["old_candidate_share"]["frost"] <= v["old_candidate_share"]["all"] + 1e-9, w
        assert v["draft_judged_share"] <= v["judgeable_share"] + 1e-9 and v["old_judged_share"] <= v["judgeable_share"] + 1e-9, w
        assert sum(v["ground_state_days"].values()) == v["days"], w
        h = v["overcast_hours_upper_bound"]
        assert h["bare_or_intermediate_upward_biased"] >= h["bare"], w
    sd = s["draft_2026_11_10_rejected"]
    assert sd["judged_share_median_winter"] == pytest.approx(float(np.median(dj)), abs=5e-5)
    assert sd["judged_share_min_winter"] == pytest.approx(float(dj.min()), abs=5e-5)
    assert sd["fallback_days"] == sum(v["draft_fallback_days"] for v in pw.values())
    assert s["old"]["winters_with_no_day_judged"] == sum(v["old_judged_share"] == 0.0 for v in pw.values())
    bare = np.array([v["overcast_hours_upper_bound"]["bare"] for v in pw.values()])
    sh = s["overcast_hours_upper_bound"]
    assert sh["bare_median_winter"] == float(np.median(bare)) and sh["bare_winters_with_none"] == int(np.sum(bare == 0))
    assert all(sh["bare_winters_under"][str(n)] == int(np.sum(bare < n)) for n in d["inputs"]["overcast_hours_printed"])
    cerra = np.array([v["cerra_only_ceiling_event_days"] for v in pw.values()])
    assert s["cerra_only_ceiling_event_days_per_winter"]["median"] == float(np.median(cerra))


def test_stem_face_rewritten_rules_rehearsal_is_recomputed():
    """117's block for the rules rewritten 2026-11-15 — each cell's aggregates against its per-winter rows, and the summary
    the docs quote against the cells.

    CAN catch: a verdict share, base count, run count, test-B count or adverse-R count that is not its rows' · a rejection
    counted for a winter without a base (the episode rules do not apply there) · a «false» flag that is not «none», the truth
    itself or a containment · a summary span that is not its cells' min and max · a Poisson bar that is not the least k with
    P(N ≥ k) ≤ α at its rate · a noise summary that is not its seeds'.
    CANNOT catch: a wrong rule, cover or base inside the script (its controls (5)–(8) carry those) — and the outcomes for
    θ/tol keys other than the deciding one are aggregates only (their per-winter rows are not cached).
    """
    import math

    d = json.loads((KINETICS / "stem_face_cover_rules_rehearsal.json").read_text())
    blk, s = d["rules_2026_11_15"], d["summary"]["rules_2026_11_15"]
    rules, ends = blk["inputs"]["rules"], ("low", "high")
    th, dkey = f"{rules['theta']:g}", f"theta{rules['theta']:g}:tol{rules['tol']}"
    p = s["poisson"]
    for c_key, c in blk["cells"].items():
        rows = c["per_winter"]
        assert len(rows) == s["winters"] == 29, c_key
        truth = c_key.split(":", 1)[1]
        withb = [r for r in rows if r["season_with_base"]]
        for r in rows:
            assert r["season_with_base"] == (r["based_days"] >= rules["season_base_min_share"] * r["judged_days"]), (c_key, r["season"])
            assert r["based_days"] <= r["judged_days"] <= r["days"], (c_key, r["season"])
            if not r["season_with_base"]:
                assert all(v == 0 for v in r["runs"].values()) and not r["rejected"], (c_key, r["season"])
            assert r["runs_without_event"] <= r["runs"][th], (c_key, r["season"])
        assert c["verdict_day_share"] == round(sum(r["based_days"] for r in withb) / sum(r["days"] for r in rows), 4), c_key
        assert c["winters_with_base"] == len(withb), c_key
        assert c["median_based_days"] == float(np.median([r["based_days"] for r in rows])), c_key
        for t in c["winters_with_at_least_1_run"]:
            assert c["winters_with_at_least_1_run"][t] == sum(r["runs"][t] >= 1 for r in rows), (c_key, t)
            assert c["winters_with_at_least_2_runs"][t] == sum(r["runs"][t] >= 2 for r in rows), (c_key, t)
        assert c["winters_test_b_fires"] == sum(r["runs_without_event"] >= p["k_at_rate"] for r in rows), c_key
        assert c["winters_adverse_r_estimable"] == sum(r["overcast_bare_hours_outside_runs"] >= rules["overcast_hours_min"] for r in rows), c_key
        fl = set(c["proven_false"])
        for y in blk["inputs"]["analyst_readings"]:
            want = truth == "none" or y == truth or blk["containment"].get(f"{c_key.split(':')[0]}:{truth}->{y}", False)
            assert (y in fl) == bool(want), (c_key, y)
        o = c["outcome"][dkey]
        assert o["winters_with_a_rejection_not_proven_false"] == sum(any(y not in fl for y in r["rejected"]) for r in rows), c_key
        assert o["winters_with_a_false_rejection"] == sum(any(y in fl for y in r["rejected"]) for r in rows), c_key
        assert o["winters_with_no_rejection"] == sum(not r["rejected"] for r in rows), c_key
        assert all(c["winters_rejected_by_reading"][y] == sum(y in r["rejected"] for r in rows) for y in c["winters_rejected_by_reading"]), c_key
    groups = {"none": ("none",), "middle": ("melt_only", "nrel_published"), "favourable_end": ("favourable_end",),
              "ceiling": ("ceiling",), "hybrid": tuple(f"hybrid_{y}" for y in ("melt_only", "nrel_published", "favourable_end")),
              "dry": tuple(f"dry_{y}" for y in ("melt_only", "nrel_published", "favourable_end"))}

    def span(get, truths):
        v = [get(blk["cells"][f"{e}:{t}"]) for e in ends for t in truths]
        return [min(v), max(v)]
    for field, get in (("verdict_day_share", lambda c: c["verdict_day_share"]), ("winters_with_base", lambda c: c["winters_with_base"]),
                       ("winters_with_at_least_1_run", lambda c: c["winters_with_at_least_1_run"][th]),
                       ("winters_adverse_r_estimable", lambda c: c["winters_adverse_r_estimable"]),
                       ("winters_not_proven_false", lambda c: c["outcome"][dkey]["winters_with_a_rejection_not_proven_false"]),
                       ("winters_no_rejection", lambda c: c["outcome"][dkey]["winters_with_no_rejection"]),
                       ("winters_camera_question_returns", lambda c: sum((not r["season_with_base"]) or r["runs"][th] == 0 for r in c["per_winter"])),
                       ("winters_with_exactly_1_run", lambda c: sum(r["season_with_base"] and r["runs"][th] == 1 for r in c["per_winter"]))):
        assert s[field] == {g: span(get, ts) for g, ts in groups.items()}, field
    assert s["false_rejection_winters_max"] == max(c["outcome"][dkey]["winters_with_a_false_rejection"] for c in blk["cells"].values())
    # the Poisson bar: the least k with P(N ≥ k) ≤ α, at the rate and at its upper bound
    def tail(lam, k):
        return 1.0 - sum(math.exp(-lam) * lam ** i / math.factorial(i) for i in range(k))
    for rate, k in ((p["rate_per_winter"], p["k_at_rate"]), (p["rate_upper"], p["k_at_rate_upper"])):
        assert tail(rate, k) <= p["alpha"] < tail(rate, k - 1) if k > 1 else tail(rate, k) <= p["alpha"], (rate, k)
    assert p["p_two_runs_at_rate"] == pytest.approx(tail(p["rate_per_winter"], 2), rel=1e-9)
    assert p["rate_per_winter"] == pytest.approx(p["runs"] / p["winters"], rel=1e-12)
    # the noise summary against its seeds
    for sg, cell in blk["noise"].items():
        ns = s["noise"][sg]
        assert ns["false_rejection_winters_max_over_seeds"] == max(max(v["winters_with_a_false_rejection"]) for v in cell.values()), sg
        assert ns["cover_free_two_run_winters_max_over_seeds"] == max(max(cell[f"{e}:none"]["winters_with_at_least_2_runs"]) for e in ends), sg
        for v in cell.values():
            assert len(v["winters_with_a_false_rejection"]) == blk["inputs"]["seeds"]
            assert all(a + b == f for a, b, f in zip(v["odd_winters_false"], v["even_winters_false"], v["winters_with_a_false_rejection"], strict=True))
    firsts = [float(sg[6:]) for sg, ns in s["noise"].items() if ns["false_rejection_winters_max_over_seeds"] > 0]
    assert s["least_sigma_with_a_false_rejection_in_any_seed"] == (min(firsts) if firsts else None)


def test_pv_snow_frost_order_and_azimuth_are_recomputed():
    """115 — the measured order and the azimuth ratios against the fields they derive from. CAN catch a hand-written order
    or a stale ratio after a partial re-run; CANNOT catch a wrong cover model (the script's controls carry those)."""
    import itertools
    import math
    d = json.loads((KINETICS / "pv_face_snow_frost_azimuth.json").read_text())
    cells = [r for v in d["by_field"].values() for r in v.values()]
    val = lambda x: math.inf if x is None else x  # noqa: E731
    order = d["readings_order_for_pv"]["adverse_to_favourable"]
    for a, b in itertools.pairwise(order):
        assert all(val(r[a]) >= val(r[b]) for r in cells), f"{a} is kinder than {b} somewhere"
    assert all(val(r["none"]) <= min(val(r[v]) for v in order) for r in cells)
    for k, v in d["azimuth"].items():
        if v["worst_over_south"] is not None:
            assert v["worst_over_south"] == pytest.approx(v["worst_bearing_cm2"] / v["south_face_cm2"], abs=0.002), k


def _overgrowth_embedded_homogeneous(eps, a, rho, pol, f_hz, phi_deg):
    """A line source INSIDE a homogeneous stem, in closed form and by reciprocity — sharing no code with 119's unit
    response, with its direct problem or with 107's recursion. A unit incident order sets up A_n·J_n(k₁ρ) inside, with
    A_n = (−2j/(πa)) / [β·J_n(k₁a)·H_n′(βa) − q·J_n′(k₁a)·H_n(βa)], q = k₁ (TM) or k₁/ε_r (TE) — the Wronskian of J and
    H⁽²⁾ over the surface match; the far coefficient is that field at the source's point (TM: E_z) or its
    (1/ε_r)·∂/∂ρ over β (TE: E_φ). Returns the field in dB against the free source's front lobe (|F| = 1)."""
    from scipy.special import h2vp, hankel2, jv, jvp
    beta = 2 * math.pi * f_hz / 299_792_458.0
    k1 = beta * np.sqrt(complex(eps))
    k1 = k1.conjugate() if k1.imag > 0 else k1          # e^{jωt}: the decaying branch
    x = beta * a
    ns = np.arange(-(math.ceil(x + 4.0 * x ** (1 / 3) + 12) + 10), math.ceil(x + 4.0 * x ** (1 / 3) + 12) + 11)
    q = k1 if pol == "TM" else k1 / complex(eps)
    amp = (-2j / (math.pi * a)) / (beta * jv(ns, k1 * a) * h2vp(ns, x) - q * jvp(ns, k1 * a) * hankel2(ns, x))
    tau = amp * jv(ns, k1 * rho) if pol == "TM" else amp * (k1 / beta) * jvp(ns, k1 * rho) / complex(eps)
    F = np.exp(1j * np.outer(np.deg2rad(np.asarray(phi_deg, float)), ns)) @ ((1j ** ns) * tau)
    return 20.0 * np.log10(np.abs(F))


def _overgrowth_layered_field_db(layers, rho, pol, f_hz, phi_deg=(0.0,)):
    """A line source at radius ρ in a LAYERED stem, or in the air around it, by ONE global boundary-value system per order
    — every region's amplitudes at once — sharing no code with 119's reciprocity, its admittance-recursion direct problem
    or 107's recursion: only 107's stem description ([(outer radius, ε)] from the axis) and scipy's Bessel functions.
    Regions: the core (J), each shell and the source's two sides (J and Y, each scaled by its largest value at the
    region's edges, so the system stays O(1) at high order), the air outside (H⁽²⁾). Conditions: f and p·f′ continuous
    at every interface (p = 1 for TM, 1/ε_r for TE); at the source TM steps f′ by −2j/(πρ) (the free line's unit), TE
    steps f = H_z by 2j/(πβρ). Returns the field in dB against the free source's front lobe, F(φ) = Σ jⁿ c_n e^{jnφ}
    with c_n the H⁽²⁾ coefficient outside."""
    from scipy.special import h2vp, hankel2, jv, jvp, yv, yvp
    beta = 2 * math.pi * f_hz / 299_792_458.0

    def k_of(eps):
        k = beta * np.sqrt(complex(eps))
        return k.conjugate() if k.imag > 0 else k          # e^{jωt}: the decaying branch
    shells, r0 = [], 0.0
    for r_out, eps in layers:
        shells.append((r0, r_out, complex(eps)))
        r0 = r_out
    shells.append((r0, math.inf, 1 + 0j))
    regions = []
    for r_in, r_out, eps in shells:
        assert not math.isclose(rho, r_out, rel_tol=0.0, abs_tol=1e-12), "the source sits on an interface"
        regions += [(r_in, rho, eps), (rho, r_out, eps)] if r_in < rho < r_out else [(r_in, r_out, eps)]
    x = beta * max(rho, layers[-1][0])
    ns = np.arange(-(math.ceil(x + 4.0 * x ** (1 / 3) + 12) + 10), math.ceil(x + 4.0 * x ** (1 / 3) + 12) + 11)
    last = len(regions) - 1

    def basis(j, r):
        r_in, r_out, eps = regions[j]
        k = k_of(eps)
        if j == last:
            s = hankel2(ns, k * r_in)
            return [(hankel2(ns, k * r) / s, k * h2vp(ns, k * r) / s)]
        out = []
        for f, fp in ((jv, jvp), (yv, yvp)):
            if j == 0 and f is yv:
                continue
            s = np.max(np.abs([f(ns, k * e) for e in ([r_out] if j == 0 else [r_in, r_out])]), axis=0)
            out.append((f(ns, k * r) / s, k * fp(ns, k * r) / s))
        return out
    cols, n = [], 0
    for j in range(last + 1):
        cols.append(list(range(n, n + (1 if j in (0, last) else 2))))
        n += len(cols[-1])
    A, b = np.zeros((ns.size, n, n), complex), np.zeros((ns.size, n), complex)
    for j in range(last):
        r = regions[j][1]
        for side, sign in ((j, 1.0), (j + 1, -1.0)):
            p = 1.0 if pol == "TM" else 1.0 / regions[side][2]
            for col, (v, dv) in zip(cols[side], basis(side, r), strict=True):
                A[:, 2 * j, col], A[:, 2 * j + 1, col] = sign * v, sign * p * dv / beta
        if r == rho:                                         # the source, inner side minus outer side
            if pol == "TM":
                b[:, 2 * j + 1] = 2j / (math.pi * rho) / beta
            else:
                b[:, 2 * j] = -2j / (math.pi * beta * rho)
    coef = np.linalg.solve(A, b[..., None])[..., 0][:, cols[last][0]] / hankel2(ns, beta * regions[last][0])
    F = np.exp(1j * np.outer(np.deg2rad(np.asarray(phi_deg, float)), ns)) @ ((1j ** ns) * coef)
    return 20.0 * np.log10(np.abs(F))


def test_bark_overgrowth_consumers_are_recomputed():
    """119 (00_07 HW.54, the leg «кора накриває купол») — the marks' clock, the pit and the allowance against the inputs
    they derive from; every homogeneous row of the embedded radio, and the grid's weakest cells, against a closed form
    computed here; the printed ranges against the rows and raw ends they are ranges OF; the verdict's sentences against
    the fields that carry them.

    CAN catch: a vent height that no longer follows the radome's CEM · an install reference that is not the oblique cut of
    `78`'s raw spread (÷ cos θ, half of it on the mid-line) and the flange's thickness · a tilt that is not the one the
    spread encodes · a year, a radial travel, a bearing-share stretch or a «reached inside the life» flag that is not
    travel / rate · a mark order that is not by height · an embedded far field with a wrong reciprocity factor or a wrong
    interior amplitude on the homogeneous rows, at the printed depths AND at the grid's weakest front and weakest
    rule-angle cell (the closed form shares no code with the script) · a range that is not the outward rounding of its raw
    ends, or raw ends that are not its rows' · an after-life cell whose state does not follow its heights, a state list
    that is not the cells', or a «closed»/«deck in air» span that is not its cells' · on every closed after-life cell,
    a span under EITHER reading that is not its rows' — every row, layered ones included, recomputed by a global
    boundary-value system that shares with the script only 107's stem description and scipy's Bessel functions (so
    the «stems as they stand» favourable end is held, and a «stems as they stand» run on the overgrown rows reds) · an
    end with the wood taken as sapwood that left the homogeneous rows, or a favourable end as they stand that is a
    homogeneous row again (the docstring's «two different stems») · a grid that stops short of the deepest after-life
    cell or runs more than a step past it, a least crossing off the grid · the slow end's reference closed forms
    (references apart, the in-air threshold, canon's limit on the deep edge, the mid-line angle) that are not the
    arithmetic of their inputs · a medium of the
    readings missing from the attenuation list, or an attenuation that is not its permittivity's · a share, its
    half-depth or its years that are not the closed form's · an allowance, a flange thickness or a height ratio that is
    not the arithmetic of its inputs, or two routes that no longer add one height · a control recorded above its
    tolerance, or a direct-problem control that skipped a row it prints · a verdict sentence a partial re-run left behind.
    CANNOT catch: the layered rows off the printed depths and off the closed cells, and with them the «stems as they
    stand» counts, which only the script's own run produces (its direct-problem control gates them at runtime,
    recorded here as a number under its tolerance) · a wrong stem description or a defect of scipy's Bessel functions
    (the global system shares both) · a wrong INPUT (a rate, a deck row, a permittivity, the bearing share — their
    homes carry them) · anything the model declares it cannot see, its premise first.
    """
    pytest.importorskip("scipy")
    d = json.loads((RADIO / "bark_overgrowth_consumers.json").read_text(encoding="utf-8"))
    i, m = d["inputs"], d["marks"]
    slow, fast = i["radial_rate_mm_per_yr"]
    life, install, u_lo, u_hi = i["life_yr"], i["install_bark_over_flange_top_mm"], *i["bearing_share_U_ends_114"]
    # the vent's height from the CEM, by Radome.VentZMm's closed form; one hole
    cem = json.loads((REPO / "tools/cad/cem/radome.json").read_text(encoding="utf-8"))
    flange_t = json.loads((REPO / "tools/cad/cem/cathode_flange.json").read_text(encoding="utf-8"))["flange_thickness_mm"]
    boss = cem["lock_groove_z_mm"] + cem["lug_radius_mm"] + cem["slot_clearance_mm"]
    r_in = cem["dome_diameter_mm"] / 2 - cem["wall_thickness_mm"]
    chord = math.sqrt(r_in ** 2 - (cem["vent_facet_width_mm"] / 2) ** 2)
    edge = math.hypot(chord, (cem["vent_ring_id_mm"] + 2 * cem["vent_ring_wall_mm"]) / 2)
    gap, rho_c = edge - (cem["dome_diameter_mm"] / 2 - cem["bell_radius_mm"]), cem["bell_radius_mm"] - cem["wall_thickness_mm"]
    top = cem["cavity_height_mm"] + (rho_c if gap <= 0 else 0.0 if gap >= rho_c else math.sqrt(rho_c ** 2 - gap ** 2))
    z_vent = (boss + top) / 2
    assert i["vent_hole"]["centre_over_rim_mm"] == pytest.approx(z_vent, abs=1e-9)
    assert i["vent_hole"]["holes"] == cem["vent_holes"] == 1, "the mark is derived for one hole on the ring's centre"
    assert boss < z_vent < cem["cavity_height_mm"], "the vent hole must sit on the vertical wall, under the crown's edge"
    rows52, bom = i["rf_deck_rows_over_flange_top_mm"], i["rf_deck_bom_rows_mm"]
    assert rows52[0] < bom[0] and rows52[-1] == bom[1] and bom[0] in rows52, "a named alternative below the BOM's two rows"
    heights = {"radome_rim": 0.0, "vent_hole_lower_edge": z_vent - cem["vent_hole_diameter_mm"] / 2,
               "vent_hole_upper_edge": z_vent + cem["vent_hole_diameter_mm"] / 2,
               "rf_deck_alt_low": rows52[0], "rf_deck_bom_low": bom[0], "rf_deck_bom_high": bom[1],
               "crown_edge": cem["cavity_height_mm"], "crown_top": cem["cavity_height_mm"] + cem["bell_radius_mm"]}
    assert m["order_low_to_high"] == sorted(heights, key=heights.get)
    assert i["crown_top_over_rim_mm"] == heights["crown_top"] and i["dome_radius_mm"] == cem["dome_diameter_mm"] / 2
    # the install references — canon's limit, and the tilted seat's deep edge, mid-line and shallow edge: the bark's plane
    # cuts the capsule obliquely, so along the axis the edges are `78`'s RAW spread over cos θ apart
    bark78 = json.loads((CACHE / "thermal/flange_cambium_heat.json").read_text(encoding="utf-8"))["bark"]
    spread, cos_t = bark78["facing_spread_mm"], math.cos(math.radians(i["tilt_deg"]))
    assert i["facing_spread_mm_78"] == spread and i["flange_thickness_placeholder_mm"] == flange_t
    assert spread == pytest.approx(bark78["flange_diameter_mm"] * math.sin(math.radians(i["tilt_deg"])), abs=1e-9), "the tilt is the one the spread encodes"
    assert i["cos_tilt"] == pytest.approx(cos_t, abs=1e-12) and 0 < i["tilt_deg"] <= 10.0, "the install angle's ceiling (01_04 §3.2)"
    assert install == pytest.approx({"flange_top": 0.0, "deep_edge": spread / cos_t - flange_t,
                                     "mid_seat": spread / (2 * cos_t) - flange_t, "shallow_edge": -flange_t}, abs=1e-12)
    assert list(install) == ["flange_top", "deep_edge", "mid_seat", "shallow_edge"]
    z114 = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text(encoding="utf-8"))["travel"]
    assert install == z114["install_bark_over_flange_top_mm"], "the oblique cut is read from `114` (its one home), unchanged"
    for name, h in heights.items():
        c = m["clock"][name]
        assert c["over_flange_top_mm"] == pytest.approx(h, abs=1e-12)
        for ref, b0 in install.items():
            row, climb = c["by_install_reference"][ref], (h - b0) * cos_t
            yrs = [max(climb, 0) / fast, max(climb, 0) / slow]
            assert row["radial_travel_mm"] == pytest.approx(climb, abs=1e-12)
            assert row["yr_fast_slow"] == [round(y, 1) for y in yrs]
            assert row["yr_fast_slow_at_bearing_share"] == {f"U_{u:g}": [round(y / (1 - u), 1) for y in yrs] for u in (u_lo, u_hi)}
            assert max(climb, 0) / life - 1e-3 < row["outlives_life_below_mm_per_yr"] <= max(climb, 0) / life + 1e-9   # rounded DOWN
            assert m["reached_inside_life"][name][ref] == {
                "slow": climb < life * slow, "fast": climb < life * fast,
                "slow_at_the_high_bearing_share": climb < life * slow * (1 - u_hi)}
    lo = m["lowest_opening"]
    by_ref = {ref: v["outlives_life_below_mm_per_yr"] for ref, v in m["clock"]["vent_hole_lower_edge"]["by_install_reference"].items()}
    assert lo["mark"] == "vent_hole_lower_edge" and lo["outlives_life_below_mm_per_yr_by_reference"] == by_ref
    assert lo["mounting_azimuth_reference"] == "mid_seat"
    assert m["crown_top_yr_fast_slow_114"] == z114["outer_bark_flange_top_to_dome_top_yr_fast_slow"] \
        == m["clock"]["crown_top"]["by_install_reference"]["flange_top"]["yr_fast_slow"]
    assert lo["outlives_life_below_mm_per_yr_on_every_reference"] == min(by_ref.values()), "a «on every reference» threshold is the least"
    # the embedded radio: every homogeneous row against the closed form, every printed range against its rows
    rows, marks = d["radio_rows_at_depth_marks"], [f"{x:g}" for x in i["depth_marks_mm"]]
    assert len(rows) == 2 * len(i["readings"]) * len(i["stems_dbh_m"])
    checked = 0
    for r in rows:
        assert r["surface_radius_m"] == pytest.approx(r["dbh_m"] / 2, abs=1e-12)
        if r["homogeneous_eps"] is None:
            continue
        assert r["reading"] in i["homogeneous_readings"]
        eps = complex(r["homogeneous_eps"][0], -r["homogeneous_eps"][1])
        for k in marks:
            got = _overgrowth_embedded_homogeneous(eps, r["surface_radius_m"], r["surface_radius_m"] - float(k) / 1e3,
                                                   r["polarization"], d["frequency_Hz"], [0.0, i["rule_angle_deg"]])
            assert r["front_same_current_dB_by_depth_mm"][k] == pytest.approx(float(got[0]), abs=1e-6), (r["reading"], k)
            assert r["rule_angle_same_current_dB_by_depth_mm"][k] == pytest.approx(float(got[1]), abs=1e-6), (r["reading"], k)
            checked += 1
    assert checked == 2 * len(i["homogeneous_readings"]) * len(i["stems_dbh_m"]) * len(marks) > 0
    grid = round((0 - i["axis_mm"]["deck_over_surface_from"]) / i["axis_mm"]["step"]) + 1
    step, grid_from = i["axis_mm"]["step"], i["axis_mm"]["deck_over_surface_from"]
    # the global boundary-value system's own controls, before it judges a cell: in free space it returns the free source
    # (1 for the line, |cos φ| for the dipole), on a homogeneous stem the closed form above (two formulas, no shared code)
    import importlib.util
    spec107 = importlib.util.spec_from_file_location("s107_t119", REPO / "tools/in_silico/scripts/107_stem_radio_shadow.py")
    s107 = importlib.util.module_from_spec(spec107)
    spec107.loader.exec_module(s107)
    for pol, want in (("TM", [0.0, 0.0]), ("TE", [0.0, 20 * math.log10(0.5)])):
        for rho in (0.13, 0.165, 0.185, 0.20):
            got = _overgrowth_layered_field_db([(0.10, 1), (0.17, 1), (0.19, 1)], rho, pol, d["frequency_Hz"], [0.0, 60.0])
            assert got == pytest.approx(want, abs=1e-9), (pol, rho)
    for r in (r for r in rows if r["homogeneous_eps"] is not None and r["dbh_m"] == i["stems_dbh_m"][-1]):
        eps, a = complex(r["homogeneous_eps"][0], -r["homogeneous_eps"][1]), r["surface_radius_m"]
        for depth in (0.005, 0.04):
            got = _overgrowth_layered_field_db([(a, eps)], a - depth, r["polarization"], d["frequency_Hz"], [0.0, i["rule_angle_deg"]])
            want = _overgrowth_embedded_homogeneous(eps, a, a - depth, r["polarization"], d["frequency_Hz"], [0.0, i["rule_angle_deg"]])
            assert got == pytest.approx(want, abs=1e-9), (r["reading"], r["polarization"], depth)
    closed_checked = 0
    for pol in ("TM", "TE"):
        sel, block = [r for r in rows if r["polarization"] == pol], d["radio_same_current"][pol]
        for k in marks:
            cell = block["deck_under_the_surface"][k]
            front = [r["front_same_current_dB_by_depth_mm"][k] for r in sel]
            drop = [r["front_same_current_dB_by_depth_mm"][k] - r["rule_angle_same_current_dB_by_depth_mm"][k] for r in sel]
            wet = [r["front_same_current_dB_by_depth_mm"][k] for r in sel if r["homogeneous_eps"] is not None]
            own = [r["front_same_current_dB_by_depth_mm"][k] for r in sel if r["homogeneous_eps"] is None]
            for key, vals in (("front_same_current_dB", front), ("rule_angle_below_front_dB", drop),
                              ("front_wet_from_the_surface_dB", wet), ("front_under_the_stem_s_own_bark_dB", own)):
                assert cell[key + "_raw"] == pytest.approx([min(vals), max(vals)], abs=1e-9), (pol, k, key)
            assert cell["rows"] == len(sel)
            assert cell["rows_beyond_the_rule_s_3dB_at_the_rule_angle"] == sum(x > i["rule_drop_dB"] for x in drop)
        # the grid's weakest front and weakest rule-angle cell — the numbers canon quotes — sit on homogeneous rows,
        # where the closed form reaches them
        deepest = block["deepest_front_over_depth"][f"{-i['axis_mm']['deck_over_surface_from']:g}"]
        for key, phi in (("front", 0.0), ("rule_angle", i["rule_angle_deg"])):
            cell = deepest[key]
            assert cell["reading"] in i["homogeneous_readings"], "the weakest cell left the homogeneous rows — the closed form no longer reaches it"
            eps = next(complex(r["homogeneous_eps"][0], -r["homogeneous_eps"][1]) for r in rows if r["reading"] == cell["reading"])
            got = _overgrowth_embedded_homogeneous(eps, cell["dbh_m"] / 2, cell["dbh_m"] / 2 - cell["at_depth_mm"] / 1e3, pol,
                                                   d["frequency_Hz"], [phi])
            assert cell["same_current_dB_raw"] == pytest.approx(float(got[0]), abs=1e-6), (pol, key)
            assert cell["same_current_dB"] == math.floor(cell["same_current_dB_raw"] * 10 + 1e-9) / 10   # a floor: DOWN
        on_grid = block["rule_on_the_grid_under_the_surface"]
        assert on_grid["cells"] == len(sel) * grid and 0 <= on_grid["cells_beyond_3dB_at_the_rule_angle"] <= on_grid["cells"]
        assert on_grid["least_crossing_3dB_deg"] == math.floor(on_grid["least_crossing_3dB_deg_raw"] * 10 + 1e-9) / 10
        # the same grid with the stems as they stand — only its bookkeeping is held here (CANNOT above)
        alt = block["stems_as_they_stand"]
        assert alt["rows"] == len(sel) and alt["cells"] == on_grid["cells"]
        assert alt["rows_that_differ"] == len(i["readings_whose_sapwood_grows_with_depth"]) * len(i["stems_dbh_m"]) > 0
        assert 0 <= alt["cells_beyond_3dB_at_the_rule_angle"] <= alt["cells"]
        assert alt["least_crossing_3dB_deg"] == math.floor(alt["least_crossing_3dB_deg_raw"] * 10 + 1e-9) / 10
        assert set(alt["by_depth_mm"]) == set(marks[1:])
        # the grid's own points: each least crossing sits on it, and the grid reaches the deepest after-life cell — and
        # ends within one step of it (a grid cut short leaves that cell's rows out of every count above, silently;
        # «at the grid's end» in the prose means this end)
        for where in (on_grid, alt):
            depth = where["least_crossing_at"]["depth_mm"]
            assert 0 <= depth <= -grid_from and abs(depth / step - round(depth / step)) < 1e-9, (pol, depth)
        deepest_cell = min(c["deck_over_surface_mm"] for c in block["after_life"].values())
        assert grid_from <= deepest_cell < grid_from + step, f"{pol}: the grid ({grid_from}) does not end at the deepest after-life cell ({deepest_cell})"
        # after the life: the state of every cell from its heights (with the tilt in the travel); which cells are a
        # result is counted, never assumed for a rate end; a closed cell's weakest front is a homogeneous row's
        decks = {"rf_deck_alt_low": heights["rf_deck_alt_low"], "rf_deck_bom_high": heights["rf_deck_bom_high"]}
        states = {end: {st: [] for st in ("deck in air", "pit", "surface over the crown")} for end in ("slow", "fast")}
        # a deck's centre is on the axis: its cells run from the flange's top and from the mid-line, never from an edge
        assert {k.split(":")[0] for k in block["after_life"]} == set(i["deck_install_references"]) == {"flange_top", "mid_seat"}
        for key, cell in block["after_life"].items():
            ref, rate, deck = key.split(":")
            v = slow if rate == "slow" else fast
            s_life = (decks[deck] - install[ref]) * cos_t - life * v
            crown_over = (heights["crown_top"] - install[ref]) * cos_t - life * v
            assert cell["deck_over_surface_mm"] == pytest.approx(s_life, abs=1e-9)
            assert cell["crown_over_surface_mm"] == pytest.approx(crown_over, abs=1e-9)
            want = "deck in air" if s_life > 0 else "pit" if crown_over > -1.0 else "surface over the crown"
            assert cell["state"].startswith(want), key
            states[rate][want].append(key)
            assert ("efficiency_2d" in cell) == (want == "deck in air"), "the near-field indicator exists for a deck in air only"
            assert ("change_as_they_stand_dB" in cell) == (s_life <= 0), "under the surface both readings of the stem are printed"
            if want == "surface over the crown":
                hom = [float(_overgrowth_embedded_homogeneous(
                    complex(r["homogeneous_eps"][0], -r["homogeneous_eps"][1]), r["surface_radius_m"],
                    r["surface_radius_m"] + s_life / 1e3, pol, d["frequency_Hz"], [0.0])[0]) for r in sel if r["homogeneous_eps"] is not None]
                assert cell["front_same_current_dB_raw"][0] == pytest.approx(min(hom), abs=1e-6), key
        assert block["after_life_states"] == {end: {st: sorted(c) for st, c in v.items()} for end, v in states.items()}
        for name, st, fields in (("after_life_closed", "surface over the crown",
                                  ("front_same_current_dB", "change_against_install_day_dB", "change_as_they_stand_dB",
                                   "rule_angle_below_front_dB")),
                                 ("after_life_deck_in_air", "deck in air",
                                  ("change_against_install_day_dB", "efficiency_2d", "install_day_efficiency_2d"))):
            cells = sorted(states["slow"][st] + states["fast"][st])
            assert block[name]["cells"] == cells
            for key in fields:
                if cells:
                    ends = [x for k in cells for x in block["after_life"][k][key + "_raw"]]
                    assert block[name][key + "_raw"] == [min(ends), max(ends)], (pol, name, key)
        # every closed cell under BOTH readings of the wood laid over the capsule, recomputed on every row by the global
        # system: as they stand, the cell's whole span; with the wood taken as sapwood, both ends sit on HOMOGENEOUS rows
        # (identical under the two readings), so the homogeneous rows alone reproduce them; and the favourable end as
        # they stand lies above every homogeneous row — a LAYERED stem, another row than the favourable end with the wood
        # taken as sapwood, so the pair of favourable ends compares two stems, not one stem under two readings
        for key in block["after_life_closed"]["cells"]:
            ref, _, deck = key.split(":")
            cell, s_day = block["after_life"][key], (decks[deck] - install[ref]) * cos_t
            change = {}
            for name in i["readings"]:
                for dbh in i["stems_dbh_m"]:
                    layers = s107.stem_layers(dbh, s107.PERMITTIVITY[name])
                    a = layers[-1][0]
                    change[name, dbh] = float(
                        _overgrowth_layered_field_db(layers, a + cell["deck_over_surface_mm"] / 1e3, pol, d["frequency_Hz"])[0]
                        - _overgrowth_layered_field_db(layers, a + s_day / 1e3, pol, d["frequency_Hz"])[0])
            hom = [v for (name, _), v in change.items() if name in i["homogeneous_readings"]]
            assert cell["change_as_they_stand_dB_raw"] == pytest.approx([min(change.values()), max(change.values())], abs=1e-6), key
            assert cell["change_against_install_day_dB_raw"] == pytest.approx([min(hom), max(hom)], abs=1e-6), \
                f"{pol} {key}: an end with the wood taken as sapwood left the homogeneous rows — the docstring's and the prose's «two stems» no longer hold"
            assert max(change.values()) > max(hom), f"{pol} {key}: the favourable end as they stand is a homogeneous row again"
            closed_checked += 1
        both = block["after_life_closed"]
        if both["cells"]:       # «the weak end the same»: under either reading it is a homogeneous row's (held per cell above)
            assert both["change_as_they_stand_dB_raw"][0] == pytest.approx(both["change_against_install_day_dB_raw"][0], abs=1e-9)
    assert closed_checked > 0, "no closed after-life cell was recomputed"
    # every range a document quotes is cached OUTWARD from its raw ends (in-silico §When Modifying #43 ⊕) — the control
    # on the GENERATOR: turned back to nearest, an end would sit inside the cells and this reds, not the doc pin
    def spans(node, path=""):
        if isinstance(node, dict):
            for key, v in node.items():
                if key.endswith("_raw") and isinstance(v, list):
                    yield f"{path}/{key[:-4]}", node[key[:-4]], v
                yield from spans(v, f"{path}/{key}")
    seen = 0
    for where, shown, raw in spans(d):
        f = 100 if where.endswith(("efficiency_2d", "plane_wave_dB_per_cm")) else 10
        assert shown == [math.floor(raw[0] * f) / f, math.ceil(raw[1] * f) / f], where
        assert shown[0] <= raw[0] <= raw[1] <= shown[1], where
        seen += 1
    assert seen > 150, "the outward-rounding control looked at almost nothing"
    # the media — every permittivity of the rows that carry one, and each attenuation from its permittivity
    beta = 2 * math.pi * d["frequency_Hz"] / 299_792_458.0
    att = {}
    for name, v in d["media"].items():
        k = beta * np.sqrt(complex(v["eps"][0], -v["eps"][1]))
        att[name] = abs(k.imag) * 20 / math.log(10) / 100
        assert v["plane_wave_dB_per_cm"] == pytest.approx(att[name], rel=1e-12)
        assert v["wavelength_in_medium_mm"] == pytest.approx(2 * math.pi / abs(k.real) * 1000, rel=1e-12)
    for r in rows:
        if r["homogeneous_eps"] is not None:
            assert any(v["eps"] == pytest.approx(r["homogeneous_eps"], abs=1e-12) for v in d["media"].values()), r["reading"]
    span = d["media_span"]
    assert span["least"] == min(att, key=att.get) and span["most"] == max(att, key=att.get)
    assert span["plane_wave_dB_per_cm_raw"] == pytest.approx([min(att.values()), max(att.values())], rel=1e-12)
    # the pit — the closed form for two parallel coaxial discs, recomputed
    def view(p, r_disc, r_pit):
        if p <= 0:
            return 1.0
        r1, r2 = r_disc / p, r_pit / p
        s = 1 + (1 + r2 * r2) / (r1 * r1)
        return 0.5 * (s - math.sqrt(s * s - 4 * (r2 / r1) ** 2))
    assert view(14.9, 14.9, 14.9) == pytest.approx(0.5 * (3 - math.sqrt(5)), abs=1e-12)   # equal discs one radius apart
    pit = d["pit"]
    assert pit["pit_radius_mm"] == i["dome_radius_mm"]
    discs = {"crown_flat": i["dome_radius_mm"] - cem["bell_radius_mm"], "dome_outline": i["dome_radius_mm"]}
    assert pit["discs_radius_mm"] == pytest.approx(discs, abs=1e-12)
    for name, r_disc in discs.items():
        b = pit["by_disc"][name]
        assert view(b["half_share_depth_mm"], r_disc, pit["pit_radius_mm"]) == pytest.approx(0.5, abs=1e-9)
        assert b["half_share_yr_after_the_crown_fast_slow"] == [round(b["half_share_depth_mm"] / fast, 1), round(b["half_share_depth_mm"] / slow, 1)]
        for k, v in b["share_by_depth_mm"].items():
            assert v == pytest.approx(view(float(k), r_disc, pit["pit_radius_mm"]), abs=1e-12)
            assert b["centre_beam_cutoff_deg_by_depth_mm"][k] == pytest.approx(math.degrees(math.atan(pit["pit_radius_mm"] / float(k))), abs=1e-9)
        for key, row in b["after_life"].items():
            ref, rate = key.split(":")
            p_life = life * (slow if rate == "slow" else fast) - (heights["crown_top"] - install[ref]) * cos_t
            assert row["pit_depth_mm"] == pytest.approx(p_life, abs=1e-9)
            if p_life > 0:
                assert row["share"] == pytest.approx(view(p_life, r_disc, pit["pit_radius_mm"]), abs=1e-12)
            else:
                assert row["share"] is None, "no pit yet — the crown is still out of the surface"
        shares = [b["after_life"][f"{ref}:fast"]["share"] * 100 for ref in install]
        assert b["share_after_life_fast_pct_raw"] == pytest.approx([min(shares), max(shares)], abs=1e-10)
    # «the outline's share is the least of any coaxial disc inside it» — the share falls with the disc's radius
    for p in (5.0, 20.0, 80.0):
        assert view(p, discs["crown_flat"], pit["pit_radius_mm"]) > view(p, discs["dome_outline"], pit["pit_radius_mm"])
    depths = [life * fast - (heights["crown_top"] - b0) * cos_t for b0 in install.values()]
    assert pit["after_life_fast"]["pit_depth_mm_raw"] == pytest.approx([min(depths), max(depths)], abs=1e-10)
    assert pit["after_life_slow_pit_depth_mm"] == pytest.approx({ref: life * slow - (heights["crown_top"] - b0) * cos_t for ref, b0 in install.items()}, abs=1e-9)
    # the allowance — how far below the flange's top the bark must start, as a flange and as a raised stack
    al, h_open, crown = d["allowance"], heights["vent_hole_lower_edge"], heights["crown_top"]
    assert al["lowest_opening"] == "vent_hole_lower_edge" and al["flange_thickness_placeholder_mm"] == flange_t
    for rate, v in (("slow", slow), ("fast", fast)):
        row, need = al["by_rate_end"][rate], life * v / cos_t - h_open      # along the axis: the travel is radial
        assert row["bark_below_flange_top_at_install_mm"] == pytest.approx(need, abs=1e-9)
        assert row["today_mm_by_reference"] == pytest.approx({ref: -b0 for ref, b0 in install.items()}, abs=1e-12)
        t_need = {"shallow_edge": need, "mid_seat": need + spread / (2 * cos_t), "deep_edge": need + spread / cos_t}
        assert row["as_flange_thickness_mm"] == pytest.approx(t_need, abs=1e-9)
        lifts = {ref: max(0.0, need + b0) for ref, b0 in install.items()}
        assert row["raised_stack_lift_mm_by_reference"] == pytest.approx(lifts, abs=1e-9)
        fl, st = row["flange_route_crown_height_ratio"], row["raised_stack_crown_height_ratio"]
        assert fl["about_the_rim"] == 1.0, "a thicker flange leaves the crown's height over the rim as it is"
        assert fl["about_the_underside"] == pytest.approx({ref: (t + crown) / (flange_t + crown) for ref, t in t_need.items()}, abs=1e-12)
        assert st["about_the_rim"] == pytest.approx({ref: (crown + x) / crown for ref, x in lifts.items()}, abs=1e-12)
        assert st["about_the_underside"] == pytest.approx({ref: (flange_t + crown + x) / (flange_t + crown) for ref, x in lifts.items()}, abs=1e-12)
        for ref in t_need:      # «at one rate end the two routes add the same height»
            if lifts[ref] > 0:
                assert st["about_the_underside"][ref] == pytest.approx(fl["about_the_underside"][ref], abs=1e-12), (rate, ref)
    rs = al["raised_stack"]
    lift, keep = max(0.0, life * fast / cos_t - h_open), life * fast / cos_t
    assert rs["lift_mm"] == pytest.approx(lift, abs=1e-9) and rs["lift_keeping_the_install_day_standoff_mm"] == pytest.approx(keep, abs=1e-9)
    assert rs["crown_height_ratio_about_the_rim_keeping_the_install_day_standoff"] == pytest.approx((crown + keep) / crown, abs=1e-12)
    for deck in ("rf_deck_alt_low", "rf_deck_bom_high"):
        v = rs["by_deck"][deck]
        assert v["standoff_install_day_mm"] == pytest.approx((heights[deck] + lift) * cos_t, abs=1e-9)
        assert v["standoff_after_life_mm"] == pytest.approx((heights[deck] + lift) * cos_t - life * fast, abs=1e-9) and v["standoff_after_life_mm"] > 0
        for pol in ("TM", "TE"):
            assert 0 <= v[pol]["rows_with_crossing_under_the_rule"] <= v[pol]["rows"] == len(i["readings"]) * len(i["stems_dbh_m"])
    # controls recorded under their tolerances, and the control that is the point of the script ran on something
    c, tol = d["controls"], d["tolerances"]
    for key, t in (("direct_max_rel", "direct"), ("surface_max_rel", "surface"), ("free_space_max", "free_space"),
                   ("trunc_max_dF", "truncation"), ("cache107_max_dB", "cache_107_dB"), ("cache107_max_eff", "cache_107_efficiency")):
        assert c[key] <= tol[t], key
    assert c["direct_positions_per_row"] > 0
    n_rows = len(i["readings"]) * len(i["stems_dbh_m"])
    assert c["direct_rows"] == 2 * n_rows + 2 * len(i["readings_whose_sapwood_grows_with_depth"]) * len(i["stems_dbh_m"]), \
        "the direct-problem control skipped rows it prints (the stems as they stand included)"
    # the slow end against the deck's two references — one point of the axis — as closed forms of the same inputs (the
    # script's runtime control holds the mid-line form to its cell at the design point)
    sr, hi = d["slow_end_deck_references"], heights["rf_deck_bom_high"]
    refs = [install[ref] for ref in i["deck_install_references"]]
    lim = install["mid_seat"] - install["deep_edge"]

    def hi_from_mid_line(theta):
        return (hi - (bark78["flange_diameter_mm"] / 2 * math.tan(theta) - flange_t)) * math.cos(theta) - life * slow
    assert sr["deck"] == "rf_deck_bom_high" and sr["rate_end"] == "slow"
    assert sr["references_apart_on_the_axis_mm"] == pytest.approx(max(refs) - min(refs), abs=1e-12)
    assert sr["deck_in_air_while_the_axis_bark_stands_below_mm"] == pytest.approx(hi - life * slow / cos_t, abs=1e-12)
    assert sr["axis_bark_at_canon_limit_on_the_deep_edge_mm"] == pytest.approx(lim, abs=1e-12)
    assert sr["deck_over_surface_after_life_at_that_limit_mm"] == pytest.approx((hi - lim) * cos_t - life * slow, abs=1e-12)
    assert (sr["deck_over_surface_after_life_at_that_limit_mm"] > 0) == (lim < sr["deck_in_air_while_the_axis_bark_stands_below_mm"])
    assert sr["deck_over_surface_after_life_from_the_mid_line_at_0_deg_mm"] == pytest.approx(hi_from_mid_line(0.0), abs=1e-12)
    assert hi_from_mid_line(math.radians(i["tilt_deg"])) == pytest.approx(
        d["radio_same_current"]["TM"]["after_life"]["mid_seat:slow:rf_deck_bom_high"]["deck_over_surface_mm"], abs=1e-9)
    th = sr["deck_in_air_from_the_mid_line_below_tilt_deg_raw"]
    if th is None:
        assert not hi_from_mid_line(0.0) > 0 > hi_from_mid_line(math.radians(i["tilt_deg"]))
    else:
        assert 0 < th < i["tilt_deg"] and abs(hi_from_mid_line(math.radians(th))) < 1e-9
        assert sr["deck_in_air_from_the_mid_line_below_tilt_deg"] == math.floor(th * 10 + 1e-9) / 10   # «in air while below»: DOWN
    # the verdict's sentences, recomposed from the fields that carry them (in-silico §When Modifying #5)
    def up(x, nd=2):
        return math.ceil(x * 10 ** nd - 1e-9) / 10 ** nd
    tm = d["radio_same_current"]["TM"]
    vent = m["clock"]["vent_hole_lower_edge"]["by_install_reference"]
    head, mid = vent["flange_top"]["yr_fast_slow"], vent["mid_seat"]["yr_fast_slow"]
    crown_yr = m["clock"]["crown_top"]["by_install_reference"]["flange_top"]["yr_fast_slow"]
    deep = tm["deepest_front_over_depth"][f"{-i['axis_mm']['deck_over_surface_from']:g}"]["front"]
    st, grid, alt = tm["after_life_states"], tm["rule_on_the_grid_under_the_surface"], tm["stems_as_they_stand"]
    all_fast = all(v["fast"] for k in m["order_low_to_high"][1:] for v in m["reached_inside_life"][k].values())
    slow_need, fast_need = al["by_rate_end"]["slow"], al["by_rate_end"]["fast"]
    t_slow = slow_need["as_flange_thickness_mm"]
    closed_only_fast = (bool(st["fast"]["surface over the crown"]) and not st["fast"]["pit"] and not st["fast"]["deck in air"]
                        and not st["slow"]["surface over the crown"])
    assert closed_only_fast, "the verdict's «at the fast end only» sentence — and canon's — no longer holds"
    change, alt_change = tm["after_life_closed"]["change_against_install_day_dB"], tm["after_life_closed"]["change_as_they_stand_dB"]
    slow_txt = (f"every one of the {len(st['slow']['pit'])} cells is a pit — no state of the model" if not st["slow"]["deck in air"]
                else f"still in air on {len(st['slow']['deck in air'])} of the cells and in a pit — no state of the model — on {len(st['slow']['pit'])}")
    if not st["slow"]["deck in air"] and sr["deck_over_surface_after_life_at_that_limit_mm"] > 0 and th is not None:
        slow_txt += (f", on references {sr['references_apart_on_the_axis_mm']:.2f} mm apart on the axis at the {flange_t:g} mm "
                     f"placeholder and the {i['tilt_deg']:g}° point: with canon's limit kept on the deep edge the BOM's high row "
                     f"stays {math.floor(sr['deck_over_surface_after_life_at_that_limit_mm'] * 100 + 1e-9) / 100:.2f} mm in air, "
                     f"and so it does from the mid-line below {sr['deck_in_air_from_the_mid_line_below_tilt_deg']:.1f}°")
    for phrase in (
            f"its lower edge at {h_open:.2f} mm — {head[0]} ⊥ {head[1]} years at the fast ⊥ slow end from a surface at the "
            f"flange's top and {mid[0]} ⊥ {mid[1]} from the seat's mid-line",
            f"the last at {crown:.1f} mm ({crown_yr[0]} ⊥ {crown_yr[1]} years)",
            ("Every mark above the rim is passed inside the life at the fast end on every install reference." if all_fast
             else "Not every mark above the rim is passed inside the life at the fast end."),
            f"only while the rate stays below {lo['outlives_life_below_mm_per_yr_on_every_reference']} mm/yr",
            f"has moved by {change[0]} … {change[1]} dB against the install day with E along the stem "
            f"({alt_change[0]} … {alt_change[1]} dB with the stems as they stand); at the slow end {slow_txt}.",
            f"is {deep['same_current_dB']} dB against the free front lobe ({deep['reading']}, DBH {deep['dbh_m'] * 100:g} cm, {deep['at_depth_mm']:g} mm)",
            f"fails on {grid['cells_beyond_3dB_at_the_rule_angle']} of {grid['cells']} cells with the wood laid over the capsule "
            f"taken as sapwood and on {alt['cells_beyond_3dB_at_the_rule_angle']} of {alt['cells']} with the stems as they stand",
            f"to a depth of {pit['by_disc']['crown_flat']['half_share_depth_mm']:.2f} mm",
            f"must stand at least {up(slow_need['bark_below_flange_top_at_install_mm']):.2f} mm below the flange's top",
            f"a flange at least {up(t_slow['shallow_edge']):.2f} ⊥ {up(t_slow['mid_seat']):.2f} ⊥ {up(t_slow['deep_edge']):.2f} mm thick",
            f"today's {flange_t:g} mm placeholder; at the fast end it is at least {up(fast_need['bark_below_flange_top_at_install_mm']):.2f} mm."):
        assert phrase in d["verdict"], phrase



def test_thin_rod_dendrometer_support_is_self_consistent():
    """130 (HW.54 · DOC-T.131, the thin support's count) — the cache's derived fields against the fields they derive from,
    its inputs against 114's cache and lib, its anchor block against 114's CURRENT cache, its headline against the
    fields, and the verdict against the headline WITH the convention words each figure belongs to.

    CAN catch: an in-wood A, window, air proxy, above-bark term, total, allowed mismatch or drift off its formula · a
    crossing printed under the wrong convention or past the axis · convention B on the wrong dead bark · a fixed-clamp drift
    that is not |α_w − α_s|·rate · inputs (rate, life travel, h_c, dead bark) that drifted from 114 or lib · an anchor block
    off 114's cache · a headline figure off the fields · a verdict figure detached from its convention word.
    CANNOT catch: a wrong α_w or α_rod (shared by every field); the verdict's prose between the pinned figures.
    """
    import importlib.util as ilu
    spec = ilu.spec_from_file_location("lc130", REPO / "tools/in_silico/lib/constants.py")
    lc = ilu.module_from_spec(spec)
    spec.loader.exec_module(lc)
    d = json.loads((CACHE / "mechanical/thin_rod_dendrometer_support.json").read_text())
    z114 = json.loads((CACHE / "mechanical/dendrometer_support_budget.json").read_text())
    inp, h = d["inputs"], d["headline"]
    aw, frame, axis, tie = (inp["alpha_xylem_green_ppm_K"], inp["frame_sensitivity_um_per_K"], inp["axis_mm"],
                            inp["install_tie_mm"])
    assert aw == z114["inputs"]["alpha_xylem_green_ppm_K"] and frame == z114["inputs"]["frame_sensitivity_um_per_K"]
    assert inp["radial_rate_mm_per_yr"] == z114["inputs"]["radial_rate_mm_per_yr"]
    assert inp["life_travel_mm"] == pytest.approx([r * inp["life_yr"] for r in inp["radial_rate_mm_per_yr"]])
    for dbh in (lc.DBH_MIN_CM, lc.DBH_MAX_CM):
        ridge = lc.BARK_SINGLE_RIDGE_MM_BY_DBH_CM[int(dbh)]
        assert inp["dead_bark_mm_by_dbh"][f"dbh{int(dbh)}"] == pytest.approx(
            [ridge[0] - lc.LIVE_PHLOEM_MM_THIN_END, ridge[1] - lc.LIVE_PHLOEM_MM_THICK_END_READING])
    hc = inp["h_c_named_mm"]
    lo = min(v[0] for v in inp["dead_bark_mm_by_dbh"].values())
    hi = max(v[1] for v in inp["dead_bark_mm_by_dbh"].values())
    assert hc == pytest.approx({"install_min": lo, "install_max": hi,
                                "install_min_plus_life_travel_slow": lo + inp["life_travel_mm"][0],
                                "install_max_plus_life_travel_fast": hi + inp["life_travel_mm"][1]})
    zt = z114["inputs"]["dead_bark_under_flange_78_probe_proxy_mm"]

    def on_axis(z):
        return "beyond the axis" if z > axis else pytest.approx(z, abs=0.006)

    for mat, r in d["rods"].items():
        da = aw - r["alpha_ppm_K"]
        z_star = frame / (abs(da) * 1e-3)
        assert r["alpha_w_minus_alpha_rod_ppm_K"] == pytest.approx(da, abs=6e-4), mat
        assert r["sign"].startswith("negative" if da < 0 else "positive"), mat
        assert ("Parker" in r["sign"]) == (mat in ("SS302", "steel_mild")), mat
        cr = r["crossing_below_live_bark_mm"]
        assert cr["A_scale_matched_to_rod"] == on_axis(z_star), mat
        for side, t in zt.items():
            assert cr["B_for_comparison_with_114_anchor_on_its_dead_bark"][side] == on_axis(z_star - t), (mat, side)
        for hn in ("install_min", "install_max"):
            zb = z_star - hc[hn]
            want = "over the frames at any tie" if zb < 0 else on_axis(zb)
            assert cr["B_scale_matched_to_wood_on_the_rods_own_dead_bark"][hn] == want, (mat, hn)
        for z, cell in r["depths"].items():
            a = da * float(z) * 1e-3
            assert cell["A_in_wood_um_per_K"] == pytest.approx(a, abs=6e-5), (mat, z)
            assert cell["x_frames"] == pytest.approx(abs(a) / frame, abs=6e-4), (mat, z)
            assert cell["under_frames"] == (abs(a) < frame), (mat, z)
            half = frame / (float(z) * 1e-3)
            assert cell["alpha_w_window_ppm_K"] == pytest.approx([r["alpha_ppm_K"] - half, r["alpha_ppm_K"] + half], abs=0.006)
            for k, dt in inp["air_proxy_spans_K"].items():
                assert cell["air_proxy_um"][k] == pytest.approx(abs(cell["A_in_wood_um_per_K"]) * dt, abs=0.006), (mat, z, k)
        a30 = da * tie * 1e-3
        p95 = inp["air_proxy_spans_K"]["diurnal_growing_p95"]
        for sname, a_s in inp["scale_alphas_ppm_K"].items():
            for hname, hcv in hc.items():
                c = r["above_bark_at_install_tie_30mm"][sname][hname]
                ab = (a_s - r["alpha_ppm_K"]) * hcv * 1e-3
                assert c["above_bark_um_per_K"] == pytest.approx(ab, abs=6e-4), (mat, sname, hname)
                assert c["total_at_install_tie_um_per_K"] == pytest.approx(a30 + ab, abs=6e-4), (mat, sname, hname)
                assert c["x_frames"] == pytest.approx(abs(a30 + ab) / frame, abs=3e-3), (mat, sname, hname)
                assert c["total_air_proxy_um_p95"] == pytest.approx(abs(a30 + ab) * p95, abs=0.02), (mat, sname, hname)
        for hname, hcv in hc.items():
            assert r["scale_mismatch_allowed_ppm_K_at_install_tie"][hname] == pytest.approx(
                (frame - abs(a30)) / (hcv * 1e-3), abs=0.006), (mat, hname)
        ldA = r["life_drift"]["scale_matched_to_rod_or_clamp_keeping_h_c"]
        fixed = r["life_drift"]["fixed_clamp_um_per_K_per_year_at_rate_ends_by_scale"]
        for i, rate in enumerate(inp["radial_rate_mm_per_yr"]):
            assert ldA["um_per_K_per_year_at_rate_ends"][i] == pytest.approx(abs(da) * rate * 1e-3, abs=6e-5), mat
            yrs = "beyond the axis" if z_star > axis else pytest.approx(max(0.0, (z_star - tie) / rate), abs=0.06)
            assert ldA["years_from_the_chosen_30mm_tie_to_crossing_at_rate_ends"][i] == yrs, (mat, rate)
            for sname, a_s in inp["scale_alphas_ppm_K"].items():
                assert fixed[sname][i] == pytest.approx(abs(aw - a_s) * rate * 1e-3, abs=6e-5), (mat, sname)
        assert fixed["matched_to_wood"] == [0.0, 0.0], mat
    an = d["anchor_114"]
    assert an["frames_crossing_from_seat_mm"] == {k: r["frames_crossing_depth_mm"] for k, r in z114["support"].items()}
    assert an["crossing_below_live_bark_mm"] == {k: r["crossing_minus_live_bark_depth_mm"] for k, r in z114["support"].items()}
    assert an["x_frames_at_deepest_named_tie"] == {
        k: max(r["points"].values(), key=lambda p: p["z_f_mm"])["x_frames"] for k, r in z114["support"].items()}
    for k, r in z114["support"].items():
        deep = max(p["z_f_mm"] for p in r["points"].values())
        segs = [(aw - al) * (min(b, deep) - a) for a, b, al in r["sections_mm_alpha_ppm_K"] if min(b, deep) > a]
        peek = [(aw - al) * (min(b, deep) - a) for a, b, al in r["sections_mm_alpha_ppm_K"]
                if min(b, deep) > a and al == z114["inputs"]["alpha_peek_ppm_K"]]
        assert an["peek_share_of_deepest_tie_term"][k] == pytest.approx(sum(peek) / sum(segs), abs=6e-4), k
    bb = d["bark_bearing"]
    assert bb["anchor_114_premise_b_fraction_lost_air_dry_bark"] == z114["bark_bearing"]["fraction_lost_U_at_air_dry_bark_readings"]
    assert bb["anchor_114_premise_b_fraction_lost_rigid_bark"] == z114["bark_bearing"]["fraction_lost_U_rigid_bark"]
    # the headline against the fields (each figure rounded once in the script, so a tolerance, not an equality)
    rods = d["rods"]
    ti = [m for m in rods if m.startswith(("Ti", "CP-Ti", "beta-Ti"))]
    for m in ti:
        assert rods[m]["crossing_below_live_bark_mm"]["A_scale_matched_to_rod"] == "beyond the axis"
        assert all(v == "beyond the axis" for v in rods[m]["crossing_below_live_bark_mm"]["B_scale_matched_to_wood_on_the_rods_own_dead_bark"].values())
        assert all(v == "beyond the axis" for v in rods[m]["life_drift"]["scale_matched_to_rod_or_clamp_keeping_h_c"]["years_from_the_chosen_30mm_tie_to_crossing_at_rate_ends"])
    assert h["ti_in_wood_max_um_per_K_at_100mm"] == pytest.approx(max(abs(rods[m]["depths"]["100"]["A_in_wood_um_per_K"]) for m in ti), abs=6e-4)
    w = [max(rods[m]["depths"]["100"]["alpha_w_window_ppm_K"][0] for m in ti), min(rods[m]["depths"]["100"]["alpha_w_window_ppm_K"][1] for m in ti)]
    assert h["ti_alpha_w_window_intersection_at_100mm_ppm_K"] == pytest.approx(w, abs=0.06)
    assert h["anchor_x_frames_at_deepest_named_tie"] == [min(an["x_frames_at_deepest_named_tie"].values()), max(an["x_frames_at_deepest_named_tie"].values())]
    ps = an["peek_share_of_deepest_tie_term"].values()
    assert h["anchor_peek_share_pct"] == [round(100 * min(ps)), round(100 * max(ps))]
    life = "install_max_plus_life_travel_fast"
    assert h["ti_scale_mismatch_allowed_ppm_K_install"] == pytest.approx(
        [min(rods[m]["scale_mismatch_allowed_ppm_K_at_install_tie"]["install_max"] for m in ti),
         min(rods[m]["scale_mismatch_allowed_ppm_K_at_install_tie"]["install_min"] for m in ti)], abs=0.06)
    assert h["ta_in_wood_um_per_K_at_100mm"] == pytest.approx(rods["Ta"]["depths"]["100"]["A_in_wood_um_per_K"], abs=6e-4)
    assert h["ti_drift_A_max_um_per_K_per_year"] == pytest.approx(max(
        rods[m]["life_drift"]["scale_matched_to_rod_or_clamp_keeping_h_c"]["um_per_K_per_year_at_rate_ends"][1] for m in ti), abs=6e-5)
    assert h["unfrozen_days_share_114"] == round(z114["temperature"]["unfrozen_days_share"], 2)
    for k, pr in (("anchor_crossing_below_live_bark_a", "flange_on_bark:bonded"), ("anchor_crossing_below_live_bark_b", "zone3_fit:bonded")):
        for side, txt in zip(("thin_contact_78", "thick_side_78"), h[k], strict=True):
            x = an["crossing_below_live_bark_mm"][pr][side]
            assert txt == ("≈ 0" if abs(x) < 0.01 else f"{x:.1f}"), (k, side)
    assert h["ti_scale_mismatch_allowed_ppm_K_life"] == pytest.approx(min(rods[m]["scale_mismatch_allowed_ppm_K_at_install_tie"][life] for m in ti), abs=0.06)
    ss_cells = [rods[m]["above_bark_at_install_tie_30mm"]["SS302"] for m in ti]
    assert h["ti_ss302_scale_above_bark_um_per_K_install"] == pytest.approx(
        [min(abs(c["install_min"]["above_bark_um_per_K"]) for c in ss_cells), max(abs(c["install_max"]["above_bark_um_per_K"]) for c in ss_cells)], abs=6e-4)
    assert h["ti_ss302_scale_above_bark_um_per_K_life_max"] == pytest.approx(max(abs(c[life]["above_bark_um_per_K"]) for c in ss_cells), abs=6e-4)
    ss = rods["SS302"]["crossing_below_live_bark_mm"]
    assert h["ss302_crossing_A_mm"] == round(ss["A_scale_matched_to_rod"])
    assert h["ss302_crossing_B_own_bark_dbh_min_thin_mm"] == round(ss["B_scale_matched_to_wood_on_the_rods_own_dead_bark"]["install_min"])
    assert ss["B_scale_matched_to_wood_on_the_rods_own_dead_bark"]["install_max"] == "over the frames at any tie"
    assert h["ss302_window_at_30mm_ppm_K"] == rods["SS302"]["depths"]["30"]["alpha_w_window_ppm_K"]
    assert h["mild_steel_crossing_A_mm"] == round(rods["steel_mild"]["crossing_below_live_bark_mm"]["A_scale_matched_to_rod"])
    b114 = ss["B_for_comparison_with_114_anchor_on_its_dead_bark"]
    assert h["ss302_crossing_B_114_dead_bark_mm"] == [round(b114["thin_contact_78"]), round(b114["thick_side_78"])]
    # the verdict against the headline, each figure with the convention words it belongs to
    v = d["verdict"]
    for phrase in (
        "(convention A — the scale of the rod's alloy",
        f"on that one reading a titanium-alloy rod's term stays at or under {h['ti_in_wood_max_um_per_K_at_100mm']} µm/K over the install-day axis",
        f"does not cross the frames' 0.3 µm/K as long as α_w lies within {h['ti_alpha_w_window_intersection_at_100mm_ppm_K'][0]}–{h['ti_alpha_w_window_intersection_at_100mm_ppm_K'][1]} ppm/K",
        f"×{h['anchor_x_frames_at_deepest_named_tie'][0]}–×{h['anchor_x_frames_at_deepest_named_tie'][1]} the frames at its deepest named tie",
        f"carrying {h['anchor_peek_share_pct'][0]}–{h['anchor_peek_share_pct'][1]} %",
        f"within {h['ti_scale_mismatch_allowed_ppm_K_life']} ppm/K at {hc[life]:g} mm (a fixed clamp",
        f"a stainless-302 scale on a titanium rod costs {h['ti_ss302_scale_above_bark_um_per_K_install'][0]}–{h['ti_ss302_scale_above_bark_um_per_K_install'][1]} µm/K",
        f"up to {h['ti_ss302_scale_above_bark_um_per_K_life_max']} at {hc[life]:g} mm",
        f"under convention A it reaches the frames near {h['ss302_crossing_A_mm']} mm",
        f"under convention B (the scale matched to the wood, the clamp at the dead bark's surface) near {h['ss302_crossing_B_own_bark_dbh_min_thin_mm']} mm on the thinnest bark",
        "over the frames at any tie on the thickest",
        f"mild steel under A near {h['mild_steel_crossing_A_mm']} mm",
        "with a fixed clamp it is |α_w − α_s|·rate — zero for a wood-matched scale",
        f"(B, 114's dead bark under the flange): stainless crosses near {h['ss302_crossing_B_114_dead_bark_mm'][0]} / {h['ss302_crossing_B_114_dead_bark_mm'][1]} mm",
        "so no rod-vs-anchor bearing comparison",
        "includes their own in-wood rod loop",
    ):
        assert phrase in v, phrase


def test_z_stack_residual_rule_and_ratified_rung():
    """`52`'s residual rule and its ratified rung, held without `104` (cut by Б2, `01_03 §4` ⊕ «Б2 — застосування»).

    These asserts lived inside `104`'s invariants test but read only `52` and `90`, so they outlive it: `52` CARRIES its
    residual ⌈µm⌉ with the raw RSS beside it (⚖️ founder 2026-11-08, 00_07 HW.43; 02_02 §3.5), its members combine as an
    RSS, and its L3 rung is the ratified minimal mitigation (⚖️ 2026-10-21).

    CAN catch: the helper sliding back to nearest (0.1111 is where the two rules part); a cached escalation row that
    disagrees with the helper applied to its own raw (a stale cache); `90`'s input residuals drifting off `52`'s members
    by the closed form; the ratified rung's label moving in `52`'s cache. CANNOT catch: a writer that bypasses the helper
    with round(x, 3) on today's rows (nearest and ceiling coincide on all three); whether L3 should stay the pick once the
    capsule mount is submitted (a verdict, not a number).
    """
    import importlib.util

    spec = importlib.util.spec_from_file_location("s52_rule", REPO / "tools/in_silico/scripts/52_z_stack_tolerance.py")
    s52 = importlib.util.module_from_spec(spec)
    sys.modules["s52_rule"] = s52
    spec.loader.exec_module(s52)

    def c3(x):
        return math.ceil(round(x * 1000, 9)) / 1000
    z52 = json.loads((MECHANICAL / "z_stack_tolerance.json").read_text(encoding="utf-8"))
    res90 = json.loads((MECHANICAL / "pogo_thermal_gap.json").read_text(encoding="utf-8"))["inputs"]["mitigation_residual_mm_52"]
    cnc, half_step = s52.TOL_PZ["CNC_radome"], s52.SPACER_STEP / 2
    assert s52.carried_um(0.1111) == 0.112 and s52.carried_um(0.112) == 0.112
    for m in z52["mitigation_escalation"]:
        assert m["residual_pz"] == s52.carried_um(m["residual_pz_raw"]), m["label"]
    assert c3(math.hypot(cnc, half_step)) == res90["L1 spacer only"]
    assert c3(math.hypot(cnc / 2, half_step)) == res90["L2 spacer + bayonet hard-stop"]
    l3 = f"L3 spacer {s52.SPACER_STEP_FINE:g} mm + bayonet hard-stop"
    assert c3(math.hypot(cnc / 2, s52.SPACER_STEP_FINE / 2)) == res90[l3]
    assert z52["minimal_mitigation_ratified"]["label"] == l3
