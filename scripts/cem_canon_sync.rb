#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# CEM↔canon geometry drift guard (HW.33 anchor-geometry audit; sibling of DocsLinter.anchor_dimension_drift).
# HARD gate, wired into docs.yml (promoted from advisory once green). Pure Ruby stdlib (json) — no .NET,
# no conda → CI-safe.
#
# The shipped `tools/cad/cem/*.json` geometry numbers are a MIRROR of their canon owner (01_04/02_02 — plus, since 2026-09-30, three outbound protocol carriers of the sleeve geometry, see P_UA/P_EN/P_RFQ below);
# this guard pins each against its canon anchor, CONTEXT-ANCHORED (regex on the surrounding label, never a
# bare number) — the Ruby sibling of the §01b `test_doc_cache_sync.py`.
#
# Why it exists (what already bit, §01a vilize 2026-07-14):
#   • the C# golden xUnit validates the C#-record DEFAULTS, not the shipped json (RadomeTests parses a
#     minimal {kind,name}) — that half is STRUCTURAL and still true: a shipped json can drift with the
#     xUnit staying green. ⚠️ Its illustration is HISTORICAL and must not be read as a live finding:
#     MechanicalLockTests.MkCem once pinned the OFF-SPEC groove 0.8×0.6 against the shipped DIN-471
#     1.1×0.25, and THIS COMMIT (c52b03b7) repaired it — the test now pins 1.1/0.25, as canon
#     01_01 §4.3 did. Re-measured 2026-09-09 (HW.45): the motive died, the ground did not (00_08 §5).
#   • the same axis has a THIRD home this guard does NOT reach: where a manifest omits a field, the
#     EFFECTIVE geometry is the C#-record default in Cem.cs, bound to canon by nothing. Measured
#     2026-09-09: 14 such fields, all in the assembly-level manifests, and the sharpest are the ones
#     that cross machine halves — o_ring_gap_mm 1.424f was DERIVED from in-silico script 52
#     (ORING_CS 1.78 × 0.80; the field left the record with branch (а), 2026-09-14),
#     rf_clearance_min_mm 12f mirrors 02_01 §5.3, and zone1_insertion_mm 30
#     carries no provenance comment at all.
#     🔴 «All correct today» stood here as the GROUND of the refusal and FELL 2026-09-11 on that very
#     example: 02_01 §5.3 requires ≥ 8 mm (10–15 desirable, λ/40 = 8.6, HFSS mandatory below 10), and
#     its only 12 is the OUTCOME of a proposed two-deck board stack. So rf_clearance_min_mm mirrors a
#     design POINT as a floor, and the true set was never empty — the 2026-09-09 audit checked each
#     field's ADDRESS (does §5.3 exist and speak about this) and never its CLAUSE (does §5.3 require
#     this number). The same miss is why the in-silico half carries the identical 12.
#     ⛔ The REFUSAL still stands and is NOT overturned here — it is ⚖️ founder-ratified (00_07 §🗄️
#     HW.45), and one wrong field is an instance to fix, not a class to gate (00_08 §5: when the
#     measurement shrinks a «class» to one or two instances, treat the instances). Do not rebuild the
#     pin on this note alone. What DID change is the price: it is no longer «a hypothetical future
#     copy reds nothing» but «a live one already did», so the carriers (picogk + in-silico skills,
#     both patched 2026-09-11) are now load-bearing rather than precautionary, and re-opening the
#     verdict is founder's call — the measurement lives in 02_01 §5.3 (the 2026-09-11 limitation note).
#   • DocsLinter.anchor_dimension_drift only catches prose RANGES (20-30 flange / 40-60 Zone-2), never a
#     cem value.  • bell_radius_mm=5.0 had NO assert anywhere.
# So a shipped cem number could drift from canon with zero gate. This closes that.
#
# Modes: :eq  cem == canon stated value (± tol)  ·  :ge  cem >= canon minimum (for "≥ N" constraints).

require "json"

REPO = File.expand_path("..", __dir__)
CEM_DIR = File.join(REPO, "tools/cad/cem")

def load_cem(file) = JSON.parse(File.read(File.join(CEM_DIR, file)))
def load_canon(file) = File.read(File.join(REPO, "docs", file))
def dig_num(hash, path) = path.split(".").reduce(hash) { |acc, k| acc.fetch(k) }.to_f

C4 = "01_04_CODIT_and_Xylemointegration.md"
C22 = "02_02_Blind_Mate_Pogo_Pin_Interface.md"
# ── docs/protocols/** carriers that QUOTE a manifest and LEAVE THE REPO (00_07 HW.26, 2026-09-30) ──
# The FEA/Prony calibration case (UA + EN twins — Додаток 3 of the request to the FEA contractor) and the
# PEEK-CNC RFQ restate the Zone-2 sleeve geometry in prose a contractor EXECUTES. Their only guard was a
# «⚠️ звірити перед відправкою» line in the document head — a human-executed check that fires once, on
# dispatch day (00_08 §4: executed artefacts first). Same pin as the canon rows: context-anchored regex on
# the sentence, the manifest is the value's home. The OD Ø15 is DERIVED (bore + 2·wall) — pinned through a
# Proc, so the row still reads ONE manifest and cannot drift from the two fields it is made of.
# ⛔ NOT pinned here, by ⚖️ founder 2026-11-07 (00_07 HW.26, on recommendation): the BRIEF's own letter
# regions (§9 UA / §10 EN of docs/protocols/outreach/lock_fea_prony_brief.md — shank, teeth, bore, wall).
# The pin (the tracker leg named it P_BRIEF) was a leg «build it once the text stops moving»; the text stopped by being SENT that day, and a
# sent region is a snapshot of what left — a pin on it would red on every legitimate canon move. Price: a
# reminder or a second version goes out on the day-of-send check alone (the brief's §9 checklist). Weakest
# link: a second version (if the contractor asks for one) is new text the pin would not have seen until
# built anyway. Do not rebuild it on this note — re-opening is founder's call.
P_UA = "protocols/anchor/fea_aging/calibration_case_ua.md"
P_EN = "protocols/anchor/fea_aging/calibration_case_en.md"
P_RFQ = "protocols/procurement/anchor_sleeve_peek_cnc_rfq.md"
SLEEVE_OD = ->(cem) { cem.fetch("bore_diameter_mm").to_f + 2.0 * cem.fetch("wall_thickness_mm").to_f }

# [label, cem-file, json-path, canon-doc, /regex ONE capture/, mode, tol, (scale = 1)]
# `scale` multiplies the CEM value before the comparison — the gland squeeze is a FRACTION in the manifest and a
# PERCENT in canon prose, and neither home should have to spell the other's unit.
CHECKS = [
  # ── §5.5-A anti-overgrowth bell (≥ constraints — the bell_radius that had NO assert) ──
  [ "radome bell-rise ≥ (§5.5)", "radome.json", "bell_rise_mm",
   C4, /Виступ ≥ (\d+) мм/, :ge, 0.0 ],
  [ "radome bell-radius ≥ (§5.5)", "radome.json", "bell_radius_mm",
   C4, /Радіус заокруглення ≥ (\d+) мм/, :ge, 0.0 ],
  # ── 02_02 §3.2 O-ring gland (branch (а), applied 2026-09-14): the cord and the ratified squeeze the flange
  #    groove is DERIVED from. Pinned on the flange (it cuts the groove); the radome's copy is pinned equal to it
  #    by xUnit (RadomeTests), so one canon anchor covers both halves. The gland FILL joined 2026-09-19: until
  #    ⚖️ 2026-09-17 it was deliberately NOT pinned, because canon carried no number of its own and would only
  #    have quoted the manifest back; the verdict gave canon the number, and with it the reason for the pin. ──
  [ "O-ring cord CS (§3.2)", "cathode_flange.json", "o_ring.cs_mm",
   C22, /Переріз \(CS\) \| \*\*([\d.]+) мм\*\*/, :eq, 0.001 ],
  [ "O-ring ratified squeeze nominal (§3.2 mirror of §3.5)", "cathode_flange.json", "o_ring.squeeze",
   C22, /Ступінь стиснення \| [^|]*номінал \*\*([\d.]+) %\*\*/, :eq, 0.01, 100.0 ],
  [ "O-ring ratified gland fill (§3.2)", "cathode_flange.json", "o_ring.gland_fill",
   C22, /заповнення \*\*([\d.]+) %\*\* — ⚖️ РАТИФІКОВАНО/, :eq, 0.01, 100.0 ],
  # ── Zone-2 sleeve in the outbound protocol carriers (see P_UA / P_EN / P_RFQ above) ──
  [ "calib-case UA: shaft Ø", "zone2_sleeve.json", "bore_diameter_mm",
   P_UA, /титановий вал діаметром (\d+) мм/, :eq, 0.001 ],
  [ "calib-case UA: sleeve wall", "zone2_sleeve.json", "wall_thickness_mm",
   P_UA, /зі стінкою (\d+) мм/, :eq, 0.001 ],
  [ "calib-case UA: sleeve length", "zone2_sleeve.json", "length_mm",
   P_UA, /Довжина втулки — (\d+) мм/, :eq, 0.001 ],
  [ "calib-case UA: sleeve OD (derived bore + 2·wall)", "zone2_sleeve.json", SLEEVE_OD,
   P_UA, /зовнішній діаметр — (\d+) мм/, :eq, 0.001 ],
  [ "calib-case EN: shaft Ø", "zone2_sleeve.json", "bore_diameter_mm",
   P_EN, /shaft (\d+) mm in diameter/, :eq, 0.001 ],
  [ "calib-case EN: sleeve wall", "zone2_sleeve.json", "wall_thickness_mm",
   P_EN, /sleeve with a (\d+) mm wall/, :eq, 0.001 ],
  [ "calib-case EN: sleeve length", "zone2_sleeve.json", "length_mm",
   P_EN, /The sleeve is (\d+) mm long/, :eq, 0.001 ],
  [ "calib-case EN: sleeve OD (derived bore + 2·wall)", "zone2_sleeve.json", SLEEVE_OD,
   P_EN, /the outer diameter is (\d+) mm/, :eq, 0.001 ],
  [ "PEEK-CNC RFQ: bore Ø", "zone2_sleeve.json", "bore_diameter_mm",
   P_RFQ, /отвір \*\*Ø(\d+) мм\*\*/, :eq, 0.001 ],
  [ "PEEK-CNC RFQ: wall", "zone2_sleeve.json", "wall_thickness_mm",
   P_RFQ, /стінка \*\*(\d+) мм\*\*/, :eq, 0.001 ],
  [ "PEEK-CNC RFQ: length", "zone2_sleeve.json", "length_mm",
   P_RFQ, /довжина \*\*(\d+) мм\*\*/, :eq, 0.001 ],
  [ "PEEK-CNC RFQ: OD (derived bore + 2·wall)", "zone2_sleeve.json", SLEEVE_OD,
   P_RFQ, /зовнішній діаметр \*\*Ø(\d+) мм\*\*/, :eq, 0.001 ]
]

failures = []
CHECKS.each do |label, cem_file, path, doc_file, regex, mode, tol, scale|
  hits = load_canon(doc_file).scan(regex).flatten
  if hits.size != 1
    failures << "[#{label}] canon anchor matched #{hits.size} (need exactly 1) — reworded? regex=#{regex.source}"
    next
  end
  canon_val = hits[0].to_f
  cem = load_cem(cem_file)
  cem_val = (path.is_a?(Proc) ? path.call(cem) : dig_num(cem, path)) * (scale || 1.0)
  ok = mode == :ge ? cem_val >= canon_val - tol : (cem_val - canon_val).abs <= tol
  next if ok

  failures << "[#{label}] CEM↔CANON DRIFT: #{cem_file}##{path.is_a?(Proc) ? 'derived' : path} = #{cem_val} vs canon " \
              "#{mode == :ge ? '≥ ' : ''}#{canon_val} (#{doc_file}) — cem mirrors canon; fix at the home."
end

if failures.empty?
  puts "cem↔canon geometry: all #{CHECKS.size} pinned dims match canon ✓"
  exit 0
end
warn "cem↔canon geometry DRIFT (#{failures.size}/#{CHECKS.size}):"
failures.each { |f| warn "  #{f}" }
exit 1
