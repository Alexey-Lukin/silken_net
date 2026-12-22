# Engineering Drawings from the CEM — Research & Program (anchor + Ti-coin)

> ⚫ **2026-12-21 — the anchor parts this program drew are frozen since Б2 (`01_03 §4`):** the cathode flange, the
> mechanical lock, the Zone-2 sleeve and the flange↔radome assembly left the product, and the gyroid anode went with
> its `draw anchor_zone1` verb; HW.8 was narrowed to the capsule seal on 2026-12-14 and its legs named below (HW.8.2 ·
> HW.8.9) were removed, and the collar leg of HW.33 was cut on 2026-12-19 — read those passages as the record of the
> pre-Б2 program. Live here: the Ti-coin sheet and the radome deferral (§7).

> ⛔ **Scope of this file, and it is narrower than it looks:** the NORM of the drawing tract — why it is
> derived from the CEM, what the acceptance contract carries, the loud-absence rule, the two readers —
> is **canon `01_02 §6`**. What lives here is the RESEARCH behind it (ranked paths, sources, measured
> caveats), the per-part strategy and the phased roadmap. Sections 2, 6 and 8 restate parts of the norm
> for readability; canon wins on any disagreement.
>
> **Status:** research + program (2026-06-20 analysis; **2026-06-21 decided + web-grounded**). The
> recommended path, why, and a **phased** roadmap (§7). Founder decisions (§8) are **resolved** —
> DXF (netDxf) + SVG · ISO 1st-angle + ISO 1101 · CEM-`tolerances` SSOT; Phase 0+1 active, Phase 2
> deferred. Canon refs are pointers, not restated.
> Question from founder: «як отримати креслення анкера + Ti-coin у висновку».

---

## 1. The need — what a "drawing" is *for* here

Our pipeline today emits **3D geometry** (`build` → STL) + **golden metrics** (`verify` →
`metrics.json`). Neither is a **dimensioned engineering drawing** — the 2D, toleranced,
title-blocked document a human or a shop reads. We need one as a deliverable in four contexts:

1. **Factory handoff (the real driver).** `00_07 HW.1` says "STL + DXF → SLM завод" (no STEP): an
   SLM/DMLS shop prints from the **mesh**, but it inspects and accepts against a **drawing**
   (critical dims, tolerances, datums, post-process notes). Ti-coin (Stage 2, ~15 pcs, `01_01 §6.1`)
   is the **first** physical part → its drawing is the most urgent.
2. **Inspection / acceptance.** AM GD&T is verified by CMM / optical scan vs a GD&T model
   (laser-triangulation / structured-light are the accurate ones for SLM parts). The drawing is
   the reference the scan is compared to. NB: GD&T of **PBF lattices is an open problem** —
   limited industrial knowledge — so a gyroid is **not** drawn point-by-point (see §4).
3. **Publication / defensive-publication figure** (`00_01 §8`, IP posture = publish-to-protect).
4. **Self-review** — a dimensioned 2D view is a different error-surface than a 3D render; it
   catches drift the renderer hides (this is exactly how `AxialStack` found F1).

## 2. Why mesh → STEP → drawing is the WRONG default (research grounding; NORM = canon `01_02 §6`)

The obvious path (STL → STEP → FreeCAD/CAD → 2D drawing) is **lossy and manual** for us:

- STL/voxels are a **mesh**; "Create shape from mesh" + sewing in FreeCAD yields a tessellated
  solid, **not** a parametric one → "won't be as precise as parts made as solids; manual / hybrid
  remodeling is required for tight tolerances" (holocreators, GrabCAD, mesh2solid). For a
  **voxel gyroid** at 0.1 mm this is millions of facets and no clean analytic faces to dimension.
- It **throws away what we already have**: the CEM **knows every dimension exactly** (Ø11, Ø15,
  50 mm, Ø29.8, shank, bore…) as source-of-truth numbers. Round-tripping them through a mesh and
  back loses precision and provenance — the opposite of the SSOT discipline.
- It needs a **GUI + manual labour** per revision → not Git-diffable, not deterministic, drifts.

**Conclusion:** do not derive the drawing from the mesh. Derive it from the **CEM**, the same way
`metrics.json` is derived — the drawing becomes another **generator output** (the Noyron way:
the generator emits its own predicted properties *and* its own documentation).

## 3. Recommended approach — CEM-native generated drawings

A drawing is just **orthographic views + dimensions + a title block**, and for our parts the views
are computed **analytically from the CEM parameters** we already own — no mesh, no GUI, no loss.

- **Deterministic & Git-friendly:** `cem/*.json` + a small drawing generator → a **`.svg`**
  (text-reviewable, version-controlled, regenerates on a dim change — like `metrics.json`).
  ⚠️ *PDF was scoped here in the 2026-06-20 research and never built* — `draw` emits `.svg` + `.dxf`
  only (`Program.cs`). Convert SVG→PDF ad-hoc if a publication needs it; do not cite PDF as shipped.
- **Exact:** dimension values come straight from the frozen CEM (`01_01 §1`), not a measured mesh.
- **Honest about the lattice:** the gyroid is documented as a **spec callout** (porosity / period /
  topology) on an **envelope** view, not drawn cell-by-cell — which is the AM-industry norm
  (ISO/ASTM 52900: lattices live in the AM file format as spec/metadata, inspected by Archimedes /
  µCT, not by 2D geometry). This matches "GD&T for PBF lattices is limited" — don't over-draw it.

## 4. Per-part strategy

| Part | View strategy | Notes |
|------|---------------|-------|
| **Ti-coin** (Деталь, Stage 2) | Front (Ø16 + the eyelet: its rim, hole and the creases where a tube thicker than the disc leaves each face — the shipped coins are flush, `01_01 §6.1`) + side (disc ∪ eyelet edge-on) — every edge the union keeps, from `Drawing.CoinFrontOutline` · `CoinSideOutline` | Trivial analytic; **do FIRST** (most urgent physical part). Active-area Ø + "1 face ≈ 2 cm²" callout (`01_03 §3.5`). |
| **Mechanical lock shank** (§4.3, HW.26 — Zone-1 anchor end + Zone-3 flange end) | Front (shank Ø, + bus/cathode-channel bore when hollow) + side (silhouette + barb-zone envelope + the DIN-471 groove notch on the Zone-1 end only; the Zone-3 sheet prints «NO DIN-471 groove on this end» — the ring as a backup was removed on both ends and the Zone-3 groove from the geometry, ⚖️ 2026-09-18) | Analytic; the Zone-1 groove width/depth dimension is the acceptance-drift catch (`cem_canon_sync` pins the same numbers by regex). Ratchet drawn as a spec-callout envelope, not tooth-by-tooth (same "spec, not point-by-point" logic §3/§6 use for the gyroid). |
| **Zone-2 sleeve** (Деталь 2) | Side section (bore Ø11 / OD Ø15 / 50 mm) + end view | Plain tube — fully analytic from CEM. Flange-shoulder is deferred (`01_01 §Zone 2`); no hex — the anti-rotation of `01_01 §4.3` C was dropped on its wind ground (verdict 2026-10-03, `00_07` HW.26). |
| **Деталь 3 flange** | Front (Ø29.8 + 3 lugs) + side section (shank, bore, O-ring groove) | Analytic; lugs at 120° (asymmetric bbox, as in `verify`). |
| **Деталь 4 radome** | Side section (dome + bell + cavity + socket) + bottom (socket) | Analytic revolved + bell radius callout (≥3/R≥5, `01_04 §5.5`). |
| **Zone-1 anode (gyroid)** | **Envelope** (section A–A: Ø11, no core — the lattice runs to the axis and the bus wire is welded to the top face since 2026-09-18; side Ø11 × L40) + **spec callout** | ✅ **Shipped 2026-09-11** as `draw anchor_zone1` (`00_07` HW.1) — the carrier of the `01_02 §3.6` coating map. ⛔ **The cross-section this row used to prescribe was NOT taken, and the reason is canon, not effort:** an honest SDF-sampled contour is available pure-managed (`Zone1Anode.Gyroid` is plain math), but [`01_02 §6`](../../../docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md) rules the gyroid is a spec callout on an envelope and never drawn cell-by-cell — over-drawing a PBF lattice promises a precision nobody measures (acceptance = Archimedes + µCT, ISO/ASTM 52900), and this file's own header says canon wins. Pinned by `AnchorTests`-side `DrawingTests.Anchor_Sheet_Carries_The_Lattice_As_A_Callout_…`, so a later "let's sample the SDF" pass has to argue with canon rather than drift into it. |
| **Axial stack / capsule-end** | **Assembly drawing** — section through the stacked zones | Reuse `AxialStack.Build` Z-layout; show press-fit interfaces + the F1 gap + datum chain. The audit, drawn. |

## 5. Technical paths (ranked)

- **A — C# generator inside `tools/cad` (PRIMARY, decided).** `Drawing.cs` + `draw <cem>` verb:
  compute view rectangles/circles/section-lines from the CEM, emit **DXF (factory) + SVG (human)**
  with dimension lines, a title block, GD&T datums, and a notes block. **DXF via `netDxf` (MIT, NuGet,
  .NET) — CAD-native, the shop opens it in AutoCAD/Fusion; native dimension entities (linear/radial/
  diametric) → the library draws them, not us** (lazy-senior ladder: a maintained library beats a
  hand-rolled SVG dimension-engine). SVG stays for human/publication/self-review. Pure-managed
  (no `Library.Go` for analytic parts → CI logic-job; gyroid cross-section = pure SDF-sample à la
  `Connectivity.SampleAnchor`, no render). **This is the path that matches our pipeline.**
- **B — STL/STEP → FreeCAD TechDraw, headless Python (FALLBACK, only if a shop contractually demands
  STEP).** Feed FreeCAD **analytic primitives** from the CEM (not the voxel mesh) so the STEP is clean.
  Heavier (FreeCAD dep, Python, separate toolchain). **No light C# path:** `IxMilia.Step` emits only
  basic curves (no B-rep/AP242/PMI), and STEP from our voxel mesh = tessellation-loss = no better than
  STL → STEP is **deferred**, not a blocker (AM shops print from STL/3D; the 2D drawing is for GD&T/CMM
  acceptance, not the print).
- **C — Manual import into Fusion/SolidWorks (ONE-OFF).** Import STL as reference, draw by hand.
  Acceptable for a single publication figure; not for a maintained, regenerating deliverable.

**Decided: A** (DXF via netDxf + SVG) for the maintained drawings — regenerate on every dim change,
like `metrics.json`. **B** (FreeCAD STEP) deferred until a factory contractually requires STEP.

## 6. What an AM drawing must carry — NORM lives in canon `01_02 §6`

⛔ **The rule is canon, not this file.** `docs/01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md §6` («Інженерні
креслення з CEM») is the home of *what a drawing must carry, why it is derived from the CEM and not the
mesh, the loud-absence rule, and the two readers*. Read it there; this section keeps only the **research
grounding** behind those bullets (the sources and the measured caveats), which canon deliberately does not
restate. If the two ever disagree, canon wins and this section is the one to fix.

A useful drawing here is **not** a full geometric dump — it's the **acceptance contract**:

- **Envelope + critical mating dims** with **tolerances**: the press-fit Ø11 bore / Ø15 OD, flange
  Ø29.8 (root 2026-09-30; Ø25 before), bayonet. ⚠️ **`H7/s6` is the ISO 286 _metal_ hole/shaft table; our press-fits are a Ti shaft
  in a _PEEK_ bore (E≈4 vs Ti≈110-120 GPa — canon baseline; the Zone-1 alloy is bake-off-gated)** → the same geometric interference gives a different contact
  pressure. The CEM carries the band in **µm** (`tools/in_silico/lib/constants.py`), with
  🔴 **a provenance correction, 2026-09-11 (`00_07` HW.3): this line said «Lamé-computed µm» and that is wrong about the SOURCE.** 5–34 µm is a plain ISO 286 table read (H7 0/+18 + r6 +23/+34 on Ø11 — read under the s6 label; s6 there gives 10–39, and no table class is ratified, `00_07` HW.3); Lamé CONSUMES that band to compute a contact pressure and does not produce it. The sharpness is that `01_01 §4.2` REQUIRES the drawing's micrometres to come from the Lamé interference window and explicitly rejects a blind ISO 286 lookup — so the old wording dressed the rejected source in the required source's name, in the one file that tells a future author what the CEM is for. ⚖️ Re-deriving the band was RATIFIED 2026-09-18 (`00_07` HW.3): it is solved from the window — floor: the fit still holds at +40 °C; ceiling: PEEK von Mises at −30 °C — and waits on its inputs only; at its MIN the 5–34 band lies below that floor, so the number will move.
  Beyond that,
  `H7/s6` only as the nominal class label — not a blind ISO-286 lookup. This is the band `AxialStack`
  flagged as missing in F1 (shank Ø placeholder, HW.8.9).
- **GD&T datums** on mating features (bore axis, flange face, bayonet) — concentricity/runout matter
  for the coaxial stack; lattice bulk does not get GD&T.
- **Post-process notes** (the AM-specific half the shop needs): HIP (`01_02 §1.7` / HW.23),
  EAAE + **dehydrogenation bake** (`01_02 §1.3`, HW.27), selective hard-gold map (`02_02 §1.2`; the process is the plater's —
  ⚖️ `02_02 §1.3` carries the REQUIREMENT and removed the name «ENIG», HW.8.2), build orientation (`01_02 §1.6`). These belong in the drawing's notes block.
- **Lattice spec callout** (not geometry): porosity — ⛔ **the sheet must NOT print one number**, because canon carries two that are not interchangeable — RATIFIED 2026-09-17 (`01_01 §5.2`): 65 % is the nominal, the factory is judged by 60–70 %, a graded part as a whole (a 65 ± 2 % has no home, `01_01 §5.5`); the shipped generator prints the manifest's TARGET and denies it as an acceptance band in the same breath, pinned by `DrawingTests.Anchor_Sheet_Never_Prints_The_Porosity_Target_As_An_Acceptance_Band` — pore period, topology (⚖️ 2026-09-10 → network
  for every shipped anchor; `stepped` is the one exception — the sheet formulation,
  and since ⚖️ 2026-09-17 not an SLM candidate, `01_01 §5.5`), "inspect by Archimedes + µCT" — per ISO/ASTM 52900 lattice-as-spec.
- **Surface finish**: dual-scale roughness Sa (`01_02 §1.2`, HW.2).
- **Title block**: part name + Деталь №, material **from the part's own spec** (PEEK for Zone 2), scale, units.
  🔴 **Ti-6Al-4V is the BASELINE, not the chosen alloy** — a hard-coded `"Ti-6Al-4V"` here stamps Gr5 onto a
  Ta / Au / Ti-6Al-7Nb / CP-Ti coupon of the bake-off (`01_02 §2.5`, `00_07` HW.24), and the V-free direction
  for Zone 1 is already ratified (founder 2026-06-21). Read the material off the part, never off a default.
  (mm), revision = git SHA, "geometry SSOT = `cem/<x>.json` + STL", license (CERN-OHL-S for hw).

## 7. Roadmap (phased)

> **Phase 0** (canon honesty + CEM `tolerances`/`notes` block) + **Phase 1** (Ti-coin DXF deliverable)
> are active. **Phase 2** (steps 2/4/5) is deferred until a factory contract — full §7 risks being
> "packaging for an imagined factory" (no contract yet). **Phase-2 parts already landed ahead of a contract** (the roster is §7 and `Program.Draw`'s switch, not this sentence) — e.g. Деталь 3
> flange (step 2) ships as `draw cathode_flange` — it rode the Ø25 freeze, not a contract — and the §4.3
> mechanical-lock shank ships as `draw mechanical_lock` (HW.26) — it rode the `cem_canon_sync` DIN-471
> groove pin, not a contract either.

1. **Ti-coin drawing** (**Phase 1**) — the simplest + most urgent part (Stage 2, ~15 pcs). Proves
   `Drawing.cs` + `draw` verb + **DXF (netDxf)** + title block + dimension primitives, consuming the
   CEM `tolerances`/`notes` block (zero hardcoded). xUnit (DXF well-formed, dim values = CEM, no NaN).
2. **Simple anchor parts** (**Phase 2**) — Деталь 3 flange **✅ landed** (`Drawing.CathodeFlange` +
   `CathodeFlangeDxf`; **labels the dead central-pad Ø4-5 concept and the required PEEK ring Ø ≥ 4.0 as NOT IN GEOMETRY** — the ring body waits on the pogo pin P/N, `00_07` HW.34), and it now carries the
   mirror xUnit set the Ti-coin has, including the shipped-CEM round-trip gotcha #11 prescribes for
   every `draw` kind. **§4.3 mechanical-lock shank ✅ landed** (`Drawing.MechanicalLock` +
   `MechanicalLockDxf`, HW.26 — Zone-1 anchor end + Zone-3 flange end, one CEM `kind`/generator shared
   by both `mechanical_lock.zone1/.zone3.json`), same mirror xUnit set + round-trip. ⛔ Test counts are
   deliberately not quoted here — the roster is `DrawingTests.cs`.
   **Zone-2 sleeve ✅ landed** (`Drawing.Zone2Sleeve` + `Zone2SleeveDxf`) — its manifest had carried a complete `tolerances`+`notes` block with no carrier at all, and it is the one part that goes to a PEEK CNC shop rather than an SLM one. ⛔ **Деталь 4 radome deliberately NOT drawn, and the grounds are named — the crown ground is spent, THREE others hold it.** The flat crown R5 (⚖️ 2026-09-11) was APPLIED 2026-09-22 once its gate ⚖️ HW.30 settled the pad BESIDE the piezo, joining the flat rim and the internal rim boss (2026-09-14). What holds the sheet back is (1) the collar leg: it reshapes the socket (socket and collar are two halves of one band; [`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) HW.33) [⊕ 2026-12-21: that leg was cut on 2026-12-19 (tag `pre-hw33-collar-cut-2026-12-19`) with the flange gone in Б2 — ground (1) now reads «the socket waits on the radome's mount», `00_07` DOC-T.131 «Б2 — подання»], and (2) the BME280 pocket floor `pocket_floor_over_rim_mm` — a PLACEHOLDER (the RF-deck top) moved by the B2B / rigid-flex pair height (`00_07` HW.29), and (3) the pocket gasket gap `pocket_gasket_gap_mm` — a PLACEHOLDER 0 (lifts the chamber rim by the compressed bead; `verify radome` gates its 1.30 mm ceiling) until the moulder's profile gives the number (`00_07` HW.32, added 2026-10-05). A sheet issued today would print all three as decisions — draw the radome with the LAST of those changes, never with the first. A form NOT chosen: print the pocket floor as loud absence (NOT SPECIFIED IN CEM), which would leave the collar and the gasket gap as the grounds. ⊕ The flange sheet (step 2) now carries the applied single O-ring groove as geometry in both readers, and its depth tolerance as loud absence (`o_ring_groove_depth`, both limits NOT SPECIFIED — the open shop question).
3. **CEM `tolerances`/`notes` block** (**Phase 0**) — fits (a µm band: an ISO 286 read today; the band is to be solved from the Lamé window canon asks for — ratified 2026-09-18, `00_07` HW.3, only its inputs open), GD&T datums, surface-finish,
   post-process notes, lattice-spec are SSOT in `cem/*.json`, feeding drawing + HW.8 + HW.8.9.
4. **Zone-1 envelope + lattice spec** (**Phase 2**) — ✅ **landed 2026-09-11** as `draw anchor_zone1`
   (`00_07` HW.1): envelope + porosity/period/topology callout + Archimedes/µCT acceptance, NOT
   point-by-point (ISO/ASTM 52900). ⛔ The SDF cross-section this step once offered as an option is
   **refused on canon grounds** — see the §4 row; do not re-propose it as a free nicety.
   🔴 The sheet's load-bearing content is the part nobody had asked for: the `01_02 §3.6` coating
   zone-map, whose Zone-1 rows carry OPPOSITE permissions and whose dividing surface is in no
   manifest. The drawing renders that as a REFUSAL (a leader at the rim + a notes line), because a
   boundary circle drawn here would be a fabricated instruction on the one artefact a shop obeys.
5. **Assembly drawings** (**Phase 2**) — capsule-end (`Assembly`) + axial stack (`AxialStack`): the
   mate-audits drawn, with the datum chain + F1/F2 findings annotated.

## 8. Decided (founder, 2026-06-21)

Derived from the canon shops (Київ **3D Metal Tech** ISO 13485 / **ALT Ukraine**, production city
unverified / EU backup hubs — `02_06 §8.1`) + web-grounding (sources below).

0. **ASME Y14.46-2022 (product definition for AM) — NOT NOW** (⚖️ founder 2026-09-17; migrated from
   `00_07` HW.51 on 2026-09-20, since this file is the home of the drawing tract's decisions). The
   standard is written exactly for what we do — lattices, print orientation as a requirement, zones of
   differing specification on one part — but we hand out no part-RFQ today, and the agent that raised it
   had **not read it** and said plainly that it gives no guarantee of symbology under TPMS. So this is
   RECONNAISSANCE, not a guarantee; it buys an external ground under a verdict we already hold
   («the lattice is a note, not a contour»). **Named trigger: the first draft part-RFQ.**
   **Price of waiting, stated:** until then our sheets stay on our own convention, and if a vendor asks
   for Y14.46 conformance, the purchase becomes a precondition rather than an improvement. The standard
   itself costs ~$150 (an orientation figure, not a quote; migrated from `00_07` HW.51 on 2026-09-25).
1. **Deliverable format** — **DXF (netDxf) + SVG + STL**. No STEP for now: AM shops print from
   STL/3D, and the drawing is for **GD&T/CMM acceptance**, not the print. STEP = deferred path B if a
   shop contractually requires it.
2. **Drawing standard** — **ISO**, made a CEM/config parameter (default). ⚠️ **These are TWO orthogonal
   choices, not one** — the earlier «ISO 128 vs ASME Y14.5 (third-angle)» was a **conflation**:
   - **Projection convention:** 1st-angle (ISO 128-30 / ISO 5456) vs 3rd-angle (**ASME Y14.3**). → **1st-angle**.
   - **GD&T language:** **ISO 1101** vs ASME Y14.5. → **ISO 1101**.

   ASME Y14.5 is a **GD&T standard, _not_ a projection method**. ASME (3rd-angle + Y14.5) stays as the
   non-default parameter value, only if a US partner/grant dictates.
3. **Tolerance source** — **CEM `tolerances` block** (Noyron-native SSOT; feeds drawing + HW.8.9 +
   the HW.34 pad plane). Per LEAP 71 Noyron, manufacturing constraints live in the computational model,
   not on a one-off drawing — the drawing/DXF renders them.
4. **Title-block fields** — git-SHA as revision (provenance) + the SSOT pointer (`cem/<x>.json`); add a
   human rev-letter when a shop needs one.
5. **A sheet that goes to a vendor is printed in the VENDOR form** (⚖️ founder 2026-10-15, closed list, on the
   recommendation; first instance — the coupon letter, `00_07` HW.24): `draw --vendor` prints the notes without
   canon/tracker references and without `notes.extra`, while the default `draw` and the gallery keep the full
   traceability. **Grounds:** the manifests' notes are internal engineering notes (canon refs, tracker IDs,
   «NOT SPECIFIED in canon», and in `extra` the bake-off rationale), and a letter's copy region is deliberately
   blind to exactly that — an attachment must not undo it. **Price:** one machine session (code + a test that no
   marker survives) before the letter goes. **Weakest link:** dropping a reference by editing note text can cut
   meaning out of a sentence, so every changed note goes to the founder beside the diff before sending.
   ⊕ The question put (`00_07` HW.24, 2026-10-15: «креслення купонів — у вендорській формі чи як є») named the
   coupon drawings only, and on a part sheet `notes.extra` is shop instruction, not rationale (`anchor_zone1.pine`:
   «printed WITHOUT a core»), so whether a part-RFQ sheet (`00_07` HW.1) goes in this form is not yet answered —
   put it to the founder before the first one leaves.
   ⊕ **Applied 2026-10-15** (the text above is NOT rewritten). **Mechanism — the AUTHOR marks, no pattern guesses:**
   inside a note, `[[span]]` prints on our sheets only and `[[full||vendor]]` swaps a phrase whose cut would break the
   sentence (`Drawing.NoteText`); the full sheet is the same text with the brackets removed, so one note keeps one
   home. A regex projector was the alternative and is refused: in our notes a reference is sometimes the subject of
   its sentence («01_02 1.5 also names x500 …»), and the rationale shares no token with the instruction beside it.
   `draw <cem> --vendor` writes to `out/vendor/` (never over a full sheet of the same name) and REFUSES every kind
   but `ti_coin`, naming `00_07` HW.1 — the open part-RFQ question is not answered by a flag. Fail-closed: malformed
   markup, or a field marked internal end to end, draws nothing. Pins — `VendorSheetTests` (a marker list over every
   shipped coupon note and over both rendered readers, with the full sheet as its counter-lamp; mutation-verified).
   ⚖️ **Widened by DELEGATION the same day — the ground applied to the CORE fields:** the verdict located the
   rationale in `extra`, but the bake-off rationale (alloy-axis labels «V-free» · «low-E» · «bioinert benchmark» ·
   «DET-electrical ceiling») and OUR side's tests (CV/EIS · ion-release ICP-MS in sap · nano-indentation) also
   lived in `material` / `process` / `inspection`, where dropping `extra` does not reach — and under «Inspect:» a
   vendor reads our tests as its own deliverables, against the letter's «Acceptance is exclusively the QC
   deliverables listed above» (`anchor_alloy_rfq` dispatch block). So those spans are marked too. **Ground:** the
   verdict's own — the letter is blind to the bake-off rationale and routes electrochemistry to a separate request.
   **Price:** the vendor sheet says less than ours by the author's judgement, sentence by sentence. **Weakest link:**
   that judgement — a rationale phrase left unmarked passes every pin; the founder's read of the changed-notes list
   before sending stays the gate, as the verdict set it.
   ⊕ **Found by reading the first vendor sheet, and present on every coupon sheet in BOTH forms, gallery
   included:** the tolerance printed `disc_dia: +0.1 / --0.1 mm` — the manifests store a SIGNED lower deviation
   (`minus_mm: -0.1`, ISO 286) and the emitter prefixed its own minus. The emitter now prints the value's sign at
   micrometre resolution (`DrawingTests.Deviations_Print_With_Their_Own_Sign_And_Never_A_Doubled_Minus`).
   ⚖️ **Part-RFQ sheets (`00_07` HW.1) — answered by DELEGATION 2026-10-15, on the machine's recommendation (founder
   delegated open verdicts that day): they go in the VENDOR form too, but on a part kind `notes.extra` is NOT dropped
   whole — it is projected span by span like every other note, because there it carries shop instruction.**
   **Ground:** the same as the coupons' — the DMLS letter is deliberately blind to tracker IDs, canon refs and status
   markers (`vendor_templates` dispatch block, «Немає свідомо»), and the part manifests' notes carry exactly those;
   the markup removes the dichotomy the open question was posed in («vendor form would cut shop instructions» was
   true of the blanket `extra` drop, not of the form). **Price:** at the part-RFQ text, every part manifest's notes are
   marked (the `anchor_zone1.*` SKUs · flange · both locks · sleeve), `--vendor` opens to those kinds with the
   per-span `extra` policy, and `VendorSheetTests` widens to them; the anchor sheet's coating zone-map refusal
   (load-bearing content, gotcha #11) must survive the projection. **Weakest link:** on a part sheet an instruction
   and its rationale often share ONE sentence (the coating zone-map, the welded wire), so the author's cut there is
   riskier than on a coupon; the founder's read of the changed notes beside the diff stays the gate. **Applied at the
   event, not now:** no part-RFQ text exists, and marking now would mark notes that will still move before it.
   ⊕ **Reversed and corrected the same evening by the adversary on `3c5824590`** (the two records above are NOT
   rewritten). **(i) The core-field widening is not a delegated verdict:** it changes the CONTENT of the founder's
   verdict, which is a ground NOT to delegate (the memory corpus, verdict lifecycle, rule 28) — so it is a ⚖️ put to the
   founder at the sending review, beside the changed-notes list (`00_07` HW.24); recommendation: yes. The markup stays
   meanwhile, because without it the vendor sheet would undo the letter; at «no», the spans that carry the rationale and our-side tests are unmarked.
   **(ii) «Those spans are marked too» overclaimed:** a status word («route is OPEN»), the Ta₂O₅ tunnelling rationale,
   «raises ECSA for enzyme immobilisation» and the «EBFC Gen 2.0» label still printed, and two sentences contradicted
   the letter — the 4V material note («the ONE alloy … that has an AM material spec», while the letter says «we are
   NOT claiming that no AM standard covers rows 2–5»; corrected in BOTH forms to «for which we cite») and the Ta process
   note (cutting «in canon» turned a remark into «atmosphere — NOT SPECIFIED, vendor declares», against the letter's
   argon and O₂ < 0.1 %). Fixed in the same commit (`2d223f869`). **(iii) Carriers added in it:** `draw --vendor` prints every changed
   note as ours → vendor plus every dropped `extra` line — the list the weakest link names, read rendered, never as raw
   markup; the sheet says VENDOR COPY in both readers; an unknown argument refuses (a mistyped flag drew the full form);
   a positive pin keeps every ordering phrase a field carries, with named exemptions and their grounds.
   **(iv) The part-RFQ verdict above was born and delegated in ONE commit** (`3c5824590`): the mandate is the founder's
   word at the start of that session, «делегована ратифікація ще відкритих присудів по рекомендації», for sections
   00b · 01a · 01b; no code was touched for it, so overturning it costs nothing.
   ⊕ ⚖️ **The core-field widening — RATIFIED by the founder, 2026-10-15 evening, on the recommendation** (`00_07`
   HW.24; the record (i) above is NOT rewritten): the vendor form drops the bake-off rationale and our-side tests from
   `material` / `process` / `inspection` too, by the same author markup. Ground, price and weakest link as stated in (i)
   and in the widening paragraph above; the gate of the weakest link is unchanged — the founder reads the changed-notes
   list `draw --vendor` prints before the coupon letter leaves.
   ⊕ ⚖️ **The part-RFQ sheets verdict — RATIFIED by the founder, 2026-10-15 late evening** (the delegated record above is
   NOT rewritten; (iv) stands as its provenance). The founder's words covered, as a set («ратифікуємо їх»), the verdicts of
   `00_07`, sections 01a and 01b (one section §01 since 2026-12-22), that stood delegated-on-a-recommendation and still awaited his word; the machine had named this
   one in the candidate list it put to him. Ground, price and weakest
   link — the delegated paragraph; what changes is only the authority of the record: founder's, not the machine's.
   Applied at the event, as before — no part-RFQ text exists.

   ⊕ **2026-11-07 — opened for `mechanical_lock`** (⚖️ founder, `00_07` HW.26: its sheets ride the FEA/Prony letters; the part form of 2026-10-15, `00_07` HW.1; the text above is NOT rewritten). On a part sheet `extra` is PROJECTED line by line (`projectExtra` — a line marked internal end to end drops, the rest prints its vendor half), never dropped whole; the lock sheet's own words carry the form (title, subtitle, groove label, lead line, and the MATERIAL / PROCESS cells, now projected — a raw note there would have printed our brackets on either sheet); and the frame moves its SSOT pointer to the second footer line whenever the first would run off the frame (sheets that fit stay byte-identical). Pins — the lock theories of `VendorSheetTests` (markers and seams per note, both rendered readers, a kept ⊥ a dropped `extra` line, no vendor-only order, the changed-notes report), mutation-verified on the projection. Every other part kind still refuses until its notes are marked.
## 9. References

**Decision web-grounding (2026-06-21):**
- ASME Y14.3 (3rd-angle projection) vs ASME Y14.5 (GD&T) vs ISO 128/5456/1101 — the conflation fix:
  gdandtbasics.com, en.wikipedia.org/wiki/ASME_Y14.5, peachpit (ASME Y14.3).
- DXF / `netDxf` (MIT): github.com/haplokuon/netDxf. C# STEP `IxMilia.Step` (insufficient — basic
  curves only): github.com/ixmilia/step. CadQuery/build123d (other-stack 2D export): cadquery.readthedocs.io.
- MBD / STEP AP242 trend: autodesk.com, sigmetrix.com, spatial.com. PEEK press-fit creep / ISO 286
  polymer caveat: janeemachining, trelleborg. Noyron / LEAP 71: leap71.com/noyron, 3dprintingindustry.com.

**Methodology:**
- AM inspection / GD&T: *Optical Inspection Systems for SLM parts* (PMC7308957); *GD&T of AM/PBF
  lattices review* (ResearchGate 360426092) — lattice GD&T is an open problem.
- STL→STEP loss: holocreators STL-to-STEP, GrabCAD FreeCAD tutorial, `Charles-Garrison/mesh2solid`
  (headless FreeCAD) — mesh→solid is lossy, manual rebuild for tolerances.
- Standards: ISO/ASTM 52900:2021 (AM fundamentals; lattice/metadata in the AM file format),
  ISO/ASTM 52902:2023 (test artefacts / geometric capability).
- PicoGK/ShapeKernel surface: `fSignedDistance` (SDF sample → section), `voxExtrudeZSlice`,
  `GenericContour` — no native drawing/SVG/DXF export (→ we generate it).
- Canon: `01_01 §1/§5.5/§6.1` · `01_02 §1.2/§1.3/§1.6/§1.7/§6` · `02_02 §1.2/§4.4/§4.5` ·
  `01_03 §3.5` · `01_04 §5.5` · `00_07 HW.1/HW.2/HW.8/HW.23/HW.24/HW.27/HW.33`.
