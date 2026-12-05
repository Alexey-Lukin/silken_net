// SPDX-License-Identifier: AGPL-3.0-or-later
namespace SilkenCad.Tests;

// Every shipped manifest must ask for a grid its own features fit on (Resolution.cs, 00_07 HW.51).
// Pure arithmetic over the parsed record tree — no render, no display.
public class ResolutionTests
{
    // 🔴 The exemption list is the honest half of this gate, and it is NAMED rather than numeric on
    // purpose: a threshold tuned until the tree is green stops being a measurement. Each row is a
    // feature MEASURED as under-resolved, with the reason it stays that way. A new under-resolved
    // feature is not on this list, so it reds — and a row that stops being under-resolved reds too
    // (see the dead-exemption pin below), because an exemption nobody re-measures is a graveyard.
    //
    // ⚠️ DECLARED CEILING of the exemptions on the AUDIT MODELS. `anchor_assembly*` are instruments,
    // not parts: their coarse grid is a deliberate speed choice, and the quantities they exist to produce
    // (bayonet-Z mismatch, MATE-Ø, RF clearance) do not read any of the features below. What is NOT built here is
    // the narrower check that would earn those rows honestly — "is every feature the audit MEASURES
    // adequately resolved" — so these rows rest on a reading of the code, not on a gate (founder verdict
    // 2026-09-17: not built, because nothing consumes it — basis and price in 01_02 §6).
    private static readonly Dictionary<string, string> Exempt = new()
    {
        // Carried geometry on the audit models: rendered because the part record owns it, not because
        // the audit reads it. Each is above one voxel, so it exists in the grid and is merely coarse.
        ["anchor_assembly.json:flange.barb_height_mm"] = "axial retention, not a capsule-end mate measurand",
        ["anchor_assembly.inboard.json:flange.barb_height_mm"] = "axial retention, not a capsule-end mate measurand",
        ["anchor_assembly.skirt.json:flange.barb_height_mm"] = "axial retention, not a capsule-end mate measurand",
        // The rim boss (00_07 HW.33, applied 2026-09-14) DECLARES the socket skin — `wall − slot radius` = 0.2 mm, the
        // pocket's outer wall that always stood there undeclared: exactly two voxels on the radome's own grid, under
        // it on both audit grids. The mates read the lift and the interference volume, never the skin.
        ["anchor_assembly.json:radome.rim_boss_socket_skin"] = "socket pocket skin 0.2 mm, not a capsule-end mate measurand",
        ["anchor_assembly.inboard.json:radome.rim_boss_socket_skin"] = "socket pocket skin 0.2 mm, not a capsule-end mate measurand",
        ["anchor_assembly.skirt.json:radome.rim_boss_socket_skin"] = "socket pocket skin 0.2 mm, not a capsule-end mate measurand",
    };

    // The anode SKUs are frozen DATA for the in-silico models that read them (`58` · `77`): no generator builds them
    // since Б2, so nothing is sampled at a voxel — kept off this roster by name, not skipped by a filter elsewhere.
    public static TheoryData<string> ShippedManifests()
    {
        var data = new TheoryData<string>();
        foreach (string strPath in Cem.ManifestFiles(CemFixtures.Dir(), "*.json"))
            if (!Path.GetFileName(strPath).StartsWith("anchor_zone1.", StringComparison.Ordinal))
                data.Add(Path.GetFileName(strPath));
        return data;
    }

    [Theory]
    [MemberData(nameof(ShippedManifests))]
    public void Every_Declared_Feature_Fits_On_Its_Own_Grid(string strFile)
    {
        IReadOnlyList<Resolution.Feature> aFeatures = FeaturesOf(strFile);
        var aTooThin = aFeatures
            .Where(f => !f.Represented && !Exempt.ContainsKey($"{strFile}:{f.Path}"))
            .ToList();

        Assert.True(aTooThin.Count == 0,
            $"{strFile}: {aTooThin.Count} feature(s) below {Resolution.RepresentedVoxels} voxels — at that size " +
            "the grid can drop the feature entirely and every downstream metric reads a part that does not " +
            "have it:\n  " + string.Join("\n  ", aTooThin.Select(f => f.ToString())));
    }

    // A manifest that declares NO feature is a parser failure wearing a green coat: the composite
    // records inherit ~30 defaults, so an empty list means the record tree was not walked.
    [Theory]
    [MemberData(nameof(ShippedManifests))]
    public void Every_Manifest_Yields_At_Least_One_Feature(string strFile)
    {
        Assert.True(FeaturesOf(strFile).Count > 0,
            $"{strFile} produced no measurable feature — the record tree was not walked, so the check above " +
            "is green over an empty set");
    }

    // 🔑 The exemption list must stay a LIVE measurement, not a graveyard: once a feature is resolved
    // — a coarser grid refined, a dimension grown, a manifest retired — its exemption stops describing
    // anything and silently widens the gate for whatever lands at that address next. So every row must
    // still name a feature that is genuinely under-resolved today.
    [Fact]
    public void No_Exemption_Outlives_The_Finding_That_Bought_It()
    {
        var aDead = new List<string>();
        foreach (string strKey in Exempt.Keys)
        {
            string[] aParts = strKey.Split(':', 2);
            bool bStillThin = File.Exists(Path.Combine(CemFixtures.Dir(), aParts[0]))
                && FeaturesOf(aParts[0]).Any(f => f.Path == aParts[1] && !f.Represented);
            if (!bStillThin) aDead.Add(strKey);
        }

        Assert.True(aDead.Count == 0,
            "exemption(s) no longer describing an under-resolved feature — delete the row rather than " +
            "leave it widening the gate for the next thing at that address:\n  " + string.Join("\n  ", aDead));
    }

    private static IReadOnlyList<Resolution.Feature> FeaturesOf(string strFile)
    {
        string strJson = File.ReadAllText(Path.Combine(CemFixtures.Dir(), strFile));
        return Cem.Kind(strJson) switch
        {
            "ti_coin" => Feat<TiCoinCem>(strJson, (c, v) => Resolution.Features(c, v), c => c.VoxelSizeMm),
            "mechanical_lock" => Feat<MechanicalLockCem>(strJson, (c, v) => Resolution.Features(c, v), c => c.VoxelSizeMm),
            "cathode_flange" => Feat<CathodeFlangeCem>(strJson, (c, v) => Resolution.Features(c, v), c => c.VoxelSizeMm),
            "radome" => Feat<RadomeCem>(strJson, (c, v) => Resolution.Features(c, v), c => c.VoxelSizeMm),
            "zone2_sleeve" => Feat<Zone2SleeveCem>(strJson, (c, v) => Resolution.Features(c, v), c => c.VoxelSizeMm),
            "anchor_assembly" => Feat<AnchorAssemblyCem>(strJson, (c, v) => Resolution.Features(c, v), c => c.VoxelSizeMm),
            var strKind => throw new Xunit.Sdk.XunitException(
                $"{strFile} is kind '{strKind}', which this gate does not know — a new kind must be taught here, " +
                "never skipped, or it ships unmeasured"),
        };
    }

    private static IReadOnlyList<Resolution.Feature> Feat<T>(
        string strJson, Func<T, double, IReadOnlyList<Resolution.Feature>> fn, Func<T, float> fnVoxel)
    {
        T cem = Cem.Parse<T>(strJson);
        return fn(cem, fnVoxel(cem));
    }
}
