---
name: in-silico
description: "Use when working on the silken_net in-silico models (tools/in_silico/, conda env silken_md): the point dendrometer's support, magnetic scale and sensor budget (114 · 130), the capsule's hot and cold edge and the winter sky, the stem's radio shadow at 868 MHz and bark overgrowth, winter PV with snow and frost, the stem-face light logger, wind and install season, the synthetic sap recipe — and the anchor-mechanics records kept since Б2 (pogo Z-stack, O-ring, bus wire and liner, wood share, PTFE-GDL membrane, EDLC aging). Roster: `ls scripts/`. Examples: \"add a sensor row to 114\", \"how cold does the capsule get on a clear winter night\", \"does the stem shadow the 868 MHz link\", \"winter PV autonomy for this aperture\", \"порахуй зазор шкали для цього магніту\", \"онови Arrhenius aging модель\", \"which docs quote this cache\", \"verify a literature constant against Crossref\". Operational playbook: who reads whose cache and what to re-run, the critical rules (rules.md) and the when-modifying discipline (modifying.md) behind one-line indexes, the DOI-verify rules, the conda-lock env, cache-is-SSOT; routes to 00_03 §3.6 + the protocols/ebfc/in_silico canon, does not restate results. ⛔ No new chemistry runs: the EBFC half (DFT, MD, enzyme kinetics, Стаття 1) is cut (⚖️ founder 2026-11-22, 01_03 §4; bodies at tag pre-reroot-2026-11-22), and the three-zone anchor is cut by Б2 (tag pre-b2-cut-2026-12-04)."
---

# In-Silico Pipeline (anchor mechanics · capsule · radio · PV · dendrometer)

## Critical Rules

**Bodies live in `rules.md` — open it before declaring an anchor dimension,
or quoting a literature constant or a source.** #2–#6 · #8 · #16 · #18–#35 except #24: retired DFT/MD gotchas (bodies at tag `pre-reroot-2026-11-22`) · #36–#46: citation rules (→ §Citations) · #47 on: rules appended later, any group. Below is one generated line per rule: the line is the CARRIER; the
mechanism, the incident and the bounds are in the companion. Numbering is append-only — cite
`in-silico §Critical Rules #N` (the section name disambiguates from §When Modifying).

<!-- INSILICO-RULES-INDEX:AUTO — generated from rules.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

0. Run every script with the env's own interpreter, `~/miniforge3/envs/silken_md/bin/python` — the shell's `python3` is conda `base`, which has no numpy
1. Shared lib is SSOT — every SHARED or canon-mirrored constant, every cache root and `banner()` come from `lib/` and are never redefined locally
2. Retired — DFT/MD: a SMILES fix cascades into every downstream MD run that uses that ligand; body at tag `pre-reroot-2026-11-22`
3. Retired — DFT: never run two heavy jobs on the same CPU; body at tag `pre-reroot-2026-11-22`
4. Retired — DFT: no density_fit() for the heavy metals Os and Ce; body at tag `pre-reroot-2026-11-22`
5. Retired — DFT: level_shift for open-shell transition metals that oscillate; body at tag `pre-reroot-2026-11-22`
6. Retired — MD: the NVT ramp of the production MD runs (`12` · `14` · `15`); body at tag `pre-reroot-2026-11-22`
7. Run artefacts are gitignored (`cache/runs/`, logs, trajectories) — commit only the JSON/PNG summaries under `cache/`
8. Retired — MD: the CI smoke went NaN from box size, not RNG; the smoke left with the chemistry stack on 2026-12-09 (`00_07` DOC-T.131, Б1 / Р2); body at tag `pre-reroot-2026-11-22`
9. Declaring an anchor dimension: name the REFERENT, not the number — and if canon gives a RANGE, say which end you took and why
10. A literature constant can be the right NUMBER in the wrong ROLE and of the wrong FORM — and the two errors compound silently
11. A part that enters a stack budget is judged on EVERY axis the envelope constrains, not on the axis the script was built for
12. Two scripts that model ONE physical part describe the same hardware only if they cite the same part number — each can agree with its own document while the pair describes two different parts
13. A THIRD-PARTY instrument writes "I did not measure this" with the SAME value it writes measurements — and nothing in our tree can see it, because the sentinel lives in that tool's code
14. A solver's `converged` flag certifies its stopping criterion, not the state you wanted — record a physical check beside the flag, and when one point moves far more than its control, read its log before its science
15. A model of how a load TRAVELS between two parts is a list of paths before it is a number — inventory every coupling canon already defines between the two ends, and every load that does not depend on the one you set out to price, before computing any of them
16. Retired — Chemistry: a reduced-cofactor SMILES is a tautomer claim the formula cannot check; body at tag `pre-reroot-2026-11-22`
17. A result taken as the DIFFERENCE of two solver runs is a result only if it clears the tolerance both were converged to — print the ratio into the cache beside it
18. Retired — DFT: a converged geometry is a stationary point, not a minimum, until a Hessian says so; body at tag `pre-reroot-2026-11-22`
19. Retired — DFT: PySCF has no SDD basis, so take lanl2dz and stuttgart_rsc; body at tag `pre-reroot-2026-11-22`
20. Retired — DFT: PySCF does not run wb97x-d, so use plain wb97x; body at tag `pre-reroot-2026-11-22`
21. Retired — DFT: ωB97X Koopmans orbital energies are not redox potentials; body at tag `pre-reroot-2026-11-22`
22. Retired — DFT: the composite adiabatic ΔSCF protocol of the cascade; body at tag `pre-reroot-2026-11-22`
23. Retired — DFT: Cl on the Os complex never meets the GAU displacement criterion; body at tag `pre-reroot-2026-11-22`
24. A re-run gap far above the solver tolerance after a library bump is a different METHOD, not numerics — read every release in between before naming a cause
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
47. A number read from ONE converged run is resolved only to the residual that run stopped at — a bit-for-bit re-run reproduces the stopping point, not the answer
48. A vendor datasheet's rating is a TABLE of points, not one point — transcribe every row of its Life/Performance block and carry them all into the model, or write beside the constant why one row is THE input, because a single typed point is a silent default that can make the bracket's «conservative» end optimistic

<!-- /INSILICO-RULES-INDEX -->

## When Modifying

**Bodies live in `modifying.md` — open it before editing a script, a shared constant, a cache or a doc
that quotes one.** One generated line per item below, numbering append-only — cite `in-silico §When Modifying #N`.
Open a body by its NUMBER, never the whole file (three times the one-read ceiling): ``awk -v n='43.' '/^[0-9]+[a-z]?\. /{p=($1==n)} p' .claude/skills/in-silico/modifying.md``.
🔴 **Citing a number as the GROUND of a choice is a claim about its BODY — open it first:** a line below is the rule's
head, compressed, and what the rule forbids is in the body (instance — head of `modifying.md`).

<!-- INSILICO-MODIFYING-INDEX:AUTO — generated from modifying.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

1. Retired — Chemistry: adding a ligand is a five-step chain ending in downstream MD; body at tag `pre-reroot-2026-11-22`
2. Change a SHARED or canon-mirrored constant only in `tools/in_silico/lib/constants.py`, then find every cached JSON that used it — a coefficient private to one script's model changes in that script
3. After any change re-run what reads it and move every doc that quotes it in the SAME commit — the doc↔cache pins run on every push that touches `docs/` or `tools/in_silico/`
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
19. Re-gen a committed artifact after editing its generator, and before renaming a cache key grep every reader of it — no gate re-runs a generator
20. Script-list One-Home: README = inventory (what + cost), SUMMARY = results, PIPELINE_STATUS = per-script status and volatile counts
21. Don't `git add -A` a still-warm background-compute output
21a. An overnight SCF needs `caffeinate -i`, or macOS idle-sleep kills it — and the loss is silent
22. Retired — DFT: what a new DFT script imports and how it runs its SCF; body at tag `pre-reroot-2026-11-22`
23. Retired — MD: what a new MD script imports and how it protonates and ramps; body at tag `pre-reroot-2026-11-22`
24. New script — its number is one above the highest EVER used, never a hole left by a cut script: canon, SUMMARY and the tags still cite those numbers
25. A model-feeding FORMULA can be wrong, not just a stale mirror
26. In a stochastic pipeline the noise floor measured from REFERENCE replicates under-estimates the pipeline's own scatter — and the cheapest independent estimate sits where the perturbation does NOT act
27. A constructor has as many free parameters as it has un-scored degrees of freedom — gate the thing it builds, and after correcting an accident re-ask what else was standing on it
28. A number you derive to CHECK a claim inherits an idealization, and the idealization — not the arithmetic — is what must be justified
29. Retired — Paper: the SI manifest generator is re-rendered last after every edit; body at tag `pre-reroot-2026-11-22`
30. A seasonal crossing counted as «the first run ≥ threshold from 1 January» calls a winter thaw spring — make the crossing SUSTAINED and declare that rule as ours, on BOTH edges
31. A pin over a numeric GENERATOR holds only in the environment that wrote its reference — files are written by the recorded osx-arm64 env, the lock is another build of it, and CI runs the lock on linux-64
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
46. N cells that share an input are ONE claim, not N — before calling a sign robust, set its smallest margin against every shared term of known sign, the ones your own limits paragraph names included
47. A design or precision table's degrees of freedom are an analysis READING, not a given — estimate the spread per contrast (robust if the arms differ) ⊥ pooled over the arms that measure the SAME quantity (licensed by a one-spread assumption the model already makes): publish both, and pool only across one quantity
48. A bound is about PHASES and bounds stiffness, not response
49. Retired — DFT: a diabatisation's physicality flag certifies only what it was written to test; body at tag `pre-reroot-2026-11-22`
50. A NECESSARY threshold is a minimum over the WHOLE band of EVERY input — «nominal» is not «favourable», and the band belongs to the PHYSICAL event the model asks about
51. A threshold computed on an AREA is a claim about whatever that area IS — a housing's face bounds a cell behind it, it is not one; take the part's envelope from its CEM, publish the threshold per NAMED area, and call an outline an upper bound on active area
52. Two thresholds a model prints at the SAME pinned value of a shared input are COUPLED — accepting one at its limit spends the other's headroom; a submission that picks one names the coupling in its price, never as a side note «no change proposed»
53. An extremum over cells, or a count against a threshold, of a quantity that DIVERGES at that threshold is not smooth in the input — print the count with the input change below which it holds, and the extremum as unbounded at every crossing
54. A verdict read off a GRID of an input is a claim about its points, not a threshold — solve the crossing or put the grid in the sentence; a fix tends to write a new grid quantifier
55. A factor that cancels in a RELATIVE reading does not cancel in ABSOLUTE bounds on the same field — and two such bounds bind at OPPOSITE extremes of it — a verdict that skips them says «isothermal», its estimate names every input
56. A stochastic acceptance test is judged over SEEDS, never on one noise draw
57. What a human will paste into an irreversible order is a pinned FILE in the tree, never «the base plus the substitutions from memory»
58. Before you edit a script, grep `00_07` for a leg deferred to ITS next edit — your edit is the event that leg waits for
59. A sensor whose two channels sit at DIFFERENT distances from the source is judged per bound on the channel that binds it — the range on the NEARER, the sum rule on the FARTHER — and one gap for both widens every window by the split
60. Cutting a script is a campaign of its own — list its readers, pins, orphan artefacts and every comment that names it as living BEFORE the delete
61. Before a FULL re-run of the live caches the numpy/scipy bump of `00_07` OPS.22 goes first (⚖️ founder 2026-09-21) — one baseline, not two
62. The stem models stand on one host, Scots pine of DBH 38–60 cm — another species is a set of readings you bring and run BESIDE the cache, never a new value in `lib` and never a re-run of the script
63. A foreign measured series: test its clock, its zero and its dead sensors on the FILES before reading it

<!-- /INSILICO-MODIFYING-INDEX -->

## SSOT Documents — Open the Section You Touch

> ⛔ **The EBFC chemistry is cut from the product and the critical path (⚖️ founder 2026-11-22 — `01_03 §4`, first paragraph), and its half of this pipeline is not in the tree** — the DFT scripts, the MD scripts (the last of them, the CI smoke `01`, left on 2026-12-09 — `00_07` DOC-T.131, Б1 / Р2), the enzyme-kinetics scripts (`lib/kinetics` stays for `57`), their caches, the L1/L3 pages and the Стаття 1 paper (which will not be published, ⚖️ founder 2026-11-22 — `00_02 §2.1`); bodies at tag `pre-reroot-2026-11-22`. From the verdict itself: the one event that returns the EBFC to the candidates is a published demonstration of years of continuous operation of an enzymatic electrode. Operational reading (the machine’s, not the founder’s words): do not start a new chemistry run or quote a former pipeline number as a property of the product. `57` (PTFE-GDL membrane breakthrough) stays until the capsule-mounting submission decides the membrane's fate (`00_07` DOC-T.131, leg «Б2 — подання»): the Б2 ruling of 2026-11-24 chose the rod and left the membrane open (`01_03 §2.2`). Its O₂-budget half prices the cut cathode.

| Document | What it covers |
|----------|---------------|
| `docs/00_03_TRL_Matrix_HIL_and_Beyond.md §3.6` | In-silico as HIL and its TRL boundary (the chemistry pipeline spec, `01_03 §3.4`, was cut with the chemistry — body at tag `pre-reroot-2026-11-22`) |
| `docs/protocols/ebfc/in_silico/PIPELINE_STATUS.md` | Per-script status, one table row per script — open the row, not the page |
| `docs/protocols/ebfc/in_silico/SUMMARY.md` | Results, one section per model — ``grep -n '^## ' <file>`` first, then that section: the page is six times the one-read ceiling |
| `docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md §2.1` | Synthetic xylem sap — the RATIFIED recipe point and pH setpoint; owner-script `67`, doc↔cache pinned, and every salt concentration in `docs/protocols/` held to the live point by `test_sap_recipe_mirrors_match_the_live_point` — a moved point reds every letter that still carries the old one. ⚠️ число одразу після назви солі пін читає як мМ, хоч би яка стояла одиниця — іншу одиницю пиши лише в дужках ПІСЛЯ мМ-форми (`KNO₃ 0.0049 mM (4.9 µM)`; спіймано до коміту 6e4046902). |
| `docs/00_07_Action_Plan_Tracker.md` | Open work — found by the script's number, never from a roster here: ``grep -nF '`114`' docs/00_07_Action_Plan_Tracker.md``. Two legs move this tree as a whole: DOC-T.131 («Б2 — застосування, що лишилось», «Б2 — подання») and OPS.22 (the numpy/scipy bump) |
| `SUMMARY.md` §HW.34 · §HW.43 · §HW.33 | The anchor-mechanics RECORDS. The parts are out of the product (⚖️ Б2, `01_03 §4`): `02_02 §2.2` · `§3.5` · `§4.4` and `01_01` are tombstones, the numbers live in the caches and in `SUMMARY.md`; which of these scripts may still be touched — the next section |
| `tools/in_silico/README.md` | Setup, quickstart, script inventory |

## Which models still speak for the product

Place a script here BEFORE you re-run, extend or quote it (rulings — `01_03 §4` ⊕ «Б2 — застосування», П2; state — `00_07`):

- **Live:** `114` · `130` (the dendrometer; `114`'s support half still stands on the anchor and waits for its rewrite for the rod) · `71` · `81` · `121` · `122` (the capsule's envelope) · `120` with the night-sky half of `79` · `107` (radio shadow) · `74` (install season) · `67` (sap).
- **Hybrid branch only** (element + PV — the 🌿 legs of `00_07` HW.54): `110` · `111` · `115` · `117` · `118` · `124` · `125`.
- **Kept only until `114` is rewritten for the rod, then cut** (П2): `55` · `68` · `77` · `82` · `86` · `87` · `90` · `102` · `103`. Do not extend them and do not add a reader; the cut itself — §When Modifying #60.
- **Frozen or a record — do not re-run for the product:** `52` (its header names the live readers) · `58` (a retired procedure) · `73` · `88` (collar, O-ring) · `78`, the flange half of `79`, `119` (they stand on the removed flange, until the capsule's mounting is submitted) · `57` (above) · `63` and the EDLC half of `51` (no EDLC in the node; `51`'s Arrhenius kernel is live, `01_02 §2`) · `62` · `98` · `123` (wind; HW.43 archived 2026-12-19, returns with a named consumer of stem strain).
- **Not here at all:** how deep a stem freezes — `79` steps a conduction column with no heat of fusion (Scots pine, DBH 38, 100 mm of sapwood) and
  caches the CAMBIUM only (its shifts and its hours below −5 … −20 °C); never quote that as a depth · whether a cell lasts — `tools/firmware/primary_cell_life.rb`
  (skill `firmware`; its cold-capacity rows are read off a graph by eye), while `71` · `81` · `110` are written against an EDLC the node no longer has ·
  the pilot's data logger — `00_07` FW.70 · HW.54: the «logger» of `117` · `118` · `124` · `125` is a light meter on the stem's face.
- **One host everywhere:** the stem models stand on Scots pine, DBH 38–60 cm, and no script takes a species — §When Modifying #62.

## Citations (DOI-verify)

Founder fully delegates citations/Zotero («все на тобі», no Zotero in his workflow) → **Crossref IS the arbiter; verify every DOI end-to-end.**

The rules are Critical Rules #36–#46 above (bodies in `rules.md`); cite them by that number.

## Script Dependency Graph

Edges only — `A → B` means B reads A's cache or imports A. The roster is `ls scripts/` and per-script status is
`PIPELINE_STATUS`. A change re-runs everything LIVE downstream of it (§When Modifying #15); the frozen and the records
stay as they are (§When Modifying #37), and a FULL re-run waits for the numpy/scipy bump (§When Modifying #61).

⚠️ **Price the cascade first** — the cost column of `tools/in_silico/README.md`. One edge costs a night: `79`, ≈ 6.4 h as last measured
(2026-10-18), and it takes `71`'s ε, sky view and convection kernels. So a new literature value enters `71` as a NAMED reading beside the old one
(§When Modifying #11): when the diff of its cache (#15) shows only new keys, and no name its readers import has moved, nothing downstream is re-run.

```
Membrane (CPU, seconds):
  lib/kinetics · lib J_MAX_25C → 57 (the PTFE-GDL membrane's O₂ budget)

Anchor mechanics (CPU):
  lib/mechanics → 51 · 55 · 77 · 102 · 103      lib/beam_contact (ONE contact solver) → 55 · 68 — a solver change re-runs BOTH
  tools/cad/cem → 52 (o_ring of cathode_flange + radome; refuses a mismatch — ⊕ since 2026-09-22 also the
     radome's `bell_radius_mm`, the SAME field that DRIVES the CAD crown, so the two machine halves share one
     number instead of each typing it) · 55 (spans read at runtime)
  55 → 68 (importlib + bus_mechanical.json)
  55 (importlib: endurance, SF line) · 68 (bus_contact_equilibrium.json) → 86 (coaxiality priced as a Soderberg mean; 55's cache is its control)
  55 (importlib: spans from the CEMs, the liner, SF; bus_mechanical.json: the grip rows) · 86 (importlib: soderberg;
     coaxiality_allocation.json) · 87 (pogo_sway_transfer.json: the shift) · 90 (importlib: DAILY_*; pogo_thermal_gap.json:
     the L1 margins) · 77 (anchor_torque_path.json) · 78 · 79 (flange_cambium_heat/frost.json: the cambium extremes) → 102
     (wire_liner_shear_lag.json — the wire in its liner, root load and pad travel per share, on both spans)
  102 (importlib: Pair, soderberg_k; its cache: the grid, the flip CTEs, the hot preload per span) · 55 (importlib: spans,
     CEM shank Ø and length) · 77 · 78 · 86 · 87 → 103 (anchor_wood_share.json — the wood's share per bond state, the flange
     on the bark and on a Zone-3 fit); a change to 102's closed form or to the flange CEM re-runs 103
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
     cold end) · 122 (capsule_cold_edge_second_reading.json — every reading of the same edge on MERRA-2's air, inside the
     sensors' range and below it) · firmware/scripts/bench/10_dendro_cal.py (the session blocks' exact field, control 16) ·
     the radome and cathode-flange CEMs → 114 (dendrometer_support_budget.json — a point dendrometer on the anchor); a
     re-run of 78, 81, 103, 110 or 122, a change to 71's loader, the bench's block field, those lib constants or either CEM
     re-runs 114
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
  115 (importlib: cover_readings, and through it 110's irradiance, 79's weather, sun, faces, snow and REFLECT_ENDS, 71's
     geometry; pv_face_snow_frost_azimuth.json — a control) → 118 (kinetics/stem_face_cover_power.json); a re-run of 115 re-runs 118
  79 (importlib: simulate · column_table · load_weather · sky_emissivity and the frost thresholds, and through it 78's layers,
     58's T_PHLOEM and 71's data header — 79's CACHE is not read) · data/power_cherkasy_longwave → 120
     (thermal/sky_longwave_product.json)
  data/station_cherkasy · data/era5_cherkasy (hourly, daily mean) · data/power_cherkasy_longwave → 121
     (thermal/cold_edge_station.json) — no script upstream
  81 (importlib: solve · t_env4 · stats, and through it 79 and 71; capsule_cold_edge_sky.json) · 120 (importlib:
     frost_point_as_dew_point) · 121 (importlib: load_era5 and its data paths; cold_edge_station.json) → 122
     (thermal/capsule_cold_edge_second_reading.json); a re-run of 81 or 121, or a change to 71's kernels or 79's sky, re-runs 122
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
  52 ⟷ 73 — a LOOP: 73 asserts its socket pocket against z_stack_tolerance.json `applied_gland`, 52 reads 73's lug-root
     capacity (collar_wall_inversion.json — the rim-clamp requirement is checked against it) · tools/cad/cem → 73 (radome,
     cathode_flange); after a change to either CEM run 52 → 73 → 52
  52 (importlib: POGO_TRAVEL · POGO_WIN; z_stack_tolerance.json `rim_datum_creep` · `applied_gland` rim cavity) · 55 (importlib: MU_SWEEP · D_BUS · INFINITE_LIFE_SF; bus_mechanical.json `interference_window.cold_press_fit`, the liner wall's ceiling) · 86 (importlib: soderberg; coaxiality_allocation.json, the seam k it carries the ceiling onto) · 77 (anchor_torque_path.json:
     the depth span) · tools/cad/cem (radome envelope) → 87 (pogo_sway_transfer.json)
  52 (z_stack_tolerance.json: squeeze window, groove, `rim_datum_creep`) · 73 (collar_wall_inversion.json: lug-root rows) · 87
     (pogo_sway_transfer.json: the end-of-life O-ring need) → 88 (oring_reaction_band.json; the Parker Figure 2-4 transcription
     lives in the script) — 52 and 73 still read lib `GENEROUS_ORING_BOUND_N`; the root package that was to replace it left with the HW.9 narrowing (2026-12-14), and 52 is a record since Б2 (its header names its live readers)
  55 → 77 (bus_mechanical.json: the lock insertion window) · tools/cad/cem → 77 (gyroid · sleeve geometry at runtime)
  62 → wind_duty_cycle.json → 55 (cycle budget; 55 prints NOT COMPUTED without it)
  62 (wind_duty_cycle.json: the Beaufort anchors) · 98 (field_strain_campaign.json: the Beaufort-5 threshold, January's
     hours as a control) · data/station_cherkasy (GSOD wind, MERRA-2 daily and hourly) · data/era5_cherkasy (hourly wind) ·
     62's input file (a control on its day rule) → 123 (wind_reanalyses_station.json — the two reanalyses of the wind
     against the station); a re-run of 62 or 98 that moves a threshold re-runs 123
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
  71 · 74 → 98 (importlib: 71's hourly loader — the ERA5 10 m wind, fixed UTC+3 · 74's loader — the site humidity against
     the LiFePO4 sheet; the field strain campaign's length replayed
     year by year per start month and its battery trips, power figures read in the two TreeMMoSys primaries) — a change to
     either loader or the ERA5 files re-runs 98
  52 · 71 · 73 · 81 → 82 (caches only: 73's socket band Ø · 52's collar chain and print floor · 71's capsule requirement ·
     81's cold edge; tools/cad/cem → 82, the slot clearance) — a change to any of the four caches re-runs 82
  52 (z_stack_tolerance.json: the RF-deck rows over the flange) · tools/cad/cem (cathode_flange's thickness) ·
     firmware/common/lora_phy.h (the carrier) · lib DBH_MIN_CM · DBH_MAX_CM · BARK_DEAD_RIDGE_DBH38_MM ·
     BARK_SINGLE_RIDGE_MM_BY_DBH_CM · LIVE_PHLOEM_MM_THIN_END · LIVE_PHLOEM_MM_THICK_END_READING → 107 (radio/stem_radio_shadow.json
     — the stem's radio shadow at 868 MHz; its permittivity readings live in the script); a re-run of 52 re-runs 107
```
