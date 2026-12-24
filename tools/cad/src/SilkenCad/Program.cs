// SPDX-License-Identifier: AGPL-3.0-or-later
using System.Numerics;
using System.Text.Json;
using System.Threading;
using PicoGK;
using Leap71.ShapeKernel;
using Leap71.LatticeLibrary;

namespace SilkenCad;

// SilkenNet Code-as-CAD generator CLI. A small, deterministic Computational
// Engineering Model (CEM) — geometry is computed from intent encoded in code +
// cem/*.json, in the spirit of LEAP 71 Noyron (an algorithm, not generative ML).
internal static class Program
{
    private static int Main(string[] args)
    {
        try
        {
            // This switch IS the verb roster (⚖️ founder 2026-10-17, DOC-T.123); `Help()` is its human copy — a verb
            // added here gets its line there in the same commit.
            return (args.Length == 0 ? "help" : args[0]) switch
            {
                "smoke" => RunHeadless(0.5f, Smoke),
                "build" => args.Length >= 2 ? Build(args[1], args.Contains("--parts")) : Fail("usage: build <cem.json> [--parts]"),
                "verify" => args.Length >= 2 ? Verify(args[1]) : Fail("usage: verify <cem.json>"),
                // An unknown flag REFUSES: `args.Contains` alone let a mistyped `--vendr` draw the FULL form silently — the one
                // mistake whose product is the copy that leaves the building (adversary on 3c5824590, 2026-10-15).
                "draw" => DrawCli(args),
                // Build-record of ONE batch (BuildRecord.cs, 00_07 HW.51) — pure-managed. STDOUT on purpose: `out/`
                // is gitignored and outside every gate (picogk gotcha #17), the very place a record meant to live
                // 20–25 years would rot unseen; the operator names where the filled record is committed.
                "build-record" => args.Length >= 2
                    ? BuildRecord.Print(args[1..], CadRev())
                    : Fail("usage: CAD_REV=$(git rev-parse HEAD) build-record <cem.json>... > <batch>.json"),
                "render" => args.Length >= 2 ? Render(args[1]) : Fail("usage: render <cem.json>"),
                "section" => args.Length >= 2 ? Render(args[1], bSection: true) : Fail("usage: section <cem.json>"),
                // Falsifiable probes of KERNEL assumptions (Probe.cs) — not of our geometry.
                "probe" => args.Length >= 2 && float.TryParse(args[1], out float fPv)
                    ? RunHeadless(fPv, () => Probe.Run(fPv))
                    : Fail("usage: probe <voxel-mm>   e.g. probe 0.34 · probe 0.33"),
                "help" or "--help" or "-h" => Help(),
                var strCmd => Fail($"unknown command: {strCmd}"),
            };
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"error: {ex.Message}");
            return 1;
        }
    }

    // PicoGK 2.x requires geometry to run inside Library.Go's task context — the bare
    // `new Library()` headless ctor from the v1.6 docs no longer satisfies the native
    // runtime. bEndAppWithTask:true exits as soon as the task finishes, so it does NOT
    // block on the viewer window → usable for batch / CI. Exit code + any exception are
    // marshalled back out of the task thread.
    private static int RunHeadless(float fVoxelSizeMm, Func<int> fnWork)
    {
        int iResult = 2;
        Exception? oCaptured = null;
        Library.Go(
            fVoxelSizeMm,
            () =>
            {
                try { iResult = fnWork(); }
                catch (Exception ex) { oCaptured = ex; }
            },
            strLogFilePath: "",
            bEndAppWithTask: true,
            strWindowTitle: "silkencad",
            strLightsFile: "");
        if (oCaptured is not null)
            throw oCaptured;
        return iResult;
    }

    private static int Smoke()
    {
        BasePipe oPipe = new(new LocalFrame(), 20f, 4f, 8f);
        Voxels voxBounding = oPipe.voxConstruct();
        IImplicit xGyroid = new ImplicitRadialGyroid(12, 4f, 0.6f);
        _ = voxBounding.voxIntersectImplicit(xGyroid);
        Console.WriteLine("smoke OK — PicoGK + ShapeKernel + LatticeLibrary render live (headless via Library.Go).");
        return 0;
    }

    private static int Build(string strCemPath, bool bParts = false)
    {
        string strJson = File.ReadAllText(strCemPath);
        string strKind = Cem.Kind(strJson);
        // --parts splits an ASSEMBLY into its bodies; any other manifest already is one body, so the flag is refused, not ignored.
        if (bParts && strKind != "anchor_assembly")
            return Fail($"build --parts splits anchor_assembly only — this manifest is a '{strKind}'");
        switch (strKind)
        {
            case "ti_coin":
            {
                TiCoinCem cem = Cem.Parse<TiCoinCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => Export(TiCoin.Build(cem), cem.Name));
            }
            case "mechanical_lock":
            {
                MechanicalLockCem cem = Cem.Parse<MechanicalLockCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => Export(MechanicalLock.Build(cem), cem.Name));
            }
            case "cathode_flange":
            {
                CathodeFlangeCem cem = Cem.Parse<CathodeFlangeCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => Export(CathodeFlange.Build(cem), cem.Name));
            }
            case "radome":
            {
                RadomeCem cem = Cem.Parse<RadomeCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => Export(Radome.Build(cem), cem.Name));
            }
            case "anchor_assembly":
            {
                AnchorAssemblyCem cem = Cem.Parse<AnchorAssemblyCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () =>
                {
                    AssemblyVoxels av = Assembly.Build(cem);
                    return bParts
                        ? ExportParts(av, av.Merged, cem.Name, cem.VoxelSizeMm, Assembly.Parts(cem), CapsuleNotModelled(cem))
                        : Export(av.Merged, cem.Name);
                });
            }
            case "zone2_sleeve":
            {
                Zone2SleeveCem cem = Cem.Parse<Zone2SleeveCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => Export(Zone2Sleeve.Build(cem), cem.Name));
            }
            default:
                return Fail($"unknown CEM kind: {strKind}");
        }
    }

    // `build --parts` (2026-10-15): the merged STL exactly as plain `build` writes it, then ONE STL per body, each left in
    // the assembly frame so the files open together in a viewer and line up. Every body is MEASURED on the mesh it wrote —
    // its Z span against the CEM row the xUnit pins (AssemblyPart), its bbox against the merged one — so a body written in
    // its own frame, or under another body's name, fails HERE: in a viewer it would look as plausible as the overlap the
    // missing collar leaves on purpose. The ⛔ lines after the bodies name what the CEM does not model.
    private static int ExportParts<TVoxels>(TVoxels voxels, Voxels voxMerged, string strName, float fVoxelMm,
                                            IReadOnlyList<AssemblyPart<TVoxels>> aParts, IEnumerable<string> aNotModelled)
    {
        BBox3 bbMerged = ExportMesh(voxMerged, strName).oBoundingBox();
        float fTol = 3f * fVoxelMm;                                   // the length tolerance verify's part gates use
        bool bAllOk = true;
        foreach (AssemblyPart<TVoxels> p in aParts)
        {
            BBox3 bb = ExportMesh(p.Body(voxels), $"{strName}.{p.Name}").oBoundingBox();
            bool bSpan = MathF.Abs(bb.vecMin.Z - p.ZBottomMm) <= fTol && MathF.Abs(bb.vecMax.Z - p.ZTopMm) <= fTol;
            bool bInside = BoxInside(bb, bbMerged, fTol);
            bAllOk &= bSpan && bInside;
            Console.WriteLine($"  {p.Name}: z {bb.vecMin.Z:F2}…{bb.vecMax.Z:F2} mm (CEM row {p.ZBottomMm:F2}…{p.ZTopMm:F2})"
                              + (bSpan ? "" : " ⚠ NOT where the assembly puts it")
                              + (bInside ? " · inside the merged bbox" : " · ⚠ OUTSIDE the merged bbox"));
        }
        foreach (string strLine in aNotModelled)
            Console.WriteLine($"  ⛔ not modelled: {strLine}");
        Console.WriteLine(bAllOk
            ? $"PARTS OK — {aParts.Count} bodies, each in the frame of out/{strName}.stl"
            : "PARTS FAILED — a body is not where the assembly puts it (written in its own frame, or under another name)");
        return bAllOk ? 0 : 1;
    }

    private static bool BoxInside(BBox3 a, BBox3 b, float fTol)
        => a.vecMin.X >= b.vecMin.X - fTol && a.vecMin.Y >= b.vecMin.Y - fTol && a.vecMin.Z >= b.vecMin.Z - fTol
           && a.vecMax.X <= b.vecMax.X + fTol && a.vecMax.Y <= b.vecMax.Y + fTol && a.vecMax.Z <= b.vecMax.Z + fTol;

    // What `build --parts` prints beside the bodies, so the view is not read as the ratified anchor. Every number comes
    // from the mate maths, never typed — it moves when the geometry does. Frame-free on purpose: the same line serves the
    // capsule (flange frame) and the stack (stack frame), and a Z quoted in one frame misleads in the other (gotcha #15).
    private static IEnumerable<string> CapsuleNotModelled(AnchorAssemblyCem cem) =>
    [
        $"the raised bayonet COLLAR (02_02 §4.4) — the lugs sit at mid-disc, so the radome rim lands {Assembly.BayonetZMismatchMm(cem):F1} mm " +
        "BELOW the flange face and the two bodies OVERLAP by that much (00_07 HW.33) — and it will not be: the collar left with " +
        "the flange in Б2 (the radome's mount — 00_07 DOC-T.131)",
    ];

    private static int Verify(string strCemPath)
    {
        string strJson = File.ReadAllText(strCemPath);
        switch (Cem.Kind(strJson))
        {
            case "ti_coin":
            {
                TiCoinCem cem = Cem.Parse<TiCoinCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => ReportCoin(cem, TiCoin.Build(cem)));
            }
            case "mechanical_lock":
            {
                MechanicalLockCem cem = Cem.Parse<MechanicalLockCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => ReportLock(cem, MechanicalLock.Build(cem)));
            }
            case "cathode_flange":
            {
                CathodeFlangeCem cem = Cem.Parse<CathodeFlangeCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => ReportFlange(cem, CathodeFlange.Build(cem)));
            }
            case "radome":
            {
                RadomeCem cem = Cem.Parse<RadomeCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => ReportRadome(cem, Radome.Build(cem)));
            }
            case "anchor_assembly":
            {
                AnchorAssemblyCem cem = Cem.Parse<AnchorAssemblyCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => ReportAssembly(cem, Assembly.Build(cem)));
            }
            case "zone2_sleeve":
            {
                Zone2SleeveCem cem = Cem.Parse<Zone2SleeveCem>(strJson);
                return RunHeadless(cem.VoxelSizeMm, () => ReportSleeve(cem, Zone2Sleeve.Build(cem)));
            }
            default:
                return Fail($"unknown CEM kind: {Cem.Kind(strJson)}");
        }
    }

    // The commit the operator declares for this run — ONE home for both artefacts that print it (the sheet's
    // `rev`, the build-record's `git_commit`). null = not declared; each reader renders that absence its own way,
    // never as a plausible value. ⛔ Declared, not checked: nothing compares it with HEAD or a clean tree.
    internal static string? CadRev() => Environment.GetEnvironmentVariable("CAD_REV") is { Length: > 0 } rev ? rev : null;

    // CEM-native engineering drawing (tools/cad/docs/drawings_program.md): analytic orthographic SVG
    // computed from the CEM numbers (no mesh, no Library.Go) — the Noyron "generator documents itself".
    // Phase 1 = ti_coin (Stage-2 coupon, the most urgent physical part); Phase 2 landed cathode_flange
    // (Деталь 3), then mechanical_lock, then the Zone-1 envelope card + Zone-2 sleeve. ⛔ The roster of
    // shipped kinds is the `switch` below, never this comment — a prose list of what exists rots on the
    // next kind added, and this one already did. Remaining kinds + phasing → roadmap §7.
    // `strOutDir` exists for one caller besides `Main`: the pin that runs THIS method over every shipped
    // manifest, because a hash wired wrong inside one `case` is invisible to any test that calls `Drawing.X` directly.
    internal static int DrawCli(string[] args, string strOutDir = "out")
        => args.Length < 2 ? Fail("usage: draw <cem.json> [--vendor]")
         : args[2..].FirstOrDefault(a => a != "--vendor") is { } strBad ? Fail($"draw: unknown argument '{strBad}' (usage: draw <cem.json> [--vendor])")
         : Draw(args[1], strOutDir, bVendor: args.Contains("--vendor"));

    internal static int Draw(string strCemPath, string strOutDir = "out", bool bVendor = false)
    {
        // ONE read serves both the parse and the hash, so the sheet names the very bytes it was drawn from.
        (string strJson, string strCemSha256) = Cem.ReadWithSha256(strCemPath);
        string strKind = Cem.Kind(strJson);
        // ⚖️ The vendor form is ratified for the COUPON sheets only (tools/cad/docs/drawings_program.md §8 item 5): the
        // question put named them alone, and on a part sheet `notes.extra` is shop instruction, not rationale
        // (anchor_zone1.pine: «printed WITHOUT a core»), so dropping it would cut an order out of the sheet. Whether
        // a part-RFQ sheet goes in this form is open (00_07 HW.1) — refused out loud rather than answered by a flag.
        // ⊕ ⚖️ founder 2026-10-15 answered the part form (00_07 HW.1: a part sheet PROJECTS `extra`, never drops it), and
        // ⚖️ founder 2026-11-07 pulled the `mechanical_lock` kind forward — its sheets ride the FEA/Prony letters (00_07 HW.26).
        // Every other part kind waits for its own markup pass and stays refused out loud.
        if (bVendor && strKind is not ("ti_coin" or "mechanical_lock"))
            return Fail($"draw --vendor: the vendor form is opened for ti_coin and mechanical_lock sheets only (tools/cad/docs/drawings_program.md §8 item 5); a '{strKind}' sheet's notes are not marked for it (no open leg marks the frozen anchor kinds; for the radome, marking its notes is a step of the `draw radome` leg, 00_07 HW.17)");
        Drawing.SheetForm form = bVendor ? Drawing.SheetForm.Vendor : Drawing.SheetForm.Full;
        // Its own directory, so a vendor copy never overwrites — or is mistaken for — the full sheet of the same name.
        if (bVendor) strOutDir = Path.Combine(strOutDir, "vendor");
        // 🔴 Was `?? "local"`, and "rev local" on a factory drawing is worse than no rev at all: it LOOKS
        // like a revision, so nobody asks which commit the geometry came from — while a drawing that
        // cannot be traced back to a manifest revision cannot be re-issued, compared, or blamed after a
        // bad batch. The marker is deliberately unmistakable AND actionable (it names the fix).
        string strRev = CadRev() ?? "UNTRACKED (set CAD_REV=$(git rev-parse --short HEAD))";
        Directory.CreateDirectory(strOutDir);

        // Same CEM-native pipeline per kind: SVG (human / publication / self-review) + DXF (factory
        // deliverable) computed from the CEM numbers — never the mesh. Add a kind = add a Drawing.X pair,
        // and pass `cemSha256` to BOTH halves (the parameter is optional, so the compiler will not ask).
        string strName; string strSvg; Func<string, bool> fnDxf;
        NotesSpec? vendorNotes = null;   // the sheet's notes, for the changed-notes report a vendor copy prints
        bool bProjectExtra = false;      // a PART sheet projects `extra` line by line (⚖️ 2026-10-15, HW.1); the coupon drops it whole
        switch (strKind)
        {
            case "ti_coin":
            {
                // strFile (not cem.Name) feeds the drawing's SSOT row: ti_coin.<alloy>.json's `name` field
                // ("ti_coin_7nb" etc.) does not equal its filename stem ("ti_coin.7nb") for any alloy variant
                // — see the comment on Drawing.TiCoin. Same class/fix as mechanical_lock below (HW.1, found
                // 2026-09-09: the base ti_coin.json coincidentally matched, so it went unnoticed).
                TiCoinCem cem = Cem.Parse<TiCoinCem>(strJson);
                string strFile = Path.GetFileName(strCemPath);
                vendorNotes = cem.Notes;
                strName = cem.Name; strSvg = Drawing.TiCoin(cem, strRev, strFile, cemSha256: strCemSha256, form: form); fnDxf = p => Drawing.TiCoinDxf(cem, strRev, strFile, p, cemSha256: strCemSha256, form: form);
                break;
            }
            case "cathode_flange":
            {
                CathodeFlangeCem cem = Cem.Parse<CathodeFlangeCem>(strJson);
                strName = cem.Name; strSvg = Drawing.CathodeFlange(cem, strRev, cemSha256: strCemSha256); fnDxf = p => Drawing.CathodeFlangeDxf(cem, strRev, p, cemSha256: strCemSha256);
                break;
            }
            case "mechanical_lock":
            {
                // strFile (not cem.Name) feeds the drawing's SSOT row: mechanical_lock.zone1/.zone3.json's
                // `name` field ("mechanical_lock_zone1"/"_zone3") does not equal its filename stem — same
                // class as ti_coin above (HW.1); cathode_flange and zone2_sleeve are the kinds left where cem.Name still
                // happens to equal the filename stem — see the comment on Drawing.MechanicalLock.
                MechanicalLockCem cem = Cem.Parse<MechanicalLockCem>(strJson);
                string strFile = Path.GetFileName(strCemPath);
                vendorNotes = cem.Notes; bProjectExtra = true;
                strName = cem.Name; strSvg = Drawing.MechanicalLock(cem, strRev, strFile, cemSha256: strCemSha256, form: form); fnDxf = p => Drawing.MechanicalLockDxf(cem, strRev, strFile, p, cemSha256: strCemSha256, form: form);
                break;
            }
            case "zone2_sleeve":
            {
                Zone2SleeveCem cem = Cem.Parse<Zone2SleeveCem>(strJson);
                strName = cem.Name; strSvg = Drawing.Zone2Sleeve(cem, strRev, cemSha256: strCemSha256); fnDxf = p => Drawing.Zone2SleeveDxf(cem, strRev, p, cemSha256: strCemSha256);
                break;
            }
            default:
                // ⛔ `radome` is deliberately absent, and the reason is not effort. The crown ground is spent (flat
                // crown R5, ⚖️ 2026-09-11, APPLIED 2026-09-22 once ⚖️ HW.30 settled the pad); THREE grounds remain:
                // the socket waits on the radome's mount (the collar leg of 00_07 HW.33 was cut on 2026-12-19 — the
                // flange left with Б2; 00_07 DOC-T.131 «Б2 — подання»), the BME280 pocket floor is a
                // PLACEHOLDER moved by the B2B / rigid-flex height (HW.29), and the pocket gasket gap
                // `pocket_gasket_gap_mm` is a PLACEHOLDER 0 until the moulder's profile gives the bead height
                // (HW.32) — a sheet issued from today's generator would print all three as decisions. It ships
                // with the LAST of those changes. (Flat rim + rim boss
                // applied 2026-09-14, crown 09-22.)
                return Fail($"draw: supports ti_coin | cathode_flange | mechanical_lock | zone2_sleeve (got '{strKind}'); a kind deliberately NOT drawn (the radome) and its grounds — tools/cad/docs/drawings_program.md §7");
        }

        string strSvgPath = Path.Combine(strOutDir, $"{strName}.drawing.svg");
        string strDxfPath = Path.Combine(strOutDir, $"{strName}.drawing.dxf");
        File.WriteAllText(strSvgPath, strSvg);
        bool bDxf = fnDxf(strDxfPath);
        if (bVendor)
        {
            Console.WriteLine(bProjectExtra ? "form → VENDOR (notes without our references; notes.extra projected line by line — drawings_program.md §8 item 5, part form)"
                                            : "form → VENDOR (notes without our references and without notes.extra — drawings_program.md §8 item 5)");
            // The founder reads THIS before dispatch — the rendered projection, not the raw markup (the weakest link's gate).
            Console.WriteLine("changed notes, ours → vendor:");
            foreach (string strLine in Drawing.VendorChanges(vendorNotes, bProjectExtra)) Console.WriteLine($"  {strLine}");
        }
        Console.WriteLine($"drawing → {strSvgPath}  (CEM-native SVG — human / publication / self-review)");
        Console.WriteLine($"drawing → {strDxfPath}  (CEM-native DXF — {(bDxf ? "factory deliverable, opens in AutoCAD/Fusion" : "SAVE FAILED")})");
        return bDxf ? 0 : 1;
    }

    // CEM → PNG via the PicoGK native viewer: build the voxels, apply a Ti-metallic material + a 3/4
    // presentation camera, screenshot. The enterprise render-as-code path (camera/material in code,
    // repeatable) — no external renderer. `section` (bSection) keeps the −X half (BoolIntersect a half-bbox
    // box) so the camera looks at the cut face → reveals INTERNAL structure (e.g. the lattice running to the axis
    // of the anode — no core since the welded branch, 2026-09-18 — or the welded bus wire along the stack,
    // 01_01 §1.4). Viewer-window-gated: needs a display (macOS desktop OK; CI = xvfb).
    private static int Render(string strCemPath, bool bSection = false)
    {
        string strJson = File.ReadAllText(strCemPath);
        JsonElement root = JsonDocument.Parse(strJson).RootElement;
        float fVoxel = root.TryGetProperty("voxel_size_mm", out JsonElement ve) ? ve.GetSingle() : 0.2f;
        string strName = root.TryGetProperty("name", out JsonElement ne) ? ne.GetString() ?? "render" : "render";
        string strKind = Cem.Kind(strJson);
        Directory.CreateDirectory("out");
        // PicoGK's screenshot is TGA (native, regardless of extension) → honest .tga name; the committed
        // presentation gallery converts it to PNG (GitHub-renderable). See tools/cad/scripts/render_gallery.sh.
        string strSuffix = bSection ? "_section" : "";
        string strTga = Path.GetFullPath(Path.Combine("out", $"{strName}{strSuffix}.tga"));
        if (File.Exists(strTga)) File.Delete(strTga);   // existence ⇒ fresh success

        Library.Go(fVoxel, () =>
        {
            var oV = Library.oViewer();
            oV.SetBackgroundColor(new ColorFloat(1f, 1f, 1f));

            {
                Voxels vox = ConstructVoxels(strKind, strJson, strCemPath);
                if (bSection)
                {
                    // Generic cutaway: keep the −X half (cut face = the YZ plane through the axis).
                    // BaseBox: Length=Z (grows +Z from frame), Width=X (centred), Depth=Y.
                    BBox3 bb = vox.oCalculateBoundingBox();
                    Vector3 sz = bb.vecSize(), ctr = bb.vecCenter();
                    LocalFrame oHalf = new(new Vector3(bb.vecMin.X + (sz.X / 4f), ctr.Y, bb.vecMin.Z));
                    vox.BoolIntersect(new BaseBox(oHalf, sz.Z, sz.X / 2f, sz.Y).voxConstruct());
                }
                oV.SetGroupMaterial(0, new ColorFloat(0.72f, 0.74f, 0.78f), 0.85f, 0.35f);  // Ti-silver metallic
                oV.Add(vox, 0);
            }
            oV.RequestUpdate();
            Thread.Sleep(1500);                           // let the viewer render a frame (default auto-framed view)
            oV.RequestScreenShot(strTga);
            oV.RequestUpdate();
            Thread.Sleep(2000);                           // let the TGA be written before the app exits
        },
        strLogFilePath: "", bEndAppWithTask: true, strWindowTitle: "silkencad-render", strLightsFile: "");

        bool bOk = File.Exists(strTga);
        Console.WriteLine(bOk
            ? $"render → out/{strName}{strSuffix}.tga  (PicoGK native voxel render; TGA → PNG via scripts/render_gallery.sh)"
            : "render: no screenshot written — viewer/display issue; use f3d on the STL as fallback");
        return bOk ? 0 : 1;
    }

    // Per-kind voxel construction (mirrors Build) — shared by render; voxels need the Library.Go runtime,
    // so this runs INSIDE the task.
    private static Voxels ConstructVoxels(string strKind, string strJson, string strCemPath) => strKind switch
    {
        "ti_coin" => TiCoin.Build(Cem.Parse<TiCoinCem>(strJson)),
        "mechanical_lock" => MechanicalLock.Build(Cem.Parse<MechanicalLockCem>(strJson)),
        "cathode_flange" => CathodeFlange.Build(Cem.Parse<CathodeFlangeCem>(strJson)),
        "radome" => Radome.Build(Cem.Parse<RadomeCem>(strJson)),
        "anchor_assembly" => Assembly.Build(Cem.Parse<AnchorAssemblyCem>(strJson)).Merged,
        "zone2_sleeve" => Zone2Sleeve.Build(Cem.Parse<Zone2SleeveCem>(strJson)),
        _ => throw new InvalidDataException($"render: unknown CEM kind {strKind}"),
    };

    // Ti-coin verify (01_01 §6.1): golden metrics + the A_electrode ≈ 2 cm² gate (01_03 §3.5). Area is the
    // PROJECTED disc face (or the defined active window) — the j = I/A normalisation surface, NOT the rough
    // wetted area. The coupon must also ENCLOSE the window (a defined area can't exceed the disc).
    private static int ReportCoin(TiCoinCem cem, Voxels voxCoin)
    {
        ReportResolution(Resolution.Features(cem, cem.VoxelSizeMm));
        GeometryMetrics oM = Validation.MeasureCoin(cem, voxCoin);

        Directory.CreateDirectory("out");
        string strPath = Path.Combine("out", $"{cem.Name}.metrics.json");
        Validation.WriteJson(oM, strPath);

        float fWindowMm = cem.ActiveWindowDiameterMm > 0f ? cem.ActiveWindowDiameterMm : cem.DiscDiameterMm;
        Console.WriteLine($"metrics → {strPath}");
        Console.WriteLine(
            $"  volume={oM.SolidVolumeMm3:F1} mm^3  " +
            $"bbox={oM.BboxSizeMm[0]:F1}×{oM.BboxSizeMm[1]:F1}×{oM.BboxSizeMm[2]:F1} mm  tris={oM.TriangleCount}");
        Console.WriteLine($"  active area={oM.ActiveElectrodeAreaCm2:F2} cm² (window Ø{fWindowMm:F1} mm, target 2.0 cm²)");

        bool bSane = oM.SolidVolumeMm3 > 0 && oM.TriangleCount > 0 && oM.BboxSizeMm.All(d => d > 0);
        bool bArea = oM.ActiveElectrodeAreaCm2 is { } dA && Math.Abs(dA - 2.0) <= 0.1;   // A_electrode 2 cm² ±5%
        bool bEncloses = fWindowMm <= cem.DiscDiameterMm + 1e-4f;                        // coupon contains the window

        if (!bArea) Console.WriteLine("  ⚠ active area outside 2.0 cm² ±0.1 — tune disc / window Ø (01_03 §3.5)");
        if (!bEncloses) Console.WriteLine($"  ⚠ window Ø{fWindowMm:F1} > disc Ø{cem.DiscDiameterMm:F1} — window must fit on the coupon");

        bool bOk = bSane && bArea && bEncloses;
        Console.WriteLine(bOk ? "VERIFY OK" : "VERIFY FAILED");
        return bOk ? 0 : 1;
    }

    // Mechanical-lock verify (01_01 §4.3): golden barb metrics → metrics.json + the CI gate. Barb
    // geometry (count/height/base/groove) is FAIL-gated against §4.3; self-support is INFORMATIONAL —
    // an orientation/bench call, and Ti64 LPBF self-supports the 60° downface (Sa≈15µm) anyway.
    private static int ReportLock(MechanicalLockCem cem, Voxels voxShank)
    {
        ReportResolution(Resolution.Features(cem, cem.VoxelSizeMm));
        GeometryMetrics oM = Validation.MeasureLock(cem, voxShank);

        Directory.CreateDirectory("out");
        string strPath = Path.Combine("out", $"{cem.Name}.metrics.json");
        Validation.WriteJson(oM, strPath);

        Console.WriteLine($"metrics → {strPath}");
        Console.WriteLine(
            $"  volume={oM.SolidVolumeMm3:F1} mm^3  " +
            $"bbox={oM.BboxSizeMm[0]:F1}×{oM.BboxSizeMm[1]:F1}×{oM.BboxSizeMm[2]:F1} mm  tris={oM.TriangleCount}");
        Console.WriteLine(
            $"  barbs={oM.BarbCount} (rows {cem.BarbRows})  h={oM.MaxBarbHeightMm:F3} mm  " +
            $"base={oM.BarbBaseMm:F3} mm  groove={oM.GrooveDepthMm:F3} mm  self-support={oM.SelfSupportFaceDeg:F0}° from horizontal");

        bool bSane = oM.SolidVolumeMm3 > 0 && oM.TriangleCount > 0 && oM.BboxSizeMm.All(d => d > 0);
        bool bCount = oM.BarbCount == cem.BarbRows;
        bool bHeight = oM.MaxBarbHeightMm is >= 0.25 and <= 0.40;
        bool bBase = oM.BarbBaseMm is >= 0.40 and <= 0.60;
        bool bGroove = oM.GrooveDepthMm is { } dG && Math.Abs(dG - cem.GrooveDepthMm) <= (2f * cem.VoxelSizeMm) + 0.05;

        if (!bCount) Console.WriteLine($"  ⚠ barb count {oM.BarbCount} ≠ rows {cem.BarbRows}");
        if (!bHeight) Console.WriteLine("  ⚠ barb height outside §4.3 A 0.25–0.40 mm");
        if (!bBase) Console.WriteLine("  ⚠ barb base outside §4.3 A 0.40–0.60 mm (base = h·(cot α + cot β) — tune h)");
        if (!bGroove) Console.WriteLine($"  ⚠ groove depth {oM.GrooveDepthMm:F3} ≠ §4.3 B target {cem.GrooveDepthMm:F2} mm");

        // Manufacturability (informational, not FAIL-gated): recommended build orientation + the
        // integrated-anchor caveat (HW.26). ≥45° ⇒ self-supporting on the gentle-ramp-down orientation.
        if (oM.SelfSupportFaceDeg is >= 45.0)
            Console.WriteLine(
                $"  ℹ print gentle-ramp-DOWN → {oM.SelfSupportFaceDeg:F0}° downface self-supports (Ti64 LPBF Sa≈15µm) — as a SEPARATE print only " +
                $"(01_01 §4.3 A); the INTEGRATED Zone-1 body inherits the anode's tip-down (01_02 §1.6), which puts the steep face DOWN at " +
                $"{90f - Math.Max(cem.LeadAngleDeg, cem.TrailAngleDeg):F0}° — open, 00_07 HW.26 G4");
        else
            Console.WriteLine(
                $"  ⚠ barb not self-supporting either orientation ({oM.SelfSupportFaceDeg:F0}° < 45°) — needs support or a ≤45°-from-axis ramp");

        double dRShank = cem.ShankDiameterMm / 2f, dRBore = cem.BoreDiameterMm / 2f;
        double dCylVol = Math.PI * ((dRShank * dRShank) - (dRBore * dRBore)) * cem.ShankLengthMm;
        bool bSolid = oM.SolidVolumeMm3 > 0.8 * dCylVol;   // a FILLED shank (solid, or annulus for a cathode channel), not a hollow render of an open SDF field
        if (!bSolid) Console.WriteLine($"  ⚠ solid volume {oM.SolidVolumeMm3:F0} ≪ {dCylVol:F0} mm³ expected — hollow render (an SDF field left open at the bbox caps, gotcha #9)");

        bool bCrests = ReportCrestsByAzimuth(cem, voxShank);
        bool bOk = bSane && bCount && bHeight && bBase && bGroove && bSolid && bCrests;
        Console.WriteLine(bOk ? "VERIFY OK" : "VERIFY FAILED");
        return bOk ? 0 : 1;
    }

    // The barb crests of the BUILT body, by azimuth (MechanicalLock.CrestFindings). The metrics above read the tooth
    // off the analytic profile — the parameter→geometry maths — and so stayed green over ridges the render had cut
    // down on part of the circle; this is the one reading here that looks at the mesh. The body is in the lock's own
    // frame (the lock itself, and the flange's shank: CathodeFlange builds on it without moving it).
    private static bool ReportCrestsByAzimuth(MechanicalLockCem cem, Voxels voxBody)
    {
        Mesh msh = voxBody.mshAsMesh();
        float[,] aCrest = new float[cem.BarbRows, MechanicalLock.CrestSectors];
        for (int i = 0, n = msh.nVertexCount(); i < n; i++)
            MechanicalLock.ReadCrestVertex(cem, cem.VoxelSizeMm, msh.vecVertexAt(i), aCrest);
        (string strSummary, IReadOnlyList<string> aFindings) = MechanicalLock.CrestFindings(cem, cem.VoxelSizeMm, aCrest);
        Console.WriteLine($"  {strSummary}");
        foreach (string strFinding in aFindings) Console.WriteLine($"  ⚠ {strFinding}");
        return aFindings.Count == 0;
    }

    // Cathode-flange verify (Деталь 3, 01_01 §1): golden metrics + assembly gates — solidity (a SOLID
    // flange, not an SDF hollow-shell, gotcha #9), the derived Ø (= radome Ø, root 2026-09-29), bayonet lugs fused (bbox extends past the
    // flange rim), barbs present (BoolAdd from the §4.3 lock), bus channel. Cathode side-area is informational.
    private static int ReportFlange(CathodeFlangeCem cem, Voxels voxFlange)
    {
        ReportResolution(Resolution.Features(cem, cem.VoxelSizeMm));
        GeometryMetrics oM = Validation.MeasureFlange(cem, voxFlange);

        Directory.CreateDirectory("out");
        string strPath = Path.Combine("out", $"{cem.Name}.metrics.json");
        Validation.WriteJson(oM, strPath);

        Console.WriteLine($"metrics → {strPath}");
        Console.WriteLine(
            $"  volume={oM.SolidVolumeMm3:F1} mm^3  " +
            $"bbox={oM.BboxSizeMm[0]:F1}×{oM.BboxSizeMm[1]:F1}×{oM.BboxSizeMm[2]:F1} mm  tris={oM.TriangleCount}");
        Console.WriteLine(
            $"  flange Ø{cem.FlangeDiameterMm:F0} · barbs={oM.BarbCount} · bayonet lugs={oM.BayonetLugCount} · " +
            $"cathode side={oM.ActiveCathodeAreaCm2:F2} cm²");

        float fFlangeR = cem.FlangeDiameterMm / 2f;
        // 3 lugs at 120° are ASYMMETRIC → only ONE extends a given axis, so the bbox span is
        // (flange + one lug tip) ≈ flangeD + protrusion, never + 2·protrusion. Confirm the lugs
        // push the bbox past the bare flange (≥ half a protrusion, robust to lug count/voxel).
        float fLugSpanMin = cem.FlangeDiameterMm + (0.5f * cem.LugProtrusionMm);
        double dFlangeVol = Math.PI * fFlangeR * fFlangeR * cem.FlangeThicknessMm;

        bool bSane = oM.SolidVolumeMm3 > 0 && oM.TriangleCount > 0 && oM.BboxSizeMm.All(d => d > 0);
        bool bSolid = oM.SolidVolumeMm3 > 0.8 * dFlangeVol;   // a FILLED flange (+shank), not a hollow render of an SDF left open at the bbox caps
        double dMaxXY = Math.Max(oM.BboxSizeMm[0], oM.BboxSizeMm[1]);
        bool bLugs = dMaxXY >= fLugSpanMin && oM.BayonetLugCount == cem.BayonetLugs;
        bool bBarbs = oM.BarbCount == cem.BarbRows;

        if (!bSolid) Console.WriteLine($"  ⚠ solid volume {oM.SolidVolumeMm3:F0} ≪ flange {dFlangeVol:F0} mm³ — hollow render (an SDF field left open at the bbox caps, gotcha #9)");
        if (!bLugs) Console.WriteLine($"  ⚠ bayonet lugs not fused (max bbox {dMaxXY:F1} < expected ≥{fLugSpanMin:F1} mm)");
        if (!bBarbs) Console.WriteLine($"  ⚠ barb count {oM.BarbCount} ≠ rows {cem.BarbRows}");

        bool bCrests = ReportCrestsByAzimuth(CathodeFlange.ShankCem(cem), voxFlange);
        bool bOk = bSane && bSolid && bLugs && bBarbs && bCrests;
        Console.WriteLine(bOk ? "VERIFY OK" : "VERIFY FAILED");
        return bOk ? 0 : 1;
    }

    // Radome verify (Деталь 4, 02_01 §5.2): HOLLOW-shell gates (gotcha #9 INVERTED) — hollow fraction
    // (a real shell, not a solid block), bell rise (shield cap ≥ BellRiseMm, 01_04 §5.5), cavity height,
    // bayonet socket mate-fit (slot ≥ lug + clearance), and — since branch (а), 2026-09-14 — the seal land
    // MEASURED solid over the full rim face (Validation.MeasureRadome: a flat rim, no counter-groove, no entry
    // slot reaching the land; the xUnit pins only DERIVE that, this is the render saying it).
    //
    // ⛔ DECLARED CEILINGS on the cavity gate — it is the weakest one here and reads as the strongest:
    //  1. CAVITY HEIGHT IS NOT ANTENNA↔Ti CLEARANCE. The real clearance at the bayonet datum is
    //     `cavityH − lockGrooveZ − t/2` (Assembly.RfClearanceMm) = 8.0 at cavityH 13, so passing this
    //     gate says nothing about the RF constraint it used to name. And `RfClearanceMm` itself puts the
    //     antenna on the cavity CEILING by assumption (Validation.cs), i.e. on a board stack nobody froze.
    //  2. THE 12 IS OURS, NOT CANON'S. 02_01 §5.3 asks for ≥ 8 mm (10–15 desirable) on the λ/40 = 8.6
    //     ground and makes HFSS mandatory below 10; its only 12 is the OUTCOME of a proposed two-deck
    //     layout. Which number is the acceptance floor a mock-up measurement settles (⚖️ 2026-09-17,
    //     02_01 §5.3) — so this stays a working floor on the CEM dimension, not an RF claim.
    //  ⊕ Same mirror family as Cem.RfClearanceMinMm and 52_z_stack_tolerance.RF_ANT_TI_CLEARANCE_MIN;
    //     all three cite one canon row, and one date is ONE witness (00_08 §5).
    private static int ReportRadome(RadomeCem cem, Voxels voxRadome)
    {
        ReportResolution(Resolution.Features(cem, cem.VoxelSizeMm));
        GeometryMetrics oM = Validation.MeasureRadome(cem, voxRadome);

        Directory.CreateDirectory("out");
        string strPath = Path.Combine("out", $"{cem.Name}.metrics.json");
        Validation.WriteJson(oM, strPath);

        Console.WriteLine($"metrics → {strPath}");
        Console.WriteLine(
            $"  volume={oM.SolidVolumeMm3:F1} mm^3  " +
            $"bbox={oM.BboxSizeMm[0]:F1}×{oM.BboxSizeMm[1]:F1}×{oM.BboxSizeMm[2]:F1} mm  tris={oM.TriangleCount}");
        Console.WriteLine(
            $"  dome Ø{cem.DomeDiameterMm:F0} · wall {cem.WallThicknessMm:F1} · hollow={oM.HollowFraction:P0} · " +
            $"bell rise={oM.BellRiseMm:F1} mm · cavity={cem.CavityHeightMm:F0} mm");
        // The rim boss (00_07 HW.33, applied 2026-09-14): socket in the outer band, seal land in the inner band,
        // the rim FLAT. The cavity Ø at the rim is the CEILING handed to the board layout (HW.9) — every term of
        // it is a minimum, so it is an upper bound with no tolerance in it, never a nominal.
        Console.WriteLine(
            $"  rim boss: socket band {Radome.SocketBandMm(cem):F2} (pocket r {Radome.SocketPocketInnerRMm(cem):F2}–{Radome.SocketPocketOuterRMm(cem):F2}, skin {Radome.SocketSkinMm(cem):F2}) · " +
            $"seal land r {Radome.SealLandInnerRMm(cem):F3}–{Radome.SealLandOuterRMm(cem):F2} ({Radome.SealBandMm(cem):F3} wide; gland {cem.ORing.WidthMm:F3}×{cem.ORing.DepthMm:F3} at {cem.ORing.GlandFill:P0} fill, ⚖️ ratified 2026-09-17) · " +
            $"rim cavity Ø{oM.RimCavityDiameterMm:F2} (ceiling → HW.9) · land solid over the rim face={oM.SealLandSolidFraction:P0} (outer edge strip {oM.SealLandEdgeSolidFraction:P0})");
        // Vent facet + pocket (⚖️ 2026-09-29, applied 2026-09-30, 00_07 HW.32): which Gore ring the facet admits is the verdict's own
        // conditional, answered here from the geometry; the pocket volume and τ are the ground it was argued on (02_01 §3.4).
        Console.WriteLine(
            $"  vent: facet {cem.VentFacetWidthMm:F1} wide (pad {Radome.VentPadThicknessMm(cem):F2} at the centre) at {cem.VentAzimuthDeg:F0}°, seat band {oM.VentBandMm:F2} mm over the boss · " +
            $"ring ID {cem.VentRingIdMm:F1} (OD {Radome.VentRingOdMm(cem):F1}) at z {Radome.VentZMm(cem):F2} → {(oM.VentRingFits == true ? "fits" : "DOES NOT FIT")}; " +
            $"ring ID {Radome.VentRingIdVe70308Mm:F1} (VE70308) → {(Radome.VentRingFits(cem, Radome.VentRingIdVe70308Mm) ? "fits" : "does not fit")} · " +
            $"{cem.VentHoles}×Ø{cem.VentHoleDiameterMm:F1} hole under an active Ø{Radome.VentActiveDiameterMm(cem):F1} · " +
            $"pocket {oM.PocketVolumeMm3:F0} mm³ (duct depth {Radome.DuctCavityDepthMm(cem):F2}, passage {Radome.BridgePassageHeightMm(cem):F2}; ceiling {Radome.PocketVolumeCeilingMm3:F0}) · τ≈{oM.VentTauEstimateS:F0} s · " +
            $"gasket gap {cem.PocketGasketGapMm:F2} (placeholder; < {Radome.PocketGasketGapCeilingMm(cem):F2} — the bridge passage bottom)");

        float fSocketSlot = cem.LugRadiusMm + cem.SlotClearanceMm;
        bool bSane = oM.SolidVolumeMm3 > 0 && oM.TriangleCount > 0 && oM.BboxSizeMm.All(d => d > 0);
        bool bHollow = oM.HollowFraction is > 0.5;                          // a real shell, NOT a solid block (gotcha #9 inverted)
        bool bBell = oM.BellRiseMm is { } dB && dB >= cem.BellRiseMm - (2f * cem.VoxelSizeMm);
        bool bCavity = cem.CavityHeightMm >= 12f;                           // OUR working floor on the CEM dim — read the ⛔ ceilings above
        bool bMate = fSocketSlot >= cem.LugRadiusMm + 0.1f;                 // socket admits the Деталь-3 lug + clearance
        // The seal land is solid over the FULL circle of the rim face (branch (а): flat rim, no counter-groove, no slot
        // in the land). Two slabs on purpose: the whole land sees a missing boss or a counter-groove; only the outer
        // EDGE strip sees an entry slot biting 0.2 mm into the land (< 1 % of the whole, ~8 % of the strip).
        bool bLand = oM.SealLandSolidFraction is > 0.95 && oM.SealLandEdgeSolidFraction is > 0.95;
        // Vent + pocket, CEM-analytic: the shipped ring must fit its facet band and width, the hole must stay under the membrane's
        // active area, the pocket must stay under the volume the response-time ground was argued at, and the housing must stay
        // off the board envelope (duct outside the rim cavity, chamber inside it) and under the crown.
        bool bVent = oM.VentRingFits == true && cem.VentHoleDiameterMm <= Radome.VentActiveDiameterMm(cem);
        bool bPocket = oM.PocketVolumeMm3 is > 0 and <= Radome.PocketVolumeCeilingMm3
                       && cem.PocketOuterRadiusMm <= (Radome.RimCavityDiameterMm(cem) / 2f) - cem.SlotClearanceMm
                       && cem.PocketFloorOverRimMm > Radome.BossHeightMm(cem)
                       && Radome.PocketHousingTopZMm(cem) <= Radome.InnerTopZMm(cem)
                       && Radome.BridgePassageHeightMm(cem) > 0f && Radome.DuctCavityDepthMm(cem) > cem.VentRingHeightMm
                       && cem.PocketGasketGapMm >= 0f && cem.PocketGasketGapMm < Radome.PocketGasketGapCeilingMm(cem);

        if (!bHollow) Console.WriteLine($"  ⚠ hollow fraction {oM.HollowFraction:P0} ≤ 50 % — radome rendered solid (cavity subtract failed)");
        if (!bBell) Console.WriteLine($"  ⚠ bell rise {oM.BellRiseMm:F1} < {cem.BellRiseMm:F1} mm (01_04 §5.5 anti-overgrowth)");
        if (!bCavity) Console.WriteLine($"  ⚠ cavity height {cem.CavityHeightMm:F0} < 12 mm — OUR working floor, NOT the canon RF minimum (02_01 §5.3 asks ≥8); antenna↔Ti is cavityH − lockGrooveZ − t/2, see Assembly.RfClearanceMm");
        if (!bMate) Console.WriteLine($"  ⚠ socket slot {fSocketSlot:F1} < lug {cem.LugRadiusMm:F1} + clearance — bayonet mate-fit");
        if (!bLand) Console.WriteLine($"  ⚠ seal land only {oM.SealLandSolidFraction:P0} solid over the rim face (outer edge strip {oM.SealLandEdgeSolidFraction:P0}) — the flat rim is cut where the O-ring must be backed (a counter-groove, a missing boss, or an entry slot reaching the land; 02_02 §3.5)");
        if (!bVent) Console.WriteLine($"  ⚠ vent: ring OD {Radome.VentRingOdMm(cem):F1} vs seat band {oM.VentBandMm:F2} / facet {cem.VentFacetWidthMm:F1}, hole Ø{cem.VentHoleDiameterMm:F1} vs active Ø{Radome.VentActiveDiameterMm(cem):F1} — the seat does not hold the vent (02_01 §3.4)");
        if (!bPocket) Console.WriteLine($"  ⚠ pocket: {oM.PocketVolumeMm3:F0} mm³ (ceiling {Radome.PocketVolumeCeilingMm3:F0}) · chamber outer r {cem.PocketOuterRadiusMm:F2} vs rim cavity r {Radome.RimCavityDiameterMm(cem) / 2f:F2} · floor z {cem.PocketFloorOverRimMm:F2} vs boss {Radome.BossHeightMm(cem):F2} · housing top {Radome.PocketHousingTopZMm(cem):F2} vs inner top {Radome.InnerTopZMm(cem):F2} · passage {Radome.BridgePassageHeightMm(cem):F2} · duct depth {Radome.DuctCavityDepthMm(cem):F2} vs ring height {cem.VentRingHeightMm:F2} · gasket gap {cem.PocketGasketGapMm:F2} vs bridge passage bottom {Radome.PocketGasketGapCeilingMm(cem):F2}");

        bool bOk = bSane && bHollow && bBell && bCavity && bMate && bLand && bVent && bPocket;
        Console.WriteLine(bOk ? "VERIFY OK" : "VERIFY FAILED");
        return bOk ? 0 : 1;
    }

    // Assembly mate-audit (Деталь 3↔4, 02_02 §4): an AUDIT table, NOT a part pass/fail. The bayonet-Z / RF
    // / radial mismatches are the real un-reconciled Z-stack of the pre-Б2 capsule end (frozen since Б2 — they drive
    // no leg), surfaced as ⚠ + asserted by the pure xUnit suite — so the exit-code gates ONLY that the merge rendered
    // (catches a broken transform / Bool), keeping CI green.
    private static int ReportAssembly(AnchorAssemblyCem cem, AssemblyVoxels av)
    {
        ReportResolution(Resolution.Features(cem, cem.VoxelSizeMm));
        GeometryMetrics oM = Validation.MeasureAssembly(cem, av);

        Directory.CreateDirectory("out");
        string strPath = Path.Combine("out", $"{cem.Name}.metrics.json");
        Validation.WriteJson(oM, strPath);

        Console.WriteLine($"metrics → {strPath}  (mate strategy: {cem.MateStrategy})");
        Console.WriteLine(
            $"  volume={oM.SolidVolumeMm3:F1} mm^3  " +
            $"bbox={oM.BboxSizeMm[0]:F1}×{oM.BboxSizeMm[1]:F1}×{oM.BboxSizeMm[2]:F1} mm  tris={oM.TriangleCount}");
        Console.WriteLine(
            $"  bayonet-Z mismatch={oM.BayonetZMismatchMm:F2} mm · radial gap={oM.MateRadialGapMm:F2} mm · " +
            $"RF clearance={oM.RfClearanceMm:F1} mm · interference={oM.MateInterferenceMm3:F0} mm³ · lug Ø{oM.LugTipDiameterMm:F0}");

        // Render sanity — the ONLY exit-gate: a broken transform / Bool yields an empty or degenerate merge.
        bool bSane = oM.SolidVolumeMm3 > 0 && oM.TriangleCount > 0 && oM.BboxSizeMm.All(d => d > 0);

        // Mate findings (INFORMATIONAL — frozen since Б2, they drive no leg; do NOT fail the audit). MATE-Ø is gated on the
        // RENDERED interference (the candidate's actual state), not the analytic gap (the baseline reason):
        // asis/inboard still foul — the un-reconciled bayonet Z seats the rim 5.0 mm below the flange face, so
        // the flange disc sits inside the dome, and since the rim boss (applied 2026-09-14) the disc meets the boss
        // annulus too (rim cavity Ø20.37 since the root, 2026-09-30). That foul belongs to the un-reconciled Z (frozen since Б2), not to the
        // boss: with the rim ON the face the disc is under the rim, never inside it. skirt (withdrawn) opens
        // cavity + L-slots the lugs → ~0.
        if (oM.MateInterferenceMm3 is > 5.0)
            Console.WriteLine($"  ⚠ MATE-Ø: parts foul ({oM.MateInterferenceMm3:F0} mm³ overlap) — Ø{cem.Flange.FlangeDiameterMm:F1} disc inside the dome (rim cavity Ø{Radome.RimCavityDiameterMm(cem.Radome):F2} under the boss, Ø{cem.Radome.DomeDiameterMm - (2f * cem.Radome.WallThicknessMm):F1} above it) because the bayonet Z seats the rim {oM.BayonetZMismatchMm:F1} mm below the flange face, and/or Ø{oM.LugTipDiameterMm:F1} lugs (inboard clamps only the lugs; Z is frozen since Б2 — the radome's mount, 00_07 DOC-T.131)");
        if (oM.RfClearanceMm is { } dRf && dRf < cem.RfClearanceMinMm)
            Console.WriteLine($"  ⚠ RF: antenna↔Ti {dRf:F1} < {cem.RfClearanceMinMm:F0} mm (OUR floor, not canon's — 02_01 §5.3 asks ≥8, HFSS below 10, acceptance is a mock-up's call) at the bayonet datum — Z-stack pulls the cavity onto the flange");
        if (oM.BayonetZMismatchMm is { } dBz && dBz > 2f * cem.VoxelSizeMm)
            Console.WriteLine($"  ⚠ bayonet-Z: rim lands {dBz:F2} mm off the O-ring target — Деталь3 lug-Z ↔ Деталь4 lock-groove-Z un-reconciled — the ratified raised collar (02_02 §4.4) left with the flange in Б2 and will not be built");

        Console.WriteLine(bSane
            ? "AUDIT OK — assembly rendered; frozen since Б2 — the mate findings above drive no leg (the radome's mount: 00_07 DOC-T.131)"
            : "AUDIT FAILED — merge did not render (broken transform / Bool)");
        return bSane ? 0 : 1;
    }

    // Zone-2 sleeve verify (Деталь 2, 01_01 §1): hollow-tube gates — hollow (a real tube, not a solid
    // rod), OD = bore + 2·wall (the Ø15 wound, frozen), bore Ø11 (= Zone-1 shaft), length 50 (thermal
    // break §4.1). A simple part → ordinary pass/fail (unlike the audit-table assembly/stack).
    private static int ReportSleeve(Zone2SleeveCem cem, Voxels voxSleeve)
    {
        ReportResolution(Resolution.Features(cem, cem.VoxelSizeMm));
        GeometryMetrics oM = Validation.MeasureSleeve(cem, voxSleeve);

        Directory.CreateDirectory("out");
        string strPath = Path.Combine("out", $"{cem.Name}.metrics.json");
        Validation.WriteJson(oM, strPath);

        float fOd = cem.BoreDiameterMm + (2f * cem.WallThicknessMm);
        double dMaxXY = Math.Max(oM.BboxSizeMm[0], oM.BboxSizeMm[1]);
        Console.WriteLine($"metrics → {strPath}");
        Console.WriteLine(
            $"  volume={oM.SolidVolumeMm3:F1} mm^3  " +
            $"bbox={oM.BboxSizeMm[0]:F1}×{oM.BboxSizeMm[1]:F1}×{oM.BboxSizeMm[2]:F1} mm  tris={oM.TriangleCount}");
        Console.WriteLine(
            $"  bore Ø{cem.BoreDiameterMm:F0} · wall {cem.WallThicknessMm:F1} · OD Ø{fOd:F0} (wound) · " +
            $"len {cem.LengthMm:F0} · hollow={oM.HollowFraction:P0}");

        bool bSane = oM.SolidVolumeMm3 > 0 && oM.TriangleCount > 0 && oM.BboxSizeMm.All(d => d > 0);
        bool bHollow = oM.HollowFraction is > 0.3;                              // a real tube, not a solid rod
        bool bOd = Math.Abs(dMaxXY - fOd) <= 3f * cem.VoxelSizeMm;              // OD = wound Ø15 (frozen 01_01 §1)
        bool bLen = Math.Abs(oM.BboxSizeMm[2] - cem.LengthMm) <= 3f * cem.VoxelSizeMm;

        if (!bHollow) Console.WriteLine($"  ⚠ hollow {oM.HollowFraction:P0} ≤ 30 % — sleeve rendered solid (bore subtract failed)");
        if (!bOd) Console.WriteLine($"  ⚠ OD {dMaxXY:F1} ≠ wound Ø{fOd:F0} (bore + 2·wall, frozen 01_01 §1)");
        if (!bLen) Console.WriteLine($"  ⚠ length {oM.BboxSizeMm[2]:F1} ≠ {cem.LengthMm:F0} mm (thermal break §4.1)");

        bool bOk = bSane && bHollow && bOd && bLen;
        Console.WriteLine(bOk ? "VERIFY OK" : "VERIFY FAILED");
        return bOk ? 0 : 1;
    }

    private static int Export(Voxels vox, string strName)
    {
        _ = ExportMesh(vox, strName);
        return 0;
    }

    // Writes out/<name>.stl and hands back the mesh it wrote, so a caller measures the very triangles on disk.
    private static Mesh ExportMesh(Voxels vox, string strName)
    {
        Directory.CreateDirectory("out");
        string strPath = Path.Combine("out", $"{strName}.stl");
        Mesh msh = vox.mshAsMesh();
        msh.SaveToStlFile(strPath);
        Console.WriteLine($"wrote {strPath}");
        return msh;
    }

    private static int Help()
    {
        Console.WriteLine(
            "silkencad — SilkenNet Code-as-CAD (PicoGK)\n" +
            "  smoke             foundation self-test (no output file)\n" +
            "  build <cem.json>  generate an STL from a CEM manifest (ti_coin | mechanical_lock | cathode_flange | radome | zone2_sleeve | anchor_assembly)\n" +
            "  build <cem.json> --parts   anchor_assembly: also one STL per body → out/<name>.<part>.stl, all in the assembly frame\n" +
            "  verify <cem.json> measure metrics → out/<name>.metrics.json (exit 0/1)\n" +
            "  draw <cem.json>   CEM-native engineering drawing → out/<name>.drawing.svg + .dxf (ti_coin | cathode_flange | mechanical_lock | zone2_sleeve)\n" +
            "  build-record <cem.json>...  one batch's build-record JSON → stdout (commit + manifest sha256 + golden metrics; vendor fields EMPTY, filled from the order)\n" +
            "  render <cem.json> PicoGK native-viewer screenshot → out/*.tga (needs a display)\n" +
            "  section <cem.json>  the same as a −X cutaway\n" +
            "  probe <voxel-mm>  falsifiable probes of PicoGK-kernel assumptions, not of our geometry");
        return 0;
    }

    // Resolution adequacy at the moment of generation (Resolution.cs, 00_07 HW.51). ⛔ It does NOT
    // gate `verify`: the HARD carrier is `ResolutionTests`, which runs on EVERY manifest in CI with no
    // display, whereas `verify` sees one part at a time and needs a render host. What the line buys is
    // the operator standing at the part — the reader `verify` has and the suite does not. One home for
    // the arithmetic, two readers; the exemption list lives with the gate, so a known row prints here
    // too rather than being silently filtered by a second copy of the policy.
    private static void ReportResolution(IReadOnlyList<Resolution.Feature> aFeatures)
    {
        foreach (Resolution.Feature f in aFeatures.Where(f => !f.Represented))
            Console.WriteLine($"  ⚠ {f.Path} spans {f.Voxels:F2} voxels ({f.ValueMm:F3} mm at voxel {f.VoxelMm:F2}) — " +
                              "below 2 the grid can drop it entirely and every metric describes a part without it");
        foreach (Resolution.Feature f in aFeatures.Where(f => f.Represented && !f.VolumeHonest))
            Console.WriteLine($"  ℹ {f.Path} spans {f.Voxels:F2} voxels — present but its measured VOLUME is coarse");
    }

    private static string? ArgStr(string[] args, string strFlag, string? strDefault)
    {
        int i = Array.IndexOf(args, strFlag);
        return i >= 0 && i + 1 < args.Length ? args[i + 1] : strDefault;
    }

    private static int ArgInt(string[] args, string strFlag, int nDefault)
        => int.TryParse(ArgStr(args, strFlag, null), out int n) ? n : nDefault;

    private static float ArgFloat(string[] args, string strFlag, float fDefault)
        => float.TryParse(ArgStr(args, strFlag, null), System.Globalization.CultureInfo.InvariantCulture, out float f)
            ? f : fDefault;

    private static int Fail(string strMsg)
    {
        Console.Error.WriteLine(strMsg);
        return 2;
    }

}
