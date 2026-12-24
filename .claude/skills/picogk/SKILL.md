---
name: picogk
description: "Use when working on the silken_net Code-as-CAD surface — PicoGK voxel/SDF geometry in tools/cad/ and the CEM (Computational Engineering Model) manifests that drive it. Live: the Ti-coin coupon and the PEEK radome (its mount is undecided, 00_07 DOC-T.131); frozen since Б2: the cathode flange, the mechanical lock, the Zone-2 sleeve, the flange↔radome assembly. Examples: 'build the Ti-coin STL', 'add a CEM part', 'factory drawing of a CEM part', 'edit a note in a CEM manifest', 'redraw a gallery sheet', 'fill the build-record of a batch', 'is this feature resolvable at this voxel', 'why does a part crash with «outside value 0»'. NOT this skill: flat laser-cut parts → tools/fixture/*/README.md (plain Python, no CEM); boards and schematics → tools/pcb/*/README.md (KiCad); strength, heat and RF of the same parts → in-silico; a PicoGK or ShapeKernel bump → dependency-update. ⛔ The gyroid anode, its voxel-FE and topology tracts left with the three-zone anchor (⚖️ Б2, 01_03 §4; bodies at tag pre-b2-cut-2026-12-04). Covers `verify`, the resolution and CEM-provenance gates, `build-record` and the drawing tract (`draw` → SVG for people + DXF for the factory; an absent field prints NOT SPECIFIED IN CEM; the gallery in docs/images/cad is redrawn by hand). Gotcha bodies in gotchas.md — open it before touching a generator, a manifest, draw or verify; recipes in tasks.md — before any CAD task. Routes to 01_02 §6 + tools/cad/README; does not restate."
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
| `docs/00_07_Action_Plan_Tracker.md` HW.17 · HW.3 · DOC-T.131 | Live CAD-facing legs, each waiting on an event: HW.17 — `draw radome`, refused until the LAST of three inputs lands (the mount — DOC-T.131 «Б2 — подання» · the BME280 pocket floor — HW.29 · the gasket gap — HW.32) · HW.3 — the `build-record` of the 55-coupon batch and the next coupon order. The anchor-part items are in §🗄️ or narrowed (bodies at tag `pre-b2-cut-2026-12-04`); the 3MF export has no leg, only a vendor's yes builds it (`01_02 §6`); the pilot (HW.54) takes no part from `tools/cad`. Read the item's `**Стан:**` there, not this row |
| `docs/00_03_TRL_Matrix_HIL_and_Beyond.md §3.6` | Code-as-CAD vs generative-AI; In-Silico for the Hardware stream |
| `tools/cad/docs/drawings_program.md` | Drawing research and decisions: §7 — what is drawn and what deliberately is not, each with its ground · §8 — the founder's decisions (DXF + SVG, ISO 1st angle, item 5 — the VENDOR form of a sheet) |

> **Not here:** flat laser-cut parts → `tools/fixture/*/README.md` (plain Python, its own `--check`) · boards and schematics → `tools/pcb/*/README.md` (KiCad) · strength, heat and RF of the same parts → `in-silico` · a kernel or submodule bump → `dependency-update`.
>
> Voxel/triangle counts and porosity drift with voxel size — don't hardcode them ([[feedback_no_volatile_counts]]); MEASURE via `verify`.

**State** lives in `00_07` (the row above), not here; memory keeps the router `[[project_01_picogk_code_as_cad]]` and its journal `[[log_picogk_cad]]` — the bodies, with their numbers.

## Gotchas Not Obvious From Docs

**Bodies live in `gotchas.md` — open it before touching a generator, a CEM manifest, `draw`
or `verify`.** Below is one generated line per gotcha: the line is the CARRIER, meant to stop you
mid-action; the mechanism and the bounds are in the companion. Numbering is
append-only (`0a` · `0b` · `4a` · `9b` are items of their own).

<!-- PICOGK-GOTCHAS-INDEX:AUTO — generated from gotchas.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

0. A manifest number can silently elect a branch canon still calls open — before you quote a CEM value as a decision, ask whether anyone ever decided it
0a. «CEM json = parameter SSOT» is true only where the manifest SPEAKS — and `cem_canon_sync` guards exactly that half, so the silent half has no gate at all
0b. A manifest can be silent for a SECOND reason, and this one is worse than a default: the record has no SLOT, so the key you write EVAPORATES
1. Render lattices via `new Voxels(IImplicit, BBox3)` + `BoolIntersect`
2. Retired with the gyroid (Б2) — the radial SDF degenerates near its own axis; body at tag `pre-b2-cut-2026-12-04`
3. Run headless through `Library.Go(voxel, task, bEndAppWithTask:true)`, never `new Library()` — and headless CI cannot run it at all
4. Retired with the gyroid (Б2) — `wallParam` means different things on sheet and on network; verdict in `01_02 §6` (numbers at tag `pre-canon-cut-2026-12-24`), body at tag `pre-b2-cut-2026-12-04`
4a. Retired with #4 — porosity moves with the voxel, so it is measured and never quoted (`SKILL.md` keeps that line)
5. The voxel grid's floor and the printer's floor are two different ceilings — check a fine feature against BOTH, because passing one says nothing about the other
6. Keep `ImplicitUsings` ENABLED for the vendored `src/SilkenCad.Leap`, and the strict knobs ON only for our own code
7. Set `DOTNET_ROOT=$HOME/.dotnet` when running the apphost binary directly, and look for its lowercase name `silkencad`
8. Judge the convergence of a topology by the COUNT of pieces, never by their volume fraction — the fraction settles first and certifies a topology that is still wrong
9. A FILLED (solid) body must come from ShapeKernel `voxConstruct`, NOT `new Voxels(IImplicit, BBox3)` — unless your field is CLOSED, and that exception is measured, not theoretical
9b. A body can render PERFECTLY in its own grid and add NOTHING to the assembly — and its own volume is the metric that hides it
10. `render`/`section` (presentation) need a display + the screenshot is TGA
11. A drawing must never invent or silently drop a field — an absent value prints `NOT SPECIFIED IN CEM`, and the next `??`-default will read as innocent as the four fixed on 2026-08-28
12. A toy-scale test proves the algorithm compiles and handles its edge cases, never that it survives REAL geometry at true scale — run the verb on a shipped manifest before you trust a green suite
13. Every numeric field of every `cem/*.json` must carry a DECLARED GROUND, and this is a HARD gate since 2026-09-12 — adding a field without one reds `docs.yml`
14. A cache filename must encode every axis along which its rows differ — the axis missing from the name is where an overwrite goes quiet
15. A direction or a sign in a CEM field is read in TWO frames — the author's assembled/world view and the code's part-local frame — so pin the FUNCTION in the part's frame, never the sign
16. A sampling grid commensurate with the structure it samples measures the grid's PHASES, not the structure — before sweeping a level, ask whether that level can move the sampled values at all
17. `out/` is OUTSIDE every gate we own, and that is where the VENDOR's copy lives
18. A mutation probe that restores a `.cs` with an OLDER mtime is not restored for MSBuild — and the next probe's red is the previous probe's leftover
19. Editing a `cem/*.json` through a JSON PARSER rewrites the whole file, and the reformat hides the one line you meant to change
20. The gallery has TWO artefact kinds with DIFFERENT triggers, and only one of them is pinned — so the reflex that says «re-run the drawing loops» (#18 ⊕) leaves the renders stale by its own wording
21. Moving a ROOT dimension is not a manifest edit — it is an inventory of every CARRIER OF THE NUMBER, by class, and the gates cover a third of them
22. Order is load-bearing: apply a ratified GEOMETRY change first, then run the measurement that stands on it — before a run, ask whether a verdict already ratified but not yet applied changes this part
23. A boundary case that names a condition the body does not admit is a READING of that condition, never its bound — before writing «the X side», name the theorem's condition and ask whether THIS body admits it
24. A «FROZEN» line on a sheet does not silence the notes beside it — every note that promises a future the freeze cancelled must turn into the past, or the vendor reads both
25. A tracker ID inside a manifest note or a verb's output is an expiry date — cite canon for the norm, and name an item only for what is still OPEN

<!-- /PICOGK-GOTCHAS-INDEX -->

## Common Tasks

**Recipes live in [`tasks.md`](tasks.md) — open it before you START any CAD task** (a part, a drawing, a vendor pack, a build-record, a render, `verify`). They carry live verdicts and traps inline, so never work a task from memory of this skill.

## Source Files

**The role of every file lives in [`tools/cad/README.md`](../../../tools/cad/README.md) §Layout — its one home** (a second copy here drifted from it both ways and was folded in, DOC-T.123). Read the file's row there before opening it; the traps that fire mid-edit are the gotchas above.
