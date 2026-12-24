# HW.54 — two laser-cut parts: the plate of the KTR home stand and the frame on the tree

One 6 mm steel sheet holds three bodies in line for `[bench:ktr-home]`: the sensor (KTR-10, in its own brackets), the micrometer head (through a laser-cut cheek, on its own nut) and the indicator (in a catalogue shaft support, SK8). In step 5 the TOMST stands in the sensor's place, on a screw through its own mounting hole — the way it sits on the tree. Procedure, limits and the verdict behind the plate (⚖️ 2026-12-23) — [`ktr_home_stand_sheet`](../../../docs/protocols/hardware/ktr_home_stand_sheet.md) §2; state — [`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) HW.54.

⏳ Nothing is cut yet; the shop has had both files since 2026-12-24, and the state of the order lives in [`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) HW.54. The founder measured the sensor and the head on 2026-12-23, and the files carry those numbers; what was read off photos is marked so in `UNKNOWN`.

| File | Role |
|---|---|
| `build_plate.py` | the source: every dimension with where it was read, every unmeasured one as a range (AGPL-3.0-or-later) |
| `fab/hw54_ktr_plate_6mm.dxf` | what the shop cuts: the plate, two feet, six identical shims, the cheek of the micrometer head |
| `assembly.svg` | front view of the assembled stand, sensor and TOMST phases |
| `build_frame.py` · `fab/hw54_tree_frame_4mm.dxf` · `frame.svg` | the frame that carries the sensor on the tree (⚖️ 2026-12-23): AISI 304, 4 mm, the plate and two clamp straps. How it is assembled and mounted — [`pilot_frame_sheet`](../../../docs/protocols/hardware/pilot_frame_sheet.md) §2 · §4 |

The design outputs are hardware design under **CERN-OHL-S-2.0** by the zone map in [`/NOTICE`](../../../NOTICE).

```bash
python3 build_plate.py --check                                # must exit 0 before anything is cut
python3 build_plate.py --set axis_h=7.5 pitch=25.5            # measured numbers in, assembly recipe out
python3 build_frame.py --check                                # the tree frame: the same rule
python3 build_frame.py --set reach=58 axis_h=7.5              # where its brackets go
```

⚠️ Run without arguments, either script REWRITES its files in `fab/`. The shop already has both, so a changed DXF is a new file to send, not only a commit.

## Measured, and what is still open

Slots, the body sliding in its brackets and stacks of shims absorb what is left of the spread, so a corrected number normally changes the **recipe**, not the file: run `--set` with it.

| Part | Number (2026-12-23) | Read how |
|---|---|---|
| sensor body | 18.0 × 18.0 mm, 50 mm long | the founder's caliper; photos give 49–53.5 for the length, hence the range |
| tip → far end of the body, rod fully out, the small tip from the bag screwed in | 108 mm, so `reach` ≈ 58 | caliper; with the roller the sensor came with it is ≈ 11 mm longer and the **frame does not take it** |
| brackets | in the box; hole pitch ≈ 25.5 mm; four M4 × 16 screws, too short for this plate | by eye and photo |
| rod axis above the bracket plane, `axis_h` | 7.5 ± 1 mm — the rod does **not** leave the body at its middle but ≈ 3 mm nearer the brackets | photo of the end face, corrected for perspective |
| micrometer head | stem Ø9.5 × 9.5 mm, of which ≈ 4.9 smooth, then thread; the nut comes off by hand | caliper; the split from a photo |
| indicator | the stem leaves the rear (black) half | photo — as drawn |

Open (limits — `ktr_home_stand_sheet`, «Вже зараз»): the rod's friction, isolation from the wires, diameter, and whether it turns (step 3 branches on that); the cable; the thread of the small tip, which on the tree gives way to a wide flat foot, Ø9–10 (the machine's proposal, 2026-12-24; the frame takes a `reach` of 52–60 mm). On the stand a 4 mm flag sits under it: of ≈ 5.6 mm of thread barely 1.6 would hold, so use a longer screw (below).

Why a cheek and not a third SK support: the support is 14 mm long and the stem 9.5, so nothing would hold it. The head pushes the sensor's rod and is pushed back into its nut, and it only moves the rod — the indicator does the measuring — so the cheek carries no accuracy.

## What to tell the shop

1. **R12 DXF, 1 unit = 1 mm**, layer `CUT`, closed contours only. The parts lie in 298 × 190 mm; mild steel 6 mm.
2. **Ask for the real thickness of the sheet.** The feet lap into notches drawn for 6 mm plus 0.8; above 6.4 mm they will not go on.
3. **Deburr both sides** — dross under a support tilts it — but on the cheek's round hole remove the dross only, no chamfer.
4. The one round hole in the cheek is Ø9.7: not under 9.6, not over 9.9 — the shoulder it stops is only ≈ Ø10.4. No bends, no threads, no countersinks. Every slot is 6 mm wide — as wide as the sheet is thick.
5. The tree frame is a second file in another sheet: **AISI 304, 4 mm** — not mild steel, the sensor's rod behind its steel front end is not magnetic ([`pilot_frame_sheet`](../../../docs/protocols/hardware/pilot_frame_sheet.md) §3) — smallest hole 4.5 mm; its 5 mm groove, open at one edge, stays clean — a 6 mm rod is clamped into it.

## What else to buy

Shaft supports SK8 and SK6, one each; four steel angle brackets, legs up to 40 mm, up to 20 wide and 3 thick, with a hole 13–22 mm from the corner; screws of the lengths the recipe prints (M4 for the sensor's brackets, M5 for the shaft supports), plus eight M5 × 20 for the angle brackets, which the recipe does not print, all with nuts, large washers and 1 mm washers for the stacks; a short piece of M6 threaded rod with two nuts; a screw in the small tip's thread, 4–5 mm longer, to hold the sensor's flag; steel strip 30 × 4 mm, ≈ 150 mm, for the two flags: 28 × 49 mm by the recipe (30 × 49 when `axis_h` is 7.4 or less; 32 only below 6.5), as the indicator's tip stands 12–13 mm off the rod's axis. **Buy both after that thread is measured.** The sensor's flag is drilled, not lasered; the TOMST one is taped. Tools: spanners 7 mm (M4) and 8 mm (M5), hex keys for the supports. No prices checked.

The sensor's flag is drilled during a visit to the drill — [`pilot_frame_sheet`](../../../docs/protocols/hardware/pilot_frame_sheet.md) §4, step 0, with the safety rule for a small piece of steel under a bit.

## Assembling it

1. Feet into the notches, an angle bracket on the inner side of each (the slots take a hole 13–22 mm from the corner).
2. Sensor first: its lower bracket screws end up under the indicator. Large washers over the slots.
3. Set the sensor's side and then the indicator's flat parallel to the plate's long edges, by caliper at both ends — loose screws alone allow more than the 3.3° the sheet tolerates.
4. The cheek on its two brackets, brackets on the side away from the sensor; the head through it, nut on the sensor side, by hand. Then the flag, then the indicator. The screen reads sideways.
5. TOMST goes on a piece of M6 threaded rod clamped in SK6, not on its own screw: past the nuts that one is a thinner shank and a wood thread. The indicator stays where it was; its flag is a second one, taped to the face of the probe's disc.

⚠️ The sensor's rod travels 13 mm, the indicator 13 with 0.6 already spent. Stop at 12 mm from the first touch, or the certified instrument takes the push.
