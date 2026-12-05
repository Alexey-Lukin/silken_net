# PicoGK — task recipes (the bodies)

> **Companion file of the `picogk` skill. Open it before you START any CAD task** — a part or SKU, the
> anchor geometry, the bus wire, a lattice, a drawing, a render, an FE or resolution run, `verify` or
> `converge`, an assembly audit, a submodule bump. Each recipe carries its live verdicts and traps inline;
> the numbered gotchas they cite (`gotcha #N`) are in [`gotchas.md`](gotchas.md).
>
> ⛔ **Not numbered, on purpose:** a second numbered series in this skill would make every bare
> `picogk #N` citation ambiguous (the `deploy` split paid exactly that). Cite a recipe by its bold name —
> `picogk` `tasks.md` «Welded bus wire».

- **Add a part / per-species SKU**: write `cem/<name>.json` (with a `kind`) + a generator in
  `src/SilkenCad/` + wire the `build`/`verify` switch in `Program.cs`; give every numeric field a declared
  ground in `tools/cad/cem/_provenance.json` (gotcha #13 — HARD in `docs.yml`); `dotnet run -- verify`. A new anchor
  SKU also needs its baseline (`verify --write-golden` — without a golden it passes unpinned) and meets the
  `AnchorTests` shipped-manifest pins (topology · bus-rod field · coating restriction · tolerance block).
  🔴 **An anchor SKU whose core or rim period is below 1.3 mm** (the smallest period ever measured — `stepped`'s rim)
  re-runs the raw ⊥ normalised porosity A/B of `01_02 §6`, bullet «Контракт поля SDF», BEFORE it ships — recipe
  «Change anchor geometry»; that period is one of the two events the «do not switch to normalisation» verdict names.
- **Change anchor geometry**: edit `cem/anchor_zone1.*.json` (Ø, period, wallParam — and `bus_rod_diameter_mm`, which declares the WELDED WIRE, an assembly part: the anode is printed with NO core and `Zone1Anode.InnerRadiusMm` returns 0 for every manifest, pinned by `AnchorTests.The_Printed_Part_Carries_No_Core`. The wire field still has to BE there — `Every_Shipped_Anchor_Cem_Declares_Its_Bus_Rod_And_No_Bore` reds on a manifest that omits it or carries a bore key, which would otherwise evaporate on parse).
  Geometry numbers and the founder decisions on them are owned in canon (`01_01 §5`); the open anchor-geometry legs live in `00_07` HW.33; **MEASURE
  porosity after** (gotcha #4). 🔴 A core or rim period below 1.3 mm (below every period ever measured) also re-runs
  the raw ⊥ normalised A/B — `normalise_field` true ⊥ false over voxels 0.1–0.4 mm — against `01_02 §6` «Контракт поля
  SDF»: that verdict stands on a zero set the clamp does not move, and a period that small is the event its ground
  names (gotcha #4; the item is archived, `00_07` §🗄️ HW.49). Render via `Zone1Anode.Anode` (the ctor route, gotcha #1).
  ⚖️ **Topology = `network`** — every shipped `anchor_zone1.*` but `stepped` declares it; `stepped` is a
  separate, already-decided THIRD branch (`ZonedGyroid`).
  🔴 **The live rule is that `wallParam` NEVER carries across a topology flip, and it is not cosmetic:**
  the param is a BAND on sheet (`|eq| < 0.5·w`) and a LEVEL on network (`eq < 0.5·(w−1)`), so a sheet-era
  value lands network at a different porosity AND stiffness. Canon reports apparent stiffness per axis and
  carries no GPa target (`01_01 §5.2`): a formula-only GPa figure under the canonical `C`/`n` pair (axial only —
  the radial axis has no formula pair) is an estimate that must be marked as one — never quote a bare GPa
  figure as a target. Re-solve against the
  porosity target FIRST: on network the porosity is a function of the LEVEL, not of the period, so one
  `wallParam` serves every species SKU (curve and working point: `01_02 §6`; per-SKU values: the goldens).
  🔴 **Two traps this branch arms, both silent.** (a) The `graded_porosity` SKU grades
  the wall itself, and on network its rim needs a NEGATIVE level; the old
  `GyroidWallParamRim > 0f` sentinel swallowed that back to the core value, i.e. the manifest would state
  a gradient and the geometry would be constant, with nothing red. The field is nullable now — but the
  general form is the lesson: **a `> 0` sentinel encodes «≤ 0 is meaningless», and a topology change can
  make ≤ 0 ordinary.** (b) The CLI `scan` swept `wallParam` from 0.2, so the ratified working point sat
  OUTSIDE the sweep and the command would have answered "no working window" on a sound part; the bounds
  are topology-dependent now (`WallScan`; the measured network window: `tools/cad/README.md`).
  📐 The specific-surface price of network is measured per SKU (`01_01 §5.5`) — quote that, not the rounded «~2×».
- **Move a ROOT dimension (dome/flange Ø — applied 2026-09-30, `00_07` HW.33; the flat crown and the rim boss followed the same shape)**: the value is a DERIVED number now (`radome.json` `dome_diameter_mm` = board-contour target + 2 × collar (the SLM print-floor default, the ground since 2026-10-01 — model 73, `02_02 §4.4`) + 2 × rim boss, chain in `_provenance.json`, class `derived`), so a move starts at the TARGET (`02_01 §3.5`, `ruby tools/firmware/board_area_budget.rb`), not at the field. Then the carrier inventory of gotcha #21, in its order: CEM + provenance → `Cem.cs` defaults (flange = dome, pinned equal) → xUnit pins with typed radii → `dotnet test` → `52`/`71` rerun → `pytest tests/test_doc_cache_sync.py` names the canon sentences → value-grep the tree (live ⊥ dated) → vendor letters → skill rows / READMEs → `draw cem/cathode_flange.json` + copy the SVG into `docs/images/cad/` (gallery SHA pin) → `board_area_budget.rb --assert` (target → dome → ceiling → fill ≤ 70 %). ⚠️ Every levers-before-the-freeze verdict (`02_02 §3.5`: gland fill · thinner cord) is RE-JUDGED by the move, not skipped — the 09-30 pass kept 80 % as a delegated verdict with its price written in canon. ⛔ `draw radome` stays refused until the collar leg, the BME280 pocket floor (`00_07` HW.29) AND the pocket gasket gap (`pocket_gasket_gap_mm`, `00_07` HW.32) all leave placeholder — the live list is the `draw radome` leg of `00_07` HW.1, mirrored by the deferral note in `radome.json` — or the floor prints as loud absence (gotcha #11), a form not chosen; the PNG renders are display-gated (gotcha #20) and lag.
- **Welded bus wire (`01_01 §1.4` + `§3` step 1b, HW.1/HW.34, SHIPPED)**: `bus_rod_diameter_mm` declares the WIRE. ⛔ **It is NOT printed with the anode** — ⚖️ founder 2026-09-18 applied the welded branch in CAD: the part has no core (lattice to the axis), `Zone1Anode.BuildMonolithic`/`BusRod` and `fea --with-rod` are REMOVED (gotcha #14), `Zone1Anode.Build` is the gyroid alone, and the wire body lives in `AxialStack` starting at the anode's TOP FACE (`BusWireBottomZMm`), where the weld seam and the cantilever root coincide. The golden baselines and the sub-floor shares were re-measured on the welded body (`01_02 §6`). ⚠️ **Why the route matters even though the CAD now only models the RESULT:**
  the ratified fabrication is a WELD (⚖️ 2026-09-10 — an as-printed rod carries `ENDURANCE_OVER_YIELD ×
  AS_PRINTED_DERATE`, a welded cold-drawn wire does not). Consequence you will hit: the rod's tolerance and `Sa` come from a WIRE spec canon does not
  carry, not from an LPBF surface. ⚖️ **RATIFIED 2026-09-12: both are a VENDOR INPUT entering through the Validation Gate (`00_06 §0`), not a number we pick** — an RFQ answer waiting, not an open judgment (`00_07` HW.34). ⛔ And the half that verdict REJECTED is the one that will tempt you back: "a drawn wire is smooth, so liner wear is solved" — the specific wear rate has no number and no literature figure anywhere in this tree (`55` §`wear_budget` bounds the rate the pair may have, which is a budget, not a measurement), and FMEA `#21` heads the register — scores live in `docs/protocols/hardware/fmea_fmeca_register.md` §1, never here. The CEM still has no field for either. 🔑 **Porosity stays a property of the gyroid**
  (`Anode` + the FULL cross-section envelope, `InnerRadiusMm` = 0) — porosity is measured against the
  whole Ø; the wire is not in the part, so `verify anchor_zone1` measures no rod.
  ⊕ **That is the ONE inner radius in the tree:** `build`, every topology metric
  (`Connectivity.SampleAnchor`, and through it the as-printed opening and the wall scan), per-shell porosity
  (`Validation.ShellBoundariesMm`), the FE sampler and the anchor drawing all read `Zone1Anode.InnerRadiusMm`.
  Pin `AnchorTests.Every_Anchor_Reader_Samples_The_Inner_Radius_Build_Cuts` judges the three SAMPLERS (topology · FE ·
  per-shell) against the radius `build` cuts — never against another reader, so two readers wrong the same way still
  red; the drawing calls the same function but is not in that pin.
  Cathode keeps its channel (`mechanical_lock.zone3`/flange bore); anode shank `bore→0` (solid). F3 audit =
  `AxialStack.BusRodClears` (rod + 2·liner **<** channel), and **F4
  `AxialStack.LinerCoversChannel`** — the liner must cover the channel END TO END, not merely fit it by
  diameter. ⛔ F4 exists because F3 declares that blindness and cannot close it: a tube SHORTER than the
  channel passes F3 green while leaving bare cathode metal against the bus at one end. Its axial extent
  comes from `bus_liner_protrusion_mm` (⚖️ 2026-09-12: the lower end protrudes into the PEEK
  gap, so the bore EDGE meets the tube's flank instead of its end face). ⚠️ **The comparison is STRICT**
  (00_07 HW.34, clearance verdict): at the pre-verdict channel the sum passed at ZERO nominal clearance,
  i.e. blessed a tube whose outer Ø equals the bore; it now fails exactly that, pinned by
  `Zero_Nominal_Clearance_Is_Not_A_Pass__The_Pre_Verdict_Channel`. ⛔ Its declared ceiling did NOT change:
  it still judges NOMINALS, and the diametral band of the machined bore is an open vendor question — green
  here is not proof that a real pair mates.
- **Graded gyroid (v2, SHIPPED)**: own SDF, **NOT** LEAP `ImplicitModular` (`FunctionalScaleTrafo`
  is a hard-coded Z-demo, not radial; LatticeLibrary upstream is DORMANT — our pin IS `HEAD main`, so
  re-check it by `git ls-remote`, never by age; the one that MOVES is `LEAP71_ShapeKernel`, and its bumps go through skill
  `dependency-update`). Three CEM-driven axes
  in `Zone1Anode`: `GradedCartesianGyroid` (continuous period+wall taper) + `ZonedGyroid` (stepped
  zones). Pick by goal — continuous-gentle (≤~0.8× period ratio — a POROSITY bound only; its cell-shape half was the phase's z·k′(r) term, which sheared the pre-verdict field by height until ⚖️ `00_07` HW.33 (в) 2026-10-22 gave the part ONE axial period, the rim's — measure with `cellshape`, gotcha #5), `GyroidWallParamRim`
  porosity gradient, or `topology: stepped` for a STRONG ~2× pore contrast — ⛔ **µ-LPBF only since ⚖️ 2026-09-17: `stepped` is NOT an SLM pick** (most of its lattice metal sits below the SLM floor BY CONSTRUCTION — share: its golden, `01_02 §6`; revisit trigger: `01_01 §5.5`). **MEASURE** porosity.
- **Mechanical-lock barbs (`MechanicalLock.cs`, SHIPPED)**: asymmetric ratchet `R(z)` on the Ti shank
  — solid `BaseCylinder().voxConstruct()` + thin barb-ridge `BoolAdd` + a groove-ring `BoolSubtract` ONLY where
  `MechanicalLock.HasGroove` (which end keeps one: `01_01 §4.3 B`; a zero as the decision: gotcha #0a) + a
  central bore (`0` ⇒ SOLID anode shank, no channel — the bus wire is welded on the anode's top face,
  `01_01 §1.4`; `Ø1.35` ⇒ the cathode channel the wire threads) (gotcha #9 — never the SDF ctor for the solid).
  Tooth is over-specified in `01_01 §4.3` → keep α/β + h, DERIVE base = h·(cotα+cotβ), MEASURE in `verify`.
  Self-support holds only for a SEPARATE print laid gentle-ramp-down (`01_01 §4.3 A`; `01_02 §1.6` says only
  tip-down); where a groove IS cut it takes real DIN-471 shaft dims. In the lock's own frame the shallow α ramp
  faces z = 0 — the end that enters the PEEK first — on BOTH ends, with no direction knob (gotcha #15); the
  Zone-1 anode's frame runs the other way (z = 0 = tree side), so an integrated shank is PLACED by rotation; on
  the INTEGRATED Zone-1 body «tip-down» puts the steep face down — open, `00_07` HW.26 G4.
  ⊕ **The integrated body — `build cem/<anchor_zone1.x>.json --lock cem/mechanical_lock.zone1.json`** (2026-11-15,
  `00_07` HW.26 G3) → `out/<anode name>.integrated.<lock name>.stl`: the gyroid ∪ its lock shank as ONE fused body,
  from a second builder (`Zone1Anode.BuildIntegrated`) BESIDE `Build` — the plain `build <anchor_zone1>` still writes
  the lattice alone, so the goldens, porosity, `verify` and FE go on measuring the same object, and the lock's own STL
  (`build cem/mechanical_lock.zone1.json`) stays the standalone shank — the FEA's body, and the one the lock sheet
  dimensions from the same manifest. Exit **0** = written ·
  **1** = a finding on the BUILT mesh, nothing written · **2** = refused before anything is built (a lock with a channel —
  the cathode's · a wider anode whose lock declares no neck · a transition that would cut into the lock's lowest feature
  or past the lattice's tip · a voxel too
  coarse to tell the shallow ramp from the steep face · one too coarse to read the transition — 7 layers at least,
  `Zone1Anode.LayerReadsTransition`, so a neck set under 0.35 mm at voxel 0.05 is refused, never built into a finding · a manifest of the wrong `kind` · `--lock` without its manifest or beside `--parts`). Once both manifests are
  parsed, ANY non-zero exit removes an earlier STL of that name — `out/` is the vendor's copy (gotcha #17). What it
  reads off the built mesh BEFORE writing: the shank per one-voxel layer from the top face (the ratchet's direction by
  rise against fall, every layer's largest and smallest radius — barb rows, groove band, plain shank), each row's crest
  by azimuth (`MechanicalLock.CrestFindings`, the reading `verify mechanical_lock` takes), the seam (the largest
  surface runs tip to top face, no other surface rises above the seam plane — the step where the neck replaced
  lattice), the transition (below) and the Z extent against the two manifests. ⛔ **What it does NOT check is a pinned table — read it, never restate a number from it:**
  `MechanicalLockTests.The_Mesh_Check_Lets_Through_What_Its_Tolerances_Declare`, whose header also names what no
  reading here can show at all (the lattice below the seam is on that list); what the BODY does not settle — the print
  orientation (G4), whether the neck g is enough (a placeholder), the lock (one for every SKU — ⚖️ 2026-11-15, yet
  named by the command line, no manifest names it), a voxel no golden covers — is the header of
  `Zone1Anode.BuildIntegrated`.
  ⊕ **A SKU of another Ø (broadleaf Ø10 · oak Ø12 · tropical Ø13) meets the shank through the TRANSITION** (⚖️ founder
  2026-11-15 — clause `01_01 §4.3 A`, `Zone1Anode.TransitionOf`): one lock and one sleeve for every SKU; L + S and the
  junction plane z = L stay. WIDER (oak · tropical): a FLAT step to Ø11 at z = L − g and a solid Ø11 neck g up to the
  sleeve, so the depth stays the press fixture's — the neck is the lock's shank BUILT g LONGER (one solid, no two faces
  on a plane), g = the lock manifest's `neck_length_mm`, a placeholder with a declared ground; 0 ⇒ a wider anode is
  REFUSED, never a step at the sleeve. NARROWER (broadleaf): the shank's foot turned down inside the bore, its half-angle
  DERIVED from two canon numbers (`TransitionHalfAngleDeg` = 90° − the 60° face `01_01 §4.3 A` calls self-supporting −
  the ±5° tilt of `01_02 §1.6`) — ⛔ that 60° is a datum, never a threshold. ⛔ A 25° cone on oak and tropical was built
  and REJECTED by the same verdict (its wedge splays the PEEK mouth under the service push) — do not bring it back as
  «the shorter transition». The verb reads off the mesh the diameters; the frustum's half-angle and face, or the step's
  position and its clearance g (a one-layer bracket — a vertex on a layer boundary feeds both layers); that the
  transition is SOLID (no surface inside it — gotcha #17 ⊕); and the stop — none in the part on any SKU, a finding
  otherwise. The tolerances are pinned rows of `MechanicalLockTests.The_Transition_Check_Passes_The_Turned_Foot_And_Names_What_Left_It`
  and its flat-step twin. ⚠️ A cut that removes lattice must not end ON the plane the lattice itself ends on: a ring cut
  topped at z = L left a 0.02 mm burr on the neck (read off the STL by layer, 2026-11-15) — it runs on past z = L. ⛔ What
  no form of the transition settles: with the tip down the solid face of the seam spans the lattice's pore openings flat
  on EVERY SKU (the Ø11 ones included) — `00_07` HW.23 · G4. ⛔ **No gate runs `build --lock`, and none holds `verify` either:**
  CI has no voxel runtime (gotcha #3 — the `cad_smoke` verify step is best-effort) and `pre-push` builds no mesh, so
  xUnit pins the pure comparison and the placement map, never the built body — deleting the check's call or its
  `return 1` reds nothing. A green suite says nothing about an STL in `out/`; the verb's exit code on the day it was
  built does.
- **Connectivity / verification (ARCH.25)** — CODE VERIFICATION, two independent routes to one topological
  fact (canon `01_02 §6`); validation needs the physical experiment we have not run: `Connectivity.cs` samples
  the CEM SDF → 3-phase grid → 6-conn flood-fill → open-pore (Archimedes) / percolation (EAAE flow-through) /
  solid-island (AM + electrical) / closed-pore (trapped-powder) / specific-surface. Pure-managed → fast
  display-less xUnit. Resolution split: gotcha #8. The `verify` gate adds open≥95% · solid-disc≤2% ·
  percolate axial+radial. Topology-agnostic by construction.
- **Cell shape by height (`cellshape`, SHIPPED 2026-10-22, `00_07` HW.33)**: `cellshape cem/<anchor_zone1.x>.json` reads
  the line-intercept fabric per height bin × radial shell (`CellShape.cs`) beside the first-order phase map's prediction,
  for the shipped field and — on a period-graded SKU — the field shipped before the HW.33 verdict and the options it weighed, plus the print-floor
  opening binned by cell → `tools/cad/cache/topology/cellshape.<name>.json`. A probe: no golden, no OK/FAILED. Read the
  STRETCHES (relative to the shell's nominal); a chord is not µCT's local thickness, so never set one against a print floor —
  the sub-floor column is that reading. ⛔ A non-default flag writes a SUFFIXED file and never the canon-cited one (gotcha
  #14's class, closed at birth); a changed instrument reds `CellShapeTests.Every_Committed_Cellshape_Cache_Was_Measured_By_Todays_Instrument`
  until the seven caches are re-run. The instrument's own floor is SAMPLING, not the lattice's cubic anisotropy (~8 % on one stretch at 400 centres, ~5 % at the caches' 1500, ≤ ~1.3 % at 6000 or on a long probe; the cubic term itself ≤ ~1.5 %, and it runs the other way) —
  and the near-axis ceiling of the phase map live in the `CellShape.cs` header. Numbers → the caches / `01_01 §5.5`.
- **Topology-convergence ladder (`converge`, SHIPPED, `00_07` HW.51)**: `dotnet run -- converge
  cem/<anchor_zone1.x>.json --divisors 24,32` samples the same connectivity metrics at each divisor of the finest period
  and writes a committed cache under `tools/cad/cache/topology/`. A probe, never a
  verification — no golden, no OK/FAILED; a rung clamped onto the adaptive floor prints «SAME GRID … proves nothing» and
  a SKU whose rungs all land there prints «NOT A LADDER». Pin `AnchorTests.Every_Committed_Convergence_Ladder_Was_Measured_On_Todays_Sampler`
  recomputes the sampler step from the CODE **and, since 2026-09-20, requires the committed rows to carry the canon
  rungs** (`Program.CanonConvergenceDivisors`, the same constant the verb defaults to) — so a run at other `--divisors`
  now reds naming the SKU and the missing rung instead of silently replacing the ladder. A WIDER ladder passes. Why a PIN and not a divisor-bearing cache name (`00_07` HW.51, 2026-09-20): a name would only separate the files — the old cache would go on lying at the old address — and would cost renaming seven artifacts plus every ref, while the pin catches the class itself (a run with a foreign divisor set). ⛔ The
  remaining ceiling: the cache name still carries the SKU only, and the pin cannot tell whether the rows came from ONE
  run — a hand-merged cache with both rungs present passes, so still read `git diff tools/cad/cache/topology/` before
  committing (gotcha #14's class). Numbers → the cache / `01_02 §6`, never here.
- **Capsule-end assembly (`Assembly.cs`, SHIPPED)**: brings Деталь 3 ↔ Деталь 4 into one frame at the
  bayonet datum (radome lock-groove ↔ flange lugs) via `MeshUtility.voxApplyTransformation` (lift; the
  per-part `Build`s stay untouched) and MEASURES the residual mismatch (radial / bayonet-Z / RF) + models
  the skirt/inboard MATE-Ø candidates. An AUDIT table — `verify` exits on a broken render only; the
  mismatch numbers are asserted by pure xUnit. Canon `02_02 §4.4`. ⚖️ **The reconcile is NOT one bench job:
  the RADIAL half was ratified 2026-09-10** (Ø25 stays — until the root verdict opened it for the board, 2026-09-29/30 → Ø29.8; a local internal rim boss carries socket + seal land,
  `skirt` withdrawn because it deletes the sealing face), **and the bayonet-Z half was RATIFIED 2026-09-11**
  (`02_02 §4.4`: lugs on a RAISED COLLAR above the sealing face) — because the mismatch is `t/2 + lockGrooveZ`,
  two positive terms, so no assignment of the frozen dims reaches zero and the lug needs a Z of its own
  (`Assembly.RequiredLugZMm`). ⊕ The two "separate" equations share `Rf + mismatch = cavityH`: lowering
  `lockGrooveZ` pays into BOTH, `cavityH` into RF alone — ⛔ but «raise the cavity» is a REMOVED branch: the
  ratified flat crown moves the headroom the other way, and the RF floor is set from BELOW by the board stack.
  The seal mate is pinned (`Assembly.SealLandBacksTheGroove`, one slot clearance of land each side, strict);
  the boss, collar and crown state → `tools/cad/README.md` «Radome / Деталь 4 (shipped)» + «Deferred»; HW.8.8 is the bench leg that follows.
- **Full axial stack (`AxialStack.cs`, SHIPPED)**: the SECOND integration artifact — brings ALL FOUR zones
  (anode → Zone-2 sleeve → flange → radome) into one axis and MEASURES the **press-fit** interfaces the
  capsule-end never touched: Zone1↔2 line-to-line (real +interference = the press-fit band on bench — band:
  `00_07` HW.3) · **Zone2↔3 = −1.0 mm = the Ø9-in-Ø11 clearance = F1, shank Ø placeholder → HW.8.9** ·
  insertion budget · span (its flange term is the thickness placeholder → HW.8.10). AUDIT table; render uses the Zone-1 **envelope** (solid Ø11 — a press-fit cares
  about OD, not porosity; also keeps the 0.2 mm voxel safe). Reuses `Assembly.Build` +
  `voxApplyTransformation`. Canon `02_02 §4.5`.
  🔑 **`BasePipe`/`BaseCylinder` Z-origin = `[0, L]` from the frame** (grows along +localZ; verified in LEAP
  `Frames.cs` — NOT centred), so stack lifts are absolute; the render overlap sleeve∩capsule is the flange
  SHOULDER on the sleeve top face, not the shank (the Ø9 floats in the bore).
  ⊕ **The Zone-1 insertion IS its own lock's whole shank (⚖️ `00_07` HW.26 G1, 2026-10-12; home `01_01 §4.3` A):** the
  stack NAMES the lock by file (`zone1_lock_manifest`) and never copies its numbers — a nested `MechanicalLockCem` fills
  absent fields from defaults whose contact zone and shank length ARE the Zone-1 lock's, so a wrong or empty copy would print
  the right window (hence the `kind` check in `AxialStack.Zone1Lock`). 🔴 **Go through `AxialStack.Load`, never
  `Cem.Parse<AnchorAxialStackCem>` alone:** the shank length is RESOLVED from the lock manifest into the `[JsonIgnore]`
  `Zone1ShankLengthMm`, so a bare parse leaves it null and every derived Z (`Zone1TopZMm`, sleeve bottom, bus bottom) throws
  «not resolved» — by design: a silent default there would be the placeholder back under another name. The window's one home
  stays `MechanicalLock.InsertionWindowMm`; the shipped insertion is its DEEP end. ⊕ The lesson the retired detector
  (`Zone1InsertionConflict`) taught, kept because it generalises: pin a detector with the value HANDED IN, never read from the
  default — a pin asserting the placeholder stays outside would have cemented the defect; on G1 the detector went entirely,
  because the insertion stopped being an input.
- **Generate an engineering drawing (`Drawing.cs` / `draw`, SHIPPED)**: `draw <cem>` emits
  **SVG (human) + DXF via netDxf (factory, opens in AutoCAD/Fusion)** — no PDF (scoped in research, never
  built); ⚠️ read gotcha #11 BEFORE touching notes/tolerances — pure-managed, no Library.Go,
  consuming the CEM `ToleranceSpec`/`NotesSpec` (zero hard-coded eng-text; `DrawingStandard` ISO/ASME
  param). Drawing carries fits, GD&T datums, post-process + coating-restriction notes, lattice-spec.
  ⊕ **A sheet that LEAVES for a vendor: `draw <cem> --vendor`** (→ `out/vendor/`; `ti_coin` and, since 2026-11-07, `mechanical_lock` — on a part sheet `extra` is PROJECTED line by line, not dropped; every other
  kind refuses until its notes are marked for the part-RFQ — 🔗 leg of `00_07` HW.1, gotcha #17 ⊕). Writing or editing a coupon note, mark what is ours — refs, verdict
  provenance, status, bake-off rationale, our-side tests — as `[[span]]`, or `[[full||vendor]]` where the cut would
  break the sentence; then READ the rendered vendor sheet whole, not the field you edited (gotcha #17, #11 ⊕) — `draw --vendor`
  prints every changed note as ours → vendor plus each dropped `extra` line, and that list is what the founder reads before
  dispatch. ⚠️ A cut can turn our REMARK into an ORDER («NOT SPECIFIED in canon» → «NOT SPECIFIED, vendor declares»):
  read each vendor sentence against the letter it rides with, not only against the marker list.
  ⊕ **The coupon dispatch pack, rebuilt on the day of dispatch** (HW.24; first run 2026-11-05 — the next one is the
  PO after the quotes): `git submodule status` (no `+`) → the letter's edits committed → `CAD_REV=$(git rev-parse --short HEAD)`
  → `build` + `draw <cem> --vendor` for EVERY `cem/ti_coin*.json` (the coin manifests share one geometry, so the STLs are
  one disc and the alloy lives in the notes) → STL bbox ≡ manifest, and the manifest SHA in the title block of EVERY
  sheet against ITS manifest, not one representative → one archive, one entry per alloy, `unzip -t` → the ours → vendor
  notes list `draw --vendor` prints goes to the founder beside the diff, before «шли». ⊕ The PO pack carries ALL alloys' sheets and STLs (⚖️ founder 2026-11-07), and the three paragraphs to paste into the PO — identification · item-2 hydrogen · «Drawings and STL files» — live in `anchor_alloy_rfq` §5a; a NEW addressee gets the letter without the replacement paragraph, its attachments being new already. ⊕ **A PRINT-ONLY request rides with sheets whose notes describe the WHOLE chain** (2026-11-17, `00_07` HW.24, the second wave after the chain-split verdict in `anchor_alloy_rfq`): `draw --vendor` still prints HIP · EAAE · the bake · SEM as a factory obligation, which contradicts «printing, stress relief and support removal only». ⚖️ founder (а): the LETTER carries one scope sentence in its geometry line (the exact sentence — the second-wave copy region of `anchor_alloy_rfq`); a print-only vendor variant of the sheet was the rejected alternative (manifest edits, hours). ⚠️ The sheet still prints HIP for Ta as «NOT APPLIED» but the letter's chain paragraph said HIP «for all alloys» — a correction followed on 2026-11-18: read the letter's chain paragraph against EACH alloy's sheet, not only against the scope sentence. Before it, grep each sheet's
  SVG text for every numeric field of the kind's manifest (gotcha #11 ⊕ — the loop radii); traps of the stamp and the
  submodule — gotcha #17 ⊕.
  ⊕ **A BATCH fact enters a coupon manifest as a scoped EXCEPTION, never as a change of the requirement** (2026-11-22,
  `00_07` HW.24 — the first 4V order was accepted from Grade 23 (ELI) powder): every `ti_coin*.json` sheet rides in
  every PO pack (above), so the requirement sentence is what the NEXT vendor quotes against, and an exception named
  relatively («our first order») reads to a new vendor as its own — name the order by alloy and date and say it
  covers that order only. Write only what the vendor's document certifies: a powder-lot certificate describes the
  lot at release, not reused feed nor the printed part (the printed coupons' oxygen is an open leg of `00_07` HW.1).
  Our rationale («so it still serves as the control») goes inside `[[…]]` — the adversary caught both on the first draft.
  ⚠️ **«Lamé-µm, NOT a blind ISO-286 lookup» is the canon REQUIREMENT (`01_01 §4.2`), and the shipped band
  does not meet it yet** — `zone2_sleeve.json`'s 5–34 µm is an ISO 286 H7/r6 read (`tools/in_silico/lib/constants.py`),
  which Lamé merely consumes to get a contact pressure. The verdict is taken — no table class, the band is
  solved from the Lamé window (⚖️ 2026-09-18, `00_07` HW.3; its inputs are open). **Do not read this bullet as
  «the drawing carries Lamé µm» — it carries what the CEM says, and the CEM's `fit` says NO TABLE CLASS: the
  5–34 µm is an H7/r6 read kept as the working input, its MIN lies below that window's floor, and the number
  will move.**
  ⛔ **Shipped kinds are NOT listed here** — read `Program.Draw`'s `switch`; phasing and the kinds deliberately
  NOT drawn, each with its ground, live in `tools/cad/docs/drawings_program.md §7`. A kind is meant to carry the
  shipped-CEM DXF round-trip and, if published, a gallery pin — check per kind rather than trusting this
  sentence, and do not count the sha-256 pin as a round-trip: it proves WHICH manifest was drawn and nothing
  about what the sheet carries, so a kind reached only by it ships its notes and fits unverified in the factory
  reader (⛔ test COUNTS quoted nowhere — the roster is `DrawingTests.cs`).
  🔴 **The anchor sheet is the one whose CONTENT is load-bearing rather than its geometry:** `draw
  anchor_zone1` exists to carry the `01_02 §3.6` coating zone-map, whose Zone-1 rows hold OPPOSITE
  permissions (gyroid wall in sap: every dielectric forbidden ⊥ periphery in callus: Zn-HAp allowed) and
  whose dividing surface is in no manifest and is not derivable from the geometry. The sheet therefore
  REFUSES it out loud in both readers, pinned. ⛔ And the lattice is a CALLOUT, never a contour: an honest
  SDF cross-section is available pure-managed and canon `01_02 §6` forbids it anyway (over-drawing a PBF
  lattice promises a precision nobody measures) — so a future «let's sample the SDF» has to argue with canon.
  NORM (why a drawing is derived from the CEM, what it must carry, the loud-absence rule) = canon [`01_02 §6`](../../../docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md);
  research + phase roster = `tools/cad/docs/drawings_program.md`.
  🔴 **`docs/images/cad/*.drawing.svg` is a SECOND artefact and nothing re-runs the gallery for you** — the
  push only REFUSES a sheet that names other manifest bytes than the commit ships (`scripts/cad_gallery_freshness.rb`
  in `.githooks/pre-push`, since 2026-10-04); redrawing stays yours. It
  is committed and opens straight from GitHub (a blob-rendered SVG) — i.e. the drawing outsiders see, so a
  lagging gallery publishes exactly the lines a code fix removed. ⚠️ **`wiki:sync` does NOT carry it:** `lib/tasks/wiki.rake` syncs only the canon `NN_NN_*.md` and copies an
  image only where a doc EMBEDS it as `![…](…)`; no canon doc embeds these. Want them on the wiki — embed them
  in a canon doc first. Change `Drawing.cs` or a CEM ⇒ re-run `tools/cad/scripts/render_gallery.sh` (the PNG renders need a
  display — a desktop session has one, CI does not, gotcha #10 ⊕; or at
  least its DRAWING loops — ⛔ **read the loops, never a count**: a roster beside a growing script is the
  volatile counter in prose form, and an example gets no exemption from the rule it illustrates) and commit
  the SVGs. A pin reds on the CONTENT drifting apart
  (`Published_Gallery_Drawing_Carries_The_Shipped_Cem_Notes_And_Fits_Its_Frame`) and on MANIFEST IDENTITY:
  every sheet prints `cem_sha256` (prefix in the title block → FOOTER, full hash in the footer and the DXF), so
  any byte change to a published manifest — a note or a trailing newline included — reds its gallery row until
  the drawing loops are re-run. ⛔ Declared ceiling: not the sheet's layout bytes, not its `rev` stamp.
  🔴 **`cemSha256:` is an OPTIONAL parameter threaded through one `case` per kind in `Program.Draw`, so the
  compiler will not ask a new kind to pass it** — the carrier is `Every_Drawn_Sheet_Names_The_Sha256_Of_The_Manifest_Bytes_It_Was_Drawn_From`,
  which runs `Program.Draw` itself. Measured: unwiring ONE case reds only that row while every pin that calls
  `Drawing.X` directly stays green. 🔑 A test that hands the emitter a value of its own making proves the
  emitter, never the wiring — so adding a kind means passing `cemSha256:` to BOTH halves.
- **Render / section for presentation (`render`/`section`, SHIPPED)**: `render <cem>` = a PicoGK native-viewer
  screenshot (gold Ti-metallic material); `section <cem>` = a −X cutaway, for the inside `ColorFloat` alpha can't
  show: `section anchor_axial_stack` shows the welded wire (gold) from the weld seam on the anode's top face;
  `section anchor_zone1` = the lattice alone. Display-gated (gotcha #10); output → `out/*.png` (native TGA →
  `sips`). The presentation gallery `docs/images/cad/` is NOT SSOT (`tools/cad/scripts/render_gallery.sh`
  rebuilds it) — ⚠️ but **not-SSOT is not a licence to lag**, and the PNGs there have no pin at all (the
  committed section PNGs still show the retired core), so a stale render is invisible to everything.
- **Measure apparent stiffness** — `dotnet run -- fea <cem> --sweep` (part) · `fea --ladder` (the same lattice as an n-cell cube, the material-scale control) · **`fea --fit` (the Gibson-Ashby `C` and `n` fitted over a `wall_param` sweep — TWO specimens on ONE flag: no cem argument ⇒ the lattice cube, a cem argument ⇒ the shipped part (the lattice to the axis), `fea cem/anchor_zone1.pine.json --fit --step-div 10 --walls -0.40,-0.20,0.00,0.20,0.40,0.60` — the part form REFUSES without `--walls` (gotcha #14))**. Reported as a fraction of `E_solid`, because the Zone-1 alloy is bake-off-gated (00_07 HW.24) and the candidates span a wide modulus range. ⛔ Quote a row with its sweep, or with its step where it has none: the fully integrated hexes are stiff-biased within ONE run (the sign does not carry to a ratio of runs or a fitted `C`), but the staircase changes the body and no specimen shows its sign — the cube is phase-locked (gotcha #16), and on the HW.33 geometry the part's own sweep is not monotone in the step (`/6` below `/8` on both axes, the porosity stepping with it; the `/10` fits read at the nominal wall fall below `/12` on both axes) — a PHASE LOCK, measured by the HW.23 re-sweep of 2026-10-23: the two finest unlocked 11/(2k) steps agree to ≤ 0.03 % (the coarsest 0.5 % under them axially) while the locked ones scatter around them in both directions (the step-ladder table in `01_01 §5.2`), so the two-point Richardson pair is retired and `105` reads per axis the adverse end of the [finest unlocked ⊥ finest locked] bracket (`00_07` HW.23; the `/32` fit re-run on the (в) geometry 2026-10-23 flipped the SIGN of the equal-step cube↔part gap, +4.3 % → −3.7 %, and the part's fitted-`C` ladder is no longer monotone — `01_01 §5.2`); and the subject is the PRINTED part — the lattice to the axis (the removed `--with-rod` and the frozen caches: gotcha #14). 🔴 **`C` and `n` are MEASURED, not assumed** — on the lattice cube and on the shipped part, per axis and per step, and the numbers live in the `01_01 §5.2` table only — **so the textbook `n = 2` is retired AXIALLY and the member that was wrong there is the EXPONENT, not `C`.** 🔴 **And WHICH member is wrong is a property of the AXIS — and of the geometry: on the HW.33 geometry the radial fit of the same part (`--with-radial`, period/10) departs from the textbook pair in BOTH members, `C` well below 1 and `n` below 2 — further from 2 than the axial exponent and on the other side, so the two axes' curves cross near the nominal wall; before the verdict the radial `n` stayed near 2 and only `C` departed** (`01_01 §5.2`). ⛔ `--with-radial` is REFUSED on a step that does not divide the diameter (an odd divisor on Ø11): the grid gains an empty column and the radial load centre walks a quarter step off the axis (`VoxelFea.RadialLoadCentreOffsetMm`); the axial fit is unaffected and still runs there. ⛔ **On a CONSTANT-period part every `--step-div` is PHASE-LOCKED — sweep such a part with `--step-mm`, and expect the verb to refuse a sweep whose walls sample to one grid (gotcha #16).** ⊕ Since HW.33 (в) the GRADED part is constant-period along z: every sweep step (rim/N) locks its axis, which the verbs now print where the full lock is silent (`VoxelFea.AxialPhaseLockCells`, gotcha #16 ⊕) — a NEARBY unlocked step is one for which the verb prints NO lock line (trust the line, not a formula: which 11/(2k) miss depends on the rim period — on pine, rim 2.0, k not a multiple of 11: 11/50, 11/60, 11/120, while 11/44, 11/66 and 11/88 ARE the locked /8, /12 and /16; on mangrove, rim 2.2 = 11/5, those same three lock and an unlocked 11/(2k) needs k not a multiple of 5), so no unlocked step has a sweep step's exact size. ⛔ **Never compare a single-density `C` across geometries: the SAME cube's single-density `C` wanders with the step across the full width of the «cube↔part gap» canon used to call non-physical (`01_01 §5.2`). Compare FITTED pairs or nothing.** (The cube is locked by construction, so part of that wander is plausibly its porosity staircase — not separated from the mesh-stiffness term, and not measured apart.) ⛔ **And this verb does not produce what a physical test returns by default:** ISO 13314's comparable quantity is the **elastic gradient** — the secant of an UNLOAD/RELOAD hysteresis loop between 20 % and 70 % of plateau stress — never the quasi-elastic gradient, whose role in the standard is to locate the strain zero; so a printed-specimen order without an unloading cycle comes back with nothing to compare against, and any comparison must name a POINT on the curve. ⊕ **Print thickening is a SENSITIVITY, never a body: `fea <cem> --dilate downskin|iso`** — the offset is a FACE displacement (segment LENGTH along +BD in the part frame · ball RADIUS, so a ligament gains 2R); a shifted sample takes metal only from inside the part body while the origin is never clipped, which is what lets the zero row reproduce the pinned `/12` row bit for bit; caches are `dilation_sensitivity.*`, one file per row. Numbers, the literature check and the declared ceiling → `01_01 §5.2`; the table was machine-held by `fea_canon_sync` until Б2 cut it (tag `pre-b2-cut-2026-12-04`); until the `01_01` cut no gate holds it. ⚫ Since Б2 (tag `pre-b2-cut-2026-12-04`) none of the Python readers named below exists — `105`, `106`, `129` and their tests were cut with the leaf calculations, so the re-run instructions below are history, not steps. ⊕ The part sweep's cache (`anchor_zone1_pine` under the FE cache — removed with Б2, tag `pre-b2-cut-2026-12-04`) had two PYTHON pipeline readers (the in-silico tests read it too, one of them against the `01_01 §5.2` text) — скрипт `105` (знято Б2, тег `pre-b2-cut-2026-12-04`) reads the pinned sweep AND the `anchor_zone1_pine.h*um.json` re-sweep rows as one step ladder (`read_fe`, the one home of its reading rule), and скрипт `106` (знято Б2, тег `pre-b2-cut-2026-12-04`) re-reads that rule through it and asserts it against `105`'s cache (in-silico skill, dependency graph) — so a re-run of the sweep or a new `--step-mm` row re-runs `105` and then `106`: `105`'s asserts trip on a change of that file's keys (the rows' or the top-level `poisson_ratio`), on a moved ν, or on a row that is unconverged or uncalibrated; `106`'s trip on a moved ν, on a `105` cache not re-run after the sweep, and on readings that no longer admit one homogeneous cubic body inside the Voigt bound. ⊕ **The STATIC side of the part — `fea <cem> --traction (--step-mm H | --step-div N)`** (HW.23): the in-plane modulus at θ = 0 · 22.5 · 45° under face tractions t = Σ·n on the METAL of the lateral cut, made self-equilibrated by the least-squares rigid-mode projection over the loaded nodes, E read against the REALISED macro stress — a named ESTIMATE of the side `105`'s bound needs, which no kinematic or periodic case gives, and a reading, never a bound: at a fixed ⟨σ⟩ any non-uniform self-equilibrated load only adds energy, so it can sit on either side of the true static modulus (the ceiling on `VoxelFea.TractionInPlaneModulus`). ⛔ Read three numbers beside the modulus, never the modulus alone: the projection's share (how ill-defined the condition is on this cut), the same modulus with the correction spread over every node (the price of that choice, at every angle — one alternative, never a bound) and the support reaction (zero for a self-equilibrated load). One step per run, cache `<name>.traction.h<µm>um.json`, never overwritten — ⚠️ `--step-mm` is taken LITERALLY: a canon rung 11/(2k) is passed to at least eight digits (11/180 → `0.0611111111`), because `fea_canon_sync` (знято Б2, тег `pre-b2-cut-2026-12-04`) matches a table row to its cache by `|step_mm − 11/den| < 1e-6`, the file name (`h61um`) cannot tell a rounded step from the rung, and the run header prints the step rounded either way (2026-11-16: a 13-hour run at `0.0611` had no row; rerun at the exact rung) — and it has a PYTHON reader — `105` reads every such file as its premise check (not its thresholds — whether it should is an open `00_07` HW.23 leg) and the in-silico tests pin `105` against them, so a new or re-run row re-runs `105` (in-silico skill, dependency graph); its solid counterpart is solved once and must read exactly 1 (VoxelFeaTests holds that and the realised-stress pin φ). ⊕ The SPECIMEN cases are normal only (`VoxelFea.LoadCase`: three axial, the radial and the static in-plane traction above); shear, C44 and the ligament stress field come from the PERIODIC case, **`fea --periodic`** — one period cell read as a torus, six unit macro strains giving the full tensor, and a unit uniaxial macro stress along (cos θ, sin θ, 0) giving `max|σ_i|/σ_W` quantiles over the Gauss points (σ_W the energy-equivalent RMS of `105`'s bound). ⛔ It is a MATERIAL property of the infinite lattice — never the part, and never the finite part's modulus under traction, which the periodic value does not bound from below (on a cut volume the traction reading is softer only on average) — that side is the `--traction` verb's (above). Nor is it the body `106` builds from the part's two readings: on the bases of the HW.23 re-sweep that body sits HIGHER in the dilatational term `C11 + C12` and LOWER in the deviatoric `C11 − C12` on every density-matched pairing of basis and rung (`01_01 §5.2`, point (3)), and still no stiffness ordering is established — both bases are MEASURED on the finest steps of that re-sweep, but the cube's rungs are phase-locked and scatter in a band of the order of the gaps (`01_01 §5.2`) — a consumer names which body it reads. ⚠️ Compare such numbers over the pairings, never against one rung: the phase-locked ladder scatters more than several of the differences. ⚠️ Read the field by its QUANTILES over the steps ladder — the maximum does not converge along it. ⚠️ Its Hill–Mandel figure is an identity of the formulation (it holds at any CG iterate from zero): it proves the readout, never the solution. The cache name carries topology, wall level and cell count, so another level or cell count never lands on the committed ladder, and a bare `fea --periodic` writes that ladder (`Program.PeriodicDefaultSteps`); `fea_canon_sync` pinned the §5.2 tables to it (cut by Б2). The consumers read it since 2026-10-27 — `106` its C44, `105` its k_p and E*(θ) as a uniaxial-state reading beside the bound; the field under the inclusion's multiaxial strain — read by `129` since 2026-11-17 (`00_07` HW.23) — ⊕ 2026-11-17 the verb carries it as a capability: `fea --periodic --strain-cases <cases.json>` superposes the same six unit solutions under each GIVEN macro strain (lattice frame, Voigt with engineering shear) and writes its OWN file `periodic_strain_fields.*` — never the committed ladder (gotcha #14); a strain case fed a uniaxial case's own ε̄ reproduces that field exactly (VoxelFeaTests); the in-silico side reads it since the same day — `106` exports the cases (`gyroid_inclusion_strain_cases.json`), `129` reads the fields (a re-run of the ladder or of `106` re-runs `fea --periodic --strain-cases` and then `129`; `129` asserts the rung tensors).
- **Check resolution adequacy** — every declared thickness/gap against the voxel its own assembly asks for, `2·voxel` represented / `4·voxel` volume-honest. Hard carrier `ResolutionTests`, operator line inside `verify`. 🔑 Walks the PARSED RECORD TREE: a composite manifest declares a handful of numbers and inherits dozens of `Cem.cs` defaults written for a PART voxel — that inheritance is the defect class, not a detail.
- **Local-verify** (`export PATH="$HOME/.dotnet:$PATH"` first — the SDK is NOT on PATH, so «dotnet is not installed» is never a finding without it): `dotnet build SilkenCad.sln` (0W/0E) → `dotnet run --project src/SilkenCad
  -- verify cem/<x>.json` (metrics.json + exit 0/1) → `dotnet run -- draw cem/<x>.json` (SVG+DXF → out/) → `dotnet run -- fea cem/<x>.json --sweep` (pure-managed like `draw`; ⚠️ it writes into the COMMITTED `cache/fea/`, unlike `out/`, so a run has a diff)
  → `dotnet test`. CI = enterprise 2-job `cad_smoke.yml` (logic = Linux pure-xUnit hard [incl. draw/DXF]
  + render = macOS build-hard + verify best-effort, Library.Go 139 headless — gotcha #3).
  🔴 **`dotnet run` builds DEBUG by default, and for an FE run that is a ×4.1 tax — measured, not assumed** (on the pinned `.d7` part fit: **73 s at `-c Release` against 298 s in Debug**, same machine). ⛔ The reason it is safe to take: the Release run reproduces the committed cache **bit for bit** on every axial cell and on `C`/`n`, so the config is a cost axis and not a numeric one. 🔑 **Where it actually bites is the ESTIMATE, not the run: a cost quoted from a probe carries the probe's BUILD CONFIG inside it, invisibly — when you price a long run from a short one, say which config you measured.** Measured prices, Release: a part `.d7`/`.d10` fit takes minutes, the `.d32` fit 8 h 20 m. ⊕ For a run of hours: `nohup caffeinate -i` (a sleeping Mac stops it), and run the binary from a COPY (`cp -R src/SilkenCad/bin/Release/net10.0/. out/<name>_bin/`) — a parallel agent's `dotnet build` in this tree would otherwise swap the DLLs under a live process. The cache is written only at the END; the per-wall rows print as they solve, so redirect stdout to a durable log or a crash at hour six leaves nothing.
- **Update a submodule**: `git -C tools/cad/extern/<repo> pull` + re-pin the gitlink (vendored LEAP source, kept out of owned code).
