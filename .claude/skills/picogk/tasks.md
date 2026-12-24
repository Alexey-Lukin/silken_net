# PicoGK — task recipes (the bodies)

> **Companion file of the `picogk` skill. Open it before you START any CAD task** — a part, a drawing,
> a vendor pack, a build-record, a render, a resolution run, `verify`. Each recipe carries its live
> verdicts and traps inline; the numbered gotchas they cite (`gotcha #N`) are in [`gotchas.md`](gotchas.md).
>
> ⛔ **Not numbered, on purpose:** a second numbered series in this skill would make every bare
> `picogk #N` citation ambiguous (the `deploy` split paid exactly that). Cite a recipe by its bold name —
> `picogk` `tasks.md` «Local-verify».

- **Add a part**: a record in `Cem.cs` (a key with no property evaporates — gotcha #0b) · `cem/<name>.json` with a `kind` ·
  a generator in `src/SilkenCad/` (a solid from `voxConstruct`, thin features by `BoolAdd` — gotcha #9) · the kind in EVERY
  switch of `Program.cs`: `Build`, `Verify`, `ConstructVoxels` (render/section) and, if it is drawn, `Draw`, plus its line in
  `Help()` · a `Resolution.Features` overload and its row in `ResolutionTests` · a declared ground for every number in
  `tools/cad/cem/_provenance.json` (gotcha #13 — HARD in `docs.yml`) · a row in `scripts/cem_canon_sync.rb` for each
  dimension canon states. Then «Local-verify».
- **Move a capsule dimension (dome Ø, crown, rim)**: ⚫ the chain this recipe used to follow (dome = board-contour target +
  2 × collar + 2 × rim boss) is a RECORD since Б2 — the collar and the bayonet left with the flange, HW.9 dropped the root
  package on 2026-12-14 («no root move»), and `ruby tools/firmware/board_area_budget.rb --assert` pins canon `02_01 §3.5` as a
  mirror, not the current node (its own header). What sets the next capsule is the leg «Б2 — подання» (`00_07` DOC-T.131).
  When it moves: the carrier inventory of gotcha #21, in its order, with the readers taken from the tree and never from a list;
  and every verdict taken as a lever under the old size (gland fill, cord — `02_02 §3.2`) is RE-JUDGED by the move, not carried over.
  The radome as built — `tools/cad/README.md` «Radome / Деталь 4 (shipped)».
- **Change one number of a live part (a wall, a hole, a clearance)**: read that field's `from:` in `tools/cad/cem/_provenance.json` BEFORE
  the edit — it names the canon band and what else the number sizes — and after it read the `verify` LINES, not only the verdict.
  ⚠️ The radome's wall is the trap: canon allows 1.5–2.0 mm (`02_01 §5.2`), yet the same wall carries the bayonet socket, whose skin is
  `wall − (lug_radius + slot_clearance)` = wall − 1.8. Below 2.0 the skin is under two voxels; below 1.8 the socket cuts through the shell
  and the rim boss stands proud of it. Measured 2026-12-24 at 1.2 mm: bbox Ø31.0 on a Ø29.8 dome, `skin -0.60`, and `verify` still ends
  in `VERIFY OK` — the red comes only from `ResolutionTests` (`rim_boss_socket_skin`). So a thinner radome is not a field edit: it waits
  for the mount that replaces the socket (`00_07` DOC-T.131 «Б2 — подання»), and under 1.5 mm for a ruling on the band as well.
- **Generate an engineering drawing (`Drawing.cs` / `draw`, SHIPPED)**:
  ⛔ `draw radome` stays refused until the LAST of its three inputs lands — the mount (DOC-T.131), the BME280 pocket floor
  (HW.29), the gasket gap (HW.32); the live list is the `draw radome` leg of `00_07` HW.17, mirrored in `radome.json`.
  For every shipped kind `draw <cem>` emits
  **SVG (human) + DXF via netDxf (factory, opens in AutoCAD/Fusion)** — no PDF (scoped in research, never
  built); ⚠️ read gotcha #11 BEFORE touching notes/tolerances — pure-managed, no Library.Go,
  consuming the CEM `ToleranceSpec`/`NotesSpec` (zero hard-coded eng-text; `DrawingStandard` ISO/ASME
  param). Drawing carries fits, GD&T datums, post-process + coating-restriction notes, lattice-spec.
  ⊕ **A sheet that LEAVES for a vendor: `draw <cem> --vendor`** (→ `out/vendor/`; open for `ti_coin` and, since 2026-11-07, `mechanical_lock` — on a part sheet `extra` is PROJECTED line by line, not dropped; every other
  kind refuses until its notes are marked — for the radome that is a step of the `draw radome` leg, `00_07` HW.17). Writing or editing a coupon note, mark what is ours — refs, verdict
  provenance, status, bake-off rationale, our-side tests — as `[[span]]`, or `[[full||vendor]]` where the cut would
  break the sentence; then READ the rendered vendor sheet whole, not the field you edited (gotcha #17, #11 ⊕) — `draw --vendor`
  prints every changed note as ours → vendor plus each dropped `extra` line, and that list is what the founder reads before
  dispatch. ⚠️ A cut can turn our REMARK into an ORDER («NOT SPECIFIED in canon» → «NOT SPECIFIED, vendor declares»):
  read each vendor sentence against the letter it rides with, not only against the marker list.
  ⊕ **The coupon dispatch pack, rebuilt on the day of dispatch** (first run 2026-11-05; the first
  PO went 2026-11-18 and its 55 coupons arrived 2026-12-04 — the next pack is the next coupon order, `00_07` HW.3):
  `git submodule status tools/cad/extern` (no `+` and no `-` — gotcha #17) → the letter's edits committed → `CAD_REV=$(git rev-parse --short HEAD)`
  → `build` + `draw <cem> --vendor` for EVERY `cem/ti_coin*.json` (the coin manifests share one geometry, so the STLs are
  one disc and the alloy lives in the notes) → STL bbox ≡ manifest, and the manifest SHA in the title block of EVERY
  sheet against ITS manifest, not one representative → one archive, one entry per alloy, `unzip -t` → the ours → vendor
  notes list `draw --vendor` prints goes to the founder beside the diff, before «шли». ⊕ The PO pack carries ALL alloys' sheets and STLs (⚖️ founder 2026-11-07), and the three paragraphs to paste into the PO — identification · item-2 hydrogen · «Drawings and STL files» — live in `anchor_alloy_rfq` §5a; a NEW addressee gets the letter without the replacement paragraph, its attachments being new already. ⊕ **A PRINT-ONLY request rides with sheets whose notes describe the WHOLE chain** (2026-11-17, `00_07` HW.24, the second wave after the chain-split verdict in `anchor_alloy_rfq`): `draw --vendor` still prints HIP · EAAE · the bake · SEM as a factory obligation, which contradicts «printing, stress relief and support removal only». ⚖️ founder (а): the LETTER carries one scope sentence in its geometry line (the exact sentence — the second-wave copy region of `anchor_alloy_rfq`); a print-only vendor variant of the sheet was the rejected alternative (manifest edits, hours). ⚠️ The sheet still prints HIP for Ta as «NOT APPLIED» but the letter's chain paragraph said HIP «for all alloys» — a correction followed on 2026-11-18: read the letter's chain paragraph against EACH alloy's sheet, not only against the scope sentence. Before it, grep each sheet's
  SVG text for every numeric field of the kind's manifest (gotcha #11 ⊕ — the loop radii); traps of the stamp and the
  submodule — gotcha #17.
  ⊕ **A BATCH fact enters a coupon manifest as a scoped EXCEPTION, never as a change of the requirement** (2026-11-22,
  `00_07` HW.24 — the first 4V order was accepted from Grade 23 (ELI) powder): every `ti_coin*.json` sheet rides in
  every PO pack (above), so the requirement sentence is what the NEXT vendor quotes against, and an exception named
  relatively («our first order») reads to a new vendor as its own — name the order by alloy and date and say it
  covers that order only. Write only what the vendor's document certifies: a powder-lot certificate describes the
  lot at release, not reused feed nor the printed part (the printed coupons' oxygen is an open leg of `00_07` HW.1 — since 2026-12-08 of HW.3, the build-record leg, moved there when HW.1 went to §🗄️).
  Our rationale («so it still serves as the control») goes inside `[[…]]` — the adversary caught both on the first draft.
  ⚠️ **The sleeve sheet's 5–34 µm is an ISO 286 H7/r6 read, not a Lamé result** — its `fit` says NO TABLE CLASS, and the
  step that would have moved the number left with the anchor (Б2). The part is frozen: do not quote the band as a decision.
  ⛔ **Shipped kinds are NOT listed here** — read `Program.Draw`'s `switch`; phasing and the kinds deliberately
  NOT drawn, each with its ground, live in `tools/cad/docs/drawings_program.md §7`. A kind is meant to carry the
  shipped-CEM DXF round-trip and, if published, a gallery pin — check per kind rather than trusting this
  sentence, and do not count the sha-256 pin as a round-trip: it proves WHICH manifest was drawn and nothing
  about what the sheet carries, so a kind reached only by it ships its notes and fits unverified in the factory
  reader (⛔ test COUNTS quoted nowhere — the roster is `DrawingTests.cs`).
  NORM (why a drawing is derived from the CEM, what it must carry, the loud-absence rule) = canon [`01_02 §6`](../../../docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md);
  research + phase roster = `tools/cad/docs/drawings_program.md`.
  ⊕ **A milled PRISMATIC part is not a shipped form** (2026-12-18, `00_07` HW.54): the shipped kinds are bodies of revolution drawn front + side, while a Ukrainian CNC shop asks, for turning and milling, for three views per ЄСКД (ESKD), sections as needed — DXF is what it wants only for laser-cut sheet. Before building a new kind for a one-off part, ask whether the shop's own design department drafts from a dimensioned sketch, and whether the part's precision is only the relative position of clamps — then a laser-cut plate gives it (⚖️ 2026-12-23). That craft is NOT here: `tools/fixture/hw54_ktr_plate/README.md`, plain Python, no CEM.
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
- **Change a coupon note (roughness, etch, heat treatment)**: first ask WHICH roughness changed.
  ① *Measured on the batch in hand* — not a manifest edit. The 55 Ti-6Al-4V coupons were accepted as printed, HIP and etch not ordered
  (⚖️ 2026-11-24, `01_03 §4` ⊕ Б2), so the sheet's `Sa 0.5-5 um` was never theirs; the reading goes with the batch (`00_07` HW.3, «Build-record» ↓).
  ② *The requirement itself* — canon holds no home for it now: `01_02 §1.2` is a tombstone, and the coupons' processing is the open fork of
  `00_07` HW.3 (`01_02 §6`, ⊕ 2026-12-07). Submit it there; a sheet must not settle a verdict by what it prints (gotcha #11, third half).
  ③ *After the ruling* — the sentence stands in all seven `cem/ti_coin*.json`, in `surface_finish` and again as the SEM frames of `inspection`
  (`ti_coin.au.json` words both its own way): find the carriers by value (`git grep -n 'Sa 0.5' -- docs tools`), edit as text (gotcha #19),
  redraw the one published sheet (`ti_coin`), and move `anchor_alloy_rfq` before the next order.
- **Build-record of a printed batch** (`build-record`; live leg — `00_07` HW.3, norm and ceilings — `01_02 §6`): cut it from the
  revision the vendor's sheet was drawn from, never from HEAD — a manifest edited after dispatch gives a `cem_sha256` that no
  sheet the vendor holds carries (2026-12-07, `abec9e48e` · `85af55088`). In a clean worktree at that revision, submodules
  initialised («Local-verify»): `CAD_REV=$(git rev-parse HEAD) dotnet run --project src/SilkenCad -- build-record cem/<a>.json … > <batch>.json`,
  then compare each `cem_sha256` with the hash in the footer of the SENT sheet. The vendor half is typed from the order's papers,
  one `builds[]` entry per build × powder lot; batch and build numbers, the lot and the certificate are the vendor's operational
  facts, so the filled file stays out of this public repo (`legal-business §Межі #3`).
- **Render / section for presentation (`render`/`section`, SHIPPED)**: `render cem/<x>.json` writes `out/<name>.tga` (the PicoGK
  viewer's native frame — never PNG), `section cem/<x>.json` writes `out/<name>_section.tga`, a −X cutaway for
  the inside `ColorFloat` alpha can't show. Display-gated (gotcha #10). PNG appears only in `docs/images/cad/`, through
  `tools/cad/scripts/render_gallery.sh`, which converts ONLY the frames its own `RENDERS` list drew: a private section in `out/` stays
  private, and a new gallery render is a name added there. The gallery is NOT SSOT, but **not-SSOT is not a licence to lag**: the PNGs have no pin at
  all, so a stale render is invisible to everything (gotcha #20).
- **Check resolution adequacy** — every declared thickness/gap against the voxel its own assembly asks for, `2·voxel` represented / `4·voxel` volume-honest. Hard carrier `ResolutionTests`, operator line inside `verify`. 🔑 Walks the PARSED RECORD TREE: a composite manifest declares a handful of numbers and inherits dozens of `Cem.cs` defaults written for a PART voxel — that inheritance is the defect class, not a detail.
- **Local-verify** (from `tools/cad`; `export DOTNET_ROOT=$HOME/.dotnet PATH="$HOME/.dotnet:$PATH"` in EVERY Bash call — the SDK is NOT on
  PATH, so «dotnet is not installed» is never a finding without it): `dotnet build SilkenCad.sln` → `dotnet test SilkenCad.sln` →
  `dotnet run --project src/SilkenCad -- verify cem/<x>.json` (writes `out/<name>.metrics.json`; exit 0 OK · 1 failed · 2 refused) →
  `dotnet run --project src/SilkenCad -- draw cem/<x>.json` (SVG + DXF → `out/`). Seconds each. ⛔ Without `--project` the command dies
  («Couldn't find a project to run»); `dotnet run -- <verb>` elsewhere in this skill is shorthand for this form.
  **Build verdict: 0 errors, and every warning names `SilkenCad.Leap`** — a clean build prints the vendored source's own (`CS0618`
  obsolete PicoGK API · `CS8669` nullable annotations), an incremental one prints none; our projects build with warnings as errors. So the verdict is «no warning outside `SilkenCad.Leap`», never «0W».
  ⚠️ **In a fresh worktree `tools/cad/extern/*` are EMPTY** and the build dies with `CS0246 … 'Leap71'` — not gotcha #6: run
  `git submodule update --init tools/cad/extern/LEAP71_ShapeKernel tools/cad/extern/LEAP71_LatticeLibrary` first (such a worktree is then
  removed only with `--force`). A symlink to another checkout builds too, but `git status` fails until it is gone.
  ⊕ `dotnet run` builds DEBUG: on the removed voxel-FE `-c Release` was ×4.1 faster with bit-identical numbers — if a heavy verb returns,
  quote its cost WITH the config, and run an hours-long job from a COPY of the binary (a parallel build swaps the DLLs under it).
  CI — `cad_smoke.yml`: `logic` (Linux, the whole xUnit suite, hard) · `render` (macOS: build hard, `verify` best-effort — gotcha #3) ·
  `schematic` (KiCad over `tools/pcb/soldier_schematic` — not this skill). A red `CAD passed` names its job: read which one before looking here.
- **Bump PicoGK, ShapeKernel or LatticeLibrary**: `dependency-update`, row «.NET CAD» — changelog, a diff of `runtimes/`, `probe`, the bytes
  of `metrics.json`. ⛔ Not `git pull`: after `git submodule update` the checkout is a detached HEAD and `pull` refuses. The move is
  `git -C tools/cad/extern/<repo> fetch` + `checkout <sha>` → «Local-verify» → `git add tools/cad/extern/<repo>`; the pinned SHAs are also
  named in the header of `tools/cad/src/SilkenCad.Leap/SilkenCad.Leap.csproj` — move that line too.
- **Retired with Б2** (bodies at tag `pre-b2-cut-2026-12-04`): change anchor geometry · welded bus wire · graded gyroid ·
  mechanical-lock barbs · connectivity · cell shape by height · topology-convergence ladder · capsule-end assembly · full axial
  stack · apparent stiffness (`fea`). ⚠️ The lock, the sleeve and the flange are FROZEN, not dead: in-silico scripts and their tests
  still read those manifests at runtime, so an edit there reds or shifts a model. Four lessons without another home: a cut that removes material runs PAST the plane
  where the body it trims ends (topped at that plane, a ring cut left a 0.02 mm burr) · when a committed cache must carry canon's
  rows, a pin that RECOMPUTES them catches a run at foreign settings, a richer filename only separates the files ·
  `BasePipe`/`BaseCylinder` grow `[0, L]` along +localZ from the frame, NOT centred, so every lift of a body is absolute ·
  pin a detector with the value HANDED IN, never read from the default — a pin that asserts a placeholder stays put cements the defect.
