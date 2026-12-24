---
name: picogk
description: "Use when working on the silken_net Code-as-CAD surface — PicoGK voxel/SDF geometry generation in tools/cad/ (live: the Ti-coin coupon and the PEEK radome; frozen since Б2: the cathode flange, the mechanical lock, the Zone-2 sleeve and the flange↔radome assembly) and the CEM (Computational Engineering Model) manifests that drive them. Examples: 'build the Ti-coin STL', 'add a CEM part', 'make a factory drawing / DXF', 'add a surface-finish or coating note to a CEM', 'is this feature resolvable at this voxel', 'why does a part crash with «outside value 0»', 'set up the .NET CAD project'. ⛔ The gyroid anode and its voxel-FE, cell-shape and topology tracts left with the three-zone anchor (⚖️ Б2, 01_03 §4; bodies at tag pre-b2-cut-2026-12-04) — the anchor_zone1 manifests stay only as data for in-silico 58 and 77. Also covers the resolution-adequacy and local-verify gates (`dotnet run -- verify`); the CEM provenance gate (every numeric field carries a declared ground); and the engineering-drawing tract (`draw <cem>` → SVG for people + DXF for the factory, an absent field prints NOT SPECIFIED IN CEM, the committed gallery under docs/images/cad lags its generator unless re-run). Gotcha bodies in gotchas.md — open it before touching a generator, a manifest, draw or verify; task recipes in tasks.md — open it before any CAD task. Routes to 01_02 §6 (stack, Noyron methodology, drawing norm) + tools/cad/README; does not restate."
---

# PicoGK Code-as-CAD (`tools/cad`)

Navigation aid + non-obvious gotchas. The **SSOT is the docs + code + `tools/cad/README.md`
below** — this skill points, it does not restate (so it can't drift). Verify a fact at its
home before trusting a summary. Methodology (per LEAP 71 Noyron): a CEM is a *deterministic
algorithm*, not generative ML — an agent writes the generator, the generator computes the geometry.

## SSOT Documents — Read These First

| Document | What it covers |
|----------|----------------|
| `tools/cad/README.md` | Operational home: layout, local-verify recipe, a short gotcha subset (the full list is this skill's `gotchas.md`), license |
| `docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md §6` | PicoGK stack (.NET 10, PicoGK 2.3 NuGet + ShapeKernel/LatticeLibrary submodules), Noyron methodology, real API, honest caveats — **and the ⛔ register of what the method deliberately does NOT take** (V&V 40 · MBD/AP242 · PLM · digital signing · FsCheck/Stryker · ISO/ASTM 52910/52911 · multi-resolution), each with its ground: read it before proposing any of them again — **and the engineering-drawing NORM**: why a drawing is derived from the CEM and not the mesh, the two readers (SVG clips, DXF does not), the loud-absence rule, what the acceptance contract must carry. The tools-local file below stays the RESEARCH + phase roster |
| `docs/01_01_Coaxial_Gyroid_Topology_and_PEEK.md` | ⚫ tombstone since Б2 (whole page; bodies at tag `pre-b2-cut-2026-12-04`). Ti-coin coupon verdicts and face area → `01_02 §2`, alloy moduli → `01_02 §7` |
| `docs/00_07_Action_Plan_Tracker.md` HW.17 · HW.3 · HW.33 · HW.8 · HW.1 · HW.23 (both §🗄️ 2026-12-08) | Live CAD-facing work: HW.17 the radome drawing (the `draw radome` leg, moved there when HW.1 went to §🗄️ on 2026-12-08 — the anchor part-RFQ and its vendor-form part sheets left with HW.1) · HW.3 the first real batch's `build-record` (the leg came from HW.51); the 3MF export has no leg and is built only on a vendor's yes (`01_02 §6`); the radome's mount is open — leg «Б2 — подання», `00_07` DOC-T.131; pre-Б2 design points at tag `pre-b2-cut-2026-12-04`. ⚫ The anchor-geometry CAD legs lost their subject with Б2 (`01_03 §4`): the lock integration into the anode (HW.26) and the periodic and traction FE cases with the step ladder (HW.23) left with the code (tag `pre-b2-cut-2026-12-04`); the other anchor-geometry legs (HW.33 · HW.3 · HW.8; HW.34 went to §🗄️ on 2026-12-13) lost their subject too, and the manifests they stood on stay in the tree, frozen or as data; the tracker step of «Б2 — застосування» (`00_07` DOC-T.131) archives or narrows the items it lists — read their `**Стан:**` there, not a summary here |
| `docs/00_03_TRL_Matrix_HIL_and_Beyond.md §3.6` | Code-as-CAD vs generative-AI; In-Silico for the Hardware stream |
| `tools/cad/docs/drawings_program.md` | Engineering-drawing program: CEM-native DXF (netDxf) + SVG, the ASME-Y14.5≠projection fix, lattice-as-inspection-card, phased §7 rollout |
| `extern/.../README_ImplicitLibrary.md` | LEAP's own implicit/TPMS guide — reference only; the gyroid anode (removed with Б2) did NOT use it — it had its own SDF |

> Voxel/triangle counts and porosity drift with voxel size — don't hardcode them ([[feedback_no_volatile_counts]]); MEASURE via `verify`.

**State** lives in `00_07` (the items in the table above), not here; memory keeps the router `[[project_01_picogk_code_as_cad]]` (⊕ its journal twin `[[log_picogk_cad]]` — the BODIES, with their numbers), and the curator lessons born in CAD sit in their class homes (applying a ratified verdict → `[[feedback_verdict_lifecycle]]`) · `[[project_01_anchor_bus]]` (bus router + the PEEK-liner trap, gotcha #0 — the bus left with Б2) · `[[project_ebfc_q1_paper_program]]` (the Б1 tombstone-router: the Ti-coin bake-off this CAD fed was cut with EBFC, 2026-11-22).

## Gotchas Not Obvious From Docs

**Bodies live in `gotchas.md` — open it before touching a generator, a CEM manifest, `draw`
or `verify`.** Below is one generated line per gotcha: the line is the CARRIER, meant to stop you
mid-action; the mechanism and the bounds are in the companion. Numbering is
append-only (`0a` · `0b` · `4a` · `9b` are items of their own).

<!-- PICOGK-GOTCHAS-INDEX:AUTO — generated from gotchas.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

0. `tools/cad/cem/*.json` is the parameter SSOT, and its `liner 0.15 mm` is now a RATIFIED branch — but read why before you touch it
0a. «CEM json = parameter SSOT» is true only where the manifest SPEAKS — and `cem_canon_sync` guards exactly that half, so the silent half has no gate at all
0b. A manifest can be silent for a SECOND reason, and this one is worse than a default: the record has no SLOT, so the key you write EVAPORATES
1. Render lattices via `new Voxels(IImplicit, BBox3)` + `BoolIntersect`
2. Retired — radial gyroid near the axis: `ImplicitRadialGyroid` degenerates near r=0, so a small part near its own axis took a cartesian gyroid (still stated in `01_02 §6` «Реальний API»; the live `smoke` verb still uses it on an annulus, never at r→0); body at tag `pre-b2-cut-2026-12-04`
3. Run headless through `Library.Go(voxel, task, bEndAppWithTask:true)`, never `new Library()` — and headless CI cannot run it at all
4. Retired — gyroid `wallParam`: a dimensionless level that sheet and network read differently, and the refuted SDF-band cause of the coarse-voxel porosity collapse (verdict: one line in `01_02 §6` «Контракт поля SDF», numbers at tag `pre-canon-cut-2026-12-24`; «measure porosity per voxel» stays in `SKILL.md` and `tools/cad/README.md`); body at tag `pre-b2-cut-2026-12-04`
4a. Retired — pointer to #4: «porosity is voxel-dependent → MEASURE it» and the refuted coarse-voxel cause, both retired with #4; body at tag `pre-b2-cut-2026-12-04`
5. ⚫ Lattice half removed with Б2 (topology-dependent printability, gradient shear — body at tag `pre-b2-cut-2026-12-04`); live half — Voxel-resolution floor + gradient distortion — the grid's floor and the printer's floor are different ceilings, and the printable one depends on topology
6. Keep `ImplicitUsings` ENABLED for the vendored `src/SilkenCad.Leap`, and the strict knobs ON only for our own code
7. Set `DOTNET_ROOT=$HOME/.dotnet` when running the apphost binary directly, and look for its lowercase name `silkencad`
8. ⚫ Subject removed with Б2 (body of the removed code at tag `pre-b2-cut-2026-12-04`); the lesson is portable — Connectivity needs WALL-resolution, not pore-resolution — sample the SDF finer than half the thinnest wall, and judge by the COUNT
9. A FILLED (solid) body must come from ShapeKernel `voxConstruct`, NOT `new Voxels(IImplicit, BBox3)` — unless your field is CLOSED, and that exception is measured, not theoretical
9b. A body can render PERFECTLY in its own grid and add NOTHING to the assembly — and its own volume is the metric that hides it
10. `render`/`section` (presentation) need a display + the screenshot is TGA
11. A drawing must never invent or silently drop a field — an absent value prints `NOT SPECIFIED IN CEM`, and the next `??`-default will read as innocent as the four fixed on 2026-08-28
12. ⚫ Subject removed with Б2 (body of the removed code at tag `pre-b2-cut-2026-12-04`); the lesson is portable — `TopologyCrossChecks.cs` (ARCH.25 third phase, 2026-09-09) — Euler-χ / tortuosity / as-printed cross-checks, wired into `verify` as `[nice-to-have]` INFORMATIONAL lines, not the `VERIFY OK/FAILED` gate
13. Every numeric field of every `cem/*.json` must carry a DECLARED GROUND, and this is a HARD gate since 2026-09-12 — adding a field without one reds `docs.yml`
14. ⚫ Subject removed with Б2 (body of the removed code at tag `pre-b2-cut-2026-12-04`); the lesson is portable — A bare `fea --fit` OVERWRITES a canon-pinned cache with a DIFFERENT SPECIMEN, because the filename carries the RESOLUTION and not the SIZE
15. A direction or a sign in a CEM field is read in TWO frames — the author's assembled/world view and the code's part-local frame — so pin the FUNCTION in the part's frame, never the sign
16. ⚫ Subject removed with Б2 (body of the removed code at tag `pre-b2-cut-2026-12-04`); the lesson is portable — A constant-period lattice sampled at a step that divides its period is PHASE-LOCKED — and `--step-div N` takes the step FROM the period, so on a constant-period part EVERY divisor is such a step, by definition
17. `out/` is OUTSIDE every gate we own, and that is where the VENDOR's copy lives
18. A mutation probe that restores a `.cs` with an OLDER mtime is not restored for MSBuild — and the next probe's red is the previous probe's leftover
19. Editing a `cem/*.json` through a JSON PARSER rewrites the whole file, and the reformat hides the one line you meant to change
20. The gallery has TWO artefact kinds with DIFFERENT triggers, and only one of them is pinned — so the reflex that says «re-run the drawing loops» (#18 ⊕) leaves the renders stale by its own wording
21. Moving a ROOT dimension is not a manifest edit — it is an inventory of every CARRIER OF THE NUMBER, by class, and the gates cover a third of them
22. Order is load-bearing: apply a ratified GEOMETRY change first, then run the measurement that stands on it — before a run, ask whether a verdict already ratified but not yet applied changes this part
23. ⚫ Subject removed with Б2 (body of the removed code at tag `pre-b2-cut-2026-12-04`); the lesson is portable — A boundary case that names a condition the body does not admit is a READING of that condition, never its bound — and on a cut porous part the static (traction) modulus is such a case
24. A «FROZEN» line on a sheet does not silence the notes beside it — every note that promises a future the freeze cancelled must turn into the past, or the vendor reads both

<!-- /PICOGK-GOTCHAS-INDEX -->

## Common Tasks

**Recipes live in [`tasks.md`](tasks.md) — open it before you START any CAD task** (a part, a drawing, a render, a resolution run, `verify`, an assembly audit, a submodule bump). They carry live verdicts and traps inline, so never work a task from memory of this skill.

## Source Files

**The role of every file lives in [`tools/cad/README.md`](../../../tools/cad/README.md) §Layout — its one home** (a second copy here drifted from it both ways and was folded in, DOC-T.123). Read the file's row there before opening it; the traps that fire mid-edit are the gotchas above.
