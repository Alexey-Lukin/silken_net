// SPDX-License-Identifier: AGPL-3.0-or-later
using System.Security.Cryptography;
using System.Text.Json;

namespace SilkenCad.Tests;

// Build-record of one batch (BuildRecord.cs, 00_07 HW.51). Pure-managed — runs in the Linux `logic` job.
// Every assert reads the SERIALIZED record, because the JSON is the contract a reader meets decades on.
// ⛔ Declared ceilings: these pins judge the MODEL half as generated — nothing here can judge a FILLED record;
// `golden_metrics` is pinned to the committed baseline, never to a re-measurement; and the CLI wiring of
// `CAD_REV` into the verb is not pinned (CAD_REV is process-global and `Program.Draw` reads it in parallel tests).
public class BuildRecordTests
{
    private static JsonElement RecordOf(string? strCommit, params string[] aPaths)
    {
        using JsonDocument oDoc = JsonDocument.Parse(BuildRecord.ToJson(BuildRecord.Create(aPaths, strCommit)));
        return oDoc.RootElement.Clone();
    }

    private static JsonElement OnlyPart(JsonElement oRecord) => oRecord.GetProperty("parts").EnumerateArray().Single();

    private static string[] Keys(JsonElement e) => [.. e.EnumerateObject().Select(p => p.Name)];

    // Independent oracle — what `sha256sum` prints — never the helper under test.
    private static string Sha256Of(string strPath) => Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(strPath)));

    private static string CemPath(string strFile) => Path.Combine(CemFixtures.Dir(), strFile);

    public static TheoryData<string> ShippedManifests()
    {
        var data = new TheoryData<string>();
        foreach (string p in Cem.ManifestFiles(CemFixtures.Dir(), "*.json"))
            data.Add(Path.GetFileName(p));
        return data;
    }

    // 🔴 A change here is a SCHEMA change: bump `BuildRecord.Schema` in the same commit — a record already filled
    // by hand keeps the version it was cut with, and its reader must know which keys to expect.
    [Fact]
    public void The_Schema_Is_Pinned_Key_By_Key()
    {
        JsonElement r = RecordOf(null, CemPath("anchor_zone1.pine.json"));
        Assert.Equal("silkennet.build_record/2", r.GetProperty("schema").GetString());
        Assert.Equal(new[] { "schema", "_note", "generator", "parts", "vendor" }, Keys(r));
        Assert.Equal(new[] { "git_commit", "picogk_version", "absent_because" }, Keys(r.GetProperty("generator")));
        Assert.Equal(new[] { "manifest", "kind", "name", "cem_sha256", "voxel_size_mm", "golden_metrics", "absent_because" },
                     Keys(OnlyPart(r)));
        JsonElement vendor = r.GetProperty("vendor");
        Assert.Equal(new[] { "_filled_from", "vendor_name", "batch_number", "parts" }, Keys(vendor));
        JsonElement vendorPart = vendor.GetProperty("parts").EnumerateArray().Single();
        Assert.Equal(new[] { "manifest", "builds" }, Keys(vendorPart));
        Assert.Equal(new[] { "coupon_serials", "build_number", "build_date", "powder_lot", "material_certificate" },
                     Keys(vendorPart.GetProperty("builds").EnumerateArray().Single()));
    }

    // /2: one batch of coupons spans several alloys, hence several powder lots, and the vendor lists them PER MANIFEST.
    // The entry's `manifest` is the one machine-written value in the vendor half — it must follow the model half, in
    // order, or a hand-filled lot lands on the wrong alloy.
    [Fact]
    public void The_Vendor_Half_Lists_One_Part_Per_Manifest_In_The_Model_Order()
    {
        JsonElement r = RecordOf(null, CemPath("ti_coin.json"), CemPath("anchor_zone1.pine.json"));
        string?[] model = [.. r.GetProperty("parts").EnumerateArray().Select(p => p.GetProperty("manifest").GetString())];
        string?[] vendor = [.. r.GetProperty("vendor").GetProperty("parts").EnumerateArray()
                              .Select(p => p.GetProperty("manifest").GetString())];
        Assert.Equal(new[] { "cem/ti_coin.json", "cem/anchor_zone1.pine.json" }, model);
        Assert.Equal(model, vendor);
        // every part, not only the first: one generated build entry each, and nothing in it filled
        Assert.All(r.GetProperty("vendor").GetProperty("parts").EnumerateArray(), p =>
            Assert.All(p.GetProperty("builds").EnumerateArray().Single().EnumerateObject(),
                       f => Assert.Equal(JsonValueKind.Null, f.Value.ValueKind)));
    }

    // The record and the sheet share ONE hashing helper, so comparing them alone would stay green if that helper
    // went wrong for both — hence the independent oracle first, then the sheet `Program.Draw` actually writes.
    [Theory]
    [MemberData(nameof(ShippedManifests))]
    public void Every_Part_Names_The_Sha256_Its_Sheet_Prints_And_Sha256sum_Would(string strFile)
    {
        string strCem = CemPath(strFile);
        string strSha = OnlyPart(RecordOf(null, strCem)).GetProperty("cem_sha256").GetString()!;
        Assert.Equal(Sha256Of(strCem), strSha);

        string strOut = Path.Combine(Path.GetTempPath(), $"br_sha_{Guid.NewGuid():N}");
        try
        {
            if (Program.Draw(strCem, strOut) != 0)
                return;   // a kind `draw` refuses has no sheet to agree with — DrawingTests names each refusal
            string dxf = File.ReadAllText(Directory.GetFiles(strOut, "*.drawing.dxf").Single());
            Assert.Contains("CEM SHA-256 (sha256sum of the SSOT manifest file): " + strSha, dxf);
        }
        finally { if (Directory.Exists(strOut)) Directory.Delete(strOut, recursive: true); }
    }

    // No shipped manifest carries a BOM, so the pin above cannot tell a BYTES hash from a hash of the decoded text —
    // and the decode strips the BOM. A vendor checks the file with `sha256sum`, i.e. the bytes.
    [Fact]
    public void A_Bom_Manifest_Is_Hashed_By_Its_Bytes_Not_Its_Text()
    {
        string strDir = Directory.CreateTempSubdirectory("br_bom_").FullName;
        try
        {
            string strBom = Path.Combine(strDir, "ti_coin.json");
            File.WriteAllBytes(strBom, [0xEF, 0xBB, 0xBF, .. File.ReadAllBytes(CemPath("ti_coin.json"))]);
            Assert.Equal(Sha256Of(strBom), OnlyPart(RecordOf(null, strBom)).GetProperty("cem_sha256").GetString());
        }
        finally { Directory.Delete(strDir, recursive: true); }
    }

    [Theory]
    [MemberData(nameof(ShippedManifests))]
    public void Golden_Metrics_Are_The_Committed_Baseline_Verbatim_Or_A_Named_Absence(string strFile)
    {
        string strCem = CemPath(strFile);
        JsonElement part = OnlyPart(RecordOf(null, strCem));
        JsonElement metrics = part.GetProperty("golden_metrics");
        string strGolden = Path.ChangeExtension(strCem, null) + ".golden.json";
        string strRef = "cem/" + Path.GetFileName(strGolden);

        if (!File.Exists(strGolden))
        {
            Assert.Equal(JsonValueKind.Null, metrics.ValueKind);
            Assert.Contains(strRef, part.GetProperty("absent_because").GetProperty("golden_metrics").GetString());
            return;
        }
        Assert.Equal(JsonValueKind.Object, metrics.ValueKind);
        Assert.Equal(strRef, metrics.GetProperty("baseline").GetString());
        using JsonDocument oGolden = JsonDocument.Parse(File.ReadAllText(strGolden));
        foreach (JsonProperty p in oGolden.RootElement.EnumerateObject().Where(p => !p.Name.StartsWith('_')))
            Assert.Equal(p.Value.GetRawText(), metrics.GetProperty(p.Name).GetRawText());   // digit for digit
    }

    // Golden.cs: a baseline does not cross grids. A manifest re-voxelled after its baseline was measured must not
    // hand its batch the numbers of another model.
    [Fact]
    public void A_Baseline_Measured_On_Another_Grid_Is_Not_Carried()
    {
        string strDir = Directory.CreateTempSubdirectory("br_grid_").FullName;
        try
        {
            // No shipped manifest carries a baseline since the anode SKUs' goldens left with their generator (Б2),
            // so the baseline is written here, at the manifest's own grid, and the manifest is then re-voxelled.
            string strSrc = CemPath("ti_coin.json");
            string strText = File.ReadAllText(strSrc);
            const string Old = "\"voxel_size_mm\": 0.1,";
            Assert.Equal(2, strText.Split(Old).Length);   // a TEXT edit with a uniqueness assert (picogk gotcha #19)
            string strCem = Path.Combine(strDir, "ti_coin.json");
            File.WriteAllText(strCem, strText.Replace(Old, "\"voxel_size_mm\": 0.05,"));
            File.WriteAllText(Path.Combine(strDir, "ti_coin.golden.json"), "{ \"voxel_size_mm\": 0.1, \"porosity\": 0.0 }\n");

            JsonElement part = OnlyPart(RecordOf(null, strCem));
            Assert.Equal(JsonValueKind.Null, part.GetProperty("golden_metrics").ValueKind);
            Assert.Contains("does not cross grids", part.GetProperty("absent_because").GetProperty("golden_metrics").GetString());
        }
        finally { Directory.Delete(strDir, recursive: true); }
    }

    // The COPY branch of the same rule. Since Б2 no shipped manifest carries a baseline, so the theory above walks only
    // the absence branch; this fixture is the one witness that a same-grid baseline reaches the record digit for digit
    // (raw number text — `0.10` stays `0.10`, a long mantissa is not re-formatted) and that `_`-prefixed fields stay out.
    [Fact]
    public void A_Baseline_On_The_Same_Grid_Is_Carried_Verbatim()
    {
        string strDir = Directory.CreateTempSubdirectory("br_same_").FullName;
        try
        {
            string strCem = Path.Combine(strDir, "ti_coin.json");
            File.Copy(CemPath("ti_coin.json"), strCem);
            File.WriteAllText(Path.Combine(strDir, "ti_coin.golden.json"),
                "{ \"_note\": \"not a metric\", \"voxel_size_mm\": 0.10, \"porosity\": 0.123456789012345678, \"triangles\": 4200 }\n");

            JsonElement metrics = OnlyPart(RecordOf(null, strCem)).GetProperty("golden_metrics");
            Assert.Equal(JsonValueKind.Object, metrics.ValueKind);
            Assert.Equal("cem/ti_coin.golden.json", metrics.GetProperty("baseline").GetString());
            Assert.Equal("0.10", metrics.GetProperty("voxel_size_mm").GetRawText());
            Assert.Equal("0.123456789012345678", metrics.GetProperty("porosity").GetRawText());
            Assert.Equal("4200", metrics.GetProperty("triangles").GetRawText());
            Assert.False(metrics.TryGetProperty("_note", out _));
        }
        finally { Directory.Delete(strDir, recursive: true); }
    }

    // Loud absence in the model half, both directions: a null with no reason is a silent absence, and a reason
    // beside a value is a stale one. The shipped assemblies declare no `voxel_size_mm`, so this is not vacuous.
    [Theory]
    [MemberData(nameof(ShippedManifests))]
    public void Every_Null_In_The_Model_Half_Names_Its_Reason(string strFile)
    {
        foreach (string? strCommit in new[] { null, "0123abc" })
        {
            JsonElement r = RecordOf(strCommit, CemPath(strFile));
            Assert.Equal(strCommit, r.GetProperty("generator").GetProperty("git_commit").GetString());
            AssertEveryNullIsExplained(r.GetProperty("generator"));
            AssertEveryNullIsExplained(OnlyPart(r));
        }
    }

    private static void AssertEveryNullIsExplained(JsonElement side)
    {
        Dictionary<string, string?> reasons = side.GetProperty("absent_because").EnumerateObject()
                                                  .ToDictionary(p => p.Name, p => p.Value.GetString());
        foreach (JsonProperty p in side.EnumerateObject().Where(p => p.Name != "absent_because"))
        {
            if (p.Value.ValueKind == JsonValueKind.Null)
                Assert.False(string.IsNullOrWhiteSpace(reasons.GetValueOrDefault(p.Name)), $"`{p.Name}` is null with no reason");
            else
                Assert.False(reasons.ContainsKey(p.Name), $"`{p.Name}` carries a value AND an absence reason");
        }
        Assert.All(reasons.Keys, k => Assert.True(side.TryGetProperty(k, out _), $"a reason for `{k}`, which is no field"));
    }

    // picogk gotcha #11: a guessed batch number is a fabricated trace. Only the order fills this half.
    [Fact]
    public void The_Vendor_Half_Is_Generated_Empty_And_Says_Who_Fills_It()
    {
        JsonElement vendor = RecordOf("0123abc", CemPath("ti_coin.json")).GetProperty("vendor");
        Assert.Contains("THE ORDER", vendor.GetProperty("_filled_from").GetString());
        Assert.All(vendor.EnumerateObject().Where(p => p.Name is not ("_filled_from" or "parts")),
                   p => Assert.True(p.Value.ValueKind == JsonValueKind.Null,
                                    $"vendor.{p.Name} is generated as {p.Value.GetRawText()} — only the order may fill it"));
        JsonElement build = vendor.GetProperty("parts").EnumerateArray().Single().GetProperty("builds").EnumerateArray().Single();
        Assert.All(build.EnumerateObject(),
                   p => Assert.True(p.Value.ValueKind == JsonValueKind.Null,
                                    $"vendor.parts[].builds[].{p.Name} is generated as {p.Value.GetRawText()} — only the order may fill it"));
    }
}
