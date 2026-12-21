#!/usr/bin/env python
# SPDX-License-Identifier: AGPL-3.0-or-later
"""
HW.8.7 — Axial Z-stack tolerance analysis (2-spring) for the Soldier capsule ↔ anchor blind-mate.

⚫ A RECORD since Б2 (01_03 §4, ⚖️ founder 2026-11-24): the capsule end it models — pogo pins, the flange face seal, the
bayonet, the raised collar — left the design. The legs it names no longer act on it (HW.8.7 and the other HW.8 legs —
narrowed away 2026-12-14; the HW.9 root package — removed the same day; HW.23 — archived 2026-12-08; the collar leg of
HW.33 — cut 2026-12-19), its canon refs (02_02 §2.2 · §3.5 · §4.4, 01_01 §4.2 · §4.3) lead to tombstones (bodies
at tag pre-b2-cut-2026-12-04), and 89 · 104 · 105, named below as consumers or pricers, left with Б2 step 2a
(4bf67cf7f). The numbers stay — as the record of that design and as the inputs its live readers take (73 · 82 · 87 · 88
· 90 · 107 · 119); the print floor is a named input of the capsule-mount submission (00_07 DOC-T.131
«Б2 — подання»), and the KR member's height returns as one if the cold-first-frame bench (HW.57) says mF-class.

The bayonet-closed Z-loop (Radome ↔ Zone 3) compresses TWO compliant elements simultaneously:
  1. Pogo pins  (Mill-Max 0906/0908, 1.40 mm nominal travel) — 50-70 % mid-stroke window (02_02 §2.2/§3.5)
  2. O-ring     (EPDM, CS 1.78 mm)                      — 15-30 % static squeeze (industry practice, NOT
                                                          Parker — Parker's face-seal window is 19-32 %; see ORING_WIN)
(A third, MODELLED spring — the acoustic pad in parallel with pogo — left with the piezo, ⚖️ 2026-09-29, 02_01 §6.)

🔑 The pogo pins alone ride the shared gap (Power Deck ↔ Zone 3). The O-ring is on its OWN chain: ⚖️ 2026-09-10
(00_07 HW.33, branch (а), applied in CAD 2026-09-14) put the single groove in the flange top face against a FLAT
radome rim, so the rim is a hard datum on that face and the squeeze is set by ONE machined dimension — the groove
depth — not by where the bayonet seats the rim. `TOL_OR` therefore has one contributor and neither the spacer nor
the bayonet hard-stop touches it. ⚠️ That holds only while the bayonet CLAMPS the rim onto the face; `rim_datum_creep`
states the initial clamp it needs, and without it the lugs, not the groove, set the squeeze.

DMLS Ti ±0.3 mm dominates the budget; raw RSS exceeds the (narrow) windows → a robot-selected spacer
(off the measured DMLS+PCB stack) is the mitigation — at a 0.1 mm step it holds this chain's windows (L1); the design's
minimal mitigation, the centre pad included, is the 0.05 mm step with the bayonet hard-stop (L3, ⚖️ 2026-10-21, 02_02 §3.5). RF antenna Z-clearance is enforced here as
a GEOMETRIC constraint at OUR 12 mm working floor (02_01 §5.3 itself asks ≥ 8 mm, 10-15 desirable — see
RF_ANT_TI_CLEARANCE_MIN); which number is ACCEPTANCE is settled by a mock-up measurement (⚖️ 2026-09-17,
02_01 §5.3), neither by this script nor by a lab VNA session — the geometry is self-owned, blocked on no one.

1D linear tolerance chain — closed-form RSS + worst-case, no FEA / numpy.

A second question rides the same axis and is answered in the gland section: the ⚖️ of 2026-09-10 fixed
the O-ring squeeze and therefore the groove DEPTH, but an O-ring displaces a fixed cross-section area,
so the depth implies a WIDTH — and the width has to live inside the flat face that closes on it. That
face is the bottom annulus of the PEEK dome wall, i.e. its width IS the wall thickness, and the three
MATE-Ø candidates disagree on whether it exists at all. The section also derives the depth-tolerance
BUDGET (the requirement the shop's answer must fit) and states the bayonet clamp under which a PEEK rim stays a
datum for twenty years. Geometry is read from `tools/cad/cem/*.json` at RUNTIME — the two machine
halves share no identifier vocabulary, so a mirrored dimension is findable only by grepping its value.
"""
from __future__ import annotations

import json
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lib.constants import (
    CACHE_DIR,
    GENEROUS_ORING_BOUND_N,
    PEEK_RELAX_FLOOR,
    PEEK_RELAX_TAU_YEARS,
    POGO_PIN_COUNT,
    POGO_SPRING_FORCE_N,
    REPO_ROOT,
    SLM_MIN_WALL_DEFAULT_MM,
)
from lib.utils import banner

OUT_DIR = CACHE_DIR / "mechanical"
OUT_DIR.mkdir(parents=True, exist_ok=True)


# ── Spring specs (canon) ──
POGO_TRAVEL = 1.40   # mm — Mill-Max 0906/0908 datasheet NOMINAL travel, .055" ± .005" (02_02 §2.2, ⚖️ 2026-09-18 HW.43);
                     # 1.52 (.060") is the UPPER end of that tolerance, not the nominal
POGO_TRAVEL_TOL = 0.005 * 25.4   # mm — that datasheet's ± .005" on the travel (not in this chain; `104`, which priced it, left with Б2 step 2a)
ORING_CS = 1.78      # mm — EPDM O-ring cross-section (02_02 §3.2)

# ── Working windows (fraction) ──
POGO_WIN = (0.50, 0.70)   # Mill-Max mid-stroke (02_02 §3.5)
ORING_WIN = (0.15, 0.30)  # industry practice for static seals, centre 20 % (02_02 §3.5).
# ⚠️ NOT Parker: that attribution was withdrawn 2026-09-10. The applicable Parker table is settled now —
# ⚖️ founder 2026-09-10 put the single O-ring on the flange TOP face against the radome rim, i.e. a FACE
# seal, so Parker ORD 5700 Chart 4-3 for W .070" applies and its window is TIGHTER at the bottom.
ORING_WIN_PARKER_FACE = (0.19, 0.32)  # Parker ORD 5700 Chart 4-3, face seal, W .070" (00_07 HW.33)

# ── Gland geometry inputs (HW.33 branch (а), ⚖️ 2026-09-10; APPLIED in CAD 2026-09-14) ──
# The squeeze verdict fixes the groove DEPTH. Depth alone does not make a gland: an O-ring displaces a
# fixed cross-section area, so the WIDTH follows from the depth, and the width has to live inside the
# face that closes on it — the seal land of the radome's rim boss since 2026-09-14.
ORING_SQUEEZE_RATIFIED = 0.245   # ⚖️ founder-proxy 2026-09-10 — centre of the 19-30 % intersection
# Gland fill = O-ring section area / groove section area. A gland filled to 100 % has nowhere to put the
# elastomer it displaces, so the ring extrudes or the faces are held apart. ⚠️ 00_06 §0: the ceiling
# below is CITED industry practice (Parker's own design rule is a groove ~25 % larger than the ring,
# i.e. ~80 % fill), NOT a computed physical fact — the verdict here is deliberately reported against all
# three so it does not rest on the choice. ⚖️ The part is cut to 80 % — RATIFIED founder 2026-09-17 (00_07
# HW.33), review trigger a board outline wider than the rim-cavity ceiling (HW.9) — and the fill is read back
# off the manifests, never typed here.
GLAND_FILL_CEILINGS = (0.80, 0.85, 0.90)
GLAND_FILL_DESIGN_TO = 0.80

# ── Nominal gaps — design targets, centered (pogo 60 %, O-ring at the RATIFIED 24.5 %) ──
# ⊕ 2026-12-21: pogo and Zone 3 left with Б2 — the gap stays as the record's nominal; 90 computes its nominal pogo stroke
# from it (module import), and 107 · 119 read the RF-deck rows built on it.
# GAP_PZ's 0.65 was CHOSEN so the modelled acoustic pad (1.0 mm free) sat at 35 % — (1.0 − 0.65)/1.0 — while pogo
# is centred at 60 % by construction (POGO_FREE below), whatever the gap is. Since the pad left with the piezo
# (⚖️ 2026-09-29, 02_01 §6) no part defines 0.65: it STAYS as the design target because the vertical budget and
# the antenna-over-Ti band are computed at it, and moving it is a layout lever (00_07 HW.9), not a recomputation.
GAP_PZ = 0.65                              # mm — Power Deck ↔ Zone 3 (sets the pogo compression) — design target
POGO_FREE = GAP_PZ + 0.60 * POGO_TRAVEL    # protrusion so pogo sits at 60 % at nominal gap
# The O-ring "gap" IS the flange groove depth: under branch (а) the flat radome rim lands on the flange
# top face (hard datum while the bayonet clamps it — rim_datum_creep), so the ring is squeezed from CS 1.78 to exactly the machined depth. This READ
# `ORING_CS * (1.0 - 0.20)` = 1.424 — the 20 % nominal the bayonet used to seat the rim at — until the
# verdict was applied; the pre-verdict figure is kept below as `GAP_OR_PRE_BRANCH_A` for the record only.
# 🔗 C#↔Python crossing, EXPLICIT: the CAD derives the same depth from the `o_ring` block of
# cem/cathode_flange.json (CathodeFlangeCem.ORing.DepthMm); `applied_gland()` reads that block and refuses
# to run if it disagrees with these constants, and RadomeTests pins the C# side against this cache.
GAP_OR = ORING_CS * (1.0 - ORING_SQUEEZE_RATIFIED)
GAP_OR_PRE_BRANCH_A = ORING_CS * (1.0 - 0.20)   # the 20 % chain before ⚖️ 2026-09-10 — history, not an input

# ── RF constraint (02_01 §5.3) — geometric, self-owned (acceptance: a mock-up measurement, ⚖️ 2026-09-17) ──
# ⛔ This 12 is OURS, not canon's — do NOT "correct" a measured 8.0 upward to meet it, and do not
# quote it as a requirement. 02_01 §5.3's normative table asks for >= 8 mm (10-15 desirable), grounds
# it on lambda/40 = 8.6, and makes HFSS mandatory below 10. Its only 12 is the OUTCOME of a proposed
# two-deck board stack, i.e. a design point mirrored here as a floor. The same mirror sits in the
# other machine half (tools/cad Cem.RfClearanceMinMm). Which number is the acceptance floor a
# MEASUREMENT settles, not a verdict — and ⚖️ 2026-09-17 named which one: a mock-up (LoRa 868 eval board
# + PEEK plates at Z 5/8/12, RSSI/PER), independent of the board layout (02_01 §5.3; the leg: 00_07 HW.33).
# Rule this violates, and it is ours: skill in-silico §Critical Rules #9 — if canon gives a RANGE, say which END you
# took; if the number is not an end, say what it IS and whose. [2026-09-11]
# ⊕ 2026-12-21: the Ti flange this floor measures to left with Б2 — the antenna↔metal floor of the new node is an
# input of the capsule-mount submission (00_07 DOC-T.131 «Б2 — подання»).
RF_ANT_TI_CLEARANCE_MIN = 12.0   # mm — antenna <-> Ti flange Z-clearance, OUR working floor

# ⛔ No STRESS THRESHOLD «below which PEEK relaxation is negligible» — do not rebuild one for the rim. Both anchors
# it was tried on fail by measurement (2026-09-22, 01_01 §4.3 reconciliation box): (a) the 25-30 MPa row of 01_01
# §4.3 does not describe our fit (it needs 256-308 µm of diametral interference against the ratified 5-34 µm, and
# PEEK passes yield there), and (b) the relaxation the press-fit uses is MULTIPLICATIVE (01_01 §4.2), so under it
# no stress is small enough to skip — everything relaxes by the same fraction. The rim's question is DIMENSIONAL
# — does it keep its PLACE — and `rim_datum_creep` answers it as a requirement on the bayonet clamp. The lift forces
# (pogo pair · the generous O-ring bound) and the relaxation live in lib.constants, shared with `50` and `73`.
RIM_SERVICE_YEARS = 20.0         # years — the horizon of the press-fit relaxation the rim inherits (01_01 §4.2, its 20-yr column)

# ── Board budget inputs handed to HW.9 (00_07 HW.33 leg, 2026-09-14) ──
# Canon rows, each named beside its number; nothing about the board LAYOUT is typed, because the layout
# does not exist yet — what is computed is the envelope a layout must fit.
# ⚖️ founder 2026-09-11 (00_07 HW.33): a flat crown with an R edge round replaces the full hemisphere,
# rise = R (a quarter round). Canon floor R ≥ 5 (01_04 §5.5); the verdict ratified exactly 5.
# ✅ APPLIED IN CAD 2026-09-22 (Radome.Build), and the number is no longer typed here: the manifest field
# `bell_radius_mm` DRIVES the CAD edge round, so this half reads the SAME field at runtime — the two machine
# halves share no identifier vocabulary, and a hand-copied 5.0 here would only ever be found by grepping the
# VALUE (the class this file already guards against for every other CEM dimension).
def crown_edge_r_mm(radome: dict) -> float:
    return float(radome["bell_radius_mm"])
FR4_THICKNESS_MM = 1.6           # 02_01 §3.1 BOM pos. 8 — «FR4, 4 шари, 1.6 мм», both decks
FR4_THICKNESS_UNSOURCED_MM = 1.0 # what the 2026-09-11 vertical budget used; no home anywhere — a contrast row
B2B_STACK_MM = (8.0, 10.0)       # 02_01 §3.1 BOM pos. 12 — Samtec FW-SM/CLP mated height 8–10 (the FTSH/CLT pair named until 2026-09-24 does not mate)
B2B_STACK_ALT_MM = 6.0           # the same row's named alternative (Hirose DF40TC — 6 mm exists only in the TC variant) — priced, not chosen
# The tallest READ part on the RF-deck TOP (pos. 17 LSE is ABS06-107-32.768kHz-T — the CL 4 pF class since 2026-10-05, the P/N since
# 2026-10-06 — H ≤ 0.6 mm by the maker's outline drawing, rev 07-20-20 — 02_01 §3.1 pos. 17 — so it is bounded BELOW the antenna and moves nothing here): the antenna NN02-224 (RUN mXTEND booster, 12 × 3 × 2.4 mm; 02_01 §5.2, ⚖️ delegated
# 2026-09-29). Until 2026-09-30 this was the Seeed LoRa-E5 module (12×12×2.5, off the board since 2026-09-25). WHICH SIDE of the RF deck it
# rides is a layout choice (HW.9), so the budget TESTS the top side instead of assuming it.
RF_DECK_TALLEST_BOM_PART_MM = 2.4
# ⊕ 2026-09-30: retargeted 2.5 → 2.4 = the antenna NN02-224 (RUN mXTEND booster, 12 × 3 × 2.4; 02_01 §5.2, ⚖️ delegated
# 2026-09-29). The last unchosen RF-deck member, pos. 19 (SPDT + RFO_LP matching), is now BOUNDED ≤ 1.10 mm across every
# candidate read (PE4259 in SC-70 is the tallest; the IPD route tops at 0.680) — docs/protocols/hardware/rf_switch_shortlist.md,
# 00_07 HW.9 — so the antenna is the tallest READ member and the 2.5 module bound (a part that is off the board) is retired.
# No BOM-FR4 row verdict moves: room after tolerance is 3.2–3.8 at B2B 8 and 1.2–1.8 at B2B 10, on both sides of 2.4 as of 2.5.
# ⚠ One NON-canonical row did flip: the unsourced FR4 1.0 / B2B 10 contrast row (room 2.4) has its worst-case flag
# false → true exactly at 2.4 — the boundary case, kept here as the record of what moved.
# 🔴 ⚖️ founder 2026-09-25 (02_01 §3.1 pos. 1): the module is OFF the node board — chip STM32WLE5CC instead, because
# its 12×12 mm footprint (diagonal 16.97) never fits the ≤Ø15.57 − 2·t_collar outline this very script hands to HW.9 (the Ø25 dome's; ≤Ø20.37 − 2·t since the root, 2026-09-30 — 16.97 still leaves no room for a booster on a 19.97 board, and the chip decision stands);
# only the height was ever judged here. The 2.5 stood as an UPPER BOUND among the parts read until pos. 19 was bounded
# (2026-09-30, rf_switch_shortlist); the RF-deck-TOP verdicts it drove were conservative, not wrong, and no BOM-FR4 row moved at 2.4 (the unsourced
# FR4 1.0 contrast row flipped — see above).
# (The B2B-GAP caveat that stood here — the EDLC over a 1.9-3.3 mm piezo on the Power Deck, which made 8.0 the
# TIGHTER end — left with the piezo, ⚖️ 2026-09-29, 02_01 §6.)
# 🔴 That constant WAS the LoRa-E5 module (until 2026-09-30) and was the tallest only because the BOM's antenna row named a
# 1.6 × 0.8 mm part that does not exist at 868 MHz (00_07 HW.17, verified 2026-09-22). The verified ceramic
# SMD candidate is 4 mm — TALLER than the module — while the Virtual-Antenna candidate is 1 mm, so «what
# stands on top of the RF deck» was a CONSEQUENCE of the antenna branch, not a fixed number. Heights per
# 02_01 §3 pos. 4; the module row stays as it was, so no pinned figure moves.
# ⚖️ 2026-09-22 (delegated, 02_01 §5.2): the ceramic-SMD branch is REJECTED, and this budget is one of its
# three grounds — W3013 closes in exactly ONE of the twelve BOM-FR4 rows, and that row needs both the B2B
# alternative 6.0 (reopening HW.29) and `pad_beside_piezo` (then open; HW.30 ratified it later that day). W3013 STAYS in this
# dict deliberately: it is the EVIDENCE the verdict stands on, and the re-measure trigger is a different
# VERIFIED 868 MHz ceramic part, not this one changing. ⊕ Recounted 2026-09-29 on the grid the piezo cut left
# (FR4 1.6 × B2B, THREE rows — the placement axis lost its subject): W3013 closes in ONE — B2B 6.0 — and NN03-310
# in all three; the `pad_beside_piezo` condition is gone with the piezo, the B2B-alternative one stays.
# 🔴 2026-09-22, same day: the CARRIER half of that verdict fell to a primary-source read — NN03-310 is
# 30.0 ± 0.20 mm LONG (UM §2.1), i.e. longer than the Ø25 flange (and the Ø29.8 one since 2026-09-30), so it cannot sit on this board at all
# (00_07 HW.17; 02_01 §5.2). Its 1.0 mm row STAYS as the evidence that half stood on. The VERTICAL verdict
# does not move: of the SEVEN mXTEND families the vendor's product page lists, the two that fit a ≤Ø15.57 (≤Ø20.37 since the root)
# outline (NN02-201 at 1.0, NN02-224 at 2.4) are shorter than the module. ⚠ Perimeter named on purpose —
# «every family member» would be a claim about a catalogue this pass never opened. So «the module is the
# tallest» held for every candidate READ until 2026-09-30, when pos. 19 was bounded ≤ 1.10 mm and the constant was
# retargeted to the antenna (2.4); the open question moved to the GROUND PLANE size (02_01 §5.3).
RF_DECK_TOP_PART_MM = {"LoRa-E5 module": 2.5,
                       "antenna NN02-224 (RUN mXTEND booster)": 2.4,
                       "antenna W3013 (ceramic SMD)": 4.0,
                       "antenna NN03-310 (Virtual Antenna)": 1.0}
# EDLC candidate heights (00_07 HW.37, datasheets compared 2026-09-14). The part rides INSIDE the B2B gap,
# which this budget used to declare «not judged here» — so the gap is now judged for the one class of
# occupant the tree actually names. Vendor figures, not re-verified here.
# ⛔ KR 5.2 mm = Eaton Technical Data 4327 (06/2026) «H maximum». DigiKey lists «Seated Max 5.00 mm» —
#    do NOT retarget to the distributor: the maker is this number's home and the larger value is the
#    conservative one (5.00 would silently overstate the B2B-gap margin by 0.2 mm). (00_07 HW.37, 2026-09-24)
EDLC_HEIGHT_MM = {"KR-5R5H474-R (horizontal)": 5.2, "KEMET FG0H474ZF (vertical, Ø14.5)": 18.0}
RF_Z_CANON_FLOOR_MM = 8.0        # 02_01 §5.3 normative row «≥ 8» (λ/40 = 8.6 in the same row)
RF_Z_HFSS_TRIGGER_MM = 10.0      # 02_01 §5.3, same row: HFSS mandatory below 10

# CEM manifests are the parameter SSOT of the shipped geometry (canon-gated by scripts/cem_canon_sync.rb).
# Read at RUNTIME, never mirrored as literals here: the CAD and in-silico halves share no identifier
# vocabulary, so a hand-copied dimension can only ever be found by grepping the VALUE.
CEM_DIR = REPO_ROOT / "tools" / "cad" / "cem"


def cem(stem: str) -> dict:
    return json.loads((CEM_DIR / f"{stem}.json").read_text(encoding="utf-8"))

# ── Tolerance contributors (± half-width, mm) ──
# Shared Power↔Zone3 gap: DMLS Ti flange + both FR4 decks + B2B stack + CNC radome engagement.
# ⚠️ B2B_stack 0.15 has NO datasheet: Samtec says «processing conditions will affect mated height» (02_01 §3.1 pos. 12).
TOL_PZ = {"DMLS_Ti": 0.30, "FR4_power": 0.20, "B2B_stack": 0.15, "FR4_rf": 0.20, "CNC_radome": 0.10}
# O-ring chain: ONE machined dimension — the flange groove depth (branch (а): the flat rim is a hard datum
# on the flange face while the bayonet clamps it — rim_datum_creep — so the DMLS seat and the CNC rim engagement that used to be the two contributors here
# are no longer in the chain at all; that pair RSS'd to ±0.18 = 1.84× the budget and never fitted).
# ⛔ The 0.05 is NOT a specification: it is the value the shop is being ASKED whether it holds (00_07 HW.33, leg 🔗 HW.23,
# 02_02 §3.5 «рутинні ±0.05») — a placeholder for a vendor answer, and the verdict below is conditional on it. [⊕ 2026-12-21: no shop will answer —
# HW.23 is archived (2026-12-08) and the flange left with Б2; the 0.05 stays the record's placeholder.]
# The FLATNESS of the two mating faces (flange top face · radome rim) belongs in this chain too and is in
# no canon: it is a named missing datum (depth_tolerance_budget), and the RSS leftover is what it may spend.
DEPTH_TOL_ASKED = 0.05
TOL_OR = {"machined_groove_depth": DEPTH_TOL_ASKED}
TOL_OR_PRE_BRANCH_A = {"DMLS_Ti_seat": 0.15, "CNC_radome_rim": 0.10}   # the retired two-contributor pair — history
# A selective 0.1 mm spacer removes the MEASURED rigid stack (DMLS+PCB+B2B), leaving only the CNC PEEK
# engagement + the spacer half-step as residual (see residual() in main). It acts on the SHARED gap only.
SPACER_STEP = 0.10   # mm — eccentric spacer increment (02_02 §3.5); residual ±half-step
SPACER_STEP_FINE = 0.05   # mm — the finer step of the design's minimal mitigation, with the bayonet hard-stop; it closes
                          # every computed reading of the centre pad (⚖️ founder 2026-10-21, 02_02 §3.5; priced by `104`, which left with Б2 step 2a)


def rss(tols: list[float]) -> float:
    return math.sqrt(sum(t * t for t in tols))


def carried_um(x: float) -> float:
    """The shared-gap residual every reader builds on (`90`'s margins, and through them `104` until it left with Б2 step 2a): rounded UP to the micrometre.
    A CARRIED convention, not a display (⚖️ founder 2026-11-08, 00_07 HW.43; full form — 02_02 §3.5): the residual is an
    RSS of design members, so its fourth digit is no physics, and every reader's margin (half-width × stroke − residual −
    thermal term), flip CTE and required stroke only worsens as it grows — ⌈µm⌉ errs to the adverse side and moves none
    of the ratified prices. The raw RSS sits beside it (`residual_pz_raw`). A DIFFERENCE of two carried residuals is not
    monotone — `104`'s remedy gains (+41.0 · +56.0 · +8.0 · +12.0 µm) sit up to 0.73 µm off the raw either way, named in
    the 02_02 §3.5 ⊕ — so a new reader whose sentence is one-sided about a difference takes the raw; a root of a monotone
    reader (the flip CTE) stays on the conservative side (in-silico §When Modifying #6 ⊕ · #43)."""
    return math.ceil(round(x * 1000, 9)) / 1000


def pct(gap: float, free: float, ref: float) -> float:
    """Compression fraction = (free − gap) / ref."""
    return (free - gap) / ref


def windows_at(d_pz: float, d_or: float) -> dict:
    """Two compression %s when the shared gap shifts by d_pz and the O-ring gap by d_or."""
    return {
        "pogo": pct(GAP_PZ + d_pz, POGO_FREE, POGO_TRAVEL),
        "oring": pct(GAP_OR + d_or, ORING_CS, ORING_CS),
    }


def in_win(val: float, win: tuple[float, float]) -> bool:
    return win[0] <= val <= win[1]


def assess(label: str, d_pz: float, d_or: float) -> dict:
    w = windows_at(d_pz, d_or)
    ok = in_win(w["pogo"], POGO_WIN) and in_win(w["oring"], ORING_WIN)
    return {"label": label, "d_pz": d_pz, "d_or": d_or,
            "pogo_pct": w["pogo"], "oring_pct": w["oring"], "pass": ok}


def ring_area_mm2(cs: float) -> float:
    """Cross-section area an O-ring of cord diameter `cs` must be given room for."""
    return math.pi / 4.0 * cs * cs


def gland_width_required(cs: float, depth: float, fill: float) -> float:
    """Groove width whose section area holds the ring at no more than `fill` of the gland."""
    return ring_area_mm2(cs) / (fill * depth)


def seal_faces() -> dict:
    """Where a FACE seal can physically live, per MATE-Ø candidate — read off the shipped geometry.

    ⚖️ 2026-09-10 put one O-ring on the flange TOP face, closed by the radome rim. That rim is the
    bottom annulus of the dome wall, so its width IS the wall thickness — and the three MATE-Ø
    candidates do not merely resize it, they disagree on whether it exists at all.
    """
    flange, radome = cem("cathode_flange"), cem("radome")
    flange_r = flange["flange_diameter_mm"] / 2.0
    dome_r = radome["dome_diameter_mm"] / 2.0
    rim_in = dome_r - radome["wall_thickness_mm"]

    # `skirt` opens the lower cavity out to flange_r + 0.3 and wraps a ring to (lug tip + clearance).
    # Both offsets are bare literals in Assembly.ApplyEnclosingSkirt / Cem.SkirtClearanceMm — no CEM
    # field owns them, so they are mirrored here with that provenance named rather than silently.
    skirt_bore_r = flange_r + 0.3
    skirt_outer_r = flange_r + flange["lug_protrusion_mm"] + 0.5

    return {
        "flange_top_face_outer_r_mm": flange_r,
        "asis": {"rim_r_mm": [rim_in, dome_r], "land_mm": dome_r - rim_in,
                 "note": "dome wall bottom butts the flange top face; land = wall thickness"},
        "inboard": {"rim_r_mm": [rim_in, dome_r], "land_mm": dome_r - rim_in,
                    "note": "only the lug protrusion is clamped — the rim is the asis rim, unchanged"},
        "skirt": {"rim_r_mm": None, "land_mm": 0.0,
                  "radial_clearance_mm": skirt_bore_r - flange_r,
                  "skirt_ring_r_mm": [skirt_bore_r, skirt_outer_r],
                  "note": f"the lower cavity is CUT AWAY to r={skirt_bore_r:.1f} to admit the "
                          f"Ø{flange['flange_diameter_mm']:.0f} disc, so no radome material stands over "
                          f"the flange top face — a FACE seal has no mating face here at all, and the "
                          f"surviving interface is the {skirt_bore_r - flange_r:.1f} mm RADIAL clearance "
                          f"between the skirt bore and the flange rim"},
    }


def gland_verdict() -> dict:
    """Does the ratified single-groove face seal FIT the face that has to close on it?"""
    depth = ORING_CS * (1.0 - ORING_SQUEEZE_RATIFIED)
    faces = seal_faces()
    required = {f"{int(f * 100)}%": gland_width_required(ORING_CS, depth, f) for f in GLAND_FILL_CEILINGS}
    widest_ok = min(required.values())          # the most permissive fill ceiling
    candidates = {}
    for name in ("asis", "inboard", "skirt"):
        land = faces[name]["land_mm"]
        candidates[name] = {
            "land_mm": round(land, 3),
            "residual_after_groove_mm": round(land - widest_ok, 3),
            "face_seal_possible": bool(land - widest_ok > 0.0),
        }
    # Smaller standard cords, in case the verdict is "the cord is too fat for this wall".
    alt = {}
    for cs in (1.42, 1.27, 1.02):
        d = cs * (1.0 - ORING_SQUEEZE_RATIFIED)
        w = gland_width_required(cs, d, 0.85)
        alt[f"CS {cs}"] = {"depth_mm": round(d, 3), "width_at_85pct_mm": round(w, 3),
                           "land_left_on_asis_rim_mm": round(faces["asis"]["land_mm"] - w, 3)}
    return {"depth_mm": round(depth, 4), "ring_area_mm2": round(ring_area_mm2(ORING_CS), 4),
            "required_width_mm": {k: round(v, 3) for k, v in required.items()},
            "faces": faces, "candidates": candidates, "smaller_cord_options": alt}


def rim_boss_radial_budget() -> dict:
    """What the ratified rim BOSS leaves for the PCB — and it is a CEILING, not a nominal.

    ⚖️ 2026-09-10 (00_07 HW.33) put the bayonet socket and the seal land on ONE local inward boss,
    radially one after the other. Its named price was «the rim cavity becomes ≈Ø15–16 against Ø21
    today», and that range is what this derives — every term from the CEM or from the gland function
    above, none typed:

        cavity ≤ dome_Ø − 2·( socket_band + gland_width(cs, fill) + 2·slot_clearance )
        socket_band = lug_radius + slot_clearance   (the entry slot must clear the lug)

    🔴 **All three terms are MINIMA, so the result is an upper bound on the cavity, with ZERO
    tolerance allowance in it.** Reading it as a nominal to design a board against is the error this
    function exists to prevent: any growth in any term eats the board. The boss IS cut in CAD since
    2026-09-14 at exactly these minima (`applied_gland`), so nothing has grown — yet. HW.9 designs
    against the WORST row, not the friendliest (⚖️ 2026-09-14: the ceiling is its INPUT, not a gate).
    ⊕ It also prices the levers, which is the half a single number hides: raising the gland fill
    ceiling and thinning the cord both widen the cavity WITHOUT touching the dome Ø (the Ø25 freeze until the
    root verdict took it, 2026-09-29/30) — and the freeze was the most expensive move available, not the first one.
    """
    radome = cem("radome")
    dome_d = radome["dome_diameter_mm"]
    slot_clear = radome["slot_clearance_mm"]
    socket_band = radome["lug_radius_mm"] + slot_clear      # entry slot must clear the lug
    misalign = 2.0 * slot_clear                              # radial socket misalignment allowance

    rows = []
    for cs in (ORING_CS, 1.42, 1.27):
        depth = cs * (1.0 - ORING_SQUEEZE_RATIFIED)
        for fill in GLAND_FILL_CEILINGS:
            seal_band = gland_width_required(cs, depth, fill) + misalign
            boss = socket_band + seal_band
            rows.append({"cord_cs_mm": cs, "gland_fill": fill,
                         "gland_width_mm": round(gland_width_required(cs, depth, fill), 3),
                         "seal_band_mm": round(seal_band, 3), "boss_radial_mm": round(boss, 3),
                         "cavity_ceiling_mm": round(dome_d - 2.0 * boss, 2),
                         "shipped_cord": bool(abs(cs - ORING_CS) < 1e-9)})
    shipped = [r for r in rows if r["shipped_cord"]]
    worst = min(shipped, key=lambda r: r["cavity_ceiling_mm"])
    best = max(shipped, key=lambda r: r["cavity_ceiling_mm"])
    # Cheapest lever that does NOT touch the dome Ø: keep the fill, thin the cord.
    same_fill = [r for r in rows if abs(r["gland_fill"] - worst["gland_fill"]) < 1e-9]
    cord_lever = max(same_fill, key=lambda r: r["cavity_ceiling_mm"])
    return {
        "inputs_mm": {"dome_dia": dome_d, "slot_clearance": slot_clear,
                      "socket_band": round(socket_band, 3), "misalignment_allowance": misalign},
        "cavity_today_mm": round(dome_d - 2.0 * radome["wall_thickness_mm"], 2),
        "rows": rows,
        "shipped_cord_range_mm": [worst["cavity_ceiling_mm"], best["cavity_ceiling_mm"]],
        "design_to_mm": worst["cavity_ceiling_mm"],
        "levers_that_keep_the_od_freeze": {
            "raise_gland_fill": {"from_pct": int(worst["gland_fill"] * 100),
                                 "to_pct": int(best["gland_fill"] * 100),
                                 "buys_mm": round(best["cavity_ceiling_mm"] - worst["cavity_ceiling_mm"], 2)},
            "thin_the_cord": {"from_cs": ORING_CS, "to_cs": cord_lever["cord_cs_mm"],
                              "at_fill_pct": int(worst["gland_fill"] * 100),
                              "buys_mm": round(cord_lever["cavity_ceiling_mm"] - worst["cavity_ceiling_mm"], 2),
                              "price": "moves the SSOT cross-section 02_02 §3.2"},
        },
        "ceiling": "⛔ every term is a MINIMUM, so this is an upper bound with no tolerance in it; "
                   "the boss is cut in CAD at exactly these minima (2026-09-14), so nothing has grown yet. Diameter is ONE of three gates — "
                   "the internal HEIGHT above the flange face (not cavity_height_mm alone: the inner cap adds "
                   "its radius, 01_04 §5.5) and the antenna↔Ti clearance are separate and are NOT judged here.",
    }


def applied_gland() -> dict:
    """The gland as the CAD cuts it since 2026-09-14 (branch (а) APPLIED) — re-derived here from both manifests
    by the SAME chain as the C# (CathodeFlange.ORingGroove* / Radome.SealLand* / Radome.SocketPocket*).

    🔗 The C#↔Python crossing, explicit and pinned in BOTH directions: the manifests carry the gland spec as an
    `o_ring` block (cord · squeeze · fill) that this function reads and REFUSES if it disagrees with this
    script's constants; RadomeTests reads this section back and asserts the C# derivation equals it. Every
    number below is therefore a mirror with a witness on each side, never a retyped literal.

    The retired counter-groove pair this function replaced (flange 0.9 at r 9-11 · radome 0.9 at r 10.5-11.5:
    0.50 mm of radial overlap, 75 % of the flange groove under the dome cavity, −1.1 % squeeze) is gone from
    both manifests; the record of WHY the boss exists is `gland_verdict()` (the 2.0 mm wall could not close it).
    """
    flange, radome = cem("cathode_flange"), cem("radome")
    for part, doc in (("cathode_flange", flange), ("radome", radome)):
        o = doc["o_ring"]
        mismatch = {k: (o[k], v) for k, v in (("cs_mm", ORING_CS), ("squeeze", ORING_SQUEEZE_RATIFIED),
                                              ("gland_fill", GLAND_FILL_DESIGN_TO)) if abs(o[k] - v) > 1e-9}
        if mismatch:
            raise SystemExit(f"cem/{part}.json `o_ring` disagrees with this script (manifest, script): {mismatch} "
                             "— the C#↔Python gland crossing has two values; fix ONE home, never both")
    for key in ("lug_radius_mm", "slot_clearance_mm"):
        if abs(flange[key] - radome[key]) > 1e-9:
            raise SystemExit(f"{key}: flange {flange[key]} ≠ radome {radome[key]} — the two halves of the socket band "
                             "disagree (xUnit pins them equal; the manifests drifted)")

    depth = ORING_CS * (1.0 - ORING_SQUEEZE_RATIFIED)
    width = gland_width_required(ORING_CS, depth, GLAND_FILL_DESIGN_TO)
    flange_r = flange["flange_diameter_mm"] / 2.0
    dome_r = radome["dome_diameter_mm"] / 2.0
    clr = radome["slot_clearance_mm"]
    socket_band = radome["lug_radius_mm"] + clr
    seal_band = width + 2.0 * clr
    boss = socket_band + seal_band
    land = (dome_r - boss, dome_r - socket_band)
    groove_out = flange_r - socket_band - clr
    groove_in = groove_out - width
    pocket = (dome_r - socket_band, dome_r - radome["wall_thickness_mm"] + socket_band)
    skin = dome_r - pocket[1]
    # Rim contact area on the flange face: the boss annulus minus the groove footprint (the ring, not PEEK, is
    # there) minus the three entry-slot openings in the outer band — each a disc of radius `socket_band` about
    # the inner wall, clipped to the pocket band [pocket_in, pocket_out] (an exact circular-segment integral).
    r_slot, rim_in = socket_band, dome_r - radome["wall_thickness_mm"]

    def seg(x: float) -> float:       # ∫ 2·sqrt(R² − t²) dt from 0 to x
        x = max(-r_slot, min(r_slot, x))
        return x * math.sqrt(max(r_slot * r_slot - x * x, 0.0)) + r_slot * r_slot * math.asin(x / r_slot)

    slot_opening = seg(pocket[1] - rim_in) - seg(pocket[0] - rim_in)
    contact = (math.pi * (dome_r ** 2 - land[0] ** 2)
               - math.pi * (groove_out ** 2 - groove_in ** 2)
               - radome["bayonet_lugs"] * slot_opening)
    return {
        "applied": "2026-09-14 — branch (а) in CathodeFlange.cs / Radome.cs; read back off cem/cathode_flange.json + cem/radome.json",
        "squeeze_pct": round(ORING_SQUEEZE_RATIFIED * 100, 1),
        "gland_fill": GLAND_FILL_DESIGN_TO,
        "flange_groove_depth_mm": round(depth, 4),
        "flange_groove_width_mm": round(width, 4),
        # unrounded: 73 (the socket fields) · 87 (the rim cavity) · 88 (the groove radii) and this script's own rim model
        # compute from the gland fields below — 89 · 105, named here before, left with Б2 step 2a (in-silico §When Modifying #6)
        "flange_groove_r_mm": [groove_in, groove_out],
        "radome_seal_land_r_mm": [land[0], land[1]],
        "seal_land_margin_mm": [round(groove_in - land[0], 4), round(land[1] - groove_out, 4)],
        "socket_band_mm": round(socket_band, 4),
        "socket_pocket_r_mm": [pocket[0], pocket[1]],            # unrounded: 73 reads it (89, which computed its sections from it, left with Б2 step 2a)
        "socket_skin_mm": round(skin, 4),
        "rim_cavity_mm": dome_r * 2.0 - 2.0 * boss,
        "rim_contact_area_mm2": contact,
        "entry_slot_opening_mm2_each": slot_opening,
        "note": "the seal land backs the groove by one socket clearance on each side, so the ring stays backed with "
                "the radome one clearance off-centre; the socket pocket is `socket_band − skin` deep, not the full "
                "band — the budget above counts no skin, and a pocket cut to the dome OD would breach the shell. "
                "⚠️ The lugs still sit at mid-disc: the ratified collar (02_02 §4.4) is not modelled on either part.",
    }


def depth_tolerance_budget() -> dict:
    """After branch (а) ONE machined depth sets the squeeze — so how tight must it be?

    This does not invent the tolerance the CEM lacks (that number belongs to whoever machines the
    part — no shop will answer: the flange left with Б2 and HW.23 is archived). It derives the BUDGET the tolerance has to fit inside, which is what the shop question
    («do you hold ±0.05?») is judged against: a requirement, not a guess.
    """
    lo = max(ORING_WIN[0], ORING_WIN_PARKER_FACE[0])
    hi = min(ORING_WIN[1], ORING_WIN_PARKER_FACE[1])
    half_pct = min(ORING_SQUEEZE_RATIFIED - lo, hi - ORING_SQUEEZE_RATIFIED)
    budget = half_pct * ORING_CS
    # ── Allocation: what a candidate depth tolerance LEAVES for the two mating faces ──
    # 🔴 Combination is RSS, and the rule is not cosmetic: linear subtraction (budget − depth) reads
    # ±48 µm left at a ±50 µm depth where RSS leaves ±84, and at ±100 µm it reads «−2 µm» instead of
    # «the depth alone already busts it». Both mislead, in opposite directions, at different values.
    alloc = []
    for depth_tol in (0.025, 0.05, 0.10):
        rem_sq = budget ** 2 - depth_tol ** 2
        fits = rem_sq > 0
        alloc.append({
            "depth_tol_mm": depth_tol,
            "fits_alone": bool(fits),
            "flatness_left_rss_mm": round(math.sqrt(rem_sq), 4) if fits else 0.0,
            "per_face_if_equal_mm": round(math.sqrt(rem_sq / 2.0), 4) if fits else 0.0,
            "linear_leftover_mm": round(budget - depth_tol, 4),   # the WRONG rule, kept to show the gap
        })
    # The chain as modelled NOW (branch (а) applied): one machined depth at the value the shop is asked to hold,
    # against the retired pair it replaced — the pair never fitted (1.84× the budget), which is what branch (а)
    # existed to collapse.
    now_rss = rss(list(TOL_OR.values()))
    pre_rss = rss(list(TOL_OR_PRE_BRANCH_A.values()))
    return {"intersection_window_pct": [round(lo * 100, 1), round(hi * 100, 1)],
            "nominal_pct": round(ORING_SQUEEZE_RATIFIED * 100, 1),
            "half_band_pct_points": round(half_pct * 100, 2),
            "total_gap_budget_half_width_mm": round(budget, 4),
            "allocation_rss": alloc,
            "chain_as_modelled": {
                "contributors_mm": dict(TOL_OR), "rss_mm": round(now_rss, 4),
                "over_budget_x": round(now_rss / budget, 2),
                "flatness_left_rss_mm": round(math.sqrt(max(budget ** 2 - now_rss ** 2, 0.0)), 4),
                "note": "branch (а) APPLIED 2026-09-14: ONE machined dimension, the flange groove depth, at the "
                        "±0.05 the shop is ASKED to hold (00_07 HW.33, leg 🔗 HW.23 — a placeholder for the vendor's answer, "
                        "not a spec; HW.23 is archived since 2026-12-08 and the flange left with Б2, so no answer will come). The flatness "
                        "of the flange top face and of the radome rim is NOT in the "
                        "chain (missing datum) and has the RSS leftover to spend, both faces together.",
            },
            "chain_pre_branch_a": {
                "contributors_mm": dict(TOL_OR_PRE_BRANCH_A), "rss_mm": round(pre_rss, 4),
                "over_budget_x": round(pre_rss / budget, 2),
                "note": "the retired pair of counter-grooves (DMLS seat + CNC rim) — it did NOT fit, 1.84× the "
                        "budget; kept as the record of why the chain was rebuilt rather than re-run.",
            },
            "note": "the WHOLE O-ring chain must fit inside this half-band: machined groove depth plus "
                    "the flatness of both mating faces, RSS. ⛔ The number itself is NOT ours to invent "
                    "(00_07 HW.33: it comes from whoever machines the part; no shop will answer — the flange left "
                    "with Б2 and HW.23 is archived) — what this derives is the "
                    "REQUIREMENT the shop's tolerance has to fit inside, i.e. it turns «what is your "
                    "tolerance?» into «can you hold ±X?». ⚠️ And a general-tolerance GRADE is not a "
                    "substitute: a grade is a table keyed to the nominal size, so citing one without "
                    "opening it at 1.344 mm is a claim, not a specification — see the allocation rows."}


def rim_datum_creep(applied: dict) -> dict:
    """⊂ correction (1) of the ⚖️: the rim is PEEK — does it keep its PLACE as a datum for 20 years?

    Asked in the DIMENSIONAL frame (00_07 HW.33, 2026-10-03), not as a stress threshold (the ⛔ above
    says why no threshold exists). The one-dimension O-ring chain of this script assumes the bayonet CLAMPS the
    flat rim onto the flange top face. While that clamp exceeds the forces that push the radome off the face — the
    O-ring reaction and the pogo pair — the rim sits at constant STRAIN: its stress relaxes and its geometry does
    not move (01_01 §4.2, Correction A). The clamp relaxes with the PEEK it compresses, so the requirement falls on
    the INITIAL clamp: P0 ≥ F_lift / f(t), f(t) = floor + (1 − floor)·exp(−t/τ) from lib.constants. Below it the
    rim lifts, the O-ring pushes the radome up onto the lug ledge, the squeeze is then set by where the lugs hold
    it, and the PEEK ledge creeps under a CONSTANT LOAD — the one-dimension chain would no longer be true.

    CAN show: the initial clamp the bayonet must deliver for the rim to stay a datum, for a given lift force, and
    whether the titanium lug root (`73`) carries that clamp.
    CANNOT show: the O-ring reaction (no home in canon — a generous bound stands in); the clamp a bayonet actually
    delivers (the collar and its lug ramp are not modelled); the PEEK ledge under the lug (its geometry is not
    modelled either); the temperature dependence of the relaxation floor (an interim literature value).
    """
    faces = seal_faces()
    area = applied["rim_contact_area_mm2"]
    pogo = POGO_SPRING_FORCE_N * POGO_PIN_COUNT
    f_t = PEEK_RELAX_FLOOR + (1.0 - PEEK_RELAX_FLOOR) * math.exp(-RIM_SERVICE_YEARS / PEEK_RELAX_TAU_YEARS)
    lift = {"pogo_pair_only": pogo, "with_generous_o_ring": pogo + GENEROUS_ORING_BOUND_N}
    need = {k: v / f_t for k, v in lift.items()}
    c73 = OUT_DIR / "collar_wall_inversion.json"
    lug_cap = (json.loads(c73.read_text(encoding="utf-8"))["verdict"]["capacity_at_print_floor_N"]
               if c73.exists() else None)
    worst = need["with_generous_o_ring"]
    lug_line = (f"the titanium lug root carries {lug_cap:.0f} N at the print floor ({lug_cap / worst:.1f}×, `73`), "
                if lug_cap else "the lug-root capacity is not cached (`73` not run), ")
    return {
        "frame": "DIMENSIONAL — the rim is a datum while the bayonet clamp exceeds the lift force; then constant "
                 "strain, the stress relaxes and the geometry stays (01_01 §4.2, Correction A)",
        "relax_floor": PEEK_RELAX_FLOOR,
        "relax_tau_years": PEEK_RELAX_TAU_YEARS,
        "service_years": RIM_SERVICE_YEARS,
        "relax_fraction_at_service": f_t,                     # unrounded: 87 and 88 compute from it (89 left with Б2 step 2a)
        "pogo_pair_force_N_upper_bound": pogo,                # unrounded: 88 computes the lift from it (89 left with Б2 step 2a)
        "o_ring_force_N": None,
        "o_ring_generous_bound_N_assumed": GENEROUS_ORING_BOUND_N,
        "required_initial_clamp_N": need,                     # unrounded: 87 computes from it
        "lug_root_capacity_N_from_73": lug_cap,
        "lug_root_margin_x_over_required": round(lug_cap / worst, 1) if lug_cap else None,
        "rim_contact_area_mm2": round(area, 1),
        "seat_bearing_MPa_at_required_clamp": round(worst / area, 3),
        "missing_datum": "the O-ring compression load (no home in canon), the clamp the bayonet delivers (collar and "
                         "lug ramp not modelled) and the PEEK ledge under the lug (geometry not modelled) — the first "
                         "is bounded generously, the other two are what this requirement is HANDED to.",
        "verdict": f"CONDITIONAL — no creep member is warranted in the Z-chain for the rim IF the bayonet clamps it "
                   f"onto the flange face with an initial force of at least {worst:.0f} N (lift = pogo pair "
                   f"{pogo:.2f} N + a generous {GENEROUS_ORING_BOUND_N:.0f} N for the unmeasured O-ring, divided by "
                   f"the {RIM_SERVICE_YEARS:.0f}-year relaxation fraction {f_t:.2f}); {lug_line}while the PEEK ledge "
                   f"under the lug is not modelled. No artefact specifies that clamp yet: a bayonet without it lets "
                   f"the O-ring lift the radome onto the lug ledge, where PEEK creeps under a constant load and the "
                   f"one-dimension O-ring chain stops being true.",
        "skirt_note": faces["skirt"]["note"],
    }


def collar_radial_budget(boss: dict) -> dict:
    """(1) The rim-boss ceiling MINUS the wall of the ratified collar — a wall no artefact specifies.

    ⚖️ 2026-09-11 put the lugs on a raised collar grown in the SOCKET band (02_02 §4.4), and the verdict
    names its own price: the ≤Ø ceiling «shrinks by the collar wall». No CEM field and no canon row gives
    that wall, so it is NOT typed here; the ceiling comes back as a function of it.

    ⚠️ The sentence that used to stand here — «no bayonet load model gives that wall» — is stale since
    2026-10-01: `73_collar_wall_inversion` is that model. It does not hand us a number (the retention FORCE
    still has no home, 02_02 §4.1), but it answers what SIZES the wall, and the answer changes how this row
    reads: strength does not size it, printability does (⊕ 2026-10-13: at the nominal squeeze — at the window top `88`
    asks more, a conditional root-package member, ⚖️ founder 2026-10-13, 02_02 §4.4; this script and its cache stay
    frozen until the root package re-runs them) — so the loosest row below is no longer merely the
    loosest bound, it is the governing one, subject to the DRAINAGE requirement that the same model made
    mandatory (confined ice needs ~6.6 mm against the 1.6 mm socket pocket). Verdict home: 02_02 §4.4.
    """
    slot_clear = cem("radome")["slot_clearance_mm"]
    design_to = boss["design_to_mm"]
    rows = []
    for t in (SLM_MIN_WALL_DEFAULT_MM, 0.5, 1.0, 1.5, 2.0):
        rows.append({"collar_wall_mm": t,
                     "ceiling_mm": round(design_to - 2.0 * t, 2),
                     "ceiling_mm_if_collar_needs_running_clearance": round(design_to - 2.0 * (t + slot_clear), 2)})
    return {
        "closed_form": "board_dia <= design_to - 2*collar_wall",
        "design_to_mm": design_to,
        "printability_floor_mm": SLM_MIN_WALL_DEFAULT_MM,
        "loosest_ceiling_any_collar_mm": rows[0]["ceiling_mm"],
        "rows": rows,
        "missing_datum": "collar wall thickness — still no CEM field and no canon row, and the bayonet retention "
                         "FORCE still has no home. ⚠️ But since 2026-10-01 that no longer BLOCKS the wall: "
                         "`73_collar_wall_inversion` asked the question by inversion and found strength does not "
                         "size it (lug-root shear already carries 457 N at the 0.2 mm print floor, 4.6x the "
                         "deliberately generous 100 N bound of `rim_datum_creep`) — printability does, plus the "
                         "DRAINAGE requirement, because confined ice cannot be survived by any wall that fits "
                         "the socket band. Owner of the number was the collar implementation leg (00_07 HW.33, cut 2026-12-19) "
                         "and the lug/Z redesign (HW.8, narrowed away 2026-12-14); the collar left with the flange in "
                         "Б2, so whether a wall term survives is an input of the capsule-mount submission (00_07 "
                         "DOC-T.131); the VERDICT stood in 02_02 §4.4 (a tombstone, body at tag pre-b2-cut-2026-12-04)",
        "readings": "the verdict says the ceiling shrinks by the WALL (column ceiling_mm, ZERO running clearance — "
                    "no longer physical: model 82 gives a floor of 30–37 µm a side, 02_02 §4.4). The collar needs a "
                    "running clearance c, so the ceiling is design_to − 2·(wall + c); the second column uses this "
                    "script's 0.3 placeholder for c. Every route row 82 models (0.082–0.218 mm, ours until the vendors "
                    "answer) lies below it, but a vendor row could exceed it, so it is a placeholder, not a bound. The "
                    "flange route is CNC-from-bar or SLM + mandatory "
                    "HIP (ratified 2026-09-18, 00_07 HW.23), so this print floor binds the SLM route only.",
    }


def crown_inner_height_mm(r_mm: float, radome: dict, crown: bool) -> float:
    """Internal height over the rim plane at radius r — under the SHIPPED flat crown or the retired hemisphere.

    The cavity is a cylinder of `cavity_height_mm` under a cap; the cap's inner surface is the outer one
    offset by the wall, so the crown's inner edge round is R − wall, centred on the outer round's radius.
    ⚠️ A uniform wall under the crown is the READING of «стінка купола лишається 2.0» — the verdict names
    the outer round only. With branch (а) the rim sits on the flange face, so this is height over that face.
    """
    cav, wall = radome["cavity_height_mm"], radome["wall_thickness_mm"]
    dome_r = radome["dome_diameter_mm"] / 2.0
    if not crown:
        r_in = dome_r - wall
        return cav + math.sqrt(max(r_in * r_in - r_mm * r_mm, 0.0))
    crown_r = crown_edge_r_mm(radome)
    round_in = crown_r - wall
    d = r_mm - (dome_r - crown_r)
    if d <= 0.0:
        return cav + round_in
    return cav + math.sqrt(max(round_in * round_in - d * d, 0.0))


def vertical_stack_budget(boss: dict) -> dict:
    """(2) Does the board stack fit UNDER the ratified crown, with the stack as the BOM specifies it?

    The block over the flange face is GAP_PZ + FR4 + B2B + FR4 + whatever stands on top of the RF deck, and
    the rows are FR4 × B2B: nothing stands under the Power Deck but the pogo gap.
    Provenance: until 2026-09-29 the rows also carried a piezo PLACEMENT axis (pad beside ⊥ under the piezo ×
    three candidates), and ⚖️ 2026-09-22 (HW.30) ratified `pad_beside_piezo` on this very budget; the piezo was
    then cut (⚖️ 2026-09-29, 02_01 §6) and the axis lost its subject. The no-piezo stack IS the former
    `pad_beside_piezo` row — the pad filled GAP_PZ and the piezo stood outside the stack — so every number here
    is that row's, unchanged; the rejected rows are a dated record in canon (02_02 §3.5), not an input.
    Re-measure when the crown or `cavity_height_mm` moves, or when the RF front-end gets P/Ns (2026-09-30: the tallest member is
    the antenna NN02-224 at 2.4 — pos. 19 bounded ≤ 1.10 by rf_switch_shortlist; the 2.5 module bound is retired;
    2026-10-05: pos. 17 bounded ≤ 0.6 by the ABS06 outline drawing, so the antenna stays the tallest;
    2026-10-06: P/N → ABS06-107, whose drawing gives the same H ≤ 0.6).
    Tolerance is reported against TWO chain readings, because the TOP clearance is not the gap chain: the
    spacer holds the BOTTOM gap, so the top absorbs the stack's own variation, and whether the flange DMLS
    term enters depends on whether crown and spacer share the flange face as datum (branch (а) flat rim says
    they do). Neither reading is derived from a drawing — both are named, and the worst case rides along.
    """
    radome = cem("radome")
    r_edge = boss["design_to_mm"] / 2.0
    h = {"crown_centre": crown_inner_height_mm(0.0, radome, True),
         "crown_at_board_ceiling_edge": crown_inner_height_mm(r_edge, radome, True),
         "hemisphere_centre_today": crown_inner_height_mm(0.0, radome, False),
         "hemisphere_at_board_ceiling_edge_today": crown_inner_height_mm(r_edge, radome, False)}
    tol = {"tol_pz_rss_as_quoted_02_02": rss(list(TOL_PZ.values())),
           "top_chain_rss_flange_face_datum": rss([v for k, v in TOL_PZ.items() if k != "DMLS_Ti"]
                                                  + [SPACER_STEP / 2.0]),
           "tol_pz_worst_case": sum(TOL_PZ.values())}

    def row(fr4: float, b2b: float) -> dict:
        underside = GAP_PZ
        rf_top = underside + 2.0 * fr4 + b2b
        room_c = h["crown_centre"] - rf_top
        after = {k: round(room_c - v, 3) for k, v in tol.items()}
        return {
            "fr4_mm": fr4, "b2b_mm": b2b,
            "b2b_is_named_alternative": bool(abs(b2b - B2B_STACK_ALT_MM) < 1e-9),
            "fr4_is_bom": bool(abs(fr4 - FR4_THICKNESS_MM) < 1e-9),
            "board_underside_over_flange_mm": round(underside, 3),
            "pogo_protrusion_required_mm": round(underside + 0.60 * POGO_TRAVEL, 3),
            "rf_deck_top_over_flange_mm": round(rf_top, 3),
            "antenna_z_over_ti_mm": round(rf_top, 3),
            "rf_meets_canon_floor_8": bool(rf_top >= RF_Z_CANON_FLOOR_MM),
            "rf_below_hfss_trigger_10": bool(rf_top < RF_Z_HFSS_TRIGGER_MM),
            "rf_meets_cem_design_point_12": bool(rf_top >= RF_ANT_TI_CLEARANCE_MIN),
            "room_over_rf_deck_centre_mm": round(room_c, 3),
            "room_over_rf_deck_at_board_edge_mm": round(h["crown_at_board_ceiling_edge"] - rf_top, 3),
            "room_after_tolerance_mm": after,
            "tallest_bom_part_fits_on_top": {k: bool(v >= RF_DECK_TALLEST_BOM_PART_MM) for k, v in after.items()},
            # Per-candidate, because the two antenna branches differ by 3 mm and reading one number for
            # «the tallest part» hid exactly that spread. Kept per-candidate AFTER the ⚖️ 2026-09-22
            # rejection too: the rejected row is what makes the verdict re-measurable (00_07 HW.17).
            "rf_deck_top_part_fits": {part: {k: bool(v >= h) for k, v in after.items()}
                                      for part, h in RF_DECK_TOP_PART_MM.items()},
            # The B2B gap's own occupant (00_07 HW.37): the EDLC sits between the decks, so the gap height
            # IS its ceiling. No tolerance is subtracted — the gap is set by the connector stack itself.
            "edlc_fits_in_b2b_gap": {part: bool(h <= b2b) for part, h in EDLC_HEIGHT_MM.items()},
        }

    rows = [row(fr4, b2b) for fr4 in (FR4_THICKNESS_MM, FR4_THICKNESS_UNSOURCED_MM)
            for b2b in (*B2B_STACK_MM, B2B_STACK_ALT_MM)]
    bom = [r for r in rows if r["fr4_is_bom"] and not r["b2b_is_named_alternative"]]
    alt = next(r for r in rows if r["fr4_is_bom"] and r["b2b_is_named_alternative"])

    def span(sel: list[dict], key: str) -> list[float]:
        return [min(r[key] for r in sel), max(r[key] for r in sel)]

    rss_key = "tol_pz_rss_as_quoted_02_02"
    return {
        "inputs_mm": {"gap_pz": GAP_PZ, "fr4_bom": FR4_THICKNESS_MM, "fr4_unsourced_contrast": FR4_THICKNESS_UNSOURCED_MM,
                      "b2b_bom": list(B2B_STACK_MM), "b2b_named_alternative": B2B_STACK_ALT_MM,
                      "tallest_rf_deck_bom_part": RF_DECK_TALLEST_BOM_PART_MM,
                      "crown_edge_r_shipped": crown_edge_r_mm(radome), "board_ceiling_radius": round(r_edge, 3)},
        "internal_height_mm": {k: round(v, 3) for k, v in h.items()},
        "tolerance_readings_mm": {k: round(v, 3) for k, v in tol.items()},
        "rows": rows,
        "summary": {
            "bom_rf_deck_top_mm": span(bom, "rf_deck_top_over_flange_mm"),
            "bom_room_centre_mm": span(bom, "room_over_rf_deck_centre_mm"),
            "tallest_bom_part_fits_on_top_any_bom_row_rss_as_quoted": any(
                r["tallest_bom_part_fits_on_top"][rss_key] for r in bom),
            "alt_b2b_lever": {"buys_height_mm": round(B2B_STACK_MM[0] - B2B_STACK_ALT_MM, 2),
                              "antenna_z_mm": alt["antenna_z_over_ti_mm"],
                              "below_hfss_trigger_10": alt["rf_below_hfss_trigger_10"]},
        },
        "missing_datum": "which side of the RF deck carries its tallest part (the antenna since 2026-09-30); the Power-Deck top-side and RF-deck "
                         "bottom-side contents inside the B2B gap — judged ONLY for the EDLC candidates the tree "
                         "names (edlc_fits_in_b2b_gap), every other occupant of that gap is still unjudged",
        "edlc_in_b2b_gap": {"heights_mm": dict(EDLC_HEIGHT_MM),
                            "ceiling": "the gap height itself; no tolerance subtracted and no mounting standoff, "
                                       "solder or clearance-to-neighbour modelled — a True here means «the part is "
                                       "shorter than the gap», never «it fits the layout» (00_07 HW.37)"},
        "rf_deck_top_parts": {"heights_mm": dict(RF_DECK_TOP_PART_MM),
                              "ceiling": "the ceramic-SMD branch is REJECTED (⚖️ 2026-09-22, 02_01 §5.2), so the "
                                         "part that actually stands there is the antenna NN02-224 (2.4) since 2026-09-30 — pos. 19 is "
                                         "bounded ≤ 1.10 mm across every candidate (rf_switch_shortlist), so the 2.5 module bound "
                                         "(a part that is off the board) is retired. ⛔ The CARRIER half "
                                         "of that same verdict fell the same day: NN03-310 is 30.0 mm LONG, longer than "
                                         "the Ø25 flange (Ø29.8 since 2026-09-30 — still shorter than 30.0), so there is no named carrier today (00_07 HW.17, 02_01 §5.2). "
                                         "This row is unaffected because the two candidates that fit a ≤Ø15.57 outline (≤Ø20.37 since the root) — among the SEVEN families "
                                         "the vendor's product page lists, the perimeter this pass read — "
                                         "(1.0 and 2.4 mm) is shorter than the module — the vertical answer survives its "
                                         "own premise. Both antenna rows are kept as EVIDENCE, neither is a live option"},
        "ceiling": "⛔ judges the block OVER the flange face under the ratified crown only — of the B2B gap's own "
                   "contents ONLY the named EDLC candidates, not the radial fit (collar_radial_budget), not the RF acceptance floor (settled by a "
                   "mock-up measurement, ⚖️ 2026-09-17, 02_01 §5.3).",
    }


def report_row(a: dict) -> str:
    def mark(v, win):
        return "OK " if win[0] <= v <= win[1] else "!! "
    return (f"  {a['label']:<22s} pogo {a['pogo_pct']*100:5.1f}% {mark(a['pogo_pct'], POGO_WIN)} "
            f"O-ring {a['oring_pct']*100:5.1f}% {mark(a['oring_pct'], ORING_WIN)} "
            f"{'PASS' if a['pass'] else 'FAIL'}")


def main() -> int:
    banner("Z-stack tolerance (2-spring: pogo, O-ring) — the pre-Б2 anchor record (HW.8.7 left with the HW.8 narrowing)")

    pz_rss, pz_wc = rss(list(TOL_PZ.values())), sum(TOL_PZ.values())
    or_rss, or_wc = rss(list(TOL_OR.values())), sum(TOL_OR.values())
    print(f"  Shared Power↔Zone3 gap tol:  RSS ±{pz_rss:.2f}  worst-case ±{pz_wc:.2f} mm  (DMLS Ti ±0.30 dominates)")
    print(f"  O-ring gap tol:              RSS ±{or_rss:.2f}  worst-case ±{or_wc:.2f} mm")
    print(f"  Windows — pogo {POGO_WIN[0]*100:.0f}-{POGO_WIN[1]*100:.0f}% (Δ{(POGO_WIN[1]-POGO_WIN[0])*POGO_TRAVEL:.2f}mm) · "
          f"O-ring {ORING_WIN[0]*100:.0f}-{ORING_WIN[1]*100:.0f}% (Δ{(ORING_WIN[1]-ORING_WIN[0])*ORING_CS:.2f}mm)")

    banner("Un-mitigated (raw DMLS-dominated stack)")
    unmit = [
        assess("nominal", 0.0, 0.0),
        assess("RSS +", +pz_rss, +or_rss), assess("RSS -", -pz_rss, -or_rss),
        assess("worst-case +", +pz_wc, +or_wc), assess("worst-case -", -pz_wc, -or_wc),
    ]
    for a in unmit:
        print(report_row(a))
    raw_ok = all(c["pass"] for c in unmit)
    print(f"  → un-mitigated {'PASS' if raw_ok else 'FAIL — mitigation required'}")

    # ── Mitigation escalation: each lever shrinks the residual until both windows hold ──
    banner("Mitigation escalation (spacer removes measured DMLS+PCB+B2B; bayonet hard-stop halves CNC)")

    def residual(bayonet: bool, spacer: bool, step: float = SPACER_STEP) -> tuple[float, float]:
        """Residual gap tolerance (±) after levers, for the SHARED gap: bayonet hard-stop → deterministic
        engagement (CNC 0.10→0.05); spacer → only CNC + spacer half-step survive (measured stack removed).
        The O-ring chain is untouched by either lever since branch (а): the rim is a datum on the flange
        face while the bayonet CLAMPS it there (`rim_datum_creep` states the minimum initial clamp it needs — no
        part delivers it yet), so its residual is the machined groove depth alone, whatever height the bayonet seats at."""
        cnc_pz = 0.05 if bayonet else TOL_PZ["CNC_radome"]
        res_or = rss(list(TOL_OR.values()))
        if spacer:
            return rss([cnc_pz, step / 2]), res_or
        return rss([v for k, v in TOL_PZ.items() if k != "CNC_radome"] + [cnc_pz]), res_or

    escalation = []
    final_label = None
    for label, bayo, spac, step in [("L1 spacer only", False, True, SPACER_STEP),
                                    ("L2 spacer + bayonet hard-stop", True, True, SPACER_STEP),
                                    (f"L3 spacer {SPACER_STEP_FINE:g} mm + bayonet hard-stop", True, True, SPACER_STEP_FINE)]:
        rp, ro = residual(bayo, spac, step)
        ecases = [assess("nominal", 0.0, 0.0), assess("residual +", rp, ro), assess("residual -", -rp, -ro)]
        ok = all(c["pass"] for c in ecases)
        print(f"  {label}:  Power↔Zone3 ±{rp:.2f}  O-ring ±{ro:.2f} mm")
        for c in ecases[1:]:
            print(report_row(c))
        print(f"    → {'PASS — both windows hold' if ok else 'FAIL'}")
        escalation.append({"label": label, "residual_pz": carried_um(rp), "residual_pz_raw": rp, "residual_or": round(ro, 3),
                           "cases": ecases, "pass": ok})
        if ok and final_label is None:
            final_label = label
    mit_ok = final_label is not None

    # ── Parker face-seal reconciliation (00_07 HW.33) ──
    # The chain used to centre the O-ring at 20 %, which sat BELOW the Parker face-seal floor once the
    # residual band was applied. The question the (then open) ⚖️ asked was whether that forces a documented
    # deviation from Parker — so instead of judging that nominal, derive the nominal that satisfies BOTH
    # windows and report what it costs. That nominal (24.5 %) is RATIFIED and, since 2026-09-14, APPLIED:
    # GAP_OR is the flange groove depth at it. The 20 % figures are re-derived below as the record of the
    # move, never as a live input. The O-ring has its own chain (TOL_OR), so nothing here touches pogo.
    banner("Parker face-seal reconciliation — the ratified nominal, and the chain it now rides")
    _, res_or_final = residual(True, True)
    half_pct = res_or_final / ORING_CS
    half_pct_pre = rss([0.05, SPACER_STEP / 2]) / ORING_CS   # the pre-(а) residual: CNC rim after hard-stop ⊕ spacer half-step
    pre_lo, pre_hi = 0.20 - half_pct_pre, 0.20 + half_pct_pre
    lo_both = max(ORING_WIN[0], ORING_WIN_PARKER_FACE[0])
    hi_both = min(ORING_WIN[1], ORING_WIN_PARKER_FACE[1])
    nominal_both = (lo_both + hi_both) / 2.0
    band_lo, band_hi = nominal_both - half_pct, nominal_both + half_pct
    fits_both = band_lo >= lo_both and band_hi <= hi_both
    gap_or_new = ORING_CS * (1.0 - nominal_both)
    applied_nominal = abs(gap_or_new - GAP_OR) < 1e-9
    print(f"  Residual O-ring band on the applied one-term chain (±{DEPTH_TOL_ASKED} depth, asked): ±{half_pct*100:.2f} pp of squeeze")
    print(f"  (pre-(а) chain, hard-stop + spacer on the two-contributor pair: ±{half_pct_pre*100:.2f} pp; at its 20 % nominal "
          f"{pre_lo*100:.1f}-{pre_hi*100:.1f} % → industry {'OK' if pre_lo >= ORING_WIN[0] and pre_hi <= ORING_WIN[1] else 'FAIL'}, "
          f"Parker face {'OK' if pre_lo >= ORING_WIN_PARKER_FACE[0] and pre_hi <= ORING_WIN_PARKER_FACE[1] else 'FAIL'})")
    print(f"  Windows intersect at {lo_both*100:.0f}-{hi_both*100:.0f} % → "
          f"centring the band there means a {nominal_both*100:.1f} % nominal")
    print(f"  At that nominal:              {band_lo*100:.1f}-{band_hi*100:.1f} %  → "
          f"{'BOTH windows hold' if fits_both else 'still outside — a deviation IS required'}")
    print(f"  Applied in CAD: {'YES' if applied_nominal else 'NO'} — GAP_OR (flange groove depth) = {GAP_OR:.3f} mm; the pre-(а) 20 % chain "
          f"seated the rim at {GAP_OR_PRE_BRANCH_A:.3f}, i.e. the move was {abs(GAP_OR_PRE_BRANCH_A - gap_or_new)*1000:.0f} µm. "
          "Pogo rides a DIFFERENT chain (TOL_PZ) and did not move.")

    # ── Gland geometry: does the ratified seal FIT the face that closes on it? (00_07 HW.33) ──
    # ⚠️ Declared ceiling: this section judges the gland and the faces, not the 2-spring stack, so it
    # deliberately does NOT move the exit code — that stays the 2-spring assessment above. Reading a
    # green run as "the gland is fine" is exactly the mis-read this note exists to stop.
    banner("Gland geometry — the ratified depth needs a WIDTH, and the width needs a FACE")
    gland = gland_verdict()
    boss = rim_boss_radial_budget()
    applied = applied_gland()
    budget = depth_tolerance_budget()
    rim = rim_datum_creep(applied)

    print(f"  O-ring CS {ORING_CS} mm → section area {gland['ring_area_mm2']:.3f} mm²; "
          f"ratified squeeze {ORING_SQUEEZE_RATIFIED*100:.1f} % → groove depth {gland['depth_mm']:.3f} mm")
    for k, v in gland["required_width_mm"].items():
        print(f"    gland fill ≤ {k:<4s} → groove width ≥ {v:.3f} mm")
    print("  Face available to close on that groove, per MATE-Ø candidate:")
    for name, c in gland["candidates"].items():
        verdict = "fits" if c["face_seal_possible"] else "DOES NOT FIT"
        print(f"    {name:<8s} land {c['land_mm']:.2f} mm → residual {c['residual_after_groove_mm']:+.2f} mm  {verdict}")
    print(f"    ⚠️ skirt: {gland['faces']['skirt']['note']}")
    print("  If the cord is the problem rather than the wall, the smaller standard cords:")
    for k, v in gland["smaller_cord_options"].items():
        print(f"    {k}: depth {v['depth_mm']:.3f}  width@85% {v['width_at_85pct_mm']:.3f}  "
              f"land left on the asis rim {v['land_left_on_asis_rim_mm']:+.3f} mm")

    print(f"\n  APPLIED gland (branch (а), 2026-09-14, read back off both manifests): flange groove "
          f"{applied['flange_groove_width_mm']:.3f} × {applied['flange_groove_depth_mm']:.3f} at r {applied['flange_groove_r_mm']}")
    print(f"    radome seal land r {applied['radome_seal_land_r_mm']} (margin {applied['seal_land_margin_mm']} each side) · "
          f"socket pocket r {applied['socket_pocket_r_mm']} (skin {applied['socket_skin_mm']:.2f}) · rim cavity Ø{applied['rim_cavity_mm']:.2f}")
    print(f"    rim contact area {applied['rim_contact_area_mm2']:.1f} mm² (boss − groove − {cem('radome')['bayonet_lugs']} slot openings "
          f"of {applied['entry_slot_opening_mm2_each']:.2f} each)")

    print(f"\n  Depth-tolerance BUDGET: the whole O-ring chain must stay "
          f"within ±{budget['total_gap_budget_half_width_mm']*1000:.0f} µm")
    print(f"    ({budget['half_band_pct_points']:.2f} pp of squeeze either side of the "
          f"{budget['nominal_pct']:.1f} % nominal, inside the {budget['intersection_window_pct']} % window)")
    cm = budget["chain_as_modelled"]
    print(f"    chain as modelled: {cm['contributors_mm']} → RSS ±{cm['rss_mm']*1000:.0f} µm = {cm['over_budget_x']:.2f}× budget, "
          f"leaving ±{cm['flatness_left_rss_mm']*1000:.0f} µm (RSS) for the flatness of BOTH mating faces — a named missing datum")
    cp = budget["chain_pre_branch_a"]
    print(f"    (retired pre-(а) pair {cp['contributors_mm']} → RSS ±{cp['rss_mm']*1000:.0f} µm = {cp['over_budget_x']:.2f}× budget — never fitted)")

    req = rim["required_initial_clamp_N"]
    print(f"\n  PEEK rim as a datum (⊂ correction (1)), DIMENSIONAL frame: relaxation fraction at "
          f"{rim['service_years']:.0f} yr = {rim['relax_fraction_at_service']:.2f}")
    print(f"    required INITIAL bayonet clamp: ≥ {req['pogo_pair_only']:.1f} N for the pogo pair alone, "
          f"≥ {req['with_generous_o_ring']:.1f} N with a generous {rim['o_ring_generous_bound_N_assumed']:.0f} N O-ring")
    if rim["lug_root_capacity_N_from_73"]:
        print(f"    titanium lug root ({'`73`'}): {rim['lug_root_capacity_N_from_73']:.0f} N → "
              f"{rim['lug_root_margin_x_over_required']:.1f}× the requirement; the PEEK ledge under the lug is NOT modelled")
    print("    → no creep member for the rim IF the bayonet delivers that clamp — a requirement handed to the collar, "
          "not a verdict about a built part")

    # ── Board budget handed to HW.9 (00_07 HW.33 leg 2026-09-14) ──
    # ⚠️ Same declared ceiling as the gland block: an envelope for a layout that does not exist yet, so it
    # does NOT move the exit code.
    banner("Board budget handed to HW.9 — collar wall (radial) and the block under the crown (vertical) — the pre-Б2 "
           "record (HW.9 root package removed 2026-12-14)")
    collar = collar_radial_budget(boss)
    vert = vertical_stack_budget(boss)
    print(f"  (1) Radial: board Ø ≤ {collar['design_to_mm']:.2f} − 2·collar_wall, and no artefact gives the wall:")
    for r in collar["rows"]:
        print(f"      wall {r['collar_wall_mm']:.2f} → Ø ≤ {r['ceiling_mm']:.2f}   "
              f"(Ø ≤ {r['ceiling_mm_if_collar_needs_running_clearance']:.2f} at the 0.3 placeholder clearance; route rows — model 82)")
    print(f"      → the loosest ceiling ANY collar can leave at ZERO clearance (not physical — model 82): Ø{collar['loosest_ceiling_any_collar_mm']:.2f} "
          f"(the {collar['printability_floor_mm']:.1f} mm print floor, SLM branch only)")
    ih, tr = vert["internal_height_mm"], vert["tolerance_readings_mm"]
    rss_key = "tol_pz_rss_as_quoted_02_02"
    print(f"  (2) Vertical: {ih['crown_centre']:.2f} mm over the flange face under the ratified crown "
          f"({ih['crown_at_board_ceiling_edge']:.2f} at the Ø{collar['design_to_mm']:.2f} edge; "
          f"{ih['hemisphere_centre_today']:.2f} under today's hemisphere)")
    print("      tolerance readings: " + " · ".join(f"{k} ±{v:.2f}" for k, v in tr.items()))
    print(f"      FR4 {FR4_THICKNESS_MM:.1f} (BOM) rows — RF-deck top over the flange · room over it · after ±{tr[rss_key]:.2f} · "
          f"tallest RF-deck part ({RF_DECK_TALLEST_BOM_PART_MM:.1f}, antenna NN02-224) on top  [* = the BOM's named B2B alternative]")
    for r in vert["rows"]:
        if not r["fr4_is_bom"]:
            continue
        tag = f"B2B {r['b2b_mm']:>4.1f}{'*' if r['b2b_is_named_alternative'] else ' '}"
        print(f"      {tag} top {r['rf_deck_top_over_flange_mm']:5.2f}  room {r['room_over_rf_deck_centre_mm']:+5.2f}  "
              f"→ {r['room_after_tolerance_mm'][rss_key]:+5.2f}  "
              f"{'fits' if r['tallest_bom_part_fits_on_top'][rss_key] else 'NO'}")
    s = vert["summary"]
    print(f"  → tallest RF-deck part (antenna NN02-224, {RF_DECK_TALLEST_BOM_PART_MM:.1f}) on the RF-deck TOP, any BOM row: {s['tallest_bom_part_fits_on_top_any_bom_row_rss_as_quoted']}")
    # ⛔ Print every candidate, not just the module. The ceramic branch is rejected (⚖️ 2026-09-22), but the
    # rejected row is what makes the verdict re-measurable, and printing only the module would repeat, on the
    # operator's screen, exactly the substitution this axis was added to end (00_07 HW.17).
    bom_rows = [r for r in vert["rows"] if r["fr4_is_bom"]]
    for part, h in RF_DECK_TOP_PART_MM.items():
        ok = [r for r in bom_rows if r["rf_deck_top_part_fits"][part][rss_key]]
        where = "no BOM row" if not ok else (
            "every BOM row" if len(ok) == len(bom_rows) else
            " / ".join(sorted({f"B2B {r['b2b_mm']:g}" for r in ok})))
        print(f"      on-top candidate {part:<38s} {h:>4.1f} mm → fits in: {where}")
    print("      B2B gap occupants (EDLC, 00_07 HW.37): " + " · ".join(
        f"{k} {'fits' if all(r['edlc_fits_in_b2b_gap'][k] for r in bom_rows) else 'NO (some rows)'}"
        for k in EDLC_HEIGHT_MM))

    banner("Verdict")
    print(f"  Un-mitigated: {'holds' if raw_ok else 'FAILS — RSS exceeds the narrowest window'} → spacer MANDATORY (02_02 §3.5).")
    print(f"  Minimum mitigation that holds: {final_label or 'NONE in ladder — widen O-ring CS / bigger pogo travel'} — this "
          f"chain's own windows (outer pads, O-ring); the design's minimal mitigation, the centre pad included, is "
          f"'{escalation[-1]['label']}' (⚖️ 2026-10-21; `104`, which priced it, left with Б2).")
    print("  🔑 Bayonet (not thread) hard-stop halves the CNC residual on the SHARED gap; the O-ring no longer rides it —")
    print("     its Z is the flat rim ON the flange face (branch (а)), so the seal holds on the machined depth alone —")
    print("     while the bayonet CLAMPS the rim there (rim_datum_creep: the minimum initial clamp, delivered by no part yet; without it the lugs set the squeeze).")
    print(f"  RF: antenna↔Ti ≥ {RF_ANT_TI_CLEARANCE_MIN:.0f} mm = OUR working floor, NOT a canon requirement "
          "(02_01 §5.3 asks ≥8, 10-15 desirable, HFSS below 10; acceptance = a mock-up at Z 5/8/12, ⚖️ 2026-09-17).")

    out = {
        "method": "1D linear tolerance chain (RSS + worst-case), 2-spring blind-mate Z-stack",
        "springs": {
            "pogo": {"travel_mm": POGO_TRAVEL, "free_mm": round(POGO_FREE, 3), "window_pct": POGO_WIN},
            "oring": {"cs_mm": ORING_CS, "window_pct": ORING_WIN,
                      "window_pct_parker_face": ORING_WIN_PARKER_FACE},
        },
        "shared_gap_note": "pogo alone rides the Power↔Zone3 gap; O-ring on Radome-rim↔Zone3. The gap's 0.65 mm is a "
                           "DESIGN TARGET, not a part dimension: it was chosen to seat the modelled acoustic pad at 35 %, "
                           "the pad left with the piezo (⚖️ 2026-09-29, 02_01 §6), and it stays because the vertical "
                           "budget is computed at it — moving it is a layout lever (00_07 HW.9)",
        "nominal_gaps_mm": {"power_zone3": GAP_PZ, "oring": round(GAP_OR, 3)},
        "tolerance_mm": {
            "power_zone3": {"contributors": TOL_PZ, "rss": round(pz_rss, 3), "worst_case": round(pz_wc, 3)},
            "oring": {"contributors": TOL_OR, "rss": round(or_rss, 3), "worst_case": round(or_wc, 3)},
        },
        "unmitigated": {"cases": unmit, "pass": raw_ok},
        "mitigation_escalation": escalation,
        "min_mitigation_pass": final_label,
        "min_mitigation_pass_reads": "this chain's own windows (the outer pads at one temperature, the O-ring); the design's "
                                     "minimal mitigation — see minimal_mitigation_ratified",
        "minimal_mitigation_ratified": {"label": escalation[-1]["label"], "pass_52_windows": escalation[-1]["pass"],
                                        "centre_pad": "priced by 104 (removed with Б2 step 2a; its cache, at tag pre-b2-cut-2026-12-04: by_span.18.window_side, the L2-with-finer-step "
                                                      "rows); the pin's own height is outside this chain (00_07 HW.8.7, narrowed away 2026-12-14)",
                                        "ground": "⚖️ founder 2026-10-21, 02_02 §3.5: the centre pad's thermal travel and "
                                                  "the sway on it, priced by 104 (00_07 HW.43) [+ 2026-12-21: 104 left with Б2 step 2a, "
                                                  "HW.43 archived 2026-12-19]"},
        "parker_face_reconciliation": {
            "residual_half_width_pct_points": round(half_pct * 100, 2),
            "residual_half_width_pct_points_pre_branch_a": round(half_pct_pre * 100, 2),
            "band_at_pre_branch_a_20pct_nominal": [round(pre_lo * 100, 1), round(pre_hi * 100, 1)],
            "pre_branch_a_nominal_held_industry": bool(pre_lo >= ORING_WIN[0] and pre_hi <= ORING_WIN[1]),
            "pre_branch_a_nominal_held_parker_face": bool(pre_lo >= ORING_WIN_PARKER_FACE[0]
                                                          and pre_hi <= ORING_WIN_PARKER_FACE[1]),
            "intersection_window_pct": [round(lo_both * 100, 1), round(hi_both * 100, 1)],
            "recommended_nominal_pct": round(nominal_both * 100, 1),
            "band_at_recommended_pct": [band_lo * 100, band_hi * 100],   # unrounded: 88 computes from it
            "recommended_holds_both": bool(fits_both),
            "applied_in_cad": bool(applied_nominal),
            "oring_gap_mm_applied": round(GAP_OR, 3),
            "oring_gap_mm_pre_branch_a": round(GAP_OR_PRE_BRANCH_A, 3),
            "oring_gap_mm_recommended": round(gap_or_new, 3),
            "radome_rim_shift_um": round(abs(GAP_OR_PRE_BRANCH_A - gap_or_new) * 1000, 0),
            "note": "The HW.33 fork was 'accept a documented deviation from Parker OR re-run 52'. The re-run "
                    "said the fork is removable: the two windows intersect at 19-30 %, so centring the nominal "
                    "there puts the whole residual band inside BOTH with symmetric margin. RATIFIED 2026-09-10 "
                    "and APPLIED in CAD 2026-09-14 (branch (а)): the residual band is now the one-term machined "
                    "depth chain (+/-2.81 pp at the +/-0.05 the shop is asked to hold), where the pre-(а) pair "
                    "after hard-stop + spacer read +/-3.97 pp. The O-ring rides its own chain, so pogo is "
                    "untouched."},
        "gland_geometry": gland,
        "rim_boss_radial_budget": boss,
        "applied_gland": applied,
        "depth_tolerance_budget": budget,
        "rim_datum_creep": rim,
        "collar_radial_budget": collar,
        "vertical_stack_budget": vert,
        "rf_constraint": {"antenna_ti_clearance_min_mm": RF_ANT_TI_CLEARANCE_MIN,
                          "note": "geometric (self-owned); a design point, not the acceptance floor — that is "
                                  "settled by a mock-up measurement (⚖️ 2026-09-17, 02_01 §5.3)"},
        "verdict": (f"2-spring Z-stack holds at '{final_label}' — this chain's windows; the design's minimal mitigation is "
                    f"'{escalation[-1]['label']}' (⚖️ 2026-10-21, 02_02 §3.5)"
                    if mit_ok else "no ladder level holds — widen O-ring CS / bigger pogo travel"),
    }
    json_path = OUT_DIR / "z_stack_tolerance.json"
    json_path.write_text(json.dumps(out, indent=2, default=str))
    banner(f"✅ Saved {json_path.relative_to(REPO_ROOT)}")
    return 0 if mit_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
