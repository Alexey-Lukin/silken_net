---
name: in-silico
description: "Use when working on the silken_net in-silico surface (tools/in_silico/, silken_md conda env) — the anchor-mechanics series (Lamé press-fit and thermal stress, pogo Z-stack, O-ring and bayonet clamp, bus wire and liner contact, coaxiality, wood share and sway stress of the printed parts, gyroid ligament, PTFE-GDL membrane breakthrough, EDLC aging + Kirkendall), the capsule thermal envelope and cambium heat/frost, the stem's radio shadow at 868 MHz and bark overgrowth, winter PV autonomy, snow and frost, the stem-face logger, the point dendrometer's support budget, wind and field-strain campaigns, and the synthetic sap recipe (roster: `ls scripts/`). Operational playbook: the script dependency graph, the critical rules (rules.md) and the when-modifying discipline (modifying.md) behind one-line indexes, the citation (DOI-verify) rules, the conda-lock env and the cache-is-SSOT discipline; routes to 00_03 §3.6 + the protocols/ebfc/in_silico canon, does not restate results. Examples: \"порахуй Z-stack tolerance\", \"онови Arrhenius aging модель\", \"press-fit Lamé для Zone1↔2\", \"how cold does the capsule get on a clear winter night\", \"does the stem shadow the 868 MHz link\", \"winter PV autonomy for this aperture\", \"verify a literature constant against Crossref\". ⛔ The EBFC chemistry half (DFT, MD beyond the CI smoke, the enzyme-kinetics scripts, Стаття 1) is cut from the product and deleted from this tree (⚖️ founder 2026-11-22, 01_03 §4; bodies at tag pre-reroot-2026-11-22): no new chemistry runs."
---

# In-Silico Pipeline (anchor mechanics · capsule · radio · PV · dendrometer)

## Critical Rules

**Bodies live in `rules.md` — open it before declaring an anchor dimension, touching the MD smoke,
or quoting a literature constant or a source.** #2–#5 · #16 · #19–#35 except #24: retired DFT/MD gotchas (bodies at tag `pre-reroot-2026-11-22`) · #36–#46: citation rules (→ §Paper Citations) · #47 on: rules appended later, any group. Below is one generated line per rule: the line is the CARRIER; the
mechanism, the incident and the bounds are in the companion. Numbering is append-only — cite
`in-silico §Critical Rules #N` (the section name disambiguates from §When Modifying).

<!-- INSILICO-RULES-INDEX:AUTO — generated from rules.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

0. `conda env list` in a non-interactive shell answers about ITSELF, not about the machine — ask the FILESYSTEM
1. Shared lib is SSOT — every SHARED or canon-mirrored constant, every cache root and `banner()` come from `lib/` and are never redefined locally
2. Retired — DFT/MD: a SMILES fix cascades into every downstream MD run that uses that ligand; body at tag `pre-reroot-2026-11-22`
3. Retired — DFT: never run two heavy jobs on the same CPU; body at tag `pre-reroot-2026-11-22`
4. Retired — DFT: no density_fit() for the heavy metals Os and Ce; body at tag `pre-reroot-2026-11-22`
5. Retired — DFT: level_shift for open-shell transition metals that oscillate; body at tag `pre-reroot-2026-11-22`
6. MD goes NaN at the NVT ramp unless it pre-relaxes at 10K and ramps from 50K in 10K steps
7. MD trajectories are gitignored — commit only the JSON/PNG summaries
8. The CI smoke MD went NaN from BOX SIZE, not RNG — shrink the box (drop disordered tails), never just re-run or raise the iteration cap
9. Declaring an anchor dimension: name the REFERENT, not the number — and if canon gives a RANGE, say which end you took and why
10. A literature constant can be the right NUMBER in the wrong ROLE and of the wrong FORM — and the two errors compound silently
11. A part that enters a stack budget is judged on EVERY axis the envelope constrains, not on the axis the script was built for
12. Two scripts that model ONE physical part describe the same hardware only if they cite the same part number — each can agree with its own document while the pair describes two different parts
13. A THIRD-PARTY instrument writes "I did not measure this" with the SAME value it writes measurements — and nothing in our tree can see it, because the sentinel lives in that tool's code
14. A converged SCF certifies a STATIONARY POINT, not the ground state — the Newton rescue in `dft_singlepoint` converges from wherever the failed SCF stopped, and on an open shell that can be a spin-contaminated state the cache records as `converged: true`
15. A model of how a load TRAVELS between two parts is a list of paths before it is a number — inventory every coupling canon already defines between the two ends, and every load that does not depend on the one you set out to price, before computing any of them
16. Retired — Chemistry: a reduced-cofactor SMILES is a tautomer claim the formula cannot check; body at tag `pre-reroot-2026-11-22`
17. A coupling taken as half the difference of two SCF solutions is a coupling only if the two states are CHARGE-LOCALISED and their difference clears the SCF tolerance — both halves fail silently, and the rate they feed is squared in the first and meaningless in the second
18. A converged GEOMETRY certifies a STATIONARY POINT, not a minimum — and a symmetric start has no gradient out of its symmetry plane, so it converges to the symmetric stationary point, which only a Hessian classifies
19. Retired — DFT: PySCF has no SDD basis, so take lanl2dz and stuttgart_rsc; body at tag `pre-reroot-2026-11-22`
20. Retired — DFT: PySCF does not run wb97x-d, so use plain wb97x; body at tag `pre-reroot-2026-11-22`
21. Retired — DFT: ωB97X Koopmans orbital energies are not redox potentials; body at tag `pre-reroot-2026-11-22`
22. Retired — DFT: the composite adiabatic ΔSCF protocol of the cascade; body at tag `pre-reroot-2026-11-22`
23. Retired — DFT: Cl on the Os complex never meets the GAU displacement criterion; body at tag `pre-reroot-2026-11-22`
24. A PySCF version gap far above the SCF tolerance on a metal-in-PCM cache is a different Hamiltonian, not numerics — read every release in between before naming a cause
25. Retired — DFT: optimise geometry only through the shared dft_optimize wrapper; body at tag `pre-reroot-2026-11-22`
26. Retired — DFT: spin parity follows the electron count of the molecule; body at tag `pre-reroot-2026-11-22`
27. Retired — DFT: never put H⁺ or H₃O⁺ into the PCM continuum; body at tag `pre-reroot-2026-11-22`
28. Retired — MD: GAFF renames FAD and a truncated flavin can come out odd; body at tag `pre-reroot-2026-11-22`
29. Retired — DFT: the Os axial ligand moves E°(III/II) by hundreds of meV; body at tag `pre-reroot-2026-11-22`
30. Retired — DFT: lo.PM and lo.Boys crash on PySCF's einsum bug; body at tag `pre-reroot-2026-11-22`
31. Retired — MD: Fibonacci-sphere placement can make one bad contact at one temperature; body at tag `pre-reroot-2026-11-22`
32. Retired — MD: GAFFTemplateGenerator matches a molecule by its graph structure; body at tag `pre-reroot-2026-11-22`
33. Retired — MD: a few-Å RMSD over an AF3 structure is normal relaxation; body at tag `pre-reroot-2026-11-22`
34. Retired — MD: never load a full DCD trajectory into memory; body at tag `pre-reroot-2026-11-22`
35. Retired — MD: image the molecules on the full topology before atom_slice; body at tag `pre-reroot-2026-11-22`
36. Verify every DOI end-to-end against Crossref, and when a fetch reads it, demand «NOT FOUND if error, NO outside knowledge» — the guard against citing from memory
37. 🔑 Crossref `issued` = the ONLINE year; a citation uses the ISSUE/volume year
38. A constant read from a SCANNED primary: read the page image, never the text layer — and make the script hold the transcription to the source
39. An HTML primary hides the same trap one layer deeper: an inline FORMULA can be an IMAGE, and the text layer drops it without a trace
40. A phrase you put in QUOTATION MARKS must be `grep`ed in the retrieved text before it ships — zero hits means the phrase does not exist, never «it is somewhere in the PDF»
41. A multi-column table is read by its HEADER on every lookup, not once
42. A set collected by a DELEGATED agent arrives without its PROVENANCE unless the brief demands it — the provenance is the QUERY, not the result
43. A number cited to ref N must have been read IN ref N — a sister paper of the same group that restates it is a DIFFERENT source, and an abstract sentence you matched is not the body
44. A DATA attribution with no DOI and no artifact in the tree is an ASSUMPTION and is labelled one
45. The same question for an INSTRUMENT: a canon number that cites a script must have its run in the tree — ask «where are its script and its cache?»
46. Check each reference for the error classes already caught here — a wrong year, a wrong lead author, a result credited to the wrong group
47. A single-SCF coupling is resolved only to the orbital gradient the SCF stopped at — |g| / t_ij is its resolution, and a run that reproduces bit for bit reproduces its STOPPING POINT, not the minimum
48. A vendor datasheet's rating is a TABLE of points, not one point — transcribe every row of its Life/Performance block and carry them all into the model, or write beside the constant why one row is THE input, because a single typed point is a silent default that can make the bracket's «conservative» end optimistic

<!-- /INSILICO-RULES-INDEX -->

## When Modifying

**Bodies live in `modifying.md` — open it before editing a script, a shared constant, a cache or a doc
that quotes one.** One generated line per item below, numbering append-only — cite `in-silico §When Modifying #N`.
🔴 **Citing a number as the GROUND of a choice is a claim about its BODY — open it first:** a line below is the rule's
head, compressed, and what the rule forbids is in the body (instance — head of `modifying.md`).

<!-- INSILICO-MODIFYING-INDEX:AUTO — generated from modifying.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

1. Retired — Chemistry: adding a ligand is a five-step chain ending in downstream MD; body at tag `pre-reroot-2026-11-22`
2. Change a SHARED or canon-mirrored constant only in `tools/in_silico/lib/constants.py`, then find every cached JSON that used it — a coefficient private to one script's model changes in that script
3. After any change run the in-silico tests, commit, then update every SSOT doc that quotes the result
4. Drift-proof comments/constants — never hardcode a mirror of another script's result; LOAD it from that script's cache JSON at runtime
5. A cache PROSE field (`verdict`, notes) is what docs quote — build every factual clause from the computed data, never type it
6. Its numeric twin: a cache NUMBER rounded for display is OUTPUT — never compute FROM that row
7. A contact station read off the FREE shape at FULL load is not an equilibrium
8. A control that cannot fail is not a control — say in the docstring what each assert CAN and CANNOT catch
9. A solver loop needs an explicit non-convergence branch (`for … else: raise`, plus a cycle detector on an active set), and its tolerances come from the MEASURED solve precision
10. A literature constant that does not EXIST at your conditions is not a number to pick — bound it by SIGN, then price it
11. Two primary readings that DISAGREE are a bracket of NAMED readings, never a pick — and a consumer's ceiling is the ADVERSE reading, cited
12. When a VERDICT replaces the canon premise a script priced, the script does not become stale — its premise does, and the two need different treatment
13. Applying a ratified NOMINAL is a MODEL change, not a key swap — and it can change WHICH extreme is binding
14. An input nudged to keep a model well-formed is a HYPOTHESIS about configuration — and it travels as a CLAIM on the output
15. Regenerating a cache is proven by a field-by-field diff against a backup — and when a swept coefficient becomes the operating point, the numbers must move linearly and boringly, and only the FLAGS may be interesting
16. Verify a doc value against its cache — the cache JSON is ground truth, and any computed number in a doc must match it
17. One cache per model — a cache written by several scripts silently reverts a verdict depending on run order
18. Post-recompute drift sweep: grep BOTH the new and the old value, because stale copies lag in four places
19. Re-gen a committed artifact after editing its generator, and `git status` it before the commit
20. Script-list One-Home: README = inventory (what + cost), SUMMARY = results, PIPELINE_STATUS = per-script status and volatile counts
21. Don't `git add -A` a still-warm background-compute output
21a. An overnight SCF needs `caffeinate -i`, or macOS idle-sleep kills it — and the loss is silent
22. Retired — DFT: what a new DFT script imports and how it runs its SCF; body at tag `pre-reroot-2026-11-22`
23. Retired — MD: what a new MD script imports and how it protonates and ramps; body at tag `pre-reroot-2026-11-22`
24. New script — the number is a shared namespace (take the next free N from `ls scripts/`, never a remembered range), and the lattice's elastic knockdown is not this half's to compute
25. A model-feeding FORMULA can be wrong, not just a stale mirror
26. In a stochastic pipeline the noise floor measured from REFERENCE replicates under-estimates the pipeline's own scatter — and the cheapest independent estimate sits where the perturbation does NOT act
27. A cluster BUILDER can orient a ligand by a quantity that is not the bond it must form — the accident holds only for the ligand it was tuned on, and CORRECTING it is where the real damage happens
28. A number you derive to CHECK a claim inherits an idealization, and the idealization — not the arithmetic — is what must be justified. Both instances below were MINE, both were arithmetically right, and one of them shipped into canon before I caught it
29. Retired — Paper: the SI manifest generator is re-rendered last after every edit; body at tag `pre-reroot-2026-11-22`
30. A seasonal crossing counted as «the first run ≥ threshold from 1 January» calls a winter thaw spring — make the crossing SUSTAINED and declare that rule as ours, on BOTH edges
31. A pin over a numeric GENERATOR holds only in the environment that wrote its reference — and this pipeline now runs in THREE: the recorded osx-arm64 env writes the files, the lock pins a DIFFERENT RDKit on linux-64 than on osx-arm64, and CI runs the linux-64 one
32. A count against a threshold on QUANTIZED input has ties — and an iterative solver's tolerance decides them silently: return the degenerate root EXACTLY, and keep a control that equates the no-forcing run with its input
33. A cross-check that changes TWO things at once and AGREES may be two effects cancelling — before calling it robustness, look for the intermediate tier, which may already sit in another script's cache
34. An overnight run of NEW code is rehearsed before it is launched — every write target with a stubbed SCF, the geometry check BEFORE the SCF, and an adversary on the RUN PATH, not only on the record — and a chained link stays editable only until it STARTS, so fix inside that window and freeze what the run reads
35. Comparing a computed series with a measured one: on the SAME points, pair by pair first — a slope over several points restates the pair with the most leverage, and a «bracket» built on a point the other series lacks is not a comparison
36. Eliminating a cause with one-knob variants: declare the threshold before the data and count a move only TOWARD the measured; add a BOUND run that says whether the knob's whole family could carry the effect at all; and name the assumption under which «what remains» is what remains
37. A cache kept frozen ON PURPOSE stays frozen when one of its inputs moves — measure the sign once, write it beside the record, and repoint every LIVE reader of that input away from the record's module
38. A resolution control run on the LARGEST contact patch is blind to the smallest — the edge transition narrows with the load, so check the peak at BOTH ends of the load sweep; and where the number scatters with the grid for a reason you can name, gate the VERDICT it feeds, not the number
39. Judging your rows against ANOTHER script's threshold: compute its quantity for YOUR rows with ITS formula, inputs and pick — «my mean and my amplitude are each below its inputs» is not the threshold, and its inputs may sit at another play, geometry or definition of «mean»
40. When a quantity your verdict stands on has a COMPUTED and an ASSUMED value that disagree, the verdict is CONDITIONAL on it — publish the threshold at which it flips, per named reading, instead of picking the kind value and calling the other one an artefact
41. Before you apply a closed form to numbers taken from ANOTHER script's cache, name the two BODIES of that script's contact (or of whatever pair the formula is about) from ITS OWN `MODEL` section — never from the wording of the leg you are closing, and never from your mental picture of the part
42. Retired — Paper: a new script declares an English SI_DESCRIPTION for the SI generator; body at tag `pre-reroot-2026-11-22`
43. A threshold quoted in a one-sided sentence is rounded toward the side that keeps the sentence TRUE, and the sentence is written so that side is the conservative one; and the statistic behind a physical «never» is checked for what it can SEE before it becomes the claim
44. A cap on a SERIES route is its WEAKEST link, and so is what follows from ONE part's limit («how far before it yields»); a link's give-way threshold needs THAT link's own compliance, or it comes out an order of magnitude low
45. «Conservative», «overstates», «the adverse end» is a claim about the DIRECTION of an error, and it needs a ground of its own — check that it does not rest on the datum you excluded, or on the input's extremes standing in for the output's
46. A sign claim over N cells that share one functional, one continuum, one reference convention and one relativistic treatment is ONE claim, not N — set its smallest margin against every shared term of known sign, the ones your own limits paragraph names included, before calling the sign robust
47. A design or precision table's degrees of freedom are an analysis READING, not a given — estimate the spread per contrast (robust if the arms differ) ⊥ pooled over the arms that measure the SAME quantity (licensed by a one-spread assumption the model already makes): publish both, and pool only across one quantity
48. A bound is about PHASES and bounds stiffness, not response
49. A physicality flag certifies only what it was written to test — record the window, the picks and ⟨S²⟩ beside t_ij, or the flag IS the record
50. A NECESSARY threshold is a minimum over the WHOLE band of EVERY input — «nominal» is not «favourable», and the band belongs to the PHYSICAL event the model asks about
51. A threshold computed on an AREA is a claim about whatever that area IS — a housing's face bounds a cell behind it, it is not one; take the part's envelope from its CEM, publish the threshold per NAMED area, and call an outline an upper bound on active area
52. Two thresholds a model prints at the SAME pinned value of a shared input are COUPLED — accepting one at its limit spends the other's headroom; a submission that picks one names the coupling in its price, never as a side note «no change proposed»
53. An extremum over cells, or a count against a threshold, of a quantity that DIVERGES at that threshold is not smooth in the input — print the count with the input change below which it holds, and the extremum as unbounded at every crossing
54. A verdict read off a GRID of an input is a claim about its points, not a threshold — solve the crossing or put the grid in the sentence; a fix tends to write a new grid quantifier
55. A factor that cancels in a RELATIVE reading does not cancel in ABSOLUTE bounds on the same field — and two such bounds bind at OPPOSITE extremes of it — a verdict that skips them says «isothermal», its estimate names every input
56. A stochastic acceptance test is judged over SEEDS, never on one noise draw
57. A sequence you will order is a pinned FILE, never memory
58. Before you edit a script, grep `00_07` for a leg deferred to ITS next edit — your edit is the event that leg waits for

<!-- /INSILICO-MODIFYING-INDEX -->

## SSOT Documents — Read These First

> ⛔ **The EBFC chemistry is cut from the product and the critical path (⚖️ founder 2026-11-22 — `01_03 §4`, first paragraph), and its half of this pipeline is not in the tree** — the DFT scripts, the MD scripts bar the CI smoke `01`, the enzyme-kinetics scripts (`lib/kinetics` stays for `57`), their caches, the L1/L3 pages and the Стаття 1 paper (which will not be published, ⚖️ founder 2026-11-22 — `00_02 §2.1`); bodies at tag `pre-reroot-2026-11-22`. From the verdict itself: the one event that returns the EBFC to the candidates is a published demonstration of years of continuous operation of an enzymatic electrode. Operational reading (the machine’s, not the founder’s words): do not start a new chemistry run or quote a former pipeline number as a property of the product. `57` (PTFE-GDL membrane breakthrough) stays as a subject of the anchor block until the open verdict on which anchor parts keep a role without the cell (`00_07` HW.54); its O₂-budget half prices the cut cathode.

| Document | What it covers |
|----------|---------------|
| `docs/00_03_TRL_Matrix_HIL_and_Beyond.md §3.6` | In-silico as HIL and its TRL boundary (the chemistry pipeline spec, `01_03 §3.4`, was cut with the chemistry — body at tag `pre-reroot-2026-11-22`) |
| `docs/protocols/ebfc/in_silico/PIPELINE_STATUS.md` | Per-script status of the live half |
| `docs/protocols/ebfc/in_silico/SUMMARY.md` | All results of the live half in one page |
| `docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md §2.1` | Synthetic xylem sap — the RATIFIED recipe point and pH setpoint; owner-script `67`, doc↔cache pinned, and every salt concentration in `docs/protocols/` held to the live point by `test_sap_recipe_mirrors_match_the_live_point` — a moved point reds every letter that still carries the old one. ⚠️ число одразу після назви солі пін читає як мМ, хоч би яка стояла одиниця — іншу одиницю пиши лише в дужках ПІСЛЯ мМ-форми (`KNO₃ 0.0049 mM (4.9 µM)`; спіймано до коміту 6e4046902). |
| `docs/00_07_Action_Plan_Tracker.md` | Open work: HW.54 (the witness pilot) · HW.3 / HW.33 / HW.34 / HW.43 (anchor mechanics, row below) · DOC-T.131 (the reroot campaign) |
| `01_01 §1.4` / `01_01 §4.2` · `02_02 §2.2` / `02_02 §3.5` · `01_02 §2.2` · `00_07` HW.3 / HW.33 / HW.34 / HW.43 | Anchor-mechanics canon (ratified verdicts live THERE) + the open-work items: `50`/`51`/`56` → the Zone1↔2 band window (§4.2, HW.3) · `55`/`68` → the bus wire and its liner (§1.4, HW.34) · `52` → the Z-stack and the O-ring gland (`02_02 §3.5`, HW.33) · `59` → contact-part endurance (`02_02 §2.2` + `01_02 §2.2`, HW.43) |
| `tools/in_silico/README.md` | Setup, quickstart, script inventory |

## Paper Citations (DOI-verify)

Founder fully delegates citations/Zotero («все на тобі», no Zotero in his workflow) → **Crossref IS the arbiter; verify every DOI end-to-end.**

The rules are Critical Rules #36–#46 above (bodies in `rules.md`); cite them by that number.

## Script Dependency Graph

Edges only — `A → B` means B reads A's cache, imports A, or loads A's ligand. The roster is `ls scripts/`
and per-script status is `PIPELINE_STATUS`; a change re-runs everything downstream of it (§When Modifying #15).

```
L4 (CPU, seconds):
  lib/kinetics · lib J_MAX_25C → 57 (the PTFE-GDL membrane's O₂ budget)

Anchor mechanics (CPU):
  lib/mechanics → 50 · 51 · 55 · 56 · 77      lib/beam_contact (ONE contact solver) → 55 · 68 — a solver change re-runs BOTH
  tools/cad/cem → 52 (o_ring of cathode_flange + radome; refuses a mismatch — ⊕ since 2026-09-22 also the
     radome's `bell_radius_mm`, the SAME field that DRIVES the CAD crown, so the two machine halves share one
     number instead of each typing it) · 54 · 55 (spans read at runtime)
  55 → 68 (importlib + bus_mechanical.json)      54 → 64 (importlib + anchor_thermal_bridge.json)
  55 (importlib: endurance, SF line) · 68 (bus_contact_equilibrium.json) → 86 (coaxiality priced as a Soderberg mean; 55's cache is its control)
  55 (importlib: geometry, member EI, pogo force, µ sweep; bus_mechanical.json: the wear rows) · 68 (bus_contact_equilibrium.json:
     the coaxial bracket and the plays) → 91 (liner_exit_contact.json — the exit contact as an elastic layer; a change to 55's
     member or to either cache re-runs 91, and its cache test reads both CURRENT caches)
  91 (importlib: its kernels, rod and sweeps; liner_exit_contact.json — the no-offset control) · 55 (importlib: geometry, offsets,
     the flow-constraint sweep) · 68 (bus_contact_equilibrium.json — the offset and reversing tables its rigid control reproduces)
     → 92 (liner_mouth_contact.json — the mouth under an axis offset, two patches; a change to 91's kernels re-runs 92 too)
  92 (importlib: `solve(with_field=True)`, `drag_path`, TOLERANCE_OFFSET_UM — through it 91's kernels and rod, 55's geometry) · 86 (its
     Soderberg line, the form) → 97 (wire_under_liner_edges.json — the wire under the edges as an elastic half-space under the layer; a
     change to 92's solve or path re-runs 97, and its cache test re-reads 92's shipped-shank row)
  92 (importlib: `rigid_points`, `solve`, `drag_path`, `exit_cycle_peak`, each with `depth` and `pad_nmm` — through it 91's rod and
     kernels and 55's geometry) · 91 (importlib: `drag_path`, `rigid_point`, `touchdown_drag`, `slide_um`) · 86 (importlib: `soderberg`;
     coaxiality_allocation.json: the alloys) · 68 (the plays) · 91's and 92's caches (controls) → 116 (countersink_ring_exit.json —
     the countersunk exit: the ring bore's clearance, the exit radius's floor, the depth's cost, (d) the ratified r 0.2 checked on
     every depth); a change to 92's solve or path, 91's kernels or 86's line re-runs 116 — so does a stiffer pin spring than 55's
     1.0 N or a chosen countersink depth off its 0–2.0 mm grid — and its cache test re-reads 68's, 86's, 91's and 92's CURRENT caches
  55 (importlib: spans from the CEMs, the liner, SF; bus_mechanical.json: the grip rows) · 86 (importlib: soderberg;
     coaxiality_allocation.json) · 87 (pogo_sway_transfer.json: the shift) · 90 (importlib: DAILY_*; pogo_thermal_gap.json:
     the L1 margins) · 77 (anchor_torque_path.json) · 78 · 79 (flange_cambium_heat/frost.json: the cambium extremes) → 102
     (wire_liner_shear_lag.json — the wire in its liner, root load and pad travel per share, on both spans)
  102 (importlib: Pair, soderberg_k; its cache: the grid, the flip CTEs, the hot preload per span) · 55 (importlib: spans,
     CEM shank Ø and length) · 77 · 78 · 86 · 87 → 103 (anchor_wood_share.json — the wood's share per bond state, the flange
     on the bark and on a Zone-3 fit); a change to 102's closed form or to the flange CEM re-runs 103
  102 (importlib: Pair, and through it 55; its cache: grips, shifts, the hot preload per premise, the grid it is held to) ·
     103 (its cache: the state shares, both premises) · 55 (bus_mechanical.json: tube section, σ_y, the press-fit rows the
     preload is rebuilt from) · 59 (contact_endurance_check.json: the PEEK anchor) · 77 (the sleeve section) → 126
     (liner_wall_axial_stress.json — the liner wall's mean and amplitude against PEEK fatigue, yield and creep readings; the
     Victrex transcriptions live in the script); a re-run of 102, 103 or 59, or a change to the flange CEM, re-runs 126
  102 (importlib: Pair, soderberg_k; its cache: temperatures, the share-0 seam control, the sway shift) · 103 (its cache:
     the composite, the shares, the (CTE, share) fronts, the seam corners it controls against) · 52 (importlib: TOL_PZ ·
     SPACER_STEP · SPACER_STEP_FINE · POGO_TRAVEL_TOL · rss; its cache: the L3 rung's residual) · 55 (importlib: spans, liner, CEM flange shank Ø; bus_mechanical.json: the grip rows)
     · 77 (anchor_torque_path.json: the sleeve section) · 86 · 90 (pogo_thermal_gap.json: the L1/L2 margins and residuals) →
     104 (pad_travel_remedies.json — the remedies' prices for the centre pad's travel, held and with the sway); a re-run of
     52, 90, 102 or 103, or a change to the flange CEM, re-runs 104
  87 (pogo_sway_transfer.json: the stem readings, the mass ceiling, the capsule envelope as the lever) · 102
     (wire_liner_shear_lag.json: the sway shift) · 103 (anchor_wood_share.json: its share caps, reproduced from its
     closed forms on its own depth grid; the sleeve stiffnesses, the bond bracket, the bearing area, the geometry and
     Zone-3 fit; the air-dry share read raw, not reproduced) · 52 (z_stack_tolerance.json: the applied gland) · 86
     (importlib: soderberg; through it 55's endurance markers, wrought derate and SF line) ·
     tools/cad/cache/fea/anchor_zone1_pine.json + anchor_zone1_pine.h*um.json (the voxel-FE step ladder: the pinned sweep and the HW.23 re-sweep of 2026-10-23, read by 105 as one ladder with lock flags; the sweep's saw is the sampler's phase lock, measured — `00_07` HW.23, `01_01 §5.2`) · tools/cad/cem (lock, flange, sleeve, pine
     anode) · tools/cad/cache/fea/periodic_homogenization.network.w100.c1.json + 106 (importlib: `periodic_rungs`
     — the periodic rung rule's ONE home — and PERIODIC; never 106's cache) · tools/cad/cache/fea/
     anchor_zone1_pine.traction.h*um.json (the part's named STATIC in-plane reading, `fea --traction`, 2026-10-28 — a
     CHECK of the bound's premise only, not its thresholds — whether it should be is an open HW.23 leg; `01_01 §5.2`) → 105
     (printed_part_sway_stress.json — the sway stress in the anchor's titanium parts, the ligament field's
     uniaxial-state reading and the premise check); a re-run of 87, 102, 103, 52, the FEA sweep, the periodic case or a
     traction row, a change to 106's rung rule, or a change to those CEMs, re-runs 105
  105 (importlib: read_fe — ONE home of the FE reading rule — rms_factor, NU_SOLID; printed_part_sway_stress.json: the two FE readings,
     per axis the ADVERSE end of the [finest unlocked ⊥ finest locked] finest-step bracket over the merged ladder (§When Modifying #11; the
     two-point Richardson pair they replaced extrapolated a phase-locked error — HW.23, 2026-10-23), and `fe_reading_lower`, the one a
     binding claim takes, read never assumed (the radial one since the re-sweep — a finding of the caches) —, the solid
     fraction, the binds-above cells, the stem readings) · tools/cad/cache/fea/anchor_zone1_pine.json (ν and the rows
     105's readings are held to) · lib ALLOY_PROPERTIES → 106 (gyroid_wood_strain_share.json — the share t_L of the
     wood's strain the bonded gyroid takes; the Scots pine constants and the green Pinaceae proxies' transcriptions live
     in the script, a separate group from the Scots pine one); a re-run of 105 or the FEA
     sweep re-runs 106
  106 (importlib: WOOD, green_sets(), the readings, its Eshelby and tensor functions; gyroid_wood_strain_share.json:
     the lattice reading, the grids, the cells of BOTH groups and the consumer blocks — its shares reproduced before
     use, its σᴵ recomputed, since the cache holds none; a 106 group 108 does not read stops the run) · 105
     (printed_part_sway_stress.json: the source day's strain, the depth fractions, the anode's bond force) ·
     tools/cad/cem (the pine anode's envelope and period) → 108 (gyroid_interface_contact_map.json — 106's bonded
     interface read as a pressed frictional contact; the growth-pressure readings live in the script; a sha256 of the
     106, 105 and CEM fields it read, recomputed by its cache test); a re-run of 106 or 105, or a change to the pine
     anode's CEM, re-runs 108
  71 (importlib: the hourly ERA5 loader, the dome's geometry) · 79 (importlib: the site, the sun, the face factors, the snow and
     reflected ends, its sun and clock gates) → 110 (winter_pv_autonomy.json; the EDLC, boost and demand readings are lib
     constants); a change to 71's loader or the radome CEM it reads the dome from (tools/cad/cem), or to 79's sun, faces,
     snow files or reflected ends, re-runs 110
  71 (importlib: geometry · load_hours · solve_t_cap · SKY_VIEW · ALPHA_EDGES · H_C_SENSITIVITY; capsule_envelope.json —
     its identity rows) · 78 (importlib: run · layers · bark_bracket · summarise · crossing · CASES · GATE_C;
     flange_cambium_heat.json — its identity cells) · 110 (winter_pv_autonomy.json `measured_form_r` — the named window
     apertures) → 111 (pv_window_thermal.json — a dark PV window in the crown, per aperture); a re-run of 71, 78 or 110,
     or a change to the radome CEM, re-runs 111
  71 (importlib: load_hours — the ERA5 hourly loader, code) · 78 (flange_cambium_heat.json — the flange's and the cambium's
     hottest hour, `bark.facing_spread_mm`, the no-flange maximum) · 103 (anchor_wood_share.json — sections, PEEK lengths,
     stiffnesses, the green xylem's α) · 110 (winter_pv_autonomy.json — cadence C, the demand, `record.hours`) · lib
     (ALPHA_PEEK_1K · E_CYCLE · ETA_BUCK_ACTIVE) · 81 (capsule_cold_edge_sky.json — the sky-cooled cold edge, the magnet's
     cold end) · the radome and cathode-flange CEMs → 114 (dendrometer_support_budget.json — a point dendrometer on the
     anchor); a re-run of 78, 81, 103 or 110, a change to 71's loader, those lib constants or either CEM re-runs 114
  114 (importlib: FRAME_UM_PER_K · anchor_sections · anchor_term_um_per_k · artefact_um_per_k · RADIAL_RATE_MM_PER_YR · LIFE_YR ·
     frames_crossing_mm — a control only, it finds a crossing only where α > α_w; dendrometer_support_budget.json — the anchor
     rows it reproduces, the temperature spans, the bearing share, the dead bark under the flange) · 103 (anchor_wood_share.json — the green
     xylem's α) · lib ALLOY_PROPERTIES · ALPHA_SS302_1K · ALPHA_STEEL_MILD_1K · ALPHA_PEEK_1K · BARK_SINGLE_RIDGE_MM_BY_DBH_CM ·
     LIVE_PHLOEM_MM_* · DBH_MIN_CM · DBH_MAX_CM (the clamp heights) → 130 (thin_rod_dendrometer_support.json — a thin rod as the dendrometer's support,
     in place of the anchor); a re-run of 103 or 114, or a change to those lib constants, re-runs 130
  110 (importlib: thresholds · lanes_of · floor_sig · CORNERS · BISECT_HI_CM2, and through it 79 — sun, faces, weather,
     snow, sky, ground reflection, vapour pressure, WIND_K, AZIMUTHS_DEG — and 71 — convection, geometry;
     winter_pv_autonomy.json — the autonomy days, `necessary_a_eff_cm2` for control 1, `record.hours`) → 115
     (pv_face_snow_frost_azimuth.json — snow, hoarfrost and the gateway's bearing on the dome's PV face); a re-run of
     71, 79 or 110 re-runs 115
  115 (importlib: e_ice_hpa, cover_readings — and a PRIVATE instance with WET_SNOW_C opened downward for the dry
     readings — and through it 110 — irradiance — and 79 — load_weather, load_snow, site, sun, faces, vapour pressure,
     reflected rows, REFLECT_ENDS) · 124 (importlib: base_from_record · terciles · runs_below · misses — the record's base,
     its ONE home; stem_face_second_sky.json — the cover-free face's false-run rate at θ 0.1, the Poisson bar) · 71
     (geometry: the dome's diameter) → 117 (stem_face_cover_rules_rehearsal.json — the stem-face sheet's cover rules
     rehearsed on ERA5 before the logger: the rules as written, a rejected draft, and since 2026-11-15 the rewritten rules
     on a perfect logger); a change to 79's loaders or REFLECT_ENDS, 110's irradiance, 115's ice saturation or cover
     model, or 124's base, run or miss functions, or a re-run of 124, re-runs 117
  118 (importlib: episodes_runs, DIP, and through it 115 — cover_readings — 110 — irradiance — 79 and 71; kinetics/stem_face_cover_power.json —
     its cover-free day counts, a control) · data/power_cherkasy_shortwave (the CERES SYN1deg short-wave components, hourly) ·
     data/power_cherkasy_longwave (its MERRA-2 air and humidity columns — the second air) · 120 (importlib: frost_point_as_dew_point) → 124
     (kinetics/stem_face_second_sky.json — the stem-face logger under a second sky and a second air); a re-run of 118, or a
     change to 115's cover model, 110's irradiance or 79's loaders, sun, faces or REFLECT_ENDS, re-runs 124
  124 (importlib: load_power, on_model_clock, the product file and its lag — and through it 110's irradiance and 79's sun, faces,
     snow and REFLECT_ENDS) → 125 (kinetics/stem_face_courtyard.json — the logger's face in a courtyard); the yard's dimensions are
     constants of the script (the founder's, by eye); a change to 124's loader, 110's open face or 79's sun re-runs 125
  107 (importlib: solve · source_coeffs · stem_layers · run_case · _span · the readings and the carrier; radio/stem_radio_shadow.json —
     its rows at its own standoffs, a control) · 114 (dendrometer_support_budget.json: the rate ends, the bearing share, and
     the install tilt and edges — the one home of the oblique cut since 2026-11-16, read raw; its crown years a control) · 78 (flange_cambium_heat.json: the RAW facing spread) · 52 (z_stack_tolerance.json: the
     RF-deck rows over the flange) · tools/cad/cem (radome: the crown, the dome's radius and the vent hole by
     `Radome.VentZMm`'s closed form — pinned from the C# side, RadomeTests; cathode flange: its placeholder thickness)
     → 119 (radio/bark_overgrowth_consumers.json — the marks the rising bark passes on the radome, the radio under the
     surface, the pit, the allowance); a re-run of 107, 114, 78 or 52, or a change to either CEM, re-runs 119
  73 → 52 (collar_wall_inversion.json: the lug-root capacity the rim-clamp requirement is checked against)
  52 (importlib: POGO_TRAVEL · POGO_WIN; z_stack_tolerance.json `rim_datum_creep` · `applied_gland` rim cavity) · 55 (importlib: MU_SWEEP · D_BUS · INFINITE_LIFE_SF; bus_mechanical.json `interference_window.cold_press_fit`, the liner wall's ceiling) · 86 (importlib: soderberg; coaxiality_allocation.json, the seam k it carries the ceiling onto) · 77 (anchor_torque_path.json:
     the depth span) · tools/cad/cem (radome envelope) → 87 (pogo_sway_transfer.json); 59 quotes 87 by name only (its
     `missing_datum` string), never its cache
  52 (z_stack_tolerance.json: squeeze window, groove, `rim_datum_creep`) · 73 (collar_wall_inversion.json: lug-root rows) · 87
     (pogo_sway_transfer.json: the end-of-life O-ring need) → 88 (oring_reaction_band.json; the Parker Figure 2-4 transcription
     lives in the script) — 52 and 73 still read lib `GENEROUS_ORING_BOUND_N` until they re-run with the root package (00_07 HW.9)
  55 → 77 (bus_mechanical.json: the lock insertion window) · tools/cad/cem → 77 (gyroid · sleeve geometry at runtime)
  62 → wind_duty_cycle.json → 55 · 59 (cycle budget; 55 prints NOT COMPUTED without it)
  62 (wind_duty_cycle.json: the Beaufort anchors) · 98 (field_strain_campaign.json: the Beaufort-5 threshold, January's
     hours as a control) · data/station_cherkasy (GSOD wind, MERRA-2 daily and hourly) · data/era5_cherkasy (hourly wind) ·
     62's input file (a control on its day rule) → 123 (wind_reanalyses_station.json — the two reanalyses of the wind
     against the station); a re-run of 62 or 98 that moves a threshold re-runs 123
  66 → tools/cad TopologyCrossChecks (a C# consumer: no Python re-run reaches it)
  51 → 71 (importlib: `capacitor_life_hours` — a kernel change re-runs 71 too) · tools/cad/cem → 71 (radome geometry at runtime)
  71 → 78 (importlib: the hourly capsule balance at both h_c readings, checked against capsule_envelope.json's
     hot_bound and hot_bound_h_c_sensitivity rows) · 58 → 78 (importlib: layer
     properties + the cambium gate) · tools/cad/cem → 78 (flange Ø at runtime) — a change to 58's or 71's model re-runs 78
  71 · 74 · 78 → 79 (importlib: 71's convection kernels and hourly loader · 74's dew-point loader · 78's column grid and
     bark bracket) · tools/cad/cem → 79 (flange Ø and thickness, sleeve OD at runtime) · data/era5_cherkasy hourly cloud → 79
     (the real-cloud block, 2026-10-12) · 71's hourly DNI and the data header's grid point and clock → 79 (the beam block,
     2026-10-14) · data/era5_cherkasy hourly snow depth (ERA5-Land · CERRA) and the GHCN Lubny station file → 79 (ground-
     reflected light, 2026-10-17) — a change to any of them re-runs 79; ⚠️ 81 loads its weather through
     `S79.load_weather`, so the cloud file is 81's runtime input too (it does not use the cover)
  71 · 79 → 81 (importlib: 71's lump — geometry, convection kernels, loader · 79's sky emissivity and weather join, which
     carries 74's dew point; 79's cache is control 1, 71's control 3) — a change to 71's lump or 79's sky re-runs 81
  52 · 71 (importlib: POGO constants · the hourly capsule temperature, checked against 71's cache) · 82 → 90 (the pogo
     gap's thermal travel; radome CEM pocket floor) — a change to 52's chain, 71's lump or lib's CTEs re-runs 90
  71 → 98 (importlib: 71's hourly loader — the ERA5 10 m wind, fixed UTC+3; the field strain campaign's length replayed
     year by year per start month and its battery trips, power figures read in the two TreeMMoSys primaries) — a change to
     71's loader or the ERA5 file re-runs 98
  52 · 71 · 73 · 82 · 88 → 89 (caches only, plus 88's `wall_for_force` and its directional `up`/`down` by importlib and the radome CEM's lock-groove span:
     the bayonet clamp over its fit and temperature) — a change to any of the five re-runs 89
  52 · 71 · 73 · 81 → 82 (caches only: 73's socket band Ø · 52's collar chain and print floor · 71's capsule requirement ·
     81's cold edge; tools/cad/cem → 82, the slot clearance) — a change to any of the four caches re-runs 82
  52 (z_stack_tolerance.json: the RF-deck rows over the flange) · tools/cad/cem (cathode_flange's thickness) ·
     firmware/common/lora_phy.h (the carrier) · lib DBH_MIN_CM · DBH_MAX_CM · BARK_DEAD_RIDGE_DBH38_MM ·
     BARK_SINGLE_RIDGE_MM_BY_DBH_CM · LIVE_PHLOEM_MM_THIN_END · LIVE_PHLOEM_MM_THICK_END_READING → 107 (radio/stem_radio_shadow.json
     — the stem's radio shadow at 868 MHz; its permittivity readings live in the script); a re-run of 52 re-runs 107
```
