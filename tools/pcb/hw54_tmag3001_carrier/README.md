# HW.54 — the carrier of one TMAG3001A1 (WCSP)

The dendrometer's main line reads a magnetic scale with a TMAG3001A1 standing **edge-on** to the wall (the X–Y pair; [`01_03 §4`](../../../docs/01_03_Node_Rulings.md) (в) (д)(е)), and the chip comes only as a 6-ball WCSP. This board carries one chip. The calibration session needs it ([`dendrometer_sensor_calibration_sheet`](../../../docs/protocols/hardware/dendrometer_sensor_calibration_sheet.md) §2), and so does «the door to (В)», the same sensor on the pilot's trunk: the session calibrates the chip as soldered, so the board that was calibrated is the one that goes to the tree. State, who assembles it and when — [`00_07`](../../../docs/00_07_Action_Plan_Tracker.md) HW.59 (split from HW.54 on 2026-12-31; the folder and the silkscreen keep the old number).

⏳ As of 2026-12-22: files only — nothing ordered, nothing measured.

| File | Role |
|---|---|
| `build_board.py` | the source: every number with the page it was read on, every choice that is ours (AGPL-3.0-or-later) |
| `hw54_tmag3001_carrier.kicad_pcb` · `.kicad_pro` | the board and its design rules (KiCad 10) |
| `fab/gerbers/` | Gerbers and the Excellon drill, as text |
| `fab/*_bom.csv` · `fab/*_cpl.csv` | two parts for the assembler (the chip, a 0.1 µF 0402), one header by hand; placement |

The design outputs are hardware design under **CERN-OHL-S-2.0** by the zone map in [`/NOTICE`](../../../NOTICE). Rebuild with the command in the script's header; a board that fails DRC is deleted, not written.

## The board

- **12 × 22 mm, 2 layers, FR4 1.6 mm, ENIG.** Two M2 holes for the holder (brass, nylon or A4 screws — the session counts magnetised steel as an offset — and the same screws go to the tree), a 1 × 4 header 2.54 mm: `VCC · SDA · SCL · GND`.
- **Row A faces the wall edge.** The Hall elements sit at that end of the die. The motion then runs along the chip's **X** and the wall's normal along its **Y** — write it into the session's protocol.
- **What it leaves of the design gap** (printed by every run): copper 0.305 mm from the wall edge, the farther element of the pair 0.581 mm from it. Behind a 2.0 mm wall the smallest gap is 2.58 mm, so of 3 mm **0.42 mm** is left for the scale's clearance, the holder and the tolerance of the board's outline — not the 0.59 mm `114` (2h) prints, which counts the bare package.
- **Address 35h** (ADDR on VCC). **INT is grounded**: the firmware must set `MASK_INT` (`INT_CONFIG_1` bit 0) — no driver exists yet. **No pull-ups**: the LoRa-E5 mini has 4.7 kΩ.
- **Flat (X–Z) it works only with nothing taller than the chip on its side:** wires or the header from the back, tails cut flush, screw heads on the back — or a wall plate narrower than the board. The 0402 capacitor is on the chip's side and may still touch first.

## What to tell whoever assembles it

1. **ENIG, not HASL; 2 layers, 1.6 mm.** The files do not carry the finish. JLCPCB takes pads this small only with ENIG, and TI does not recommend HASL for the package (SNVA009 §4.3).
2. **Pin 1 — ball A1 (VCC) — is the LEFT ball of the row at the wall edge, seen from the chip's side; a dot on the silkscreen stands beside it.** The 2 × 3 grid is the same after half a turn: a chip set backwards lands on six good pads, and the DRC cannot see it. Rotation 0 in the placement file is TI's top view (drawing 4224328/A, A1 top left); the origin is the middle of the wall edge, Y up.
3. **The wall edge (`WALL` on the silkscreen) comes out of the panel clean** — no tab, no mouse bite on it. What stands proud of it is taken from the 0.42 mm. AISLER delivers in panels unless asked otherwise.
4. **Ball pitch 0.4 mm, pads 0.23 mm NSMD, mask 0.035 mm a side** — that leaves a 0.10 mm dam. A fab that opens the mask to its own 0.05 mm removes the dam.
5. **Ask for the outline tolerance** before paying. JLCPCB publishes ±0.2 mm, and ±0.1 mm only from 50 × 50 mm; AISLER's was not found.
6. The joints are under the chip. A bare continuity check does not see them: the board is accepted when the chip answers at 35h and all three axes follow a magnet. A board that does not is an **assembly reject**, not a specimen «outside the datasheet» (criterion А of the sheet).
