# HW.54 — laser-cut parts: the plate of the KTR home stand, the frame on the tree and the small steel both need

One 6 mm steel sheet holds three bodies in line for `[bench:ktr-home]`: the sensor (KTR-10, in its own brackets), the micrometer head (through a laser-cut cheek, on its own nut) and the indicator (in a catalogue shaft support, SK8). The TOMST does not go on this plate: it is checked without the stand (⚖️ 2026-12-25 — `ktr_home_stand_sheet` §3, step 5), and the slots cut for its support stay empty. Procedure, limits and the verdict behind the plate (⚖️ 2026-12-23) — [`ktr_home_stand_sheet`](../../../docs/protocols/hardware/ktr_home_stand_sheet.md) §2.

⏳ Nothing is cut yet. The shop has the 6 mm file since 2026-12-23; the 4 mm file and the probe plates went to it on 2027-01-02, as `nerzhaviika_304_4mm_v2.dxf` and `plastynky_304_1_5mm.dxf`, and replace its first 4 mm file. The state of the order — [`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) HW.54. The founder measured the sensor and the head on 2026-12-23; the files carry those numbers; what was read off photos is marked so in `UNKNOWN`.

| File | Role |
|---|---|
| `build_plate.py` | the source: every dimension with where it was read, every unmeasured one as a range (AGPL-3.0-or-later) |
| `fab/hw54_ktr_plate_6mm.dxf` | what the shop cuts: the plate, two feet, six identical shims, the cheek of the micrometer head |
| `assembly.svg` | front view of the assembled stand |
| `build_frame.py` · `fab/hw54_tree_frame_4mm.dxf` · `frame.svg` | the frame that carries the sensor on the tree (⚖️ 2026-12-23): one sheet of AISI 304, 4 mm. On it: the frame with its two clamp straps, twice — the second set is a spare, because an overtightened screw bends the cheeks of the groove for good; the flag of the stand; the strip that holds the TOMST in the freezer. How the frame is assembled and mounted — [`pilot_frame_sheet`](../../../docs/protocols/hardware/pilot_frame_sheet.md) §2 · §4 |
| `fab/hw54_probe_plates.dxf` | two identical plates, 40 × 15 mm, AISI 304, **1.5 mm**, from the same script: the check under both probes, `pilot_frame_sheet` §4, step 8. In September both stand under the TOMST probe, whose travel is 8.9 mm: thicker plates eat the room the tree has grown into |

The design outputs are hardware design under **CERN-OHL-S-2.0** by the zone map in [`/NOTICE`](../../../NOTICE).

```bash
python3 build_plate.py --check                                # must exit 0 before anything is cut
python3 build_plate.py --set axis_h=7.0 bare=50.5 head=2.0    # measured numbers in, assembly recipe out
python3 build_frame.py --check                                # the tree frame: the same rule
python3 build_frame.py --set reach=58 axis_h=7.0              # where its brackets go
```

⚠️ Run without arguments, either script REWRITES its files in `fab/`. A changed DXF is a new file to send, not only a commit — and under a new name: the shop keeps the old attachment.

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

- **On the stand a longer screw replaces that tip, with an enlarged M3 washer (DIN 9021, Ø9 × 0.8) on each side of the flag.** The washers are not optional: the laser cuts the hole Ø4.5, not narrower than the sheet, and the rod ends in a sleeve of only ≈ Ø5 (from a photo): bare, it would bear on a ring of 0.25 mm. So the hole does not depend on the thread, and the order does not wait for it. Under the head stand 5.6 mm, and the small tip's own thread is ≈ 5.6 mm: for M2.5 the screw is 10 mm long — 4.4 mm in the rod; 12 mm could bottom out before it clamps. Head from Ø4.5: a smaller one hardly covers the washer's hole. Give `--set` two raw numbers, `bare` — nose of the body → bare end of the rod, `head` — the height of the screw's head; the script adds the washers itself.
- **To measure when the small tip comes off:** its thread, and the diameter of the rod's bare end with its chamfer — the inner washer sits on it.

## What to tell the shop

1. **R12 DXF, 1 unit = 1 mm**, layer `CUT`, closed contours only, no text inside: what the parts are and how many goes in the PDF. Every file already holds the full quantity — cut each sheet ONCE. The 6 mm parts lie in 298 × 190 mm; mild steel.
2. **The metal is ours: check it before it leaves.** Steel 6 mm — caliper at the four corners, nowhere above 6.4: the notches for the feet are 6.8. AISI 304 — a magnet in the middle of the piece, not at a cut edge, must not pull. Either fails — do not send it. If the seller ships straight to the shop, a photo of both checks before paying.
3. **Deburr both sides** — dross under a support tilts it — but on the cheek's round hole remove the dross only, no chamfer. Micro-joints only on straight outer edges, ground flush: never in the 5 mm groove or in a hole.
4. The one round hole in the cheek is Ø9.7: not under 9.6, not over 9.9 — the shoulder it stops is only ≈ Ø10.4. No bends, no threads, no countersinks. Every slot is 6 mm wide — as wide as the sheet is thick.
5. The tree frame, its spare, the flag and the freezer strip are a second sheet, 207 × 134 mm: **AISI 304, 4 mm** — not mild steel, the sensor's rod behind its steel front end is not magnetic (`pilot_frame_sheet` §3) — smallest hole 4.5 mm; its 5 mm groove, open at one edge, stays clean — a 6 mm rod is clamped into it. The shop still keeps the first file, one frame with sharp corners: the letter of 2027-01-02 asks not to cut it.
6. The probe plates are a third sheet, 40 × 38 mm, 1.5 mm, both from one piece, so that their thickness is the same; faces flat, no burr.
7. **Stock:** the shop's layout of the first 4 mm set added 21–23 mm each way (96 × 96 → 117 × 118.8, 2026-12-24; the 6 mm set grew only along its length), so the 304 needs ≈ 230 × 157 mm and the plates ≈ 63 × 61; what it wants to clamp, only the shop knows — ask before the metal is paid for.

## What else to buy

⏳ The support, the nuts and the washers were ordered on 2026-12-25 — do not buy them twice (state — `00_07` HW.58); the brackets, the screws, the spanners and the hex keys (a 1.5–10 mm set: 2.5 mm for the M4 × 35, perhaps 3 mm for the support) are in hand since 2026-12-29; the screw for the small tip still waits for its thread, the two washers of the flag do not. One shaft support SK8 (ours comes from RCS, whose card gives the holes in its base for M4, not M5: then two of the M4 × 35 with large washers do the same job — the slots are 6 mm wide); four steel angle brackets, legs up to 40 mm, up to 20 wide and 3 thick, with a hole 13–22 mm from the corner — ours are 40 × 40 × 15 × 2.0, two Ø4.5 holes per leg (the founder's caliper, 2026-12-29), the near one 15 mm from the outer corner (read from a photo on a tape, one leg of one bracket); screws of the lengths the recipe prints (M4 for the sensor's brackets, M5 for the shaft support), plus eight **M4** for the angle brackets — M5 does not pass Ø4.5: the four M4 × 16 that came with the sensor and four M4 × 25; the eight M5 × 20 ordered for this stay spare; all with nuts, large washers and 1 mm washers for the stacks; a screw in the small tip's thread, once that thread is measured, and two enlarged M3 washers (DIN 9021). Tools: spanners 7 mm (M4) and 8 (M5), hex keys for the support.

**If no shop cuts them**, the flag (30 × 49, Ø4.5 at 8 mm from the top) and the freezer strip (30 × 150, Ø6.5 at 25 mm from the edge) can be made by hand from a 30 × 4 mm steel strip — `pilot_frame_sheet` §4, step 0, with the safety rule for small steel under a bit. Then the flag's term in the freezer is not the one the recipe prints: mild steel gives 0.07 µm/K with the washers, not 0.09.

## Assembling it

1. Feet into the notches, an angle bracket on the inner side of each.
2. Sensor first: its lower bracket screws end up under the indicator. Large washers over the slots.
3. Set the sensor's side and then the indicator's flat parallel to the plate's long edges, by caliper at both ends — loose screws alone allow more than the 3.3° the sheet tolerates.
4. The cheek on its two brackets, brackets on the side away from the sensor; the head through it, nut on the sensor side, by hand. Then the flag — screw, washer, flag, washer, rod; first take the burr off its hole on both sides and rub both washers on fine paper: 0.05 mm of burr already tilts the face past the sheet's limit — then the indicator. The screen reads sideways.

⚠️ **Stop 12 mm from the first touch:** the indicator travels 13, and 0.6 is spent. Past it the certified instrument takes the push.
