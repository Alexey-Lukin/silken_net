// SPDX-License-Identifier: AGPL-3.0-or-later
namespace SilkenCad;

// Where a manifest's committed regression baseline lives (`<manifest>.golden.json`), and the one rule that decides
// whether a baseline still describes the model: «a baseline does not cross grids» — it is VOXEL- and PLATFORM-specific,
// so a baseline measured at another voxel is never carried. Its reader is `BuildRecord` (00_07 HW.51), which copies a
// baseline into a batch record only when it was measured on the grid the manifest builds at. A baseline pins REGRESSION,
// never correctness. ⚠️ No shipped manifest carries one today: the anode SKUs' baselines and the `verify` writer that
// produced them left with the anode generator (⚖️ Б2, 01_03 §4) — a new baseline is a reviewed diff, never a side effect.
internal static class Golden
{
    // Internal: `BuildRecord` finds a manifest's baseline through THIS rule, never a copy of it.
    internal static string Path(string strCem) =>
        System.IO.Path.ChangeExtension(strCem, null) + ".golden.json";

    // «A baseline does not cross grids» — the one home of the rule.
    internal static bool SameGrid(double dBaselineVoxelMm, double dVoxelMm) => Math.Abs(dBaselineVoxelMm - dVoxelMm) <= 1e-6;
}
