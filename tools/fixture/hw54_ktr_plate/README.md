# HW.54 — two laser-cut parts: the plate of the KTR home stand and the frame on the tree

One 6 mm steel sheet holds three bodies in line for `[bench:ktr-home]`: the sensor (KTR-10, in its own brackets), the micrometer head (through a laser-cut cheek, on its own nut) and the indicator (in a catalogue shaft support, SK8). The TOMST does not go on this plate: it is checked without the stand (⚖️ 2026-12-25 — `ktr_home_stand_sheet` §3, step 5), and the slots cut for its support stay empty. Procedure, limits and the verdict behind the plate (⚖️ 2026-12-23) — [`ktr_home_stand_sheet`](../../../docs/protocols/hardware/ktr_home_stand_sheet.md) §2.

⏳ Nothing is cut yet; the shop has had both files since 2026-12-24; the state of the order — [`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) HW.54. The founder measured the sensor and the head on 2026-12-23; the files carry those numbers; what was read off photos is marked so in `UNKNOWN`.

| File | Role |
|---|---|
| `build_plate.py` | the source: every dimension with where it was read, every unmeasured one as a range (AGPL-3.0-or-later) |
| `fab/hw54_ktr_plate_6mm.dxf` | what the shop cuts: the plate, two feet, six identical shims, the cheek of the micrometer head |
| `assembly.svg` | front view of the assembled stand |
| `build_frame.py` · `fab/hw54_tree_frame_4mm.dxf` · `frame.svg` | the frame that carries the sensor on the tree (⚖️ 2026-12-23): AISI 304, 4 mm, the plate and two clamp straps. How it is assembled and mounted — [`pilot_frame_sheet`](../../../docs/protocols/hardware/pilot_frame_sheet.md) §2 · §4 |

The design outputs are hardware design under **CERN-OHL-S-2.0** by the zone map in [`/NOTICE`](../../../NOTICE).

```bash
python3 build_plate.py --check                                # must exit 0 before anything is cut
python3 build_plate.py --set axis_h=7.0 pitch=25.5            # measured numbers in, assembly recipe out
python3 build_frame.py --check                                # the tree frame: the same rule
python3 build_frame.py --set reach=58 axis_h=7.0              # where its brackets go
```

⚠️ Run without arguments, either script REWRITES its files in `fab/`. The shop already has both, so a changed DXF is a new file to send, not only a commit.

## Measured, and what is still open

Slots, the body sliding in its brackets and stacks of shims absorb what is left of the spread, so a corrected number normally changes the **recipe**, not the file: run `--set` with it.

| Part | Number (2026-12-23) | Read how |
|---|---|---|
| sensor body | 18.0 × 18.0 mm, 50 mm long | the founder's caliper; photos give 49–53.5 for the length, hence the range |
| tip → far end of the body, rod fully out, the small tip from the bag screwed in | 108 mm, so `reach` ≈ 58 | caliper; with the roller it came with, ≈ 11 mm more, and the **frame does not take it** |
| brackets | in the box; hole pitch ≈ 25.5 mm; four M4 × 16 screws, too short for this plate | by eye and photo |
| rod axis above the bracket plane, `axis_h` | 7.0 mm (6.75–7.2) — the rod does **not** leave the body at its middle but ≈ 3.5 mm nearer the brackets | 2027-01-02, the founder's caliper, sensor standing in its brackets, at the hollow tube on its REAR end: top of the Ø8 neck at 10.75–11, top of the Ø10 end at 11.95–12.2; each minus half its own diameter. The rod runs through (seller's manual), so the front is taken as the same height — not measured there |
| bracket, from its flat face to the seat of the screw head | 6.05 mm, so `screw_top` ≈ 8.3 with the M4 × 35 button head (2.2 by ISO 7380, not yet measured on the screw) | 2027-01-02, depth rod; the photo had suggested 6.9 |
| micrometer head | stem Ø9.5 × 9.5 mm, of which ≈ 4.9 smooth, then thread; the nut comes off by hand | caliper; the split from a photo |
| spindle beyond the stem with the thimble at 0, `spindle_out` | 27.6 mm | 2027-01-02, depth rod; the photo had suggested 27.0 |

Open (limits — `ktr_home_stand_sheet`, «Вже зараз»): the rod's friction, isolation from the wires, diameter, and whether it turns (step 0 branches on that); the cable; the thread of the small tip, which on the tree gives way to a wide flat foot, Ø9–10 (the machine's proposal; the frame takes a `reach` of 52–60 mm).

- **On the stand a longer screw replaces that tip:** under the 4 mm flag barely 1.6 of its ≈ 5.6 mm of thread would hold. Give `--set` the screw's numbers — `reach`: nose → bare end of the rod plus the screw's head, `flag_back`: the head's height. The cheek moves ≈ 4 mm; without that the head cannot press the whole pass.
- **Before the visit to the drill** nothing of the plate is left to measure: `screw_top`, `axis_h` and `spindle_out` stand in the table above. With them the flag is 24 × 49 × 4 mm, its hole 8 mm from the top, in the middle.

## What to tell the shop

1. **R12 DXF, 1 unit = 1 mm**, layer `CUT`, closed contours only. The parts lie in 298 × 190 mm; mild steel 6 mm.
2. **The metal is ours: check it before it leaves.** Steel 6 mm — caliper at the four corners, nowhere above 6.4: the notches for the feet are 6.8. AISI 304 — a magnet in the middle of the piece, not at a cut edge, must not pull. Either fails — do not send it. If the seller ships straight to the shop, a photo of both checks before paying.
3. **Deburr both sides** — dross under a support tilts it — but on the cheek's round hole remove the dross only, no chamfer.
4. The one round hole in the cheek is Ø9.7: not under 9.6, not over 9.9 — the shoulder it stops is only ≈ Ø10.4. No bends, no threads, no countersinks. Every slot is 6 mm wide — as wide as the sheet is thick.
5. The tree frame is a second file in another sheet: **AISI 304, 4 mm** — not mild steel, the sensor's rod behind its steel front end is not magnetic (`pilot_frame_sheet` §3) — smallest hole 4.5 mm; its 5 mm groove, open at one edge, stays clean — a 6 mm rod is clamped into it.

## What else to buy

⏳ The support, the nuts and the washers were ordered on 2026-12-25 — do not buy them twice (state — `00_07` HW.58); the brackets, the screws, the spanners and the hex keys (a 1.5–10 mm set: 2.5 mm for the M4 × 35, perhaps 3 mm for the support) are in hand since 2026-12-29; the strip may be bought now, the screw for the small tip still waits for its thread. One shaft support SK8 (ours comes from RCS, whose card gives the holes in its base for M4, not M5: then two of the M4 × 35 with large washers do the same job — the slots are 6 mm wide); four steel angle brackets, legs up to 40 mm, up to 20 wide and 3 thick, with a hole 13–22 mm from the corner — ours are 40 × 40 × 15 × 2.0, two Ø4.5 holes per leg (the founder's caliper, 2026-12-29), the near one 15 mm from the outer corner (read from a photo on a tape, one leg of one bracket); screws of the lengths the recipe prints (M4 for the sensor's brackets, M5 for the shaft support), plus eight **M4** for the angle brackets — M5 does not pass Ø4.5: the four M4 × 16 that came with the sensor and four M4 × 25; the eight M5 × 20 ordered for this stay spare; all with nuts, large washers and 1 mm washers for the stacks; a screw in the small tip's thread, 4–5 mm longer, once that thread is measured; steel strip 30 × 4 mm, ≈ 100 mm, for the flag: 49 mm of it is the part, the rest is what the clamps hold. The 30 mm strip is wide enough (settled 2027-01-02): a 32 mm flag is wanted only with `screw_top` above 11.3 mm, and ours is ≈ 8.3. Tools: spanners 7 mm (M4) and 8 (M5), hex keys for the support.

The strip is drilled, not lasered, in one visit to the drill — `pilot_frame_sheet` §4, step 0, with the safety rule for small steel under a bit.

## Assembling it

1. Feet into the notches, an angle bracket on the inner side of each.
2. Sensor first: its lower bracket screws end up under the indicator. Large washers over the slots.
3. Set the sensor's side and then the indicator's flat parallel to the plate's long edges, by caliper at both ends — loose screws alone allow more than the 3.3° the sheet tolerates.
4. The cheek on its two brackets, brackets on the side away from the sensor; the head through it, nut on the sensor side, by hand. Then the flag, then the indicator. The screen reads sideways.

⚠️ **Stop 12 mm from the first touch:** the indicator travels 13, and 0.6 is spent. Past it the certified instrument takes the push.
