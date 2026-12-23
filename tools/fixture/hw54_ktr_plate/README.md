# HW.54 — two laser-cut parts: the plate of the KTR home stand and the frame on the tree

One 6 mm steel sheet holds three bodies in line for `[bench:ktr-home]`: the sensor (KTR-10, in its own brackets), the micrometer head and the indicator (both in catalogue shaft supports, SK). In step 5 the TOMST stands in the sensor's place, on a screw through its own mounting hole — the way it sits on the tree. Procedure, limits and the verdict behind the plate (⚖️ 2026-12-23) — [`ktr_home_stand_sheet`](../../../docs/protocols/hardware/ktr_home_stand_sheet.md) §2; state — [`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) HW.54.

⏳ As of 2026-12-23: files only — nothing cut, nothing bought, nothing measured on our own parts.

| File | Role |
|---|---|
| `build_plate.py` | the source: every dimension with where it was read, every unmeasured one as a range (AGPL-3.0-or-later) |
| `fab/hw54_ktr_plate_6mm.dxf` | what the shop cuts: the plate, two feet, six identical shims |
| `assembly.svg` | front view of the assembled stand, sensor and TOMST phases |
| `build_frame.py` · `fab/hw54_tree_frame_4mm.dxf` · `frame.svg` | the frame that carries the sensor on the tree (⚖️ 2026-12-23): AISI 304, 4 mm, the plate and two clamp straps. How it is assembled and mounted — [`pilot_frame_sheet`](../../../docs/protocols/hardware/pilot_frame_sheet.md) §2 · §4 |

The design outputs are hardware design under **CERN-OHL-S-2.0** by the zone map in [`/NOTICE`](../../../NOTICE).

```bash
python3 build_plate.py --check                                # must exit 0 before anything is cut
python3 build_plate.py --set axis_h=10.8 pitch=28 stem_d=10   # measured numbers in, assembly recipe out
```

## Measure before ordering

Slots, the body sliding in its brackets and stacks of shims absorb the differences between the drawings of three sellers of the same sensor class, so a measured number normally changes the **recipe**, not the file. The ranges are other people's drawings, though, not our parts — run `--set` with these first, and order only if it prints a recipe:

| Measure | Name | What it can break |
|---|---|---|
| smooth stem of the micrometer head: diameter, length | `stem_d`, `stem_len` | another diameter — another support (SK10 · SK12 · SK13 share the holes); shorter than 14 mm — nothing to clamp, the layout goes back to the machine |
| sensor: body length, nose → tip with the rod fully out | `body_l`, `reach` | whether the indicator and the head reach |
| does the tip unscrew; where a 4 mm flag can sit, from the tip | `flag_back` | beyond 18 mm the indicator needs an M2.5 plunger extension |
| brackets: are they in the box; hole pitch; rod axis above their base | `pitch`, `axis_h` | no brackets — back to the machine, a shim cannot replace them (it would press on the cable boss) |
| indicator: is its stem nearer the back than the screen | — | the drawing gives 7.7 mm without naming the side; the maker's photos show the stem leaving the rear half. If it is the screen side, the plate is wrong |

## What to tell the shop

1. **R12 DXF, 1 unit = 1 mm**, layer `CUT`, closed contours only. The sheet is 280 × 164 mm; mild steel 6 mm.
2. **Ask for the real thickness of the sheet.** The feet lap into notches drawn for 6 mm plus 0.8; above 6.4 mm they will not go on.
3. **Deburr both sides.** Dross under a support tilts it.
4. No bends, no threads, no countersinks. Every slot is 6 mm wide — as wide as the sheet is thick.
5. The tree frame is a second file in another sheet: **AISI 304, 4 mm**, smallest hole 4.5 mm; its 5 mm groove, open at one edge, stays clean — a 6 mm rod is clamped into it.

## What else to buy

Shaft supports SK8, SK10 (or the one `--set` names) and SK6, one each; two steel angle brackets; screws of the lengths the recipe prints (M4 for the sensor's brackets, M5 for the rest) with nuts, large washers and 1 mm washers for the stacks; a short piece of M6 threaded rod with two nuts; steel strip 20 × 4 mm for the two flags — drilled, not lasered. No prices checked.

## Assembling it

1. Feet into the notches, an angle bracket on the inner side of each (the slots take a hole 13–22 mm from the corner).
2. Sensor first: its lower bracket screws end up under the indicator. Large washers over the slots.
3. Set the sensor's side and then the indicator's flat parallel to the plate's long edges, by caliper at both ends — loose screws alone allow more than the 3.3° the sheet tolerates.
4. Micrometer head, then the flag, then the indicator. The screen reads sideways.
5. TOMST goes on a piece of M6 threaded rod clamped in SK6, not on its own screw: past the nuts that one is a thinner shank and a wood thread. The indicator stays where it was; its flag is a second one, taped to the face of the probe's disc.

⚠️ The sensor's rod travels 13 mm, the indicator 13 with 0.6 already spent. Stop at 12 mm from the first touch, or the certified instrument takes the push.
