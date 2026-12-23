# PicoGK — task recipes (the bodies)

> **Companion file of the `picogk` skill. Open it before you START any CAD task** — a part, a drawing,
> a render, a resolution run, `verify`, an assembly audit, a submodule bump. Each recipe carries its live
> verdicts and traps inline; the numbered gotchas they cite (`gotcha #N`) are in [`gotchas.md`](gotchas.md).
>
> ⛔ **Not numbered, on purpose:** a second numbered series in this skill would make every bare
> `picogk #N` citation ambiguous (the `deploy` split paid exactly that). Cite a recipe by its bold name —
> `picogk` `tasks.md` «Local-verify».

- **Add a part**: write `cem/<name>.json` (with a `kind`) + a generator in
  `src/SilkenCad/` + wire the `build`/`verify` switch in `Program.cs`; give every numeric field a declared
  ground in `tools/cad/cem/_provenance.json` (gotcha #13 — HARD in `docs.yml`); `dotnet run -- verify`.
- **Change anchor geometry**: Retired — the `anchor_zone1` gyroid (Ø, period, `wallParam`, topology, the wire field and its pins) left with Б2; its manifests stay only as data for in-silico 58 · 77; body at tag `pre-b2-cut-2026-12-04`.
- **Move a ROOT dimension (dome/flange Ø — applied 2026-09-30, `00_07` HW.33; the flat crown and the rim boss followed the same shape)**: the value is a DERIVED number now (`radome.json` `dome_diameter_mm` = board-contour target + 2 × collar (the SLM print-floor default, the ground since 2026-10-01 — model `73` (live), `02_02 §4.4` (now at tag `pre-b2-cut-2026-12-04`)) + 2 × rim boss, chain in `_provenance.json`, class `derived`), so a move starts at the TARGET (`02_01 §3.5`, `ruby tools/firmware/board_area_budget.rb`), not at the field. Then the carrier inventory of gotcha #21, in its order: CEM + provenance → `Cem.cs` defaults (flange = dome, pinned equal) → xUnit pins with typed radii → `dotnet test` → `52`/`71` rerun → `pytest tests/test_doc_cache_sync.py` names the canon sentences → value-grep the tree (live ⊥ dated) → vendor letters → skill rows / READMEs → `draw cem/cathode_flange.json` + copy the SVG into `docs/images/cad/` (gallery SHA pin) → `board_area_budget.rb --assert` (target → dome → ceiling → fill ≤ 70 %). ⚠️ Every levers-before-the-freeze verdict (`02_02 §3.5`, now at tag `pre-b2-cut-2026-12-04` — the gland window's live home is `02_02 §3.2`: gland fill · thinner cord) is RE-JUDGED by the move, not skipped — the 09-30 pass kept 80 % as a delegated verdict with its price written in canon. ⛔ `draw radome` stays refused on the grounds of the `draw radome` leg (`00_07` HW.17 since 2026-12-08 — moved there when HW.1 went to §🗄️) — the socket the collar leg (HW.33) would reshape (the collar and the bayonet left with Б2, so the socket now waits on the radome's mount, `00_07` DOC-T.131 «Б2 — подання»), the BME280 pocket floor (`00_07` HW.29) AND the pocket gasket gap (`pocket_gasket_gap_mm`, `00_07` HW.32) all leave placeholder — the live list is the `draw radome` leg of `00_07` HW.17 (moved from HW.1 on 2026-12-08), mirrored by the deferral note in `radome.json` (it points at HW.17 and carries the same mark on ground (1) since 2026-12-12) — or the floor prints as loud absence (gotcha #11), a form not chosen; the PNG renders are display-gated (gotcha #20) and lag.
- **Welded bus wire**: Retired — the wire, its liner and the F3/F4 stack audits left with `AxialStack` (Б2); body at tag `pre-b2-cut-2026-12-04`.
- **Graded gyroid**: Retired — the own graded SDF (`GradedCartesianGyroid` · `ZonedGyroid`) left with the anode (Б2); the LatticeLibrary «re-check by `git ls-remote`, never by age» rule lives in `tools/cad/README.md` and the `dependency-update` gotchas; body at tag `pre-b2-cut-2026-12-04`.
- **Mechanical-lock barbs**: Retired — frozen with the lock since Б2 (`MechanicalLock.cs` stays, not developed; the integrated `build --lock` body left with the anode); body at tag `pre-b2-cut-2026-12-04`.
  Kept lesson (no other home): a cut that removes material must not END on the plane where the body it trims ends — a ring cut topped at that plane left a 0.02 mm burr; run the cut on past it.
- **Connectivity / verification**: Retired — the ARCH.25 connectivity audit of the lattice (`Connectivity.cs`) left with the anode (Б2); body at tag `pre-b2-cut-2026-12-04`.
- **Cell shape by height**: Retired — the `cellshape` probe and its caches left with the anode (Б2); body at tag `pre-b2-cut-2026-12-04`.
- **Topology-convergence ladder**: Retired — the `converge` verb and its caches left with the anode (Б2); body at tag `pre-b2-cut-2026-12-04`.
  Kept lesson (no other home): when a committed cache must carry the canon's rows, a pin that recomputes them catches a run at foreign settings, while a richer filename only separates the files — the old cache goes on lying at its old address.
- **Capsule-end assembly**: Retired — frozen with the flange↔radome assembly since Б2 (`Assembly.cs` stays, not developed); radome state → `tools/cad/README.md` «Radome / Деталь 4 (shipped)» + «Deferred»; body at tag `pre-b2-cut-2026-12-04`.
- **Full axial stack**: Retired — the four-zone press-fit stack audit in `AxialStack.cs` (anode → sleeve → flange → radome) left with Б2; body at tag `pre-b2-cut-2026-12-04`. Two lessons stay, because they hold for the live parts: 🔑 **`BasePipe`/`BaseCylinder` Z-origin = `[0, L]` from the frame** (grows along +localZ, verified in LEAP `Frames.cs` — NOT centred), so any lift of a body (`Radome.cs`, `TiCoin.cs`, the frozen `Zone2Sleeve.cs`) is absolute; and **pin a detector with the value HANDED IN, never read from the default** — a pin asserting a placeholder stays outside would cement the defect.
- **Generate an engineering drawing (`Drawing.cs` / `draw`, SHIPPED)**: `draw <cem>` emits
  **SVG (human) + DXF via netDxf (factory, opens in AutoCAD/Fusion)** — no PDF (scoped in research, never
  built); ⚠️ read gotcha #11 BEFORE touching notes/tolerances — pure-managed, no Library.Go,
  consuming the CEM `ToleranceSpec`/`NotesSpec` (zero hard-coded eng-text; `DrawingStandard` ISO/ASME
  param). Drawing carries fits, GD&T datums, post-process + coating-restriction notes, lattice-spec.
  ⊕ **A sheet that LEAVES for a vendor: `draw <cem> --vendor`** (→ `out/vendor/`; `ti_coin` and, since 2026-11-07, `mechanical_lock` — on a part sheet `extra` is PROJECTED line by line, not dropped; every other
  kind refuses until its notes are marked for the part-RFQ — 🔗 leg of `00_07` HW.1, gotcha #17 ⊕; ⊕ 2026-12-08: HW.1 is in §🗄️ and that leg left with it — the anchor part-RFQ will not come, so no leg applies the part form to the anchor kinds; for the radome, the `draw radome` leg of HW.17 names the vendor form as its own open step). Writing or editing a coupon note, mark what is ours — refs, verdict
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
  lot at release, not reused feed nor the printed part (the printed coupons' oxygen is an open leg of `00_07` HW.1 — since 2026-12-08 of HW.3, the build-record leg, moved there when HW.1 went to §🗄️).
  Our rationale («so it still serves as the control») goes inside `[[…]]` — the adversary caught both on the first draft.
  ⚠️ **«Lamé-µm, NOT a blind ISO-286 lookup» is the canon REQUIREMENT (`01_01 §4.2`, now at tag `pre-b2-cut-2026-12-04`), and the shipped band
  does not meet it yet** — `zone2_sleeve.json`'s 5–34 µm is an ISO 286 H7/r6 read (`tools/in_silico/lib/constants.py`),
  which Lamé merely consumes to get a contact pressure. The verdict is taken — no table class, the band is
  solved from the Lamé window (⚖️ 2026-09-18, `01_01 §4.2`, body at tag `pre-b2-cut-2026-12-04`; the second step left `00_07` HW.3 with the anchor on 2026-12-13 and its inputs are closed, without a subject or paused — the P2 verdict of 2026-12-08, `00_07` HW.3). **Do not read this bullet as
  «the drawing carries Lamé µm» — it carries what the CEM says, and the CEM's `fit` says NO TABLE CLASS: the
  5–34 µm is an H7/r6 read kept as the working input, its MIN lies below that window's floor, and the number
  would have moved with that second step, which left with the anchor.**
  ⛔ **Shipped kinds are NOT listed here** — read `Program.Draw`'s `switch`; phasing and the kinds deliberately
  NOT drawn, each with its ground, live in `tools/cad/docs/drawings_program.md §7`. A kind is meant to carry the
  shipped-CEM DXF round-trip and, if published, a gallery pin — check per kind rather than trusting this
  sentence, and do not count the sha-256 pin as a round-trip: it proves WHICH manifest was drawn and nothing
  about what the sheet carries, so a kind reached only by it ships its notes and fits unverified in the factory
  reader (⛔ test COUNTS quoted nowhere — the roster is `DrawingTests.cs`).
  NORM (why a drawing is derived from the CEM, what it must carry, the loud-absence rule) = canon [`01_02 §6`](../../../docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md);
  research + phase roster = `tools/cad/docs/drawings_program.md`.
  ⊕ **A milled PRISMATIC part is not a shipped form** (2026-12-18, the home-stand fixture of `00_07` HW.54): the shipped kinds are bodies of revolution drawn front + side, while a Ukrainian CNC shop asks, for turning and milling, for a drawing in three views per ЄСКД (ESKD), axonometry welcome, sections as needed — DXF is what it wants only for laser-cut sheet. Before building a new kind for a one-off part, ask whether the shop's own design department drafts from a dimensioned sketch (the leg «фіксатор домашнього стенда KTR» of HW.54 carried that question). ⊕ 2026-12-23: answered another way — ⚖️ a laser-cut steel plate (DXF from us) carrying catalogue shaft supports SK8/SK6 instead of a milled body (`ktr_home_stand_sheet` §2; the micrometer head stands in a cheek of the same sheet, on its own nut); the same evening the tree frame went the same way (`pilot_frame_sheet` §3). Both files come from plain Python, no CEM and no PicoGK — `tools/fixture/hw54_ktr_plate/` (its README: what to measure, what to tell the shop). Two things that pair taught: a dimension nobody has measured goes in as a RANGE that a slot or a shim absorbs, and the check walks its corners — ⊕ the same evening the parts in hand fell OUTSIDE two of those ranges (the rod sits ≈ 3 mm off the body's middle, the head's stem is 9.5 mm long against a 14 mm support), so a range taken from other sellers' drawings licenses the file, never the order; and a hand beam estimate of a clamped sheet joint came out 2–3× below a finite-element run — before cutting a part that is squeezed, have the joint computed, not guessed. For a one-off bench fixture ask FIRST whether its precision is only the relative position of clamps: then a plate with holes can give it, with no three-view drawing — but only together with alignment before tightening: hole clearance alone came to ≈ 3.4° against a 3.3° limit there.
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
  show (`section radome` · `section ti_coin`). Display-gated (gotcha #10); output → `out/*.png` (native TGA →
  `sips`). The presentation gallery `docs/images/cad/` is NOT SSOT (`tools/cad/scripts/render_gallery.sh`
  rebuilds it) — ⚠️ but **not-SSOT is not a licence to lag**, and the PNGs there have no pin at all, so a stale render is invisible to everything.
- **Measure apparent stiffness**: Retired — the voxel-FE verb `fea` (sweep · fit · ladder · traction · periodic · dilate) left with the anode (Б2); body at tag `pre-b2-cut-2026-12-04`.
- **Check resolution adequacy** — every declared thickness/gap against the voxel its own assembly asks for, `2·voxel` represented / `4·voxel` volume-honest. Hard carrier `ResolutionTests`, operator line inside `verify`. 🔑 Walks the PARSED RECORD TREE: a composite manifest declares a handful of numbers and inherits dozens of `Cem.cs` defaults written for a PART voxel — that inheritance is the defect class, not a detail.
- **Local-verify** (`export PATH="$HOME/.dotnet:$PATH"` first — the SDK is NOT on PATH, so «dotnet is not installed» is never a finding without it): `dotnet build SilkenCad.sln` (0W/0E) → `dotnet run --project src/SilkenCad
  -- verify cem/<x>.json` (metrics.json + exit 0/1) → `dotnet run -- draw cem/<x>.json` (SVG+DXF → out/)
  → `dotnet test`. CI = enterprise 2-job `cad_smoke.yml` (logic = Linux pure-xUnit hard [incl. draw/DXF]
  + render = macOS build-hard + verify best-effort, Library.Go 139 headless — gotcha #3).
  🔴 **`dotnet run` builds DEBUG by default, and on a compute-heavy verb that is a real tax — measured, not assumed** (×4.1 on the voxel-FE verb before Б2: **73 s at `-c Release` against 298 s in Debug**, same machine), while the Release run reproduced the committed numbers **bit for bit** — so the config is a cost axis and not a numeric one. 🔑 **Where it actually bites is the ESTIMATE, not the run: a cost quoted from a probe carries the probe's BUILD CONFIG inside it, invisibly — when you price a long run from a short one, say which config you measured.** ⊕ For a run of hours: `nohup caffeinate -i` (a sleeping Mac stops it), and run the binary from a COPY (`cp -R src/SilkenCad/bin/Release/net10.0/. out/<name>_bin/`) — a parallel agent's `dotnet build` in this tree would otherwise swap the DLLs under a live process. Redirect stdout to a durable log, or a crash at hour six leaves nothing.
- **Update a submodule**: `git -C tools/cad/extern/<repo> pull` + re-pin the gitlink (vendored LEAP source, kept out of owned code).
